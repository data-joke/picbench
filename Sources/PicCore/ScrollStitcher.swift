import Foundation
import CoreGraphics

/// 滚动长截图拼接（纯逻辑，可单测）。
/// 用户每滚动一段后抓一帧：用上一帧底部条带在下一帧中搜索，匹配位置之后就是新增内容。
public enum ScrollStitcher {

    public struct Match: Equatable, Sendable {
        /// 上一帧底部条带在下一帧中的起始行
        public let templateY: Int
        /// 下一帧中新增内容的起始行
        public let newRowsStart: Int
        /// 新增行数
        public let newRows: Int

        public init(templateY: Int, newRowsStart: Int, newRows: Int) {
            self.templateY = templateY
            self.newRowsStart = newRowsStart
            self.newRows = newRows
        }
    }

    /// 在下一帧中寻找上一帧底部条带的位置。
    /// - Returns: 无重叠/滚动幅度过大/完全没滚动时返回 nil。
    public static func matchOffset(previous: CGImage, next: CGImage) -> Match? {
        guard previous.width == next.width,
              previous.width > 4,
              previous.height > 16,
              next.height > 16 else { return nil }

        let sampleWidth = 96
        let prevGray = grayscale(previous, width: sampleWidth)
        let nextGray = grayscale(next, width: sampleWidth)
        guard !prevGray.rows.isEmpty, !nextGray.rows.isEmpty else { return nil }

        // 完全相同的帧（或纯色画面）没有可匹配的滚动量
        if prevGray.rows == nextGray.rows { return nil }

        let h = min(prevGray.rows.count, nextGray.rows.count)
        let templateRows = max(4, min(h / 4, 24))
        let templateStart = h - templateRows
        let searchLimit = max(1, h - templateRows)
        guard templateRows <= h, searchLimit > 0 else { return nil }

        // 模板需要有一定明暗变化，否则纯色区域会产生任意位置的伪匹配
        var minValue: UInt8 = 255
        var maxValue: UInt8 = 0
        for r in templateStart..<h {
            for value in prevGray.rows[r] {
                minValue = min(minValue, value)
                maxValue = max(maxValue, value)
            }
        }
        guard Int(maxValue) - Int(minValue) >= 8 else { return nil }

        var bestY = -1
        var bestScore = Int.max
        for y in 0..<searchLimit {
            var score = 0
            var count = 0
            for r in 0..<templateRows {
                let prevRow = prevGray.rows[templateStart + r]
                let nextRow = nextGray.rows[y + r]
                for x in 0..<sampleWidth {
                    score += abs(Int(prevRow[x]) - Int(nextRow[x]))
                    count += 1
                }
            }
            let avg = count > 0 ? score / count : Int.max
            if avg < bestScore {
                bestScore = avg
                bestY = y
            }
        }
        guard bestY >= 0, bestScore <= 18 else { return nil }

        let scale = CGFloat(previous.height) / CGFloat(prevGray.rows.count)
        let templateFull = max(1, Int((CGFloat(templateRows) * scale).rounded()))
        let matchYFull = Int((CGFloat(bestY) * scale).rounded())
        let newStart = matchYFull + templateFull
        guard newStart < next.height else { return nil }
        let newRows = next.height - newStart
        guard newRows >= 2 else { return nil }
        return Match(templateY: matchYFull, newRowsStart: newStart, newRows: newRows)
    }

    /// 从下一帧裁出新增内容（顶部原点像素坐标）
    public static func newRowsImage(from next: CGImage, match: Match) -> CGImage? {
        let rect = CGRect(x: 0, y: match.newRowsStart,
                          width: next.width, height: match.newRows)
        return next.cropping(to: rect)
    }

    /// 合成最终长图：第一帧在上，之后按顺序追加新增条带。
    public static func compose(first: CGImage, appended: [CGImage],
                               maxHeight: Int = 20_000) -> CGImage? {
        let width = first.width
        let totalH = first.height + appended.reduce(0) { $0 + $1.height }
        guard width > 0, totalH > 0, totalH <= maxHeight else { return nil }
        let space = first.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = ImageOps.makeContext(width: width, height: totalH,
                        space: space,
                        alphaInfo: .premultipliedLast) else {
            return nil
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: totalH))
        // y-up 坐标系：第一帧放顶部
        ctx.draw(first, in: CGRect(x: 0, y: totalH - first.height,
                                   width: width, height: first.height))
        var yTop = first.height
        for crop in appended {
            let y = totalH - yTop - crop.height
            ctx.draw(crop, in: CGRect(x: 0, y: y, width: width, height: crop.height))
            yTop += crop.height
        }
        return ctx.makeImage()
    }

    // MARK: 灰度采样

    private struct Gray {
        let rows: [[UInt8]]
    }

    private static func grayscale(_ image: CGImage, width: Int) -> Gray {
        let height = max(1, Int((CGFloat(image.height) * CGFloat(width) / CGFloat(image.width)).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return Gray(rows: []) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let px = data.assumingMemoryBound(to: UInt8.self)
        var rows: [[UInt8]] = []
        rows.reserveCapacity(height)
        for y in 0..<height {
            var row = [UInt8](repeating: 0, count: width)
            for x in 0..<width {
                let i = y * ctx.bytesPerRow + x * 4
                let gray = (Int(px[i]) * 299 + Int(px[i + 1]) * 587 + Int(px[i + 2]) * 114) / 1000
                row[x] = UInt8(gray)
            }
            rows.append(row)
        }
        return Gray(rows: rows)
    }
}
