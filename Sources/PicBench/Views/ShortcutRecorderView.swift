import AppKit
import PicCore
import SwiftUI

/// 快捷键录制控件：点击后按下新组合键；Esc 取消。
struct ShortcutRecorderView: NSViewRepresentable {
    var spec: ShortcutSpec
    /// 开始录制（父视图暂停全局热键）
    var onStart: () -> Void
    /// 提交新组合；返回 nil = 成功并结束录制，返回文案 = 失败并保持录制
    var onCommit: (ShortcutSpec) -> String?
    /// 取消录制（父视图恢复旧热键）
    var onCancel: () -> Void

    func makeNSView(context: Context) -> ShortcutRecorderNSView {
        let view = ShortcutRecorderNSView()
        configure(view)
        view.spec = spec
        return view
    }

    func updateNSView(_ nsView: ShortcutRecorderNSView, context: Context) {
        configure(nsView)
        if nsView.spec != spec {
            nsView.spec = spec
        }
    }

    static func dismantleNSView(_ nsView: ShortcutRecorderNSView, coordinator: ()) {
        nsView.cancelIfRecording()
    }

    private func configure(_ view: ShortcutRecorderNSView) {
        view.onStart = onStart
        view.onCommit = onCommit
        view.onCancel = onCancel
    }
}

final class ShortcutRecorderNSView: NSView {
    var spec: ShortcutSpec = .defaultCapture {
        didSet { needsDisplay = true; updateAccessibility() }
    }
    var onStart: (() -> Void)?
    var onCommit: ((ShortcutSpec) -> String?)?
    var onCancel: (() -> Void)?

    private(set) var isRecording = false
    private var isHovering = false
    private var windowObservers: [NSObjectProtocol] = []

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 150, height: 28))
        wantsLayer = true
        setAccessibilityRole(.button)
        updateAccessibility()
    }

    required init?(coder: NSCoder) {
        fatalError(L10n.t("init(coder:) 未实现"))
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        path.fill()

        let border: NSColor
        if isRecording {
            border = .controlAccentColor
        } else if isHovering {
            border = .controlAccentColor.withAlphaComponent(0.6)
        } else {
            border = .separatorColor
        }
        border.setStroke()
        path.lineWidth = isRecording ? 2 : 1
        path.stroke()

        let text = isRecording ? L10n.t("按下组合键…") : spec.displayString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: isRecording ? NSColor.secondaryLabelColor : NSColor.labelColor
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let origin = NSPoint(x: bounds.midX - size.width / 2,
                             y: bounds.midY - size.height / 2)
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: 鼠标 / 键盘

    override func mouseDown(with event: NSEvent) {
        guard !isRecording else { return }
        startRecording()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self,
                                       userInfo: nil))
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 {          // Esc：取消
            cancelRecording()
            return
        }
        let candidate = ShortcutSpec.from(event: event)
        if let _ = onCommit?(candidate) {
            // 校验/注册失败：保持录制，错误文案由设置页展示
            NSSound.beep()
            return
        }
        spec = candidate                   // 成功时先本地刷新，避免等待 SwiftUI 下一帧
        finishRecording()
    }

    override func resignFirstResponder() -> Bool {
        if isRecording {
            cancelRecording()
        }
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelIfRecording()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
        guard let window else { return }
        // 窗口关闭 / 失去 key（切到别的 App）时结束录制，避免全局热键一直暂停
        let close = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            self?.cancelIfRecording()
        }
        let resign = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            self?.cancelIfRecording()
        }
        windowObservers = [close, resign]
    }

    deinit {
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func cancelIfRecording() {
        guard isRecording else { return }
        cancelRecording()
    }

    // MARK: 状态

    private func startRecording() {
        isRecording = true
        window?.makeFirstResponder(self)
        needsDisplay = true
        updateAccessibility()
        onStart?()
    }

    private func finishRecording() {
        isRecording = false
        needsDisplay = true
        updateAccessibility()
    }

    private func cancelRecording() {
        isRecording = false
        needsDisplay = true
        updateAccessibility()
        onCancel?()
    }

    private func updateAccessibility() {
        setAccessibilityLabel(L10n.t("截图快捷键"))
        setAccessibilityValue(isRecording ? L10n.t("录制中") : spec.displayString)
    }
}
