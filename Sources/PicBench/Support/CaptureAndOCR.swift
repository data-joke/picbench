import AppKit
import ImageIO
import PicCore

// MARK: - 截图 MVP（screencapture 交互选区 → 剪贴板 → 打开）

enum CaptureService {
    /// 系统截图工具交互选区，结果进剪贴板；完成后回调（主线程，captured=确实截到新图）。
    /// 以「退出码 0 且剪贴板 changeCount 变化」判定成功——此前取消截图会把旧剪贴板内容误当结果打开。
    static func interactiveCaptureToClipboard(completion: @escaping (Bool) -> Void) {
        let changeCountBefore = NSPasteboard.general.changeCount
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-c"]
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async { completion(false) }
                return
            }
            process.waitUntilExit()
            let captured = process.terminationStatus == 0
                && NSPasteboard.general.changeCount != changeCountBefore
            DispatchQueue.main.async { completion(captured) }
        }
    }
}

// MARK: - 贴图置顶（无边框浮动小窗）

/// 无边框贴图面板：可成为 key（标注快捷键需要），但不激活宿主 App。
final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PinWindowController: NSObject, ObservableObject {
    static let shared = PinWindowController()

    /// 单张贴图的完整状态（列表/持久化/透明度/穿透都基于它）
    final class PinRecord {
        let id: UUID
        let panel: NSPanel
        let content: PinContentView
        let delegate: PinViewportDelegate
        var closeToken: NSObjectProtocol?
        var title: String
        var alpha: CGFloat = 1
        var clickThrough = false

        init(id: UUID = UUID(), panel: NSPanel, content: PinContentView,
             delegate: PinViewportDelegate, title: String) {
            self.id = id
            self.panel = panel
            self.content = content
            self.delegate = delegate
            self.title = title
        }
    }

    @Published private(set) var version = 0
    private var records: [PinRecord] = []
    private let maxPins = 20
    /// 恢复过程中不写 manifest，避免用“尚未恢复标注”的中间态覆盖原文件
    private var isRestoring = false

    /// 把图片钉在浮动置顶窗口（复用 ZoomPanNSView 缩放平移）。
    /// - Parameter frame: AppKit 全局坐标（y-up）的初始 frame；nil 时回退到主屏右下角级联。
    ///   截图贴图传选区（原位），主窗口 ⌥P 传图片当前显示位置。
    @discardableResult
    func pin(image: CGImage, title: String, frame: CGRect?, id: UUID = UUID()) -> UUID {
        // 数量上限：超过时关闭最旧的一张，避免无界增长
        if records.count >= maxPins, let oldest = records.first {
            close(id: oldest.id)
        }
        let visibleScreen = NSScreen.main?.visibleFrame ?? .zero
        let imageSize = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        let resolvedFrame: CGRect
        if let frame, frame.width >= 1, frame.height >= 1 {
            resolvedFrame = frame
        } else {
            resolvedFrame = PinPlacement.cascadeFrame(size: imageSize,
                                                      visibleScreen: visibleScreen,
                                                      index: records.count)
        }
        let size = resolvedFrame.size

        let panel = PinPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .resizable, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.title = title
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.isMovable = true
        panel.acceptsMouseMovedEvents = true
        panel.contentMinSize = NSSize(width: PinPlacement.minPinSize.width,
                                      height: PinPlacement.minPinSize.height)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let content = PinContentView(frame: NSRect(origin: .zero, size: size),
                                     image: image, panel: panel)
        let pinDelegate = PinViewportDelegate(panel: panel)
        content.attach(delegate: pinDelegate)
        panel.contentView = content
        panel.setFrame(resolvedFrame, display: false)
        panel.orderFrontRegardless()

        let record = PinRecord(id: id, panel: panel, content: content, delegate: pinDelegate, title: title)
        // 只捕获 id，避免 record → content → model → closure → record 的循环引用
        let pinID = record.id
        content.model.onSetAlpha = { [weak self] value in
            self?.setAlpha(value, id: pinID)
        }
        content.model.onToggleClickThrough = { [weak self] in
            self?.toggleClickThrough(id: pinID)
        }
        records.append(record)
        version += 1

        // 关闭时移除引用与观察者 token（此前 token 永不移除，每贴一张泄漏一个闭包）
        let obs = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                         object: panel, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, let closed = note.object as? NSPanel,
                      let record = self.records.first(where: { $0.panel === closed }) else { return }
                if let token = record.closeToken {
                    NotificationCenter.default.removeObserver(token)
                    record.closeToken = nil
                }
                self.records.removeAll { $0 === record }
                self.version += 1
                self.writeManifest()
            }
        }
        record.closeToken = obs
        saveState()
        return record.id
    }

    var count: Int { records.count }

    struct PinSummary: Identifiable {
        let id: UUID
        let title: String
    }

    /// 菜单栏/设置页用的贴图列表
    var summaries: [PinSummary] {
        records.map { PinSummary(id: $0.id, title: $0.title) }
    }

    func focus(id: UUID) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        record.panel.deminiaturize(nil)
        record.panel.orderFrontRegardless()
    }

    func close(id: UUID) {
        records.first { $0.id == id }?.panel.close()
    }

    func setAlpha(_ alpha: CGFloat, id: UUID) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        let clamped = min(max(alpha, 0.2), 1)
        record.alpha = clamped
        record.panel.alphaValue = clamped
        saveState()
    }

    func toggleClickThrough(id: UUID) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        record.clickThrough.toggle()
        record.panel.ignoresMouseEvents = record.clickThrough
        record.content.model.isClickThrough = record.clickThrough
        version += 1
        saveState()
    }

    /// 穿透后鼠标无法再点回贴图，提供菜单栏统一关闭
    func disableAllClickThrough() {
        for record in records where record.clickThrough {
            record.clickThrough = false
            record.panel.ignoresMouseEvents = false
            record.content.model.isClickThrough = false
        }
        version += 1
        saveState()
    }

    /// 恢复所有隐藏/最小化的贴图（Snipaste 式最小化由菜单栏恢复）。
    func showAll() {
        for record in records {
            record.panel.deminiaturize(nil)
            record.panel.orderFrontRegardless()
        }
    }

    func closeAll() {
        for record in records { record.panel.close() }
    }

    // MARK: 持久化（可选；默认不恢复）

    private struct PinManifest: Codable {
        struct Entry: Codable {
            var id: UUID
            var file: String
            var frame: CGRect
            var title: String
            var alpha: CGFloat
            var clickThrough: Bool
            var annotations: [Annotation]
        }
        var version: Int = 1
        var entries: [Entry]
    }

    /// 贴图目录（Application Support/PicBench/pins），访问即确保存在
    private static var pinsDirectory: URL { pinsDirectoryURL(create: true) }

    /// 只算路径、可选创建：启动时的旧版目录迁移要在目录被创建之前拿到目标路径
    static func pinsDirectoryURL(create: Bool) -> URL {
        let base = (FileManager.default.urls(for: .applicationSupportDirectory,
                                             in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("PicBench/pins", isDirectory: true)
        if create {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        return base
    }

    /// 保存贴图状态。贴图底图不可变，所以只在对应 PNG 不存在时才导出；
    /// 透明度 / 鼠标穿透等变化只写清单。此前每次状态变化都在主线程把全部贴图重编码一遍
    /// （5K 图单张约 350ms）。
    /// - Parameter synchronous: 退出时用：没有机会等后台任务完成
    func saveState(synchronous: Bool = false) {
        guard !isRestoring else { return }
        // 未开启“重启恢复”时不落盘：避免默认把截图写入 Application Support
        guard SettingsSnapshot.load().restorePinsOnLaunch else { return }
        let dir = Self.pinsDirectory
        // 只带走图像和目标路径，不把贴图记录带进后台任务
        var pending: [(image: CGImage, url: URL)] = []
        for record in records {
            let url = dir.appendingPathComponent("\(record.id.uuidString).png")
            if !FileManager.default.fileExists(atPath: url.path) {
                pending.append((record.content.model.baseImage, url))
            }
        }
        let options = ExportOptions(format: .image(.png))
        let exports = { [pending] in
            for item in pending {
                try? ImageExporter.export(item.image, to: item.url, options: options)
            }
        }
        if pending.isEmpty {
            writeManifest()
        } else if synchronous {
            exports()
            writeManifest()
        } else {
            Task.detached(priority: .utility) { [weak self] in
                exports()
                // 导出期间应用可能已退出：无人接收就不必再回主线程
                guard let self else { return }
                await self.writeManifest()
            }
        }
    }

    /// 按当前贴图列表写清单并清理孤儿文件（不编码图像，可在主线程随时调用）。
    /// 后台导出完成后再调用一次即可反映最新状态；文件尚未生成的贴图不进清单，
    /// 恢复时会被跳过，与此前「导出失败则不进清单」一致。
    private func writeManifest() {
        let dir = Self.pinsDirectory
        var entries: [PinManifest.Entry] = []
        for record in records {
            let filename = "\(record.id.uuidString).png"
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(filename).path) else { continue }
            entries.append(.init(id: record.id, file: filename, frame: record.panel.frame,
                                 title: record.title, alpha: record.alpha,
                                 clickThrough: record.clickThrough,
                                 annotations: record.content.model.annotations))
        }
        let manifest = PinManifest(entries: entries)
        if let data = try? JSONEncoder().encode(manifest) {
            try? data.write(to: dir.appendingPathComponent("manifest.json"),
                            options: .atomic)
        }
        // 清理已关闭/已淘汰贴图留下的 PNG，目录大小与当前贴图数一致。
        // 跳过 "." 开头的文件：后台导出可能正在写临时文件
        let keep = Set(records.map { "\($0.id.uuidString).png" })
        if let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            for file in files where file.hasSuffix(".png") && !file.hasPrefix(".") && !keep.contains(file) {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(file))
            }
        }
    }

    func restoreState() {
        let snapshot = SettingsSnapshot.load()
        guard snapshot.restorePinsOnLaunch else { return }
        let dir = Self.pinsDirectory
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(PinManifest.self, from: data) else { return }
        isRestoring = true
        defer {
            isRestoring = false
            saveState()
        }
        for entry in manifest.entries {
            let url = dir.appendingPathComponent(entry.file)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            let frame = Self.restoredFrame(entry.frame)
            pin(image: image, title: entry.title, frame: frame, id: entry.id)
            if let record = records.last {
                record.alpha = entry.alpha
                record.panel.alphaValue = entry.alpha
                record.clickThrough = entry.clickThrough
                record.panel.ignoresMouseEvents = entry.clickThrough
                record.content.model.isClickThrough = entry.clickThrough
                record.content.model.restoreAnnotations(entry.annotations)
            }
        }
        version += 1
    }

    private static func restoredFrame(_ saved: CGRect) -> CGRect {
        let visible = NSScreen.screens.first {
            $0.visibleFrame.intersects(saved)
        }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        guard visible.width > 1, visible.height > 1 else { return saved }
        let clipped = saved.intersection(visible.insetBy(dx: 8, dy: 8))
        if clipped.width >= PinPlacement.minPinSize.width,
           clipped.height >= PinPlacement.minPinSize.height {
            return clipped
        }
        return PinPlacement.constrainedFrame(preferred: saved, visibleScreen: visible)
    }
}

/// 贴图窗口轻量事件处理：同步视口状态给标注画布；右键菜单交给 PinAnnotationModel
@MainActor
final class PinViewportDelegate: NSObject, ZoomPanViewDelegate {
    weak var panel: NSPanel?
    weak var contentView: PinContentView?

    init(panel: NSPanel) {
        self.panel = panel
    }

    func viewportStatusChanged(state: ViewState, percent: Int, contentRect: CGRect) {
        guard let status = contentView?.model.status else { return }
        status.viewState = state
        status.percent = percent
        status.contentRect = contentRect
        // 贴图窗没有 SwiftUI host 调用 refreshIfDirty；缩放/平移后必须手动重绘画布
        contentView?.canvas.needsDisplay = true
    }

    func viewportNavigate(delta: Int) {}
    func viewportKeyAction(_ action: ViewportKeyAction) {
        // 视口是第一响应者 = 普通模式：Esc / Delete / Backspace 等效左上角关闭按钮。
        // 标注模式下这些按键由画布先消费（Esc 退出标注、Delete 删选中元素），不会到这里。
        guard action == .escape || action == .delete else { return }
        let mods = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        guard mods.isDisjoint(with: [.command, .option, .control]) else { return }   // ⌘/⌥/⌃ 组合不触发；Fn+Delete 放行
        guard let model = contentView?.model else { return }
        if action == .escape { model.handleEscape() } else { model.handleDelete() }
    }
    func viewportDidDropURLs(_ urls: [URL]) {}
    func viewportDidDropImage(_ image: CGImage) {}
    func viewportHover(at point: NSPoint?) {}
    func viewportPickColor(at point: NSPoint) {
        guard let contentView else { return }
        contentView.model.pickColor(at: point, state: contentView.model.status.viewState)
    }

    func viewportShowContextMenu(at point: NSPoint, in view: NSView) {
        guard let menu = contentView?.model.buildContextMenu() else { return }
        menu.popUp(positioning: nil, at: point, in: view)
    }
}
