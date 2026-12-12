import AppKit

/// 菜单快捷键（⌘C/⌘V/⌘A）优先落到当前 key window 的标注画布。
/// 原因：NSMenu 的 key equivalent 先于 NSView.keyDown 处理，若不路由，
/// 标注模式下 ⌘C 会被「复制图像」抢占，对象复制/粘贴永远不触发。
@MainActor
enum AnnotationCommandRouter {

    static func copy() -> Bool {
        if overlay(.copy) { return true }
        // 划选文字 OCR 优先于标注画布（否则 AnnotationCanvasNSView.copyForMenu 会抢先复制图像）
        if let ocr = activeOCRView(), ocr.copyForMenu() { return true }
        guard let canvas = activeCanvas() else { return false }
        return canvas.copyForMenu()
    }

    static func paste() -> Bool {
        if overlay(.paste) { return true }
        guard let canvas = activeCanvas() else { return false }
        if canvas.pasteAnnotationSelection() { return true }
        // 贴图窗不支持粘贴图像；吞掉命令，避免误操作主窗口文档
        return NSApp.keyWindow is PinPanel
    }

    static func selectAll() -> Bool {
        if overlay(.selectAll) { return true }
        if let ocr = activeOCRView(), ocr.selectAllForMenu() { return true }
        guard let canvas = activeCanvas() else { return false }
        if canvas.selectAllAnnotationsForMenu() { return true }
        return NSApp.keyWindow is PinPanel
    }

    static func undo() -> Bool {
        if overlay(.undo) { return true }
        guard let canvas = activeCanvas() else { return false }
        if canvas.undoAnnotationForMenu() { return true }
        return NSApp.keyWindow is PinPanel
    }

    static func redo() -> Bool {
        if overlay(.redo) { return true }
        guard let canvas = activeCanvas() else { return false }
        if canvas.redoAnnotationForMenu() { return true }
        return NSApp.keyWindow is PinPanel
    }

    /// 遮罩激活时 ⌘S = 保存截图（否则「存储副本」面板会开在遮罩后面）
    static func save() -> Bool {
        overlay(.save)
    }

    /// 遮罩是否正在显示（打开文件类命令在遮罩激活时不响应：面板会开在遮罩后面）
    static var captureOverlayIsActive: Bool {
        CaptureOverlayController.shared.isActive
    }

    /// 截图遮罩是 key window 时，菜单快捷键只作用于遮罩——否则 ⌘C/⌘V/⌘Z 会落到
    /// 主窗口文档上（遮罩没有「视口」，路由找不到画布就直接放行了）。
    /// 文字输入框持焦时交还文本编辑（⌘C/⌘V 复制/粘贴文字）。
    private static func overlay(_ command: CaptureOverlayController.MenuCommand) -> Bool {
        guard CaptureOverlayController.shared.isActive else { return false }
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }
        return CaptureOverlayController.shared.handleMenu(command)
    }

    private static func activeOCRView() -> OCRSelectionNSView? {
        guard let window = NSApp.keyWindow else { return nil }
        if window.firstResponder is NSTextView { return nil }
        return findOCRView(in: window.contentView)
    }

    private static func findOCRView(in view: NSView?) -> OCRSelectionNSView? {
        guard let view else { return nil }
        if let ocr = view as? OCRSelectionNSView { return ocr }
        for sub in view.subviews {
            if let found = findOCRView(in: sub) { return found }
        }
        return nil
    }

    private static func activeCanvas() -> AnnotationCanvasNSView? {
        guard let window = NSApp.keyWindow else { return nil }
        // 文本编辑优先：OCR/水印/文字标注输入框
        if window.firstResponder is NSTextView { return nil }
        return findCanvas(in: window.contentView)
    }

    private static func findCanvas(in view: NSView?) -> AnnotationCanvasNSView? {
        guard let view else { return nil }
        if let canvas = view as? AnnotationCanvasNSView { return canvas }
        for sub in view.subviews {
            if let found = findCanvas(in: sub) { return found }
        }
        return nil
    }
}
