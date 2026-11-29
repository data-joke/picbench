import Foundation
import CoreGraphics
import CoreText
import CoreImage
import AppKit

// MARK: - 标注渲染（Canvas 预览与导出合成共用，保证所见即所得）

public enum AnnotationRenderer {

    // MARK: 元素绘制（图像像素坐标系，y 向下）

    public static func drawElement(_ e: Annotation, in ctx: CGContext, mosaicSource: CGImage? = nil, mosaicCache: inout MosaicCacheEntry?) {
        let color = CGColor(srgbRed: e.style.color.r, green: e.style.color.g, blue: e.style.color.b, alpha: e.style.color.a)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(e.style.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if e.style.lineDash {
            let unit = max(2, e.style.lineWidth)
            ctx.setLineDash(phase: 0, lengths: [unit * 2.2, unit * 1.2])
        } else {
            ctx.setLineDash(phase: 0, lengths: [])
        }

        switch e.kind {
        case .line:
            let path = CGMutablePath()
            path.move(to: e.startPoint)
            path.addLine(to: e.endPoint)
            ctx.addPath(path)
            ctx.strokePath()

        case .arrow:
            drawArrow(from: e.startPoint, to: e.endPoint, lineWidth: e.style.lineWidth,
                      color: color, head: e.style.arrowHead, in: ctx)

        case .rect:
            let r = e.rect.insetBy(dx: e.style.lineWidth / 2, dy: e.style.lineWidth / 2)
            drawShape(in: r, style: e.style, color: color, ctx: ctx, ellipse: false)

        case .ellipse:
            let r = e.rect.insetBy(dx: e.style.lineWidth / 2, dy: e.style.lineWidth / 2)
            drawShape(in: r, style: e.style, color: color, ctx: ctx, ellipse: true)

        case .pen:
            guard let pts = e.points, pts.count > 1 else { return }
            ctx.addPath(Self.smoothPath(pts))
            ctx.strokePath()

        case .marker:
            // 记号笔：宽幅半透明笔（浓度复用 alpha，默认 0.4）
            guard let pts = e.points, pts.count > 1 else { return }
            ctx.setStrokeColor(CGColor(srgbRed: e.style.color.r, green: e.style.color.g,
                                       blue: e.style.color.b, alpha: e.style.alpha))
            ctx.addPath(Self.smoothPath(pts))
            ctx.strokePath()

        case .highlight:
            ctx.setFillColor(CGColor(srgbRed: e.style.color.r, green: e.style.color.g, blue: e.style.color.b, alpha: e.style.alpha))
            ctx.fill(e.rect)

        case .mosaic:
            if let tile = mosaicImage(for: e, source: mosaicSource, cache: &mosaicCache) {
                // y-down 翻转上下文中 ctx.draw 会垂直镜像位图，局部抵消
                ctx.saveGState()
                ctx.translateBy(x: e.rect.minX, y: e.rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                // 块状用最近邻保持硬边；模糊用中等插值
                ctx.interpolationQuality = e.style.mosaicBlur ? .medium : .none
                ctx.draw(tile, in: CGRect(origin: .zero, size: e.rect.size))
                ctx.restoreGState()
            } else {
                // 无源图/区域无效时占位框
                ctx.setFillColor(CGColor(gray: 0.7, alpha: 0.6))
                ctx.fill(e.rect)
            }

        case .text:
            guard let text = e.text, !text.isEmpty else { return }
            if e.style.textBackground {
                let size = measureText(text, fontSize: e.style.fontSize,
                                       maxWidth: e.style.textMaxWidth)
                let pad = max(3, e.style.fontSize * 0.14)
                let bgRect = CGRect(x: e.rect.minX - pad, y: e.rect.minY - pad * 0.6,
                                    width: size.width + pad * 2, height: size.height + pad * 1.2)
                let lum = 0.299 * e.style.color.r + 0.587 * e.style.color.g + 0.114 * e.style.color.b
                ctx.setFillColor(CGColor(gray: lum > 0.62 ? 0 : 1, alpha: lum > 0.62 ? 0.55 : 0.88))
                let path = CGPath(roundedRect: bgRect,
                                  cornerWidth: min(6, pad * 1.5), cornerHeight: min(6, pad * 1.5),
                                  transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
            }
            drawText(text, at: e.rect.origin, fontSize: e.style.fontSize,
                     maxWidth: e.style.textMaxWidth, color: color, in: ctx)

        case .callout:
            // 圆角框 + 底部尾巴；白底保证复杂背景可读（空文本也画框，拖拽后立即可见）
            let r = e.rect
            let radius = min(min(r.width, r.height) * 0.18, 18)
            let path = CGMutablePath()
            path.addRoundedRect(in: r, cornerWidth: radius, cornerHeight: radius)
            let tailW = min(max(12, r.width * 0.16), 44)
            let tailH = min(max(8, r.height * 0.12), 20)
            let tailX = r.midX
            path.move(to: CGPoint(x: tailX - tailW / 2, y: r.maxY - 1))
            path.addLine(to: CGPoint(x: tailX, y: r.maxY + tailH))
            path.addLine(to: CGPoint(x: tailX + tailW / 2, y: r.maxY - 1))
            path.closeSubpath()
            if e.style.fill.hasFill {
                ctx.setFillColor(CGColor(srgbRed: e.style.color.r, green: e.style.color.g,
                                         blue: e.style.color.b, alpha: max(0.15, e.style.alpha)))
            } else {
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.95))
            }
            ctx.addPath(path)
            ctx.fillPath()
            if e.style.fill.hasStroke {
                ctx.setStrokeColor(color)
                ctx.addPath(path)
                ctx.strokePath()
            }
            if let text = e.text, !text.isEmpty {
                let pad = max(6, e.style.fontSize * 0.28)
                drawText(text, at: CGPoint(x: r.minX + pad, y: r.minY + pad),
                         fontSize: e.style.fontSize,
                         maxWidth: max(10, r.width - pad * 2),
                         color: color, in: ctx)
            }

        case .eraser:
            return  // 仅工具标识，永不产生元素（防御）

        case .badge:
            guard let text = e.text else { return }
            ctx.setLineDash(phase: 0, lengths: [])
            let radius = max(e.style.fontSize * 0.62, 12)
            let center = CGPoint(x: e.rect.midX, y: e.rect.midY)
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            // 实底圆 + 白描边 + 数字
            ctx.setFillColor(color)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
            let ringWidth = max(radius * 0.09, 1.5)
            ctx.setLineWidth(ringWidth)
            ctx.strokeEllipse(in: rect.insetBy(dx: ringWidth / 2, dy: ringWidth / 2))
            let fontSize = radius * 1.15
            drawText(text, centeredAt: center, fontSize: fontSize,
                     color: CGColor(gray: 1, alpha: 1), in: ctx)
        }
    }

    // MARK: 形状（描边/填充/双者；填充浓度复用 alpha）

    static func drawShape(in r: CGRect, style: AnnotationStyle, color: CGColor, ctx: CGContext, ellipse: Bool) {
        if style.fill.hasFill {
            ctx.setFillColor(CGColor(srgbRed: style.color.r, green: style.color.g,
                                     blue: style.color.b, alpha: style.alpha))
            if ellipse { ctx.fillEllipse(in: r) } else { ctx.fill(r) }
        }
        if style.fill.hasStroke {
            ctx.setStrokeColor(color)
            if ellipse { ctx.strokeEllipse(in: r) } else { ctx.stroke(r) }
        }
    }

    // MARK: 笔迹平滑（二次曲线：相邻中点为锚、采样点为控制点，手写不再折线生硬）

    public static func smoothPath(_ pts: [CGPoint]) -> CGMutablePath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count == 2 {
            path.addLine(to: pts[1])
            return path
        }
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2,
                              y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i])
        }
        if let last = pts.last {
            path.addLine(to: last)
        }
        return path
    }

    // MARK: 箭头（线 + 三角头）

    static func drawArrow(from: CGPoint, to: CGPoint, lineWidth: CGFloat, color: CGColor,
                          head style: ArrowHeadStyle, in ctx: CGContext) {
        let angle = atan2(to.y - from.y, to.x - from.x)
        let headLength = max(lineWidth * 3.2, 12)
        let shaftEnd: CGPoint
        switch style {
        case .none:
            shaftEnd = to
        case .solid:
            shaftEnd = CGPoint(x: to.x - cos(angle) * headLength * 0.8,
                               y: to.y - sin(angle) * headLength * 0.8)
        case .open:
            shaftEnd = CGPoint(x: to.x - cos(angle) * headLength * 0.95,
                               y: to.y - sin(angle) * headLength * 0.95)
        }

        // 线身
        let path = CGMutablePath()
        path.move(to: from)
        path.addLine(to: shaftEnd)
        ctx.addPath(path)
        ctx.strokePath()

        guard style != .none else { return }
        let p2 = CGPoint(x: to.x - cos(angle - 0.42) * headLength, y: to.y - sin(angle - 0.42) * headLength)
        let p3 = CGPoint(x: to.x - cos(angle + 0.42) * headLength, y: to.y - sin(angle + 0.42) * headLength)
        if style == .solid {
            let head = CGMutablePath()
            head.move(to: to)
            head.addLine(to: p2)
            head.addLine(to: p3)
            head.closeSubpath()
            ctx.addPath(head)
            ctx.fillPath()
        } else {
            let head = CGMutablePath()
            head.move(to: p2)
            head.addLine(to: to)
            head.addLine(to: p3)
            ctx.addPath(head)
            ctx.strokePath()
        }
    }

    // MARK: 文字（CoreText；y-down 上下文中以 glyph 路径填充绘制）
    // 不用 CTLineDraw：它对翻转 CTM 的处理随上下文而异——实测 NSView flipped ctx 中
    // glyph advance 丢失（全部字符叠在起点）、纯位图双翻转 ctx 中整行空白，
    // textMatrix 方案又会倒立。glyph→CGPath 路径填充与文本矩阵完全解耦，行为确定。

    static func drawText(_ text: String, at origin: CGPoint, fontSize: CGFloat,
                         maxWidth: CGFloat = 0, color: CGColor, in ctx: CGContext) {
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        let lineH = textHeight(fontSize: fontSize)
        // 硬换行 + 可选的按 maxWidth 软换行（CoreText 断行，CJK/英文都适用）
        for (i, sub) in wrappedLines(text, fontSize: fontSize, maxWidth: maxWidth).enumerated()
        where !sub.isEmpty {
            let line = textLine(sub, font: font, color: color)
            let y0 = origin.y + CGFloat(i) * lineH
            fillTextLine(line, font: font, color: color, in: ctx) { ascent, _, _ in
                // 顶部对齐 origin：基线 = origin.y + ascent
                CGPoint(x: origin.x, y: y0 + ascent)
            }
        }
    }

    /// 将文本按硬换行 + 指定宽度软换行拆成渲染行。
    /// maxWidth <= 0 时等价于旧行为（仅按 \n）。
    static func wrappedLines(_ text: String, fontSize: CGFloat, maxWidth: CGFloat) -> [String] {
        guard maxWidth > 0 else { return text.components(separatedBy: "\n") }
        let attr = textAttributes(fontSize: fontSize, color: CGColor(gray: 0, alpha: 1))
        var result: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            if paragraph.isEmpty {
                result.append("")
                continue
            }
            let attributed = CFAttributedStringCreate(nil, paragraph as CFString,
                                                      attr as CFDictionary)!
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            let ns = paragraph as NSString
            var start = 0
            while start < ns.length {
                let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(maxWidth))
                guard count > 0 else { break }
                let range = NSRange(location: start, length: count)
                result.append(ns.substring(with: range))
                start += count
            }
        }
        return result.isEmpty ? [""] : result
    }

    static func drawText(_ text: String, centeredAt center: CGPoint, fontSize: CGFloat,
                         color: CGColor, in ctx: CGContext) {
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        let line = textLine(text, font: font, color: color)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let lineH = ascent + descent + leading
        fillTextLine(line, font: font, color: color, in: ctx) { a, _, _ in
            CGPoint(x: center.x - width / 2, y: center.y - lineH / 2 + a)
        }
    }

    private static func textLine(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .black]
        return CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, text as CFString, attr as CFDictionary)!)
    }

    /// CTLine 逐 glyph 转 CGPath 填充（排版 advances 由 CTRunGetPositions 提供，kerning 已含）
    static func fillTextLine(_ line: CTLine, font: CTFont, color: CGColor, in ctx: CGContext,
                             baseline: (_ ascent: CGFloat, _ descent: CGFloat, _ leading: CGFloat) -> CGPoint) {
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let base = baseline(ascent, descent, leading)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        ctx.setFillColor(color)
        for run in runs {
            let n = CTRunGetGlyphCount(run)
            guard n > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: n)
            var positions = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            for (i, glyph) in glyphs.enumerated() {
                guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                // glyph path 以基线为原点、y 向上；映射到 y-down 上下文（翻转 y + 平移到基线）
                var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                          tx: base.x + positions[i].x, ty: base.y)
                if let p = path.copy(using: &t) {
                    ctx.addPath(p)
                    ctx.fillPath()
                }
            }
        }
    }

    public static func textAttributes(fontSize: CGFloat, color: CGColor) -> [NSAttributedString.Key: Any] {
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        return [
            .font: font,
            .foregroundColor: NSColor(cgColor: color) ?? .black,
        ]
    }

    /// 估算文字高度（简单行高 = fontSize * 1.25）
    public static func textHeight(fontSize: CGFloat) -> CGFloat {
        fontSize * 1.25
    }

    public static func measureText(_ text: String, fontSize: CGFloat,
                                   maxWidth: CGFloat = 0) -> CGSize {
        let attr = textAttributes(fontSize: fontSize, color: CGColor(gray: 0, alpha: 1))
        let lineH = textHeight(fontSize: fontSize)
        let subs = wrappedLines(text, fontSize: fontSize, maxWidth: maxWidth)
        var width: CGFloat = 0
        for sub in subs where !sub.isEmpty {
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, sub as CFString, attr as CFDictionary)!)
            width = max(width, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        return CGSize(width: ceil(width), height: ceil(CGFloat(max(subs.count, 1)) * lineH))
    }

    // MARK: 马赛克

    /// 模糊渲染共享上下文（此前每块新建 CIContext，实测 93ms → 共享后 ~3ms）
    static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 马赛克缓存：缓存「整图马赛克化后的源」（key = cell|blur，不含 rect）。
    /// 拖动标注只改 rect → 裁切即可（此前含 rect 的 key 每帧 miss，整块重建 5~57ms/帧）；
    /// 块状源仅为缩小图（KB 级），模糊源为半分辨率（此前每条 tile 可达整图大小，32 条上限最坏数 GB）。
    public struct MosaicCacheEntry {
        public let key: String
        public let image: CGImage
        /// 缓存图相对源图的缩放系数（裁切坐标换算用）
        public let downscale: CGFloat
    }

    /// 生成马赛克区域图（从整图缓存源上裁切）
    public static func mosaicImage(for e: Annotation, source: CGImage?, cache: inout MosaicCacheEntry?) -> CGImage? {
        guard let source else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        // 先校验相交再取整转 Int：无交集的 intersection 为 .null（minX=+∞），Int(∞) 会 trap（曾实测崩溃）
        guard e.rect.intersects(bounds) else { return nil }
        let clamped = e.rect.integral.intersection(bounds)
        guard !clamped.isNull, clamped.width >= 2, clamped.height >= 2 else { return nil }

        let cell = max(2, e.style.mosaicCell)
        let cacheKey = "\(cell)|\(e.style.mosaicBlur)"
        if cache?.key != cacheKey {
            guard let processed = pixelatedSource(source, cell: cell, blur: e.style.mosaicBlur) else { return nil }
            // 必须把 key 写回：pixelatedSource 只负责生成图，此前 key 恒为 ""，
            // 导致 cache?.key != cacheKey 永远成立，每次重绘都整图重建。
            cache = MosaicCacheEntry(key: cacheKey,
                                     image: processed.image,
                                     downscale: processed.downscale)
        }
        guard let entry = cache else { return nil }
        return region(from: entry, rect: clamped)
    }

    /// 整图马赛克源：块状=按 cell 下采样；模糊=半分辨率高斯模糊
    static func pixelatedSource(_ source: CGImage, cell: Int, blur: Bool) -> MosaicCacheEntry? {
        if blur {
            let long = max(CGFloat(source.width), CGFloat(source.height))
            let half = ImageOps.resize(source, maxDimension: max(long / 2, 2))
            let ci = CIImage(cgImage: half)
            if let filter = CIFilter(name: "CIGaussianBlur") {
                filter.setValue(ci, forKey: kCIInputImageKey)
                filter.setValue(NSNumber(value: Double(cell) * 0.3), forKey: kCIInputRadiusKey)
                if let out = filter.outputImage?.cropped(to: ci.extent),
                   let cg = sharedCIContext.createCGImage(out, from: ci.extent) {
                    return MosaicCacheEntry(key: "", image: cg, downscale: 0.5)
                }
            }
            return MosaicCacheEntry(key: "", image: half, downscale: 0.5)
        }
        let w = max(1, Int(ceil(CGFloat(source.width) / CGFloat(cell))))
        let h = max(1, Int(ceil(CGFloat(source.height) / CGFloat(cell))))
        guard let ctx = ImageOps.makeContext(width: w, height: h,
                        space: CGColorSpace(name: CGColorSpace.sRGB),
                        alphaInfo: .premultipliedLast) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return nil }
        return MosaicCacheEntry(key: "", image: small, downscale: CGFloat(w) / CGFloat(source.width))
    }

    /// 从缓存源上裁出区域（切片引用，无整块拷贝）
    static func region(from entry: MosaicCacheEntry, rect: CGRect) -> CGImage? {
        let s = entry.downscale
        let mapped = CGRect(x: rect.minX * s, y: rect.minY * s,
                            width: rect.width * s, height: rect.height * s)
            .intersection(CGRect(x: 0, y: 0, width: entry.image.width, height: entry.image.height))
        guard !mapped.isNull, mapped.width >= 0.5, mapped.height >= 0.5 else { return nil }
        return entry.image.cropping(to: mapped.integral)
    }

    // MARK: 合成导出

    /// 基础图 + 全部标注 → 扁平化位图
    public static func flattened(base: CGImage, annotations: [Annotation]) -> CGImage {
        flattened(source: base, pixelRect: CGRect(x: 0, y: 0, width: base.width, height: base.height),
                  annotations: annotations)
    }

    /// 整屏定格帧 + 选区像素矩形 → 选区合成图（截图遮罩内标注用）。
    /// 标注保持定格帧（整屏）坐标：上下文平移 -pixelRect.origin，马赛克源仍传整屏帧，
    /// 保证切片与遮罩内预览完全一致（按裁剪图重建马赛克会整体错位一格）。
    public static func flattened(source: CGImage, pixelRect: CGRect, annotations: [Annotation]) -> CGImage {
        let full = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let rect = pixelRect.intersection(full)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return source }
        let w = Int(rect.width.rounded()), h = Int(rect.height.rounded())
        let base = rect == full ? source : (source.cropping(to: rect) ?? source)
        // 统一 sRGB 上下文（灰度/CMYK 底图也保留彩色标注能力）
        guard let ctx = ImageOps.makeContext(width: w, height: h,
                        space: CGColorSpace(name: CGColorSpace.sRGB),
                        alphaInfo: .premultipliedLast) else { return base }
        // 1) 底图在默认 y-up 上下文正立绘制（若先翻转会上下颠倒——曾实测出错）
        ctx.interpolationQuality = .high
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        // 2) 之后再进入 y-down 图像坐标（标注存储约定），并平移到选区原点
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        var cache: AnnotationRenderer.MosaicCacheEntry? = nil
        for e in annotations {
            drawElement(e, in: ctx, mosaicSource: source, mosaicCache: &cache)
        }
        return ctx.makeImage() ?? base
    }
}
