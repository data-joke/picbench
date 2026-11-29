import Foundation

/// 导出格式（与「可查看格式」ImageFormat 解耦，避免 PDF 混入文件浏览/拖放）
public enum ExportFormat: Hashable, Codable, Sendable {
    case image(ImageFormat)
    case pdf

    public var displayName: String {
        switch self {
        case .image(let format): return format.displayName
        case .pdf: return "PDF 文档"
        }
    }

    public var typicalExtension: String {
        switch self {
        case .image(let format): return format.typicalExtension
        case .pdf: return "pdf"
        }
    }

    public var uti: String {
        switch self {
        case .image(let format): return format.uti
        case .pdf: return "com.adobe.pdf"
        }
    }

    /// 有损格式（显示质量滑杆）
    public var isLossy: Bool {
        switch self {
        case .image(let format):
            return format == .jpeg || format == .webp || format == .heic
        case .pdf:
            return false
        }
    }

    public var imageFormat: ImageFormat? {
        if case .image(let format) = self { return format }
        return nil
    }

    public var isPDF: Bool {
        if case .pdf = self { return true }
        return false
    }

    /// 导出面板可选格式：图片格式 + 动图 GIF（按需）+ PDF
    public static func choices(animated: Bool) -> [ExportFormat] {
        var result = ImageFormat.exportFormats.map(ExportFormat.image)
        if animated { result.append(.image(.gif)) }
        result.append(.pdf)
        return result
    }
}

/// PDF 页面形式
public enum PDFPageMode: String, Codable, Sendable, CaseIterable {
    /// 页面尺寸 = 图片像素（1px = 1pt），无页边距
    case imageSize = "按图片尺寸"
    /// A4 自动横竖，图片等比居中，留白边
    case a4 = "A4 自动横竖"
}
