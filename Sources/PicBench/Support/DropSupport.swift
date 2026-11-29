import SwiftUI
import UniformTypeIdentifiers
import PicCore

/// SwiftUI onDrop 共享处理（文件 URL / 文件夹 / 位图数据）
enum DropSupport {

    /// 每次拖放的局部收集器（此前用静态数组：两次拖放重叠时先完成的会读走/清空对方的数据）
    private final class Collector: @unchecked Sendable {
        var urls: [URL] = []
        var images: [CGImage] = []
        private let lock = NSLock()

        func appendURL(_ url: URL) {
            lock.lock(); defer { lock.unlock() }
            urls.append(url)
        }

        func appendImage(_ cg: CGImage) {
            lock.lock(); defer { lock.unlock() }
            images.append(cg)
        }

        func snapshot() -> (urls: [URL], images: [CGImage]) {
            lock.lock(); defer { lock.unlock() }
            return (urls, images)
        }
    }

    @MainActor
    static func handle(providers: [NSItemProvider], model: AppModel) -> Bool {
        guard !providers.isEmpty else { return false }

        let collector = Collector()
        let group = DispatchGroup()

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { collector.appendURL(url) }
                    group.leave()
                }
            } else if let imageType = provider.registeredTypeIdentifiers.first(where: { id in
                id == UTType.png.identifier || id == UTType.tiff.identifier || id == UTType.image.identifier
            }) {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: imageType) { data, _ in
                    if let data,
                       let src = CGImageSourceCreateWithData(data as CFData, nil),
                       let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                        collector.appendImage(cg)
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            let (urls, images) = collector.snapshot()
            if let first = urls.first {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue {
                    model.openFolder(first)
                } else {
                    model.openFile(first)
                }
            } else if let cg = images.first {
                model.loadRawDocument(ImageLoader.document(fromImage: cg))
            }
        }
        return true
    }
}
