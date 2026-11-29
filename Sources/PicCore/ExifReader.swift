import Foundation
import CoreGraphics
import ImageIO

// MARK: - 条目模型

public struct ExifEntry: Identifiable, Equatable, Sendable {
    public var id: String { section.rawValue + key }
    public let key: String
    public let value: String
    public let section: ExifSection

    public init(key: String, value: String, section: ExifSection) {
        self.key = key
        self.value = value
        self.section = section
    }
}

public enum ExifSection: String, CaseIterable, Sendable {
    case basic = "基本"
    case exif = "拍摄参数 (EXIF)"
    case file = "文件"
    case tiff = "TIFF"

    public var order: Int {
        switch self {
        case .basic: return 0
        case .exif: return 1
        case .tiff: return 2
        case .file: return 3
        }
    }
}

// MARK: - 读取

public enum ExifReader {

    /// 把 CGImageSource 属性字典拍平为分节条目
    public static func entries(for doc: ImageDocument) -> [ExifEntry] {
        var result: [ExifEntry] = []

        // 基本（超大图同时展示真实原始尺寸）
        if doc.isDownsampled {
            let o = doc.originalPixelSize
            result.append(ExifEntry(key: "尺寸", value: "\(Int(o.width)) × \(Int(o.height)) px（预览 \(Int(doc.pixelSize.width)) × \(Int(doc.pixelSize.height))）", section: .basic))
        } else {
            result.append(ExifEntry(key: "尺寸", value: "\(Int(doc.pixelSize.width)) × \(Int(doc.pixelSize.height)) px", section: .basic))
        }
        if doc.isDownsampled {
            result.append(ExifEntry(key: "显示", value: "超大图预览（长边 ≤ \(Int(ImageLoader.downsampleMaxPixel))px）", section: .basic))
        }
        if doc.isAnimated {
            result.append(ExifEntry(key: "帧数", value: "\(doc.frameCount)", section: .basic))
        }
        if let dpiW = doc.properties[kCGImagePropertyDPIWidth as String] as? NSNumber,
           let dpiH = doc.properties[kCGImagePropertyDPIHeight as String] as? NSNumber {
            result.append(ExifEntry(key: "DPI", value: "\(dpiW) × \(dpiH)", section: .basic))
        }
        if let cs = doc.properties[kCGImagePropertyColorModel as String] as? String {
            result.append(ExifEntry(key: "色彩模型", value: cs, section: .basic))
        }
        if let depth = doc.properties[kCGImagePropertyDepth as String] as? NSNumber {
            result.append(ExifEntry(key: "位深", value: "\(depth) bit", section: .basic))
        }
        if let profileName = doc.properties[kCGImagePropertyProfileName as String] as? String {
            result.append(ExifEntry(key: "色彩描述文件", value: profileName, section: .basic))
        }

        // EXIF 子字典
        if let exif = doc.properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            result.append(contentsOf: mapped(exif, section: .exif, table: exifKeyTable))
        }
        if let tiff = doc.properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            result.append(contentsOf: mapped(tiff, section: .tiff, table: tiffKeyTable))
        }

        // 文件
        if let url = doc.url {
            result.append(ExifEntry(key: "路径", value: url.path, section: .file))
        }
        if let size = doc.fileSize, size > 0 {
            result.append(ExifEntry(key: "大小", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file), section: .file))
        }
        result.append(ExifEntry(key: "格式", value: doc.format.displayName, section: .file))

        return result.sorted { $0.section.order < $1.section.order }
    }

    /// 信息栏一行摘要（相机 · 焦距 · 光圈 · 快门 · ISO）
    public static func summary(for doc: ImageDocument) -> String? {
        guard let exif = doc.properties[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return nil }
        var parts: [String] = []
        if let model = (exif[kCGImagePropertyExifLensModel as String] as? String)
            ?? (doc.properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFModel as String] as? String {
            parts.append(model)
        }
        if let f = exif[kCGImagePropertyExifFocalLength as String] as? NSNumber { parts.append("\(f)mm") }
        if let fn = exif[kCGImagePropertyExifFNumber as String] as? NSNumber { parts.append("f/\(fn)") }
        if let ss = exposureSeconds(exif) { parts.append(ss) }
        if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int], let first = iso.first { parts.append("ISO \(first)") }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    public static func exposureSeconds(_ exif: [String: Any]) -> String? {
        guard let t = exif[kCGImagePropertyExifExposureTime as String] as? NSNumber else { return nil }
        let v = t.doubleValue
        // ExposureTime=0/NaN 会导致 Int(inf) 崩溃（实测），先防御
        guard v.isFinite, v > 0 else { return nil }
        if v >= 1 { return "\(v)s" }
        let denom = (1 / v).rounded()
        guard denom.isFinite, denom < 1e6 else { return nil }
        return "1/\(Int(denom))s"
    }

    static func mapped(_ dict: [String: Any], section: ExifSection, table: [(key: String, label: String)]) -> [ExifEntry] {
        table.compactMap { entry in
            guard let v = dict[entry.key] else { return nil }
            let value: String
            switch v {
            case let arr as [Any]:
                value = arr.compactMap { "\($0)" }.joined(separator: ", ")
            default:
                value = "\(v)"
            }
            return ExifEntry(key: entry.label, value: value, section: section)
        }
    }

    /// 有序键表（字典遍历顺序不稳定，此前 EXIF 列表顺序每次启动都不同）
    static let exifKeyTable: [(key: String, label: String)] = [
        (kCGImagePropertyExifDateTimeOriginal as String, "拍摄时间"),
        (kCGImagePropertyExifExposureTime as String, "曝光时间"),
        (kCGImagePropertyExifFNumber as String, "光圈"),
        (kCGImagePropertyExifISOSpeedRatings as String, "ISO"),
        (kCGImagePropertyExifFocalLength as String, "焦距"),
        (kCGImagePropertyExifLensMake as String, "镜头品牌"),
        (kCGImagePropertyExifLensModel as String, "镜头"),
        (kCGImagePropertyExifWhiteBalance as String, "白平衡"),
        (kCGImagePropertyExifFlash as String, "闪光灯"),
        (kCGImagePropertyExifMeteringMode as String, "测光模式"),
        (kCGImagePropertyExifExposureProgram as String, "曝光程序"),
        (kCGImagePropertyExifColorSpace as String, "色彩空间"),
        (kCGImagePropertyExifPixelXDimension as String, "EXIF 宽"),
        (kCGImagePropertyExifPixelYDimension as String, "EXIF 高"),
        (kCGImagePropertyExifDigitalZoomRatio as String, "数字变焦"),
        (kCGImagePropertyExifSceneCaptureType as String, "场景类型"),
    ]

    static let tiffKeyTable: [(key: String, label: String)] = [
        (kCGImagePropertyTIFFMake as String, "设备品牌"),
        (kCGImagePropertyTIFFModel as String, "设备型号"),
        (kCGImagePropertyTIFFSoftware as String, "软件"),
        (kCGImagePropertyTIFFOrientation as String, "方向"),
        (kCGImagePropertyTIFFDateTime as String, "修改时间"),
    ]
}
