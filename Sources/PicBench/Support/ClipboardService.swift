import AppKit
import ImageIO
import UniformTypeIdentifiers
import PicCore

enum ClipboardPayload {
    case url(URL)
    case image(CGImage)
    /// GIF 数据（保留动画，落临时文件后按文档打开）
    case gifData(Data, name: String)
}

enum ClipboardService {

    static func read() -> ClipboardPayload? {
        let pb = NSPasteboard.general

        // 1. 文件 URL（优先）
        if let items = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            let urls = items.compactMap { $0 as? URL }
            if let image = urls.first(where: { ImageFormat.isSupported(url: $0) }) {
                return .url(image)
            }
            var isDir: ObjCBool = false
            if let folder = urls.first(where: {
                FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue
            }) {
                return .url(folder)
            }
        }

        // 2. GIF 数据（保留动画）
        if let data = pb.data(forType: NSPasteboard.PasteboardType("com.compuserve.gif")),
           let src = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetCount(src) > 1 {
            return .gifData(data, name: "pasted.gif")
        }

        // 3. 位图数据
        for type: NSPasteboard.PasteboardType in [.png, .tiff] {
            if let data = pb.data(forType: type),
               let src = CGImageSourceCreateWithData(data as CFData, nil),
               let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                return .image(cg)
            }
        }

        // 4. 其他可读图像
        if let img = NSImage(pasteboard: pb), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return .image(cg)
        }
        return nil
    }

    /// 复制图像：TIFF 立即可用（快），PNG 后台编码完成后补写（40MP PNG 实测 2.5s，此前主线程同步卡顿）
    static func writeImage(_ cg: CGImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        // 用 CGImageDestination 编码，避免把 NSBitmapImageRep 带出主线程
        if let tiff = encode(cg, type: UTType.tiff.identifier) {
            pb.setData(tiff, forType: .tiff)
        }
        // 记录 changeCount：异步回来时若剪贴板已被重新写入（用户又复制了别的），放弃补写
        let changeCountAtWrite = pb.changeCount   // clearContents 之后的值
        Task.detached(priority: .userInitiated) {
            if let png = encode(cg, type: UTType.png.identifier) {
                await MainActor.run {
                    let current = NSPasteboard.general
                    guard current.changeCount == changeCountAtWrite else { return }
                    // 不 clearContents，追加类型；期间粘贴板已有 TIFF 可用
                    _ = current.setData(png, forType: .png)
                }
            }
        }
    }

    /// CGImage → Data（线程安全，不依赖 AppKit）
    private static func encode(_ image: CGImage, type: String) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func writeFileURL(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        pb.setString(url.path, forType: .string)
    }

    /// 复制 GIF：同时写文件 URL + 原始 GIF 数据。
    /// 微信/飞书等既可按文件粘贴，也能识别 com.compuserve.gif 保留动画。
    static func writeGIF(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        // 大文件只写 URL：避免为了剪贴板把几十 MB 的 GIF 整体读进内存
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        if size <= 50 * 1024 * 1024, let data = try? Data(contentsOf: url) {
            pb.setData(data, forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        }
        pb.setString(url.path, forType: .string)
    }
}

// MARK: - 临时目录清扫（pw-paste-* / pw-share-* 只增不减，会话累积可达 GB 级）

enum TempSweeper {
    /// 删除 24h 前创建的 pw-* 临时目录（避开正在使用的近期目录）
    static func sweepStale(olderThan hours: Double = 24, now: Date = Date()) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let names = try? fm.contentsOfDirectory(atPath: tmp.path) else { return }
        let cutoff = now.addingTimeInterval(-hours * 3600)
        for name in names where name.hasPrefix("pw-paste-")
            || name.hasPrefix("pw-share-")
            || name.hasPrefix("pw-gif-")
            || name.hasPrefix("pw-pin-")
            || name.hasPrefix("pw-export-") {
            let url = tmp.appendingPathComponent(name, isDirectory: true)
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}
