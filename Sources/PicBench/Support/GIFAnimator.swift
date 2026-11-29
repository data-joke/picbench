import Foundation
import ImageIO
import CoreGraphics
import QuartzCore

/// GIF/APNG/WebP 帧动画驱动（按帧延迟逐帧驱动 CALayer）
final class GIFAnimator: NSObject {

    private struct Frame {
        let image: CGImage
        let delay: CFTimeInterval
    }

    /// 帧总像素预算（约 256MB RGBA；超限截断帧数避免长 GIF 拖垮内存）
    private static let totalPixelBudget = 64_000_000

    private var frames: [Frame] = []
    private var index = 0
    private var timer: Timer?
    private weak var layer: CALayer?
    /// 解码代次：stop() / start() 时递增，后台解码每帧检查。
    /// 此前 stop() 之后旧 GIF 仍会被整段解完才丢弃；且回到主线程安装帧时只检查 layer，
    /// start(A) 后立刻 start(B)，A 的帧可能装到 B 上。
    private let decodeToken = DecodeToken()

    /// 解码代次的载体：后台闭包持有它本身（而不是动画驱动对象）来查询是否已过期
    private final class DecodeToken {
        private let lock = NSLock()
        private var value = 0

        var current: Int {
            lock.lock(); defer { lock.unlock() }
            return value
        }

        func bump() {
            lock.lock(); value &+= 1; lock.unlock()
        }

        func isCurrent(_ expected: Int) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return value == expected
        }
    }

    /// 解码并开始循环播放。首帧同步显示，其余帧后台解码
    /// （此前在主线程一次性解码全部帧，百帧 GIF 打开即卡死数秒）
    func start(url: URL, layer: CALayer) {
        stop()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 1 else { return }

        self.layer = layer
        let generation = decodeToken.current   // stop() 已递增：此前在途的解码全部作废
        // 首帧立即显示：超大帧先按预算降采样，避免打开动画瞬间内存峰值
        if let raw = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let pixels = raw.width * raw.height
            let first: CGImage
            if pixels > Self.totalPixelBudget {
                let maxSide = max(1, Int(sqrt(Double(Self.totalPixelBudget))))
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxSide
                ]
                first = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) ?? raw
            } else {
                first = raw
            }
            let delay = Self.frameDelay(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
            frames = [Frame(image: first, delay: delay)]
            showNext()
        }
        // 其余帧后台解码
        let count = CGImageSourceGetCount(source)
        let token = decodeToken
        DispatchQueue.global(qos: .utility).async { [weak self, token] in
            var fs: [Frame] = []
            var usedPixels = 0
            for i in 0..<count {
                guard token.isCurrent(generation) else { return }   // 已停止 / 已切到别的图
                guard let img = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
                let pixels = img.width * img.height
                if usedPixels + pixels > Self.totalPixelBudget, !fs.isEmpty { break }
                usedPixels += pixels
                let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any]
                fs.append(Frame(image: img, delay: Self.frameDelay(props)))
            }
            DispatchQueue.main.async {
                guard let self, self.layer != nil,
                      token.isCurrent(generation) else { return }
                guard self.frames.count <= 1 else { return }   // 已在播放说明首帧表已替换，不覆盖
                guard fs.count > 1 else { return }
                self.frames = fs
            }
        }
    }

    func stop() {
        decodeToken.bump()
        timer?.invalidate()
        timer = nil
        frames.removeAll()
        index = 0
        layer = nil
    }

    // MARK: - Private

    @objc private func tick() {
        showNext()
    }

    private func showNext() {
        guard !frames.isEmpty, let layer else { return }
        let frame = frames[index % frames.count]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = frame.image
        CATransaction.commit()
        index += 1
        timer = Timer.scheduledTimer(timeInterval: max(0.02, frame.delay),
                                     target: self,
                                     selector: #selector(tick),
                                     userInfo: nil,
                                     repeats: false)
    }

    /// 帧延迟：GIF 读 GIFDictionary，APNG 的延迟键在 PNGDictionary 下（此前 APNG 全按 0.1s 播）
    static func frameDelay(_ props: [String: Any]?) -> CFTimeInterval {
        guard let props else { return 0.1 }
        var dict: [String: Any]?
        if let gif = props[kCGImagePropertyGIFDictionary as String] as? [String: Any] {
            dict = gif
        } else if let png = props[kCGImagePropertyPNGDictionary as String] as? [String: Any] {
            dict = png
        }
        guard let dict else { return 0.1 }
        // 优先 Unclamped（部分 GIF 的 DelayTime 被钳到 0.1）
        if let u = dict[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double, u > 0 {
            return u
        }
        if let u = dict[kCGImagePropertyAPNGUnclampedDelayTime as String] as? Double, u > 0 {
            return u
        }
        if let d = dict[kCGImagePropertyGIFDelayTime as String] as? Double, d > 0 {
            return d
        }
        if let d = dict[kCGImagePropertyAPNGDelayTime as String] as? Double, d > 0 {
            return d
        }
        return 0.1
    }
}
