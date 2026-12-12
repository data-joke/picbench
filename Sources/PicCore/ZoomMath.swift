import CoreGraphics

// MARK: - 显示旋转（90° 步进）

public enum Rotation: Int, CaseIterable, Equatable, Codable, Sendable {
    case deg0 = 0
    case deg90 = 90
    case deg180 = 180
    case deg270 = 270

    public var radians: CGFloat { CGFloat(rawValue) * .pi / 180 }
    /// 是否为 90/270（宽高互换）
    public var swapsDimensions: Bool { self == .deg90 || self == .deg270 }
}

// MARK: - 视口状态

/// 视口渲染状态：缩放、平移、显示旋转/翻转。
/// 坐标系：视图坐标（point，左上为原点，AppKit 约定下由调用方处理 y 翻转）。
public struct ViewState: Equatable, Sendable {
    public static let minScale: CGFloat = 0.01   // 1%
    public static let maxScale: CGFloat = 64.0   // 6400%

    /// 相对图像原始像素的缩放
    public var scale: CGFloat
    /// 展示后图像（含旋转）左上角在视图坐标中的位置
    public var offset: CGPoint
    public var rotation: Rotation
    public var flipH: Bool
    public var flipV: Bool

    public init(scale: CGFloat = 1,
                offset: CGPoint = .zero,
                rotation: Rotation = .deg0,
                flipH: Bool = false,
                flipV: Bool = false) {
        self.scale = scale
        self.offset = offset
        self.rotation = rotation
        self.flipH = flipH
        self.flipV = flipV
    }

    public var zoomPercent: Int { Int((scale * 100).rounded()) }

    /// 展示后（含旋转）的图像像素宽高
    public static func displayPixelSize(imageSize: CGSize, rotation: Rotation) -> CGSize {
        rotation.swapsDimensions ? CGSize(width: imageSize.height, height: imageSize.width) : imageSize
    }
}

// MARK: - 缩放/平移数学

public enum ZoomMath {

    public static func clampScale(_ scale: CGFloat) -> CGFloat {
        min(max(scale, ViewState.minScale), ViewState.maxScale)
    }

    /// 适应窗口的缩放（完整显示，含 padding）
    public static func fitScale(imageSize: CGSize, viewport: CGSize, rotation: Rotation, padding: CGFloat = 0) -> CGFloat {
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: rotation)
        guard d.width > 0, d.height > 0, viewport.width > padding * 2, viewport.height > padding * 2 else { return 1 }
        return clampScale(min((viewport.width - padding * 2) / d.width, (viewport.height - padding * 2) / d.height))
    }

    /// 图像居中时的 offset
    public static func centeredOffset(imageSize: CGSize, viewport: CGSize, scale: CGFloat, rotation: Rotation) -> CGPoint {
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: rotation)
        let w = d.width * scale, h = d.height * scale
        return CGPoint(x: (viewport.width - w) / 2, y: (viewport.height - h) / 2)
    }

    /// 构造「适应窗口 + 居中」状态
    public static func fitState(imageSize: CGSize, viewport: CGSize, rotation: Rotation, flipH: Bool = false, flipV: Bool = false, padding: CGFloat = 0) -> ViewState {
        let s = fitScale(imageSize: imageSize, viewport: viewport, rotation: rotation, padding: padding)
        return ViewState(scale: s, offset: centeredOffset(imageSize: imageSize, viewport: viewport, scale: s, rotation: rotation), rotation: rotation, flipH: flipH, flipV: flipV)
    }

    /// 以锚点（视图坐标）为缩放中心调整 scale，保持锚点下的图像内容视觉不动
    public static func zoomed(state: ViewState, targetScale: CGFloat, anchor: CGPoint, imageSize: CGSize) -> ViewState {
        let newScale = clampScale(targetScale)
        guard newScale != state.scale else { return state }
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        guard d.width > 0, d.height > 0 else { return state }
        // 锚点在图像内的比例位置（0~1，允许越界值）
        let relX = (anchor.x - state.offset.x) / (d.width * state.scale)
        let relY = (anchor.y - state.offset.y) / (d.height * state.scale)
        var out = state
        out.scale = newScale
        out.offset = CGPoint(x: anchor.x - relX * d.width * newScale,
                             y: anchor.y - relY * d.height * newScale)
        return out
    }

    /// 平移（translation 为视图坐标增量，y 向下为正）
    public static func panned(state: ViewState, translation: CGSize) -> ViewState {
        var out = state
        out.offset = CGPoint(x: state.offset.x + translation.width,
                             y: state.offset.y + translation.height)
        return out
    }

    /// 松手回吸：图像小于视口时回到居中；大于视口时限制可视区域至少保留 margin 内容
    /// 返回 nil 表示无需修正
    public static func snappedOffset(state: ViewState, viewport: CGSize, imageSize: CGSize, margin: CGFloat = 40) -> CGPoint? {
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        let w = d.width * state.scale, h = d.height * state.scale
        let fitsEntirely = w <= viewport.width && h <= viewport.height
        if fitsEntirely {
            let center = centeredOffset(imageSize: imageSize, viewport: viewport, scale: state.scale, rotation: state.rotation)
            return abs(center.x - state.offset.x) < 0.5 && abs(center.y - state.offset.y) < 0.5 ? nil : center
        }
        var o = state.offset
        // 水平：图像宽于视口时，确保视口内至少保留 margin 的图像
        if w > viewport.width {
            let minX = viewport.width - w - margin   // 右侧内容露出的下限
            let maxX = margin                        // 左侧内容露出的下限
            o.x = min(max(o.x, minX), maxX)
        } else {
            o.x = centeredOffset(imageSize: imageSize, viewport: viewport, scale: state.scale, rotation: state.rotation).x
        }
        if h > viewport.height {
            let minY = viewport.height - h - margin
            let maxY = margin
            o.y = min(max(o.y, minY), maxY)
        } else {
            o.y = centeredOffset(imageSize: imageSize, viewport: viewport, scale: state.scale, rotation: state.rotation).y
        }
        return abs(o.x - state.offset.x) < 0.5 && abs(o.y - state.offset.y) < 0.5 ? nil : o
    }

    // MARK: 屏幕坐标 ↔ 图像像素坐标（供裁剪等使用）

    /// 视图坐标 → 原始图像像素坐标（考虑缩放/平移/旋转/翻转）
    public static func viewPointToImagePixel(_ p: CGPoint, state: ViewState, imageSize: CGSize) -> CGPoint {
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        // 展示系内比例坐标
        let nx = (p.x - state.offset.x) / (d.width * state.scale)
        let ny = (p.y - state.offset.y) / (d.height * state.scale)
        return normalizedToPixel(CGPoint(x: nx, y: ny), rotation: state.rotation, flipH: state.flipH, flipV: state.flipV, imageSize: imageSize)
    }

    /// 展示系归一化坐标(0~1，左上原点) → 原始像素坐标
    public static func normalizedToPixel(_ n: CGPoint, rotation: Rotation, flipH: Bool, flipV: Bool, imageSize: CGSize) -> CGPoint {
        var x = n.x, y = n.y
        // 先撤销展示系的翻转
        if flipH { x = 1 - x }
        if flipV { y = 1 - y }
        // 再撤销展示系的旋转（展示系顺时针 rotation；逆变换为逆时针）
        switch rotation {
        case .deg0: break
        case .deg90:
            // 展示 = 原图顺时针 90°：原 (px,py) → 展示 (1 - py/H, px/W)
            // 逆：展示 (x,y) → 原始 (y * W? ...) 推导见测试
            let t = x; x = y; y = 1 - t
        case .deg180:
            x = 1 - x; y = 1 - y
        case .deg270:
            let t = y; y = x; x = 1 - t
        }
        return CGPoint(x: x * imageSize.width, y: y * imageSize.height)
    }

    /// 展示系归一化矩形(0~1) → 原始像素矩形（自动归一化为正 x/y/宽高）
    public static func normalizedRectToPixelRect(_ rect: CGRect, rotation: Rotation, flipH: Bool, flipV: Bool, imageSize: CGSize) -> CGRect {
        let a = normalizedToPixel(CGPoint(x: rect.minX, y: rect.minY), rotation: rotation, flipH: flipH, flipV: flipV, imageSize: imageSize)
        let b = normalizedToPixel(CGPoint(x: rect.maxX, y: rect.maxY), rotation: rotation, flipH: flipH, flipV: flipV, imageSize: imageSize)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// 原始图像像素坐标 → 展示系归一化坐标(0~1，左上原点)；与 `normalizedToPixel` 互逆
    public static func pixelToNormalized(_ pixel: CGPoint, rotation: Rotation, flipH: Bool, flipV: Bool, imageSize: CGSize) -> CGPoint {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let px = pixel.x / imageSize.width
        let py = pixel.y / imageSize.height
        var x: CGFloat
        var y: CGFloat
        // 正向应用展示系旋转（顺时针）
        switch rotation {
        case .deg0:
            x = px; y = py
        case .deg90:
            x = 1 - py; y = px
        case .deg180:
            x = 1 - px; y = 1 - py
        case .deg270:
            x = py; y = 1 - px
        }
        // 再应用展示系翻转
        if flipH { x = 1 - x }
        if flipV { y = 1 - y }
        return CGPoint(x: x, y: y)
    }

    /// 原始图像像素坐标 → 视图坐标（y-down point）；与 `viewPointToImagePixel` 互逆
    public static func imagePixelToViewPoint(_ pixel: CGPoint, state: ViewState, imageSize: CGSize) -> CGPoint {
        let n = pixelToNormalized(pixel, rotation: state.rotation, flipH: state.flipH, flipV: state.flipV, imageSize: imageSize)
        let d = ViewState.displayPixelSize(imageSize: imageSize, rotation: state.rotation)
        return CGPoint(x: state.offset.x + n.x * d.width * state.scale,
                       y: state.offset.y + n.y * d.height * state.scale)
    }

    /// 原始图像像素矩形 → 视图坐标矩形（自动归一化为正宽高）
    public static func imagePixelRectToViewRect(_ rect: CGRect, state: ViewState, imageSize: CGSize) -> CGRect {
        let a = imagePixelToViewPoint(CGPoint(x: rect.minX, y: rect.minY), state: state, imageSize: imageSize)
        let b = imagePixelToViewPoint(CGPoint(x: rect.maxX, y: rect.maxY), state: state, imageSize: imageSize)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
