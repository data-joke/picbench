import Foundation
import CoreGraphics
import CoreImage
import ImageIO

// MARK: - 加载结果

/// 一份已加载的图片文档
public struct ImageDocument {
    public let url: URL?
    public let format: ImageFormat
    /// 当前位图像素尺寸（超大图为降采样后的尺寸；原始尺寸见 originalPixelSize）
    public let pixelSize: CGSize
    /// 原始像素尺寸（含 EXIF 方向换算；未降采样时与 pixelSize 相同）
    public let originalPixelSize: CGSize
    /// 用于显示的位图（超大图时为降采样版本）
    public let image: CGImage
    /// 超大图仅加载了降采样预览
    public let isDownsampled: Bool
    /// 帧数（GIF 等 >1）
    public let frameCount: Int
    public var isAnimated: Bool { frameCount > 1 && format.mayBeAnimated }
    /// CGImageSource 属性字典（含 EXIF 子字典）
    public let properties: [String: Any]
    public let fileSize: Int64?

    public init(url: URL?, format: ImageFormat, pixelSize: CGSize, image: CGImage,
                originalPixelSize: CGSize? = nil,
                isDownsampled: Bool = false, frameCount: Int = 1,
                properties: [String: Any] = [:], fileSize: Int64? = nil) {
        self.url = url
        self.format = format
        self.pixelSize = pixelSize
        self.originalPixelSize = originalPixelSize ?? pixelSize
        self.image = image
        self.isDownsampled = isDownsampled
        self.frameCount = frameCount
        self.properties = properties
        self.fileSize = fileSize
    }
}

// MARK: - 错误

public enum ImageLoadError: Error, LocalizedError {
    case fileMissing(URL)
    case unsupportedFormat(URL)
    case decodeFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .fileMissing(let u): return "文件不存在：\(u.lastPathComponent)"
        case .unsupportedFormat(let u): return "不支持的格式：\(u.pathExtension)"
        case .decodeFailed(let u): return "解码失败：\(u.lastPathComponent)"
        }
    }
}

// MARK: - 加载器

public enum ImageLoader {

    /// 超过该像素数（36MP）的图仅加载降采样预览（8192px 长边），保证大图交互流畅
    public static let downsamplePixelThreshold: Int = 36_000_000
    public static let downsampleMaxPixel: CGFloat = 8192

    /// 解码串行门：快速翻页时避免多个大图同时解码（每张瞬时 100MB+）
    private actor DecodeGate {
        private var busy = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func acquire() async {
            if !busy { busy = true; return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            if waiters.isEmpty {
                busy = false
            } else {
                waiters.removeFirst().resume()
            }
        }
    }
    private static let decodeGate = DecodeGate()

    /// 加载完整文档（异步）。支持 JPG/PNG/GIF/WebP/AVIF/HEIC/BMP/TIFF（ImageIO）与 SVG（QuickLook 栅格化）
    public static func loadDocument(url: URL) async throws -> ImageDocument {
        if Task.isCancelled { throw CancellationError() }
        await Self.decodeGate.acquire()
        // 注意：取消检查必须在 do 之外，否则 release 后 throw 会再进 catch 释放一次
        if Task.isCancelled {
            await Self.decodeGate.release()
            throw CancellationError()
        }
        do {
            let doc = try await loadDocumentUngated(url: url)
            await Self.decodeGate.release()
            return doc
        } catch {
            await Self.decodeGate.release()
            throw error
        }
    }

    private static func loadDocumentUngated(url: URL) async throws -> ImageDocument {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ImageLoadError.fileMissing(url)
        }
        let format = ImageFormat.fromURL(url)
        guard format != .unknown else { throw ImageLoadError.unsupportedFormat(url) }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? nil

        if format == .svg {
            try Task.checkCancellation()
            guard let cg = try? await rasterizeSVG(url: url, maxDimension: 4096) else {
                throw ImageLoadError.decodeFailed(url)
            }
            return ImageDocument(url: url, format: .svg, pixelSize: CGSize(width: cg.width, height: cg.height),
                                 image: cg, frameCount: 1, properties: [:], fileSize: Int64(size ?? 0))
        }

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageLoadError.decodeFailed(url)
        }
        let frameCount = CGImageSourceGetCount(source)
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]

        // 读取真实像素尺寸
        let pixelW = CGFloat((props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue ?? 0)
        let pixelH = CGFloat((props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue ?? 0)
        guard pixelW.isFinite, pixelH.isFinite, pixelW > 0, pixelH > 0, pixelW < 1e6, pixelH < 1e6 else {
            throw ImageLoadError.decodeFailed(url)
        }

        // 原始尺寸（EXIF 方向 5~8 交换宽高）
        let orientation = (props[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        let original = (orientation >= 5 && orientation <= 8)
            ? CGSize(width: pixelH, height: pixelW)
            : CGSize(width: pixelW, height: pixelH)
        try Task.checkCancellation()
        guard let decoded = decodeOriented(source: source,
                                           pixelSize: CGSize(width: pixelW, height: pixelH),
                                           orientation: orientation) else {
            throw ImageLoadError.decodeFailed(url)
        }
        return ImageDocument(url: url, format: format,
                             pixelSize: CGSize(width: decoded.image.width, height: decoded.image.height),
                             image: decoded.image, originalPixelSize: original,
                             isDownsampled: decoded.downsampled, frameCount: frameCount,
                             properties: props, fileSize: Int64(size ?? 0))
    }

    /// 带 EXIF 方向变换的解码（查看器与批量处理共用；此前各写一份，兜底路径的校验已经分叉）。
    /// 优先走「带方向变换的缩略图」路径：
    /// 1) 应用 EXIF Orientation（竖拍照片不再侧放，且 pixelSize 与位图一致）；
    /// 2) 超大图同时降采样，按「长边 8192 + 总像素 36MP」双预算取较小缩放
    ///    （此前只限长边：12000×12000 会加载成 8192²=67MP 反而超阈值）。
    /// 失败再裸解码 + 手动应用方向，兜底路径同样服从预算。
    /// - Parameter pixelSize: 文件头里的像素尺寸；读不到时传 nil，改用安全上限
    public static func decodeOriented(source: CGImageSource, pixelSize: CGSize?,
                                      orientation: UInt32) -> (image: CGImage, downsampled: Bool)? {
        let w = pixelSize?.width ?? 0, h = pixelSize?.height ?? 0
        let longSide = max(w, h)
        let ds = downsampleScale(width: w, height: h)
        // 无法读取尺寸时给一个安全上限，避免异常文件绕过预算
        let maxPixel = longSide > 0 ? longSide * ds.scale : downsampleMaxPixel
        if let thumbnail = createThumbnail(source: source, maxPixel: maxPixel) {
            return (thumbnail, ds.downsampled)
        }
        // 兜底：裸解码不认 EXIF Orientation（竖图会横躺）
        guard let raw = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let oriented = applyingOrientation(raw, orientation: orientation)
        let oversized = max(CGFloat(oriented.width), CGFloat(oriented.height)) > maxPixel
        let budgeted = ds.downsampled || oversized ? ImageOps.resize(oriented, maxDimension: maxPixel) : oriented
        return (budgeted, ds.downsampled)
    }

    /// 按 EXIF Orientation 值应用变换（1=无需；2/4=翻转；3=180°；5~8=翻转+90°）
    static let orientationContext = CIContext(options: [:])
    static func applyingOrientation(_ image: CGImage, orientation: UInt32) -> CGImage {
        guard orientation > 1, orientation <= 8 else { return image }
        let ci = CIImage(cgImage: image).oriented(forExifOrientation: Int32(orientation))
        let cs = ImageOps.colorSpace(of: image)
        return orientationContext.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: cs) ?? image
    }

    /// 超大图降采样缩放（长边 8192 + 总像素 36MP 双预算取较小值；纯函数可单测）
    public static func downsampleScale(width: CGFloat, height: CGFloat) -> (scale: CGFloat, downsampled: Bool) {
        guard width > 0, height > 0 else { return (1, false) }
        let count = width * height
        guard count > CGFloat(downsamplePixelThreshold) else { return (1, false) }
        let scale = min(downsampleMaxPixel / max(width, height),
                        sqrt(CGFloat(downsamplePixelThreshold) / count))
        return (min(scale, 1), true)
    }

    /// 快速预览（同步、可能降采样）：用于缩略图与极快的首屏占位。
    /// - Parameter preferEmbedded: 优先读 EXIF 内嵌缩略图（相机 JPEG 快一个数量级；仅小缩略图场景使用，
    ///   主图加载必须 false——内嵌图可能远小于目标尺寸）
    public static func createThumbnail(source: CGImageSource, maxPixel: CGFloat,
                                       preferEmbedded: Bool = false) -> CGImage? {
        let base: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if preferEmbedded {
            var opts = base
            opts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            if let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) {
                return img
            }
        }
        var opts = base
        opts[kCGImageSourceCreateThumbnailFromImageAlways] = true
        return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
    }

    public static func createThumbnail(url: URL, maxPixel: CGFloat, preferEmbedded: Bool = false) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return createThumbnail(source: source, maxPixel: maxPixel, preferEmbedded: preferEmbedded)
    }

    /// 从位图数据构造文档（剪贴板/拖入的图像数据）
    public static func document(fromImage cg: CGImage, url: URL? = nil, format: ImageFormat = .unknown) -> ImageDocument {
        ImageDocument(url: url, format: format,
                      pixelSize: CGSize(width: cg.width, height: cg.height),
                      image: cg, frameCount: 1)
    }

    /// SVG 栅格化（QuickLook，v0.1 方案；高质量矢量渲染留待后续用 WebKit）
    public static func rasterizeSVG(url: URL, maxDimension: CGFloat) async throws -> CGImage {
        // 能链接 QuickLookThumbnailing 时用它（下方按 canImport 条件编译），否则用文件末尾的回退实现
        try await SVGRasterizer.rasterize(url: url, maxDimension: maxDimension)
    }
}

#if canImport(QuickLookThumbnailing)
import QuickLookThumbnailing

enum SVGRasterizer {
    static func rasterize(url: URL, maxDimension: CGFloat) async throws -> CGImage {
        try await withCheckedThrowingContinuation { cont in
            let request = QLThumbnailGenerator.Request(fileAt: url,
                                                        size: CGSize(width: maxDimension, height: maxDimension),
                                                        scale: 1,
                                                        representationTypes: .all)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, error in
                if let rep {
                    let cg = rep.cgImage
                    cont.resume(returning: cg)
                } else {
                    cont.resume(throwing: error ?? ImageLoadError.decodeFailed(url))
                }
            }
        }
    }
}
#else
enum SVGRasterizer {
    static func rasterize(url: URL, maxDimension: CGFloat) async throws -> CGImage {
        throw ImageLoadError.decodeFailed(url)
    }
}
#endif
