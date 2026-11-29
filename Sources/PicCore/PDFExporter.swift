import Foundation
import CoreGraphics

public enum PDFExportError: Error, LocalizedError {
    case pageTooLarge(CGSize)
    case noPages
    case writeFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .pageTooLarge(let size):
            return "PDF 页面过大（\(Int(size.width)) × \(Int(size.height)) pt，单边上限 14400pt）。请开启「限制长边」或先调整大小。"
        case .noPages:
            return "没有可导出的图片"
        case .writeFailed(let url):
            return "PDF 写入失败：\(url.lastPathComponent)"
        }
    }
}

/// 单页 PDF 导出：把已经合成好的 CGImage 写入 PDF 页面。
/// 标注由调用方（AppModel.exportableImage）提前合成，这里不重复绘制。
public enum PDFExporter {

    /// A4（pt），18pt 页边距
    public static let a4Portrait = CGSize(width: 595.28, height: 841.89)
    public static let a4Landscape = CGSize(width: 841.89, height: 595.28)
    public static let margin: CGFloat = 18
    /// PDF 1.7 单边上限
    public static let maxPageSide: CGFloat = 14_400
    /// A4 模式嵌入图长边上限（约 200 DPI，避免 4K 截图批量合并后 PDF 过大）
    public static let a4RasterMaxPixel: CGFloat = 2400

    /// A4 模式先降采样；「按图片尺寸」保持 1px=1pt 不降采样
    private static func imageForPage(_ image: CGImage, mode: PDFPageMode) -> CGImage {
        guard mode == .a4 else { return image }
        let longEdge = CGFloat(max(image.width, image.height))
        guard longEdge > a4RasterMaxPixel else { return image }
        return ImageOps.resize(image, maxDimension: a4RasterMaxPixel)
    }

    public struct Layout: Equatable, Sendable {
        public let pageSize: CGSize
        public let imageRect: CGRect

        public init(pageSize: CGSize, imageRect: CGRect) {
            self.pageSize = pageSize
            self.imageRect = imageRect
        }
    }

    public static func export(_ image: CGImage, to url: URL, options: ExportOptions) throws {
        let prepared = ImageExporter.outputImage(image, options: options)
        let output = imageForPage(prepared, mode: options.pdfPage)
        let imageSize = CGSize(width: output.width, height: output.height)
        let layout = pageLayout(imageSize: imageSize, mode: options.pdfPage)

        if options.pdfPage == .imageSize {
            guard layout.pageSize.width <= maxPageSide,
                  layout.pageSize.height <= maxPageSide else {
                throw PDFExportError.pageTooLarge(layout.pageSize)
            }
        }

        try ImageExporter.atomicWrite(to: url, fileExtension: "pdf") { tmp in
            guard let consumer = CGDataConsumer(url: tmp as CFURL) else {
                throw PDFExportError.writeFailed(url)
            }
            var mediaBox = CGRect(origin: .zero, size: layout.pageSize)
            let info: [CFString: Any] = [
                kCGPDFContextCreator: "PicBench",
                kCGPDFContextTitle: url.deletingPathExtension().lastPathComponent
            ]
            guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox,
                                      info as CFDictionary) else {
                throw PDFExportError.writeFailed(url)
            }
            defer { ctx.closePDF() }

            ctx.beginPDFPage(nil)
            ctx.interpolationQuality = .high
            // 已实测：PDF 上下文（y-up）直接 draw(CGImage) 方向正确，不能额外翻转。
            ctx.draw(output, in: layout.imageRect)
            ctx.endPDFPage()
        }
    }

    /// 多页 PDF：每张图片一页，逐页设置 A4 横/纵（或按图片尺寸）。
    /// 图片应已按 EXIF 方向解码；水印由调用方预先合成。
    public static func exportPages(_ images: [CGImage], to url: URL,
                                   pageMode: PDFPageMode = .a4,
                                   title: String? = nil) throws {
        try exportPages(pageCount: images.count, to: url, pageMode: pageMode, title: title) { index in
            images[index]
        }
    }

    /// 流式多页 PDF：按页调用 `loader`，每页绘制后立即释放。
    /// 批量导出大量图片时避免一次性解码全部图片导致内存峰值。
    public static func exportPages(pageCount: Int, to url: URL,
                                   pageMode: PDFPageMode = .a4,
                                   title: String? = nil,
                                   loader: (Int) throws -> CGImage) throws {
        guard pageCount > 0 else { throw PDFExportError.noPages }

        try ImageExporter.atomicWrite(to: url, fileExtension: "pdf") { tmp in
            guard let consumer = CGDataConsumer(url: tmp as CFURL) else {
                throw PDFExportError.writeFailed(url)
            }
            var info: [CFString: Any] = [kCGPDFContextCreator: "PicBench"]
            if let title { info[kCGPDFContextTitle] = title }
            // mediaBox 传 nil：每页通过 kCGPDFContextMediaBox 单独指定横竖
            guard let ctx = CGContext(consumer: consumer, mediaBox: nil,
                                      info as CFDictionary) else {
                throw PDFExportError.writeFailed(url)
            }
            defer { ctx.closePDF() }

            for index in 0..<pageCount {
                try autoreleasepool {
                    let image = try loader(index)
                    let pageImage = imageForPage(image, mode: pageMode)
                    let layout = pageLayout(imageSize: CGSize(width: pageImage.width, height: pageImage.height),
                                            mode: pageMode)
                    var box = CGRect(origin: .zero, size: layout.pageSize)
                    guard let boxData = CFDataCreate(nil, &box, MemoryLayout<CGRect>.size) else {
                        throw PDFExportError.writeFailed(url)
                    }
                    let pageInfo: [CFString: Any] = [kCGPDFContextMediaBox: boxData]
                    ctx.beginPDFPage(pageInfo as CFDictionary)
                    ctx.interpolationQuality = .high
                    ctx.draw(pageImage, in: layout.imageRect)
                    ctx.endPDFPage()
                }
            }
        }
    }

    /// 页面布局纯函数（可单测）
    public static func pageLayout(imageSize: CGSize, mode: PDFPageMode) -> Layout {
        let size = CGSize(width: max(imageSize.width, 1),
                          height: max(imageSize.height, 1))
        switch mode {
        case .imageSize:
            return Layout(pageSize: size, imageRect: CGRect(origin: .zero, size: size))
        case .a4:
            let page = size.width > size.height ? a4Landscape : a4Portrait
            let available = CGSize(width: max(page.width - margin * 2, 1),
                                   height: max(page.height - margin * 2, 1))
            let scale = min(available.width / size.width, available.height / size.height)
            let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
            let origin = CGPoint(x: (page.width - drawSize.width) / 2,
                                 y: (page.height - drawSize.height) / 2)
            return Layout(pageSize: page,
                          imageRect: CGRect(origin: origin, size: drawSize))
        }
    }
}
