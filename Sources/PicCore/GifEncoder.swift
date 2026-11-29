import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - GIF 流式编码（帧落盘 + 逐帧追加，内存恒定）

public final class GifEncoder {

    private let fileURL: URL
    private let frameDir: URL
    private var frameFiles: [URL] = []
    private var frameDelays: [Double] = []
    /// 已落盘帧的累计字节数（录制 HUD 的进度指示；最终 GIF 会在合成时重新压缩，比它小）
    private var bytesWritten: Int64 = 0
    private let lock = NSLock()

    public init(url: URL) {
        self.fileURL = url
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pw-gif-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.frameDir = dir
    }

    /// 追加一帧（同步写 PNG 落盘，帧图可立即释放；Finalize 时统一合成为 GIF）
    public func append(_ image: CGImage, delay: Double) {
        let name = frameDir.appendingPathComponent("f\(String(format: "%05d", frameFiles.count)).png")
        guard let dest = CGImageDestinationCreateWithURL(name as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: name.path)[.size] as? Int64) ?? 0
        lock.lock()
        frameFiles.append(name)
        frameDelays.append(max(0.02, delay))
        bytesWritten += size
        lock.unlock()
    }

    /// 已落盘帧的累计字节数（线程安全）
    public var encodedBytes: Int64 {
        lock.lock(); defer { lock.unlock() }
        return bytesWritten
    }

    /// 合成 GIF（读回各帧流式追加）。完成后临时帧目录由调用方清理。
    public func finalize(loopCount: Int = 0) throws -> URL {
        lock.lock()
        let files = frameFiles
        let delays = frameDelays
        lock.unlock()
        guard !files.isEmpty else { throw GifError.noFrames }
        guard let dest = CGImageDestinationCreateWithURL(fileURL as CFURL,
                                                         UTType.gif.identifier as CFString,
                                                         files.count, nil) else {
            throw GifError.destinationFailed
        }
        // 循环次数（0 = 无限循环）
        let container: [CFString: Any] = [kCGImagePropertyGIFLoopCount as CFString: loopCount]
        CGImageDestinationSetProperties(dest, container as CFDictionary)

        for (i, file) in files.enumerated() {
            guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            // 帧级 delay 须嵌在 GIFDictionary 内（顶层 key 会被忽略，读回恒为默认 0.1）
            let frameProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary as CFString: [
                    kCGImagePropertyGIFDelayTime as CFString: delays[i],
                ],
            ]
            CGImageDestinationAddImage(dest, img, frameProps as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { throw GifError.finalizeFailed }
        return fileURL
    }

    /// 清理临时帧目录（合成后调用；合成失败时保留现场便于诊断——由 TempSweeper 24h 兜底）
    public func cleanupFrames() {
        try? FileManager.default.removeItem(at: frameDir)
    }

    public enum GifError: LocalizedError {
        case noFrames, destinationFailed, finalizeFailed
        public var errorDescription: String? {
            switch self {
            case .noFrames: return "没有可编码的帧"
            case .destinationFailed: return "GIF 目标文件创建失败"
            case .finalizeFailed: return "GIF 编码失败"
            }
        }
    }
}

// MARK: - 帧合并策略（纯函数，可单测）

public enum GifFrameMerge {

    /// 计算实际编码帧：连续「未变化」的帧不编码，其 delay 累加到最近一次变化帧
    /// （静态画面 GIF 体积 x3~x10 压缩的关键；微信聊天截图场景大部分时间静止）
    /// - Parameters:
    ///   - delays: 每采集帧的时长（秒）
    ///   - changed: 每帧与前一帧是否变化（首帧恒视为变化）
    ///   - maxMerge: 单帧最长合并时长（超过则强制输出一帧，避免 GIF 卡顿观感）
    /// - Returns: 实际编码帧的下标与各自累计 delay
    public static func plan(delays: [Double], changed: [Bool], maxMerge: Double = 0.5) -> [(index: Int, delay: Double)] {
        guard !delays.isEmpty else { return [] }
        var result: [(Int, Double)] = []
        var lastIndex = 0
        var acc = delays.isEmpty ? 0 : delays[0]
        var flags = changed
        if !flags.isEmpty { flags[0] = true }
        for i in 1..<delays.count {
            if flags[i] {
                // 变化：结算上一段
                if acc >= 0.02 { result.append((lastIndex, acc)) }
                lastIndex = i
                acc = delays[i]
            } else if acc + delays[i] > maxMerge {
                // 达到合并上限：输出当前段，接下来静止帧继续累积
                result.append((lastIndex, acc))
                acc = delays[i]
                // 本帧未变化也要有画面：用当前帧作为新段起点
                lastIndex = i
            } else {
                acc += delays[i]
            }
        }
        if acc >= 0.02 { result.append((lastIndex, acc)) }
        return result.map { (index: $0.0, delay: $0.1) }
    }
}

// MARK: - 帧差异检测（下采样灰度比较，纯函数，可单测）

public enum FrameDiff {

    /// 两帧视觉是否相同（32×32 灰度平均差 < 阈值）
    public static func isSame(_ a: CGImage, _ b: CGImage, threshold: Double = 2.5) -> Bool {
        guard let ga = grayscaleSignature(a), let gb = grayscaleSignature(b) else { return false }
        return isSame(ga, gb, threshold: threshold)
    }

    /// 复用已算好的签名（录制路径每帧只算一次）
    public static func isSame(_ a: [UInt8], _ b: [UInt8], threshold: Double = 2.5) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        var total = 0.0
        for i in 0..<min(a.count, b.count) {
            total += abs(Double(a[i]) - Double(b[i]))
        }
        return total / Double(min(a.count, b.count)) < threshold
    }

    /// 32×32 灰度签名（bytesPerRow 对齐安全读法）
    public static func grayscaleSignature(_ image: CGImage) -> [UInt8]? {
        let n = 32
        guard let ctx = CGContext(data: nil, width: n, height: n,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: n * n)
        var sig = [UInt8](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                sig[y * n + x] = px[y * ctx.bytesPerRow + x]
            }
        }
        return sig
    }
}
