import Foundation
import CoreGraphics

// MARK: - 编辑操作

public enum EditOperation: Equatable {
    case rotateLeft
    case rotateRight
    case flipH
    case flipV
    /// 相对当前图像的像素裁剪矩形
    case crop(CGRect)
    /// 缩放到指定尺寸
    case resize(CGSize)
    /// 亮度/对比/饱和/色温/锐化
    case adjust(AdjustmentValues)
    /// 文字水印
    case watermark(WatermarkSpec)

    /// 应用到 CGImage（纯函数式重放）
    public func apply(to image: CGImage) -> CGImage {
        switch self {
        case .rotateLeft: return ImageOps.rotate(image, by: .deg270)
        case .rotateRight: return ImageOps.rotate(image, by: .deg90)
        case .flipH: return ImageOps.flip(image, horizontal: true)
        case .flipV: return ImageOps.flip(image, horizontal: false)
        case .crop(let r): return ImageOps.crop(image, rect: r)
        case .resize(let s): return ImageOps.resize(image, to: s)
        case .adjust(let values): return Adjustments.render(image, values: values)
        case .watermark(let spec): return WatermarkRenderer.flattened(base: image, spec: spec)
        }
    }
}

// MARK: - 撤销/重做栈

public final class EditHistory {
    private var undoStack: [EditOperation] = []
    private var redoStack: [EditOperation] = []

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var count: Int { undoStack.count }

    public init() {}

    public func push(_ op: EditOperation) {
        undoStack.append(op)
        redoStack.removeAll()
    }

    public func popUndo() -> EditOperation? {
        guard let op = undoStack.popLast() else { return nil }
        redoStack.append(op)
        return op
    }

    public func popRedo() -> EditOperation? {
        guard let op = redoStack.popLast() else { return nil }
        undoStack.append(op)
        return op
    }

    /// 全量重放（用于撤销后重建当前状态）
    public func operations() -> [EditOperation] { undoStack }

    public func removeAll() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}
