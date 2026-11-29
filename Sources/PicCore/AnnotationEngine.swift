import Foundation
import CoreGraphics

/// 标注会话的纯逻辑状态机（不依赖 AppKit / Combine），供主窗口与贴图窗共用。
/// UI 层（PicBench.AnnotationSession）负责把变更转发到 @Published。
public final class AnnotationEngine {

    // MARK: 状态

    public private(set) var annotations: [Annotation] = []
    public private(set) var selectedIDs: Set<UUID> = []
    /// 属性条读数的基准元素：按 annotations 顺序取第一个仍存在的选中项
    public var primarySelection: UUID? {
        annotations.first { selectedIDs.contains($0.id) }?.id
    }

    public private(set) var canUndo: Bool = false
    public private(set) var canRedo: Bool = false

    /// 序号起始值（默认 1）；修改后会按现有元素重新同步计数器
    public var badgeStart: Int = 1 {
        didSet {
            if badgeStart < 0 { badgeStart = 0 }
            resyncBadgeCounter()
        }
    }

    private var history = AnnotationHistory()
    private var badgeCounter = 0

    public init() {}

    // MARK: 查询

    public func annotation(id: UUID) -> Annotation? {
        annotations.first { $0.id == id }
    }

    // MARK: 选择

    public func select(_ id: UUID?, additive: Bool) {
        guard let id, annotations.contains(where: { $0.id == id }) else {
            if !additive { selectedIDs.removeAll() }
            return
        }
        if additive {
            if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
        } else {
            selectedIDs = [id]
        }
    }

    public func selectAll() {
        selectedIDs = Set(annotations.map(\.id))
    }

    public func pruneSelection() {
        let existing = Set(annotations.map(\.id))
        selectedIDs.formIntersection(existing)
    }

    // MARK: 增删改

    /// 提交新元素（调用方负责先做模型构造）。badge 自动递增编号。
    @discardableResult
    public func commit(_ element: Annotation) -> Annotation {
        var e = element
        if e.kind == .badge {
            badgeCounter += 1
            // 画布通常会先调用 nextBadgeNumber() 填好文本；仅在为空时兜底
            if e.text?.isEmpty ?? true {
                e.text = String(badgeStart + badgeCounter - 1)
            }
        }
        push(.add(e))
        annotations.append(e)
        selectedIDs = [e.id]
        return e
    }

    /// 修改元素属性；before/after 相同则不产生撤销记录
    public func modify(id: UUID, _ transform: (inout Annotation) -> Void) {
        guard let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        let before = annotations[i]
        var after = before
        transform(&after)
        guard after != before else { return }
        push(.modify(id: id, before: before, after: after))
        annotations[i] = after
    }

    /// 拖拽中的实时预览：不入撤销栈
    public func preview(id: UUID, _ transform: (inout Annotation) -> Void) {
        guard let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        transform(&annotations[i])
    }

    public func delete(id: UUID) {
        guard let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        push(.remove(index: i, element: annotations[i]))
        annotations.remove(at: i)
        selectedIDs.remove(id)
        resyncBadgeCounter()
    }

    /// 外部构造好的操作（如画布拖拽结束后的 modify）入栈并应用
    public func apply(_ op: AnnotationOp) {
        push(op)
        AnnotationOps.applyRedo(op, to: &annotations)
        pruneSelection()
        resyncBadgeCounter()
        refreshFlags()
    }

    public func deleteSelected() {
        let ids = selectedIDs
        guard !ids.isEmpty else { return }
        // 从后往前删，保证 remove(index:) 的索引仍然有效；整组一条撤销记录
        let indices = annotations.enumerated()
            .filter { ids.contains($0.element.id) }
            .map(\.offset)
            .sorted(by: >)
        let ops = indices.map { AnnotationOp.remove(index: $0, element: annotations[$0]) }
        guard !ops.isEmpty else { return }
        push(.batch(ops))
        for i in indices { annotations.remove(at: i) }
        selectedIDs.removeAll()
        resyncBadgeCounter()
    }

    /// 多选批量修改（样式/移动），整组一条撤销记录
    public func modifySelected(_ transform: (inout Annotation) -> Void) {
        var ops: [AnnotationOp] = []
        for i in annotations.indices where selectedIDs.contains(annotations[i].id) {
            let before = annotations[i]
            var after = before
            transform(&after)
            guard after != before else { continue }
            annotations[i] = after
            ops.append(.modify(id: before.id, before: before, after: after))
        }
        if !ops.isEmpty { push(.batch(ops)) }
    }

    /// 非撤销式多选预览（滑杆/组拖动过程）
    public func previewSelected(_ transform: (inout Annotation) -> Void) {
        for i in annotations.indices where selectedIDs.contains(annotations[i].id) {
            transform(&annotations[i])
        }
    }

    /// 预览结束后一次性提交多选修改（不重复应用到元素）
    public func commitPreviewed(_ origins: [UUID: Annotation]) {
        let ops = origins.compactMap { id, before -> AnnotationOp? in
            guard let after = annotation(id: id), after != before else { return nil }
            return .modify(id: id, before: before, after: after)
        }
        guard !ops.isEmpty else { return }
        push(.batch(ops))
    }

    /// 批量提交新元素（复制/粘贴），整组一条撤销记录。
    /// 粘贴的序号元素重新编号，避免与原图编号重复。
    public func commitBatch(_ elements: [Annotation]) {
        guard !elements.isEmpty else { return }
        var prepared = elements
        for i in prepared.indices where prepared[i].kind == .badge {
            badgeCounter += 1
            prepared[i].text = String(badgeStart + badgeCounter - 1)
        }
        let ops = prepared.map { AnnotationOp.add($0) }
        push(.batch(ops))
        annotations.append(contentsOf: prepared)
        selectedIDs = Set(prepared.map(\.id))
        resyncBadgeCounter()
    }

    public func replaceAll(_ elements: [Annotation]) {
        annotations = elements
        history.removeAll()
        selectedIDs.removeAll()
        badgeCounter = 0
        resyncBadgeCounter()
        refreshFlags()
    }

    // MARK: 层级

    public func bringToFront(id: UUID) { reorder(id: id, to: annotations.count - 1) }
    public func sendToBack(id: UUID) { reorder(id: id, to: 0) }

    public func moveForward(id: UUID) {
        guard let from = annotations.firstIndex(where: { $0.id == id }) else { return }
        reorder(id: id, to: from + 1)
    }

    public func moveBackward(id: UUID) {
        guard let from = annotations.firstIndex(where: { $0.id == id }) else { return }
        reorder(id: id, to: from - 1)
    }

    public func reorder(id: UUID, to target: Int) {
        guard let from = annotations.firstIndex(where: { $0.id == id }), !annotations.isEmpty else { return }
        let to = min(max(target, 0), annotations.count - 1)
        guard to != from else { return }
        let op = AnnotationOp.reorder(id: id, from: from, to: to)
        push(op)
        AnnotationOps.applyRedo(op, to: &annotations)
    }

    // MARK: 撤销/重做

    public func undo() {
        guard let op = history.popUndo() else { return }
        AnnotationOps.applyUndo(op, to: &annotations)
        pruneSelection()
        resyncBadgeCounter()
        refreshFlags()
    }

    public func redo() {
        guard let op = history.popRedo() else { return }
        AnnotationOps.applyRedo(op, to: &annotations)
        pruneSelection()
        resyncBadgeCounter()
        refreshFlags()
    }

    public func nextBadgeNumber() -> Int { badgeStart + badgeCounter }

    // MARK: 私有

    private func push(_ op: AnnotationOp) {
        history.push(op)
        refreshFlags()
    }

    private func refreshFlags() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    private func resyncBadgeCounter() {
        let numbers = annotations.compactMap { e -> Int? in
            guard e.kind == .badge, let text = e.text else { return nil }
            return Int(text)
        }
        badgeCounter = max(0, (numbers.max() ?? (badgeStart - 1)) - badgeStart + 1)
    }
}
