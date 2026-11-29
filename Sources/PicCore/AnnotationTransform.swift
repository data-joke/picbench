import Foundation
import CoreGraphics

// MARK: - 标注坐标几何变换（随旋转/翻转/裁剪/缩放同步，可单测）

public enum AnnotationTransform {

    /// 旋转 90° 步进。quarterTurns > 0 = 顺时针（与 ImageOps.rotate .deg90 语义一致）。
    /// 坐标系：y-down 图像像素。
    public static func rotate(_ elements: [Annotation], quarterTurns: Int, imageSize: CGSize) -> [Annotation] {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return elements }
        var size = imageSize
        var out = elements
        for _ in 0..<turns {
            out = out.map { e in
                var n = e
                // 顺时针 90°（y-down）：(x, y) → (H - y, x)；新尺寸 = (H, W)
                n.rect = transformRect(e.rect) { CGPoint(x: size.height - $0.y, y: $0.x) }
                if let pts = e.points {
                    n.points = pts.map { CGPoint(x: size.height - $0.y, y: $0.x) }
                }
                return n
            }
            size = CGSize(width: size.height, height: size.width)
        }
        return out
    }

    public static func flip(_ elements: [Annotation], horizontal: Bool, imageSize: CGSize) -> [Annotation] {
        elements.map { e in
            var n = e
            let f: (CGPoint) -> CGPoint = horizontal
                ? { CGPoint(x: imageSize.width - $0.x, y: $0.y) }
                : { CGPoint(x: $0.x, y: imageSize.height - $0.y) }
            n.rect = transformRect(e.rect, f)
            if let pts = e.points { n.points = pts.map(f) }
            return n
        }
    }

    /// 裁剪：坐标平移到新原点；与裁剪区不相交的元素丢弃。
    /// 相交判定按线宽外扩包围盒——水平/垂直线与箭头的包围盒高度恰为 0，按面积判定会误杀
    /// （实测：画水平线后任意裁剪即永久丢失，且撤销裁剪无法找回）。
    public static func crop(_ elements: [Annotation], by rect: CGRect) -> [Annotation] {
        elements.compactMap { e in
            let pad = max(1, e.style.lineWidth / 2)
            let padded = e.rect.insetBy(dx: -pad, dy: -pad)
            let inter = padded.intersection(rect)
            guard !inter.isNull, inter.width > 0, inter.height > 0 else { return nil }
            var n = e
            n.rect = e.rect.offsetBy(dx: -rect.minX, dy: -rect.minY)
            if let pts = e.points {
                n.points = pts.map { CGPoint(x: $0.x - rect.minX, y: $0.y - rect.minY) }
            }
            return n
        }
    }

    /// 缩放：坐标与线宽/字号同步
    public static func resize(_ elements: [Annotation], from oldSize: CGSize, to newSize: CGSize) -> [Annotation] {
        guard oldSize.width > 0, oldSize.height > 0 else { return elements }
        let sx = newSize.width / oldSize.width
        let sy = newSize.height / oldSize.height
        let s = (sx + sy) / 2
        return elements.map { e in
            var n = e
            n.rect = CGRect(x: e.rect.minX * sx, y: e.rect.minY * sy,
                            width: e.rect.width * sx, height: e.rect.height * sy)
            if let pts = e.points {
                n.points = pts.map { CGPoint(x: $0.x * sx, y: $0.y * sy) }
            }
            n.style.lineWidth = max(1, e.style.lineWidth * s)
            n.style.fontSize = max(8, e.style.fontSize * s)
            n.style.mosaicCell = max(2, Int(CGFloat(e.style.mosaicCell) * s))
            return n
        }
    }

    /// 按 EditOperation 应用（inverse=true 用于撤销）
    /// - Parameter currentSize: 应用时的当前图像尺寸
    public static func apply(_ op: EditOperation, to elements: [Annotation],
                             currentSize: CGSize, inverse: Bool) -> [Annotation] {
        switch op {
        case .rotateLeft:
            return rotate(elements, quarterTurns: inverse ? 1 : -1, imageSize: currentSize)
        case .rotateRight:
            return rotate(elements, quarterTurns: inverse ? -1 : 1, imageSize: currentSize)
        case .flipH:
            return flip(elements, horizontal: true, imageSize: currentSize)
        case .flipV:
            return flip(elements, horizontal: false, imageSize: currentSize)
        case .crop(let r):
            return inverse ? cropUncut(elements, by: r) : crop(elements, by: r)
        case .resize(let s):
            return inverse ? resize(elements, from: s, to: currentSize)
                           : resize(elements, from: currentSize, to: s)
        case .adjust, .watermark:
            return elements
        }
    }

    /// 撤销 crop：逆变换后的当前元素 + 快照中被完全剪掉的元素，按原 z-order 合并
    public static func mergedUndo(snapshot: [Annotation], current: [Annotation]) -> [Annotation] {
        let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        var used = Set<UUID>()
        var result: [Annotation] = []
        for element in snapshot {
            if let restored = byID[element.id] {
                result.append(restored)
                used.insert(element.id)
            } else {
                result.append(element)
            }
        }
        for element in current where !used.contains(element.id) {
            result.append(element)
        }
        return result
    }

    /// 撤销裁剪时的逆操作（仅平移；被丢弃元素无法恢复——接受此限制）
    static func cropUncut(_ elements: [Annotation], by rect: CGRect) -> [Annotation] {
        elements.map { e in
            var n = e
            n.rect = e.rect.offsetBy(dx: rect.minX, dy: rect.minY)
            if let pts = e.points {
                n.points = pts.map { CGPoint(x: $0.x + rect.minX, y: $0.y + rect.minY) }
            }
            return n
        }
    }

    static func transformRect(_ r: CGRect, _ f: (CGPoint) -> CGPoint) -> CGRect {
        let a = f(CGPoint(x: r.minX, y: r.minY))
        let b = f(CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                      width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
