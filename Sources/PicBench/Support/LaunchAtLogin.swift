import Foundation
import ServiceManagement

/// 开机自启动：用 SMAppService 把主应用登记为登录项（macOS 13+），
/// 系统「登录项」设置里会同步显示、可由用户随时关闭；这里不另存设置，状态以系统为准。
enum LaunchAtLogin {
    enum State {
        case enabled, disabled, requiresApproval, unavailable
    }

    static var state: State {
        // 裸跑二进制（swift run）没有 bundle，登记必然失败
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .unavailable
        default: return .disabled
        }
    }

    static func setEnabled(_ on: Bool) throws {
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
