import Foundation
import CoreGraphics
import AppKit
import PicCore

/// 标注画布对宿主的最小依赖。
/// 主窗口 `AppModel`、贴图窗 `PinAnnotationModel`、截图遮罩 `OverlayAnnotationModel` 共用 `AnnotationCanvasNSView`。
/// 增删改 / 选择 / 层级 / 撤销的转发逻辑三个宿主完全相同，统一写在下面的协议扩展里。
@MainActor
protocol AnnotationHost: AnyObject, ObservableObject {
    var annotations: [Annotation] { get set }
    var isAnnotateMode: Bool { get set }
    var selectedAnnotationID: UUID? { get set }
    var selectedAnnotationIDs: Set<UUID> { get }
    var annotationTool: AnnotationKind { get set }
    var annotationStyle: AnnotationStyle { get set }
    var canUndoAnnotation: Bool { get }
    var canRedoAnnotation: Bool { get }
    /// 共享的标注会话（状态机）；宿主把它镜像到自己的 @Published 字段
    var annotationSession: AnnotationSession { get }

    var annotationCanvasView: AnnotationCanvasNSView? { get set }
    var zoomPanView: ZoomPanNSView? { get }
    var status: ViewportStatus { get }
    var composedImage: CGImage? { get }
    var displayGeneration: Int { get }

    func commitAnnotation(_ element: Annotation)
    func modifyAnnotation(id: UUID, _ transform: (inout Annotation) -> Void)
    func previewAnnotation(id: UUID, _ transform: (inout Annotation) -> Void)
    func selectAnnotation(id: UUID, additive: Bool)
    func selectAllAnnotations()
    func modifySelectedAnnotations(_ transform: (inout Annotation) -> Void)
    func previewSelectedAnnotations(_ transform: (inout Annotation) -> Void)
    func commitPreviewedAnnotations(_ origins: [UUID: Annotation])
    func commitBatchAnnotations(_ elements: [Annotation])
    func deleteAnnotation(id: UUID)
    func deleteSelectedAnnotation()
    func pushAnnotationOp(_ op: AnnotationOp)
    func undoAnnotation()
    func redoAnnotation()
    func nextBadgeNumber() -> Int

    /// 宿主各自实现：完成 / Esc / 翻页 / 取色 / 右键菜单
    func finishAnnotationFlow()
    func handleEscape()
    func navigate(_ delta: Int)
    func pickColor(at viewPoint: CGPoint, state: ViewState)
    func buildContextMenu() -> NSMenu

    func bringSelectedToFront()
    func sendSelectedToBack()
    func moveSelectedForward()
    func moveSelectedBackward()
}

// MARK: - 默认实现（转发到共享的 AnnotationSession）

extension AnnotationHost {
    var selectedAnnotationIDs: Set<UUID> { annotationSession.selectedIDs }

    /// 提交新标注（画布绘制完成时调用）
    func commitAnnotation(_ element: Annotation) {
        annotationSession.commit(element)
    }

    /// 修改标注（移动/句柄/样式），入撤销栈
    func modifyAnnotation(id: UUID, _ transform: (inout Annotation) -> Void) {
        annotationSession.modify(id: id, transform)
    }

    /// 非撤销式修改（拖动过程中的实时反馈；mouseUp 时再走 modify 入栈）
    func previewAnnotation(id: UUID, _ transform: (inout Annotation) -> Void) {
        annotationSession.preview(id: id, transform)
    }

    func selectAnnotation(id: UUID, additive: Bool) {
        annotationSession.select(id, additive: additive)
    }

    func selectAllAnnotations() {
        annotationSession.selectAll()
    }

    func modifySelectedAnnotations(_ transform: (inout Annotation) -> Void) {
        annotationSession.modifySelected(transform)
    }

    func previewSelectedAnnotations(_ transform: (inout Annotation) -> Void) {
        annotationSession.previewSelected(transform)
    }

    func commitPreviewedAnnotations(_ origins: [UUID: Annotation]) {
        annotationSession.commitPreviewed(origins)
    }

    func commitBatchAnnotations(_ elements: [Annotation]) {
        annotationSession.commitBatch(elements)
    }

    func deleteAnnotation(id: UUID) {
        annotationSession.delete(id: id)
    }

    func deleteSelectedAnnotation() {
        annotationSession.deleteSelected()
    }

    /// 标注操作统一入口（画布拖拽结束后的 modify 也走这里，保证撤销按钮状态同步）
    func pushAnnotationOp(_ op: AnnotationOp) {
        annotationSession.apply(op)
    }

    func undoAnnotation() {
        annotationSession.undo()
    }

    func redoAnnotation() {
        annotationSession.redo()
    }

    func nextBadgeNumber() -> Int {
        annotationSession.nextBadgeNumber()
    }

    // 层级（数组顺序 = 绘制顺序，越靠后越在上层）

    func bringSelectedToFront() {
        guard let id = selectedAnnotationID else { return }
        annotationSession.bringToFront(id: id)
    }

    func sendSelectedToBack() {
        guard let id = selectedAnnotationID else { return }
        annotationSession.sendToBack(id: id)
    }

    func moveSelectedForward() {
        guard let id = selectedAnnotationID else { return }
        annotationSession.moveForward(id: id)
    }

    func moveSelectedBackward() {
        guard let id = selectedAnnotationID else { return }
        annotationSession.moveBackward(id: id)
    }
}

extension AppModel: AnnotationHost {}
