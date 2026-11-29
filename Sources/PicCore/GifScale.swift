import Foundation
import CoreGraphics

/// GIF 录制目标尺寸计算（纯函数，可单测）。
/// 原则：只缩不放；同时限制宽、高与总像素，避免窄高选区被拉成超大帧。
public enum GifScale {
    public static let defaultMaxWidth: CGFloat = 720
    public static let defaultMaxHeight: CGFloat = 1440
    public static let defaultMaxPixels: CGFloat = 2_000_000

    public static func fittedSize(native: CGSize,
                                  maxWidth: CGFloat = defaultMaxWidth,
                                  maxHeight: CGFloat = defaultMaxHeight,
                                  maxPixels: CGFloat = defaultMaxPixels) -> CGSize {
        let w = max(native.width, 1)
        let h = max(native.height, 1)
        var scale: CGFloat = 1
        if maxWidth > 0 { scale = min(scale, maxWidth / w) }
        if maxHeight > 0 { scale = min(scale, maxHeight / h) }
        if maxPixels > 0 { scale = min(scale, sqrt(maxPixels / (w * h))) }
        // 只缩不放
        scale = min(max(scale, 0), 1)
        let outW = max(1, (w * scale).rounded())
        let outH = max(1, (h * scale).rounded())
        return CGSize(width: outW, height: outH)
    }

    /// 给定最大宽度对应的高 / 面积上限：与默认 720:1440:2M 等比（高 = 宽×2，面积 ×(w/720)²）。
    /// 默认档位下面积上限从不生效（720×1440 ≈ 1.04M < 2M），只是护栏；
    /// 1440 档若沿用 2M 会把高选区压回约 1200 宽，违背用户所选宽度。
    public static func limits(maxWidth: CGFloat) -> (maxHeight: CGFloat, maxPixels: CGFloat) {
        let factor = maxWidth / defaultMaxWidth
        return (defaultMaxHeight * factor, defaultMaxPixels * factor * factor)
    }
}
