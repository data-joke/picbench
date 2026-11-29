import AppKit
import SwiftUI

// MARK: - 主窗口唤醒（accessory 菜单栏常驻模式）

/// 菜单栏常驻（LSUIElement）下，应用不会自动成为前台，主窗口也可能被关闭/最小化/隐藏。
/// 统一从这里恢复：activate + unhide + deminiaturize + makeKeyAndOrderFront；
/// 窗口已被 SwiftUI 释放时，用 MenuBarExtra 里捕获的 `openWindow(id: "main")` 重建。
@MainActor
final class MainWindowPresenter {
    static let shared = MainWindowPresenter()

    private weak var window: NSWindow?
    private var openAction: (() -> Void)?
    /// 冷启动时 `show()` 可能早于状态栏 label 安装 openWindow 动作（如 Finder 打开文件）
    private var pendingShow = false
    /// 启动阶段 SwiftUI 会自动创建主窗口；该标记让首次挂载先隐藏，等用户主动打开
    private var suppressInitialPresentation = true
    private weak var suppressedLaunchWindow: NSWindow?

    func register(_ window: NSWindow) {
        self.window = window
        window.identifier = NSUserInterfaceItemIdentifier("main")
        // 菜单栏常驻：不参与系统窗口恢复，避免重新启动时自动弹出主窗口
        window.isRestorable = false
    }

    /// 首次挂载且仍处于启动阶段时返回 true，由访问器隐藏窗口。
    func consumeLaunchSuppression(for window: NSWindow) -> Bool {
        guard suppressInitialPresentation else { return false }
        suppressInitialPresentation = false
        suppressedLaunchWindow = window
        return true
    }

    /// 启动时被隐藏的那只窗口在后续 attach 中继续保持隐藏（避免 SwiftUI 重新前置）。
    func isLaunchSuppressed(_ window: NSWindow) -> Bool {
        suppressedLaunchWindow === window
    }

    func installOpenAction(_ action: @escaping () -> Void) {
        openAction = action
        if pendingShow {
            pendingShow = false
            DispatchQueue.main.async { [weak self] in self?.show() }
        }
    }

    func show() {
        suppressInitialPresentation = false
        suppressedLaunchWindow = nil
        NSApp.activate(ignoringOtherApps: true)
        NSApp.unhide(nil)

        if let window = window ?? existingMainWindow() {
            window.alphaValue = 1
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            return
        }

        guard let openAction else {
            pendingShow = true
            return
        }
        // 窗口已被释放：交给 SwiftUI 的 openWindow 重建，再下一个 runloop 前置
        openAction()
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            guard let self, let window = self.window ?? self.existingMainWindow() else { return }
            window.alphaValue = 1
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// 主窗口当前是否真的对用户可见（菜单栏常驻下通常为 false）
    var isVisible: Bool {
        guard let window = window ?? existingMainWindow() else { return false }
        return window.isVisible && window.alphaValue > 0.01 && !window.isMiniaturized
    }

    private func existingMainWindow() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "main" }
    }
}

/// 挂在主窗口内容上的访问器：注册 NSWindow，并在首次出现时把窗口前置（accessory 启动时必需）。
struct MainWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        MainWindowAccessorView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class MainWindowAccessorView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }

        let presenter = MainWindowPresenter.shared
        presenter.register(window)

        // 启动时 SwiftUI 会自动建好主窗口，但这里先隐藏：菜单栏常驻应用启动不弹主界面
        if presenter.consumeLaunchSuppression(for: window) {
            hideForLaunch(window)
            return
        }
        // 同一只启动窗口的后续 attach 继续保持隐藏，避免 SwiftUI 重新前置
        if presenter.isLaunchSuppressed(window) {
            hideForLaunch(window)
            return
        }

        DispatchQueue.main.async {
            MainWindowPresenter.shared.show()
        }
    }

    /// 隐藏启动自动创建的主窗口；若用户已主动打开则不再隐藏
    private func hideForLaunch(_ window: NSWindow) {
        window.alphaValue = 0
        window.orderOut(nil)
        DispatchQueue.main.async {
            guard MainWindowPresenter.shared.isLaunchSuppressed(window) else { return }
            window.alphaValue = 0
            window.orderOut(nil)
        }
    }
}

/// 状态栏图标：顺带把 SwiftUI 的 openWindow 动作交给 presenter，供 AppDelegate/Finder 路径使用。
struct MenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: "camera.viewfinder")
            .accessibilityLabel("PicBench")
            .onAppear {
                MainWindowPresenter.shared.installOpenAction {
                    openWindow(id: "main")
                }
            }
    }
}
