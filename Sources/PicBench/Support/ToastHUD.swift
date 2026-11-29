import AppKit

/// 全局轻量提示浮层：菜单栏常驻模式下主窗口通常隐藏，窗口内 toast 不可见。
/// 非激活、忽略鼠标、跨 Space、不参与截图/录屏。
@MainActor
final class ToastHUD {

    static let shared = ToastHUD()

    private var panel: NSPanel?
    private var label: NSTextField?
    private var hideTimer: Timer?
    private var countdownTimer: Timer?
    private var countdownRemaining = 0
    private var countdownCompletion: (() -> Void)?
    /// 展示代次：淡出完成时若已有新 toast，不能把新面板 orderOut
    private var presentationID = 0

    private init() {}

    /// 显示一条提示；重复调用会替换当前内容并重新计时。
    func show(_ message: String, duration: TimeInterval = 1.8) {
        guard !message.isEmpty else { return }
        presentationID &+= 1
        ensurePanel()
        label?.stringValue = message
        resizeToFit()
        position()
        if let panel {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
        announce(message)
        scheduleHide(after: duration)
    }

    /// 延时截图倒计时：显示 3→2→1，结束后回调。
    func showCountdown(seconds: Int, completion: @escaping () -> Void) {
        countdownTimer?.invalidate()
        countdownCompletion = completion
        countdownRemaining = max(1, seconds)
        show(countdownText(countdownRemaining), duration: 1.2)
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                self.countdownRemaining -= 1
                if self.countdownRemaining > 0 {
                    self.show(self.countdownText(self.countdownRemaining), duration: 1.2)
                } else {
                    timer.invalidate()
                    self.countdownTimer = nil
                    let done = self.countdownCompletion
                    self.countdownCompletion = nil
                    self.show(L10n.t("开始截图"), duration: 0.6)
                    done?()
                }
            }
        }
        if let timer = countdownTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownCompletion = nil
        guard let panel else { return }
        let id = presentationID
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, self.presentationID == id else { return }
                panel?.orderOut(nil)
            }
        }
    }

    // MARK: 私有

    private func countdownText(_ seconds: Int) -> String {
        L10n.isEnglish ? "Screenshot in \(seconds)…" : L10n.t("%d 秒后截图…", seconds)
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 34),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.sharingType = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false

        let container = NSView(frame: p.contentRect(forFrameRect: p.frame))
        container.wantsLayer = true
        container.layer?.backgroundColor = CGColor(gray: 0.08, alpha: 0.92)
        container.layer?.cornerRadius = 9
        container.layer?.masksToBounds = true

        let text = NSTextField(labelWithString: "")
        text.font = .systemFont(ofSize: 13, weight: .medium)
        text.textColor = .white
        text.alignment = .center
        text.lineBreakMode = .byTruncatingTail
        container.addSubview(text)

        p.contentView = container
        panel = p
        label = text
    }

    private func resizeToFit() {
        guard let panel, let label else { return }
        let maxWidth: CGFloat = 460
        let textSize = label.sizeThatFits(CGSize(width: maxWidth - 32, height: 200))
        let width = min(maxWidth, max(140, textSize.width + 32))
        let height = max(34, textSize.height + 16)
        var frame = panel.frame
        frame.size = CGSize(width: width, height: height)
        panel.setFrame(frame, display: false)
        label.frame = CGRect(x: 16, y: (height - textSize.height) / 2,
                             width: width - 32, height: textSize.height)
    }

    private func position() {
        guard let panel else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let frame = panel.frame
        let origin = CGPoint(x: visible.midX - frame.width / 2,
                             y: visible.maxY - frame.height - 12)
        panel.setFrameOrigin(origin)
    }

    private func scheduleHide(after duration: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.hide()
            }
        }
        if let timer = hideTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func announce(_ message: String) {
        guard let panel else { return }
        NSAccessibility.post(
            element: panel,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }
}
