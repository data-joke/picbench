import AppKit
import os

private let statusLogger = Logger(subsystem: "cn.datajoke.PicBench", category: "gif")

// MARK: - GIF 录制菜单栏停止按钮（录制期间出现在菜单栏右侧：红色 ⏹ + 已录时间，点击即停）

/// 录制期间在菜单栏显示专用的红色停止按钮（点一下即停，不激活应用）。
/// 应用自身的菜单栏图标是 SwiftUI MenuBarExtra(.menu)，点击只会弹菜单、无法单击执行动作，所以另挂一个 NSStatusItem：
/// 启动时预建（隐藏）以便紧挨应用图标占位，录制时只切换 isVisible（visible 会按 autosaveName 持久化，每次显示都要显式置 true）。
@MainActor
final class RecordingStatusItem {
    static let shared = RecordingStatusItem()

    /// 点击停止（由 AppModel 注入）
    var onStop: (() -> Void)?

    private var item: NSStatusItem?
    private var lastSecond = -1

    private init() {}

    /// 启动时预建（隐藏）：状态项按创建顺序从右往左排列，录制时才创建会落到所有状态项的最左端；
    /// 提前创建则紧挨应用图标占位，之后只切换显示。
    func prepare() {
        ensureItem().isVisible = false
    }

    func setRecording(_ active: Bool) {
        guard active else {
            item?.isVisible = false
            return
        }
        let item = ensureItem()
        lastSecond = -1
        update(elapsed: 0)
        item.isVisible = true
        // 状态项背后的窗口设 sharingType，选区覆盖菜单栏时不被 ScreenCaptureKit 拍入（窗口要等显示后才有）
        DispatchQueue.main.async { [weak item] in
            item?.button?.window?.sharingType = .none
            #if DEBUG
            let b = item?.button
            statusLogger.notice("[PW-GIF] status item visible=\(item?.isVisible ?? false) frame=\(b.map { NSStringFromRect($0.frame) } ?? "nil", privacy: .public) window=\(item?.button?.window != nil) thickness=\(NSStatusBar.system.thickness) image=\(b?.image != nil) title=\(b?.title ?? "-", privacy: .public)")
            #endif
        }
    }

    /// 已录时间标题（onTick 每 0.25s 调一次，秒变化才更新；等宽数字，宽度不抖）
    func update(elapsed: Double) {
        guard let button = item?.button, item?.isVisible == true else { return }
        let total = Int(elapsed)
        guard total != lastSecond else { return }
        lastSecond = total
        button.title = String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func ensureItem() -> NSStatusItem {
        if let item { return item }
        // 长度 -1 = NSVariableStatusItemLength（按内容自适应）：新旧 SDK 对该常量的 Swift 命名不同，直接用字面值
        let item = NSStatusBar.system.statusItem(withLength: -1)
        // 应用有两个状态项（MenuBarExtra + 本项），按文档应设 autosaveName；behavior 保持默认
        //（设成可移除会让用户 ⌘-拖走图标时直接退出应用）
        item.autosaveName = NSStatusItem.AutosaveName("cn.datajoke.PicBench.gifRecording")
        if let button = item.button {
            button.image = Self.stopImage
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            button.toolTip = L10n.t("停止录制 GIF")
            button.setAccessibilityLabel(L10n.t("停止录制 GIF"))
            button.target = self
            button.action = #selector(stopTapped)
        }
        self.item = item
        return item
    }

    @objc private func stopTapped() { onStop?() }

    /// 非模板的红色停止符号：模板图会被菜单栏按文字色重新着色，红色就没了
    private static let stopImage: NSImage? = {
        let red = NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)   // 与 HUD 红框同色
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [red]))
        guard let image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        image.isTemplate = false
        return image
    }()
}
