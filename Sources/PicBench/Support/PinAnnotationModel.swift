import AppKit
import CoreGraphics
import PicCore

/// 贴图窗的轻量标注宿主：只保留标注会话状态，复用 AnnotationCanvasNSView 与渲染器。
@MainActor
final class PinAnnotationModel: NSObject, ObservableObject, AnnotationHost {

    /// 当前底图（完成标注后会被替换为合成图）
    private(set) var image: CGImage
    @Published var annotations: [Annotation] = []
    @Published var isAnnotateMode: Bool = false {
        didSet {
            if !isAnnotateMode { selectedAnnotationID = nil }
            onAnnotationModeChanged?(isAnnotateMode)
        }
    }
    @Published var selectedAnnotationID: UUID? {
        didSet {
            guard !isMirroringSelection else { return }
            if annotationSession.primarySelection != selectedAnnotationID {
                annotationSession.select(selectedAnnotationID, additive: false)
            }
        }
    }
    @Published var annotationTool: AnnotationKind = .arrow {
        didSet {
            guard oldValue != annotationTool else { return }
            // 样式按工具记忆：切换时保存当前工具样式，载入目标工具上次样式
            let next = AnnotationStyleMemory.style(afterSwitchingFrom: oldValue, to: annotationTool,
                                                   current: annotationStyle, store: &perKindStyles)
            if next != annotationStyle { annotationStyle = next }
        }
    }
    @Published var annotationStyle = AnnotationStyle()
    @Published private(set) var canUndoAnnotation = false
    @Published private(set) var canRedoAnnotation = false

    let annotationSession = AnnotationSession()
    let status = ViewportStatus()
    weak var annotationCanvasView: AnnotationCanvasNSView?
    weak var zoomPanView: ZoomPanNSView?

    private var perKindStyles: [String: AnnotationStyle] = [:]
    private var isMirroringSelection = false
    private var generation = 0

    var displayGeneration: Int { generation }
    var composedImage: CGImage? { image }

    var onFinish: ((CGImage) -> Void)?
    var onRequestClose: (() -> Void)?
    var onRequestHide: (() -> Void)?
    var onAnnotationModeChanged: ((Bool) -> Void)?
    var onSetAlpha: ((CGFloat) -> Void)?
    var onToggleClickThrough: (() -> Void)?
    var isClickThrough = false

    /// 未标注的底图（持久化用；标注单独存 JSON）
    var baseImage: CGImage { image }
    func restoreAnnotations(_ elements: [Annotation]) {
        annotationSession.replaceAll(elements)
    }

    init(image: CGImage) {
        self.image = image
        super.init()
        annotationSession.onChange = { [weak self] in
            self?.mirrorAnnotationSession()
        }
    }

    private func mirrorAnnotationSession() {
        isMirroringSelection = true
        annotations = annotationSession.annotations
        selectedAnnotationID = annotationSession.primarySelection
        isMirroringSelection = false
        canUndoAnnotation = annotationSession.canUndo
        canRedoAnnotation = annotationSession.canRedo
        annotationCanvasView?.needsDisplay = true
    }

    /// 当前标注合成结果（未标注时即底图）
    var flattenedImage: CGImage {
        annotations.isEmpty ? image : AnnotationRenderer.flattened(base: image, annotations: annotations)
    }

    func beginAnnotating() {
        isAnnotateMode = true
    }

    // MARK: 宿主行为（完成 / Esc / 取色）。增删改 / 选择 / 层级 / 撤销的转发见 AnnotationHost 默认实现

    func finishAnnotationFlow() {
        guard isAnnotateMode else { return }
        // 输入框可能还开着（焦点刚被属性条抢走）：先落字再合成
        annotationCanvasView?.commitTextFieldIfEditing()
        let flat = flattenedImage
        ClipboardService.writeImage(flat)
        // 非破坏式完成：复制合成图，但保留矢量标注，退出后仍可再次编辑
        annotationCanvasView?.needsDisplay = true
        isAnnotateMode = false
        onFinish?(image)
    }

    func handleEscape() {
        if isAnnotateMode {
            isAnnotateMode = false
        } else {
            onRequestClose?()
        }
    }

    /// Delete / Backspace：标注模式下删除选中元素，否则关闭贴图（与左上角关闭按钮等效）
    func handleDelete() {
        if isAnnotateMode {
            deleteSelectedAnnotation()
        } else {
            onRequestClose?()
        }
    }

    func navigate(_ delta: Int) {}

    func pickColor(at viewPoint: CGPoint, state: ViewState) {
        let size = CGSize(width: image.width, height: image.height)
        let p = ZoomMath.viewPointToImagePixel(viewPoint, state: state, imageSize: size)
        guard let hex = PixelReader.hex(at: p, in: image) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex, forType: .string)
    }

    // MARK: 右键菜单

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        if isAnnotateMode {
            menu.addItem(menuItem(L10n.t("复制含标注图像"), #selector(menuCopy)))
            menu.addItem(menuItem(L10n.t("退出标注（Esc）"), #selector(menuExitAnnotation)))
        } else {
            menu.addItem(menuItem(L10n.t("标注…"), #selector(menuAnnotate)))
            menu.addItem(menuItem(L10n.t("复制图像"), #selector(menuCopy)))
        }
        menu.addItem(.separator())
        let opacityItem = NSMenuItem(title: L10n.t("透明度"), action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for value in [1.0, 0.8, 0.6, 0.4] {
            let item = NSMenuItem(title: "\(Int(value * 100))%",
                                  action: #selector(menuSetAlpha), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            opacityMenu.addItem(item)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)
        menu.addItem(menuItem(isClickThrough ? L10n.t("取消鼠标穿透") : L10n.t("鼠标穿透"),
                              #selector(menuToggleClickThrough)))
        menu.addItem(.separator())
        menu.addItem(menuItem(L10n.t("隐藏贴图"), #selector(menuHide)))
        menu.addItem(menuItem(L10n.t("关闭贴图（Esc / Delete）"), #selector(menuClose)))
        menu.addItem(menuItem(L10n.t("关闭全部贴图"), #selector(menuCloseAll)))
        menu.addItem(menuItem(L10n.t("显示全部贴图"), #selector(menuShowAll)))
        return menu
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func menuCopy() {
        ClipboardService.writeImage(flattenedImage)
    }

    @objc private func menuAnnotate() {
        beginAnnotating()
    }

    @objc private func menuExitAnnotation() {
        isAnnotateMode = false
    }

    @objc private func menuSetAlpha(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        onSetAlpha?(CGFloat(value))
    }

    @objc private func menuToggleClickThrough() {
        onToggleClickThrough?()
    }

    @objc private func menuHide() {
        onRequestHide?()
    }

    @objc private func menuClose() {
        onRequestClose?()
    }

    @objc private func menuCloseAll() {
        PinWindowController.shared.closeAll()
    }

    @objc private func menuShowAll() {
        PinWindowController.shared.showAll()
    }
}
