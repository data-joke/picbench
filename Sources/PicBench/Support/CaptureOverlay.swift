import AppKit
import PicCore

// MARK: - 自绘截图 overlay（Snipaste 式：遮罩 + 选区 + 句柄 + 尺寸标签 + 浮动工具条；
// v0.14 起工具条在选区下方并带标注工具，可直接在选区上标注，QQ / 企微式）

/// borderless NSWindow 默认 canBecomeKey=false；不重写会导致 Esc/方向键永远到不了选区视图
private final class CaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 入口用途：普通截图 / GIF 录制（不标注，「完成」= 开始录制） / 快速截屏识字（松手直出）
enum CapturePurpose { case capture, gif, ocr }

/// 截图会话结果
enum CaptureOverlayResult {
    /// 贴图 / 编辑 / 复制（含成图；region 为 AppKit 全局坐标选区，贴图原位用）
    case action(CaptureAction, CGImage, region: CGRect)
    /// 遮罩内已标注 → 主窗口以矢量标注继续编辑（底图为未合成的选区原图）
    case editAnnotated(CGImage, region: CGRect, annotations: [Annotation])
    case save(CGImage)
    case ocr(CGImage)
    /// 全局快速截屏识字：松手直接抓图，不打开主窗口，后台识别并自动复制
    case quickOCR(CGImage)
    case gif(CGRect)                       // GIF 录制（携带选区，不抓静态图）
    case scroll(CGRect)                    // 滚动长截图（携带选区）
    case cancelled
}

@MainActor
final class CaptureOverlayController: NSObject {

    static let shared = CaptureOverlayController()

    private var windows: [NSWindow] = []
    private var completion: ((CaptureOverlayResult) -> Void)?
    private(set) var defaultAction: CaptureAction = .copy
    private(set) var purpose: CapturePurpose = .capture
    /// 全局选区（AppKit 坐标）；nil = 尚未开始
    var globalSelection: CGRect?
    /// 当前承载交互的视图：遮罩出现时为鼠标所在屏，之后跟随点击（未框选时也跟随悬停）
    weak var activeView: SelectionView?
    private(set) var isActive = false
    /// 指针按住中：拖拽途中不让别的屏抢走活动视图（由选区视图在按下 / 抬起时维护）
    var pointerHeld = false
    /// 承载编辑态的视图（多屏时活动视图可能已切到别的屏，画布要回到原屏卸载）
    private weak var editingHost: SelectionView?
    /// 选区完成后直接进入滚动长截图（菜单入口）
    private(set) var autoScroll = false
    /// 最近一次失败原因（抓图/显示器变化）；AppModel 在 .cancelled 分支据此提示
    private(set) var lastError: String?
    private var screenObserver: NSObjectProtocol?
    private var showCursor = false
    /// 会话令牌：快照异步返回时丢弃上一轮会话的结果
    private var sessionID: UInt64 = 0

    // MARK: 编辑态（选中工具后进入）

    /// 遮罩内标注宿主；nil = 尚未进入编辑态
    private(set) var editModel: OverlayAnnotationModel?
    /// 当前工具；nil = 选择工具（只移动/缩放选区）
    private(set) var selectedTool: AnnotationKind?
    /// 当前工具的启用时刻（systemUptime）：用于区分「再点一次」与双击
    private var toolActivatedAt: TimeInterval = 0
    /// 定格帧已就绪（或已降级）：此前不启用画布，避免映射比例在定格前后不一致
    private var freezeSettled = false
    private var freezeToken = 0
    /// 各工具上次使用的样式（与主窗口共用 perToolAnnotationStyles）
    private var annotationStyles: [String: AnnotationStyle] = [:]
    private var onAnnotationStylesChange: (([String: AnnotationStyle]) -> Void)?

    #if DEBUG
    /// 调试：遮罩出现后自动框选屏幕中央区域并进入编辑态（--demo-capture-ui，仅用于视觉回归）
    static var demoUI = false
    #endif

    var isEditing: Bool { editModel != nil }
    var hasAnnotations: Bool { editModel?.annotations.isEmpty == false }

    /// 遮罩激活时菜单快捷键的作用域（否则 ⌘C/⌘V/⌘Z 会落到主窗口文档）
    enum MenuCommand { case undo, redo, copy, paste, selectAll, save }

    /// 开始截图会话：每屏一个遮罩窗，任意屏可拖选区
    func begin(defaultAction: CaptureAction, autoScroll: Bool = false,
               showCursor: Bool = false, purpose: CapturePurpose = .capture,
               annotationStyles: [String: AnnotationStyle] = [:],
               onAnnotationStylesChange: (([String: AnnotationStyle]) -> Void)? = nil,
               completion: @escaping (CaptureOverlayResult) -> Void) {
        guard !isActive else {
            completion(.cancelled)
            return
        }
        guard !NSScreen.screens.isEmpty else {
            lastError = L10n.t("没有可用显示器")
            completion(.cancelled)
            return
        }
        isActive = true
        sessionID &+= 1
        let sid = sessionID
        self.defaultAction = defaultAction
        self.autoScroll = autoScroll
        self.showCursor = showCursor
        self.purpose = purpose
        self.annotationStyles = annotationStyles
        self.onAnnotationStylesChange = onAnnotationStylesChange
        self.completion = completion
        lastError = nil
        globalSelection = nil
        activeView = nil
        pointerHeld = false
        editingHost = nil
        editModel = nil
        selectedTool = nil
        freezeSettled = false
        freezeToken &+= 1
        windows.removeAll()
        // 显示器增删/重排时，遮罩的屏幕坐标会失效：直接取消并提示
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.lastError = L10n.t("显示器配置已变化，截图已取消")
                self.cancel()
            }
        }
        // 全局快捷键触发时应用可能不在前台：先激活，保证遮罩能接收键盘/鼠标
        NSApp.activate(ignoringOtherApps: true)
        let frames = NSScreen.screens.map(\.frame)
        let mouse = NSEvent.mouseLocation
        // 放大镜快照在后台抓取：多 5K 屏时不再阻塞主线程；抓完再创建遮罩
        Task.detached(priority: .userInitiated) {
            let snapshots = frames.map { Self.captureScreenSnapshot(screenFrame: $0) }
            await MainActor.run {
                CaptureOverlayController.shared.presentOverlay(sessionID: sid, frames: frames,
                                                               snapshots: snapshots, mouse: mouse)
            }
        }
    }

    private func presentOverlay(sessionID sid: UInt64, frames: [CGRect],
                                snapshots: [CGImage?], mouse: CGPoint) {
        guard isActive, sessionID == sid, windows.isEmpty else { return }
        var activeKeyWindow: NSWindow?
        var activeKeyView: SelectionView?
        for (index, frame) in frames.enumerated() {
            let snapshot = index < snapshots.count ? snapshots[index] : nil
            let window = CaptureOverlayWindow(contentRect: frame,
                                              styleMask: [.borderless],
                                              backing: .buffered, defer: false)
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.ignoresMouseEvents = false
            window.hasShadow = false
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let view = SelectionView(frame: CGRect(origin: .zero, size: frame.size),
                                     screenFrame: frame, controller: self,
                                     snapshot: snapshot)
            window.contentView = view
            if frame.contains(mouse) {
                window.makeKeyAndOrderFront(nil)
                // 确保 Esc/方向键直接到选区视图（全局快捷键触发时主窗口也参与 key 竞争）
                window.makeFirstResponder(view)
                activeKeyWindow = window
                activeKeyView = view
            } else {
                window.orderFrontRegardless()
            }
            windows.append(window)
        }
        // 交互由鼠标所在屏承载。此前要等第一次鼠标按下才确定活动视图，而 mouseMoved 开头就
        // 判断活动视图，导致首次悬停没有窗口高亮 / 十字线 / 放大镜，第一次点窗口也不会吸附。
        activeView = activeKeyView
        // 激活是异步的：下一个 runloop 再抢一次 key，避免主窗口抢走焦点
        if let activeKeyWindow {
            DispatchQueue.main.async {
                Task { @MainActor in
                    activeKeyWindow.makeKeyAndOrderFront(nil)
                    if let activeKeyView { activeKeyWindow.makeFirstResponder(activeKeyView) }
                }
            }
        }
        NSCursor.crosshair.set()
        #if DEBUG
        if Self.demoUI, let activeKeyView {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                activeKeyView.runDemoUI()
            }
        }
        #endif
    }

    /// 遮罩出现前的屏幕快照（仅用于放大镜；失败时退化为纯十字线）
    nonisolated private static func captureScreenSnapshot(screenFrame: CGRect) -> CGImage? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        // AppKit 全局坐标（y 向上）→ CG 窗口坐标（y 向下）
        let cgRect = CGRect(x: screenFrame.minX,
                            y: mainHeight - screenFrame.maxY,
                            width: screenFrame.width,
                            height: screenFrame.height)
        // 该 API 在 macOS 14+ 标记废弃，但用于「遮罩前瞬时快照」仍是最轻量的方案
        return CGWindowListCreateImage(cgRect, .optionOnScreenOnly, kCGNullWindowID,
                                       [.bestResolution])
    }

    // MARK: 结果路径（统一出口）

    /// 取消（Esc / 工具条 ✕）
    func cancel() {
        teardown()
        fire(.cancelled)
    }

    /// 选区钳制到单屏：抓图、贴图、保存、GIF/长截图必须使用同一个矩形。
    private func clampedSelection(_ sel: CGRect) -> (CGRect, CGRect)? {
        let screenFrame = CaptureGeometry.screenFrame(for: sel, screens: screenFrames)
        let region = CaptureGeometry.clamp(sel, to: screenFrame)
        guard region.width >= 8, region.height >= 8 else {
            lastError = L10n.t("选区太小，请重新框选")
            return nil
        }
        return (region, screenFrame)
    }

    /// 确认动作：先收全部遮罩（否则遮罩半透明黑会入镜），等合成器更新后抓图
    func confirm(action: CaptureAction) {
        guard let sel = globalSelection, let (region, screenFrame) = clampedSelection(sel) else {
            cancel()
            return
        }
        deliver(.action(action), region: region, screenFrame: screenFrame)
    }

    /// 保存 / OCR 工具条按钮
    func confirmSpecial(kind: SelectionView.SpecialAction) {
        guard let sel = globalSelection, let (region, screenFrame) = clampedSelection(sel) else {
            cancel()
            return
        }
        switch kind {
        case .save:
            deliver(.save, region: region, screenFrame: screenFrame)
        case .ocr:
            deliver(.ocr, region: region, screenFrame: screenFrame)
        case .gif:
            break   // gif 不走抓图路径（confirmGif 直接投递）
        }
    }

    /// 默认动作（⏎ / 双击 / 工具条「完成」）；GIF 入口即开始录制，OCR 入口即直出识别
    func performPrimary() {
        switch purpose {
        case .gif: confirmGif()
        case .ocr: confirmQuickOCR()
        case .capture: confirm(action: defaultAction)
        }
    }

    /// 全局截屏识字：松手直接抓干净图并交付 `.quickOCR`
    func confirmQuickOCR() {
        guard let sel = globalSelection, let (region, screenFrame) = clampedSelection(sel) else {
            cancel()
            return
        }
        deliver(.quickOCR, region: region, screenFrame: screenFrame)
    }

    /// GIF：不抓图，直接投递选区开始录制
    func confirmGif() {
        guard let sel = globalSelection, let (region, _) = clampedSelection(sel) else {
            cancel()
            return
        }
        teardown()
        fire(.gif(region))
    }

    /// 滚动长截图：不抓图，投递选区给 ScrollCaptureController
    func confirmScroll() {
        guard let sel = globalSelection, let (region, _) = clampedSelection(sel) else {
            cancel()
            return
        }
        teardown()
        fire(.scroll(region))
    }

    /// 出图目标：贴图/编辑/复制走默认动作枚举；保存、OCR、快速截屏 OCR 是独立结果
    private enum Deliverable: Equatable { case action(CaptureAction), save, ocr, quickOCR }

    /// 有定格帧时直接由定格帧出图（所见即所得），不再二次抓图；
    /// OCR 用未合成的干净图，「编辑」保留矢量标注给主窗口，其余目标有标注则合成。
    private func deliver(_ target: Deliverable, region: CGRect, screenFrame: CGRect) {
        // 输入框可能还开着（焦点刚被工具条抢走）：先落字
        editModel?.annotationCanvasView?.commitTextFieldIfEditing()
        let model = editModel
        let localSelection = activeView?.localSelection
        let screenSize = activeView?.bounds.size ?? .zero
        teardown()
        guard let model else {
            captureAsync(selection: region, screenFrame: screenFrame) { [weak self] image in
                guard let self else { return }
                guard let image else {
                    self.fire(.cancelled)
                    return
                }
                self.fire(Self.result(for: target, image: image, region: region, annotations: []))
            }
            return
        }
        // OCR / 编辑要未合成的原图；其余把标注合成进去
        let keepsVectors = target == .action(.edit)
        let needsFlatten = !model.annotations.isEmpty && target != .ocr && target != .quickOCR && !keepsVectors
        if let image = model.composedImage(forSelection: localSelection ?? .zero,
                                           screenSize: screenSize,
                                           includeAnnotations: needsFlatten) {
            let vectors = keepsVectors
                ? model.annotationsInSelection(localSelection ?? .zero, screenSize: screenSize)
                : []
            fire(Self.result(for: target, image: image, region: region, annotations: vectors))
            return
        }
        // 定格失败的降级：收遮罩后抓图，再合成标注（标注已按屏幕缩放落在抓图像素坐标上）
        captureAsync(selection: region, screenFrame: screenFrame) { [weak self] image in
            guard let self else { return }
            guard let image else {
                self.fire(.cancelled)
                return
            }
            let flat = needsFlatten
                ? AnnotationRenderer.flattened(base: image, annotations: model.annotations)
                : image
            self.fire(Self.result(for: target, image: flat, region: region,
                                  annotations: keepsVectors ? model.annotations : []))
        }
    }

    /// 组装投递结果：「编辑」且带矢量标注时走 .editAnnotated，其余标注已在 image 里合成
    private static func result(for target: Deliverable, image: CGImage, region: CGRect,
                               annotations: [Annotation]) -> CaptureOverlayResult {
        switch target {
        case .save:
            return .save(image)
        case .ocr:
            return .ocr(image)
        case .quickOCR:
            return .quickOCR(image)
        case .action(.edit) where !annotations.isEmpty:
            return .editAnnotated(image, region: region, annotations: annotations)
        case .action(let action):
            return .action(action, image, region: region)
        }
    }

    // MARK: 编辑态

    /// 工具条 / 数字键选工具。首次选工具先定格整屏（排除遮罩窗），定格完成前不启用画布。
    /// 定格触发点只在这里：想改成「松开鼠标即定格」也只需改这一处。
    func selectTool(_ kind: AnnotationKind?) {
        guard purpose == .capture else { return }
        if editModel == nil {
            // 先确认能进入编辑态再记录选中工具，避免留下「工具高亮但画布没启用」的状态
            guard let kind, beginEditing() else { return }
            selectedTool = kind
            toolActivatedAt = ProcessInfo.processInfo.systemUptime
        } else if let kind, kind == selectedTool {
            // 再点一次当前工具 = 回到选择工具。双击按钮的两次点击间隔很短，不当作「再点一次」
            if ProcessInfo.processInfo.systemUptime - toolActivatedAt > 0.4 {
                selectedTool = nil
            }
        } else {
            selectedTool = kind
            toolActivatedAt = ProcessInfo.processInfo.systemUptime
        }
        editModel?.annotationTool = selectedTool ?? editModel?.annotationTool ?? .arrow
        syncEditingActivation()
        activeView?.editingStateChanged()
    }

    private func syncEditingActivation() {
        editModel?.isAnnotateMode = (freezeSettled && selectedTool != nil)
    }

    /// 进入编辑态：创建标注宿主并异步抓取整屏定格帧。返回 false = 当前无法进入（无活动选区）。
    private func beginEditing() -> Bool {
        guard isActive, editModel == nil, let view = activeView,
              view.localSelection.width > 0 else { return false }
        let screen = view.window?.screen ?? NSScreen.main
        guard let screen else { return false }
        let model = OverlayAnnotationModel(styles: annotationStyles)
        model.onFinish = { [weak self] in self?.performPrimary() }
        model.onCancel = { [weak self] in self?.cancel() }
        // 数字键在画布里直接切工具：同步到工具条选中态
        model.onToolPicked = { [weak self] kind in
            guard let self, self.selectedTool != kind else { return }
            self.selectedTool = kind
            self.syncEditingActivation()
            self.activeView?.editingStateChanged()
        }
        model.onChange = { [weak self] in self?.activeView?.editingStateChanged() }
        model.onStylesChanged = { [weak self] styles in
            guard let self else { return }
            self.annotationStyles = styles
            self.onAnnotationStylesChange?(styles)
        }
        editModel = model
        freezeSettled = false
        editingHost = view
        view.installEditing(model)

        // 定格整屏（排除全部遮罩窗）；异步返回时用令牌丢弃过期结果
        freezeToken &+= 1
        let token = freezeToken
        let windowIDs = windows.map { CGWindowID($0.windowNumber) }
        let showCursor = showCursor
        Task { @MainActor in
            let frame = try? await CaptureGrabber.grabDisplayFrame(screen: screen,
                                                                   excludingWindowIDs: windowIDs,
                                                                   showCursor: showCursor)
            // 任务存活期间强引用 self；返回时按令牌丢弃过期结果（已取消/重新框选/新会话）
            guard isActive, freezeToken == token, editModel === model else { return }
            freezeSettled = true
            activeView?.editingDidFreeze(frame)
            syncEditingActivation()
            activeView?.editingStateChanged()
        }
        return true
    }

    /// 退出编辑态（重新框选 / 取消）；标注随之丢弃。画布在承载它的那个视图上卸载
    /// （多屏时活动视图可能已经切到别的屏）
    func endEditing() {
        guard editModel != nil else { return }
        freezeToken &+= 1
        editModel = nil
        selectedTool = nil
        freezeSettled = false
        editingHost?.uninstallEditing()
        editingHost = nil
    }

    /// 切换承载交互的视图：上一个视图收起自己的工具条并重画（选区框不再属于它）
    func setActiveView(_ view: SelectionView) {
        guard activeView !== view else { return }
        activeView?.abandonToolbar()
        activeView = view
        selectionDidChange()
    }

    /// 未框选、未进入编辑态且没有按住指针时，允许悬停把交互交给鼠标所在的屏
    var canFollowPointer: Bool {
        isActive && globalSelection == nil && editModel == nil && !pointerHeld
    }

    /// 各屏选区变化通知（重绘所有屏上的可见部分）
    func selectionDidChange() {
        for w in windows {
            if let v = w.contentView as? SelectionView {
                v.needsDisplay = true
            }
        }
    }

    /// 遮罩激活时，菜单快捷键只作用于遮罩（见 AnnotationCommandRouter）
    func handleMenu(_ command: MenuCommand) -> Bool {
        guard isActive else { return false }
        // 快速截屏识字模式不响应 ⌘C/⌘S 等截图动作，避免拖拽中误触发
        if purpose == .ocr { return true }
        let canvas = activeView?.canvas
        switch command {
        case .undo:
            _ = canvas?.undoAnnotationForMenu()
        case .redo:
            _ = canvas?.redoAnnotationForMenu()
        case .copy:
            // 截图工具里 ⌘C 的预期是「复制截图」；刚画完的标注总是处于选中态，
            // 若沿用主窗口「选中即复制对象」的规则，标注过之后 ⌘C 就几乎永远复制不到截图
            confirm(action: .copy)
        case .paste:
            _ = canvas?.pasteAnnotationSelection()
        case .selectAll:
            _ = canvas?.selectAllAnnotationsForMenu()
        case .save:
            confirmSpecial(kind: .save)
        }
        return true
    }

    // MARK: 内部

    private var screenFrames: [CGRect] { NSScreen.screens.map(\.frame) }

    private func captureAsync(selection: CGRect, screenFrame: CGRect,
                              completion: @escaping (CGImage?) -> Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)   // 遮罩收起后的合成器余量
            do {
                let image = try await CaptureGrabber.grab(selection: selection, onScreen: screenFrame,
                                                          showCursor: self.showCursor)
                completion(image)
            } catch {
                print("[PW-Capture] grab failed: \(error)"); fflush(stdout)
                self.lastError = L10n.t("截图失败：%@", error.localizedDescription)
                completion(nil)
            }
        }
    }

    /// 收起全部遮罩窗、复位状态（不动 completion——结果仍要投递）
    private func teardown() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        activeView = nil
        pointerHeld = false
        editingHost = nil
        editModel = nil
        selectedTool = nil
        freezeSettled = false
        freezeToken &+= 1
        isActive = false
        autoScroll = false
        NSCursor.arrow.set()
    }

    private func fire(_ result: CaptureOverlayResult) {
        let cb = completion
        completion = nil
        cb?(result)
    }
}

// MARK: - 选区视图（单屏一份；仅 active 视图承载交互，其余屏纯遮罩+选区回显）

final class SelectionView: NSView {

    enum SpecialAction { case save, ocr, gif }

    private unowned let controller: CaptureOverlayController
    private let screenFrame: CGRect
    private var isActiveView: Bool { controller.activeView === self }

    private enum Phase: Equatable {
        case idle
        case dragging(start: CGPoint)
        case selected
    }
    private var phase: Phase = .idle
    /// 本视图本地坐标选区（回显用：非 active 屏由全局选区换算）
    private var selection: CGRect = .zero
    var localSelection: CGRect { selection }
    private var dragAnchor: CropHandle?
    private var moveStart: CGPoint = .zero
    private var moveOrigin: CGRect = .zero
    private var toolbar: CaptureToolbar?
    private var toolbarPlacement: CaptureGeometry.ToolbarPlacement = .below
    /// 编辑态：标注画布（frame = 选区）与定格帧裁剪
    private(set) var canvas: AnnotationCanvasNSView?
    private var editModel: OverlayAnnotationModel?
    private var frozenCrop: CGImage?
    private var frozenCropKey: CGRect = .zero

    /// 遮罩出现前的屏幕快照（放大镜源；可能为 nil）
    private let snapshot: CGImage?
    /// 鼠标悬停的窗口（局部坐标，未确认前高亮）
    private var hoverWindowFrame: CGRect?
    /// 按下时若命中窗口，等 mouseUp 确认；拖拽超过阈值则转为自由选区
    private var pendingWindowFrame: CGRect?
    /// 编辑态下按下选区外：拖动超过阈值才丢弃选区与标注（防误触）
    private var pendingReselect = false
    private var reselectStart: CGPoint = .zero
    private var lastMousePoint: CGPoint = .zero
    private var dragStartPoint: CGPoint = .zero
    private var didDrag = false

    private let handleRadius: CGFloat = 5
    /// 编辑态下选区边线带的半宽：带内拖动 = 移动选区，其余交给画布
    private let borderBand: CGFloat = 3
    private var minSelection: CGFloat { 12 }

    init(frame: NSRect, screenFrame: CGRect, controller: CaptureOverlayController,
         snapshot: CGImage?) {
        self.screenFrame = screenFrame
        self.controller = controller
        self.snapshot = snapshot
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) 未实现")) }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var screenScale: CGFloat {
        window?.screen?.backingScaleFactor ?? 2
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited,
                                                 .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    // MARK: 窗口吸附 / 十字线

    /// 全局坐标下最靠前的普通窗口（layer 0），转成本视图局部坐标
    private func windowFrame(atGlobal point: CGPoint) -> CGRect? {
        guard let infos = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return nil }
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let myPID = ProcessInfo.processInfo.processIdentifier

        for info in infos {
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0.01,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  cgBounds.width >= minSelection, cgBounds.height >= minSelection else {
                continue
            }
            // 排除覆盖整屏的自身遮罩窗（主窗口较小，仍可选择）
            if pid == myPID,
               cgBounds.width >= screenFrame.width - 2,
               cgBounds.height >= screenFrame.height - 2 {
                continue
            }
            // CG 窗口坐标（y 向下）→ AppKit 全局坐标（y 向上）
            let appKit = CGRect(x: cgBounds.minX,
                                y: mainHeight - cgBounds.maxY,
                                width: cgBounds.width,
                                height: cgBounds.height)
            guard appKit.contains(point) else { continue }
            return CGRect(x: appKit.minX - screenFrame.minX,
                          y: appKit.minY - screenFrame.minY,
                          width: appKit.width, height: appKit.height)
                .intersection(bounds)
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        if !isActiveView {
            // 鼠标移到另一块屏且尚未框选：交互跟随鼠标（键盘焦点一并带过去）
            guard controller.canFollowPointer else { return }
            controller.setActiveView(self)
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        let p = convert(event.locationInWindow, from: nil)
        lastMousePoint = p
        // 十字线 / 放大镜 / 窗口高亮只在未确认时绘制：确认后鼠标移动不再触发全屏重绘
        // （编辑态下 draw 还要画定格帧裁剪，60~120Hz 重绘会明显卡顿）
        guard phase != .selected else { return }
        if selection.width == 0 {
            let global = window?.convertPoint(toScreen: event.locationInWindow)
                ?? NSEvent.mouseLocation
            hoverWindowFrame = windowFrame(atGlobal: global)
        } else {
            hoverWindowFrame = nil
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        // 离开本屏：清掉十字线与放大镜的锚点，否则它们会停在边缘（或留在另一块屏上）
        lastMousePoint = .zero
        hoverWindowFrame = nil
        needsDisplay = true
    }

    /// 本地选区（active 屏用自己的；其它屏从全局选区换算可见部分）
    private var displaySelection: CGRect {
        if isActiveView { return selection }
        guard let g = controller.globalSelection else { return .zero }
        // 全局 → 本地（本视图 frame 与 window frame 同源）
        let local = CGRect(x: g.minX - screenFrame.minX, y: g.minY - screenFrame.minY,
                           width: g.width, height: g.height)
        return local.intersection(bounds)
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.setFillColor(CGColor(gray: 0, alpha: 0.32))
        ctx.fill(bounds)

        // 窗口吸附高亮（未确认前）
        if phase != .selected, let hover = hoverWindowFrame ?? pendingWindowFrame,
           hover.width > 0, hover.height > 0 {
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor)
            ctx.fill(hover)
            ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(hover)
        }

        // 十字线
        if phase != .selected, lastMousePoint != .zero {
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
            ctx.setLineWidth(0.5)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: lastMousePoint.y))
            ctx.addLine(to: CGPoint(x: bounds.width, y: lastMousePoint.y))
            ctx.move(to: CGPoint(x: lastMousePoint.x, y: 0))
            ctx.addLine(to: CGPoint(x: lastMousePoint.x, y: bounds.height))
            ctx.strokePath()
        }

        // 放大镜（遮罩前的屏幕快照；失败则只有十字线）
        if phase != .selected, let snapshot, lastMousePoint != .zero {
            drawMagnifier(at: lastMousePoint, snapshot: snapshot, in: ctx)
        }

        // 快速截屏识字模式提示胶囊（未松手前在活动屏顶部显示）
        if controller.purpose == .ocr, isActiveView, phase != .selected {
            drawQuickOCRHint(in: ctx)
        }

        let sel = displaySelection
        guard sel.width > 0, sel.height > 0 else { return }

        // 挖洞：清成透明，选区透出下方实时画面。
        // 注意不能用「alpha=0 的颜色 even-odd 填充」——默认混合模式下那是空操作，选区和四周一样暗。
        ctx.clear(sel)

        // 编辑态：选区内显示定格画面的对应裁剪（y-up 上下文 draw 把位图首行放在 rect 顶部，正立）
        if isActiveView, let crop = frozenCrop(for: sel) {
            ctx.saveGState()
            let ratio = CGFloat(crop.width) / max(sel.width, 0.5)
            ctx.interpolationQuality = abs(ratio - ratio.rounded()) < 0.01 ? .none : .high
            ctx.clip(to: sel)
            ctx.draw(crop, in: sel)
            ctx.restoreGState()
        }

        // 边框
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
        ctx.setLineWidth(1.2)
        ctx.stroke(sel)

        // 句柄（仅确认后；拖拽框选中不干扰）
        if isActiveView, case .selected = phase {
            for (hp, _) in AnnotationCanvasNSView.handlePoints(sel) {
                let r = CGRect(x: hp.x - handleRadius, y: hp.y - handleRadius,
                               width: handleRadius * 2, height: handleRadius * 2)
                ctx.setFillColor(NSColor.controlAccentColor.cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: r)
            }
            // 尺寸标签（物理像素，仅 active 屏画一份）：选区上方，避开工具条
            let label = "\(Int((sel.width * screenScale).rounded())) × \(Int((sel.height * screenScale).rounded()))"
            drawSizeLabel(label, for: sel, in: ctx)
        }
    }

    /// 定格帧在当前选区上的裁剪（按选区缓存；选区变化即失效）
    private func frozenCrop(for sel: CGRect) -> CGImage? {
        guard let model = editModel, let frame = model.frozenFrame else { return nil }
        if let frozenCrop, frozenCropKey == sel { return frozenCrop }
        let rect = CaptureGeometry.pixelRect(forSelection: sel, screenSize: bounds.size,
                                             scale: model.frozenScale)
        frozenCropKey = sel
        frozenCrop = rect.width >= 1 && rect.height >= 1 ? frame.cropping(to: rect) : nil
        return frozenCrop
    }

    /// 放大镜：从遮罩前快照取光标周围 26pt 区域，像素化放大 + 颜色/坐标
    private func drawMagnifier(at point: CGPoint, snapshot: CGImage, in ctx: CGContext) {
        let scale = CGFloat(snapshot.width) / max(bounds.width, 1)
        let srcSize = CGSize(width: 26 * scale, height: 26 * scale)
        let snapshotY = CGFloat(snapshot.height) - point.y * scale
        var srcRect = CGRect(x: point.x * scale - srcSize.width / 2,
                             y: snapshotY - srcSize.height / 2,
                             width: srcSize.width, height: srcSize.height)
        let full = CGRect(x: 0, y: 0, width: CGFloat(snapshot.width),
                          height: CGFloat(snapshot.height))
        srcRect = srcRect.intersection(full)
        guard srcRect.width >= 4, srcRect.height >= 4,
              let crop = snapshot.cropping(to: srcRect) else { return }

        let loupeSize = CGSize(width: 132, height: 132)
        var origin = CGPoint(x: point.x + 22, y: point.y + 22)
        if origin.x + loupeSize.width > bounds.width - 6 {
            origin.x = point.x - loupeSize.width - 22
        }
        if origin.y + loupeSize.height > bounds.height - 6 {
            origin.y = point.y - loupeSize.height - 22
        }
        origin.x = max(6, min(origin.x, bounds.width - loupeSize.width - 6))
        origin.y = max(6, min(origin.y, bounds.height - loupeSize.height - 6))
        let loupe = CGRect(origin: origin, size: loupeSize)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6,
                      color: CGColor(gray: 0, alpha: 0.45))
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.94))
        ctx.addPath(CGPath(roundedRect: loupe, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        let inner = loupe.insetBy(dx: 3, dy: 3)
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.draw(crop, in: inner)
        ctx.restoreGState()

        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.45))
        ctx.setLineWidth(1)
        ctx.stroke(inner)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(0.8)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: inner.midX, y: inner.minY))
        ctx.addLine(to: CGPoint(x: inner.midX, y: inner.maxY))
        ctx.move(to: CGPoint(x: inner.minX, y: inner.midY))
        ctx.addLine(to: CGPoint(x: inner.maxX, y: inner.midY))
        ctx.strokePath()

        // 像素颜色 + 屏幕坐标（以左上角为原点显示，符合截图工具习惯）
        let pixelX = Int((point.x * scale).rounded())
        let pixelY = Int(snapshotY.rounded())
        let hex = PixelReader.hex(at: CGPoint(x: pixelX, y: pixelY), in: snapshot) ?? "—"
        let label = "\(Int(point.x.rounded())),\(Int((bounds.height - point.y).rounded()))  \(hex)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (label as NSString).size(withAttributes: attrs)
        var labelOrigin = CGPoint(x: loupe.minX, y: loupe.minY - textSize.height - 4)
        if labelOrigin.y < 2 { labelOrigin.y = loupe.maxY + 4 }
        let labelRect = CGRect(x: labelOrigin.x, y: labelOrigin.y,
                               width: textSize.width + 10, height: textSize.height + 4)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.7))
        ctx.addPath(CGPath(roundedRect: labelRect, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.fillPath()
        (label as NSString).draw(at: CGPoint(x: labelRect.minX + 5, y: labelRect.minY + 2),
                                 withAttributes: attrs)
    }

    /// 尺寸标签：选区上方；上方放不下或被工具条占用时改放选区内贴顶
    private func drawSizeLabel(_ text: String, for sel: CGRect, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad: CGFloat = 5
        let box = CaptureGeometry.sizeLabelFrame(selection: sel, in: bounds,
                                                 labelSize: CGSize(width: size.width + pad * 2,
                                                                   height: size.height + 4),
                                                 toolbarPlacement: toolbarPlacement)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.7))
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.fillPath()
        (text as NSString).draw(at: CGPoint(x: box.minX + pad, y: box.minY + 2),
                                 withAttributes: attrs)
    }

    /// 快速截屏识字顶部轻提示（y-up 坐标：贴近屏幕顶部）
    private func drawQuickOCRHint(in ctx: CGContext) {
        let text = L10n.t("框选区域识别文字 · 单击窗口吸附 · Esc 取消")
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 14, padY: CGFloat = 7
        let w = size.width + padX * 2
        let h = size.height + padY * 2
        let rect = CGRect(x: (bounds.width - w) / 2,
                          y: bounds.height - h - 46,
                          width: w, height: h)
        ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.85))
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.fillPath()
        (text as NSString).draw(at: CGPoint(x: rect.minX + padX, y: rect.minY + padY),
                                 withAttributes: attrs)
    }


    // MARK: 鼠标

    /// 局部坐标并钳制到本屏：拖到屏幕外时选区收边，不再跨屏
    private func localPoint(_ event: NSEvent) -> CGPoint {
        let raw = convert(event.locationInWindow, from: nil)
        return CaptureGeometry.clamp(raw, to: bounds)
    }

    /// 编辑态下选区内部交给标注画布；只有句柄与边线带（移动/缩放选区）仍由本视图直接处理
    override func hitTest(_ point: NSPoint) -> NSView? {
        if controller.isEditing, phase == .selected, selection.width > 0 {
            let p = convert(point, from: superview)
            if hitHandle(p) != nil || isOnBorderBand(p) { return self }
        }
        return super.hitTest(point)
    }

    /// 选区边线带（内外各 borderBand 点）
    private func isOnBorderBand(_ p: CGPoint) -> Bool {
        selection.insetBy(dx: -borderBand, dy: -borderBand).contains(p)
            && !selection.insetBy(dx: borderBand, dy: borderBand).contains(p)
    }

    override func mouseDown(with event: NSEvent) {
        controller.pointerHeld = true
        controller.setActiveView(self)
        // 多屏时让 ⏎ / 方向键落到有选区的那个屏
        window?.makeKey()
        window?.makeFirstResponder(self)
        let p = localPoint(event)

        // 双击 = 默认动作
        if event.clickCount >= 2, selection.width > minSelection {
            controller.performPrimary()
            return
        }

        // 点击高亮窗口：先挂起，mouseUp 未拖拽则吸附该窗口；拖拽则转自由选区
        if phase == .idle, let hover = hoverWindowFrame {
            pendingWindowFrame = hover
            dragStartPoint = p
            didDrag = false
            phase = .dragging(start: p)
            selection = .zero
            syncToController()
            needsDisplay = true
            return
        }

        switch phase {
        case .idle, .dragging:
            if let h = hitHandle(p) {
                dragAnchor = h
                phase = .selected
            } else {
                startNewDrag(at: p)
            }
        case .selected:
            if let h = hitHandle(p) {
                dragAnchor = h
            } else if selection.insetBy(dx: -6, dy: -6).contains(p) {
                // 编辑态下选区内部由画布绘制，这里只会命中边线带 → 移动选区
                moveStart = p
                moveOrigin = selection
            } else if controller.hasAnnotations {
                // 有标注时：选区外按下先挂起，拖动超过阈值才丢弃（误触不丢内容）
                pendingReselect = true
                reselectStart = p
            } else {
                startNewDrag(at: p)
            }
        }
        syncToController()
        needsDisplay = true
    }

    /// 开始新的框选（工具条随之收起；编辑态与标注一并退出）
    private func startNewDrag(at p: CGPoint) {
        controller.endEditing()
        removeToolbar()
        phase = .dragging(start: p)
        selection = CGRect(origin: p, size: .zero)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isActiveView else { return }
        let p = localPoint(event)
        if pendingReselect {
            if hypot(p.x - reselectStart.x, p.y - reselectStart.y) > 4 {
                pendingReselect = false
                startNewDrag(at: reselectStart)
            } else {
                return
            }
        }
        if pendingWindowFrame != nil {
            if hypot(p.x - dragStartPoint.x, p.y - dragStartPoint.y) > 4 {
                // 超过阈值：放弃窗口吸附，按自由选区处理
                pendingWindowFrame = nil
                hoverWindowFrame = nil
                didDrag = true
                phase = .dragging(start: dragStartPoint)
                selection = CGRect(origin: dragStartPoint, size: .zero)
            } else {
                return
            }
        }
        lastMousePoint = p
        switch phase {
        case .idle:
            break
        case .dragging(let start):
            selection = CGRect(x: min(start.x, p.x), y: min(start.y, p.y),
                               width: abs(p.x - start.x), height: abs(p.y - start.y))
        case .selected:
            if let h = dragAnchor {
                selection = AnnotationGeometry.resizedRect(selection, handle: h, to: p)
            } else if moveOrigin.width > 0 {
                selection = moveOrigin.offsetBy(dx: p.x - moveStart.x, dy: p.y - moveStart.y)
            }
            selection = CaptureGeometry.clamp(selection, to: bounds)
            // 移动/缩放选区：画布映射、定格裁剪与工具条位置实时跟随（标注锚定在内容上不动）
            updateEditingGeometry()
            layoutToolbar()
        }
        syncToController()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        // 第一句就复位：后面的 guard 与提前返回都不能让「指针按住中」卡死
        controller.pointerHeld = false
        guard isActiveView else { return }
        dragAnchor = nil
        moveOrigin = .zero

        // 编辑态下在选区外单击（未拖动）：保留选区与标注
        if pendingReselect {
            pendingReselect = false
            return
        }

        // 未拖拽的窗口点击 → 吸附整窗
        if let pending = pendingWindowFrame, !didDrag {
            pendingWindowFrame = nil
            hoverWindowFrame = nil
            didDrag = false
            let snapped = pending.intersection(bounds)
            guard snapped.width >= minSelection, snapped.height >= minSelection else {
                phase = .idle
                selection = .zero
                controller.globalSelection = nil
                needsDisplay = true
                controller.selectionDidChange()
                return
            }
            selection = snapped
            finishSelectionChange()
            if controller.autoScroll { controller.confirmScroll(); return }
            if controller.purpose == .ocr { controller.confirmQuickOCR(); return }
            showToolbar()
            needsDisplay = true
            controller.selectionDidChange()
            return
        }
        pendingWindowFrame = nil
        didDrag = false

        let normalized = CaptureGeometry.normalize(selection, minSize: minSelection)
        if normalized == .zero {
            // 过小的拖拽（或纯单击）：回待选态
            phase = .idle
            selection = .zero
            controller.globalSelection = nil
            needsDisplay = true
            controller.selectionDidChange()
            return
        }
        selection = normalized
        finishSelectionChange()
        if controller.autoScroll { controller.confirmScroll(); return }
        if controller.purpose == .ocr { controller.confirmQuickOCR(); return }
        showToolbar()
        needsDisplay = true
    }

    /// 选区几何确定（拖拽/缩放/移动结束）：对齐整数点后同步编辑视图
    private func finishSelectionChange() {
        // 1.5x 这类非整数缩放屏上，小数选区会让定格裁剪与成图重采样、与尺寸标签对不上
        selection = CGRect(x: selection.origin.x.rounded(), y: selection.origin.y.rounded(),
                           width: selection.width.rounded(), height: selection.height.rounded())
        phase = .selected
        syncToController()
        updateEditingGeometry()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:   // Esc
            controller.cancel()
        case 36, 76:   // Return / 小键盘 Enter：执行默认动作
            guard selection.width >= minSelection, selection.height >= minSelection else { return }
            if controller.autoScroll {
                controller.confirmScroll()
            } else {
                controller.performPrimary()
            }
        case 123, 124, 125, 126:   // 方向键微调选区
            guard phase == .selected else { return }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            var r = selection
            switch event.keyCode {
            case 123: r.origin.x -= step   // Left
            case 124: r.origin.x += step   // Right
            case 125: r.origin.y -= step   // Down（非翻转视图 y-up）
            default:  r.origin.y += step   // Up
            }
            selection = CaptureGeometry.clamp(r, to: bounds)
            syncToController()
            updateEditingGeometry()
            layoutToolbar()
            needsDisplay = true
        case 48:   // Tab：进入工具条按钮
            if let first = toolbar?.firstKeyView {
                window?.makeFirstResponder(first)
            }
        default:
            // 已框选但画布不持焦（刚框选完 / 选择工具时）：数字键 / C / E 在这里切工具，
            // 首次选工具即进入编辑态
            if phase == .selected, purposeAllowsEditing,
               event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
               let key = event.charactersIgnoringModifiers,
               let kind = AnnotationKind.allCases.first(where: {
                   $0.toolShortcut?.lowercased() == key.lowercased()
               }) {
                controller.selectTool(kind)
                return
            }
            super.keyDown(with: event)
        }
    }

    private var purposeAllowsEditing: Bool { controller.purpose == .capture }

    /// 本地选区 → 全局（回写 controller 供其它屏回显/抓图）
    private func syncToController() {
        if selection.width > 0 {
            controller.globalSelection = CGRect(x: screenFrame.minX + selection.minX,
                                                y: screenFrame.minY + selection.minY,
                                                width: selection.width, height: selection.height)
        } else {
            controller.globalSelection = nil
        }
    }

    // MARK: 编辑态（标注画布）

    func installEditing(_ model: OverlayAnnotationModel) {
        editModel = model
        let canvas = AnnotationCanvasNSView(frame: selection)
        canvas.model = model
        canvas.status = model.status
        canvas.captureCursor = .crosshair
        canvas.acceptsFirstMouseAlways = true
        canvas.clampsTextEditingToBounds = true
        canvas.wysiwygTextEditing = true
        model.annotationCanvasView = canvas
        model.updateMapping(selection: selection, screenSize: bounds.size)
        // 画布压在工具条下方：工具条回落到选区内贴底时仍可点
        if let toolbar {
            addSubview(canvas, positioned: .below, relativeTo: toolbar)
        } else {
            addSubview(canvas)
        }
        self.canvas = canvas
        refreshToolbar()
    }

    func uninstallEditing() {
        canvas?.removeFromSuperview()
        canvas = nil
        editModel = nil
        frozenCrop = nil
        window?.makeFirstResponder(self)
        refreshToolbar()
    }

    /// 定格帧就绪（frame == nil：抓取失败，降级为收遮罩后抓图再合成）
    func editingDidFreeze(_ frame: CGImage?) {
        guard let model = editModel else { return }
        if let frame {
            model.installFrozenFrame(frame, screenSize: bounds.size, selection: selection)
        } else {
            // 没有定格帧也要让标注落在「将来抓图」的像素坐标系上
            model.frozenScale = screenScale
            model.updateMapping(selection: selection, screenSize: bounds.size)
        }
        frozenCrop = nil
        needsDisplay = true
        restoreKeyResponder()
    }

    /// 编辑态任一状态变化（工具切换 / 标注增删 / 样式）：刷新工具条与键盘焦点
    func editingStateChanged() {
        guard editModel != nil else { refreshToolbar(); return }
        canvas?.needsDisplay = true
        refreshToolbar()
        restoreKeyResponder()
    }

    /// 编辑态把键盘焦点交给画布（工具条点击、Tab 进入按钮后都要还回来），
    /// 否则数字键 / Delete / Esc 会落在按钮上
    private func restoreKeyResponder() {
        guard let model = editModel, model.isAnnotateMode, let window else { return }
        if window.firstResponder !== canvas, !(window.firstResponder is NSTextView),
           let canvas {
            window.makeFirstResponder(canvas)
        }
    }

    /// 选区移动/缩放后：画布 frame 与像素映射跟随（标注坐标不变，仍锚定在定格帧内容上）
    private func updateEditingGeometry() {
        guard let canvas, let model = editModel else { return }
        canvas.frame = selection
        model.updateMapping(selection: selection, screenSize: bounds.size)
        frozenCrop = nil
        canvas.needsDisplay = true
    }

    // MARK: 工具条

    private func removeToolbar() {
        toolbar?.removeFromSuperview()
        toolbar = nil
    }

    /// 交互交给别的视图时收起工具条（编辑画布由控制器在承载它的视图上卸载）
    func abandonToolbar() {
        removeToolbar()
        needsDisplay = true
    }

    private func showToolbar() {
        if toolbar == nil {
            let isGIF = controller.purpose == .gif
            let bar = CaptureToolbar(showsTools: controller.purpose == .capture,
                                     finishTitle: isGIF ? L10n.t("开始录制") : L10n.t("确定"),
                                     finishSymbol: isGIF ? nil : "checkmark",
                                     finishTip: isGIF
                                        ? L10n.t("开始录制所选区域为 GIF")
                                        : L10n.t("确定：复制到剪贴板（⏎）"))
            bar.onAction = { [weak self] action in self?.handleToolbar(action) }
            addSubview(bar)
            toolbar = bar
        }
        refreshToolbar()
        layoutToolbar()
    }

    /// 工具条位置随选区实时变化（下方 → 上方 → 选区内贴底）
    private func layoutToolbar() {
        guard let bar = toolbar, phase == .selected else { return }
        bar.frame.size = bar.preferredSize
        let (rect, placement) = CaptureGeometry.toolbarFrame(selection: selection, in: bounds,
                                                             toolbarSize: bar.frame.size)
        bar.frame = rect
        toolbarPlacement = placement
        bar.needsLayout = true
    }

    /// 当前工具条渲染状态
    private func toolbarState() -> CaptureToolbarState {
        let model = editModel
        let selected = model.flatMap { m in
            m.annotations.first { $0.id == m.selectedAnnotationID }
        }
        let kind: AnnotationKind? = selected?.kind ?? controller.selectedTool
        return CaptureToolbarState(
            selectedTool: controller.selectedTool,
            canUndo: model?.canUndoAnnotation ?? false,
            canRedo: model?.canRedoAnnotation ?? false,
            showsStyleRow: model != nil && controller.selectedTool != nil && kind != .eraser,
            effectiveKind: kind,
            effectiveStyle: selected?.style ?? model?.annotationStyle ?? AnnotationStyle())
    }

    private func refreshToolbar() {
        guard let bar = toolbar else { return }
        let before = bar.frame.size
        bar.refresh(toolbarState())
        if bar.preferredSize != before {
            layoutToolbar()
            needsDisplay = true   // 尺寸标签位置取决于工具条落点
        }
    }

    private func handleToolbar(_ action: CaptureToolbarAction) {
        switch action {
        case .tool(let kind):
            controller.selectTool(kind)
        case .undo:
            editModel?.undoAnnotation()
        case .redo:
            editModel?.redoAnnotation()
        case .pin:
            controller.confirm(action: .pin)
        case .save:
            controller.confirmSpecial(kind: .save)
        case .ocr:
            controller.confirmSpecial(kind: .ocr)
        case .gif:
            controller.confirmGif()
        case .scroll:
            controller.confirmScroll()
        case .editInMainWindow:
            controller.confirm(action: .edit)
        case .cancel:
            controller.cancel()
        case .finish:
            controller.performPrimary()
        case .color(let color):
            applyColor(color)
        case .size(let value):
            applySize(value)
        }
        editModel?.annotationCanvasView?.needsDisplay = true
        toolbar?.hideTip()
        refreshToolbar()
        restoreKeyResponder()
    }

    /// 色板：改工具默认样式；选中元素时以元素自身样式为基准只改颜色
    private func applyColor(_ color: AnnotationColor) {
        guard let model = editModel else { return }
        model.annotationStyle.color = color
        if !model.selectedAnnotationIDs.isEmpty {
            model.modifySelectedAnnotations { $0.style.color = color }
            model.annotationCanvasView?.updateEditingTextStyle(model.annotationStyle)
        }
    }

    /// 三档尺寸：取值含义随工具（线宽 / 字号 / 粒度 / 浓度），选中元素同步
    private func applySize(_ value: CGFloat) {
        guard let model = editModel else { return }
        let kind = model.annotations.first { $0.id == model.selectedAnnotationID }?.kind ?? model.annotationTool
        func set(_ style: inout AnnotationStyle) {
            switch kind {
            case .text, .badge:
                style.fontSize = value
            case .mosaic:
                style.mosaicCell = Int(value)
            case .highlight:
                style.alpha = value
            default:
                style.lineWidth = value
            }
        }
        var style = model.annotationStyle
        set(&style)
        model.annotationStyle = style
        if !model.selectedAnnotationIDs.isEmpty {
            model.modifySelectedAnnotations { element in
                set(&element.style)
                AnnotationGeometry.restyleBounds(&element)
            }
            model.annotationCanvasView?.updateEditingTextStyle(model.annotationStyle)
        }
    }


    #if DEBUG
    // MARK: 调试演示（--demo-capture-ui：自动框选中央区域、进入编辑态并注入示例标注）

    func runDemoUI() {
        guard controller.isActive else { return }
        // 演示入口直接指定本视图承载交互
        controller.setActiveView(self)
        window?.makeFirstResponder(self)
        let size = CGSize(width: min(720, bounds.width * 0.5), height: min(420, bounds.height * 0.45))
        selection = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                           width: size.width, height: size.height)
        finishSelectionChange()
        showToolbar()
        needsDisplay = true
        if ProcessInfo.processInfo.arguments.contains("--demo-no-edit") { return }
        controller.selectTool(.rect)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, let model = self.editModel else { return }
            let s = model.frozenScale
            let r = self.selection
            func px(_ dx: CGFloat, _ dy: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: (r.minX + dx) * s, y: (self.bounds.height - r.maxY + dy) * s,
                       width: w * s, height: h * s)
            }
            model.annotationSession.replaceAll([
                Annotation(kind: .arrow, rect: px(40, 60, 180, 70), style: AnnotationStyle(color: .red, lineWidth: 6)),
                Annotation(kind: .rect, rect: px(320, 40, 260, 150), style: AnnotationStyle(color: .blue, lineWidth: 6)),
                Annotation(kind: .text, rect: px(60, 260, 200, 40), text: L10n.t("演示标注"),
                           style: AnnotationStyle(color: .black, fontSize: 48)),
            ])
            self.editingStateChanged()
        }
    }
    #endif

    private func hitHandle(_ p: CGPoint) -> CropHandle? {
        guard selection.width > 0 else { return nil }
        for (hp, h) in AnnotationCanvasNSView.handlePoints(selection) where hypot(p.x - hp.x, p.y - hp.y) <= handleRadius + 4 {
            return h
        }
        return nil
    }
}
