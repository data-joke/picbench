import Foundation
import CoreGraphics
import CoreText
import ImageIO

// MARK: - 水印规格

public struct WatermarkSpec: Codable, Equatable, Sendable {

    public enum Position: String, Codable, CaseIterable, Sendable {
        case topLeft, top, topRight
        case left, center, right
        case bottomLeft, bottom, bottomRight

        public var displayName: String {
            switch self {
            case .topLeft: return "左上"
            case .top: return "上中"
            case .topRight: return "右上"
            case .left: return "左中"
            case .center: return "居中"
            case .right: return "右中"
            case .bottomLeft: return "左下"
            case .bottom: return "下中"
            case .bottomRight: return "右下"
            }
        }
    }

    public var text: String = "© PicBench"
    /// 字号（占图像长边比例 0.01~0.1）
    public var fontSizeRatio: Double = 0.035
    public var color: AnnotationColor = .white
    /// 透明度 0.2~1
    public var alpha: Double = 0.65
    public var position: Position = .bottomRight
    /// 相对九宫格锚点的偏移（像素）
    public var offsetX: Double = 0
    public var offsetY: Double = 0
    /// 边距（占长边比例）
    public var marginRatio: Double = 0.02
    /// 平铺模式（旋转 30° 重复铺满）
    public var tiling: Bool = false
    /// Logo 图片水印（PNG/JPEG 数据；非空且 text 为空时使用图片水印）
    public var logoData: Data? = nil
    /// Logo 长边占图像长边比例
    public var logoScaleRatio: Double = 0.15

    public init() {}

    public func fontSize(imageSize: CGSize) -> CGFloat {
        max(CGFloat(fontSizeRatio) * max(imageSize.width, imageSize.height), 10)
    }

    public func margin(imageSize: CGSize) -> CGFloat {
        CGFloat(marginRatio) * max(imageSize.width, imageSize.height)
    }

    /// 是否为图片水印模式
    public var usesLogo: Bool {
        guard let data = logoData, !data.isEmpty else { return false }
        return text.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

// MARK: - 布局计算（纯函数，可单测）

public enum WatermarkLayout {

    /// 文字水印绘制 rect（图像像素坐标，y-down）
    public static func textRect(spec: WatermarkSpec, textSize: CGSize, imageSize: CGSize) -> CGRect {
        let m = spec.margin(imageSize: imageSize)
        let x: CGFloat, y: CGFloat
        switch spec.position {
        case .topLeft: x = m; y = m
        case .top: x = (imageSize.width - textSize.width) / 2; y = m
        case .topRight: x = imageSize.width - textSize.width - m; y = m
        case .left: x = m; y = (imageSize.height - textSize.height) / 2
        case .center: x = (imageSize.width - textSize.width) / 2; y = (imageSize.height - textSize.height) / 2
        case .right: x = imageSize.width - textSize.width - m; y = (imageSize.height - textSize.height) / 2
        case .bottomLeft: x = m; y = imageSize.height - textSize.height - m
        case .bottom: x = (imageSize.width - textSize.width) / 2; y = imageSize.height - textSize.height - m
        case .bottomRight: x = imageSize.width - textSize.width - m; y = imageSize.height - textSize.height - m
        }
        return CGRect(x: x + CGFloat(spec.offsetX), y: y + CGFloat(spec.offsetY),
                      width: textSize.width, height: textSize.height)
    }

    /// 平铺布局：行列数与间距（step 下限 1px，防零宽文本 Int(inf) 崩溃）
    public static func tilingGrid(textSize: CGSize, imageSize: CGSize) -> (cols: Int, rows: Int, step: CGSize) {
        let stepW = max(textSize.width * 2.2, 1)
        let stepH = max(textSize.height * 3.2, 1)
        let cols = max(1, Int(imageSize.width / stepW) + 1)
        let rows = max(1, Int(imageSize.height / stepH) + 1)
        return (min(cols, 500), min(rows, 500), CGSize(width: stepW, height: stepH))
    }
}

// MARK: - 绘制

public enum WatermarkRenderer {

    /// 把水印绘制到 ctx（图像像素坐标 y-down，须在翻转后的上下文中调用）
    public static func draw(spec: WatermarkSpec, in ctx: CGContext, imageSize: CGSize) {
        // 图片水印分支
        if spec.usesLogo, let data = spec.logoData,
           let src = CGImageSourceCreateWithData(data as CFData, nil),
           let logo = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            drawLogo(spec: spec, logo: logo, in: ctx, imageSize: imageSize)
            return
        }

        let text = spec.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let alpha = CGFloat(spec.alpha)
        let color = CGColor(srgbRed: spec.color.r, green: spec.color.g, blue: spec.color.b, alpha: alpha)
        let fontSize = spec.fontSize(imageSize: imageSize)
        let textSize = AnnotationRenderer.measureText(text, fontSize: fontSize)

        if spec.tiling {
            let grid = WatermarkLayout.tilingGrid(textSize: textSize, imageSize: imageSize)
            ctx.saveGState()
            // 整体倾斜 25°
            ctx.translateBy(x: imageSize.width / 2, y: imageSize.height / 2)
            ctx.rotate(by: -25 * .pi / 180)
            ctx.translateBy(x: -imageSize.width / 2, y: -imageSize.height / 2)
            let totalW = CGFloat(grid.cols) * grid.step.width
            let totalH = CGFloat(grid.rows) * grid.step.height
            let originX = (imageSize.width - totalW) / 2
            let originY = (imageSize.height - totalH) / 2
            for row in 0..<grid.rows {
                for col in 0..<grid.cols {
                    let p = CGPoint(x: originX + CGFloat(col) * grid.step.width + grid.step.width / 4,
                                    y: originY + CGFloat(row) * grid.step.height)
                    AnnotationRenderer.drawText(text, at: p, fontSize: fontSize, color: color, in: ctx)
                }
            }
            ctx.restoreGState()
        } else {
            let rect = WatermarkLayout.textRect(spec: spec, textSize: textSize, imageSize: imageSize)
            // 文字阴影提高可读性
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 1, height: 1), blur: 2,
                          color: CGColor(gray: 0, alpha: 0.35 * alpha))
            AnnotationRenderer.drawText(text, at: rect.origin, fontSize: fontSize, color: color, in: ctx)
            ctx.restoreGState()
        }
    }

    /// 图片水印：等比缩放 + 九宫格位置 + 阴影
    static func drawLogo(spec: WatermarkSpec, logo: CGImage, in ctx: CGContext, imageSize: CGSize) {
        let alpha = CGFloat(spec.alpha)
        let longSide = max(imageSize.width, imageSize.height)
        let targetLong = max(CGFloat(spec.logoScaleRatio) * longSide, 16)
        let ratio = targetLong / max(CGFloat(logo.width), CGFloat(logo.height))
        let size = CGSize(width: CGFloat(logo.width) * ratio, height: CGFloat(logo.height) * ratio)
        let rect = WatermarkLayout.textRect(spec: spec, textSize: size, imageSize: imageSize)
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setShadow(offset: CGSize(width: 1, height: 1), blur: 2,
                      color: CGColor(gray: 0, alpha: 0.3 * alpha))
        // y-down 上下文：图片需局部反翻转避免镜像
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(logo, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// 合成到新位图
    public static func flattened(base: CGImage, spec: WatermarkSpec) -> CGImage {
        let w = base.width, h = base.height
        guard let ctx = ImageOps.makeContext(width: w, height: h,
                        space: CGColorSpace(name: CGColorSpace.sRGB),
                        alphaInfo: .premultipliedLast) else { return base }
        // 底图正立绘制后再进入 y-down（与 AnnotationRenderer.flattened 一致）
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        draw(spec: spec, in: ctx, imageSize: CGSize(width: w, height: h))
        return ctx.makeImage() ?? base
    }
}
