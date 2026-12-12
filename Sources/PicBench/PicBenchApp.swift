import SwiftUI
import AppKit
import Carbon
import PicCore

// MARK: - AppDelegate（Finder 打开 / 重开事件）

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 只有状态栏「退出 PicBench」会把它置 true；系统注销/关机/重启通过 Quit Apple Event 放行。
    private var allowsTermination = false
    private var powerOffObserver: NSObjectProtocol?

    func application(_ application: NSApplication, open urls: [URL]) {
        // 无论启动顺序如何都直接处理（openFile 内部走 Task + @Published，时序安全）
        AppModel.shared.handleOpenURLs(urls)
        // accessory App 不会被 LaunchServices 自动激活：确保主窗口出现并前置
        DispatchQueue.main.async {
            MainWindowPresenter.shared.show()
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 诊断：打印屏幕录制权限状态后退出（排查「明明授权了却不生效」这类问题）
        if CommandLine.arguments.contains("--check-screen-capture") {
            print(CGPreflightScreenCaptureAccess() ? "screen capture: granted" : "screen capture: denied")
            exit(0)
        }
        // 菜单栏常驻：Info.plist 的 LSUIElement 是主开关；这里兜底 swift run（无 bundle）
        NSApp.setActivationPolicy(.accessory)
        // 系统注销/关机可能先于 applicationShouldTerminate 触发；workspace 的通知中心才是正确的
        powerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.allowsTermination = true
        }

        #if DEBUG
        // 调试开关须在 open 事件到达前生效（argv 或 UserDefaults 均可；后者供 open 方式使用）。
        // 仅用于自动化视觉回归，release 构建不包含。
        let args = Array(CommandLine.arguments.dropFirst())
        let defaults = UserDefaults.standard
        if args.contains("--demo-annotate") || defaults.bool(forKey: "demoAnnotate") {
            AppModel.demoAnnotateNext = true
            defaults.removeObject(forKey: "demoAnnotate")
        }
        if args.contains("--demo-crop") || defaults.bool(forKey: "demoCrop") {
            AppModel.demoCropNext = true
            defaults.removeObject(forKey: "demoCrop")
        }
        if args.contains("--demo-capture") || defaults.bool(forKey: "demoCapture") {
            AppModel.bypassCapturePermission = true
            defaults.removeObject(forKey: "demoCapture")
        }
        if args.contains("--demo-capture-idle") {
            // 只弹出遮罩、不自动框选：验证首次悬停的窗口高亮 / 十字线 / 放大镜
            AppModel.bypassCapturePermission = true
        }
        if args.contains("--demo-capture-ui") || args.contains("--demo-capture-ui-gif") {
            // 自动框选 + 进入编辑态 + 注入示例标注（仅用于截图工具条的视觉回归）
            AppModel.bypassCapturePermission = true
            CaptureOverlayController.demoUI = true
        }
        // --demo-gif-auto-stop=<秒>：GIF 开始录制后到点自动停止（配合 --demo-capture-ui-gif 做自动化验证）
        if let arg = args.first(where: { $0.hasPrefix("--demo-gif-auto-stop=") }),
           let seconds = Double(arg.dropFirst("--demo-gif-auto-stop=".count)), seconds > 0 {
            AppModel.demoGifAutoStop = seconds
        }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 清理 24h 前的 pw-paste-*/pw-share-* 临时目录（分享/粘贴累积，可达 GB 级）
        TempSweeper.sweepStale()
        GlobalHotKeys.shared.start(capture: AppModel.shared.snapshot.captureShortcut)
        PinWindowController.shared.restoreState()
        // 菜单栏红色停止按钮提前占位（隐藏），录制时显示在应用图标旁边而不是状态项最左端
        Task { @MainActor in RecordingStatusItem.shared.prepare() }
        // 屏幕录制权限引导：首次启动未授权时自动弹出；「重新启动」按钮走这里
        ScreenRecordingPermissionController.shared.onRequestRestart = { [weak self] in
            self?.relaunchFromMenuBar()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            ScreenRecordingPermissionController.shared.showOnLaunchIfNeeded()
        }
        let hotKeyStatus = GlobalHotKeys.shared.captureStatus
        if !hotKeyStatus.isOK, hotKeyStatus != .suspended {
            // 启动即冲突时给一次可见提示；详细状态在设置页
            AppModel.shared.showToast(L10n.t("截图快捷键注册失败，请在 设置→快捷键 中更换"))
        }
        // 启动默认不打开主窗口（菜单栏常驻）；只有带文件参数时才显示。
        // 直接以 argv 运行（无 Apple Event）时处理路径参数。
        // 必须延迟到下一个 runloop：didFinishLaunching 时 SwiftUI Window 场景尚未建好，
        // 此时同步打开文档（@Published 写入 + 窗口策略改尺寸）会把窗口布局打断成 30px 塌缩条
        // （Apple Event 路径天然在场景就绪后到达，不受影响）
        let args = Array(CommandLine.arguments.dropFirst())
        let urls = args.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        if !urls.isEmpty {
            DispatchQueue.main.async {
                guard AppModel.shared.document == nil else { return }   // Apple Event 已处理则跳过
                AppModel.shared.handleOpenURLs(urls)
                MainWindowPresenter.shared.show()
            }
        }
        #if DEBUG
        if args.contains("--demo-capture-ui") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                AppModel.shared.captureScreenArea()
            }
        } else if args.contains("--demo-capture-idle") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                AppModel.shared.captureScreenArea()
            }
        } else if args.contains("--demo-capture-ui-gif") {
            // GIF 入口的工具条形态（无标注工具行）；只看工具条，按 Esc 取消即不开录
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                AppModel.shared.startGifSelection()
            }
        }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 菜单栏常驻 + 全局快捷键：关闭主窗口后继续驻留，通过菜单栏「打开主窗口」恢复
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // open -a / Finder 再次打开已运行的应用时恢复主窗口（accessory 没有 Dock 可点）
        MainWindowPresenter.shared.show()
        return true
    }

    // MARK: 仅状态栏菜单退出

    /// 权限引导窗的「重新启动」：屏幕录制权限要重启进程才生效。先派一个会在本进程退出后拉起应用的子进程
    @MainActor
    func relaunchFromMenuBar() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else {
            quitFromMenuBar()   // 裸跑二进制没有 bundle，只能退出
            return
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; open \"\(bundlePath)\""]
        try? task.run()
        quitFromMenuBar()
    }

    @MainActor
    func quitFromMenuBar() {
        // 贴图状态由 applicationWillTerminate 同步保存（此前这里多存一次）
        allowsTermination = true
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // willTerminate 在主线程；用 assumeIsolated 同步保存，避免异步任务来不及执行
        MainActor.assumeIsolated {
            PinWindowController.shared.saveState(synchronous: true)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if allowsTermination { return .terminateNow }
        // 注销/关机/重启必须放行，否则 macOS 会提示“PicBench 阻止了注销”
        if Self.isSystemInitiatedQuit() { return .terminateNow }
        return .terminateCancel
    }

    /// 当前 Quit Apple Event 是否由系统注销/关机/重启发起。
    private static func isSystemInitiatedQuit() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let reasonDescriptor = event.attributeDescriptor(forKeyword: AEKeyword(kEventParamReason))
        else { return false }

        let reason = reasonDescriptor.typeCodeValue
        let systemReasons: [OSType] = [
            OSType(kAEShutDown),
            OSType(kAERestart),
            OSType(kAEReallyLogOut),
            OSType(kAELogOut),
            OSType(kAEShowRestartDialog),
            OSType(kAEShowShutdownDialog)
        ]
        return systemReasons.contains(reason)
    }

    deinit {
        if let powerOffObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(powerOffObserver)
        }
    }
}

// MARK: - App 入口

@main
struct PicBenchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        // 单一主窗口（避免 Finder 反复 open 时越开越多）
        Window("PicBench", id: "main") {
            MainWindow(model: model)
                .frame(minWidth: 640, minHeight: 400)
                .background(MainWindowAccessor())
                .onAppear {
                    model.applyTheme()
                }
        }
        .windowStyle(.automatic)
        .commands {
            // 菜单栏常驻：移除应用菜单的「退出 PicBench」/⌘Q，只能从状态栏菜单退出。
            // 不要 removeAllItems，否则 ⌘C/⌘V/⌘O/⌘S 等 key equivalent 会一起失效。
            CommandGroup(replacing: .appTermination) {}

            // 文件
            CommandGroup(replacing: .newItem) {
                Button(L10n.t("打开文件…")) {
                    // 截图遮罩在最上层：面板会开在遮罩后面，激活期间不响应
                    guard !AnnotationCommandRouter.captureOverlayIsActive else { return }
                    model.openFileDialog()
                }
                    .keyboardShortcut("o")
                Button(L10n.t("打开文件夹…")) {
                    guard !AnnotationCommandRouter.captureOverlayIsActive else { return }
                    model.openFolderDialog()
                }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Menu(L10n.t("最近打开")) {
                    if let last = model.snapshot.lastFolderPath {
                        Button(L10n.isEnglish
                               ? "Last Folder: \(URL(fileURLWithPath: last).lastPathComponent)"
                               : L10n.t("上次文件夹：%@", URL(fileURLWithPath: last).lastPathComponent)) {
                            model.openLastFolder()
                        }
                        Divider()
                    }
                    if model.snapshot.recentPaths.isEmpty {
                        Text(L10n.t("暂无记录"))
                    } else {
                        ForEach(model.snapshot.recentPaths, id: \.self) { path in
                            Button(URL(fileURLWithPath: path).lastPathComponent) {
                                model.openRecent(path)
                            }
                        }
                        Divider()
                        Button(L10n.t("清除最近记录")) { model.clearRecentItems() }
                    }
                }
            }
            // ⌘S：不覆盖原图，打开导出面板存储副本（沿用上次格式/目录）；
            // 截图遮罩激活时 ⌘S = 保存截图
            CommandGroup(replacing: .saveItem) {
                Button(L10n.t("存储副本…")) {
                    if AnnotationCommandRouter.save() { return }
                    model.showExportSheet = true
                }
                    .keyboardShortcut("s")
                    // 遮罩激活时保持可用：否则主窗口没开图时 ⌘S（= 保存截图）会被禁用态吞掉
                    .disabled(model.composedImage == nil && !model.isCaptureOverlayActive)
            }
            CommandGroup(after: .saveItem) {
                Button(L10n.t("导出为…")) {
                    guard !AnnotationCommandRouter.captureOverlayIsActive else { return }
                    model.showExportSheet = true
                }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.composedImage == nil)
                Button(L10n.t("批量处理…")) { model.showBatchWindow = true }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(model.folderCount == 0)
                if let captureKey = model.snapshot.captureShortcut.keyEquivalent {
                    Button(L10n.t("屏幕截图（选区）…")) { model.captureScreenArea() }
                        .keyboardShortcut(captureKey,
                                          modifiers: model.snapshot.captureShortcut.swiftUIModifiers)
                        .disabled(model.isRecordingGif)
                } else {
                    Button(L10n.t("屏幕截图（选区）…")) { model.captureScreenArea() }
                        .disabled(model.isRecordingGif)
                }
                Button(L10n.t("全屏截图（复制）")) { model.captureFullScreen() }
                    .disabled(model.isRecordingGif)
                Button(L10n.t("重复上次截图")) { model.captureLastRegion() }
                    .disabled(model.isRecordingGif)
                Button(L10n.t("延时截图（%d 秒）…", model.snapshot.captureDelay)) {
                    model.captureScreenArea(delay: TimeInterval(model.snapshot.captureDelay))
                }
                .disabled(model.isRecordingGif)
                Button(L10n.t("滚动长截图（选区）…")) { model.captureScrollArea() }
                    .keyboardShortcut("l", modifiers: [.command, .control])
                    .disabled(model.isRecordingGif)
                Button(L10n.t("GIF 录制（选区）…")) { model.startGifSelection() }
                    .keyboardShortcut("g", modifiers: [.command, .control])
                    .disabled(model.isRecordingGif)
                Button(L10n.t("截屏识别文字（选区）…")) { model.captureScreenOCR() }
                    .keyboardShortcut("t", modifiers: [.command, .control])
                    .disabled(model.isRecordingGif)
            }

            // 编辑
            CommandGroup(replacing: .undoRedo) {
                Button(L10n.t("撤销")) {
                    if AnnotationCommandRouter.undo() { return }
                    routeToFirstResponder(NSSelectorFromString("undo:")) { model.undo() }
                }
                .keyboardShortcut("z")
                Button(L10n.t("重做")) {
                    if AnnotationCommandRouter.redo() { return }
                    routeToFirstResponder(NSSelectorFromString("redo:")) { model.redo() }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            // A8：替换系统 pasteboard 组（系统默认「粘贴」会抢占 ⌘V 且无响应者）
            // 任意文本视图（标注文字/OCR 结果/水印等）持有焦点时交还响应者链
            CommandGroup(replacing: .pasteboard) {
                Button(L10n.t("复制图像")) {
                    if AnnotationCommandRouter.copy() { return }
                    routeToFirstResponder(NSSelectorFromString("copy:")) { model.copyImage() }
                }
                .keyboardShortcut("c")
                Button(L10n.t("复制文件路径")) { model.copyFile() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.document?.url == nil)
                Button(L10n.t("粘贴")) {
                    if AnnotationCommandRouter.paste() { return }
                    routeToFirstResponder(NSSelectorFromString("paste:")) { model.pasteFromClipboard() }
                }
                .keyboardShortcut("v")
                Button(L10n.t("剪切")) { routeToFirstResponder(NSSelectorFromString("cut:")) {} }
                    .keyboardShortcut("x")
                Button(L10n.t("全选")) {
                    if AnnotationCommandRouter.selectAll() { return }
                    routeToFirstResponder(NSSelectorFromString("selectAll:")) {}
                }
                .keyboardShortcut("a")
            }

            // 查看
            CommandGroup(after: .sidebar) {
                // 不注册 ⌘←/⌘→：菜单键等价物会先于文本视图 keyDown，劫持「移到行首/尾」
                Button(L10n.t("上一张")) { model.navigate(-1) }
                    .disabled(model.folderCount == 0 || (model.folderIndex ?? 0) <= 0)
                Button(L10n.t("下一张")) { model.navigate(1) }
                    .disabled(model.folderCount == 0 || (model.folderIndex ?? 0) >= model.folderCount - 1)
                Divider()
                Button(L10n.t("放大")) { model.zoomIn() }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(model.document == nil)
                Button(L10n.t("缩小")) { model.zoomOut() }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(model.document == nil)
                Button(L10n.t("适应窗口")) { model.fitToWindow() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(model.document == nil)
                Button(L10n.t("实际大小")) { model.actualSize() }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(model.document == nil)
                // 裸 W 由视口处理；不注册 ⌘W（与系统关闭窗口冲突）
                Button(L10n.t("长图模式（适应宽度）")) { model.sendViewportCommand(.fitWidthToggle) }
                    .disabled(model.document == nil)
                Divider()
                Button(L10n.t("元数据面板")) { model.showExif.toggle() }
                    .keyboardShortcut("i")
                    .disabled(model.document == nil)
                Button(L10n.t("缩略图条")) {
                    model.showThumbnails.toggle()
                    model.snapshot.showThumbnails = model.showThumbnails
                }
                    .disabled(model.folderCount == 0)
                Button(L10n.t("幻灯片播放")) { model.toggleSlideshow() }
                    .disabled(model.folderCount == 0)
            }

            // 图像
            CommandMenu(L10n.t("图像")) {
                Button(L10n.t("向右旋转")) { model.rotate(left: false) }
                    .keyboardShortcut("r")
                    .disabled(model.composedImage == nil)
                Button(L10n.t("向左旋转")) { model.rotate(left: true) }
                    .keyboardShortcut("l")
                    .disabled(model.composedImage == nil)
                Button(L10n.t("水平翻转")) { model.flip(horizontal: true) }
                    .keyboardShortcut("x", modifiers: [.command, .shift])
                    .disabled(model.composedImage == nil)
                Button(L10n.t("垂直翻转")) { model.flip(horizontal: false) }
                    .keyboardShortcut("y", modifiers: [.command, .shift])
                    .disabled(model.composedImage == nil)
                Divider()
                Button(L10n.t("标注模式")) { model.toggleAnnotateMode() }
                    .disabled(model.composedImage == nil)
                Button(L10n.t("裁剪…")) {
                    if model.isCropMode { model.cancelCrop() } else { model.enterCropMode() }
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(model.composedImage == nil)
                Button(L10n.t("调整大小…")) { model.showResizeSheet = true }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.composedImage == nil)
                Divider()
                Button(L10n.t("图像调整…")) { model.showAdjustSheet = true }
                    .disabled(model.composedImage == nil)
                Button(L10n.t("水印…")) { model.showWatermarkSheet = true }
                    .disabled(model.composedImage == nil)
                Button(L10n.t("对比原图…")) { model.showCompareSheet = true }
                    .keyboardShortcut("b", modifiers: [.command, .option])
                    .disabled(model.composedImage == nil)
                Divider()
                Button(L10n.t("划选图片文字（OCR）")) { model.toggleOCRSelectionMode() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(model.composedImage == nil)
                Button(L10n.t("识别全文（面板）…")) { model.openOCRSheet() }
                    .keyboardShortcut("t", modifiers: [.command, .option])
                    .disabled(model.composedImage == nil || model.isRunningOCR)
                Button(L10n.t("贴图置顶")) { model.pinCurrentImage() }
                    .keyboardShortcut("p", modifiers: [.option])
                    .disabled(model.composedImage == nil)
                Button(L10n.t("贴图剪贴板（%@）", ShortcutSpec.defaultPinClipboard.displayString)) {
                    model.pinClipboard()
                }
                .keyboardShortcut("p", modifiers: [.control, .command])
                Button(L10n.t("复制 GIF 到剪贴板")) { model.copyGIFToClipboard() }
                    .disabled(!model.currentIsGIF)
                Button(L10n.t("分享…")) { model.shareCurrentImage() }
                    .disabled(model.composedImage == nil)
                Button(L10n.t("在 Finder 中显示")) { model.revealInFinder() }
                    .disabled(model.document?.url == nil)
            }

            // 帮助（并入系统 Help 菜单，避免出现两个 Help）
            CommandGroup(replacing: .help) {
                Button(L10n.t("快捷键说明")) { ShortcutsHelp.present() }
            }
        }

        // 设置改为普通 Window：accessory + MenuBarExtra 下 openSettings/SettingsLink 不稳定的已知问题；
        // 状态栏「设置…」用 openWindow(id: "settings") 打开。
        Window(L10n.t("设置"), id: "settings") {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)

        Window(L10n.t("关于 PicBench"), id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)

        // 菜单栏常驻：关闭主窗口后仍可通过状态栏恢复
        MenuBarExtra {
            MenuBarContent(onQuit: { appDelegate.quitFromMenuBar() })
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.menu)
    }

    /// 文本视图持有焦点时把命令交还响应者链（否则 OCR 结果框里 ⌘C/⌘V 会误操作图像）。
    /// 不再限定 fieldEditor——SwiftUI TextEditor 的内部 NSTextView 不是 field editor。
    private func routeToFirstResponder(_ textSelector: Selector, _ fallback: @escaping () -> Void) {
        if let window = NSApp.keyWindow,
           window.firstResponder is NSTextView,
           NSApp.sendAction(textSelector, to: nil, from: nil) {
            return
        }
        fallback()
    }

}

// MARK: - 菜单栏内容

struct MenuBarContent: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var pins = PinWindowController.shared
    /// 直接传入 @NSApplicationDelegateAdaptor 的实例：
    /// SwiftUI 下 NSApp.delegate 可能是内部转发对象，`as? AppDelegate` 会失败。
    var onQuit: () -> Void

    var body: some View {
        Group {
        if AppModel.shared.isRecordingGif {
            // 二级入口：一键停止在录制期间出现的专用红色状态项上
            Button(L10n.t("停止录制 GIF")) { AppModel.shared.stopGifRecording() }
            Divider()
        }
        Button(L10n.t("打开文件…")) {
            activate()
            AppModel.shared.openFileDialog()
            MainWindowPresenter.shared.show()
        }
        Button(L10n.t("打开文件夹…")) {
            activate()
            AppModel.shared.openFolderDialog()
            MainWindowPresenter.shared.show()
        }
        Divider()

        Button(L10n.isEnglish
               ? "Screenshot (\(AppModel.shared.snapshot.captureShortcut.displayString))"
               : L10n.t("屏幕截图（选区 %@）", AppModel.shared.snapshot.captureShortcut.displayString)) {
            activate()
            AppModel.shared.captureScreenArea()
        }
        Button(L10n.t("全屏截图（复制）")) {
            activate()
            AppModel.shared.captureFullScreen()
        }
        Button(L10n.t("重复上次截图")) {
            activate()
            AppModel.shared.captureLastRegion()
        }
        Button(L10n.t("延时截图（%d 秒）", AppModel.shared.snapshot.captureDelay)) {
            activate()
            AppModel.shared.captureScreenArea(delay: TimeInterval(AppModel.shared.snapshot.captureDelay))
        }
        Button(L10n.t("GIF 录制（选区）")) {
            activate()
            AppModel.shared.startGifSelection()
        }
        Button(L10n.t("滚动长截图（选区）")) {
            activate()
            AppModel.shared.captureScrollArea()
        }
        Button(L10n.t("截屏识别文字（%@）", ShortcutSpec.defaultQuickOCR.displayString)) {
            // 不预先 activate：保留原前台应用引用，识字完成后自动归还焦点方便直接 ⌘V
            AppModel.shared.captureScreenOCR()
        }
        .disabled(AppModel.shared.isRecordingGif)
        Divider()

        Button(L10n.t("贴图剪贴板（%@）", ShortcutSpec.defaultPinClipboard.displayString)) {
            activate()
            AppModel.shared.pinClipboard()
        }
        Menu(L10n.t("贴图（%d）", pins.count)) {
            ForEach(pins.summaries) { pin in
                Button(pin.title) { pins.focus(id: pin.id) }
            }
            if pins.summaries.isEmpty {
                Text(L10n.t("暂无贴图"))
            }
            Divider()
            Button(L10n.t("显示全部贴图")) { pins.showAll() }
            Button(L10n.t("关闭全部贴图")) { pins.closeAll() }
            Button(L10n.t("取消全部鼠标穿透")) { pins.disableAllClickThrough() }
        }
        Divider()

        Button(L10n.t("打开主窗口")) {
            MainWindowPresenter.shared.show()
        }
        Button(L10n.t("设置…")) {
            activate()
            openWindow(id: "settings")
        }
        Button(L10n.t("快捷键说明")) {
            activate()
            ShortcutsHelp.present()
        }
        Button(L10n.t("关于 PicBench…")) {
            activate()
            openWindow(id: "about")
        }
        Divider()
        Button(L10n.t("退出 PicBench")) {
            onQuit()
        }
        }
        .onAppear {
            // 兜底：标签视图 onAppear 未触发时，菜单打开后也能重建主窗口
            MainWindowPresenter.shared.installOpenAction {
                openWindow(id: "main")
            }
        }
    }

    private func activate() {
        NSApp.activate(ignoringOtherApps: true)
    }
}
