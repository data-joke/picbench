import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import os
import PicCore

private let migrationLogger = Logger(subsystem: "cn.datajoke.PicBench", category: "migration")

// MARK: - 高频视口状态（独立 ObservableObject，避免整棵 UI 树高频刷新）

final class ViewportStatus: ObservableObject {
    /// 当前缩放百分比
    @Published var percent: Int = 100
    /// 当前展示图像在视口内的 rect（视图坐标、左上原点，供裁剪覆盖层定位）
    @Published var contentRect: CGRect = .zero
    /// 是否处于「适应窗口」状态
    /// 是否处于长图模式（工具栏按钮高亮）
    @Published var isFitWidthMode = false
    /// 完整视口状态（标注画布跟随渲染用）
    @Published var viewState = ViewState()
    /// 鼠标悬停像素信息（取色 HUD）
    @Published var hoverPixel: PixelInfo?
}

public struct PixelInfo: Equatable {
    public let hex: String
    public let rgb: String
    public let x: Int
    public let y: Int
}

// MARK: - 视口命令（模型 → 视口，经 stamp 触发）

enum ViewportCommand {
    case fit
    case fitWidthToggle
    case actualSize
    case zoomIn
    case zoomOut
    case setPercent(Int)
}

// MARK: - 中央状态

@MainActor
final class AppModel: NSObject, ObservableObject {

    static let shared = AppModel()

    // 文档
    @Published var document: ImageDocument?
    /// 编辑合成后的显示/导出位图
    @Published var composedImage: CGImage?
    /// composedImage 变更信号
    @Published var displayGeneration = 0

    // 高频状态（子对象）
    let status = ViewportStatus()

    // 设置
    @Published var snapshot: SettingsSnapshot {
        didSet {
            guard snapshot != oldValue else { return }
            snapshot.save()
            if snapshot.appLanguage != oldValue.appLanguage {
                L10n.apply(snapshot.appLanguage)
            }
            if snapshot.theme != oldValue.theme { applyTheme() }
            if snapshot.sortKey != oldValue.sortKey || snapshot.sortAscending != oldValue.sortAscending {
                browser.reSort(key: snapshot.sortKey, ascending: snapshot.sortAscending)
                publishFolder()
            }
            if snapshot.includeSubfolders != oldValue.includeSubfolders, let root = browser.rootURL {
                let current = browser.currentURL ?? pendingOpenURL
                scanFolder(root, focusing: current)
            }
            if snapshot.showThumbnails != oldValue.showThumbnails {
                showThumbnails = snapshot.showThumbnails
            }
            // 划选 OCR 模式中切换语言：立即重新识别
            if snapshot.ocrLanguage != oldValue.ocrLanguage, isOCRSelectionMode {
                refreshOCRDocumentForSelectionMode()
            }
        }
    }

    // UI 状态
    /// 加载与导出分开计数：此前共用一个标志，取消加载会误关导出进度、导出完成会误关加载遮罩
    @Published private(set) var isLoading = false
    @Published private(set) var isExporting = false
    var isProcessing: Bool { isLoading || isExporting }
    @Published var errorMessage: String?
    @Published var showExif = false
    @Published var showThumbnails = true
    /// EXIF 一行摘要（文档变化时计算一次；此前信息条每帧重算）
    @Published private(set) var exifSummary: String?
    @Published var isCropMode = false
    @Published var cropNormalized = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
    @Published var cropAspect: CropAspect = .free
    @Published var isSlideshowActive = false
    @Published var showExportSheet = false
    @Published var showResizeSheet = false
    @Published var showOnboarding = false
    @Published var showAdjustSheet = false
    @Published var showWatermarkSheet = false
    @Published var showBatchWindow = false
    @Published var showOCRSheet = false
    @Published var showCompareSheet = false
    @Published var ocrText: String = ""
    @Published private(set) var isRunningOCR = false
    /// 划选图片文字模式（Live Text 风格：左键划选，松手自动复制）
    @Published var isOCRSelectionMode = false
    @Published private(set) var ocrDocument: OCRDocument?
    @Published private(set) var isRecognizingOCRSelection = false
    @Published var ocrSelection: OCRTextSelection?
    /// 划选覆盖层（焦点协调与菜单命令路由用）
    weak var ocrSelectionView: OCRSelectionNSView?
    /// OCR 布局缓存（同一张图 + 同语言 + 同标注下重复进入划选模式零延迟）
    private var ocrCache: (generation: Int, language: OCRLanguage, annotations: [Annotation], document: OCRDocument)?
    private var ocrSelectionTask: Task<Void, Never>?
    private var ocrSelectionToken = 0
    private var quickOCRTask: Task<Void, Never>?
    private var quickOCRToken = 0

    // 编辑历史
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private var history = EditHistory()
    private var originalImage: CGImage?

    // 标注（矢量可编辑，独立于像素编辑链）
    @Published var annotations: [Annotation] = []
    @Published var isAnnotateMode = false
    @Published var selectedAnnotationID: UUID? {
        didSet {
            guard !isMirroringSelection else { return }
            if annotationSession.primarySelection != selectedAnnotationID {
                annotationSession.select(selectedAnnotationID, additive: false)
            }
        }
    }
    @Published var annotationTool: AnnotationKind = .arrow {
        didSet {
            guard oldValue != annotationTool else { return }
            // 样式按工具记忆：切换时保存当前工具样式，载入目标工具上次样式
            let next = AnnotationStyleMemory.style(afterSwitchingFrom: oldValue, to: annotationTool,
                                                   current: annotationStyle, store: &perKindStyles)
            if next != annotationStyle { annotationStyle = next }
            persistAnnotationStyles()
        }
    }
    @Published var annotationStyle = AnnotationStyle()
    private var perKindStyles: [String: AnnotationStyle] = [:]
    @Published private(set) var canUndoAnnotation = false
    @Published private(set) var canRedoAnnotation = false
    let annotationSession = AnnotationSession()
    private var isMirroringSelection = false
    /// 每次像素编辑前的标注快照：撤销 crop 时恢复被剪掉的图外元素
    private var annotationSnapshots: [[Annotation]] = []
    /// 会话内标注草稿（按文档 key 恢复；上限 20，LRU）
    private var annotationDrafts: [String: [Annotation]] = [:]
    private var annotationDraftOrder: [String] = []
    private var currentDocumentKey: String?

    // 文件夹镜像（驱动缩略图条/信息栏）
    @Published var folderCount = 0
    @Published var folderIndex: Int?
    /// 文件夹后台扫描的令牌：切图 / 打开内存图 / 新扫描都会让在途结果作废
    private var folderScanToken = 0
    /// 最近请求打开的文件：文件夹清单装好后按它聚焦（扫描途中切文件时索引不能落在旧文件上）
    private var pendingOpenURL: URL?

    // 视口命令通道
    @Published var pendingCommand: ViewportCommand?
    @Published var commandStamp = 0
    /// 底部 UI（信息条+缩略图条）实测高度，「适应窗口」计算时扣除（A7）
    @Published var bottomChromeHeight: CGFloat = 104
    /// 轻提示（取色复制等操作反馈，自动消失）
    @Published var toast: String?

    let browser = FolderBrowser()
    private var slideshowTimer: Timer?

    #if DEBUG
    /// 调试：下一张图注入演示标注并进入标注模式（--demo-annotate）
    static var demoAnnotateNext = false
    /// 调试：下一张图直接进入裁剪模式（--demo-crop）
    static var demoCropNext = false
    /// 调试：截图类入口跳过「屏幕录制」权限预检（--demo-capture* 系列，仅用于无授权环境下的视觉验证）
    static var bypassCapturePermission = false
    /// 调试：GIF 开始录制后到点自动停止的秒数（--demo-gif-auto-stop=<秒>；HUD 停止按钮无键盘快捷键，供自动化验证）
    static var demoGifAutoStop: Double?
    #endif

    /// 截图类入口是否跳过权限预检：只有调试构建能打开，release 恒为 false
    static var skipsCapturePermissionCheck: Bool {
        #if DEBUG
        return bypassCapturePermission
        #else
        return false
        #endif
    }

    /// 屏幕录制权限状态（设置页展示；从系统设置切回时刷新）
    @Published var screenRecordingAuthorized = CGPreflightScreenCaptureAccess()

    /// 开机自启动（系统登录项；状态以 SMAppService 为准，不写入设置快照）
    @Published private(set) var launchAtLogin = LaunchAtLogin.state == .enabled

    func setLaunchAtLogin(_ on: Bool) {
        do {
            try LaunchAtLogin.setEnabled(on)
        } catch {
            // 常见原因：用户在「登录项」里关过（需要重新批准）、应用不在「应用程序」文件夹里
            showToast(LaunchAtLogin.state == .requiresApproval
                      ? L10n.t("开机自启动需要在 系统设置 → 通用 → 登录项与扩展 中允许 PicBench")
                      : L10n.t("设置开机自启动失败：%@", error.localizedDescription))
        }
        launchAtLogin = LaunchAtLogin.state == .enabled
    }

    /// 截图 / GIF / 长截图前的权限检查：未授权则弹出引导窗（带「打开系统设置」），本次操作中止。
    /// 此前只弹一条 toast 并静默回退到系统 screencapture 命令，用户不知道该去哪里授权。
    private func ensureScreenRecordingPermission() -> Bool {
        if CaptureGrabber.preflightAuthorized || Self.skipsCapturePermissionCheck { return true }
        ScreenRecordingPermissionController.shared.show()
        return false
    }

    // MARK: - Init

    override init() {
        // 改名迁移须在读取设置之前：把旧版 PicWorkbench 的设置 / 贴图搬到新身份下（只在首次启动做一次）
        let migration = LegacyIdentityMigration.run(
            defaults: .standard,
            newPinsDirectory: PinWindowController.pinsDirectoryURL(create: false))
        if migration.settingsMigratedFrom != nil || migration.pinsDirectoryMoved || !migration.errors.isEmpty {
            migrationLogger.notice("[PB-Migrate] settings=\(migration.settingsMigratedFrom ?? "-", privacy: .public) languages=\(migration.appleLanguagesCopied) pins=\(migration.pinsDirectoryMoved) errors=\(migration.errors, privacy: .public)")
        }
        let s = SettingsSnapshot.load()
        self.snapshot = s
        L10n.apply(s.appLanguage)
        super.init()
        self.browser.sortKey = s.sortKey
        self.browser.ascending = s.sortAscending
        self.browser.includeSubfolders = s.includeSubfolders
        self.showThumbnails = s.showThumbnails
        self.showOnboarding = !s.onboardingDone
        self.perKindStyles = s.perToolAnnotationStyles
        // 恢复默认工具（箭头）上次使用的样式；其余工具在切换时恢复
        if let saved = s.perToolAnnotationStyles[annotationTool.rawValue] {
            self.annotationStyle = saved
        }
        annotationSession.onChange = { [weak self] in
            self?.mirrorAnnotationSession()
        }
        // 菜单栏红色停止按钮 → 与 HUD 停止按钮走同一条路径
        RecordingStatusItem.shared.onStop = { [weak self] in
            self?.stopGifRecording()
        }
    }

    /// 共享会话 → 旧 @Published 字段（保持现有视图/画布订阅关系）
    private func mirrorAnnotationSession() {
        isMirroringSelection = true
        annotations = annotationSession.annotations
        selectedAnnotationID = annotationSession.primarySelection
        isMirroringSelection = false
        canUndoAnnotation = annotationSession.canUndo
        canRedoAnnotation = annotationSession.canRedo
        annotationCanvasView?.needsDisplay = true
    }

    // MARK: - 打开/导航

    /// 视口/画布弱引用（事件转发与焦点协调用）
    weak var zoomPanView: ZoomPanNSView?
    weak var annotationCanvasView: AnnotationCanvasNSView?
    /// 加载竞态令牌（快速翻页时旧请求结果丢弃）+ 可取消任务句柄
    private var loadToken = 0
    private var loadTask: Task<Void, Never>?

    /// 取消在途文件加载并复位加载态（粘贴/拖入直载前必须调用，
    /// 否则被取消的旧任务无人清 isProcessing，遮罩永久卡死）
    private func cancelPendingLoad() {
        loadToken += 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }

    func handleOpenURLs(_ urls: [URL]) {
        guard let first = urls.first else { return }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue {
            openFolder(first)
        } else {
            openFile(first)
        }
    }

    func openFile(_ url: URL, reloadFolder: Bool = true) {
        guard url.isFileURL else { return }
        // 同一文件不重复加载（重载会清空撤销栈/标注；配合 FolderBrowser 端点短路双保险）
        if document?.url == url { return }
        pendingOpenURL = url
        if reloadFolder {
            let folder = url.deletingLastPathComponent()
            if browser.rootURL != folder {
                scanFolder(folder, focusing: url)
            } else {
                // 同文件夹内打开另一张：更新索引（此前跳过导致翻页位置错误）。
                // 清单可能还在后台扫描（此时为空）：装好后由 scanFolder 按 pendingOpenURL 聚焦
                _ = browser.jump(to: url)
                publishFolder()
            }
        }
        loadToken += 1
        let token = loadToken
        isLoading = true
        // 取消在途加载（按住方向键快速翻页会堆积并发全尺寸解码，每张瞬时 ~100-160MB）
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let doc = try await ImageLoader.loadDocument(url: url)
                await MainActor.run {
                    guard token == self.loadToken else { return }   // 过期请求丢弃
                    self.setDocument(doc)
                    self.isLoading = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard token == self.loadToken else { return }
                    self.showError((error as? LocalizedError)?.errorDescription ?? "\(error)")
                    self.isLoading = false
                }
            }
        }
    }

    func openFolder(_ url: URL) {
        recordRecent(url, isFolder: true)
        // 首张图 / 「没有图片」的提示要等后台扫描完成
        scanFolder(url, focusing: nil) { [weak self] hasImages in
            guard let self else { return }
            if hasImages {
                self.browser.setCurrentIndex(0)
                self.publishFolder()
                if let first = self.browser.items.first?.url {
                    self.openFile(first, reloadFolder: false)
                }
            } else {
                self.errorMessage = L10n.t("该文件夹内没有图片")
            }
        }
    }

    /// 文件夹扫描放后台：大目录 / 网络卷上同步扫描（逐个读大小、日期再排序）会卡住主线程。
    /// 扫描期间清单为空；装好后按「最近请求打开的文件」聚焦，过期结果按令牌丢弃。
    private func scanFolder(_ folder: URL, focusing file: URL?,
                            completion: ((Bool) -> Void)? = nil) {
        folderScanToken &+= 1
        let token = folderScanToken
        let recursive = snapshot.includeSubfolders
        let sortKey = browser.sortKey
        let ascending = browser.ascending
        browser.includeSubfolders = recursive
        browser.beginLoading(folder: folder)
        publishFolder()
        Task { [weak self] in
            // 外层任务继承主线程；只有扫描本身在后台执行
            let items = await Task.detached(priority: .userInitiated) {
                FolderBrowser.scan(folder: folder, recursive: recursive,
                                   sortKey: sortKey, ascending: ascending)
            }.value
            guard let self, token == self.folderScanToken else { return }
            var focus = file
            if let pending = self.pendingOpenURL,
               pending.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
                focus = pending
            }
            self.browser.install(folder: folder, items: items, focusing: focus,
                                 scanSortKey: sortKey, scanAscending: ascending)
            self.publishFolder()
            completion?(!items.isEmpty)
        }
    }

    /// 记录最近打开（临时目录中的粘贴/录屏文件不记录）
    private func recordRecent(_ url: URL, isFolder: Bool) {
        guard url.isFileURL else { return }
        let temp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard !path.hasPrefix(temp) else { return }
        snapshot.recentPaths = RecentItems.updated(path, in: snapshot.recentPaths)
        snapshot.lastFolderPath = isFolder
            ? path
            : url.deletingLastPathComponent().standardizedFileURL.path
    }

    /// 打开最近记录（文件或文件夹）；失效路径自动移除
    func openRecent(_ path: String) {
        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            snapshot.recentPaths.removeAll { $0 == path }
            errorMessage = L10n.t("文件或文件夹不存在：%@", url.lastPathComponent)
            return
        }
        if isDirectory.boolValue {
            openFolder(url)
        } else {
            openFile(url)
        }
    }

    func openLastFolder() {
        guard let path = snapshot.lastFolderPath else { return }
        openRecent(path)
    }

    func clearRecentItems() {
        snapshot.recentPaths.removeAll()
        showToast(L10n.t("已清除最近记录"))
    }

    func navigate(_ delta: Int) {
        guard let url = browser.navigate(delta) else { return }
        publishFolder()
        openFile(url, reloadFolder: false)
    }

    func navigateForSlideshow() {
        guard let url = browser.navigate(1, wrap: true) else { return }
        publishFolder()
        openFile(url, reloadFolder: false)
    }

    func jump(to index: Int) {
        guard browser.items.indices.contains(index) else { return }
        browser.setCurrentIndex(index)
        publishFolder()
        if let url = browser.currentURL {
            openFile(url, reloadFolder: false)
        }
    }

    private func setDocument(_ doc: ImageDocument) {
        // 切图前把当前标注存入会话草稿，返回同一张图时恢复
        saveCurrentDraft()
        document = doc
        if let url = doc.url {
            recordRecent(url, isFolder: false)
        }
        exifSummary = ExifReader.summary(for: doc)
        originalImage = doc.image
        history.removeAll()
        annotationSnapshots.removeAll()
        refreshEditFlags()
        composedImage = doc.image
        displayGeneration += 1
        errorMessage = nil
        currentDocumentKey = Self.draftKey(for: doc)
        // 文件夹清单若还在后台扫描，装好后由 scanFolder 聚焦；这里兜底同步一次索引与高亮
        if let url = doc.url, browser.rootURL == url.deletingLastPathComponent() {
            _ = browser.jump(to: url)
            publishFolder()
        }
        let restored = loadDraft(key: currentDocumentKey)
        annotationSession.replaceAll(restored)
        if !restored.isEmpty {
            showToast(L10n.t("已恢复上次标注（%d 个）", restored.count))
        }
        if isCropMode { isCropMode = false }
        if isOCRSelectionMode { exitOCRSelectionMode() }
        ocrCache = nil
        ocrDocument = nil
        #if DEBUG
        if Self.demoAnnotateNext {
            Self.demoAnnotateNext = false
            injectDemoAnnotations(imageSize: doc.pixelSize)
        }
        if Self.demoCropNext {
            Self.demoCropNext = false
            DispatchQueue.main.async { self.enterCropMode() }
        }
        #endif
    }

    #if DEBUG
    /// 注入演示标注（调试/视觉回归用）
    func injectDemoAnnotations(imageSize: CGSize) {
        let w = imageSize.width, h = imageSize.height
        annotationSession.replaceAll([
            Annotation(kind: .arrow, rect: CGRect(x: w * 0.2, y: h * 0.2, width: w * 0.28, height: h * 0.18),
                       style: AnnotationStyle(color: .red, lineWidth: 8)),
            Annotation(kind: .rect, rect: CGRect(x: w * 0.55, y: h * 0.12, width: w * 0.26, height: h * 0.34),
                       style: AnnotationStyle(color: .blue, lineWidth: 8)),
            Annotation(kind: .ellipse, rect: CGRect(x: w * 0.62, y: h * 0.55, width: w * 0.22, height: h * 0.22),
                       style: AnnotationStyle(color: .green, lineWidth: 8)),
            Annotation(kind: .text, rect: CGRect(x: w * 0.28, y: h * 0.68, width: w * 0.4, height: 70),
                       text: L10n.t("演示标注"), style: AnnotationStyle(color: .black, fontSize: 64)),
            Annotation(kind: .mosaic, rect: CGRect(x: w * 0.1, y: h * 0.55, width: w * 0.18, height: h * 0.22),
                       style: AnnotationStyle(mosaicCell: 24)),
            Annotation(kind: .highlight, rect: CGRect(x: w * 0.42, y: h * 0.45, width: w * 0.3, height: h * 0.12),
                       style: AnnotationStyle(color: .yellow, alpha: 0.45)),
            Annotation(kind: .badge, rect: CGRect(x: w * 0.18 - 32, y: h * 0.3 - 32, width: 64, height: 64),
                       text: "1", style: AnnotationStyle(color: .orange, fontSize: 48)),
        ])
        selectedAnnotationID = nil
        isAnnotateMode = true
    }
    #endif

    /// 清空文档（关闭当前图片）
    func clearDocument() {
        stopSlideshow()
        saveCurrentDraft()
        document = nil
        composedImage = nil
        originalImage = nil
        history.removeAll()
        annotationSnapshots.removeAll()
        refreshEditFlags()
        annotationSession.replaceAll([])
        currentDocumentKey = nil
        isAnnotateMode = false
        isCropMode = false
        if isOCRSelectionMode { exitOCRSelectionMode() }
        ocrCache = nil
        ocrDocument = nil
        displayGeneration += 1
    }

    // MARK: - 文件对话框

    func openFileDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let exts = Array(ImageFormat.supportedExtensions)
        panel.allowedContentTypes = exts.compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url {
            openFile(url)
        }
    }

    func openFolderDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            openFolder(url)
        }
    }

    // MARK: - 视口命令

    func send(_ command: ViewportCommand) {
        pendingCommand = command
        commandStamp += 1
    }

    func zoomIn() { send(.zoomIn) }
    func zoomOut() { send(.zoomOut) }
    func fitToWindow() { send(.fit) }
    func actualSize() { send(.actualSize) }
    func setZoomPercent(_ p: Int) { send(.setPercent(p)) }

    /// 工具栏长图模式按钮（toggleFitWidth 在视口，命令通道转发）
    func sendViewportCommand(_ command: ViewportCommand) {
        send(command)
    }

    // MARK: - 编辑（旋转/翻转/裁剪/缩放，全部立即烘焙 + 可撤销重放）

    func rotate(left: Bool) {
        pushEdit(left ? .rotateLeft : .rotateRight)
    }

    func flip(horizontal: Bool) {
        pushEdit(horizontal ? .flipH : .flipV)
    }

    private func pushEdit(_ op: EditOperation) {
        guard composedImage != nil else { return }
        // 记录编辑前标注：撤销时直接恢复（crop 会丢弃图外元素，逆变换救不回来）
        annotationSnapshots.append(annotations)
        // 标注坐标跟随几何变换（否则旋转/裁剪后标注错位）。
        // replaceAll 同时清空标注撤销栈：几何编辑后旧快照坐标已失效。
        annotationSession.replaceAll(AnnotationTransform.apply(op, to: annotations,
                                                               currentSize: composedSize, inverse: false))
        history.push(op)
        refreshEditFlags()
        // 增量合成：新操作直接作用于当前图（此前每次全量重放，20 步编辑后每步 ~0.9s 卡顿）
        composedImage = op.apply(to: composedImage!)
        displayGeneration += 1
        invalidateOCRCacheAndRefreshIfNeeded()
    }

    /// 全量重放（撤销/重做后重建当前状态）
    private func recompose() {
        guard let original = originalImage else { return }
        var img = original
        for op in history.operations() {
            img = op.apply(to: img)
        }
        composedImage = img
        displayGeneration += 1
        invalidateOCRCacheAndRefreshIfNeeded()
    }

    private func refreshEditFlags() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    func undo() {
        if isAnnotateMode {
            undoAnnotation()
        } else if let op = history.popUndo() {
            // 逆变换当前标注（保留编辑后新画的元素）；crop 还会从快照补回被剪掉的图外元素
            let snapshot = annotationSnapshots.popLast()
            var transformed = AnnotationTransform.apply(op, to: annotations,
                                                        currentSize: composedSize, inverse: true)
            if case .crop = op, let snapshot {
                transformed = AnnotationTransform.mergedUndo(snapshot: snapshot, current: transformed)
            }
            annotationSession.replaceAll(transformed)
            refreshEditFlags()
            recompose()
        }
    }

    func redo() {
        if isAnnotateMode {
            redoAnnotation()
        } else if let op = history.popRedo() {
            annotationSnapshots.append(annotations)
            annotationSession.replaceAll(AnnotationTransform.apply(op, to: annotations,
                                                                   currentSize: composedSize, inverse: false))
            refreshEditFlags()
            recompose()
        }
    }

    // MARK: - 标注

    func toggleAnnotateMode() {
        isAnnotateMode.toggle()
        if !isAnnotateMode {
            selectedAnnotationID = nil
            persistAnnotationStyles()   // 退出时把当前工具样式写盘
        } else {
            isCropMode = false   // 模式互斥
            if isOCRSelectionMode { exitOCRSelectionMode() }
            if !snapshot.annotationModeTipShown {
                snapshot.annotationModeTipShown = true
                showToast(L10n.isEnglish
                          ? "Pick a tool on the left (hover for name/shortcut) · 1-9/0/E switch · ⏎ finish"
                          : L10n.t("左侧选工具（悬停看名称+快捷键）· 数字键 1-9/0/E 切换 · ⏎ 完成"))
            }
        }
    }

    /// 标注样式跨会话记忆：把当前工具样式并入 perKindStyles 并持久化
    private func persistAnnotationStyles() {
        perKindStyles[annotationTool.rawValue] = annotationStyle
        if snapshot.perToolAnnotationStyles != perKindStyles {
            snapshot.perToolAnnotationStyles = perKindStyles
        }
    }

    /// ⏎ 完成标注：复制含标注图像并退出标注模式（截图工作流闭环）
    func finishAnnotationFlow() {
        guard isAnnotateMode else { return }
        // 输入框可能还开着（焦点刚被属性条抢走）：先落字，避免「完成」把最后一段文字丢掉
        annotationCanvasView?.commitTextFieldIfEditing()
        if !annotations.isEmpty {
            copyImage()   // 标注模式下 ⌘C 语义 = 含标注
            toast = L10n.t("已复制含标注的图像")
        }
        toggleAnnotateMode()
    }

    /// 导出用图像（可选合成标注）
    func exportableImage(includeAnnotations: Bool) -> CGImage? {
        guard let base = composedImage else { return nil }
        if includeAnnotations, !annotations.isEmpty {
            return AnnotationRenderer.flattened(base: base, annotations: annotations)
        }
        return base
    }

    /// A/B 对比：原始图（未编辑、未标注）
    var originalForCompare: CGImage? { originalImage }

    /// A/B 对比：编辑后（含标注合成）
    var editedForCompare: CGImage? {
        exportableImage(includeAnnotations: !annotations.isEmpty)
    }

    /// 是否有像素编辑（旋转/裁剪/调整/水印等）
    var hasPixelEdits: Bool { history.count > 0 }

    // MARK: 裁剪

    func enterCropMode() {
        guard composedImage != nil else { return }
        isAnnotateMode = false   // 模式互斥
        selectedAnnotationID = nil
        if isOCRSelectionMode { exitOCRSelectionMode() }
        cropNormalized = CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        cropAspect = .free
        isCropMode = true
    }

    func cancelCrop() {
        isCropMode = false
    }

    func applyCrop() {
        guard let composed = composedImage else { return }
        let size = CGSize(width: composed.width, height: composed.height)
        let px = ZoomMath.normalizedRectToPixelRect(cropNormalized, rotation: .deg0,
                                                    flipH: false, flipV: false, imageSize: size)
        // 至少 8px
        guard px.width >= 8, px.height >= 8 else {
            errorMessage = L10n.t("裁剪区域太小")
            return
        }
        pushEdit(.crop(px))
        isCropMode = false
    }

    var composedSize: CGSize {
        if let c = composedImage { return CGSize(width: c.width, height: c.height) }
        if let d = document { return d.pixelSize }
        return .zero
    }

    // MARK: 调整大小

    func applyResize(to newSize: CGSize) {
        guard newSize.width >= 1, newSize.height >= 1 else { return }
        pushEdit(.resize(CGSize(width: newSize.width.rounded(), height: newSize.height.rounded())))
    }

    // MARK: 图像调整 / 水印

    func applyAdjustments(_ values: AdjustmentValues) {
        guard !values.isIdentity else { return }
        pushEdit(.adjust(values))
    }

    func applyWatermark(_ spec: WatermarkSpec) {
        // Logo 模式（text 为空）或文字非空均可应用；此前只校验文字导致 Logo 水印永远无法应用
        guard spec.usesLogo || !spec.text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        pushEdit(.watermark(spec))
    }

    // MARK: 删除/复制/Finder

    func deleteCurrent() {
        guard let url = document?.url else { return }
        let alert = NSAlert()
        alert.messageText = L10n.t("移到废纸篓")
        alert.informativeText = L10n.t("「%@」将被移到废纸篓。", url.lastPathComponent)
        alert.addButton(withTitle: L10n.t("删除"))
        alert.addButton(withTitle: L10n.t("取消"))
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await NSWorkspace.shared.recycle([url])
                await MainActor.run {
                    self.browser.remove(url: url)
                    self.publishFolder()
                    if let next = self.browser.currentURL {
                        self.openFile(next, reloadFolder: false)
                    } else {
                        self.clearDocument()
                    }
                }
            } catch {
                // 回收失败（权限/占用）不得从列表移除——用户会以为已删
                let message = L10n.t("移到废纸篓失败：%@", error.localizedDescription)
                await MainActor.run {
                    self.showError(message)
                }
            }
        }
    }

    func copyImage() {
        // 有标注默认合成（退出标注模式后 ⌘C 复制的图也含标注）
        guard let img = exportableImage(includeAnnotations: !annotations.isEmpty) else { return }
        ClipboardService.writeImage(img)
    }

    func copyFile() {
        guard let url = document?.url else { return }
        ClipboardService.writeFileURL(url)
    }

    /// 当前文档是否为 GIF（用于「复制 GIF」入口的可用性）
    var currentIsGIF: Bool {
        document?.url?.pathExtension.lowercased() == "gif"
    }

    /// 复制 GIF 文件（URL + 原始数据，保留动画）
    func copyGIFToClipboard() {
        guard let url = document?.url, currentIsGIF else {
            showToast(L10n.t("当前不是 GIF 文件"))
            return
        }
        ClipboardService.writeGIF(url)
        showToast(L10n.isEnglish ? "GIF copied" : L10n.t("GIF 已复制，可直接粘贴"))
    }

    func revealInFinder() {
        guard let url = document?.url else { return }
        NSApp.activate()
        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
    }

    // MARK: 粘贴

    func pasteFromClipboard() {
        switch ClipboardService.read() {
        case .url(let url):
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                openFolder(url)
            } else {
                openFile(url)
            }
        case .image(let cg):
            openMemoryImage(cg)
        case .gifData(let data, let name):
            cancelPendingLoad()
            // 专用临时目录（写 /tmp 根目录会把整个 /tmp 扫描成文件夹）
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("pw-paste-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let tmp = dir.appendingPathComponent(name)
            try? data.write(to: tmp)
            // 脱离原文件夹上下文（此前临时目录被设为浏览根目录，污染文件列表）
            browser.clear()
        folderScanToken &+= 1   // 在途的文件夹扫描结果作废
            folderIndex = nil
            folderCount = 0
            openFile(tmp, reloadFolder: false)
        case .none:
            break
        }
    }

    // MARK: 导出

    func performExport(options: ExportOptions, to url: URL, includeAnnotations: Bool = false) {
        guard let composed = exportableImage(includeAnnotations: includeAnnotations) else { return }
        // 「原始文件」：无编辑/无标注且格式一致时直接原子复制原文件
        if options.copyOriginal, options.watermark == nil,
           options.maxDimension == nil, options.aspectRatio == nil,
           history.count == 0, !includeAnnotations,
           let src = document?.url,
           let targetFormat = options.format.imageFormat,
           targetFormat == document?.format {
            do {
                try ImageExporter.atomicCopy(from: src, to: url)
                if url.standardizedFileURL == src.standardizedFileURL {
                    showToast(L10n.t("导出目标与源文件相同，已保留原文件"))
                }
                return
            } catch {
                showError(L10n.t("导出失败：%@", error.localizedDescription))
                return
            }
        }
        // 动图且无编辑且无标注：直接复制原文件保留动画。
        // 关键：目标与源相同时 atomicCopy 直接返回，绝不先删除再复制（否则会永久丢源文件）。
        if document?.isAnimated == true, history.count == 0, !includeAnnotations,
           options.watermark == nil, options.maxDimension == nil, options.aspectRatio == nil,
           options.format == .image(.gif), let src = document?.url {
            do {
                try ImageExporter.atomicCopy(from: src, to: url)
                if url.standardizedFileURL == src.standardizedFileURL {
                    showToast(L10n.t("导出目标与源文件相同，已保留原文件"))
                }
                return
            } catch {
                showError(L10n.t("导出失败：%@", error.localizedDescription))
                return
            }
        }
        isExporting = true
        // 编码/写盘必须离开主线程（AppModel 是 @MainActor，普通 Task 会继承隔离）
        Task.detached(priority: .userInitiated) { [weak self] in
            let owner = self
            do {
                try ImageExporter.export(composed, to: url, options: options)
                await MainActor.run { owner?.isExporting = false }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                await MainActor.run {
                    owner?.showError(message)
                    owner?.isExporting = false
                }
            }
        }
    }

    // MARK: 幻灯片

    func toggleSlideshow() {
        if isSlideshowActive {
            stopSlideshow()
        } else {
            startSlideshow()
        }
    }

    private func startSlideshow() {
        guard document != nil else { return }
        isSlideshowActive = true
        slideshowTimer = Timer.scheduledTimer(withTimeInterval: snapshot.slideshowInterval.rawValue, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.navigateForSlideshow()
            }
        }
    }

    func stopSlideshow() {
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        isSlideshowActive = false
    }

    // MARK: 全屏

    func toggleFullscreen() {
        if let window = NSApp.keyWindow {
            window.toggleFullScreen(nil)
        }
    }

    // MARK: 语言

    func setAppLanguage(_ language: AppLanguage) {
        snapshot.appLanguage = language
        L10n.apply(language)
        let defaults = UserDefaults.standard
        switch language {
        case .system:
            defaults.removeObject(forKey: "AppleLanguages")
        case .chinese:
            defaults.set(["zh-Hans"], forKey: "AppleLanguages")
        case .english:
            defaults.set(["en"], forKey: "AppleLanguages")
        }
        showToast(L10n.t("界面语言已切换；系统菜单将在重启后完全生效"))
    }

    // MARK: 主题

    func applyTheme() {
        switch snapshot.theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: 右键菜单

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, action: Selector, enabled: Bool = true) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.isEnabled = enabled
            return i
        }
        menu.addItem(item(L10n.t("复制图像"), action: #selector(copyAction), enabled: composedImage != nil))
        menu.addItem(item(L10n.t("复制文件路径"), action: #selector(copyFileAction), enabled: document?.url != nil))
        menu.addItem(item(L10n.t("粘贴"), action: #selector(pasteAction)))
        menu.addItem(.separator())
        menu.addItem(item(L10n.t("向左旋转"), action: #selector(rotateLeftAction), enabled: composedImage != nil))
        menu.addItem(item(L10n.t("向右旋转"), action: #selector(rotateRightAction), enabled: composedImage != nil))
        menu.addItem(item(L10n.t("水平翻转"), action: #selector(flipHAction), enabled: composedImage != nil))
        menu.addItem(.separator())
        menu.addItem(item(L10n.t("导出为…"), action: #selector(exportAction), enabled: composedImage != nil))
        menu.addItem(item(L10n.t("调整大小…"), action: #selector(resizeAction), enabled: composedImage != nil))
        menu.addItem(.separator())
        menu.addItem(item(L10n.t("在 Finder 中显示"), action: #selector(revealAction), enabled: document?.url != nil))
        menu.addItem(item(isOCRSelectionMode ? L10n.t("退出划选文字") : L10n.t("划选图片文字（OCR）"),
                          action: #selector(ocrSelectAction), enabled: composedImage != nil))
        menu.addItem(item(L10n.t("识别全文（面板）…"), action: #selector(ocrAction), enabled: composedImage != nil))
        menu.addItem(item(L10n.t("贴图置顶"), action: #selector(pinAction), enabled: composedImage != nil))
        if currentIsGIF {
            menu.addItem(item(L10n.t("复制 GIF 到剪贴板"), action: #selector(copyGifAction)))
        }
        menu.addItem(item(L10n.t("分享…"), action: #selector(shareAction), enabled: composedImage != nil))
        menu.addItem(item(L10n.t("删除（移到废纸篓）"), action: #selector(deleteAction), enabled: document?.url != nil))
        return menu
    }

    @objc private func copyAction() { copyImage() }
    @objc private func copyFileAction() { copyFile() }
    @objc private func copyGifAction() { copyGIFToClipboard() }
    @objc private func pasteAction() { pasteFromClipboard() }
    @objc private func rotateLeftAction() { rotate(left: true) }
    @objc private func rotateRightAction() { rotate(left: false) }
    @objc private func flipHAction() { flip(horizontal: true) }
    @objc private func exportAction() { showExportSheet = true }
    @objc private func resizeAction() { showResizeSheet = true }
    @objc private func revealAction() { revealInFinder() }
    @objc private func ocrSelectAction() { toggleOCRSelectionMode() }
    @objc private func ocrAction() { openOCRSheet() }
    @objc private func pinAction() { pinCurrentImage() }
    @objc private func shareAction() { shareCurrentImage() }
    @objc private func deleteAction() { deleteCurrent() }

    // MARK: - 取色 / 分享

    /// ⌘+点击取色：复制 HEX 并 toast 提示
    func pickColor(at viewPoint: CGPoint, state: ViewState) {
        guard let image = composedImage else { return }
        let p = ZoomMath.viewPointToImagePixel(viewPoint, state: state,
                                               imageSize: CGSize(width: image.width, height: image.height))
        guard p.x >= 0, p.y >= 0, p.x < CGFloat(image.width), p.y < CGFloat(image.height) else { return }
        guard let hex = PixelReader.hex(at: p, in: image) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex, forType: .string)
        showToast(L10n.t("已复制 %@", hex))
    }

    /// 悬停像素信息（信息条 HUD）。同像素跳过发布（避免鼠标微动触发整条失效链）。
    func updateHoverPixel(at viewPoint: CGPoint?, state: ViewState) {
        guard let image = composedImage, let vp = viewPoint else {
            if status.hoverPixel != nil { status.hoverPixel = nil }
            return
        }
        let p = ZoomMath.viewPointToImagePixel(vp, state: state,
                                               imageSize: CGSize(width: image.width, height: image.height))
        guard p.x >= 0, p.y >= 0, p.x < CGFloat(image.width), p.y < CGFloat(image.height),
              let c = PixelReader.rgba(at: p, in: image) else {
            if status.hoverPixel != nil { status.hoverPixel = nil }
            return
        }
        let info = PixelInfo(hex: String(format: "#%02X%02X%02X", c.r, c.g, c.b),
                             rgb: "\(c.r), \(c.g), \(c.b)",
                             x: Int(p.x), y: Int(p.y))
        if status.hoverPixel != info { status.hoverPixel = info }
    }

    private var toastTimer: Timer?

    func showToast(_ message: String) {
        // 菜单栏常驻时主窗口通常隐藏：窗口内 toast 看不见，改走全局 HUD
        guard MainWindowPresenter.shared.isVisible else {
            ToastHUD.shared.show(message)
            return
        }
        toast = message
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.toast = nil
            }
        }
    }

    /// 错误提示：主窗口可见用 alert，隐藏时用全局 HUD（避免错误被静默吞掉）
    func showError(_ message: String) {
        if MainWindowPresenter.shared.isVisible {
            errorMessage = message
        } else {
            ToastHUD.shared.show(message, duration: 3.2)
        }
    }

    /// 分享当前图（含标注）——后台写临时 PNG（大图编码秒级，此前同步阻塞主线程），完成后弹分享面板
    func shareCurrentImage() {
        guard let image = exportableImage(includeAnnotations: !annotations.isEmpty) else { return }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pw-share-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let baseName = ((document?.url?.lastPathComponent ?? "image") as NSString).deletingPathExtension
        let url = dir.appendingPathComponent("\(baseName).png")
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try ImageExporter.export(image, to: url, options: ExportOptions(format: .image(.png)))
                await MainActor.run {
                    let picker = NSSharingServicePicker(items: [url])
                    if let window = NSApp.keyWindow, let view = window.contentView {
                        picker.show(relativeTo: CGRect(origin: CGPoint(x: view.bounds.midX - 10, y: view.bounds.midY - 10),
                                                        size: CGSize(width: 20, height: 20)), of: view, preferredEdge: .minY)
                    }
                }
            } catch {
                let message = L10n.t("分享失败：%@", error.localizedDescription)
                if let self {
                    await MainActor.run { self.showError(message) }
                }
            }
        }
    }

    // MARK: - OCR / 截图 / 贴图

    func runOCR(alwaysShowSheet: Bool = false) {
        guard let image = exportableImage(includeAnnotations: !annotations.isEmpty), !isRunningOCR else { return }
        isRunningOCR = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await OCRService.recognizeText(image, language: self.snapshot.ocrLanguage)
                await MainActor.run {
                    self.ocrText = text.isEmpty ? L10n.t("（未识别到文字）") : text
                    if self.snapshot.ocrAutoCopy, !text.isEmpty {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(text, forType: .string)
                        self.showToast(L10n.t("已识别并复制 %d 字", text.count))
                        if alwaysShowSheet {
                            self.showOCRSheet = true
                        }
                    } else {
                        self.showOCRSheet = true
                    }
                    self.isRunningOCR = false
                }
            } catch {
                await MainActor.run {
                    self.showError(L10n.t("文字识别失败：%@", error.localizedDescription))
                    self.isRunningOCR = false
                }
            }
        }
    }

    /// 打开全文识别面板：若当前图已有有效 OCR 布局缓存则直接展示，避免重复识别
    func openOCRSheet() {
        if let cache = ocrCache,
           cache.generation == displayGeneration,
           cache.language == snapshot.ocrLanguage,
           cache.annotations == annotations {
            let text = cache.document.fullText
            ocrText = text.isEmpty ? L10n.t("（未识别到文字）") : text
            showOCRSheet = true
            return
        }
        runOCR(alwaysShowSheet: true)
    }

    // MARK: 主窗口划选图片文字（Live Text）

    func toggleOCRSelectionMode() {
        if isOCRSelectionMode {
            exitOCRSelectionMode()
        } else {
            enterOCRSelectionMode()
        }
    }

    func enterOCRSelectionMode() {
        guard composedImage != nil else { return }
        if isCropMode { cancelCrop() }
        if isAnnotateMode { toggleAnnotateMode() }
        isOCRSelectionMode = true
        ocrSelection = nil
        refreshOCRDocumentForSelectionMode()
    }

    func exitOCRSelectionMode() {
        ocrSelectionToken &+= 1
        ocrSelectionTask?.cancel()
        ocrSelectionTask = nil
        isOCRSelectionMode = false
        isRecognizingOCRSelection = false
        ocrSelection = nil
        // 归还焦点给视口，保证裸键（←/→/R/W/Esc）立刻恢复
        if let vp = zoomPanView, let win = vp.window, win.firstResponder is OCRSelectionNSView {
            win.makeFirstResponder(vp)
        }
    }

    private func invalidateOCRCacheAndRefreshIfNeeded() {
        ocrCache = nil
        ocrSelection = nil
        if isOCRSelectionMode {
            refreshOCRDocumentForSelectionMode()
        } else {
            ocrDocument = nil
        }
    }

    func refreshOCRDocumentForSelectionMode() {
        guard isOCRSelectionMode,
              let image = exportableImage(includeAnnotations: !annotations.isEmpty) else { return }
        let gen = displayGeneration
        let lang = snapshot.ocrLanguage
        let currentAnnotations = annotations
        if let cache = ocrCache,
           cache.generation == gen,
           cache.language == lang,
           cache.annotations == currentAnnotations {
            ocrDocument = cache.document
            isRecognizingOCRSelection = false
            ocrSelection = nil
            if cache.document.isEmpty {
                showToast(L10n.t("未识别到文字"))
            }
            return
        }
        ocrSelectionToken &+= 1
        let token = ocrSelectionToken
        ocrSelectionTask?.cancel()
        ocrDocument = nil
        ocrSelection = nil
        isRecognizingOCRSelection = true
        ocrSelectionTask = Task { [weak self] in
            do {
                let doc = try await OCRService.recognizeDocument(image, language: lang)
                await MainActor.run {
                    guard let self,
                          self.ocrSelectionToken == token,
                          self.isOCRSelectionMode,
                          self.displayGeneration == gen else { return }
                    self.ocrCache = (gen, lang, currentAnnotations, doc)
                    self.ocrDocument = doc
                    self.isRecognizingOCRSelection = false
                    if doc.isEmpty {
                        self.showToast(L10n.t("未识别到文字"))
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard let self, self.ocrSelectionToken == token else { return }
                    self.isRecognizingOCRSelection = false
                    self.showError(L10n.t("文字识别失败：%@", error.localizedDescription))
                }
            }
        }
    }

    /// 将当前划选的文字写入剪贴板并 Toast 提示
    @discardableResult
    func copyCurrentOCRSelection() -> Bool {
        guard let doc = ocrDocument, let sel = ocrSelection, !sel.isEmpty else { return false }
        let text = OCRSelectionMath.extractText(selection: sel, in: doc)
        guard !text.isEmpty else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        showToast(L10n.t("已复制 %d 字", text.count))
        return true
    }

    /// 全选当前图识别文字并自动复制
    @discardableResult
    func selectAllAndCopyOCRText() -> Bool {
        guard let doc = ocrDocument, let all = OCRSelectionMath.selectAll(in: doc) else {
            showToast(L10n.t("未识别到文字"))
            return false
        }
        ocrSelection = all
        return copyCurrentOCRSelection()
    }

    // MARK: 全局截屏直接框选 OCR（松手直出，不打开主窗口）

    func captureScreenOCR() {
        guard !CaptureOverlayController.shared.isActive else { return }
        guard !isRecordingGif else {
            showToast(L10n.t("正在录制 GIF，请先停止录制"))
            return
        }
        guard ensureScreenRecordingPermission() else { return }
        // 遮罩激活前记录原前台应用，选完立即归还焦点，方便直接 ⌘V 粘贴
        let myPID = ProcessInfo.processInfo.processIdentifier
        let previousApp: NSRunningApplication? = {
            let app = NSWorkspace.shared.frontmostApplication
            return (app?.processIdentifier == myPID) ? nil : app
        }()
        isCaptureOverlayActive = true
        CaptureOverlayController.shared.begin(defaultAction: .copy,
                                              showCursor: false,
                                              purpose: .ocr) { [weak self] result in
            guard let self else { return }
            self.isCaptureOverlayActive = false
            if let previousApp, !previousApp.isTerminated {
                previousApp.activate(options: [])
            }
            switch result {
            case .quickOCR(let img):
                self.performQuickOCR(on: img)
            case .cancelled:
                if let error = CaptureOverlayController.shared.lastError {
                    ToastHUD.shared.show(error, duration: 3.0)
                }
            default:
                break
            }
        }
    }

    private func performQuickOCR(on image: CGImage) {
        quickOCRToken &+= 1
        let token = quickOCRToken
        quickOCRTask?.cancel()
        let language = snapshot.ocrLanguage
        ToastHUD.shared.show(L10n.t("正在识别文字…"), duration: 10.0)
        quickOCRTask = Task { [weak self] in
            do {
                let raw = try await OCRService.recognizeText(image, language: language)
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                await MainActor.run {
                    guard let self, self.quickOCRToken == token else { return }
                    if trimmed.isEmpty {
                        ToastHUD.shared.show(L10n.t("未识别到文字"))
                    } else {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(trimmed, forType: .string)
                        ToastHUD.shared.show(L10n.t("已识别并复制 %d 字", trimmed.count))
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard let self, self.quickOCRToken == token else { return }
                    ToastHUD.shared.show(L10n.t("文字识别失败：%@", error.localizedDescription), duration: 3.0)
                }
            }
        }
    }

    /// 在主窗口打开内存图（截图/粘贴的位图路径：脱离文件夹上下文）
    func openMemoryImage(_ cg: CGImage) {
        let doc = ImageLoader.document(fromImage: cg)
        // 取消在途文件加载并复位遮罩（否则旧任务无人清 isProcessing / 稍后覆盖新图）
        cancelPendingLoad()
        setDocument(doc)
        browser.clear()
        folderScanToken &+= 1   // 在途的文件夹扫描结果作废
        folderIndex = nil
        folderCount = 0
    }

    // MARK: - 截图（自绘 overlay 优先，权限拒绝回退系统路径）

    func captureScreenArea(delay: TimeInterval = 0) {
        guard !isRecordingGif else {
            showToast(L10n.t("正在录制 GIF，请先停止录制"))
            return
        }
        if delay > 0 {
            ToastHUD.shared.showCountdown(seconds: Int(delay)) { [weak self] in
                self?.captureScreenArea()
            }
            return
        }
        guard ensureScreenRecordingPermission() else { return }
        isCaptureOverlayActive = true
        CaptureOverlayController.shared.begin(defaultAction: .copy,
                                              showCursor: snapshot.showCursorInCaptures,
                                              annotationStyles: snapshot.perToolAnnotationStyles,
                                              onAnnotationStylesChange: { [weak self] styles in
            self?.storeOverlayAnnotationStyles(styles)
        }) { [weak self] result in
            guard let self else { return }
            self.isCaptureOverlayActive = false
            self.handleCaptureResult(result)
        }
    }

    /// 截图遮罩的统一结果处理（普通截图与 GIF 入口共用）
    private func handleCaptureResult(_ result: CaptureOverlayResult) {
        switch result {
        case .action(.pin, let img, let region):
            snapshot.lastCaptureRegion = region
            NSApp.activate(ignoringOtherApps: false)
            pinImage(img, region: region)
        case .action(.edit, let img, let region):
            snapshot.lastCaptureRegion = region
            editCaptured(image: img, fileURL: nil, annotations: [])
        // 遮罩内已标注：主窗口以矢量标注继续编辑（不烙成像素）
        case .editAnnotated(let img, let region, let annotations):
            snapshot.lastCaptureRegion = region
            editCaptured(image: img, fileURL: nil, annotations: annotations)
        case .action(.copy, let img, let region):
            snapshot.lastCaptureRegion = region
            ClipboardService.writeImage(img)
            showToast(L10n.isEnglish ? "Screenshot copied" : L10n.t("已复制截图"))
        case .save(let img):
            _ = saveCapturedImage(img)
        case .ocr(let img):
            NSApp.activate(ignoringOtherApps: true)
            openMemoryImage(img)
            runOCR()
            MainWindowPresenter.shared.show()
        case .quickOCR(let img):
            performQuickOCR(on: img)
        case .gif(let region):
            startGifRecording(region: region)
        case .scroll(let region):
            startScrollCapture(region)
        case .cancelled:
            if let error = CaptureOverlayController.shared.lastError {
                showToast(error)
            }
        }
    }

    // MARK: 采集结果

    /// 贴图：优先原位，再按可见屏幕约束
    private func pinImage(_ image: CGImage, region: CGRect?) {
        let preferred: CGRect
        if let region {
            preferred = PinPlacement.captureFrame(region: region)
        } else {
            let size = CGSize(width: image.width, height: image.height)
            let visible = NSScreen.main?.visibleFrame ?? .zero
            preferred = PinPlacement.cascadeFrame(size: size, visibleScreen: visible,
                                                  index: PinWindowController.shared.count)
        }
        let screen = NSScreen.screens.first {
            $0.frame.contains(CGPoint(x: preferred.midX, y: preferred.midY))
        } ?? NSScreen.main
        let frame = screen.map {
            PinPlacement.constrainedFrame(preferred: preferred, visibleScreen: $0.visibleFrame)
        } ?? preferred
        PinWindowController.shared.pin(image: image, title: Self.captureTitle(), frame: frame)
        showToast(L10n.isEnglish
                  ? "Pinned (\(PinWindowController.shared.count))"
                  : L10n.t("已贴图（%d 张）", PinWindowController.shared.count))
    }

    private func editCaptured(image: CGImage, fileURL: URL?, annotations: [Annotation] = []) {
        NSApp.activate(ignoringOtherApps: true)
        if let fileURL {
            openFile(fileURL)
        } else {
            openMemoryImage(image)
            // 必须在 openMemoryImage 之后：setDocument 会用会话草稿覆盖标注
            if !annotations.isEmpty { annotationSession.replaceAll(annotations) }
            if !isAnnotateMode { toggleAnnotateMode() }
        }
        MainWindowPresenter.shared.show()
    }

    /// 截图遮罩内调整过的工具样式并入「按工具记忆」（与主窗口共用 perToolAnnotationStyles）
    func storeOverlayAnnotationStyles(_ styles: [String: AnnotationStyle]) {
        perKindStyles.merge(styles) { _, new in new }
        // 当前工具若在遮罩里被改过，内存中的工具样式同步跟上
        if let style = styles[annotationTool.rawValue] {
            annotationStyle = style
        }
        persistAnnotationStyles()
    }

    // MARK: 全屏 / 重复上次

    func captureFullScreen() {
        guard !isRecordingGif else {
            showToast(L10n.t("正在录制 GIF，请先停止录制"))
            return
        }
        guard ensureScreenRecordingPermission() else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        guard let screen else {
            showError(L10n.t("没有可用显示器"))
            return
        }
        let region = screen.frame
        Task { @MainActor in
            do {
                let image = try await CaptureGrabber.grab(
                    selection: region, onScreen: region, screen: screen,
                    showCursor: self.snapshot.showCursorInCaptures)
                self.snapshot.lastCaptureRegion = region
                ClipboardService.writeImage(image)
                self.showToast(L10n.t("全屏截图已复制"))
            } catch {
                self.showError(L10n.t("截图失败：%@", error.localizedDescription))
            }
        }
    }

    func captureLastRegion() {
        guard let saved = snapshot.lastCaptureRegion else {
            showToast(L10n.t("没有上次截图选区，请先框选一次"))
            captureScreenArea()
            return
        }
        guard !isRecordingGif else {
            showToast(L10n.t("正在录制 GIF，请先停止录制"))
            return
        }
        let screen = NSScreen.screens.first {
            $0.frame.intersects(saved) && $0.frame.intersection(saved).width >= 8
        }
        guard let screen else {
            showToast(L10n.t("上次选区所在显示器已断开"))
            captureScreenArea()
            return
        }
        let region = CaptureGeometry.clamp(saved, to: screen.frame)
        guard region.width >= 8, region.height >= 8 else {
            showToast(L10n.t("上次选区已不可用，请重新框选"))
            captureScreenArea()
            return
        }
        guard ensureScreenRecordingPermission() else { return }
        Task { @MainActor in
            do {
                let image = try await CaptureGrabber.grab(
                    selection: region, onScreen: screen.frame, screen: screen,
                    showCursor: self.snapshot.showCursorInCaptures)
                self.snapshot.lastCaptureRegion = region
                ClipboardService.writeImage(image)
                self.showToast(L10n.t("已重复上次截图"))
            } catch {
                self.showError(L10n.t("截图失败：%@", error.localizedDescription))
            }
        }
    }

    /// 菜单/快捷键入口：选区完成后直接进入滚动长截图
    func captureScrollArea() {
        guard !isRecordingGif else {
            showToast(L10n.t("正在录制 GIF，请先停止录制"))
            return
        }
        guard ensureScreenRecordingPermission() else { return }
        isCaptureOverlayActive = true
        CaptureOverlayController.shared.begin(defaultAction: .copy,
                                              autoScroll: true,
                                              showCursor: snapshot.showCursorInCaptures) { [weak self] result in
            self?.isCaptureOverlayActive = false
            switch result {
            case .scroll(let region):
                self?.startScrollCapture(region)
            case .cancelled:
                if let error = CaptureOverlayController.shared.lastError {
                    self?.showToast(error)
                } else {
                    self?.showToast(L10n.t("已取消长截图"))
                }
            default:
                break
            }
        }
    }

    private func startScrollCapture(_ region: CGRect) {
        guard !scrollCapture.isActive else {
            showToast(L10n.t("长截图已在进行中"))
            return
        }
        snapshot.lastCaptureRegion = region
        let screenFrame = CaptureGeometry.screenFrame(for: region,
                                                      screens: NSScreen.screens.map(\.frame))
        scrollCapture.start(region: region, screenFrame: screenFrame,
                            showCursor: snapshot.showCursorInCaptures) { [weak self] image in
            guard let self else { return }
            guard let image else {
                self.showToast(self.scrollCapture.lastError ?? L10n.t("已取消长截图"))
                return
            }
            ClipboardService.writeImage(image)
            self.showToast(L10n.isEnglish
                           ? "Scrolling screenshot copied: \(image.width)×\(image.height)"
                           : L10n.t("长截图已生成并复制：%d×%d", image.width, image.height))
            NSApp.activate(ignoringOtherApps: true)
            self.openMemoryImage(image)
            MainWindowPresenter.shared.show()
        }
    }

    // MARK: - GIF 录制

    private let gifRecorder = RegionRecorder()
    private let gifHUD = RecordingHUD()
    private let scrollCapture = ScrollCaptureController()
    @Published private(set) var isRecordingGif = false {
        didSet { RecordingStatusItem.shared.setRecording(isRecordingGif) }   // 覆盖停止/取消/启动失败/中断全部路径
    }
    /// 截图遮罩正在显示（菜单项据此决定是否可用：遮罩内 ⌘S 保存截图，不依赖主窗口是否有图）
    @Published private(set) var isCaptureOverlayActive = false

    /// 独立入口（⌃⌘G）：复用截图 overlay 选区后直接录制
    func startGifSelection() {
        guard !isRecordingGif else {
            showToast(L10n.t("正在录制 GIF，请先停止录制"))
            return
        }
        guard ensureScreenRecordingPermission() else { return }
        isCaptureOverlayActive = true
        CaptureOverlayController.shared.begin(defaultAction: .copy,
                                              showCursor: snapshot.showCursorInCaptures,
                                              purpose: .gif) { [weak self] result in
            guard let self else { return }
            self.isCaptureOverlayActive = false
            switch result {
            case .gif(let region):
                // GIF 入口：「完成」/ ⏎ = 开始录制（此前 ⏎ 走默认动作，结果在这里被静默丢弃）
                self.startGifRecording(region: region)
            case .cancelled:
                self.showToast(CaptureOverlayController.shared.lastError ?? L10n.t("已取消"))
            default:
                // 工具条上的贴图 / 复制 / 保存 / OCR：按普通截图处理（此前同样被静默丢弃）
                self.handleCaptureResult(result)
            }
        }
    }

    private func startGifRecording(region: CGRect) {
        guard !isRecordingGif else { return }
        snapshot.lastCaptureRegion = region
        isRecordingGif = true
        gifRecorder.onTick = { [weak self] elapsed, _, bytes in
            self?.gifHUD.update(elapsed: elapsed, bytes: bytes)
            RecordingStatusItem.shared.update(elapsed: elapsed)
        }
        gifRecorder.onFinish = { [weak self] url in
            guard let self else { return }
            self.gifHUD.dismiss()
            self.isRecordingGif = false
            guard let url else {
                self.showToast(self.gifRecorder.lastError ?? L10n.t("GIF 录制失败（无可用帧）"))
                return
            }
            // 录制完成即复制：减少「录完还要再点一次复制」的步骤，微信/飞书可直接粘贴
            ClipboardService.writeGIF(url)
            self.showToast(self.gifRecorder.reachedDurationLimit
                           ? L10n.t("已录满 5 分钟上限，GIF 已复制到剪贴板")
                           : L10n.t("GIF 已生成并复制到剪贴板"))
            NSApp.activate(ignoringOtherApps: true)
            self.openFile(url)   // 主窗口预览（GIF 自动播放）
            MainWindowPresenter.shared.show()
        }
        gifHUD.show(region: region,
                    stopAction: { [weak self] in self?.stopGifRecording() },
                    cancelAction: { [weak self] in
                        self?.gifRecorder.cancel()
                        self?.gifHUD.dismiss()
                        self?.isRecordingGif = false
                        self?.showToast(L10n.t("已取消录制"))
                    })
        gifRecorder.start(region: region,
                          showCursor: snapshot.showCursorInCaptures,
                          fps: Double(snapshot.gifFrameRate.rawValue),
                          maxWidth: CGFloat(snapshot.gifMaxWidth.rawValue))
        #if DEBUG
        // --demo-gif-auto-stop=<秒>：到点自动停止，便于合成输入做端到端验证
        if let seconds = Self.demoGifAutoStop {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.stopGifRecording()
            }
        }
        #endif
    }

    /// 停止并合成 GIF（HUD 停止按钮 / 菜单栏红色停止按钮 / 状态栏菜单共用；编码中重复调用为空操作）
    func stopGifRecording() {
        gifRecorder.stop()
    }

    private static func captureTitle() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return L10n.t("截图 %@", f.string(from: Date()))
    }

    /// 截图保存（NSSavePanel，PNG/JPEG/PDF）；返回 false = 用户取消
    @discardableResult
    private func saveCapturedImage(_ image: CGImage) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .pdf]
        panel.nameFieldStringValue = L10n.t("截屏 %d.png", Int(Date().timeIntervalSince1970))
        panel.canCreateDirectories = true
        if let dir = snapshot.lastExportDirectory {
            panel.directoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        snapshot.lastExportDirectory = url.deletingLastPathComponent().path

        let ext = url.pathExtension.lowercased()
        let format: ExportFormat
        if ext == "pdf" {
            format = .pdf
        } else if ["jpg", "jpeg"].contains(ext) {
            format = .image(.jpeg)
        } else {
            format = .image(.png)
        }

        var options = ExportOptions(format: format)
        options.quality = 0.92
        Task.detached {
            do {
                try ImageExporter.export(image, to: url, options: options)
                await MainActor.run { self.showToast(L10n.t("已保存：%@", url.lastPathComponent)) }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                await MainActor.run { self.showError(L10n.t("保存失败：%@", message)) }
            }
        }
        return true
    }

    func pinCurrentImage() {
        guard let image = exportableImage(includeAnnotations: !annotations.isEmpty) else { return }
        // 覆盖主窗口里图片当前显示的位置；无有效视口矩形时由贴图控制器回退右下角
        let frame = currentImageScreenFrame().map { preferred in
            let screen = NSScreen.screens.first {
                $0.frame.contains(CGPoint(x: preferred.midX, y: preferred.midY))
            } ?? NSScreen.main
            guard let visible = screen?.visibleFrame else { return preferred }
            return PinPlacement.constrainedFrame(preferred: preferred, visibleScreen: visible)
        }
        PinWindowController.shared.pin(image: image,
                                       title: document?.url?.lastPathComponent ?? L10n.t("贴图"),
                                       frame: frame)
        showToast(L10n.t("已贴图置顶"))
    }

    /// 主视口里图片当前显示矩形 → AppKit 全局屏幕坐标（y-up）。
    /// `status.contentRect` 是视口坐标（isFlipped=y-down），convert 会处理翻转。
    private func currentImageScreenFrame() -> CGRect? {
        guard let view = zoomPanView, let window = view.window else { return nil }
        let content = status.contentRect
        guard content.width > 1, content.height > 1 else { return nil }
        let visible = content.intersection(view.bounds)
        guard visible.width > 1, visible.height > 1 else { return nil }
        let inWindow = view.convert(visible, to: nil)
        let onScreen = window.convertToScreen(inWindow)
        guard onScreen.width > 1, onScreen.height > 1 else { return nil }
        return onScreen
    }

    // MARK: - 快捷键

    /// 非录制场景修改截图快捷键（如「恢复默认」）；返回 nil 表示成功。
    /// 录制流程由 ShortcutRecorderView + GlobalHotKeys.begin/endRecording 负责。
    @discardableResult
    func setCaptureShortcut(_ spec: ShortcutSpec) -> String? {
        if GlobalHotKeys.shared.isRecording {
            return L10n.t("请先结束快捷键录制")
        }
        switch ShortcutValidation.check(spec) {
        case .ok:
            break
        case .missingModifier:
            return L10n.t("快捷键需包含 ⌘ / ⌃ / ⌥ 至少一个修饰键")
        case .reservedSystem:
            return L10n.t("该组合是系统保留快捷键，请换一个")
        case .duplicateFixed:
            return L10n.t("该组合已被 截屏识别文字 / GIF / 长截图 / 延时截图 / 贴图剪贴板使用")
        }
        let status = GlobalHotKeys.shared.updateCapture(spec)
        guard status.isOK else { return status.displayMessage }
        if snapshot.captureShortcut != spec {
            snapshot.captureShortcut = spec
        }
        return nil
    }

    /// 贴图剪贴板（全局热键 ⌃⌘P / 菜单）
    func pinClipboard() {
        switch ClipboardService.read() {
        case .image(let cg):
            pinImage(cg, region: nil)
        case .url(let url):
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            guard exists, !isDir.boolValue, ImageFormat.isSupported(url: url) else {
                showToast(L10n.t("剪贴板没有图片"))
                return
            }
            Task { @MainActor in
                do {
                    let doc = try await ImageLoader.loadDocument(url: url)
                    self.pinImage(doc.image, region: nil)
                } catch {
                    self.showError(L10n.t("贴图失败：%@", error.localizedDescription))
                }
            }
        case .gifData(let data, let name):
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("pw-pin-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent(name)
            guard (try? data.write(to: file)) != nil,
                  let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                showToast(L10n.t("剪贴板 GIF 无法读取"))
                return
            }
            pinImage(image, region: nil)
        case .none:
            showToast(L10n.t("剪贴板没有图片"))
        }
    }

    // MARK: - 私有

    /// 直接载入内存位图文档（拖入/粘贴的图像数据）
    func loadRawDocument(_ doc: ImageDocument) {
        cancelPendingLoad()
        setDocument(doc)
        browser.clear()
        folderScanToken &+= 1   // 在途的文件夹扫描结果作废
        folderIndex = nil
        folderCount = 0
    }

    /// Esc 优先级：取消文字编辑(画布自理) → 取消选中标注 → 退出标注模式 → 取消裁剪 → 退出全屏 → 清空文档 → 关闭窗口
    func handleEscape() {
        if isAnnotateMode {
            if selectedAnnotationID != nil {
                selectedAnnotationID = nil
                return
            }
            toggleAnnotateMode()
            return
        }
        if isOCRSelectionMode {
            exitOCRSelectionMode()
            return
        }
        if isCropMode {
            cancelCrop()
            return
        }
        if let w = NSApp.keyWindow, w.styleMask.contains(.fullScreen) {
            w.toggleFullScreen(nil)
            return
        }
        if document != nil {
            stopSlideshow()   // 幻灯片中 Esc：停止定时器（否则下一拍又把图拉回来）
            clearDocument()
            return
        }
        NSApp.keyWindow?.close()
    }

    // MARK: - 标注草稿（会话内）

    private static func draftKey(for doc: ImageDocument) -> String {
        guard let url = doc.url else { return "mem-\(UUID().uuidString)" }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(url.standardizedFileURL.path)|\(Int(mtime))|\(Int(doc.pixelSize.width))x\(Int(doc.pixelSize.height))"
    }

    private func saveCurrentDraft() {
        guard let key = currentDocumentKey else { return }
        // 有像素编辑（旋转/裁剪/缩放）时标注坐标已变换，不能按未编辑文件恢复
        if history.count > 0 {
            annotationDrafts.removeValue(forKey: key)
            annotationDraftOrder.removeAll { $0 == key }
            return
        }
        if annotations.isEmpty {
            // 用户删空标注时清掉旧草稿，避免再次打开时“复活”已删除的元素
            annotationDrafts.removeValue(forKey: key)
            annotationDraftOrder.removeAll { $0 == key }
            return
        }
        annotationDrafts[key] = annotations
        annotationDraftOrder.removeAll { $0 == key }
        annotationDraftOrder.append(key)
        while annotationDraftOrder.count > 20 {
            let evicted = annotationDraftOrder.removeFirst()
            annotationDrafts.removeValue(forKey: evicted)
        }
    }

    private func loadDraft(key: String?) -> [Annotation] {
        guard let key, let draft = annotationDrafts[key] else { return [] }
        annotationDraftOrder.removeAll { $0 == key }
        annotationDraftOrder.append(key)
        return draft
    }

    private func publishFolder() {
        folderCount = browser.items.count
        folderIndex = browser.currentIndex
    }
}
