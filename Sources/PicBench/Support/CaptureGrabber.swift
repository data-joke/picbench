import AppKit
import ScreenCaptureKit
import PicCore

// MARK: - 屏幕抓图（权限预检 + ScreenCaptureKit，选区一步裁剪）

enum CaptureGrabber {

    /// 是否已获屏幕录制授权（不弹窗）
    static var preflightAuthorized: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// 请求授权（弹系统对话框，同步等待用户选择）。返回授权后的状态。
    @discardableResult
    static func requestAccess() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// 抓取选区（AppKit 全局坐标）。overlay 窗口须已收起——否则会把遮罩截进去。
    /// - Parameters:
    ///   - selection: 全局选区（y-up 点单位）
    ///   - screenFrame: 选区所在 NSScreen frame
    ///   - screen: 可选的真实 NSScreen（优先使用，避免 frame 全等匹配失败）
    ///   - showCursor: 是否把鼠标指针拍进截图
    static func grab(selection: CGRect, onScreen screenFrame: CGRect,
                     screen: NSScreen? = nil, showCursor: Bool = false) async throws -> CGImage {
        let resolvedScreen = screen
            ?? NSScreen.screens.first { $0.frame == screenFrame }
            ?? Self.screen(containing: selection)
        let sourceRect = CaptureGeometry.sourceRect(for: selection, onScreen: screenFrame)
        let scale = resolvedScreen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let pixel = CaptureGeometry.pixelSize(pointSize: sourceRect.size, backingScale: scale)

        let display = try await resolveDisplay(for: resolvedScreen)
        // 只排除需要隐藏的 HUD（它们已设置 sharingType=.none，且遮罩抓图前已收起）。
        // 不能按进程排除全部窗口：用户贴图/主窗口也是本进程，应正常出现在截图里。
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = Int(pixel.width)
        config.height = Int(pixel.height)
        config.showsCursor = showCursor
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// 遮罩仍显示时抓取整屏定格帧（截图遮罩内标注用）。
    /// 按排除本进程的遮罩窗——否则半透明遮罩会被拍进画面；不能按进程整体排除
    /// （用户贴图/主窗口也是本进程）。分辨率 .best，与选区抓图同源。
    static func grabDisplayFrame(screen: NSScreen, excludingWindowIDs: [CGWindowID],
                                 showCursor: Bool = false) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let targetID = Self.displayID(for: screen)
        guard let display = targetID.flatMap({ id in content.displays.first { $0.displayID == id } })
            ?? content.displays.first else {
            throw GrabError.noMatchingDisplay
        }
        // SCWindow.windowID 与 NSWindow.windowNumber 同值（实测），据此精确排除遮罩窗
        let excluded = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let scale = screen.backingScaleFactor
        let config = SCStreamConfiguration()
        config.width = Int((screen.frame.width * scale).rounded())
        config.height = Int((screen.frame.height * scale).rounded())
        config.showsCursor = showCursor
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// NSScreen → SCK display（优先按 CGDirectDisplayID 精确匹配；拿不到 ID 时退到第一块屏）
    private static func resolveDisplay(for screen: NSScreen?) async throws -> SCDisplay {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let targetID = screen.flatMap(Self.displayID(for:))
        // 关键：优先按 CGDirectDisplayID 精确匹配；只有拿不到 ID 时才退到第一块屏。
        guard let display = targetID.flatMap({ id in content.displays.first { $0.displayID == id } })
            ?? (targetID == nil ? content.displays.first : nil) else {
            throw GrabError.noMatchingDisplay
        }
        return display
    }

    enum GrabError: LocalizedError {
        case noMatchingDisplay
        var errorDescription: String? {
            switch self {
            case .noMatchingDisplay: return L10n.t("未找到匹配的显示器")
            }
        }
    }

    /// NSScreen → CGDirectDisplayID（显示器增删/改名后仍稳定）
    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }

    /// 选区中心所在屏（用于 frame 全等匹配失败时的回退）
    static func screen(containing selection: CGRect) -> NSScreen? {
        let center = CGPoint(x: selection.midX, y: selection.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
    }
}
