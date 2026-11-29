import AppKit
import SwiftUI
import PicCore

// MARK: - 屏幕录制权限引导

/// 截图 / GIF / 长截图需要「屏幕录制」权限。菜单栏应用启动时没有主窗口，
/// 所以用独立小窗引导：首次启动自动出现（用户点过「暂不」则不再自动弹），
/// 使用采集功能而未授权时也会弹出。权限必须重启进程才生效，授权后提示重启。
@MainActor
final class ScreenRecordingPermissionController: ObservableObject {
    static let shared = ScreenRecordingPermissionController()

    @Published private(set) var isAuthorized = CGPreflightScreenCaptureAccess()

    /// 请求重启应用（由 App 层注入：退出必须走 quitFromMenuBar 的放行逻辑）
    var onRequestRestart: (() -> Void)?

    private var window: NSWindow?
    private var observer: NSObjectProtocol?

    private init() {}

    /// 首次启动：未授权且用户没有点过「暂不」→ 弹引导
    func showOnLaunchIfNeeded() {
        if !isAuthorized, !AppModel.shared.snapshot.screenRecordingPromptDismissed,
           !AppModel.skipsCapturePermissionCheck {
            show()
        }
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        refresh()
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingView(rootView: ScreenRecordingPermissionView(controller: self))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = L10n.t("屏幕录制权限")
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        // 从系统设置切回本应用时自动重新检测
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        isAuthorized = CGPreflightScreenCaptureAccess()
        AppModel.shared.screenRecordingAuthorized = isAuthorized
    }

    /// 「打开系统设置」：先让系统把本应用登记进「屏幕录制」列表（首次会弹系统自己的提示窗），
    /// 再打开 系统设置 → 隐私与安全性 → 屏幕录制；切回本应用时自动重新检测
    func openSystemSettings() {
        if !AppModel.skipsCapturePermissionCheck {
            _ = CGRequestScreenCaptureAccess()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// 「暂不」：不再在启动时自动弹，下次使用截图类功能时再弹
    func notNow() {
        AppModel.shared.snapshot.screenRecordingPromptDismissed = true
        window?.close()
    }

    func restart() { onRequestRestart?() }
}

private struct ScreenRecordingPermissionView: View {
    @ObservedObject var controller: ScreenRecordingPermissionController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: controller.isAuthorized
                      ? "checkmark.circle.fill" : "record.circle")
                    .font(.system(size: 30))
                    .foregroundStyle(controller.isAuthorized ? Color.green : Color.accentColor)
                Text(controller.isAuthorized ? L10n.t("权限已开启") : L10n.t("允许「屏幕录制」权限"))
                    .font(.title3.bold())
            }
            Text(controller.isAuthorized
                 ? L10n.t("重新启动 PicBench 后生效。")
                 : L10n.t("截图、GIF 录制和滚动长截图需要「屏幕录制」权限；看图、标注、批量处理不需要。"))
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !controller.isAuthorized {
                Text(L10n.t("如果系统设置里已有 PicBench 却仍提示未授权，请在列表中移除后重新添加。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L10n.t("暂不")) { controller.notNow() }
                    .keyboardShortcut(.cancelAction)
                if controller.isAuthorized {
                    Button(L10n.t("重新启动")) { controller.restart() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(L10n.t("重新检测")) { controller.refresh() }
                    Button(L10n.t("打开系统设置")) { controller.openSystemSettings() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}
