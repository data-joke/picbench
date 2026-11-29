import Foundation
import CoreGraphics
import ImageIO

// MARK: - 批处理规格

public struct BatchSpec: Codable, Equatable {
    public var format: ImageFormat = .jpeg
    public var quality: Double = 0.9
    /// 等比限制长边（nil = 原尺寸）
    public var maxDimension: CGFloat? = nil
    /// 批量水印（nil = 不加）
    public var watermark: WatermarkSpec? = nil
    /// 重命名模板（nil = 保留原名）。占位符 {名称} {序号} {日期}
    public var renameTemplate: String? = nil
    /// 输出目录（nil = <原文件夹>-processed）
    public var outputDirectory: URL? = nil
    /// 保留源文件夹的子目录结构（批量处理时）
    public var preserveSubfolders: Bool = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case format, quality, maxDimension, watermark, renameTemplate, outputDirectory, preserveSubfolders
    }

    /// 逐字段容错：旧 JSON 缺 preserveSubfolders 时回退 false
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = (try? c.decodeIfPresent(ImageFormat.self, forKey: .format)) ?? .jpeg
        quality = (try? c.decodeIfPresent(Double.self, forKey: .quality)) ?? 0.9
        maxDimension = (try? c.decodeIfPresent(CGFloat.self, forKey: .maxDimension)) ?? nil
        watermark = (try? c.decodeIfPresent(WatermarkSpec.self, forKey: .watermark)) ?? nil
        renameTemplate = (try? c.decodeIfPresent(String.self, forKey: .renameTemplate)) ?? nil
        outputDirectory = (try? c.decodeIfPresent(URL.self, forKey: .outputDirectory)) ?? nil
        preserveSubfolders = (try? c.decodeIfPresent(Bool.self, forKey: .preserveSubfolders)) ?? false
    }
}

/// 批量设置预设（可命名、持久化）。
/// Logo 水印包含 Data，体积大且跨设备不可用，保存预设时会主动置空。
public struct BatchPreset: Codable, Equatable, Sendable {
    public var format: ImageFormat = .jpeg
    public var quality: Double = 0.9
    public var maxDimension: CGFloat? = nil
    public var watermark: WatermarkSpec? = nil
    public var renameTemplate: String? = nil
    public var outputDirectory: String? = nil
    /// 保留源文件夹子目录结构
    public var preserveSubfolders: Bool = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case format, quality, maxDimension, watermark, renameTemplate, outputDirectory, preserveSubfolders
    }

    /// 逐字段容错：新增字段不会让旧预设整包失效
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = (try? c.decodeIfPresent(ImageFormat.self, forKey: .format)) ?? .jpeg
        quality = (try? c.decodeIfPresent(Double.self, forKey: .quality)) ?? 0.9
        maxDimension = (try? c.decodeIfPresent(CGFloat.self, forKey: .maxDimension)) ?? nil
        watermark = (try? c.decodeIfPresent(WatermarkSpec.self, forKey: .watermark)) ?? nil
        renameTemplate = (try? c.decodeIfPresent(String.self, forKey: .renameTemplate)) ?? nil
        outputDirectory = (try? c.decodeIfPresent(String.self, forKey: .outputDirectory)) ?? nil
        preserveSubfolders = (try? c.decodeIfPresent(Bool.self, forKey: .preserveSubfolders)) ?? false
    }
}

// MARK: - 结果

public struct BatchResult: Identifiable {
    public let id = UUID()
    public let source: URL
    public let output: URL?
    public let error: String?

    public var success: Bool { error == nil }
}

// MARK: - 执行器

public enum BatchRunner {

    /// 模板解析（纯函数，可单测）。净化路径字符（/ 与 .. 会导致写出目录外）
    public static func outputName(template: String, originalName: String, index: Int, date: Date) -> String {
        let base = (originalName as NSString).deletingPathExtension
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        let raw = template
            .replacingOccurrences(of: "{名称}", with: base)
            .replacingOccurrences(of: "{序号}", with: String(format: "%03d", index))
            .replacingOccurrences(of: "{日期}", with: df.string(from: date))
        let sanitized = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "..", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? base : sanitized
    }

    /// 默认输出目录：<原文件夹>-processed
    public static func defaultOutputDirectory(for sourceDir: URL) -> URL {
        sourceDir.deletingLastPathComponent()
            .appendingPathComponent(sourceDir.lastPathComponent + "-processed", isDirectory: true)
    }

    /// 同步批处理（UI 层用 Task 包裹；每张 autoreleasepool 防止 ImageIO 临时对象跨图累积）。
    /// isCancelled 返回 true 时在当前张完成后停止（此前几百张开跑后无法中断）。
    public static func process(urls: [URL], spec: BatchSpec,
                               sourceRoot: URL? = nil,
                               isCancelled: (() -> Bool)? = nil,
                               progress: ((Int, Int) -> Void)? = nil) -> [BatchResult] {
        var results: [BatchResult] = []
        let now = Date()
        for (i, url) in urls.enumerated() {
            if isCancelled?() == true { break }
            progress?(i, urls.count)
            let r = autoreleasepool {
                processOne(url: url, index: i + 1, spec: spec, date: now, sourceRoot: sourceRoot)
            }
            results.append(r)
        }
        progress?(urls.count, urls.count)
        return results
    }

    /// 带 EXIF 方向变换的解码（批量处理与批量 PDF 共用）。
    /// 与查看器一致：超过 36MP / 8192px 的图降采样，避免批量大图把内存打爆。
    public static func loadOrientedImage(url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageLoadError.decodeFailed(url)
        }
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let pixelW = CGFloat((props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue ?? 0)
        let pixelH = CGFloat((props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue ?? 0)
        let orientation = (props[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
        // 读不到尺寸时传 nil：解码函数改用安全上限
        let pixelSize = (pixelW > 0 && pixelH > 0) ? CGSize(width: pixelW, height: pixelH) : nil
        guard let decoded = ImageLoader.decodeOriented(source: source, pixelSize: pixelSize,
                                                       orientation: orientation) else {
            throw ImageLoadError.decodeFailed(url)
        }
        return decoded.image
    }

    /// 输出文件名去重：绝不覆盖已有文件；极端冲突时加 UUID 后缀。
    public static func uniqueOutputURL(in dir: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent("\(baseName).\(ext)")
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        var suffix = 1
        while suffix <= 9999 {
            candidate = dir.appendingPathComponent("\(baseName)-\(suffix).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            suffix += 1
        }
        return dir.appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(8)).\(ext)")
    }

    /// 计算某个源文件在输出根目录下的目标目录（保留子目录时）
    public static func outputDirectory(for url: URL, root: URL?, base: URL) -> URL {
        guard let root else { return base }
        let srcDir = url.deletingLastPathComponent().standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        guard srcDir == rootPath || srcDir.hasPrefix(rootPath + "/") else { return base }
        let rel = String(srcDir.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !rel.isEmpty else { return base }
        // 净化路径段，防止 ".." 逃出输出目录
        let safe = rel.split(separator: "/").map { segment -> String in
            let s = String(segment)
            return s == "." || s == ".." ? "-" : s
        }.joined(separator: "/")
        return base.appendingPathComponent(safe, isDirectory: true)
    }

    static func processOne(url: URL, index: Int, spec: BatchSpec, date: Date,
                           sourceRoot: URL? = nil) -> BatchResult {
        do {
            // 带方向变换解码（竖拍照片 EXIF Orientation；此前裸解码导致批量输出横躺）
            var image = try loadOrientedImage(url: url)
            // 水印（文字或 Logo 均可；此前只认文字，Logo 批量被静默跳过）
            if let wm = spec.watermark,
               wm.usesLogo || !wm.text.trimmingCharacters(in: .whitespaces).isEmpty {
                image = WatermarkRenderer.flattened(base: image, spec: wm)
            }
            // 输出目录（可选保留子目录结构）
            let baseDir = spec.outputDirectory
                ?? defaultOutputDirectory(for: sourceRoot ?? url.deletingLastPathComponent())
            let outDir = spec.preserveSubfolders
                ? outputDirectory(for: url, root: sourceRoot, base: baseDir)
                : baseDir
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            // 文件名
            let ext = spec.format.typicalExtension
            let name: String
            if let template = spec.renameTemplate, !template.isEmpty {
                name = outputName(template: template, originalName: url.lastPathComponent, index: index, date: date)
            } else {
                name = (url.lastPathComponent as NSString).deletingPathExtension
            }
            let outURL = uniqueOutputURL(in: outDir, baseName: name, ext: ext)
            try ImageExporter.export(image, to: outURL,
                                     options: ExportOptions(format: .image(spec.format),
                                                            quality: spec.quality,
                                                            maxDimension: spec.maxDimension))
            return BatchResult(source: url, output: outURL, error: nil)
        } catch {
            return BatchResult(source: url, output: nil, error: error.localizedDescription)
        }
    }
}
