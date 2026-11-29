import Foundation
import CoreGraphics

// MARK: - 颜色（Codable 友好，跨层传递）

public struct AnnotationColor: Codable, Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public static let red = AnnotationColor(r: 1, g: 0.27, b: 0.23)
    public static let orange = AnnotationColor(r: 1, g: 0.58, b: 0.0)
    public static let yellow = AnnotationColor(r: 1, g: 0.8, b: 0.0)
    public static let green = AnnotationColor(r: 0.22, g: 0.78, b: 0.35)
    public static let blue = AnnotationColor(r: 0.19, g: 0.5, b: 1)
    public static let purple = AnnotationColor(r: 0.65, g: 0.35, b: 0.94)
    public static let black = AnnotationColor(r: 0.13, g: 0.13, b: 0.13)
    public static let white = AnnotationColor(r: 1, g: 1, b: 1)

    public static let palette: [AnnotationColor] = [.red, .orange, .yellow, .green, .blue, .purple, .black, .white]

    public var hex: String {
        String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

// MARK: - 样式

/// 形状填充方式（矩形/椭圆）
public enum ShapeFill: String, Codable, CaseIterable, Sendable {
    case stroke = "描边"
    case fill = "填充"
    case strokeFill = "描边+填充"

    public var hasFill: Bool { self != .stroke }
    public var hasStroke: Bool { self != .fill }
}

/// 箭头样式
public enum ArrowHeadStyle: String, Codable, CaseIterable, Sendable {
    case solid
    case open
    case none

    public var displayName: String {
        switch self {
        case .solid: return "实心"
        case .open: return "空心"
        case .none: return "无箭头"
        }
    }
}

public struct AnnotationStyle: Codable, Equatable, Sendable {
    public var color: AnnotationColor
    /// 线宽（图像像素）
    public var lineWidth: CGFloat
    /// 文字字号（图像像素）
    public var fontSize: CGFloat
    /// 高亮透明度 0~1
    public var alpha: CGFloat
    /// 马赛克粒度（像素）
    public var mosaicCell: Int
    /// 马赛克模式：false=块状像素化 true=高斯模糊
    public var mosaicBlur: Bool
    /// 矩形/椭圆填充（旧存档无此字段，容错回退描边）
    public var fill: ShapeFill
    /// 文字自动换行宽度（图像像素；0 = 不换行）
    public var textMaxWidth: CGFloat
    /// 虚线描边
    public var lineDash: Bool
    /// 箭头样式
    public var arrowHead: ArrowHeadStyle
    /// 文字背景底色（提升复杂图片上的可读性）
    public var textBackground: Bool

    public init(color: AnnotationColor = .red,
                lineWidth: CGFloat = 6,
                fontSize: CGFloat = 48,
                alpha: CGFloat = 0.4,
                mosaicCell: Int = 18,
                mosaicBlur: Bool = false,
                fill: ShapeFill = .stroke,
                textMaxWidth: CGFloat = 0,
                lineDash: Bool = false,
                arrowHead: ArrowHeadStyle = .solid,
                textBackground: Bool = false) {
        self.color = color
        self.lineWidth = lineWidth
        self.fontSize = fontSize
        self.alpha = alpha
        self.mosaicCell = mosaicCell
        self.mosaicBlur = mosaicBlur
        self.fill = fill
        self.textMaxWidth = textMaxWidth
        self.lineDash = lineDash
        self.arrowHead = arrowHead
        self.textBackground = textBackground
    }

    private enum CodingKeys: String, CodingKey {
        case color, lineWidth, fontSize, alpha, mosaicCell, mosaicBlur, fill, textMaxWidth,
             lineDash, arrowHead, textBackground
    }

    /// 逐字段容错（新增字段后旧模板/设置不整包失效）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        color = (try? c.decodeIfPresent(AnnotationColor.self, forKey: .color)) ?? AnnotationColor.red
        lineWidth = (try? c.decodeIfPresent(CGFloat.self, forKey: .lineWidth)) ?? 6
        fontSize = (try? c.decodeIfPresent(CGFloat.self, forKey: .fontSize)) ?? 48
        alpha = (try? c.decodeIfPresent(CGFloat.self, forKey: .alpha)) ?? 0.4
        mosaicCell = (try? c.decodeIfPresent(Int.self, forKey: .mosaicCell)) ?? 18
        mosaicBlur = (try? c.decodeIfPresent(Bool.self, forKey: .mosaicBlur)) ?? false
        fill = (try? c.decodeIfPresent(ShapeFill.self, forKey: .fill)) ?? .stroke
        textMaxWidth = (try? c.decodeIfPresent(CGFloat.self, forKey: .textMaxWidth)) ?? 0
        lineDash = (try? c.decodeIfPresent(Bool.self, forKey: .lineDash)) ?? false
        arrowHead = (try? c.decodeIfPresent(ArrowHeadStyle.self, forKey: .arrowHead)) ?? .solid
        textBackground = (try? c.decodeIfPresent(Bool.self, forKey: .textBackground)) ?? false
    }
}

// MARK: - 元素

public enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case arrow = "箭头"
    case rect = "矩形"
    case ellipse = "椭圆"
    case line = "直线"
    case pen = "画笔"
    case marker = "记号笔"
    case text = "文字"
    case mosaic = "马赛克"
    case highlight = "高亮"
    case badge = "序号"
    case callout = "气泡"
    case eraser = "橡皮擦"   // 仅作工具标识，永不产生元素

    public var symbolName: String {
        switch self {
        case .arrow: return "arrow.up.right"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .line: return "line.diagonal"
        case .pen: return "pencil.tip"
        case .marker: return "paintbrush"
        case .text: return "text.cursor"
        case .mosaic: return "square.grid.3x3"
        case .highlight: return "highlighter"
        case .badge: return "circle.grid.2x2"  // 占位，UI 映射数字
        case .callout: return "bubble.left"
        case .eraser: return "eraser.fill"
        }
    }

    /// 工具条快捷键（标注模式内数字键切换）
    public var toolShortcut: String? {
        switch self {
        case .arrow: return "1"
        case .rect: return "2"
        case .ellipse: return "3"
        case .line: return "4"
        case .pen: return "5"
        case .marker: return "6"
        case .text: return "7"
        case .mosaic: return "8"
        case .highlight: return "9"
        case .badge: return "0"
        case .callout: return "C"
        case .eraser: return "E"
        }
    }
}

/// 标注元素（像素坐标，与图像尺寸绑定）
public struct Annotation: Codable, Identifiable, Equatable {
    public var id: UUID
    public var kind: AnnotationKind
    /// 包围盒（像素）；line/arrow 的起终点 = 对角
    public var rect: CGRect
    /// 画笔轨迹点（像素）
    public var points: [CGPoint]?
    /// 文字内容 / badge 序号文本
    public var text: String?
    public var style: AnnotationStyle

    public init(id: UUID = UUID(), kind: AnnotationKind, rect: CGRect,
                points: [CGPoint]? = nil, text: String? = nil, style: AnnotationStyle = AnnotationStyle()) {
        self.id = id
        self.kind = kind
        self.rect = rect
        self.points = points
        self.text = text
        self.style = style
    }

    /// line/arrow 的真实起终点（拖拽方向决定箭头指向）。
    /// 优先用 points（绘制时记录），回退到包围盒对角（旧数据兼容）。
    public var startPoint: CGPoint { points?.first ?? rect.origin }
    public var endPoint: CGPoint {
        if let pts = points, pts.count >= 2 { return pts[1] }
        return CGPoint(x: rect.maxX, y: rect.maxY)
    }

    // MARK: 命中测试

    /// 点是否命中元素本体（threshold 像素）
    public func hitTest(_ p: CGPoint, threshold: CGFloat) -> Bool {
        switch kind {
        case .rect, .ellipse:
            // 填充形状是「面」，整域命中；描边形状本体是线，只命中边框带——
            // 否则矩形/椭圆内部无法再画新元素（落点即变拖动，标注工具的通行痛点）
            if style.fill.hasFill { return rect.insetBy(dx: -threshold, dy: -threshold).contains(p) }
            let outer = rect.insetBy(dx: -threshold - style.lineWidth / 2, dy: -threshold - style.lineWidth / 2)
            let inner = rect.insetBy(dx: threshold + style.lineWidth / 2, dy: threshold + style.lineWidth / 2)
            guard outer.contains(p) else { return false }
            if !inner.isNull, inner.contains(p), inner.width > 0, inner.height > 0 {
                // 椭圆再校验：内缩矩形仅是必要条件，角部不属于椭圆本体
                if kind == .ellipse {
                    let nx = (p.x - rect.midX) / max(rect.width / 2, 1)
                    let ny = (p.y - rect.midY) / max(rect.height / 2, 1)
                    let inOuterEllipse = (nx * nx + ny * ny) <= 1 + threshold / max(min(rect.width, rect.height) / 2, 1)
                    let inInnerEllipse = (nx * nx + ny * ny) <= 1
                    return inOuterEllipse && !inInnerEllipse
                }
                return false  // rect：内部穿透
            }
            return true  // 边框带内
        case .mosaic, .highlight, .text, .badge, .callout:
            return rect.insetBy(dx: -threshold, dy: -threshold).contains(p)
        case .line, .arrow:
            return Self.distanceToSegment(p, startPoint, endPoint) <= threshold + style.lineWidth
        case .pen, .marker:
            guard let pts = points, pts.count > 1 else { return false }
            for i in 0..<(pts.count - 1) where Self.distanceToSegment(p, pts[i], pts[i + 1]) <= threshold + style.lineWidth {
                return true
            }
            return false
        case .eraser:
            return false
        }
    }

    /// 命中哪个调整句柄（nil=不在句柄上）。
    /// line/arrow 只提供角句柄：边中点句柄只改 rect 不改 points，拖了视觉无变化
    public func handle(at p: CGPoint, threshold: CGFloat) -> CropHandle? {
        let cornerOnly = kind == .line || kind == .arrow
        let handles: [(CropHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.top, CGPoint(x: rect.midX, y: rect.minY)),
            (.bottom, CGPoint(x: rect.midX, y: rect.maxY)),
            (.left, CGPoint(x: rect.minX, y: rect.midY)),
            (.right, CGPoint(x: rect.maxX, y: rect.midY)),
        ]
        for (h, hp) in handles
        where hypot(p.x - hp.x, p.y - hp.y) <= threshold
              && !(cornerOnly && !Annotation.isCornerHandle(h)) {
            return h
        }
        return nil
    }

    public static func isCornerHandle(_ h: CropHandle) -> Bool {
        h == .topLeft || h == .topRight || h == .bottomLeft || h == .bottomRight
    }

    /// 距线段距离
    public static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abx = b.x - a.x, aby = b.y - a.y
        let len2 = abx * abx + aby * aby
        if len2 == 0 { return hypot(p.x - a.x, p.y - a.y) }
        var t = ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2
        t = min(max(t, 0), 1)
        return hypot(p.x - (a.x + t * abx), p.y - (a.y + t * aby))
    }

}

// MARK: - 撤销栈

public enum AnnotationOp: Equatable {
    case add(Annotation)
    case remove(index: Int, element: Annotation)
    case modify(id: UUID, before: Annotation, after: Annotation)
    /// 叠放顺序调整（数组索引越大越靠上）
    case reorder(id: UUID, from: Int, to: Int)
    /// 复合操作（多选删除/组移动/批量改样式）：整体作为一条撤销记录
    case batch([AnnotationOp])
}

public final class AnnotationHistory {
    private var undoStack: [AnnotationOp] = []
    private var redoStack: [AnnotationOp] = []

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public init() {}

    public func push(_ op: AnnotationOp) {
        undoStack.append(op)
        redoStack.removeAll()
    }

    /// 取出上一步（供调用方应用到 elements）
    public func popUndo() -> AnnotationOp? {
        guard let op = undoStack.popLast() else { return nil }
        redoStack.append(op)
        return op
    }

    public func popRedo() -> AnnotationOp? {
        guard let op = redoStack.popLast() else { return nil }
        undoStack.append(op)
        return op
    }

    public func removeAll() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}

// MARK: - 几何工具（纯函数，可单测）

public enum AnnotationGeometry {

    /// 点集包围盒
    public static func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 字号变化后重算文字 / 序号包围盒（否则命中框与渲染错位）。
    /// 主窗口属性条、贴图标注条、截图遮罩三处共用。
    public static func restyleBounds(_ element: inout Annotation) {
        switch element.kind {
        case .text:
            if let text = element.text {
                let size = AnnotationRenderer.measureText(text, fontSize: element.style.fontSize,
                                                          maxWidth: element.style.textMaxWidth)
                element.rect = CGRect(origin: element.rect.origin, size: size)
            }
        case .badge:
            let radius = max(element.style.fontSize * 0.62, 14)
            let center = CGPoint(x: element.rect.midX, y: element.rect.midY)
            element.rect = CGRect(x: center.x - radius, y: center.y - radius,
                                  width: radius * 2, height: radius * 2)
        default:
            break
        }
    }

    /// 句柄拖拽：固定对角/对边，产生新 rect（防翻转，最小 2px）
    public static func resizedRect(_ origin: CGRect, handle: CropHandle, to p: CGPoint) -> CGRect {
        var minX = origin.minX, minY = origin.minY, maxX = origin.maxX, maxY = origin.maxY
        switch handle {
        case .topLeft: minX = p.x; minY = p.y
        case .topRight: maxX = p.x; minY = p.y
        case .bottomLeft: minX = p.x; maxY = p.y
        case .bottomRight: maxX = p.x; maxY = p.y
        case .top: minY = p.y
        case .bottom: maxY = p.y
        case .left: minX = p.x
        case .right: maxX = p.x
        }
        if maxX - minX < 2 { maxX = minX + 2 }
        if maxY - minY < 2 { maxY = minY + 2 }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

// MARK: - 按工具记忆样式（主窗口 / 贴图窗 / 截图遮罩共用，纯函数可单测）

public enum AnnotationStyleMemory {

    /// 切换工具后应使用的样式：把当前样式记到旧工具名下，再取新工具上次使用的样式；
    /// 新工具没有记录时沿用当前样式，记号笔首次使用且线宽不足则给宽幅默认（24）。
    /// - Parameter store: 以工具 rawValue 为键的样式表，会被就地更新
    public static func style(afterSwitchingFrom oldTool: AnnotationKind, to newTool: AnnotationKind,
                             current: AnnotationStyle,
                             store: inout [String: AnnotationStyle]) -> AnnotationStyle {
        store[oldTool.rawValue] = current
        if let saved = store[newTool.rawValue] {
            return saved
        }
        var style = current
        if newTool == .marker, style.lineWidth < 16 {
            style.lineWidth = 24
        }
        return style
    }
}

// MARK: - 操作应用（纯函数，可单测）

public enum AnnotationOps {
    /// 应用「撤销」op 的逆操作到元素数组
    public static func applyUndo(_ op: AnnotationOp, to elements: inout [Annotation]) {
        switch op {
        case .add(let e):
            elements.removeAll { $0.id == e.id }
        case .remove(let index, let e):
            let i = min(index, elements.count)
            elements.insert(e, at: i)
        case .modify(let id, let before, _):
            if let i = elements.firstIndex(where: { $0.id == id }) {
                elements[i] = before
            }
        case .reorder(_, let from, let to):
            move(elements: &elements, from: to, to: from)
        case .batch(let ops):
            // 逆序撤销，保证 remove(index:) 的索引仍然有效
            for op in ops.reversed() { applyUndo(op, to: &elements) }
        }
    }

    /// 应用「重做」op 的正操作
    public static func applyRedo(_ op: AnnotationOp, to elements: inout [Annotation]) {
        switch op {
        case .add(let e):
            elements.append(e)
        case .remove(_, let e):
            elements.removeAll { $0.id == e.id }
        case .modify(let id, _, let after):
            if let i = elements.firstIndex(where: { $0.id == id }) {
                elements[i] = after
            }
        case .reorder(_, let from, let to):
            move(elements: &elements, from: from, to: to)
        case .batch(let ops):
            for op in ops { applyRedo(op, to: &elements) }
        }
    }

    private static func move(elements: inout [Annotation], from: Int, to: Int) {
        guard elements.indices.contains(from) else { return }
        let item = elements.remove(at: from)
        let target = min(max(to, 0), elements.count)
        elements.insert(item, at: target)
    }
}
