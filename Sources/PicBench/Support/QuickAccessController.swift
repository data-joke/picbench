import AppKit
import PicCore

/// 截图/长截图/GIF 完成后的 Quick Access 浮层。
/// 只保留当前一次结果的会话内存，不落盘、不做历史列表。
@MainActor
final class QuickAccessController {

    static let shared = QuickAccessController()

    enum Kind {
        case screenshot
        case gif
        case scroll
    }

    struct Content {
        let image: CGImage
        let kind: Kind
        let fileURL: URL?
        let region: CGRect?
        let onCopy: () -> Void
        let onSave: () -> Void
        let onPin: (() -> Void)?
        let onEdit: () -> Void
        let onOCR: (() -> Void)?
    }

    private var panel: NSPanel?
    private var hideTimer: Timer?
    private var content: Content?

    private init() {}

    func show(_ content: Content, duration: TimeInterval) {
        dismiss()
        self.content = content
        buildPanel(content)
        guard let panel else { return }
        position(panel: panel, region: content.region)
        panel.orderFrontRegardless()
        scheduleHide(after: max(1.5, duration))
    }

    func dismiss() {
        hideTimer?.invalidate()
        hideTimer = nil
        content = nil
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: 面板

    private func buildPanel(_ content: Content) {
        let size = CGSize(width: 480, height: 118)
        let panel = QuickAccessPanel(contentRect: NSRect(origin: .zero, size: size),
                                    styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor

        // 缩略图
        let thumb = NSImageView(frame: NSRect(x: 12, y: 22, width: 104, height: 74))
        thumb.image = NSImage(cgImage: content.image,
                              size: NSSize(width: content.image.width, height: content.image.height))
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 7
        thumb.layer?.masksToBounds = true
        thumb.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        container.addSubview(thumb)

        // 标题
        let title = NSTextField(labelWithString: title(for: content))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 128, y: 82, width: 330, height: 20)
        container.addSubview(title)

        let subtitle = NSTextField(labelWithString: subtitle(for: content))
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.frame = NSRect(x: 128, y: 62, width: 330, height: 18)
        container.addSubview(subtitle)

        // 按钮行
        var buttons: [(String, String, Selector)] = [
            (L10n.t("复制"), "doc.on.doc", #selector(actCopy)),
            (L10n.t("保存"), "square.and.arrow.down", #selector(actSave))
        ]
        if content.onPin != nil { buttons.append((L10n.t("贴图"), "pin", #selector(actPin))) }
        buttons.append((L10n.t("编辑"), "pencil.tip", #selector(actEdit)))
        if content.onOCR != nil { buttons.append((L10n.t("OCR"), "text.viewfinder", #selector(actOCR))) }

        var x: CGFloat = 128
        for (label, symbol, action) in buttons {
            let button = NSButton(title: " \(label)", target: self, action: action)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageLeading
            button.sizeToFit()
            button.frame.origin = CGPoint(x: x, y: 20)
            button.setAccessibilityLabel(label)
            container.addSubview(button)
            x += button.frame.width + 6
        }

        // 关闭
        let close = NSButton(title: "", target: self, action: #selector(actClose))
        close.bezelStyle = .circular
        close.controlSize = .small
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L10n.t("关闭"))
        close.frame = NSRect(x: size.width - 32, y: size.height - 32, width: 22, height: 22)
        close.setAccessibilityLabel(L10n.t("关闭"))
        container.addSubview(close)

        let hover = HoverView(frame: container.bounds)
        hover.autoresizingMask = [.width, .height]
        hover.onEnter = { [weak self] in self?.pauseHide() }
        hover.onExit = { [weak self] in self?.resumeHide() }
        container.addSubview(hover)

        panel.contentView = container
        self.panel = panel
    }

    private func title(for content: Content) -> String {
        switch content.kind {
        case .screenshot: return L10n.t("截图完成")
        case .gif: return L10n.t("GIF 录制完成")
        case .scroll: return L10n.t("长截图完成")
        }
    }

    private func subtitle(for content: Content) -> String {
        let w = content.image.width, h = content.image.height
        switch content.kind {
        case .screenshot: return "\(w) × \(h)"
        case .gif:
            let size = content.fileURL.flatMap {
                (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int64) ?? 0
            } ?? 0
            return "\(w) × \(h) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
        case .scroll: return "\(w) × \(h)"
        }
    }

    private func position(panel: NSPanel, region: CGRect?) {
        let anchor = region.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let frame = panel.frame
        let origin = CGPoint(x: visible.maxX - frame.width - 20,
                             y: visible.minY + 20)
        panel.setFrameOrigin(origin)
    }

    private func scheduleHide(after duration: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
        if let hideTimer { RunLoop.main.add(hideTimer, forMode: .common) }
    }

    private func pauseHide() {
        hideTimer?.invalidate()
        hideTimer = nil
    }

    private func resumeHide() {
        scheduleHide(after: 2)
    }

    // MARK: 动作

    @objc private func actCopy() { content?.onCopy(); dismiss() }
    @objc private func actSave() { content?.onSave(); dismiss() }
    @objc private func actPin() { content?.onPin?(); dismiss() }
    @objc private func actEdit() { content?.onEdit(); dismiss() }
    @objc private func actOCR() { content?.onOCR?(); dismiss() }
    @objc private func actClose() { dismiss() }
}

/// 非激活浮层但可成为 key：保证按钮可点击
private final class QuickAccessPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 透明悬停层：暂停/恢复自动消失（不拦截按钮点击）
private final class HoverView: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // 让点击穿透到按钮

    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}
