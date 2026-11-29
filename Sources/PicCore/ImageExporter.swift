import Foundation
import CoreGraphics
import ImageIO

// MARK: - 导出选项

public struct ExportOptions {
    public var format: ExportFormat = .image(.png)
    /// 有损质量 0~1（JPEG/WebP/HEIC）
    public var quality: Double = 0.9
    /// 导出前等比限制长边（nil = 原尺寸）
    public var maxDimension: CGFloat? = nil
    /// 导出前居中裁剪到该宽高比（nil = 不裁）
    public var aspectRatio: CGFloat? = nil
    /// PDF 页面形式（仅 .pdf 生效）
    public var pdfPage: PDFPageMode = .imageSize
    /// 导出时临时合成的水印（不写入文档）
    public var watermark: WatermarkSpec? = nil
    /// 无编辑/无标注且格式一致时直接复制原文件
    public var copyOriginal: Bool = false

    public init(format: ExportFormat = .image(.png), quality: Double = 0.9,
                maxDimension: CGFloat? = nil, aspectRatio: CGFloat? = nil,
                pdfPage: PDFPageMode = .imageSize,
                watermark: WatermarkSpec? = nil, copyOriginal: Bool = false) {
        self.format = format
        self.quality = quality
        self.maxDimension = maxDimension
        self.aspectRatio = aspectRatio
        self.pdfPage = pdfPage
        self.watermark = watermark
        self.copyOriginal = copyOriginal
    }

    /// 兼容旧调用点（ImageFormat 直接传入）
    public init(format: ImageFormat, quality: Double = 0.9,
                maxDimension: CGFloat? = nil, aspectRatio: CGFloat? = nil) {
        self.init(format: .image(format), quality: quality,
                  maxDimension: maxDimension, aspectRatio: aspectRatio)
    }
}

// MARK: - 导出器

public enum ImageExporter {

    public enum ExportError: Error, LocalizedError {
        case unsupportedFormat(ImageFormat)
        case writeFailed(URL)

        public var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let format):
                return "系统不支持编码该格式：\(format.displayName)"
            case .writeFailed(let url):
                return "写入失败：\(url.lastPathComponent)"
            }
        }
    }

    /// 查询系统可用的编码类型标识（CGImageDestination 支持列表，随 macOS 版本变化）
    public static func availableTypeIdentifiers() -> [String] {
        (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
    }

    /// 找到格式对应的可编码 UTI（找不到返回 nil）
    public static func writableTypeIdentifier(for format: ImageFormat) -> String? {
        let available = Set(availableTypeIdentifiers())
        if available.contains(format.uti) { return format.uti }
        // 兜底：按大小写/别名模糊匹配（如 webp 的动态 UTI）
        let lower = format.uti.lowercased()
        return available.first { $0.lowercased() == lower }
            ?? available.first { $0.lowercased().contains(format.typicalExtension) }
    }

    public static func canExport(_ format: ImageFormat) -> Bool {
        writableTypeIdentifier(for: format) != nil
    }

    public static func canExport(_ format: ExportFormat) -> Bool {
        switch format {
        case .image(let imageFormat): return canExport(imageFormat)
        case .pdf: return true
        }
    }

    /// 导出（含可选比例裁剪与等比缩放）。图片应已完成旋转/翻转/裁剪等像素变换。
    public static func export(_ image: CGImage, to url: URL, options: ExportOptions) throws {
        switch options.format {
        case .pdf:
            try PDFExporter.export(image, to: url, options: options)
        case .image(let format):
            try exportImage(image, to: url, options: options, format: format)
        }
    }

    /// 导出前的统一几何处理：比例裁剪 → 长边缩放（图片/PDF 共用，保证输出尺寸一致）
    public static func preparedImage(_ image: CGImage, options: ExportOptions) -> CGImage {
        var out = image
        if let ratio = options.aspectRatio {
            out = ImageOps.cropToAspect(out, ratio: ratio)
        }
        if let maxDim = options.maxDimension {
            out = ImageOps.resize(out, maxDimension: maxDim)
        }
        return out
    }

    /// 最终导出图：几何处理 + 可选水印（不写入文档）
    public static func outputImage(_ image: CGImage, options: ExportOptions) -> CGImage {
        let out = preparedImage(image, options: options)
        guard let watermark = options.watermark else { return out }
        return WatermarkRenderer.flattened(base: out, spec: watermark)
    }

    /// 原子写入：同目录临时文件 → replace/move。
    /// Finalize 失败（磁盘满/权限）不会留下半截文件或截断用户已有的同名文件。
    public static func atomicWrite(to url: URL, fileExtension ext: String,
                                   _ write: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".pw-export-\(UUID().uuidString.prefix(8)).\(ext)")
        defer { try? fm.removeItem(at: tmp) }   // 成功后 tmp 已不存在，失败则清掉半截文件

        try write(tmp)

        if fm.fileExists(atPath: url.path) {
            do {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } catch {
                throw ExportError.writeFailed(url)
            }
        } else {
            do {
                try fm.moveItem(at: tmp, to: url)
            } catch {
                throw ExportError.writeFailed(url)
            }
        }
    }

    // MARK: - 图片编码

    private static func exportImage(_ image: CGImage, to url: URL,
                                    options: ExportOptions, format: ImageFormat) throws {
        guard let typeID = writableTypeIdentifier(for: format) else {
            throw ExportError.unsupportedFormat(format)
        }
        let out = outputImage(image, options: options)
        try atomicWrite(to: url, fileExtension: format.typicalExtension) { tmp in
            guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, typeID as CFString, 1, nil) else {
                throw ExportError.writeFailed(url)
            }
            var props: [CFString: Any] = [:]
            switch format {
            case .jpeg, .webp, .heic:
                props[kCGImageDestinationLossyCompressionQuality] = options.quality
            default:
                break
            }
            CGImageDestinationAddImage(dest, out, props as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                throw ExportError.writeFailed(url)
            }
        }
    }

    /// 原子复制：源与目标是同一文件时直接返回（绝不做"先删目标再复制"）。
    /// 其他情况复制到同目录临时文件，再 replace/move，避免失败时损坏目标。
    public static func atomicCopy(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let src = source.standardizedFileURL
        let dst = destination.standardizedFileURL
        if src == dst { return }

        let dir = dst.deletingLastPathComponent()
        let ext = src.pathExtension.isEmpty ? "dat" : src.pathExtension
        let tmp = dir.appendingPathComponent(".pw-copy-\(UUID().uuidString.prefix(8)).\(ext)")
        defer { try? fm.removeItem(at: tmp) }

        do {
            if fm.fileExists(atPath: tmp.path) { try fm.removeItem(at: tmp) }
            try fm.copyItem(at: src, to: tmp)
            if fm.fileExists(atPath: dst.path) {
                _ = try fm.replaceItemAt(dst, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: dst)
            }
        } catch {
            throw ExportError.writeFailed(destination)
        }
    }

    /// 建议的导出文件名（替换扩展名）
    public static func suggestedFileName(original: String?, format: ExportFormat) -> String {
        let base = (original as NSString?)?.deletingPathExtension ?? "未命名"
        return "\(base).\(format.typicalExtension)"
    }

    public static func suggestedFileName(original: String?, format: ImageFormat) -> String {
        suggestedFileName(original: original, format: ExportFormat.image(format))
    }
}
