import CoreGraphics

/// 纯像素操作管线：旋转/翻转/裁剪/缩放（CGContext 重绘实现）
public enum ImageOps {

    // MARK: - 上下文创建

    static func makeContext(width: Int, height: Int, bitsPerComponent: Int = 8,
                            space: CGColorSpace?, alphaInfo: CGImageAlphaInfo) -> CGContext? {
        CGContext(data: nil, width: width, height: height,
                  bitsPerComponent: bitsPerComponent, bytesPerRow: 0,
                  space: space ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: alphaInfo.rawValue)
    }

    /// 目标色彩空间：非 RGB（CMYK/灰度等）回退 sRGB——CGBitmapContext 只支持
    /// RGB 像素格式组合，直接用源空间会创建失败，旋转/翻转/缩放静默变 no-op（实测 CMYK 图操作后不变）
    static func colorSpace(of image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb { return cs }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    // MARK: - 旋转（90° 步进）

    public static func rotate(_ image: CGImage, by rotation: Rotation) -> CGImage {
        switch rotation {
        case .deg0: return image
        case .deg90: return rotate90(image, clockwise: true)
        case .deg180: return rotate180(image)
        case .deg270: return rotate90(image, clockwise: false)
        }
    }

    static func rotate90(_ image: CGImage, clockwise: Bool) -> CGImage {
        let w = image.width, h = image.height
        guard let ctx = makeContext(width: h, height: w,
                                    space: colorSpace(of: image),
                                    alphaInfo: alphaInfoPreserving(of: image)) else { return image }
        ctx.interpolationQuality = .none
        ctx.translateBy(x: CGFloat(h) / 2, y: CGFloat(w) / 2)
        // y-up 位图上下文中 +π/2 为逆时针：顺时针需 -π/2（方向曾反，已实测修正）
        if clockwise {
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.rotate(by: .pi / 2)
        }
        ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    /// 180° 旋转：一次绘制完成（此前连做两次 90°，4K 图实测 35ms → 17ms，输出逐像素相同）
    static func rotate180(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        guard let ctx = makeContext(width: w, height: h,
                                    space: colorSpace(of: image),
                                    alphaInfo: alphaInfoPreserving(of: image)) else { return image }
        ctx.interpolationQuality = .none
        // 绕中心转 π：把原点移到对角后再旋转，图像正好落回同一矩形
        ctx.translateBy(x: CGFloat(w), y: CGFloat(h))
        ctx.rotate(by: .pi)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    // MARK: - 翻转

    public static func flip(_ image: CGImage, horizontal: Bool) -> CGImage {
        let w = image.width, h = image.height
        guard let ctx = makeContext(width: w, height: h,
                                    space: colorSpace(of: image),
                                    alphaInfo: alphaInfoPreserving(of: image)) else { return image }
        ctx.interpolationQuality = .none
        if horizontal {
            ctx.translateBy(x: CGFloat(w), y: 0); ctx.scaleBy(x: -1, y: 1)
        } else {
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    // MARK: - 裁剪（像素坐标，自动收敛到图像范围）

    public static func crop(_ image: CGImage, rect: CGRect) -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var r = rect.intersection(bounds)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return image }
        r = CGRect(x: r.minX.rounded(.down), y: r.minY.rounded(.down),
                   width: r.width.rounded(.up), height: r.height.rounded(.up))
        // CGImage croppingWithRect 使用图像自身坐标系（原点左上）
        guard let cropped = image.cropping(to: r) else { return image }
        return cropped
    }

    // MARK: - 缩放

    /// 等比缩放，长边不超过 maxDimension（已经更小则原样返回）。
    /// 短边夹到最小 1px——极端宽高比（如 1000×1）此前算出 0 高被拒，限制被静默忽略
    public static func resize(_ image: CGImage, maxDimension: CGFloat) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let longSide = max(w, h)
        guard longSide > maxDimension, maxDimension > 0 else { return image }
        let ratio = maxDimension / longSide
        let tw = max(1, min(CGFloat(image.width), (w * ratio).rounded()))
        let th = max(1, min(CGFloat(image.height), (h * ratio).rounded()))
        return resize(image, to: CGSize(width: tw, height: th))
    }

    public static func resize(_ image: CGImage, to size: CGSize) -> CGImage {
        guard size.width >= 1, size.height >= 1 else { return image }
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard let ctx = makeContext(width: w, height: h,
                                    space: colorSpace(of: image),
                                    alphaInfo: alphaInfoPreserving(of: image)) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    static func alphaInfoPreserving(of image: CGImage) -> CGImageAlphaInfo {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return .noneSkipLast
        default:
            return .premultipliedLast
        }
    }
}
