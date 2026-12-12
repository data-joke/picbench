import AppKit
import QuartzCore
import PicCore

// MARK: - 视口事件回调

enum ViewportKeyAction {
    case rotateLeft, rotateRight, flipH, flipV
    case next, prev
    case fullscreen, escape, delete, slideshow
}

@MainActor
protocol ZoomPanViewDelegate: AnyObject {
    /// 高频状态（视口状态/百分比/适应状态/内容 rect），视口直接驱动小状态对象
    func viewportStatusChanged(state: ViewState, percent: Int, contentRect: CGRect)
    func viewportNavigate(delta: Int)
    func viewportKeyAction(_ action: ViewportKeyAction)
    func viewportShowContextMenu(at point: NSPoint, in view: NSView)
    func viewportDidDropURLs(_ urls: [URL])
    func viewportDidDropImage(_ image: CGImage)
    /// 鼠标悬停像素位置（视图坐标，nil=移出）
    func viewportHover(at point: NSPoint?)
    /// ⌘+点击取色
    func viewportPickColor(at point: NSPoint)
}

// MARK: - 视口（AppKit 精确事件 + CALayer 渲染）

/// 图像视口：
/// - 滚轮以鼠标位置为锚点缩放（Windows 经典），可切换浏览器式
/// - 左键/中键拖动平移（带惯性），双击 100%↔适应
/// - 触控板捏合缩放、双指平移
final class ZoomPanNSView: NSView {

    // MARK: 配置（由 SwiftUI 侧同步）

    var interactionWheelZooms = true
    var inertiaEnabled = true
    var doubleClickAction: DoubleClickAction = .toggle100
    var isCropMode = false
    /// 贴图窗：不放大时左键拖动移动整个窗口（而非平移图片）
    var dragMovesWindow = false
    /// 贴图窗：非 key 窗口第一次点击也要直接生效
    var acceptsFirstMouseAlways = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        acceptsFirstMouseAlways || super.acceptsFirstMouse(for: event)
    }
    /// 标注模式：左键交给标注画布绘制，视口保留滚轮缩放/中键平移
    var isAnnotateMode = false
    /// 划选文字 OCR 模式：左键交给划选覆盖层，视口保留滚轮缩放/中键平移；同时让出光标区避免与 I-beam 闪烁冲突
    var isOCRSelectionMode = false {
        didSet {
            if oldValue != isOCRSelectionMode {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    /// 「适应窗口」计算时底部需扣除的 UI 高度（信息条/缩略图条遮挡区）。
    /// 高度变化（缩略图条出现 / 隐藏）后要重新布局：仍在「适应窗口」状态时自动重新适应，
    /// 否则晚出现的缩略图条会盖住图片底部。
    var fitBottomInset: CGFloat = 0 {
        didSet {
            if oldValue != fitBottomInset { needsLayout = true }
        }
    }

    weak var delegate: ZoomPanViewDelegate?

    // MARK: 状态

    private(set) var state = ViewState()
    /// 当前显示位图尺寸（像素）
    private(set) var imageSize: CGSize = .zero
    /// 当前显示位图（贴图右键复制等用）
    private(set) var currentImage: CGImage?
    private var needsInitialFit = true
    /// 「fit 锚定」：最近一次 fit() 生效时的 scale。
    /// 非 nil = 当前仍处于适应窗口状态（窗口 resize 应跟随 refit）；
    /// 任何用户缩放操作（滚轮/双击/捏合/菜单缩放）将其清空，此后 resize 不打扰用户视图。
    private var lastFitScale: CGFloat?
    /// 长图模式（适应宽度 + 滚轮纵向滚动）；切图自动退出（否则滚轮行为错乱且不可见）
    private(set) var isFitWidthMode = false {
        // didSet 对同值赋值也会触发：setImage 在 makeNSView 期间会赋 false，
        // 若无防护会在「视图构建过程中」同步发布 @Published（SwiftUI 禁止，可致窗口布局损坏）
        didSet {
            guard oldValue != isFitWidthMode else { return }
            onFitWidthChanged?(isFitWidthMode)
        }
    }
    /// 长图模式开/关回调（工具栏按钮高亮用）
    var onFitWidthChanged: ((Bool) -> Void)?
    /// 焦点保持观察者（A4：点工具栏/设置后恢复键盘焦点）
    private var focusObservers: [NSObjectProtocol] = []

    // MARK: 图层

    private let imageLayer = CALayer()

    // MARK: 交互

    private var isDragging = false
    private var lastDragPoint: NSPoint = .zero
    private var velocitySamples: [(t: CFTimeInterval, x: CGFloat, y: CGFloat)] = []
    private var momentumTimer: Timer?
    private var momentumVelocity: CGSize = .zero

    // MARK: GIF

    private var gifAnimator: GIFAnimator?

    // MARK: - 初始化

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.t("图像视口"))
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            inertiaEnabled = false
        }
        imageLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        imageLayer.contentsGravity = .resize
        if let root = layer {
            root.addSublayer(imageLayer)
        }
        registerForDraggedTypes([.fileURL, .png, .tiff])
        setupFocusKeep()
    }

    /// A4：窗口成为 key / app 激活时，若视口未持有焦点则收回（裸键 ←→ R X F 等依赖 firstResponder）
    private func setupFocusKeep() {
        let center = NotificationCenter.default
        let keyObs = center.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                        object: nil, queue: .main) { [weak self] note in
            guard let self, let window = note.object as? NSWindow, window === self.window else { return }
            guard !self.focusHeldBySibling(window) else { return }
            if !(window.firstResponder is ZoomPanNSView) {
                window.makeFirstResponder(self)
            }
        }
        let activeObs = center.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            guard let self, let window = self.window else { return }
            guard !self.focusHeldBySibling(window) else { return }
            if !(window.firstResponder is ZoomPanNSView) {
                window.makeFirstResponder(self)
            }
        }
        focusObservers = [keyObs, activeObs]
    }

    /// 标注画布、划选文字覆盖层或文本输入框持有焦点时不抢（Delete/Esc/⌘C/文字输入需作用于它们）
    private func focusHeldBySibling(_ window: NSWindow) -> Bool {
        window.firstResponder is AnnotationCanvasNSView
            || window.firstResponder is OCRSelectionNSView
            || window.firstResponder is NSTextView
    }

    deinit {
        focusObservers.forEach { NotificationCenter.default.removeObserver($0) }
        // 惯性定时器若仍在跑会永久空转（weak self 后无人失效它）
        momentumTimer?.invalidate()
        momentumTimer = nil
    }

    override var acceptsFirstResponder: Bool { true }

    /// 统一 y-down 坐标系（左上原点）：与 ZoomMath、SwiftUI 覆盖层一致。
    /// layer-backed NSView 在 isFlipped=true 时 sublayer 坐标同样 y-down，无需手动翻转。
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            window?.makeFirstResponder(self)
        }
    }

    /// 离开窗口（关闭贴图面板等）时停掉定时器与动画，防止空转 Timer 与帧内存滞留
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            stopMomentum()
            gifAnimator?.stop()
            gifAnimator = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: - 图片设置

    func setImage(_ cg: CGImage?, animatedURL: URL? = nil) {
        gifAnimator?.stop()
        gifAnimator = nil
        isFitWidthMode = false   // 长图模式是按图决定的状态，切图即退出
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let cg {
            imageSize = CGSize(width: cg.width, height: cg.height)
            imageLayer.isHidden = false
            imageLayer.contents = cg
            currentImage = cg
        } else {
            imageSize = .zero
            imageLayer.isHidden = true
            imageLayer.contents = nil
            currentImage = nil
        }
        CATransaction.commit()
        needsInitialFit = true
        if let url = animatedURL {
            let animator = GIFAnimator()
            gifAnimator = animator
            animator.start(url: url, layer: imageLayer)
        }
        needsLayout = true
        layout()
    }

    // MARK: - 状态应用

    /// 立即应用状态（平移/滚轮等连续交互路径）
    func apply(_ new: ViewState, notify: Bool = true) {
        state = new
        renderState(animated: false)
        if notify { notifyStatus() }
    }

    /// 有标注时禁用视口动画（标注画布读的是最终 viewState，动画期间图像平滑移动
    /// 而标注停在旧位置、结束瞬间跳变；直接跳到目标保证两者一致）
    var animationsEnabled = true

    /// 动画到目标状态（双击/复位等）
    func animate(to target: ViewState, duration: CFTimeInterval = 0.18) {
        state = target
        if animationsEnabled {
            renderState(animated: true, duration: duration)
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                self?.notifyStatus()
            }
        } else {
            renderState(animated: false)
            notifyStatus()
        }
    }

    /// 适应计算的可用视口（扣除底部 UI 遮挡；inset 钳制在 0~50% 视口高，防御异常上报）
    private var fitViewport: CGSize {
        let safeInset = min(max(fitBottomInset, 0), bounds.height * 0.5)
        return CGSize(width: bounds.width, height: max(bounds.height - safeInset, bounds.height * 0.4))
    }

    /// 视图层计算「适应窗口」
    var fitStateHere: ViewState {
        ZoomMath.fitState(imageSize: imageSize, viewport: fitViewport, rotation: state.rotation,
                          flipH: state.flipH, flipV: state.flipV)
    }

    var currentFitScale: CGFloat {
        ZoomMath.fitScale(imageSize: imageSize, viewport: fitViewport, rotation: state.rotation)
    }

    var isAtFit: Bool {
        imageSize != .zero && abs(state.scale - currentFitScale) < max(0.01, currentFitScale * 0.02)
    }

    func fit(animated: Bool) {
        let target = fitStateHere
        if animated {
            animate(to: target)
        } else {
            apply(target)
        }
        lastFitScale = target.scale
    }

    func actualSize() {
        userTookOver()
        var target = state
        target.scale = 1
        // 以有效视口（扣底部 UI）居中
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        target.offset = CGPoint(x: (fitViewport.width - d.width) / 2, y: (fitViewport.height - d.height) / 2)
        animate(to: target)
    }

    func zoomStep(_ factor: CGFloat, anchor: NSPoint? = nil, animated: Bool = false) {
        userTookOver()
        let a = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let next = ZoomMath.zoomed(state: state, targetScale: state.scale * factor, anchor: a, imageSize: imageSize)
        if animated { animate(to: next) } else { apply(next) }
    }

    func setZoomPercent(_ percent: Int) {
        userTookOver()
        var next = state
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        let s = ZoomMath.clampScale(CGFloat(percent) / 100)
        // 保持当前视图中心
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let relX = (center.x - state.offset.x) / (d.width * state.scale)
        let relY = (center.y - state.offset.y) / (d.height * state.scale)
        next.scale = s
        next.offset = CGPoint(x: center.x - relX * d.width * s, y: center.y - relY * d.height * s)
        animate(to: next)
    }

    /// 双击行为
    func handleDoubleClick(at point: NSPoint) {
        switch doubleClickAction {
        case .noneAction: return
        case .toggle100, .toggle2x:
            userTookOver()
            let targetScale: CGFloat
            if isAtFit {
                targetScale = doubleClickAction == .toggle100 ? 1.0 : 2.0
            } else {
                targetScale = currentFitScale
            }
            let next = ZoomMath.zoomed(state: state, targetScale: targetScale, anchor: point, imageSize: imageSize)
            animate(to: next)
        }
    }

    /// 用户手动缩放 → 脱离 fit 态与长图模式（此后窗口 resize 不再强制 refit；
    /// 此前长图模式被 0/1/双击等命令打断后残留，resize 又跳回适应宽度）
    private func userTookOver() {
        lastFitScale = nil
        if isFitWidthMode { isFitWidthMode = false }
    }

    // MARK: - 渲染

    /// 视图坐标（左上原点 y-down）→ CALayer y-up 坐标转换后应用
    private func renderState(animated: Bool, duration: CFTimeInterval = 0.18) {
        guard imageSize != .zero else { return }
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        let w = d.width * state.scale
        let h = d.height * state.scale
        let centerTopLeft = CGPoint(x: state.offset.x + w / 2, y: state.offset.y + h / 2)

        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        imageLayer.bounds = CGRect(x: 0, y: 0, width: imageSize.width, height: imageSize.height)
        // isFlipped=true → sublayer y-down：position 直接用 y-down 中心点
        imageLayer.position = centerTopLeft
        var t = CATransform3DMakeScale(state.scale, state.scale, 1)
        // y-down 坐标系中，正角度 = 视觉顺时针
        t = CATransform3DRotate(t, state.rotation.radians, 0, 0, 1)
        if state.flipH { t = CATransform3DScale(t, -1, 1, 1) }
        if state.flipV { t = CATransform3DScale(t, 1, -1, 1) }
        imageLayer.transform = t
        CATransaction.commit()
        // 视图背景的透明棋盘格按 state 绘制，须随平移/缩放重绘（此前留在旧位置）
        needsDisplay = true
    }

    private func notifyStatus() {
        guard imageSize != .zero else { return }
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        let rect = CGRect(x: state.offset.x, y: state.offset.y,
                          width: d.width * state.scale, height: d.height * state.scale)
        delegate?.viewportStatusChanged(state: state, percent: state.zoomPercent, contentRect: rect)
    }

    // MARK: - 布局（窗口尺寸变化时保持适应/正确通知）

    override func layout() {
        super.layout()
        if needsInitialFit {
            needsInitialFit = false
            fit(animated: false)
        } else if isFitWidthMode {
            applyFitWidth()
        } else if lastFitScale != nil {
            // 仍处于适应窗口状态：窗口尺寸变化（最大化/拉伸/侧栏开关）时实时跟随
            fit(animated: false)
        } else {
            notifyStatus()
        }
    }

    // MARK: 长图模式（适应宽度 + 滚轮纵向滚动，W 切换）

    func toggleFitWidth() {
        isFitWidthMode.toggle()
        if isFitWidthMode {
            applyFitWidth()
            lastFitScale = nil
        } else {
            fit(animated: true)
        }
    }

    /// 裁剪/其他模式接管时退出长图模式（否则裁剪模式下无法滚动，句柄远在屏外）
    func exitFitWidthIfActive() {
        guard isFitWidthMode else { return }
        isFitWidthMode = false
        fit(animated: false)
    }

    private func applyFitWidth() {
        guard imageSize != .zero, bounds.width > 0 else { return }
        var t = state
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        t.scale = bounds.width / d.width
        t.offset.x = 0
        t.offset.y = 0   // 长图从顶部开始
        apply(t)
    }

    /// 长图模式纵向滚动（clamp 到内容范围：顶 0，底 viewportH - contentH；短于视口时居中）
    private func fitWidthScroll(_ dy: CGFloat) {
        guard imageSize != .zero else { return }
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        let contentH = d.height * state.scale
        var t = state
        if contentH > bounds.height {
            t.offset.y = min(0, max(bounds.height - contentH, t.offset.y - dy))
        } else {
            t.offset.y = (bounds.height - contentH) / 2
        }
        apply(t)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: - 滚轮

    override func scrollWheel(with event: NSEvent) {
        guard !isCropMode, imageSize != .zero else { return }
        // 长图模式：滚轮=纵向滚动（⌘+滚轮仍可缩放；滚动钳制在内容范围内）
        let mods0 = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if isFitWidthMode, !mods0.contains(.command), !mods0.contains(.control) {
            if event.scrollingDeltaY != 0 {
                fitWidthScroll(event.scrollingDeltaY)
            }
            return
        }
        let mods = mods0
        let hasCmd = mods.contains(.command) || mods.contains(.control)
        let hasShift = mods.contains(.shift)
        let isTrackpad = event.phase != [] || event.momentumPhase != []
        let anchor = convert(event.locationInWindow, from: nil)
        let overflow = contentOverflows()

        // 决定行为（Shift+鼠标滚轮=水平平移，须先于缩放分支——PRD 映射表）
        if hasShift && !isTrackpad && !hasCmd {
            // —— Shift+滚轮：水平平移
            panBy(dx: -event.scrollingDeltaY * 3, dy: 0)
        } else if hasCmd || (interactionWheelZooms && !isTrackpad) {
            // —— 缩放（鼠标滚轮 或 Cmd/Ctrl+滚轮）
            // 鼠标滚轮按档缩放；触控板（Cmd+双指）按像素平滑缩放
            guard event.scrollingDeltaY != 0 else { return }
            let factor: CGFloat
            if isTrackpad {
                factor = min(max(pow(1.0035, event.scrollingDeltaY), 0.85), 1.18)
            } else {
                factor = event.scrollingDeltaY > 0 ? 1.2 : 1 / 1.2
            }
            guard factor != 1 else { return }
            zoomStep(factor, anchor: anchor)
        } else if isTrackpad {
            // —— 触控板双指：平移（含惯性事件）
            panBy(dx: event.scrollingDeltaX, dy: -event.scrollingDeltaY)
            if event.momentumPhase == .ended || event.phase == .ended {
                settleAfterPan()
            }
        } else if overflow {
            // —— 浏览器式：放大状态下滚轮滚动
            panBy(dx: 0, dy: -event.scrollingDeltaY * 3)
        } else {
            // —— 浏览器式：适应状态下滚轮翻页（下=下一张）
            let delta = event.scrollingDeltaY < 0 ? 1 : -1
            delegate?.viewportNavigate(delta: delta)
        }
    }

    private func contentOverflows() -> Bool {
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        return d.width * state.scale > bounds.width + 1 || d.height * state.scale > bounds.height + 1
    }

    private func panBy(dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0 else { return }
        let next = ZoomMath.panned(state: state, translation: CGSize(width: dx, height: dy))
        apply(next)
    }

    private func settleAfterPan() {
        // 用 fit 对齐的有效视口（否则 fit 态单击后图片会向下滑半个 inset——曾实测下坠）
        guard let snapped = ZoomMath.snappedOffset(state: state, viewport: fitViewport, imageSize: imageSize) else {
            return
        }
        var target = state
        target.offset = snapped
        animate(to: target)
    }

    // MARK: - 鼠标拖动平移

    override func mouseDown(with event: NSEvent) {
        // ⌘+点击：任何模式下取色（复制 HEX）
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            let p = convert(event.locationInWindow, from: nil)
            delegate?.viewportPickColor(at: p)
            return
        }
        guard !isCropMode, !isAnnotateMode, !isOCRSelectionMode, imageSize != .zero else { return }
        if event.clickCount == 2 {
            let p = convert(event.locationInWindow, from: nil)
            handleDoubleClick(at: p)
            return
        }
        // 贴图窗：图片未超出视口时，拖动移动窗口（放大后仍拖动平移图片）
        if dragMovesWindow, !contentOverflows() {
            stopMomentum()
            window?.performDrag(with: event)
            return
        }
        stopMomentum()
        // 点击视口收回键盘焦点（此前必须切走 App 再切回才能恢复裸键）
        if window?.firstResponder !== self, !(window?.firstResponder is NSTextView) {
            window?.makeFirstResponder(self)
        }
        isDragging = true
        lastDragPoint = convert(event.locationInWindow, from: nil)
        velocitySamples.removeAll()
        velocitySamples.append((CACurrentMediaTime(), lastDragPoint.x, lastDragPoint.y))
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - lastDragPoint.x
        let dy = p.y - lastDragPoint.y
        lastDragPoint = p
        velocitySamples.append((CACurrentMediaTime(), p.x, p.y))
        if velocitySamples.count > 16 { velocitySamples.removeFirst() }
        panBy(dx: dx, dy: dy)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        if !isOCRSelectionMode && !isAnnotateMode {
            NSCursor.openHand.set()
        }
        // 计算松手速度（近 90ms 样本）
        let now = CACurrentMediaTime()
        let recent = velocitySamples.filter { now - $0.t < 0.09 }
        if inertiaEnabled, recent.count >= 2,
           let first = recent.first, let last = recent.last,
           last.t > first.t {
            let dt = CGFloat(last.t - first.t)
            let vx = (last.x - first.x) / dt
            let vy = (last.y - first.y) / dt
            let speed = hypot(vx, vy)
            if speed > 250, contentOverflows() {
                startMomentum(vx: vx, vy: vy)
                return
            }
        }
        settleAfterPan()
    }

    private func startMomentum(vx: CGFloat, vy: CGFloat) {
        momentumVelocity = CGSize(width: vx, height: vy)
        momentumTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.momentumTick()
        }
    }

    private func momentumTick() {
        let dt: CGFloat = 1.0 / 60.0
        panBy(dx: momentumVelocity.width * dt, dy: momentumVelocity.height * dt)
        momentumVelocity.width *= 0.93
        momentumVelocity.height *= 0.93
        if hypot(momentumVelocity.width, momentumVelocity.height) < 30 {
            stopMomentum()
            settleAfterPan()
        }
    }

    private func stopMomentum() {
        momentumTimer?.invalidate()
        momentumTimer = nil
    }

    // 中键拖动
    override func otherMouseDown(with event: NSEvent) {
        guard !isCropMode else { return }
        if event.buttonNumber == 2 {
            stopMomentum()
            isDragging = true
            lastDragPoint = convert(event.locationInWindow, from: nil)
            velocitySamples.removeAll()
        }
    }

    override func otherMouseDragged(with event: NSEvent) {
        mouseDragged(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        mouseUp(with: event)
    }

    // 右键菜单
    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        delegate?.viewportShowContextMenu(at: p, in: self)
    }

    // MARK: - 触控板手势

    override func magnify(with event: NSEvent) {
        guard !isCropMode, imageSize != .zero else { return }
        let anchor = convert(event.locationInWindow, from: nil)
        let factor = min(max(1 + event.magnification, 0.8), 1.25)
        zoomStep(factor, anchor: anchor)
    }

    override func smartMagnify(with event: NSEvent) {
        guard !isCropMode, imageSize != .zero else { return }
        let p = convert(event.locationInWindow, from: nil)
        handleDoubleClick(at: p)
    }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        guard !isCropMode else {
            super.keyDown(with: event)
            return
        }
        let key = event.charactersIgnoringModifiers ?? ""
        if key == " " {
            delegate?.viewportKeyAction(event.modifierFlags.contains(.shift) ? .prev : .next)
            return
        }
        switch key {
        case "r", "R":
            delegate?.viewportKeyAction(.rotateRight)
        case "l", "L":
            delegate?.viewportKeyAction(.rotateLeft)
        case "x", "X":
            delegate?.viewportKeyAction(.flipH)
        case "y", "Y":
            delegate?.viewportKeyAction(.flipV)
        case "f", "F":
            delegate?.viewportKeyAction(.fullscreen)
        case "w", "W":
            toggleFitWidth()
        case "0":
            fit(animated: true)
        case "1":
            actualSize()
        case "+", "=":
            zoomStep(1.25, animated: true)
        case "-", "_":
            zoomStep(1 / 1.25, animated: true)
        case "\u{1b}": // Escape：长图模式先退出（否则只能再按一次 W 猜回来）
            if isFitWidthMode {
                toggleFitWidth()
                return
            }
            delegate?.viewportKeyAction(.escape)
        case "\u{7f}", "\u{f728}": // Delete / Fn+Delete
            delegate?.viewportKeyAction(.delete)
        case "\u{f702}": // ←
            delegate?.viewportKeyAction(.prev)
        case "\u{f703}": // →
            delegate?.viewportKeyAction(.next)
        case "\u{f700}": // ↑
            zoomStep(1.25, animated: true)
        case "\u{f701}": // ↓
            zoomStep(1 / 1.25, animated: true)
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: 光标与悬停

    override func resetCursorRects() {
        if !isOCRSelectionMode {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = hoverTrackingArea {
            removeTrackingArea(area)
        }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        delegate?.viewportHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        delegate?.viewportHover(at: nil)
    }

    // MARK: - 拖放

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if loadDraggedURLs(sender) != nil || loadDraggedImage(sender) != nil {
            return .copy
        }
        return []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let urls = loadDraggedURLs(sender) {
            delegate?.viewportDidDropURLs(urls)
            return true
        }
        if let image = loadDraggedImage(sender) {
            delegate?.viewportDidDropImage(image)
            return true
        }
        return false
    }

    private func loadDraggedURLs(_ sender: NSDraggingInfo) -> [URL]? {
        guard let items = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                               options: [.urlReadingFileURLsOnly: true]) else { return nil }
        let urls = items.compactMap { $0 as? URL }
        let interesting = urls.filter { url in
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return true }
            return ImageFormat.isSupported(url: url)
        }
        return interesting.isEmpty ? nil : interesting
    }

    private func loadDraggedImage(_ sender: NSDraggingInfo) -> CGImage? {
        guard let data = sender.draggingPasteboard.data(forType: .png)
                ?? sender.draggingPasteboard.data(forType: .tiff) else { return nil }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    // MARK: - 绘制（背景 + 透明区棋盘格）

    private static let checkerLight: NSColor = {
        NSColor(patternImage: makeChecker(a: NSColor(calibratedWhite: 1.0, alpha: 1),
                                          b: NSColor(calibratedWhite: 0.90, alpha: 1)))
    }()

    private static let checkerDark: NSColor = {
        NSColor(patternImage: makeChecker(a: NSColor(calibratedWhite: 0.24, alpha: 1),
                                          b: NSColor(calibratedWhite: 0.18, alpha: 1)))
    }()

    private static func makeChecker(a: NSColor, b: NSColor) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let img = NSImage(size: size)
        img.lockFocus()
        a.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        b.setFill()
        NSRect(x: 0, y: 8, width: 8, height: 8).fill()
        NSRect(x: 8, y: 0, width: 8, height: 8).fill()
        img.unlockFocus()
        return img
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = isDarkAppearance
        // 整体底色（isFlipped=true → draw 坐标同样 y-down）
        NSColor(calibratedWhite: dark ? 0.13 : 0.93, alpha: 1).setFill()
        bounds.fill()
        // 图像区域棋盘格（提示透明）
        guard imageSize != .zero else { return }
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        let rect = CGRect(x: state.offset.x, y: state.offset.y,
                          width: d.width * state.scale, height: d.height * state.scale)
        (dark ? Self.checkerDark : Self.checkerLight).setFill()
        rect.fill()
    }
}
