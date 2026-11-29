import Foundation
import CoreGraphics

// MARK: - 像素取色（纯函数，可单测）

public enum PixelReader {

    /// 读取图像某像素的 RGBA（0~255；RGB 已反预乘，半透明像素取到的是原始色值）
    public static func rgba(at point: CGPoint, in image: CGImage) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8)? {
        guard point.x >= 0, point.y >= 0,
              point.x < CGFloat(image.width), point.y < CGFloat(image.height) else { return nil }
        let x = Int(point.x), y = Int(point.y)
        guard let ctx = CGContext(data: nil, width: 1, height: 1,
                                  bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // CG y-up：视觉 y_down → 位图 y_up
        ctx.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(image.height - 1 - y),
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let data = ctx.data else { return nil }
        let px = data.assumingMemoryBound(to: UInt8.self)
        var r = px[0], g = px[1], b = px[2]
        let a = px[3]
        // 位图上下文只有预乘 alpha：50% 透明纯红此前读出 #800000（应为 #FF0000）
        if a > 0, a < 255 {
            let inv = 255.0 / Double(a)
            r = UInt8(min(255, (Double(r) * inv).rounded()))
            g = UInt8(min(255, (Double(g) * inv).rounded()))
            b = UInt8(min(255, (Double(b) * inv).rounded()))
        }
        return (r, g, b, a)
    }

    public static func hex(at point: CGPoint, in image: CGImage) -> String? {
        guard let c = rgba(at: point, in: image) else { return nil }
        return String(format: "#%02X%02X%02X", c.r, c.g, c.b)
    }

    /// 图像主色板（缩小后简单量化聚类，输出 3~6 个 HEX）
    public static func dominantColors(in image: CGImage, count: Int = 5) -> [String] {
        let small = ImageOps.resize(image, maxDimension: 64)
        guard let ctx = ImageOps.makeContext(width: small.width, height: small.height,
                        space: CGColorSpace(name: CGColorSpace.sRGB),
                        alphaInfo: .premultipliedLast) else { return [] }
        ctx.draw(small, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
        guard let data = ctx.data else { return [] }
        let px = data.assumingMemoryBound(to: UInt8.self)
        let stride = ctx.bytesPerRow   // CGBitmapContext 行对齐（36 宽 → 160 而非 144），此前按 4*w 读会整行错位

        // 简单桶聚类：量化到 32 级，按频次取前 N（跳过近黑/近白）
        var buckets: [UInt32: (count: Int, rSum: UInt64, gSum: UInt64, bSum: UInt64)] = [:]
        for row in 0..<small.height {
            for col in 0..<small.width {
                let o = row * stride + col * 4
                if px[o + 3] < 128 { continue }   // 透明跳过
                let r = px[o], g = px[o + 1], b = px[o + 2]
                let lumi = Int(r) + Int(g) + Int(b)
                if lumi < 45 || lumi > 730 { continue }   // 近黑近白跳过
                let key = ((UInt32(r) >> 5) << 10) | ((UInt32(g) >> 5) << 5) | (UInt32(b) >> 5)
                var v = buckets[key] ?? (0, 0, 0, 0)
                v.count += 1
                v.rSum += UInt64(r); v.gSum += UInt64(g); v.bSum += UInt64(b)
                buckets[key] = v
            }
        }
        return buckets.values
            .sorted { $0.count > $1.count }
            .prefix(count)
            .map { String(format: "#%02X%02X%02X",
                          UInt8($0.rSum / UInt64($0.count)),
                          UInt8($0.gSum / UInt64($0.count)),
                          UInt8($0.bSum / UInt64($0.count))) }
    }
}

// MARK: - 导出预设

public struct ExportPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let format: ImageFormat
    public let quality: Double
    public let maxDimension: CGFloat?
    /// 目标宽高比（nil = 不裁剪；导出时居中裁剪到该比例）
    public let aspectRatio: CGFloat?

    public init(id: String, name: String, format: ImageFormat,
                quality: Double = 0.9, maxDimension: CGFloat? = nil, aspectRatio: CGFloat? = nil) {
        self.id = id
        self.name = name
        self.format = format
        self.quality = quality
        self.maxDimension = maxDimension
        self.aspectRatio = aspectRatio
    }

    public static let builtin: [ExportPreset] = [
        ExportPreset(id: "original-png", name: "原图 PNG", format: .png),
        ExportPreset(id: "gzh-body", name: "公众号正文 1080px", format: .jpeg, quality: 0.85, maxDimension: 1080),
        ExportPreset(id: "gzh-cover", name: "公众号封面 2.35:1", format: .jpeg, quality: 0.9, maxDimension: 900, aspectRatio: 2.35),
        ExportPreset(id: "xhs", name: "小红书 3:4", format: .jpeg, quality: 0.9, maxDimension: 1440, aspectRatio: 0.75),
        ExportPreset(id: "web", name: "网页 2048px", format: .jpeg, quality: 0.85, maxDimension: 2048),
    ]
}

extension ImageOps {
    /// 居中裁剪到目标宽高比
    public static func cropToAspect(_ image: CGImage, ratio: CGFloat) -> CGImage {
        guard ratio > 0 else { return image }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let current = w / h
        if abs(current - ratio) < 0.001 { return image }
        let target: CGRect
        if current > ratio {
            let nw = h * ratio
            target = CGRect(x: (w - nw) / 2, y: 0, width: nw, height: h)
        } else {
            let nh = w / ratio
            target = CGRect(x: 0, y: (h - nh) / 2, width: w, height: nh)
        }
        return crop(image, rect: target)
    }
}
