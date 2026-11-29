import Foundation
import CoreGraphics

// MARK: - 截图选区几何（AppKit 全局坐标 ⇄ display 抓图坐标，纯函数可单测）

public enum CaptureGeometry {

    /// AppKit 全局选区（y-up，屏幕左下原点）→ 抓图 sourceRect（y-down，display 左上原点，点单位）。
    /// SCStreamConfiguration.sourceRect / CGDisplayStream 均为 display 本地 y-down 语义。
    public static func sourceRect(for selection: CGRect, onScreen screenFrame: CGRect) -> CGRect {
        let local = CGRect(x: selection.minX - screenFrame.minX,
                           y: screenFrame.maxY - selection.maxY,
                           width: selection.width,
                           height: selection.height)
        return local.intersection(CGRect(origin: .zero, size: screenFrame.size))
    }

    /// 选区所在屏（包含选区中心的 NSScreen frame；跨屏时归属主屏）
    public static func screenFrame(for selection: CGRect, screens: [CGRect]) -> CGRect {
        let center = CGPoint(x: selection.midX, y: selection.midY)
        for f in screens where f.contains(center) {
            return f
        }
        return screens.first ?? .zero
    }

    /// 选区规范化（拖拽可产生负宽高；小于最小尺寸视为无效返回 .zero）
    public static func normalize(_ r: CGRect, minSize: CGFloat = 8) -> CGRect {
        let rect = r.standardized
        if rect.width < minSize || rect.height < minSize { return .zero }
        return rect
    }

    /// 把点钳制到屏幕内（拖拽时防止选区跨屏）
    public static func clamp(_ point: CGPoint, to screen: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, screen.minX), screen.maxX),
                y: min(max(point.y, screen.minY), screen.maxY))
    }

    /// 把矩形钳制到屏幕内：尺寸不超过屏幕，原点回拉
    public static func clamp(_ rect: CGRect, to screen: CGRect) -> CGRect {
        let r = rect.standardized
        let w = min(r.width, screen.width)
        let h = min(r.height, screen.height)
        let x = min(max(r.minX, screen.minX), screen.maxX - w)
        let y = min(max(r.minY, screen.minY), screen.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// 包含该点的屏幕（找不到返回 nil）
    public static func screen(containing point: CGPoint, screens: [CGRect]) -> CGRect? {
        screens.first { $0.contains(point) }
    }

    /// 物理像素尺寸（点 × 缩放，抓图 destination 用）
    public static func pixelSize(pointSize: CGSize, backingScale: CGFloat) -> CGSize {
        CGSize(width: max(1, (pointSize.width * backingScale).rounded()),
               height: max(1, (pointSize.height * backingScale).rounded()))
    }

    // MARK: - 遮罩内标注几何（定格帧 = 整屏位图；选区/工具条坐标均为屏内 y-up 点）

    /// 定格帧的「像素 / 点」缩放。一律按 位图宽 ÷ 屏幕宽 推导，不用 backingScaleFactor：
    /// 「看起来像 2560×1440」的 4K 屏以 .best 抓到的是 3840×2160（1.5x）。
    public static func frozenScale(frozenSize: CGSize, screenSize: CGSize) -> CGFloat {
        guard screenSize.width > 0, frozenSize.width > 0 else { return 1 }
        return frozenSize.width / screenSize.width
    }

    /// 屏内选区（y-up 点）→ 定格帧像素矩形（display 左上原点、y-down）；四舍五入并钳制在帧内。
    public static func pixelRect(forSelection sel: CGRect, screenSize: CGSize, scale: CGFloat) -> CGRect {
        let src = CGRect(x: sel.minX, y: screenSize.height - sel.maxY,
                         width: sel.width, height: sel.height)
        let frame = CGRect(x: 0, y: 0,
                           width: screenSize.width * scale, height: screenSize.height * scale)
        let scaled = CGRect(x: (src.minX * scale).rounded(),
                            y: (src.minY * scale).rounded(),
                            width: (src.width * scale).rounded(),
                            height: (src.height * scale).rounded())
        let clamped = scaled.intersection(frame)
        return clamped.isNull ? .zero : clamped
    }

    /// 画布视图状态（画布 frame 与选区重合）。
    /// 画布的 scale 语义是「点 / 像素」，所以是 1/scale；offset 是选区左上角（点）取负。
    public static func canvasViewState(forSelection sel: CGRect, screenSize: CGSize,
                                       scale: CGFloat) -> ViewState {
        let topLeft = CGPoint(x: sel.minX, y: screenSize.height - sel.maxY)
        return ViewState(scale: 1 / scale, offset: CGPoint(x: -topLeft.x, y: -topLeft.y))
    }

    /// 工具条落点：选区下方（QQ / 企微习惯）→ 上方 → 选区内贴底
    public enum ToolbarPlacement { case below, above, insideBottom }

    /// 工具条位置（屏内 y-up 点）：按 below → above → insideBottom 取第一个放得下的落点，
    /// 相对选区水平居中并钳制在屏内。
    public static func toolbarFrame(selection sel: CGRect, in bounds: CGRect,
                                    toolbarSize: CGSize, gap: CGFloat = 8) -> (rect: CGRect, placement: ToolbarPlacement) {
        let size = CGSize(width: min(toolbarSize.width, max(bounds.width - 8, 1)),
                          height: min(toolbarSize.height, max(bounds.height - 8, 1)))
        let x = min(max(sel.midX - size.width / 2, 4), max(4, bounds.width - size.width - 4))
        if sel.minY - gap - size.height >= 0 {
            return (CGRect(x: x, y: sel.minY - gap - size.height, width: size.width, height: size.height), .below)
        }
        if sel.maxY + gap + size.height <= bounds.height {
            return (CGRect(x: x, y: sel.maxY + gap, width: size.width, height: size.height), .above)
        }
        // 选区几乎占满屏高：贴在选区内底部（QQ 做法）
        let y = min(max(sel.minY + gap, 4), max(4, bounds.height - size.height - 4))
        return (CGRect(x: x, y: y, width: size.width, height: size.height), .insideBottom)
    }

    /// 尺寸标签位置（屏内 y-up）：选区上方；上方被工具条占用或放不下时改放选区内贴顶
    public static func sizeLabelFrame(selection sel: CGRect, in bounds: CGRect, labelSize: CGSize,
                                      toolbarPlacement: ToolbarPlacement, gap: CGFloat = 6) -> CGRect {
        let x = min(max(sel.midX - labelSize.width / 2, 4), max(4, bounds.width - labelSize.width - 4))
        if toolbarPlacement != .above, sel.maxY + gap + labelSize.height <= bounds.height {
            return CGRect(x: x, y: sel.maxY + gap, width: labelSize.width, height: labelSize.height)
        }
        return CGRect(x: x, y: sel.minY + gap, width: labelSize.width, height: labelSize.height)
    }
}
