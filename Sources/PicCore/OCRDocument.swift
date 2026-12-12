import Foundation
import CoreGraphics

// MARK: - 结构化 OCR 文档（纯图像像素坐标，左上原点 y-down）

/// 单个字符（Swift Character 字素）在原图像素空间中的包围盒
public struct OCRCharacterBox: Equatable, Sendable {
    public let charIndex: Int
    public let rect: CGRect

    public init(charIndex: Int, rect: CGRect) {
        self.charIndex = charIndex
        self.rect = rect
    }
}

/// 一行识别文字（`characters.count == text.count`）
public struct OCRTextLine: Equatable, Sendable {
    public let id: Int
    public let text: String
    public let boundingBox: CGRect
    public let characters: [OCRCharacterBox]
    public let confidence: Float

    public init(id: Int, text: String, boundingBox: CGRect,
                characters: [OCRCharacterBox], confidence: Float = 1) {
        self.id = id
        self.text = text
        self.boundingBox = boundingBox
        self.characters = characters
        self.confidence = confidence
    }

    /// 安全截取字素区间 `[start..<end]`（越界自动钳制）
    public func substring(from start: Int, to end: Int) -> String {
        let count = text.count
        let lo = max(0, min(start, count))
        let hi = max(lo, min(end, count))
        guard lo < hi else { return "" }
        let s = text.index(text.startIndex, offsetBy: lo)
        let e = text.index(text.startIndex, offsetBy: hi)
        return String(text[s..<e])
    }
}

/// 整张图的 OCR 布局结果
public struct OCRDocument: Equatable, Sendable {
    public let imageSize: CGSize
    public let language: OCRLanguage
    public let lines: [OCRTextLine]

    public init(imageSize: CGSize, language: OCRLanguage, lines: [OCRTextLine]) {
        self.imageSize = imageSize
        self.language = language
        self.lines = lines
    }

    public var isEmpty: Bool { lines.isEmpty }

    /// 按阅读序拼接的全文（同行邻块智能连接，跨行换行）
    public var fullText: String {
        guard let all = OCRSelectionMath.selectAll(in: self) else { return "" }
        return OCRSelectionMath.extractText(selection: all, in: self)
    }
}

// MARK: - 文本选区

/// 文本光标位置：`charIndex` 取值 `0...line.characters.count`（字间边界）
public struct OCRTextPosition: Equatable, Comparable, Sendable {
    public let lineIndex: Int
    public let charIndex: Int

    public init(lineIndex: Int, charIndex: Int) {
        self.lineIndex = lineIndex
        self.charIndex = charIndex
    }

    public static func < (lhs: OCRTextPosition, rhs: OCRTextPosition) -> Bool {
        if lhs.lineIndex != rhs.lineIndex { return lhs.lineIndex < rhs.lineIndex }
        return lhs.charIndex < rhs.charIndex
    }
}

/// 划选文本范围（支持反向拖拽：`focus < anchor`）
public struct OCRTextSelection: Equatable, Sendable {
    public let anchor: OCRTextPosition
    public let focus: OCRTextPosition

    public init(anchor: OCRTextPosition, focus: OCRTextPosition) {
        self.anchor = anchor
        self.focus = focus
    }

    public var start: OCRTextPosition { min(anchor, focus) }
    public var end: OCRTextPosition { max(anchor, focus) }
    public var isEmpty: Bool { anchor == focus }
}

// MARK: - 坐标换算、阅读序排序、命中与划选数学（纯逻辑可单测）

public enum OCRSelectionMath {

    /// Vision 归一化坐标（左下原点 y-up, 0...1）→ 图像像素矩形（左上原点 y-down），钳制在图像内
    public static func visionRectToImagePixel(_ rect: CGRect, imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let x = rect.minX * imageSize.width
        let y = (1.0 - rect.maxY) * imageSize.height
        let w = rect.width * imageSize.width
        let h = rect.height * imageSize.height
        let raw = CGRect(x: x, y: y, width: w, height: h)
        let bounds = CGRect(origin: .zero, size: imageSize)
        let clamped = raw.intersection(bounds)
        return clamped.isNull ? .zero : clamped
    }

    /// 视觉阅读序排序：先按视觉行聚类（从上到下），同行内按 `minX` 从左到右，最后顺序重编 `id`
    public static func sortLines(_ lines: [OCRTextLine]) -> [OCRTextLine] {
        guard !lines.isEmpty else { return [] }
        let byTop = lines.sorted { a, b in
            if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.5 {
                return a.boundingBox.midY < b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        // 按与当前视觉行平均纵带的重叠聚成视觉行（避免单条倾斜/偏高项把连续多行雪球式吞并）
        var rows: [(sumMinY: CGFloat, sumMaxY: CGFloat, items: [OCRTextLine])] = []
        for line in byTop {
            let box = line.boundingBox
            if let lastIdx = rows.indices.last {
                let row = rows[lastIdx]
                let n = CGFloat(row.items.count)
                let avgMinY = row.sumMinY / n
                let avgMaxY = row.sumMaxY / n
                let overlap = min(box.maxY, avgMaxY) - max(box.minY, avgMinY)
                let minH = max(1, min(box.height, avgMaxY - avgMinY))
                if overlap >= 0.5 * minH {
                    rows[lastIdx].items.append(line)
                    rows[lastIdx].sumMinY += box.minY
                    rows[lastIdx].sumMaxY += box.maxY
                    continue
                }
            }
            rows.append((box.minY, box.maxY, [line]))
        }
        var result: [OCRTextLine] = []
        result.reserveCapacity(lines.count)
        for row in rows {
            let sortedRow = row.items.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            for item in sortedRow {
                result.append(OCRTextLine(id: result.count,
                                          text: item.text,
                                          boundingBox: item.boundingBox,
                                          characters: item.characters,
                                          confidence: item.confidence))
            }
        }
        return result
    }

    /// 两段连续文本间的连接符：同一视觉行内紧邻中文直接拼接、分列/西文补空格；跨行用 `\n`
    public static func lineSeparator(between a: OCRTextLine, and b: OCRTextLine) -> String {
        let overlap = min(a.boundingBox.maxY, b.boundingBox.maxY) - max(a.boundingBox.minY, b.boundingBox.minY)
        let minH = max(1, min(a.boundingBox.height, b.boundingBox.height))
        let sameRow = overlap >= 0.5 * minH && b.boundingBox.minX >= a.boundingBox.midX
        guard sameRow else { return "\n" }
        let gap = b.boundingBox.minX - a.boundingBox.maxX
        // 仅间距 ≤ 0.8 倍行高的紧邻中文视作同一短语无缝拼接；表格双列等大间距保留空格
        if gap <= minH * 0.8,
           let last = a.text.last, let first = b.text.first,
           isCJK(last) && isCJK(first) {
            return ""
        }
        return " "
    }

    /// 字符是否属于 CJK 表意文字 / 全角标点（用于同行无缝拼接）
    public static func isCJK(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x3000...0x303F,   // CJK 标点
                 0x3400...0x4DBF,   // CJK 扩展 A
                 0x4E00...0x9FFF,   // CJK 统一表意文字
                 0xF900...0xFAFF,   // CJK 兼容
                 0xFF00...0xFFEF:   // 全角符号
                return true
            default:
                continue
            }
        }
        return false
    }

    /// 命中检测：优先严格落入行内，其次外扩 `padding` 容差；重叠时按到框边缘/纵心距离判胜（避免长行边缘误命中相邻短行）
    public static func hitTestLine(at pixelPoint: CGPoint,
                                   in doc: OCRDocument,
                                   padding: CGFloat = 4) -> Int? {
        var bestIndex: Int?
        var bestStrict = false
        var bestScore = CGFloat.greatestFiniteMagnitude
        for (i, line) in doc.lines.enumerated() {
            let box = line.boundingBox
            let strict = box.contains(pixelPoint)
            if !strict && !box.insetBy(dx: -padding, dy: -padding).contains(pixelPoint) {
                continue
            }
            // 严格命中恒优于外扩命中
            if bestStrict && !strict { continue }
            let dx = horizontalDistance(pixelPoint.x, to: box)
            let dy = abs(pixelPoint.y - box.midY)
            let score = dx * 2 + dy
            if (strict && !bestStrict) || score < bestScore {
                bestStrict = strict
                bestScore = score
                bestIndex = i
            }
        }
        return bestIndex
    }

    /// 判断拖拽矩形（像素坐标）是否扫过任意文本行（外扩 `padding` 像素）
    public static func intersectsAnyLine(_ pixelRect: CGRect,
                                         in doc: OCRDocument,
                                         padding: CGFloat = 4) -> Bool {
        let r = pixelRect.standardized
        for line in doc.lines {
            if line.boundingBox.insetBy(dx: -padding, dy: -padding).intersects(r) {
                return true
            }
        }
        return false
    }

    /// 映射任意像素坐标到最近文本光标位（跨行/行间拖拽不断档）
    public static func nearestPosition(to pixelPoint: CGPoint, in doc: OCRDocument) -> OCRTextPosition? {
        guard !doc.lines.isEmpty else { return nil }
        // 1. 优先命中垂直覆盖该点 Y 的行（多列同行时取水平最近）
        var chosenLine: Int?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for (i, line) in doc.lines.enumerated() {
            let box = line.boundingBox
            if pixelPoint.y >= box.minY && pixelPoint.y <= box.maxY {
                let dx = horizontalDistance(pixelPoint.x, to: box)
                if dx < bestScore {
                    bestScore = dx
                    chosenLine = i
                }
            }
        }
        // 2. 不在任何行垂直范围内时：纵向距离加权 4×，优先选垂直最近行
        if chosenLine == nil {
            for (i, line) in doc.lines.enumerated() {
                let box = line.boundingBox
                let dy = verticalDistance(pixelPoint.y, to: box)
                let dx = horizontalDistance(pixelPoint.x, to: box)
                let score = dy * 4 + dx
                if score < bestScore {
                    bestScore = score
                    chosenLine = i
                }
            }
        }
        guard let lineIdx = chosenLine else { return nil }
        let charIdx = nearestCharIndex(atX: pixelPoint.x, in: doc.lines[lineIdx])
        return OCRTextPosition(lineIndex: lineIdx, charIndex: charIdx)
    }

    /// 某行内给定像素 X 对应的光标索引 `0...characters.count`
    public static func nearestCharIndex(atX x: CGFloat, in line: OCRTextLine) -> Int {
        let chars = line.characters
        guard let first = chars.first, let last = chars.last else { return 0 }
        if x <= first.rect.minX { return 0 }
        if x >= last.rect.maxX { return chars.count }
        var bestIdx = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (i, box) in chars.enumerated() {
            if x >= box.rect.minX && x <= box.rect.maxX {
                return x < box.rect.midX ? i : i + 1
            }
            let d = abs(x - box.rect.midX)
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        let box = chars[bestIdx]
        return x < box.rect.midX ? bestIdx : bestIdx + 1
    }

    /// 双击选词（Foundation `.byWords` 兼容英文单词与中文分词；标点/空白回退单字）
    public static func wordSelection(at pixelPoint: CGPoint,
                                     in doc: OCRDocument,
                                     padding: CGFloat = 6) -> OCRTextSelection? {
        guard let lineIdx = hitTestLine(at: pixelPoint, in: doc, padding: padding) else { return nil }
        let line = doc.lines[lineIdx]
        let count = line.characters.count
        guard count > 0 else { return nil }
        let caret = nearestCharIndex(atX: pixelPoint.x, in: line)
        let targetChar = min(max(caret == count ? count - 1 : caret, 0), count - 1)
        let text = line.text
        var foundRange: Range<Int>?
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, subRange, _, stop in
            let lo = text.distance(from: text.startIndex, to: subRange.lowerBound)
            let hi = text.distance(from: text.startIndex, to: subRange.upperBound)
            if targetChar >= lo && targetChar < hi {
                foundRange = lo..<hi
                stop = true
            }
        }
        let range = foundRange ?? (targetChar..<(targetChar + 1))
        return OCRTextSelection(anchor: OCRTextPosition(lineIndex: lineIdx, charIndex: range.lowerBound),
                                focus: OCRTextPosition(lineIndex: lineIdx, charIndex: range.upperBound))
    }

    /// 三击选整行
    public static func lineSelection(at pixelPoint: CGPoint,
                                     in doc: OCRDocument,
                                     padding: CGFloat = 6) -> OCRTextSelection? {
        guard let lineIdx = hitTestLine(at: pixelPoint, in: doc, padding: padding) else { return nil }
        let count = doc.lines[lineIdx].characters.count
        guard count > 0 else { return nil }
        return OCRTextSelection(anchor: OCRTextPosition(lineIndex: lineIdx, charIndex: 0),
                                focus: OCRTextPosition(lineIndex: lineIdx, charIndex: count))
    }

    /// 全选文档
    public static func selectAll(in doc: OCRDocument) -> OCRTextSelection? {
        guard let lastIdx = doc.lines.indices.last else { return nil }
        let lastCount = doc.lines[lastIdx].characters.count
        guard lastIdx > 0 || lastCount > 0 else { return nil }
        return OCRTextSelection(anchor: OCRTextPosition(lineIndex: 0, charIndex: 0),
                                focus: OCRTextPosition(lineIndex: lastIdx, charIndex: lastCount))
    }

    /// 合并两段选区（用于双击/三击后继续拖拽按词/按行扩展）
    public static func union(_ a: OCRTextSelection, _ b: OCRTextSelection) -> OCRTextSelection {
        OCRTextSelection(anchor: min(a.start, b.start), focus: max(a.end, b.end))
    }

    /// 提取选区对应文本
    public static func extractText(selection: OCRTextSelection, in doc: OCRDocument) -> String {
        guard !selection.isEmpty, !doc.lines.isEmpty else { return "" }
        let start = clamp(selection.start, in: doc)
        let end = clamp(selection.end, in: doc)
        guard start < end else { return "" }
        if start.lineIndex == end.lineIndex {
            return doc.lines[start.lineIndex].substring(from: start.charIndex, to: end.charIndex)
        }
        var output = ""
        var previousLine: OCRTextLine?
        for idx in start.lineIndex...end.lineIndex {
            let line = doc.lines[idx]
            let lo = (idx == start.lineIndex) ? start.charIndex : 0
            let hi = (idx == end.lineIndex) ? end.charIndex : line.characters.count
            let piece = line.substring(from: lo, to: hi)
            guard !piece.isEmpty else { continue }
            if let prev = previousLine {
                output += lineSeparator(between: prev, and: line)
            }
            output += piece
            previousLine = line
        }
        return output
    }

    /// 计算选区每行的合并高亮矩形（图像像素坐标，统一采用行高以保持视觉平整）
    public static func highlightRects(for selection: OCRTextSelection, in doc: OCRDocument) -> [CGRect] {
        guard !selection.isEmpty, !doc.lines.isEmpty else { return [] }
        let start = clamp(selection.start, in: doc)
        let end = clamp(selection.end, in: doc)
        guard start < end else { return [] }
        var rects: [CGRect] = []
        for idx in start.lineIndex...end.lineIndex {
            let line = doc.lines[idx]
            let lo = (idx == start.lineIndex) ? start.charIndex : 0
            let hi = (idx == end.lineIndex) ? end.charIndex : line.characters.count
            guard lo < hi, hi <= line.characters.count else { continue }
            let slice = line.characters[lo..<hi]
            var minX = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude
            for box in slice where box.rect.width > 0 {
                minX = min(minX, box.rect.minX)
                maxX = max(maxX, box.rect.maxX)
            }
            if minX < maxX {
                rects.append(CGRect(x: minX,
                                    y: line.boundingBox.minY,
                                    width: maxX - minX,
                                    height: line.boundingBox.height))
            }
        }
        return rects
    }

    // MARK: - 内部辅助

    private static func clamp(_ pos: OCRTextPosition, in doc: OCRDocument) -> OCRTextPosition {
        let lineIdx = max(0, min(pos.lineIndex, doc.lines.count - 1))
        let charIdx = max(0, min(pos.charIndex, doc.lines[lineIdx].characters.count))
        return OCRTextPosition(lineIndex: lineIdx, charIndex: charIdx)
    }

    private static func horizontalDistance(_ x: CGFloat, to rect: CGRect) -> CGFloat {
        if x < rect.minX { return rect.minX - x }
        if x > rect.maxX { return x - rect.maxX }
        return 0
    }

    private static func verticalDistance(_ y: CGFloat, to rect: CGRect) -> CGFloat {
        if y < rect.minY { return rect.minY - y }
        if y > rect.maxY { return y - rect.maxY }
        return 0
    }
}
