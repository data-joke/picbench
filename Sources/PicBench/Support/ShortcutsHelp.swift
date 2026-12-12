import AppKit
import PicCore

/// 快捷键说明弹窗。accessory 菜单栏模式下顶部 Help 菜单不可见，状态栏菜单直接调用这里。
enum ShortcutsHelp {
    @MainActor
    static func present() {
        NSApp.activate(ignoringOtherApps: true)
        let captureShortcut = AppModel.shared.snapshot.captureShortcut.displayString
        let text: String
        if L10n.isEnglish {
            text = """
            [Viewing]
            Scroll — zoom at cursor (browser preset: ⌘+scroll)
            Drag — pan (with inertia); double-click — 100% ↔ fit
            ← → / Space / ⇧Space — previous / next
            ↑ ↓ / + - — zoom; 0 — fit; 1 — actual size
            W — long image mode (fit width + scroll; W/Esc to exit)
            R / L — rotate right / left; X / Y — flip H / V
            F — full screen; Esc — exit annotate/crop/long → full screen → clear
            Delete — move to Trash

            [Color Picker]
            Hover — HEX/RGB/coordinates in the info bar
            ⌘+click — copy HEX

            [Editing]
            ⇧⌘K — crop; ⇧⌘R — resize
            ⌘Z / ⇧⌘Z — undo / redo (annotations in annotate mode)
            ⌘C / ⌘V / ⇧⌘C — copy image / paste / copy path

            [Annotate]
            1-9 / 0 / E / C — switch tools (C = callout)
            Shift + drag — square / circle / 45° line
            Shift + click — multi-select; ⌘A — select all
            ⌘C / ⌘V — copy/paste annotations; ⌥drag — duplicate
            Double-click text/badge/callout — edit in place
            ⏎ — done: copy annotated image and exit
            Space — does not page in annotate mode

            [Capture & Output]
            ⇧⌘T — Live Text OCR mode (drag text on image, release to auto-copy; double/triple click word/line; ⌘A all; Esc exit)
            ⌥⌘T — Full-text OCR sheet (auto/Chinese/English)
            ⌃⌘T — Quick screen OCR (drag region on screen, release to auto-copy without opening main window)
            \(captureShortcut) — screenshot (select → annotate in place → ✓ Confirm to copy)
            In the overlay: toolbar / 1-9 0 C E — pick a tool; ⏎ / double-click — confirm & copy to clipboard
            ⌘C / ⌘S — copy / save the screenshot; ⌘Z / ⇧⌘Z — undo / redo; Esc — cancel
            Drag border / handles — move / resize the selection (annotations stay anchored)
            File menu — full screen / repeat last region / delayed capture
            ⌃⌘L — scrolling screenshot
            ⌃⌘P — pin clipboard
            ⌥P — pin to screen (click a pin, then Esc / Delete closes it; right-click also works)
            ⌘S — save a copy; ⇧⌘E — export (PDF); ⇧⌘B — batch
            """
        } else {
            text = """
            【浏览】
            滚轮 —— 缩放（以鼠标位置为中心；浏览器式预设为 ⌘+滚轮）
            左键拖动 —— 平移（松手有惯性）；双击 —— 100% ↔ 适应窗口
            ← → / Space / ⇧Space —— 上一张 / 下一张
            ↑ ↓ / + - —— 缩放；0 —— 适应窗口；1 —— 实际大小
            W —— 长图模式（适应宽度 + 滚轮纵向滚动；再按 W 或 Esc 退出）
            R / L —— 右旋 / 左旋；X / Y —— 水平 / 垂直翻转
            F —— 全屏；Esc —— 退出标注/裁剪/长图 → 退全屏 → 清空
            Delete —— 移到废纸篓

            【取色】
            鼠标悬停 —— 信息条显示 HEX/RGB/坐标
            ⌘+点击 —— 复制该点 HEX 颜色

            【编辑】
            ⇧⌘K —— 裁剪；⇧⌘R —— 调整大小
            ⌘Z / ⇧⌘Z —— 撤销 / 重做（标注模式下作用于标注）
            ⌘C / ⌘V / ⇧⌘C —— 复制图像 / 粘贴 / 复制路径

            【标注模式】
            数字键 1-9 / 0 / E / C —— 切换工具（含气泡标注）
            Shift + 拖拽 —— 正方形/正圆/45° 直线
            Shift + 点击 —— 多选；⌘A —— 全选
            ⌘C / ⌘V —— 复制/粘贴标注对象；⌥拖拽 —— 再制
            双击文字/序号/气泡 —— 就地编辑
            ⏎ —— 完成：复制含标注图像并退出
            空格 —— 标注模式下不翻页（防误触清空标注）

            【采集与输出】
            ⇧⌘T —— 划选图片文字 OCR（左键划选松手自动复制；双击选词 / 三击选行 / ⌘A 全选 / Esc 退出）
            ⌥⌘T —— 全文 OCR 面板（自动/中文/英文）
            ⌃⌘T —— 截屏识别文字（全局框选松手即自动复制，不打开主窗口）
            \(captureShortcut) —— 屏幕截图（框选 → 遮罩内直接标注 → ✓ 确定复制到剪贴板）
            遮罩内：工具条 / 数字键 1-9 0 C E —— 选标注工具；⏎ / 双击 —— 确定并复制到剪贴板
            ⌘C / ⌘S —— 复制 / 保存截图；⌘Z / ⇧⌘Z —— 撤销 / 重做；Esc —— 取消整次截图
            拖边线 / 句柄 —— 移动 / 缩放选区（标注锚定不动）
            文件菜单 —— 全屏截图 / 重复上次截图 / 延时截图
            ⌃⌘L —— 滚动长截图
            ⌃⌘P —— 贴图剪贴板
            ⌥P —— 贴图置顶（浮动小窗；点选贴图后 Esc / Delete 关闭，右键也可关闭）
            ⌘S —— 存储副本（不覆盖原图）；⇧⌘E —— 导出（含 PDF）；⇧⌘B —— 批量处理

            【菜单栏】
            退出 PicBench 只能从右上角状态栏图标菜单执行。
            """
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("快捷键说明")
        alert.informativeText = text
        alert.runModal()
    }
}
