import Foundation
import CoreGraphics

// MARK: - 贴图初始 frame 计算（AppKit 全局坐标，y-up；纯函数可单测）

public enum PinPlacement {

    /// 贴图窗最小可操作尺寸（保证左上角三个按钮放得下）
    public static let minPinSize = CGSize(width: 120, height: 48)
    /// 约束到屏幕时保留的边距
    public static let screenMargin: CGFloat = 16

    /// 截图贴图：原样落在选区上；极小选区按最小可操作尺寸居中扩展。
    public static func captureFrame(region: CGRect) -> CGRect {
        let r = region.standardized
        guard r.width > 0, r.height > 0 else { return .zero }
        guard r.width < minPinSize.width || r.height < minPinSize.height else { return r }
        let w = max(r.width, minPinSize.width)
        let h = max(r.height, minPinSize.height)
        return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }

    /// 主窗口 ⌥P 贴图：把候选 frame 等比缩放到屏幕可见区内。
    /// 优先保持左上角；越界时贴边；最小尺寸兜底。
    public static func constrainedFrame(preferred: CGRect,
                                        visibleScreen: CGRect,
                                        margin: CGFloat = screenMargin) -> CGRect {
        let screen = visibleScreen.insetBy(dx: margin, dy: margin)
        guard screen.width > 0, screen.height > 0,
              preferred.width > 0, preferred.height > 0 else { return preferred }

        var w = max(preferred.width, minPinSize.width)
        var h = max(preferred.height, minPinSize.height)
        // 等比缩放（保持图片比例）
        let scale = min(1, screen.width / w, screen.height / h)
        w *= scale
        h *= scale
        // 屏幕极窄时也不要小于可操作尺寸的上限
        w = max(w, min(minPinSize.width, screen.width))
        h = max(h, min(minPinSize.height, screen.height))

        var x = preferred.minX
        var y = preferred.minY
        if x + w > screen.maxX { x = screen.maxX - w }
        if y + h > screen.maxY { y = screen.maxY - h }
        x = max(screen.minX, min(x, screen.maxX - w))
        y = max(screen.minY, min(y, screen.maxY - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// 回退：主屏右下角级联（原行为，仅在没有可换算位置时使用）。
    public static func cascadeFrame(size: CGSize,
                                    visibleScreen: CGRect,
                                    index: Int,
                                    maxSize: CGSize = CGSize(width: 700, height: 560)) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(1, maxSize.width / size.width, maxSize.height / size.height)
        let w = max(size.width * scale, min(minPinSize.width, visibleScreen.width))
        let h = max(size.height * scale, min(minPinSize.height, visibleScreen.height))
        let offset = CGFloat(max(0, index) % 6) * 28
        return CGRect(x: visibleScreen.maxX - w - 40 + offset,
                      y: visibleScreen.minY + 120 + offset,
                      width: w, height: h)
    }

}
