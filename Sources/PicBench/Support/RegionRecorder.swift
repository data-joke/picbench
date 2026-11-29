import AppKit
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import PicCore
import os

private let gifLogger = Logger(subsystem: "cn.datajoke.PicBench", category: "gif")

// MARK: - 区域 GIF 录制（ScreenCaptureKit 采集 → 降采样 → 帧合并 → 流式落盘编码）

/// 采集改用 ScreenCaptureKit：`CGDisplayStream` 自 macOS 15 起废弃，
/// 在当前系统上构造直接返回 nil（表现为点 GIF 后窗口瞬间关闭、无任何提示）。
final class RegionRecorder: NSObject {

    enum State { case idle, recording, encoding }

    /// 状态锁：主线程（start/stop/cancel/ticker）与采集队列（帧回调）都会读写
    private let lock = NSLock()
    private var _state: State = .idle
    private var runID: UInt64 = 0

    var state: State {
        lock.lock(); defer { lock.unlock() }
        return _state
    }
    private func setState(_ s: State) {
        lock.lock(); _state = s; lock.unlock()
    }
    private func beginRun() -> UInt64 {
        lock.lock(); runID &+= 1; let v = runID; lock.unlock()
        return v
    }
    private func isCurrent(_ id: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return runID == id
    }

    /// 录制参数（fps / targetWidth 由设置传入；默认值 = 此前固定行为）
    struct Config {
        var fps: Double = 10
        var targetWidth: CGFloat = 720
        var maxDuration: Double = 300          // 5 分钟护栏
        var diffThreshold: Double = 2.5
        var showsCursor: Bool = false
        static let `default` = Config()
    }

    // 回调（主线程）
    var onTick: ((_ elapsed: Double, _ frames: Int, _ encodedBytes: Int64) -> Void)?
    var onFinish: ((_ url: URL?) -> Void)?
    /// 最近一次启动失败的原因（nil 表示启动成功；"无可用帧"由 onFinish(nil) 单独判断）
    private(set) var lastError: String?

    /// 采集→编码共享 CIContext（GPU 优先；CVPixelBuffer→缩放全硬件路径）
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var stream: SCStream?
    private var streamOutput: GIFStreamOutput?
    private let workQueue = DispatchQueue(label: "pw.gif.encode", qos: .userInitiated)
    private var encoder: GifEncoder?

    private func setEncoder(_ value: GifEncoder?) {
        lock.lock(); encoder = value; lock.unlock()
    }
    private func currentEncoder() -> GifEncoder? {
        lock.lock(); defer { lock.unlock() }
        return encoder
    }
    /// 取走编码器的所有权；之后启动的新录制会拿到新的实例，旧清理不会误伤
    private func takeEncoder() -> GifEncoder? {
        lock.lock(); defer { lock.unlock() }
        let value = encoder
        encoder = nil
        return value
    }
    private var config = Config.default
    private var startedAt: CFTimeInterval = 0
    private var lastEncoded: CFTimeInterval = 0
    private var lastSignature: [UInt8]?
    private var accDelay: Double = 0           // 未变化帧的累计时长
    private var pendingFrame: CGImage?         // 待编码的最近帧（合并段的代表帧）
    private var encodedFrames = 0

    private var encodedFrameCount: Int {
        lock.lock(); defer { lock.unlock() }
        return encodedFrames
    }
    private func incrementEncodedFrames() {
        lock.lock(); encodedFrames += 1; lock.unlock()
    }
    private var ticker: Timer?
    private var outputURL: URL?
    private var reachedLimit = false
    private var scaleTo: CGSize = .zero

    /// 开始录制（region：AppKit 全局坐标；fps / maxWidth 来自设置，缺省为历史固定值）
    func start(region: CGRect, showCursor: Bool = false,
               fps: Double = Config.default.fps, maxWidth: CGFloat = Config.default.targetWidth) {
        guard state == .idle else { return }
        setState(.recording)
        let id = beginRun()
        config = Config.default
        // 防御：非法值（0 / 负数）回退默认，避免除零与「宽度上限为 0 = 无上限」
        config.fps = fps > 0 ? fps : Config.default.fps
        config.targetWidth = maxWidth > 0 ? maxWidth : Config.default.targetWidth
        config.showsCursor = showCursor
        lastError = nil

        let screenFrame = CaptureGeometry.screenFrame(for: region, screens: NSScreen.screens.map(\.frame))
        let sourceRect = CaptureGeometry.sourceRect(for: region, onScreen: screenFrame)
        let screen = NSScreen.screens.first { $0.frame == screenFrame }
            ?? CaptureGrabber.screen(containing: region)
        let scale = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let pixelSize = CGSize(width: max(1, (sourceRect.width * scale).rounded()),
                               height: max(1, (sourceRect.height * scale).rounded()))
        // 只缩不放：小选区保持原生尺寸；高/面积上限随所选宽度等比放大
        let limits = GifScale.limits(maxWidth: config.targetWidth)
        scaleTo = GifScale.fittedSize(native: pixelSize, maxWidth: config.targetWidth,
                                      maxHeight: limits.maxHeight, maxPixels: limits.maxPixels)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pw-gif-out-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent(L10n.t("录屏.gif"))
        outputURL = out
        setEncoder(GifEncoder(url: out))
        startedAt = CACurrentMediaTime()
        lastEncoded = 0
        lastSignature = nil
        accDelay = 0
        pendingFrame = nil
        encodedFrames = 0
        reachedLimit = false

        Task { [weak self] in
            guard let self else { return }
            do {
                // 与截图相同的权限/SDK 路径：已在当前系统验证可用
                let content = try await SCShareableContent.excludingDesktopWindows(false,
                                                                                   onScreenWindowsOnly: false)
                // 按 CGDirectDisplayID 精确匹配；拿不到 ID 时才退回第一块屏
                let targetID = screen.flatMap(CaptureGrabber.displayID(for:))
                guard let display = targetID.flatMap({ id in
                        content.displays.first { $0.displayID == id }
                      }) ?? (targetID == nil ? content.displays.first : nil) else {
                    throw RecorderError.noDisplay
                }
                guard self.isCurrent(id), self.state == .recording else { return }

                // HUD/控制条已设置 sharingType=.none；不按进程排除全部窗口，
                // 否则用户贴图与主窗口会被从录制画面中抹掉。
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let cfg = SCStreamConfiguration()
                cfg.sourceRect = sourceRect
                // 直接按目标尺寸抓取（只缩不放，小选区即原生尺寸）：缩放由系统在采集端完成，
                // 不必先抓原生分辨率（5K 屏单帧 59MB × 队列深度 5）再在应用内缩小
                cfg.width = Int(scaleTo.width)
                cfg.height = Int(scaleTo.height)
                cfg.pixelFormat = kCVPixelFormatType_32BGRA
                cfg.showsCursor = self.config.showsCursor
                // 采集间隔 = 1/fps（预设档位均整除 600，间隔精确）。此前固定按 15 fps 采集再节流，
                // 10 fps 下每隔一帧被丢弃，实际约 7.5 fps；SCK 每个间隔最多出 1 帧、内容不变时不出帧，
                // 下方 0.9×fps 的节流保留作护栏。
                cfg.minimumFrameInterval = CMTime(seconds: 1.0 / self.config.fps, preferredTimescale: 600)
                cfg.queueDepth = 5
                cfg.captureResolution = .best

                let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
                let output = GIFStreamOutput(recorder: self)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: self.workQueue)
                self.stream = stream
                self.streamOutput = output
                try await stream.startCapture()

                // 启动期间用户可能已点停止/取消
                guard self.isCurrent(id), self.state == .recording else {
                    try? await stream.stopCapture()
                    return
                }
                gifLogger.notice("[PW-GIF] SCStream started \(Int(scaleTo.width))x\(Int(scaleTo.height)) (native \(Int(pixelSize.width))x\(Int(pixelSize.height))) fps=\(self.config.fps)")
            } catch {
                gifLogger.error("[PW-GIF] start failed: \(error.localizedDescription, privacy: .public)")
                self.failStart(id: id, message: L10n.t("GIF 录制启动失败：%@", error.localizedDescription))
            }
        }

        // 用 .common mode：保存面板/菜单打开时 5 分钟护栏也不能暂停
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.state == .recording else { return }
            let elapsed = CACurrentMediaTime() - self.startedAt
            self.onTick?(elapsed, self.encodedFrameCount, self.encodedBytes)
            if elapsed >= self.config.maxDuration {
                self.reachedLimit = true
                self.stop()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// 已落盘的帧体积（最终 GIF 在录制结束时才合成，此前读输出文件恒为 0）
    private var encodedBytes: Int64 {
        currentEncoder()?.encodedBytes ?? 0
    }

    /// 启动失败：清理半成品并回到 idle（主线程回调）
    private func failStart(id: UInt64, message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrent(id), self.state == .recording else { return }
            self.setState(.idle)
            self.ticker?.invalidate()
            self.ticker = nil
            let stream = self.stream
            self.stream = nil
            self.streamOutput = nil
            self.requestStop(stream)
            let out = self.outputURL
            self.outputURL = nil
            // 帧回调可能仍在队列里：清理也投递到同一串行队列，保证顺序
            // 先取走旧编码器所有权，再异步清理；新录制若已开始会创建新实例
            let oldEncoder = self.takeEncoder()
            self.workQueue.async {
                oldEncoder?.cleanupFrames()
                if let out { try? FileManager.default.removeItem(at: out.deletingLastPathComponent()) }
            }
            self.lastError = message
            self.onFinish?(nil)
        }
    }

    /// 停止并编码（结果 onFinish 回调，主线程）
    func stop() {
        guard state == .recording else { return }
        setState(.encoding)
        _ = beginRun()
        ticker?.invalidate()
        ticker = nil
        let stream = self.stream
        self.stream = nil
        requestStop(stream)

        workQueue.async { [weak self] in
            guard let self else { return }
            // flush 尾帧（encoder 尚未置空）
            self.flushPending()
            let enc = self.takeEncoder()
            var url: URL?
            if let enc {
                url = try? enc.finalize()
                enc.cleanupFrames()
            }
            DispatchQueue.main.async {
                self.setState(.idle)
                self.outputURL = nil
                self.streamOutput = nil
                gifLogger.notice("[PW-GIF] stopped frames=\(self.encodedFrameCount) url=\(url?.path ?? "nil", privacy: .public)")
                self.onFinish?(url)
            }
        }
    }

    func cancel() {
        guard state == .recording else { return }
        setState(.idle)
        _ = beginRun()
        ticker?.invalidate()
        ticker = nil
        let stream = self.stream
        self.stream = nil
        self.streamOutput = nil
        requestStop(stream)
        let out = outputURL
        outputURL = nil
        // 先取走旧编码器所有权，再等已入队的帧处理完后清理
        let oldEncoder = takeEncoder()
        workQueue.async {
            oldEncoder?.cleanupFrames()
            if let out { try? FileManager.default.removeItem(at: out.deletingLastPathComponent()) }
        }
    }

    /// 采集链路中途失败（显示器休眠/拔插/权限撤销）：丢弃本次录制并回报原因
    func interrupt(message: String) {
        guard state == .recording else { return }
        lastError = message
        cancel()
        DispatchQueue.main.async { [weak self] in
            self?.onFinish?(nil)
        }
    }

    var reachedDurationLimit: Bool { reachedLimit }

    // MARK: 帧处理（workQueue）

    fileprivate func handle(sampleBuffer: CMSampleBuffer) {
        guard state == .recording, CMSampleBufferIsValid(sampleBuffer) else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        processFrame(pixelBuffer: pixelBuffer, timestamp: CACurrentMediaTime())
    }

    private func processFrame(pixelBuffer: CVImageBuffer, timestamp: CFTimeInterval) {
        guard state == .recording else { return }
        // 帧率节流：目标 fps 以上丢弃；首帧按标称间隔计时
        let delay: Double
        if lastEncoded == 0 {
            delay = 1.0 / config.fps
            lastEncoded = timestamp
        } else {
            let minGap = 1.0 / config.fps * 0.9
            guard timestamp - lastEncoded >= minGap else { return }
            delay = timestamp - lastEncoded
            lastEncoded = timestamp
        }

        // CVPixelBuffer（已由 sourceRect 裁到选区）→ 降采样（CI 全硬件路径）
        let ci = CIImage(cvImageBuffer: pixelBuffer)
        let extent = ci.extent
        guard extent.width > 0, extent.height > 0 else { return }
        let sx = scaleTo.width / extent.width
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: sx, y: sx))
        guard let frame = Self.ciContext.createCGImage(scaled, from: CGRect(origin: .zero, size: scaleTo)) else {
            return
        }

        // 差异检测（与上一编码候选帧比较；静态画面不落盘只累加 delay）
        var changed = true
        if let sig = FrameDiff.grayscaleSignature(frame) {
            if let last = lastSignature {
                // 复用 PicCore 的已测纯函数，避免测试与运行时实现分叉
                changed = !FrameDiff.isSame(sig, last, threshold: config.diffThreshold)
            }
            lastSignature = sig
        }
        if changed {
            flushPending()
            pendingFrame = frame
            accDelay = delay
        } else {
            accDelay += delay
            // 合并上限 0.5s：强制输出当前帧作为新段
            if accDelay >= 0.5 {
                pendingFrame = frame
                flushPending()
            }
        }
    }

    private func flushPending() {
        guard let frame = pendingFrame, accDelay >= 0.02, let encoder = currentEncoder() else {
            pendingFrame = nil
            return
        }
        encoder.append(frame, delay: accDelay)
        incrementEncodedFrames()
        pendingFrame = nil
        accDelay = 0
    }

    /// 异步停止采集；不阻塞主线程，结果不影响本地编码收尾
    private func requestStop(_ stream: SCStream?) {
        guard let stream else { return }
        Task { try? await stream.stopCapture() }
    }

    private enum RecorderError: LocalizedError {
        case noDisplay
        var errorDescription: String? {
            switch self {
            case .noDisplay: return L10n.t("未找到匹配的显示器")
            }
        }
    }
}

// MARK: - SCStream 错误回调（显示器休眠/拔插/权限撤销）

extension RegionRecorder: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state == .recording else { return }
            self.interrupt(message: L10n.t("GIF 录制中断：%@", error.localizedDescription))
        }
    }
}

// MARK: - SCStream 输出（回调投递到 RegionRecorder 的编码队列）

private final class GIFStreamOutput: NSObject, SCStreamOutput {
    private weak var recorder: RegionRecorder?

    init(recorder: RegionRecorder) {
        self.recorder = recorder
    }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen else { return }
        recorder?.handle(sampleBuffer: sampleBuffer)
    }
}
