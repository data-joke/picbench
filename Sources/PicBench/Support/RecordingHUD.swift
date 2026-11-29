import AppKit
import PicCore

// MARK: - GIF 录制 HUD（选区红框 + 顶部控制条：计时/停止/取消）

final class RecordingHUD {

    private var borderWindow: NSWindow?
    private var controlWindow: NSWindow?

    /// 显示红框与控制条（region：AppKit 全局坐标）
    /// - stopAction/cancelAction/cancelHandled 均在主线程回调
    func show(region: CGRect,
              stopAction: @escaping () -> Void,
              cancelAction: @escaping () -> Void) {
        dismiss()

        // 红框（不接收鼠标：录制期间不挡用户操作其他软件）
        let borderFrame = region.insetBy(dx: -2, dy: -2)
        let border = NSWindow(contentRect: borderFrame,
                              styleMask: [.borderless], backing: .buffered, defer: false)
        border.level = .floating
        border.isOpaque = false
        border.backgroundColor = .clear
        border.ignoresMouseEvents = true
        border.hasShadow = false
        border.sharingType = .none          // 双保险：不被 ScreenCaptureKit 拍入
        border.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        border.contentView = RedBorderView(frame: NSRect(origin: .zero, size: borderFrame.size))
        border.setFrame(borderFrame, display: true)
        border.orderFrontRegardless()
        borderWindow = border

        // 控制条（可点击；红色录制点 + 计时 + 红色停止 + 取消）
        let barSize = CGSize(width: 316, height: 40)
        let bar = NSWindow(contentRect: NSRect(origin: .zero, size: barSize),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.level = .floating
        bar.isOpaque = false
        bar.backgroundColor = .clear
        bar.hasShadow = false
        bar.sharingType = .none
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let control = RecordingControlBar(frame: NSRect(origin: .zero, size: barSize))
        control.onStop = stopAction
        control.onCancel = cancelAction
        bar.contentView = control
        bar.setFrameOrigin(Self.controlBarOrigin(region: region, size: barSize))
        bar.orderFrontRegardless()
        controlWindow = bar
    }

    /// 控制条优先放在选区外；全屏选区无外部空间时退到屏幕顶部（依赖 sharingType/排除窗口机制）。
    private static func controlBarOrigin(region: CGRect, size: CGSize) -> CGPoint {
        let screen = NSScreen.screens.first {
            $0.frame.contains(CGPoint(x: region.midX, y: region.midY))
        } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let gap: CGFloat = 14

        func clamped(_ origin: CGPoint) -> CGPoint {
            CGPoint(x: min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4),
                    y: min(max(origin.y, visible.minY + 4), visible.maxY - size.height - 4))
        }
        func fitsOutside(_ origin: CGPoint) -> Bool {
            let f = CGRect(origin: origin, size: size)
            return !f.intersects(region.insetBy(dx: -2, dy: -2))
        }

        let candidates = [
            CGPoint(x: region.midX - size.width / 2, y: region.maxY + gap),
            CGPoint(x: region.midX - size.width / 2, y: region.minY - gap - size.height),
            CGPoint(x: region.maxX + gap, y: region.midY - size.height / 2),
            CGPoint(x: region.minX - gap - size.width, y: region.midY - size.height / 2)
        ].map(clamped)
        if let origin = candidates.first(where: fitsOutside) { return origin }

        // 全屏选区：屏幕顶部居中；录制时由 sharingType + SCK 排除窗口保证不入镜
        return clamped(CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 8))
    }

    /// 计时刷新（elapsed 秒；已编码字节数）
    func update(elapsed: Double, bytes: Int64) {
        guard let control = controlWindow?.contentView as? RecordingControlBar else { return }
        control.setStats(elapsed: elapsed, bytes: bytes)
    }

    func dismiss() {
        borderWindow?.orderOut(nil)
        controlWindow?.orderOut(nil)
        borderWindow = nil
        controlWindow = nil
    }
}

/// 红色描边（4pt 红框 + 轻微呼吸动画提示录制中）
private final class RedBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 0.95))
        ctx.setLineWidth(4)
        ctx.stroke(bounds.insetBy(dx: 2, dy: 2))
        // 四角加重
        ctx.setLineWidth(6)
        let l: CGFloat = 18
        let b = bounds.insetBy(dx: 3, dy: 3)
        for (p, q) in [(CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.minX + l, y: b.minY)),
                       (CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.minX, y: b.minY + l)),
                       (CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX - l, y: b.minY)),
                       (CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.minY + l)),
                       (CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.minX + l, y: b.maxY)),
                       (CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY - l)),
                       (CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.maxX - l, y: b.maxY)),
                       (CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY - l))] {
            ctx.move(to: p)
            ctx.addLine(to: q)
            ctx.strokePath()
        }
    }
}

/// 控制条：● 计时 · 大小 · [停止（红色实心）] [取消]
final class RecordingControlBar: NSView {

    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private let label = NSTextField(labelWithString: "● 00:00")
    private let sizeLabel = NSTextField(labelWithString: "")
    /// 持有按钮引用、显式排布（此前按标题字符串查找按钮后硬编码坐标，「停止」与「✕」重叠 16pt）
    private let stopButton: ProminentButton
    private let cancelButton = NSButton(title: "✕", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        stopButton = ProminentButton(title: L10n.t("停止"), symbol: "stop.fill",
                                     fillColor: NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1))
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = CGColor(gray: 0.08, alpha: 0.88)
        layer?.cornerRadius = 10

        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        addSubview(label)

        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        sizeLabel.textColor = NSColor.white.withAlphaComponent(0.6)
        addSubview(sizeLabel)

        stopButton.target = self
        stopButton.action = #selector(stopTapped)
        addSubview(stopButton)

        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.setAccessibilityLabel(L10n.t("取消"))
        cancelButton.bezelStyle = .texturedRounded
        cancelButton.controlSize = .small
        cancelButton.font = .systemFont(ofSize: 12)
        addSubview(cancelButton)

        layoutControls()
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) 未实现")) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutControls()
    }

    private func layoutControls() {
        let size = bounds.size
        // 右侧：✕ 固定 25×25 贴右边距 12；红色「停止」在其左侧留 8pt
        cancelButton.frame = NSRect(x: size.width - 12 - 25, y: (size.height - 25) / 2, width: 25, height: 25)
        let stopSize = stopButton.intrinsicContentSize
        stopButton.frame = NSRect(x: cancelButton.frame.minX - 8 - stopSize.width,
                                  y: (size.height - stopSize.height) / 2,
                                  width: stopSize.width, height: stopSize.height)
        // 左侧：计时、大小（改文字后重新量宽；大小不越过停止按钮）
        label.sizeToFit()
        sizeLabel.sizeToFit()
        label.frame.origin = CGPoint(x: 14, y: (size.height - label.frame.height) / 2)
        let x = label.frame.maxX + 12
        let maxWidth = max(0, stopButton.frame.minX - 8 - x)
        sizeLabel.frame = NSRect(x: x, y: (size.height - sizeLabel.frame.height) / 2,
                                 width: min(sizeLabel.frame.width, maxWidth),
                                 height: sizeLabel.frame.height)
    }

    func setStats(elapsed: Double, bytes: Int64) {
        let total = Int(elapsed)
        label.stringValue = String(format: "● %02d:%02d", total / 60, total % 60)
        sizeLabel.stringValue = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        layoutControls()
        needsDisplay = true
    }

    @objc private func stopTapped() { onStop?() }
    @objc private func cancelTapped() { onCancel?() }
}
