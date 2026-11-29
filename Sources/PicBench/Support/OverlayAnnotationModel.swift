import AppKit
import CoreGraphics
import PicCore

/// 截图遮罩内的标注宿主：复用 AnnotationCanvasNSView 与 AnnotationSession。
/// 底图 = 选中工具时抓取的整屏定格帧；标注存整屏像素坐标，
/// 所以选区之后仍可移动/缩放，标注始终锚定在画面内容上。
@MainActor
final class OverlayAnnotationModel: NSObject, ObservableObject, AnnotationHost {

    /// 整屏定格帧；抓取失败时为 nil（仍可画形状/文字，马赛克显示占位，成图走收遮罩后重抓）
    private(set) var frozenFrame: CGImage?
    /// 定格帧「像素 / 点」。无定格帧的降级路径下由外部设为屏幕缩放，
    /// 让标注落在「将来抓图」的像素坐标系上。
    var frozenScale: CGFloat = 1

    @Published var annotations: [Annotation] = []
    @Published var isAnnotateMode: Bool = false {
        didSet {
            if !isAnnotateMode { selectedAnnotationID = nil }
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
            // 样式按工具记忆：切换时保存当前工具样式，载入目标工具上次样式
            let next = AnnotationStyleMemory.style(afterSwitchingFrom: oldValue, to: annotationTool,
                                                   current: annotationStyle, store: &perKindStyles)
            if next != annotationStyle { annotationStyle = next }
            // 画布内数字键直接切工具：通知宿主同步工具条选中态
            onToolPicked?(annotationTool)
        }
    }
    @Published var annotationStyle = AnnotationStyle() {
        didSet { persistStyles() }
    }
    @Published private(set) var canUndoAnnotation = false
    @Published private(set) var canRedoAnnotation = false

    let annotationSession = AnnotationSession()
    let status = ViewportStatus()
    weak var annotationCanvasView: AnnotationCanvasNSView?
    /// 遮罩内没有视口缩放/平移；画布的滚轮等事件沿响应者链交回遮罩
    var zoomPanView: ZoomPanNSView? { nil }

    var displayGeneration: Int { 0 }
    var composedImage: CGImage? { frozenFrame }

    /// ⏎ 完成（= 默认动作）
    var onFinish: (() -> Void)?
    /// Esc 取消整次截图（QQ 行为）
    var onCancel: (() -> Void)?
    /// 画布内切换工具（数字键）
    var onToolPicked: ((AnnotationKind) -> Void)?
    /// 标注/撤销状态或样式变化（宿主刷新工具条）
    var onChange: (() -> Void)?
    /// 样式变化（按工具记忆，回写设置）
    var onStylesChanged: (([String: AnnotationStyle]) -> Void)?

    private var perKindStyles: [String: AnnotationStyle]
    private var isMirroringSelection = false

    /// - Parameter styles: 各工具上次使用的样式（与主窗口共用 perToolAnnotationStyles）
    init(styles: [String: AnnotationStyle]) {
        self.perKindStyles = styles
        super.init()
        // 载入当前工具上次使用的样式（回调尚未接上，didSet 的持久化是空操作）
        annotationStyle = styles[annotationTool.rawValue] ?? AnnotationStyle()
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
        onChange?()
    }

    private func persistStyles() {
        perKindStyles[annotationTool.rawValue] = annotationStyle
        onStylesChanged?(perKindStyles)
        onChange?()
    }

    /// 定格帧就绪：画布按「点/像素 = 1/scale」映射到整屏像素
    func installFrozenFrame(_ image: CGImage, screenSize: CGSize, selection: CGRect) {
        frozenFrame = image
        frozenScale = CaptureGeometry.frozenScale(frozenSize: CGSize(width: image.width, height: image.height),
                                                  screenSize: screenSize)
        updateMapping(selection: selection, screenSize: screenSize)
    }

    /// 选区移动/缩放后同步画布映射（标注坐标不变，仍锚定在定格帧内容上）
    func updateMapping(selection: CGRect, screenSize: CGSize) {
        status.viewState = CaptureGeometry.canvasViewState(forSelection: selection,
                                                           screenSize: screenSize,
                                                           scale: frozenScale)
    }

    /// 遮罩内当前选区的成图（有标注则合成）；无定格帧或选区无效时返回 nil，由调用方走抓图路径
    func composedImage(forSelection selection: CGRect, screenSize: CGSize,
                       includeAnnotations: Bool) -> CGImage? {
        guard let frozenFrame else { return nil }
        let rect = CaptureGeometry.pixelRect(forSelection: selection, screenSize: screenSize,
                                             scale: frozenScale)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        guard includeAnnotations, !annotations.isEmpty else {
            return frozenFrame.cropping(to: rect)
        }
        return AnnotationRenderer.flattened(source: frozenFrame, pixelRect: rect, annotations: annotations)
    }

    /// 带入主窗口的标注：从整屏坐标平移到选区坐标（选区外的丢弃）
    func annotationsInSelection(_ selection: CGRect, screenSize: CGSize) -> [Annotation] {
        let rect = CaptureGeometry.pixelRect(forSelection: selection, screenSize: screenSize,
                                             scale: frozenScale)
        return AnnotationTransform.crop(annotations, by: rect)
    }

    // MARK: 宿主行为。增删改 / 选择 / 层级 / 撤销的转发见 AnnotationHost 默认实现

    func finishAnnotationFlow() {
        // 输入框可能还开着（焦点刚被工具条抢走）：先落字
        annotationCanvasView?.commitTextFieldIfEditing()
        onFinish?()
    }

    func handleEscape() {
        onCancel?()
    }

    func navigate(_ delta: Int) {}

    /// 遮罩盖在全局 Toast 之上，取色结果无法可见反馈；⌘+点击不取色
    func pickColor(at viewPoint: CGPoint, state: ViewState) {}

    // MARK: 右键菜单

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item(L10n.t("撤销"), #selector(menuUndo), !canUndoAnnotation))
        menu.addItem(item(L10n.t("重做"), #selector(menuRedo), !canRedoAnnotation))
        menu.addItem(.separator())
        menu.addItem(item(L10n.t("删除选中"), #selector(menuDelete), selectedAnnotationID == nil))
        menu.addItem(.separator())
        menu.addItem(item(L10n.t("完成"), #selector(menuFinish)))
        menu.addItem(item(L10n.t("取消截图"), #selector(menuCancel)))
        return menu
    }

    private func item(_ title: String, _ action: Selector, _ disabled: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = !disabled
        return item
    }

    @objc private func menuUndo() { undoAnnotation() }
    @objc private func menuRedo() { redoAnnotation() }
    @objc private func menuDelete() { deleteSelectedAnnotation() }
    @objc private func menuFinish() { finishAnnotationFlow() }
    @objc private func menuCancel() { onCancel?() }
}
