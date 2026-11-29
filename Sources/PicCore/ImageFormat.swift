import Foundation

/// 支持的图片格式（浏览/解码范围）
public enum ImageFormat: String, CaseIterable, Codable, Sendable {
    case jpeg = "JPEG"
    case png = "PNG"
    case gif = "GIF"
    case webp = "WebP"
    case heic = "HEIC"
    case avif = "AVIF"
    case tiff = "TIFF"
    case bmp = "BMP"
    case svg = "SVG"
    case unknown = "?"

    public var fileExtensions: [String] {
        switch self {
        case .jpeg: return ["jpg", "jpeg", "jpe"]
        case .png: return ["png", "apng"]
        case .gif: return ["gif"]
        case .webp: return ["webp"]
        case .heic: return ["heic", "heif", "hif"]
        case .avif: return ["avif"]
        case .tiff: return ["tif", "tiff"]
        case .bmp: return ["bmp"]
        case .svg: return ["svg"]
        case .unknown: return []
        }
    }

    /// 系统 UTI 标识（供 Info.plist 文件关联与 CGImageSource 使用）
    public var uti: String {
        switch self {
        case .jpeg: return "public.jpeg"
        case .png: return "public.png"
        case .gif: return "com.compuserve.gif"
        case .webp: return "org.webmproject.webp"
        case .heic: return "public.heic"
        case .avif: return "public.avif"
        case .tiff: return "public.tiff"
        case .bmp: return "com.microsoft.bmp"
        case .svg: return "public.svg-image"
        case .unknown: return "public.image"
        }
    }

    public var mayBeAnimated: Bool { self == .gif || self == .png || self == .webp }

    public var displayName: String { rawValue }

    public static func fromExtension(_ ext: String) -> ImageFormat {
        let e = ext.lowercased()
        return allCases.first { $0.fileExtensions.contains(e) } ?? .unknown
    }

    public static func fromURL(_ url: URL) -> ImageFormat {
        fromExtension(url.pathExtension)
    }

    public static let supportedExtensions: Set<String> = Set(allCases.flatMap(\.fileExtensions))

    public static func isSupported(url: URL) -> Bool {
        fromURL(url) != .unknown
    }

    /// 导出可用格式（可编码）
    public static let exportFormats: [ImageFormat] = [.png, .jpeg, .webp, .heic, .tiff]

    public var typicalExtension: String { fileExtensions.first ?? "img" }
}
