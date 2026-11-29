import Foundation
import CoreGraphics

// MARK: - 裁剪比例

public enum CropAspect: String, CaseIterable, Sendable {
    case free
    case ratio1x1
    case ratio4x3
    case ratio3x4
    case ratio16x9
    case ratio9x16
    case original

    public var displayName: String {
        switch self {
        case .free: return "自由"
        case .ratio1x1: return "1:1"
        case .ratio4x3: return "4:3"
        case .ratio3x4: return "3:4"
        case .ratio16x9: return "16:9"
        case .ratio9x16: return "9:16"
        case .original: return "原图比例"
        }
    }

    /// 像素宽高比（nil = 自由）
    public func pixelRatio(imageSize: CGSize) -> CGFloat? {
        switch self {
        case .free: return nil
        case .ratio1x1: return 1
        case .ratio4x3: return 4.0 / 3.0
        case .ratio3x4: return 3.0 / 4.0
        case .ratio16x9: return 16.0 / 9.0
        case .ratio9x16: return 9.0 / 16.0
        case .original:
            guard imageSize.height > 0 else { return nil }
            return imageSize.width / imageSize.height
        }
    }
}

// MARK: - 裁剪矩形编辑（视图 point 空间）

public enum CropHandle: String, CaseIterable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight, top, bottom, left, right
}

public enum CropMath {

    public static let minSize: CGFloat = 16

    /// 拖动句柄调整矩形（bounds 限制；aspect 锁定时固定对角/对边锚点）
    public static func applyDrag(handle: CropHandle, to rect: CGRect, delta: CGSize, in bounds: CGRect, aspect: CGFloat?) -> CGRect {
        var r = rect
        switch handle {
        case .topLeft:
            r.origin.x += delta.width; r.origin.y += delta.height
            r.size.width -= delta.width; r.size.height -= delta.height
        case .topRight:
            r.origin.y += delta.height
            r.size.width += delta.width; r.size.height -= delta.height
        case .bottomLeft:
            r.origin.x += delta.width
            r.size.width -= delta.width; r.size.height += delta.height
        case .bottomRight:
            r.size.width += delta.width; r.size.height += delta.height
        case .top:
            r.origin.y += delta.height; r.size.height -= delta.height
        case .bottom:
            r.size.height += delta.height
        case .left:
            r.origin.x += delta.width; r.size.width -= delta.width
        case .right:
            r.size.width += delta.width
        }
        if let aspect = aspect, aspect > 0 {
            r = applyAspect(handle: handle, original: rect, delta: delta, in: bounds, aspect: aspect)
        }
        return clamp(r, in: bounds)
    }

    /// 比例锁定：固定被拖句柄的对角（角句柄）或对边（边句柄）为锚，按拖动方向适配；
    /// 并限制在 bounds 可用空间内保比例收缩（此前以中心为锚，边界处比例失效且对角点漂移）
    static func applyAspect(handle: CropHandle, original: CGRect, delta: CGSize, in bounds: CGRect, aspect: CGFloat) -> CGRect {
        switch handle {
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let px: CGFloat, py: CGFloat, ax: CGFloat, ay: CGFloat
            switch handle {
            case .topLeft: (px, py, ax, ay) = (original.minX + delta.width, original.minY + delta.height, original.maxX, original.maxY)
            case .topRight: (px, py, ax, ay) = (original.maxX + delta.width, original.minY + delta.height, original.minX, original.maxY)
            case .bottomLeft: (px, py, ax, ay) = (original.minX + delta.width, original.maxY + delta.height, original.maxX, original.minY)
            default: (px, py, ax, ay) = (original.maxX + delta.width, original.maxY + delta.height, original.minX, original.minY)
            }
            let dirX: CGFloat = px >= ax ? 1 : -1
            let dirY: CGFloat = py >= ay ? 1 : -1
            let availW = max(0, dirX > 0 ? bounds.maxX - ax : ax - bounds.minX)
            let availH = max(0, dirY > 0 ? bounds.maxY - ay : ay - bounds.minY)
            var w = min(abs(px - ax), availW)
            var h = w / aspect
            if h > availH { h = availH; w = h * aspect }
            let x = dirX > 0 ? ax : ax - w
            let y = dirY > 0 ? ay : ay - h
            return CGRect(x: x, y: y, width: w, height: h)
        case .top, .bottom:
            var h = min(max(handle == .top ? original.height - delta.height : original.height + delta.height, 0), bounds.height)
            h = min(h, handle == .top ? max(original.maxY, 0) : max(bounds.height - original.minY, 0))
            var w = h * aspect
            if w > bounds.width { w = bounds.width; h = w / aspect }
            let x = min(max(original.midX - w / 2, 0), max(0, bounds.width - w))
            let y = handle == .top ? original.maxY - h : original.minY
            return CGRect(x: x, y: y, width: w, height: h)
        case .left, .right:
            var w = min(max(handle == .left ? original.width - delta.width : original.width + delta.width, 0), bounds.width)
            w = min(w, handle == .left ? max(original.maxX, 0) : max(bounds.width - original.minX, 0))
            var h = w / aspect
            if h > bounds.height { h = bounds.height; w = h * aspect }
            let y = min(max(original.midY - h / 2, 0), max(0, bounds.height - h))
            let x = handle == .left ? original.maxX - w : original.minX
            return CGRect(x: x, y: y, width: w, height: h)
        }
    }

    /// 整体移动（bounds 内）
    public static func move(rect: CGRect, delta: CGSize, in bounds: CGRect) -> CGRect {
        var x = rect.minX + delta.width
        var y = rect.minY + delta.height
        x = min(max(0, x), max(0, bounds.width - rect.width))
        y = min(max(0, y), max(0, bounds.height - rect.height))
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    /// 收敛：最小尺寸 + 越界拉回（aspect 锁定时先保比例再收敛尺寸）
    public static func clamp(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        var r = rect
        // 拉回范围
        if r.maxX > bounds.width { r.size.width = bounds.width - r.minX }
        if r.maxY > bounds.height { r.size.height = bounds.height - r.minY }
        if r.minX < 0 { r.size.width += r.minX; r.origin.x = 0 }
        if r.minY < 0 { r.size.height += r.minY; r.origin.y = 0 }
        // 拉回可能产生负尺寸（矩形完全在界外时）。
        // CGRect 的 width/minX 等访问器按「标准化」值计算而裸 size 字段保留负值，
        // 必须先归零，否则下面的最小尺寸分支被 |负值| 跳过、最终产出图外矩形
        if r.size.width < 0 { r.size.width = 0 }
        if r.size.height < 0 { r.size.height = 0 }
        // 最小尺寸（超限时截断）
        if r.size.width < minSize { r.size.width = min(minSize, bounds.width) }
        if r.size.height < minSize { r.size.height = min(minSize, bounds.height) }
        // 最小尺寸修正可能把矩形重新推出边界（曾致像素裁剪空转而标注全部被清）
        r.origin.x = min(max(r.origin.x, 0), max(0, bounds.width - r.size.width))
        r.origin.y = min(max(r.origin.y, 0), max(0, bounds.height - r.size.height))
        return r
    }

    /// 初始矩形：内容区内缩 margin
    public static func initialRect(in bounds: CGRect, marginFraction: CGFloat = 0.08) -> CGRect {
        let m = min(bounds.width, bounds.height) * marginFraction
        let x = min(m, bounds.width / 4), y = min(m, bounds.height / 4)
        return CGRect(x: x, y: y, width: bounds.width - x * 2, height: bounds.height - y * 2)
    }
}
