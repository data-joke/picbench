import Foundation
import PicCore

/// 标注会话的 UI 包装：主窗口、贴图窗、截图遮罩共用同一套状态机。
/// 宿主通过 `onChange` 把状态镜像到自己的 @Published 字段（保持现有视图订阅关系）；
/// 会话自身没有任何观察者，所以这里不发 Combine 信号。
@MainActor
final class AnnotationSession {

    private let engine = AnnotationEngine()

    private(set) var annotations: [Annotation] = []
    private(set) var selectedIDs: Set<UUID> = []
    private(set) var canUndo = false
    private(set) var canRedo = false

    /// 每次状态变化后回调（宿主用于同步旧字段 / 刷新画布）
    var onChange: (() -> Void)?

    var primarySelection: UUID? { engine.primarySelection }
    var badgeStart: Int {
        get { engine.badgeStart }
        set { engine.badgeStart = newValue; sync() }
    }

    // MARK: 增删改

    @discardableResult
    func commit(_ element: Annotation) -> Annotation {
        let e = engine.commit(element)
        sync()
        return e
    }

    func modify(id: UUID, _ transform: (inout Annotation) -> Void) {
        engine.modify(id: id, transform)
        sync()
    }

    func preview(id: UUID, _ transform: (inout Annotation) -> Void) {
        engine.preview(id: id, transform)
        sync()
    }

    func delete(id: UUID) {
        engine.delete(id: id)
        sync()
    }

    func deleteSelected() {
        engine.deleteSelected()
        sync()
    }

    func apply(_ op: AnnotationOp) {
        engine.apply(op)
        sync()
    }

    func modifySelected(_ transform: (inout Annotation) -> Void) {
        engine.modifySelected(transform)
        sync()
    }

    func previewSelected(_ transform: (inout Annotation) -> Void) {
        engine.previewSelected(transform)
        sync()
    }

    func commitPreviewed(_ origins: [UUID: Annotation]) {
        engine.commitPreviewed(origins)
        sync()
    }

    func commitBatch(_ elements: [Annotation]) {
        engine.commitBatch(elements)
        sync()
    }

    // MARK: 选择

    func select(_ id: UUID?, additive: Bool) {
        engine.select(id, additive: additive)
        sync()
    }

    func selectAll() {
        engine.selectAll()
        sync()
    }

    // MARK: 层级

    func bringToFront(id: UUID) { engine.bringToFront(id: id); sync() }
    func sendToBack(id: UUID) { engine.sendToBack(id: id); sync() }
    func moveForward(id: UUID) { engine.moveForward(id: id); sync() }
    func moveBackward(id: UUID) { engine.moveBackward(id: id); sync() }

    // MARK: 撤销/重做

    func undo() { engine.undo(); sync() }
    func redo() { engine.redo(); sync() }

    // MARK: 整体替换（切图/几何变换/恢复草稿）

    func replaceAll(_ elements: [Annotation]) {
        engine.replaceAll(elements)
        sync()
    }

    func nextBadgeNumber() -> Int { engine.nextBadgeNumber() }

    // MARK: 私有

    private func sync() {
        annotations = engine.annotations
        selectedIDs = engine.selectedIDs
        canUndo = engine.canUndo
        canRedo = engine.canRedo
        onChange?()
    }
}
