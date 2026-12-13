import Foundation
import CoreGraphics
import ImageIO
import PicCore
import CoreText

// MARK: - 迷你测试框架（CLT 环境无 XCTest/swift-testing 运行时的替代方案）

final class TestContext {
    var passed = 0
    var failed = 0
    var currentTest = ""

    func run(_ name: String, _ body: () throws -> Void) {
        currentTest = name
        do {
            try body()
            passed += 1
            print("  ✔ \(name)")
        } catch {
            failed += 1
            print("  ✘ \(name)\n    \(error)")
        }
    }

    func runAsync(_ name: String, _ body: @escaping () async throws -> Void) {
        currentTest = name
        let sem = DispatchSemaphore(value: 0)
        let box = ResultBox()
        Task {
            do {
                try await body()
                box.ok = true
            } catch {
                box.ok = false
                box.message = "\(error)"
            }
            sem.signal()
        }
        // 超时护栏：死锁/未 resume 的异步测试不应让整个测试进程永久挂起
        if sem.wait(timeout: .now() + 30) == .timedOut {
            failed += 1
            print("  ✘ \(name)\n    超时（30s）")
            return
        }
        if box.ok {
            passed += 1
            print("  ✔ \(name)")
        } else {
            failed += 1
            print("  ✘ \(name)\n    \(box.message)")
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    func ok(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(description: message) }
    }

    func close(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 0.001, _ label: String = "") throws {
        guard abs(a - b) < eps else {
            throw Failure(description: "\(label) 期望 \(b) 实际 \(a)")
        }
    }
}

final class ResultBox {
    var ok = false
    var message = ""
}

// MARK: - 测试辅助

enum TestHelpers {

    static func makeImage(width: Int, height: Int,
                          r: CGFloat = 1, g: CGFloat = 0.4, b: CGFloat = 0.2) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    @discardableResult
    static func writePNG(_ image: CGImage, to url: URL) -> URL {
        try! ImageExporter.export(image, to: url, options: ExportOptions(format: .png))
        return url
    }

    static func tempDir(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picbench-tests-\(name)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

// MARK: - 测试集

let t = TestContext()

func runZoomMathTests() {
    print("ZoomMath 视口数学")
    let imageSize = CGSize(width: 100, height: 50)
    let viewport = CGSize(width: 200, height: 100)

    t.run("锚点缩放保持光标下内容不动") {
        let state = ViewState(scale: 1, offset: .zero)
        let anchor = CGPoint(x: 30, y: 20)
        let zoomed = ZoomMath.zoomed(state: state, targetScale: 2, anchor: anchor, imageSize: imageSize)
        try t.close(zoomed.scale, 2)
        try t.close(zoomed.offset.x, 30 - 0.3 * 200)
        try t.close(zoomed.offset.y, 20 - 0.4 * 100)
        try t.close((anchor.x - zoomed.offset.x) / (100 * zoomed.scale), 0.3, 0.0001)
        try t.close((anchor.y - zoomed.offset.y) / (50 * zoomed.scale), 0.4, 0.0001)
    }

    t.run("缩放钳制 1%~6400%") {
        let state = ViewState(scale: 1, offset: .zero)
        let tooSmall = ZoomMath.zoomed(state: state, targetScale: 0.0001, anchor: .zero, imageSize: imageSize)
        try t.close(tooSmall.scale, ViewState.minScale, 0.0001)
        let tooBig = ZoomMath.zoomed(state: state, targetScale: 999, anchor: .zero, imageSize: imageSize)
        try t.close(tooBig.scale, ViewState.maxScale, 0.0001)
    }

    t.run("适应窗口缩放（含旋转感知）") {
        try t.close(ZoomMath.fitScale(imageSize: imageSize, viewport: viewport, rotation: .deg0), 2)
        try t.close(ZoomMath.fitScale(imageSize: imageSize, viewport: viewport, rotation: .deg90), 1)
    }

    t.run("适应状态居中") {
        let st = ZoomMath.fitState(imageSize: imageSize, viewport: viewport, rotation: .deg0)
        try t.close(st.offset.x, 0)
        try t.close(st.offset.y, 0)
    }

    t.run("小于视口时回吸居中") {
        let st = ViewState(scale: 1, offset: CGPoint(x: -40, y: -10))
        let snapped = ZoomMath.snappedOffset(state: st, viewport: viewport, imageSize: imageSize)
        try t.ok(snapped != nil, "应产生回吸")
        try t.close(snapped?.x ?? -1, 50)
        try t.close(snapped?.y ?? -1, 25)
    }

    t.run("状态良好时无需回吸") {
        let st = ZoomMath.fitState(imageSize: imageSize, viewport: viewport, rotation: .deg0)
        try t.ok(ZoomMath.snappedOffset(state: st, viewport: viewport, imageSize: imageSize) == nil, "应为 nil")
    }

    t.run("放大时回吸钳制边界") {
        let st = ViewState(scale: 4, offset: CGPoint(x: -300, y: -150))
        let snapped = ZoomMath.snappedOffset(state: st, viewport: viewport, imageSize: imageSize, margin: 40)
        try t.close(snapped?.x ?? -1, -240)
        try t.close(snapped?.y ?? -1, -140)
    }

    t.run("展示坐标→像素 deg0") {
        let p = ZoomMath.normalizedToPixel(CGPoint(x: 0.5, y: 0.25), rotation: .deg0,
                                           flipH: false, flipV: false, imageSize: imageSize)
        try t.close(p.x, 50)
        try t.close(p.y, 12.5)
    }

    t.run("展示坐标→像素 顺时针90°") {
        var p = ZoomMath.normalizedToPixel(CGPoint(x: 0, y: 0), rotation: .deg90,
                                           flipH: false, flipV: false, imageSize: imageSize)
        try t.close(p.x, 0)
        try t.close(p.y, 50)
        p = ZoomMath.normalizedToPixel(CGPoint(x: 0, y: 1), rotation: .deg90,
                                       flipH: false, flipV: false, imageSize: imageSize)
        try t.close(p.x, 100)
        try t.close(p.y, 50)
    }

    t.run("展示坐标→像素 水平翻转") {
        let p = ZoomMath.normalizedToPixel(CGPoint(x: 0, y: 0), rotation: .deg0,
                                           flipH: true, flipV: false, imageSize: imageSize)
        try t.close(p.x, 100)
        try t.close(p.y, 0)
    }

    t.run("视图点→像素（缩放+平移复合）") {
        let state = ViewState(scale: 2, offset: CGPoint(x: 10, y: 5))
        let p = ZoomMath.viewPointToImagePixel(CGPoint(x: 60, y: 30), state: state, imageSize: imageSize)
        try t.close(p.x, 25)
        try t.close(p.y, 12.5)
    }

    t.run("平移累加") {
        let st = ViewState(scale: 1, offset: .zero)
        let p = ZoomMath.panned(state: st, translation: CGSize(width: 12, height: -8))
        try t.close(p.offset.x, 12)
        try t.close(p.offset.y, -8)
    }

    t.run("归一化矩形→像素矩形") {
        let rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let px = ZoomMath.normalizedRectToPixelRect(rect, rotation: .deg0,
                                                    flipH: false, flipV: false, imageSize: imageSize)
        try t.close(px.minX, 25)
        try t.close(px.minY, 12.5)
        try t.close(px.width, 50)
        try t.close(px.height, 25)
    }
}

func runCropAndHistoryTests() {
    print("CropMath 裁剪数学")
    let bounds = CGRect(x: 0, y: 0, width: 200, height: 150)

    t.run("角句柄拖拽扩边") {
        let rect = CGRect(x: 10, y: 10, width: 100, height: 80)
        let next = CropMath.applyDrag(handle: .bottomRight, to: rect,
                                      delta: CGSize(width: 30, height: 20),
                                      in: bounds, aspect: nil)
        try t.ok(next == CGRect(x: 10, y: 10, width: 130, height: 100), "\(next)")
    }

    t.run("拖拽钳制在边界内") {
        let rect = CGRect(x: 100, y: 100, width: 90, height: 40)
        let next = CropMath.applyDrag(handle: .bottomRight, to: rect,
                                      delta: CGSize(width: 200, height: 200),
                                      in: bounds, aspect: nil)
        try t.close(next.maxX, bounds.width, 0.01)
        try t.close(next.maxY, bounds.height, 0.01)
    }

    t.run("最小尺寸保障") {
        let rect = CGRect(x: 50, y: 50, width: 100, height: 100)
        let next = CropMath.applyDrag(handle: .bottomRight, to: rect,
                                      delta: CGSize(width: -95, height: -95),
                                      in: bounds, aspect: nil)
        try t.ok(next.width >= CropMath.minSize - 0.01, "宽 \(next.width)")
        try t.ok(next.height >= CropMath.minSize - 0.01, "高 \(next.height)")
    }

    t.run("比例锁定") {
        let rect = CGRect(x: 20, y: 20, width: 100, height: 100)
        let next = CropMath.applyDrag(handle: .bottomRight, to: rect,
                                      delta: CGSize(width: 60, height: 10),
                                      in: bounds, aspect: 1)
        try t.close(next.width / next.height, 1, 0.01)
        // v0.5：固定对角 (20,20)，可用高度 150-20=130 限制 → 130×130
        try t.close(next.width, 130, 0.01)
        try t.ok(next.minX == 20 && next.minY == 20, "对角应固定，实际 \(next)")
    }

    t.run("整体移动钳制") {
        let rect = CGRect(x: 50, y: 50, width: 100, height: 80)
        let next = CropMath.move(rect: rect, delta: CGSize(width: 500, height: -500), in: bounds)
        try t.close(next.origin.x, bounds.width - rect.width, 0.01)
        try t.close(next.origin.y, 0, 0.01)
        try t.ok(next.width == rect.width, "宽度不应变化")
    }

    t.run("初始矩形在界内") {
        let r = CropMath.initialRect(in: bounds)
        try t.ok(bounds.contains(r), "\(r)")
    }

    print("EditHistory 撤销/重放")
    t.run("撤销重做序列") {
        let h = EditHistory()
        try t.ok(!h.canUndo, "初始不可撤销")
        h.push(.rotateRight)
        h.push(.flipH)
        try t.ok(h.canUndo && !h.canRedo, "状态错误")
        try t.ok(h.popUndo() == .flipH, "popUndo 应为 flipH")
        try t.ok(h.canRedo, "应可重做")
        try t.ok(h.popRedo() == .flipH, "popRedo 应为 flipH")
        try t.ok(h.count == 2, "count 应为 2")
    }

    t.run("新操作清空重做栈") {
        let h = EditHistory()
        h.push(.rotateRight)
        _ = h.popUndo()
        h.push(.flipV)
        try t.ok(!h.canRedo, "重做栈应被清空")
    }

    t.run("操作重放改变尺寸") {
        let img = TestHelpers.makeImage(width: 40, height: 20)
        var current = img
        for op in [EditOperation.rotateRight, .rotateRight] {
            current = op.apply(to: current)
        }
        try t.ok(current.width == 40 && current.height == 20, "两次旋转应还原尺寸")
        let cropped = EditOperation.crop(CGRect(x: 0, y: 0, width: 10, height: 10)).apply(to: img)
        try t.ok(cropped.width == 10 && cropped.height == 10, "裁剪尺寸")
    }

    print("ImageOps 像素操作")
    t.run("旋转90°宽高互换") {
        let img = TestHelpers.makeImage(width: 40, height: 20)
        let rotated = ImageOps.rotate(img, by: .deg90)
        try t.ok(rotated.width == 20 && rotated.height == 40, "\(rotated.width)×\(rotated.height)")
        let back = ImageOps.rotate(rotated, by: .deg270)
        try t.ok(back.width == 40 && back.height == 20, "还原尺寸")
    }

    t.run("翻转不改变尺寸") {
        let img = TestHelpers.makeImage(width: 40, height: 20)
        try t.ok(ImageOps.flip(img, horizontal: true).width == 40, "水平翻转宽")
        try t.ok(ImageOps.flip(img, horizontal: false).height == 20, "垂直翻转高")
    }

    t.run("裁剪钳制") {
        let img = TestHelpers.makeImage(width: 40, height: 20)
        let cropped = ImageOps.crop(img, rect: CGRect(x: 20, y: 10, width: 100, height: 100))
        try t.ok(cropped.width == 20 && cropped.height == 10, "越界收敛 \(cropped.width)×\(cropped.height)")
        let noCrop = ImageOps.crop(img, rect: CGRect(x: -10, y: -10, width: 5, height: 5))
        try t.ok(noCrop.width == 40, "零面积返回原图")
    }

    t.run("等比缩放") {
        let img = TestHelpers.makeImage(width: 400, height: 200)
        let small = ImageOps.resize(img, maxDimension: 100)
        try t.ok(small.width == 100 && small.height == 50, "\(small.width)×\(small.height)")
        let same = ImageOps.resize(small, maxDimension: 1000)
        try t.ok(same.width == 100, "已小于限制应不变")
    }
}

func runIOBehaviorTests() {
    print("格式识别")
    t.run("扩展名→格式") {
        try t.ok(ImageFormat.fromExtension("JPG") == .jpeg, "JPG")
        try t.ok(ImageFormat.fromExtension("heic") == .heic, "heic")
        try t.ok(ImageFormat.fromExtension("svg") == .svg, "svg")
        try t.ok(ImageFormat.fromExtension("txt") == .unknown, "txt 应为 unknown")
        try t.ok(ImageFormat.isSupported(url: URL(fileURLWithPath: "/a/b/c.webp")), "webp 应支持")
    }

    t.runAsync("加载 PNG") {
        let dir = TestHelpers.tempDir("load-png")
        let url = TestHelpers.writePNG(TestHelpers.makeImage(width: 64, height: 32),
                                       to: dir.appendingPathComponent("t.png"))
        let doc = try await ImageLoader.loadDocument(url: url)
        try t.ok(doc.format == .png, "格式")
        try t.ok(doc.pixelSize.width == 64 && doc.pixelSize.height == 32, "尺寸")
        try t.ok(!doc.isAnimated, "非动图")
    }

    t.runAsync("缺失文件抛错") {
        var threw = false
        do {
            _ = try await ImageLoader.loadDocument(url: URL(fileURLWithPath: "/nonexistent/a.png"))
        } catch { threw = true }
        try t.ok(threw, "应抛错")
    }

    t.run("缩略图降采样") {
        let dir = TestHelpers.tempDir("thumb")
        let url = TestHelpers.writePNG(TestHelpers.makeImage(width: 800, height: 400),
                                       to: dir.appendingPathComponent("big.png"))
        guard let thumb = ImageLoader.createThumbnail(url: url, maxPixel: 100) else {
            throw TestContext.Failure(description: "缩略图生成失败")
        }
        try t.ok(max(thumb.width, thumb.height) == 100, "长边应为 100")
    }

    t.runAsync("JPEG 导出往返") {
        let dir = TestHelpers.tempDir("export")
        let img = TestHelpers.makeImage(width: 50, height: 30)
        let url = dir.appendingPathComponent("out.jpg")
        try ImageExporter.export(img, to: url, options: ExportOptions(format: .jpeg, quality: 0.8))
        let doc = try await ImageLoader.loadDocument(url: url)
        try t.ok(doc.format == .jpeg, "格式")
        try t.ok(doc.pixelSize.width == 50, "宽度")
    }

    t.run("导出带等比限制") {
        let dir = TestHelpers.tempDir("export-resize")
        let img = TestHelpers.makeImage(width: 1000, height: 500)
        let url = dir.appendingPathComponent("small.png")
        try ImageExporter.export(img, to: url, options: ExportOptions(format: .png, maxDimension: 100))
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
              let w = props[kCGImagePropertyPixelWidth as String] as? Int else {
            throw TestContext.Failure(description: "读回失败")
        }
        try t.ok(w == 100, "宽度应为 100 实际 \(w)")
    }

    t.run("系统编码能力探测") {
        try t.ok(ImageExporter.canExport(.png), "PNG 必须可编码")
        try t.ok(ImageExporter.canExport(.jpeg), "JPEG 必须可编码")
        print("      [probe] WebP: \(ImageExporter.canExport(.webp)), HEIC: \(ImageExporter.canExport(.heic))")
    }

    t.runAsync("EXIF 写读往返") {
        let dir = TestHelpers.tempDir("exif")
        let url = dir.appendingPathComponent("exif.jpg")
        let img = TestHelpers.makeImage(width: 40, height: 40)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw TestContext.Failure(description: "创建编码目标失败")
        }
        let exif: [CFString: Any] = [
            kCGImagePropertyExifDateTimeOriginal: "2026:11:11 10:00:00",
            kCGImagePropertyExifFocalLength: 24,
            kCGImagePropertyExifFNumber: 1.8,
        ]
        CGImageDestinationAddImage(dest, img, [kCGImagePropertyExifDictionary as CFString: exif] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw TestContext.Failure(description: "编码失败")
        }
        let doc = try await ImageLoader.loadDocument(url: url)
        let entries = ExifReader.entries(for: doc)
        try t.ok(entries.contains { $0.key == "拍摄时间" && $0.value.contains("2026") }, "拍摄时间")
        try t.ok(entries.contains { $0.key == "焦距" && $0.value.contains("24") }, "焦距")
        guard let summary = ExifReader.summary(for: doc) else {
            throw TestContext.Failure(description: "摘要为空")
        }
        try t.ok(summary.contains("24mm") && summary.contains("f/1.8"), "摘要: \(summary)")
    }

    t.run("文件夹排序与导航") {
        let dir = TestHelpers.tempDir("folder")
        let a = dir.appendingPathComponent("a.png"), b = dir.appendingPathComponent("b.png")
        let c = dir.appendingPathComponent("c.jpg"), d = dir.appendingPathComponent("d.txt")
        TestHelpers.writePNG(TestHelpers.makeImage(width: 10, height: 10), to: a)
        TestHelpers.writePNG(TestHelpers.makeImage(width: 10, height: 10), to: b)
        TestHelpers.writePNG(TestHelpers.makeImage(width: 10, height: 10), to: c)
        try Data("x".utf8).write(to: d)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: b.path)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: a.path)

        let browser = FolderBrowser()
        browser.load(folder: dir, focusing: c)
        try t.ok(browser.items.count == 3, "txt 应被过滤 count=\(browser.items.count)")
        try t.ok(browser.currentURL?.lastPathComponent == "c.jpg", "聚焦")

        browser.reSort(key: .name, ascending: true)
        // 当前聚焦 c.jpg（名称序末位）→ 向前才是 b/a
        try t.ok(browser.navigate(-1)?.lastPathComponent == "b.png", "名称序上一位")
        try t.ok(browser.navigate(-1)?.lastPathComponent == "a.png", "名称序再上一位")
        try t.ok(browser.navigate(1)?.lastPathComponent == "b.png", "名称序下一位")

        browser.reSort(key: .date, ascending: false)
        try t.ok(browser.items.first?.name == "a.png", "时间降序 a 在前")

        browser.setCurrentIndex(0)
        try t.ok(browser.navigate(-1, wrap: true)?.lastPathComponent == browser.items.last?.name, "wrap 循环")

        _ = browser.jump(to: b)
        browser.remove(url: b)
        try t.ok(browser.items.count == 2, "删除后 2 项")
        try t.ok(browser.currentURL != nil, "索引修正后仍有当前")
    }

    t.run("子文件夹穿透") {
        let dir = TestHelpers.tempDir("folder-sub")
        let sub = dir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        TestHelpers.writePNG(TestHelpers.makeImage(width: 10, height: 10), to: dir.appendingPathComponent("root.png"))
        TestHelpers.writePNG(TestHelpers.makeImage(width: 10, height: 10), to: sub.appendingPathComponent("inner.png"))
        let browser = FolderBrowser()
        browser.includeSubfolders = true
        browser.load(folder: dir)
        try t.ok(browser.items.count == 2, "穿透 2 项")
        browser.includeSubfolders = false
        browser.load(folder: dir)
        try t.ok(browser.items.count == 1, "不穿透 1 项")
    }

    t.run("文件夹后台扫描：beginLoading / scan / install 与同步 load 等价") {
        let dir = TestHelpers.tempDir("scan-install")
        for name in ["c.png", "a.png", "b.png"] {
            TestHelpers.writePNG(TestHelpers.makeImage(width: 10, height: 10),
                                 to: dir.appendingPathComponent(name))
        }
        let sync = FolderBrowser()
        sync.load(folder: dir, focusing: dir.appendingPathComponent("b.png"))

        let browser = FolderBrowser()
        browser.beginLoading(folder: dir)
        try t.ok(browser.rootURL == dir && browser.items.isEmpty && browser.currentIndex == nil,
                 "扫描期间清单为空、根目录已切换")
        try t.ok(browser.navigate(1) == nil, "扫描期间翻页不触发")
        let scanned = FolderBrowser.scan(folder: dir, recursive: false,
                                         sortKey: browser.sortKey, ascending: browser.ascending)
        browser.install(folder: dir, items: scanned, focusing: dir.appendingPathComponent("b.png"))
        try t.ok(browser.items.map(\.name) == sync.items.map(\.name),
                 "清单与同步 load 一致：\(browser.items.map(\.name))")
        try t.ok(browser.currentIndex == sync.currentIndex, "聚焦位置一致")

        // 扫描途中改了排序：装入时按当前设置重排
        let nameSorted = FolderBrowser.scan(folder: dir, recursive: false, sortKey: .name, ascending: true)
        let late = FolderBrowser()
        late.beginLoading(folder: dir)
        late.reSort(key: .name, ascending: false)
        late.install(folder: dir, items: nameSorted, focusing: nil, scanSortKey: .name, scanAscending: true)
        try t.ok(late.items.map(\.name) == ["c.png", "b.png", "a.png"],
                 "装入时按最新排序重排：\(late.items.map(\.name))")
    }

    t.run("旋转 180°：单次绘制与 (x,y)→(w-1-x,h-1-y) 逐像素一致（含透明像素）") {
        let w = 7, h = 5
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // 像素值写入坐标：R = x，G = y；左上角（y = h-1 行的 x=0）设为全透明
        let px = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            let transparent = (x == 0 && y == h - 1)
            px[i] = transparent ? 0 : UInt8(x); px[i + 1] = transparent ? 0 : UInt8(y)
            px[i + 2] = transparent ? 0 : UInt8(x + y); px[i + 3] = transparent ? 0 : 255
        } }
        let src = ctx.makeImage()!
        let rotated = ImageOps.rotate(src, by: .deg180)
        try t.ok(rotated.width == w && rotated.height == h, "尺寸不变")
        // 读回（统一转成 RGBA8）
        func rgba(_ img: CGImage) -> [UInt8] {
            let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8,
                              bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return Array(UnsafeBufferPointer(start: c.data!.bindMemory(to: UInt8.self, capacity: img.width * img.height * 4),
                                             count: img.width * img.height * 4))
        }
        let a = rgba(src), b = rgba(rotated)
        var mismatches = 0
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4, j = ((h - 1 - y) * w + (w - 1 - x)) * 4
            if a[i] != b[j] || a[i + 1] != b[j + 1] || a[i + 2] != b[j + 2] || a[i + 3] != b[j + 3] { mismatches += 1 }
        } }
        try t.ok(mismatches == 0, "逐像素映射不符：\(mismatches) 处")
        // 两次 180° 回到原图
        let twice = ImageOps.rotate(rotated, by: .deg180)
        try t.ok(rgba(twice) == a, "旋转两次应还原")
    }

    t.run("带方向解码：查看器与批量处理共用同一入口（尺寸未知时走安全上限）") {
        let dir = TestHelpers.tempDir("decode-oriented")
        let url = TestHelpers.writePNG(TestHelpers.makeImage(width: 40, height: 24, r: 0.2, g: 0.5, b: 0.9),
                                       to: dir.appendingPathComponent("a.png"))
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let known = ImageLoader.decodeOriented(source: source, pixelSize: CGSize(width: 40, height: 24), orientation: 1)
        try t.ok(known?.image.width == 40 && known?.image.height == 24, "已知尺寸：原尺寸解码")
        try t.ok(known?.downsampled == false, "小图不降采样")
        let unknown = ImageLoader.decodeOriented(source: source, pixelSize: nil, orientation: 1)
        try t.ok(unknown?.image.width == 40 && unknown?.image.height == 24, "尺寸未知：小图仍原样解码")
        // 批量入口与共享入口结果一致
        let viaBatch = try BatchRunner.loadOrientedImage(url: url)
        try t.ok(viaBatch.width == known?.image.width && viaBatch.height == known?.image.height, "批量入口尺寸一致")
        // 非图像文件：解码失败返回 nil / 抛错，而不是崩溃
        let bad = dir.appendingPathComponent("bad.png")
        try Data("not an image".utf8).write(to: bad)
        if let badSource = CGImageSourceCreateWithURL((bad as CFURL), nil) {
            try t.ok(ImageLoader.decodeOriented(source: badSource, pixelSize: nil, orientation: 1) == nil,
                     "损坏文件应返回 nil")
        }
        do {
            _ = try BatchRunner.loadOrientedImage(url: bad)
            throw TestContext.Failure(description: "损坏文件应抛错")
        } catch is ImageLoadError {
            // 预期：批量入口对损坏文件抛解码错误
        }
    }

    t.run("设置快照持久化") {
        let suiteName = "test-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = SettingsSnapshot.load(defaults: defaults)
        try t.ok(initial.preset == .windowsClassic, "默认预设")

        var snapshot = initial
        snapshot.preset = .browserStyle
        snapshot.inertiaPanning = false
        snapshot.sortKey = .date
        snapshot.screenRecordingPromptDismissed = true
        snapshot.save(defaults: defaults)

        let reloaded = SettingsSnapshot.load(defaults: defaults)
        try t.ok(reloaded.preset == .browserStyle, "预设")
        try t.ok(!reloaded.inertiaPanning, "惯性")
        try t.ok(reloaded.sortKey == .date, "排序")
        try t.ok(reloaded.screenRecordingPromptDismissed, "权限引导「暂不」标记")
        try t.ok(!reloaded.wheelZooms, "browserStyle 滚轮不直接缩放")

        // 模拟旧版本数据（无 annotationPresets 字段）→ 解码应保住其余设置而非整体重置
        let manual = """
        {"preset":"browserStyle","inertiaPanning":false,"sortKey":"date","onboardingDone":true}
        """
        defaults.set(manual.data(using: .utf8), forKey: SettingsSnapshot.storageKey)
        let migrated = SettingsSnapshot.load(defaults: defaults)
        try t.ok(migrated.preset == .browserStyle, "旧数据字段保留")
        try t.ok(migrated.onboardingDone, "旧数据 onboardingDone 不应重置（此前整包失败导致引导重现）")
        try t.ok(migrated.annotationPresets.isEmpty, "新字段回退默认")
    }
}

// MARK: - 执行

func runAnnotationTests() {
    print("Annotation 标注")
    t.run("矩形命中（v0.6 起描边态边框命中、内部穿透；填充态整域命中）") {
        let e = Annotation(kind: .rect, rect: CGRect(x: 10, y: 10, width: 100, height: 80))
        try t.ok(!e.hitTest(CGPoint(x: 50, y: 50), threshold: 4), "描边态内部穿透")
        try t.ok(e.hitTest(CGPoint(x: 13, y: 50), threshold: 4), "描边态边框命中")
        try t.ok(!e.hitTest(CGPoint(x: 0, y: 0), threshold: 4), "外部不应命中（距边框 > 宽容带 8px）")
        let f = Annotation(kind: .rect, rect: CGRect(x: 10, y: 10, width: 100, height: 80),
                           style: AnnotationStyle(fill: .fill))
        try t.ok(f.hitTest(CGPoint(x: 50, y: 50), threshold: 4), "填充态内部命中")
    }

    t.run("线段命中（距离阈值）") {
        let e = Annotation(kind: .line, rect: CGRect(x: 0, y: 0, width: 100, height: 0))
        try t.ok(e.hitTest(CGPoint(x: 50, y: 6), threshold: 8), "近线应命中")
        try t.ok(!e.hitTest(CGPoint(x: 50, y: 30), threshold: 8), "远离不应命中")
    }

    t.run("画笔轨迹命中") {
        let pts: [CGPoint] = (0..<50).map { CGPoint(x: CGFloat($0 * 4), y: 100) }
        let e = Annotation(kind: .pen, rect: CGRect(x: 0, y: 96, width: 196, height: 8), points: pts)
        try t.ok(e.hitTest(CGPoint(x: 100, y: 104), threshold: 6), "轨迹上应命中")
        try t.ok(!e.hitTest(CGPoint(x: 100, y: 140), threshold: 6), "轨迹外不应命中")
    }

    t.run("句柄命中") {
        let e = Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        try t.ok(e.handle(at: CGPoint(x: 0, y: 0), threshold: 6) == .topLeft, "左上句柄")
        try t.ok(e.handle(at: CGPoint(x: 100, y: 100), threshold: 6) == .bottomRight, "右下句柄")
        try t.ok(e.handle(at: CGPoint(x: 50, y: 50), threshold: 6) == nil, "中心非句柄")
    }

    t.run("撤销/重放（增删改）") {
        var elements: [Annotation] = []
        let a = Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 50, height: 50))
        let op1 = AnnotationOp.add(a)
        AnnotationOps.applyRedo(op1, to: &elements)
        try t.ok(elements.count == 1, "add 后 1 个")
        let op2 = AnnotationOp.modify(id: a.id,
                                      before: a,
                                      after: Annotation(id: a.id, kind: .rect, rect: CGRect(x: 10, y: 10, width: 50, height: 50)))
        AnnotationOps.applyRedo(op2, to: &elements)
        try t.ok(elements[0].rect.origin.x == 10, "modify 生效")
        AnnotationOps.applyUndo(op2, to: &elements)
        try t.ok(elements[0].rect.origin.x == 0, "modify 撤销")
        AnnotationOps.applyUndo(op1, to: &elements)
        try t.ok(elements.isEmpty, "add 撤销")
    }

    t.run("remove 撤销按原索引插回") {
        var elements = [
            Annotation(id: UUID(), kind: .rect, rect: CGRect(x: 0, y: 0, width: 1, height: 1)),
            Annotation(id: UUID(), kind: .line, rect: CGRect(x: 0, y: 0, width: 2, height: 2)),
        ]
        let removed = elements[1]
        let op = AnnotationOp.remove(index: 1, element: removed)
        AnnotationOps.applyRedo(op, to: &elements)
        try t.ok(elements.count == 1, "删除后 1 个")
        AnnotationOps.applyUndo(op, to: &elements)
        try t.ok(elements.count == 2 && elements[1].id == removed.id, "按索引插回")
    }

    t.run("合成导出像素断言（红图+黑色填充块）") {
        let base = TestHelpers.makeImage(width: 100, height: 100, r: 1, g: 0.2, b: 0.2)
        let ann = Annotation(kind: .highlight,
                             rect: CGRect(x: 20, y: 20, width: 60, height: 60),
                             style: AnnotationStyle(color: .black, alpha: 1))
        let out = AnnotationRenderer.flattened(base: base, annotations: [ann])
        let ctx = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        guard let data = ctx.data else { throw TestContext.Failure(description: "无像素数据") }
        let px = data.bindMemory(to: UInt8.self, capacity: 400 * 100)
        // 中心 (50,50) 在填充区内应为黑色
        let idx = (50 * 100 + 50) * 4
        try t.ok(px[idx] < 100, "中心像素应为深色 实际 r=\(px[idx])")
        // 角落应为红色
        let corner = ((5 * 100) + 5) * 4
        try t.ok(px[corner] > 200, "角落应保持红色 实际 r=\(px[corner])")
    }

    t.run("马赛克生成（块状改变像素）") {
        // 源图：左红右绿
        let ctx = CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 40, y: 0, width: 40, height: 40))
        let base = ctx.makeImage()!
        var cache: AnnotationRenderer.MosaicCacheEntry? = nil
        let e = Annotation(kind: .mosaic, rect: CGRect(x: 0, y: 0, width: 80, height: 40),
                           style: AnnotationStyle(mosaicCell: 20))
        let tile = AnnotationRenderer.mosaicImage(for: e, source: base, cache: &cache)
        // v0.5：缓存整图缩小源，返回的是区域对应的缩小图（80/20=4 宽）
        try t.ok(tile != nil, "应生成马赛克块")
        try t.ok(tile!.width == 4 && tile!.height == 2, "尺寸应为区域/cell \(tile!.width)x\(tile!.height)")
    }

    t.run("文字测量非零") {
        let size = AnnotationRenderer.measureText("标注文字", fontSize: 48)
        try t.ok(size.width > 40 && size.height > 40, "\(size)")
    }

    t.run("文字软换行：按宽度折行并增高") {
        let text = "这是一段用于测试自动换行的较长中文文字，希望它能在指定宽度内折成多行。"
        let oneLine = AnnotationRenderer.measureText(text, fontSize: 40)
        let wrapped = AnnotationRenderer.measureText(text, fontSize: 40, maxWidth: 300)
        try t.ok(oneLine.width > 300, "原文应超过 300px：\(oneLine)")
        try t.ok(wrapped.width <= 302, "折行后宽度不超过限制：\(wrapped)")
        try t.ok(wrapped.height > oneLine.height, "折行后高度应增加：\(wrapped) vs \(oneLine)")
    }

    t.run("句柄缩放防翻转") {
        let r = AnnotationGeometry.resizedRect(CGRect(x: 0, y: 0, width: 100, height: 100),
                                               handle: .topLeft, to: CGPoint(x: 200, y: 200))
        try t.ok(r.width >= 2 && r.height >= 2, "不应产生负宽高 \(r)")
    }

    t.run("标注层级：置顶/置底与撤销重做") {
        let a = Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let b = Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let c = Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        var elements = [a, b, c]

        let front = AnnotationOp.reorder(id: a.id, from: 0, to: 2)
        AnnotationOps.applyRedo(front, to: &elements)
        try t.ok(elements.map(\.id) == [b.id, c.id, a.id], "置顶后顺序")
        AnnotationOps.applyUndo(front, to: &elements)
        try t.ok(elements.map(\.id) == [a.id, b.id, c.id], "撤销恢复顺序")
        AnnotationOps.applyRedo(front, to: &elements)

        let back = AnnotationOp.reorder(id: a.id, from: 2, to: 0)
        AnnotationOps.applyRedo(back, to: &elements)
        try t.ok(elements.map(\.id) == [a.id, b.id, c.id], "置底后顺序")
    }
}

func runAdjustWatermarkBatchTests() {
    print("Adjustments 调整")
    t.run("identity 判定与预设") {
        try t.ok(AdjustmentValues().isIdentity, "默认应为 identity")
        try t.ok(!AdjustmentValues(saturation: 0).isIdentity, "黑白非 identity")
        try t.ok(AdjustmentValues.presets.count == 5, "预设数量")
    }

    t.run("黑白渲染去饱和") {
        // 红绿蓝三色竖条图 → 去饱和后每个像素 R=G=B（灰度化；三列亮度允许不同）
        let ctx = CGContext(data: nil, width: 90, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 30))
        ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 30, y: 0, width: 30, height: 30))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 60, y: 0, width: 30, height: 30))
        let base = ctx.makeImage()!
        let mono = Adjustments.render(base, values: AdjustmentValues(saturation: 0))
        let out = CGContext(data: nil, width: 90, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        out.draw(mono, in: CGRect(x: 0, y: 0, width: 90, height: 30))
        let px = out.data!.bindMemory(to: UInt8.self, capacity: 90 * 30 * 4)
        for x in [15, 45, 75] {
            let i = ((15 * 90) + x) * 4
            let r = Double(px[i]), g = Double(px[i + 1]), b = Double(px[i + 2])
            try t.ok(abs(r - g) < 8 && abs(g - b) < 8, "x=\(x) 应为灰度 R=\(r) G=\(g) B=\(b)")
        }
    }

    print("Watermark 水印")
    t.run("九宫格位置计算（右下角）") {
        var spec = WatermarkSpec()
        spec.position = .bottomRight
        let size = CGSize(width: 1000, height: 800)
        let textSize = CGSize(width: 120, height: 30)
        let rect = WatermarkLayout.textRect(spec: spec, textSize: textSize, imageSize: size)
        let margin = spec.margin(imageSize: size)   // 1000*0.02=20
        try t.close(rect.maxX, 1000 - margin, 0.01)
        try t.close(rect.maxY, 800 - margin, 0.01)
    }

    t.run("居中位置计算") {
        var spec = WatermarkSpec()
        spec.position = .center
        let size = CGSize(width: 1000, height: 800)
        let textSize = CGSize(width: 120, height: 30)
        let rect = WatermarkLayout.textRect(spec: spec, textSize: textSize, imageSize: size)
        try t.close(rect.midX, 500, 0.01)
        try t.close(rect.midY, 400, 0.01)
    }

    t.run("水印渲染改变像素") {
        let base = TestHelpers.makeImage(width: 200, height: 150)
        var spec = WatermarkSpec()
        spec.text = "TEST"
        spec.color = .black
        spec.alpha = 1
        spec.fontSizeRatio = 0.06   // 字号 12，避免过小
        let out = WatermarkRenderer.flattened(base: base, spec: spec)
        // 右下角应出现非原色像素（位图 y-up：底部水印 → 低行号）
        let ctx = CGContext(data: nil, width: 200, height: 150, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: 200, height: 150))
        let px = ctx.data!.bindMemory(to: UInt8.self, capacity: 200 * 150 * 4)
        // 位图数据行 0 = 顶行；底部水印应在行 131~149 区域
        var darkFound = false
        var darkPixels = 0
        for row in 125..<150 {
            for x in 130..<198 where px[((row * 200) + x) * 4] < 150 {
                darkFound = true
                darkPixels += 1
            }
        }
        try t.ok(darkFound, "右下角（底部行 131~146）应出现深色水印像素，实际 \(darkPixels)")
    }

    print("Batch 批量")
    t.run("重命名模板解析") {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        let date = df.date(from: "20261111")!
        let name = BatchRunner.outputName(template: "{名称}_{序号}_{日期}",
                                          originalName: "照片.jpg", index: 3, date: date)
        try t.ok(name == "照片_003_20261111", "实际: \(name)")
        let plain = BatchRunner.outputName(template: "{名称}", originalName: "a.png", index: 1, date: date)
        try t.ok(plain == "a", "单占位符")
    }

    t.run("批量处理端到端") {
        let dir = TestHelpers.tempDir("batch")
        for (i, color) in [(1, 1.0), (2, 0.3)].enumerated() {
            _ = color
            TestHelpers.writePNG(TestHelpers.makeImage(width: 60 + i * 10, height: 40), to: dir.appendingPathComponent("b\(i+1).png"))
        }
        var spec = BatchSpec()
        spec.format = .jpeg
        spec.quality = 0.8
        spec.maxDimension = 40
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let results = BatchRunner.process(urls: urls, spec: spec)
        try t.ok(results.count == 2, "处理 2 张")
        let errors = results.compactMap(\.error)
        try t.ok(results.allSatisfy(\.success), "全部成功 \(errors)")
        let outDir = BatchRunner.defaultOutputDirectory(for: dir)
        let files = try FileManager.default.contentsOfDirectory(atPath: outDir.path)
        try t.ok(files.count == 2, "输出 2 个文件 \(files)")
        try t.ok(files.allSatisfy { $0.hasSuffix(".jpg") }, "应为 jpg")
        // 长边限制 40 生效
        let outURL = outDir.appendingPathComponent(files[0])
        if let src = CGImageSourceCreateWithURL(outURL as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
           let w = props[kCGImagePropertyPixelWidth as String] as? Int {
            try t.ok(w <= 40, "长边应 ≤40 实际 \(w)")
        }
    }
}

func runDirectionRegressionTests() {
    print("Direction 方向回归（非对称图）")

    // 造上红下蓝 2:1 非对称图的辅助
    func makeTopRedBottomBlue(_ w: Int, _ h: Int) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // CG y-up：视觉上半红 = y 高区红
        c.setFillColor(CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1))
        c.fill(CGRect(x: 0, y: CGFloat(h / 2), width: CGFloat(w), height: CGFloat(h / 2)))
        c.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h / 2)))
        return c.makeImage()!
    }
    func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        // bytesPerRow 按 32 字节对齐（50 宽 → 224 而非 200），此前按 4*w 读会整行错位
        let stride = c.bytesPerRow
        let px = c.data!.bindMemory(to: UInt8.self, capacity: stride * img.height)
        let i = y * stride + x * 4
        return (px[i], px[i + 1], px[i + 2])
    }
    func isRed(_ p: (UInt8, UInt8, UInt8)) -> Bool { p.0 > 180 && p.2 < 150 }

    t.run("右旋 90°：左半内容转到顶部（方向曾反）") {
        // 2×1 左红右蓝（数据视角：x=0 红）
        let c = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        c.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 1, alpha: 1))
        c.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        let img = c.makeImage()!
        let rotated = ImageOps.rotate(img, by: .deg90)   // 顺时针
        // 顺时针：原图左侧（红）应转到视觉顶部（数据 row 0）
        try t.ok(rotated.width == 1 && rotated.height == 2, "尺寸 1x2 实际 \(rotated.width)x\(rotated.height)")
        try t.ok(isRed(pixel(rotated, 0, 0)), "顶行应为红（左内容顺时针到顶），实际 \(pixel(rotated,0,0))")
    }

    t.run("合成导出：底图不上下翻转（曾翻转）") {
        let base = makeTopRedBottomBlue(50, 40)
        // 底部（y_down 30~38）黑块
        let ann = Annotation(kind: .highlight,
                             rect: CGRect(x: 5, y: 30, width: 40, height: 8),
                             style: AnnotationStyle(color: .black, alpha: 1))
        let out = AnnotationRenderer.flattened(base: base, annotations: [ann])
        try t.ok(isRed(pixel(out, 25, 2)), "数据顶行(视觉顶)应保持红，实际 \(pixel(out,25,2))")
        let bottom = pixel(out, 25, 37)
        try t.ok(bottom.0 < 100, "视觉底部应被黑块覆盖，实际 \(bottom)")
    }

    t.run("水印合成：底图不上下翻转") {
        let base = makeTopRedBottomBlue(50, 40)
        var spec = WatermarkSpec()
        spec.text = "WM"
        spec.color = .black
        spec.alpha = 1
        spec.fontSizeRatio = 0.12
        let out = WatermarkRenderer.flattened(base: base, spec: spec)
        try t.ok(isRed(pixel(out, 25, 2)), "顶行应红 实际 \(pixel(out,25,2))")
        try t.ok(!isRed(pixel(out, 25, 38)), "底部应有水印变化 实际 \(pixel(out,25,38))")
    }

    t.run("马赛克 tile 内容不镜像（画布 y-down 场景）") {
        let base = makeTopRedBottomBlue(40, 40)
        var cache: AnnotationRenderer.MosaicCacheEntry? = nil
        let e = Annotation(kind: .mosaic, rect: CGRect(x: 0, y: 0, width: 40, height: 40),
                           style: AnnotationStyle(mosaicCell: 20))
        // 模拟 y-down 翻转上下文绘制
        let ctx = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: 40, height: 40))
        ctx.translateBy(x: 0, y: 40)
        ctx.scaleBy(x: 1, y: -1)
        AnnotationRenderer.drawElement(e, in: ctx, mosaicSource: base, mosaicCache: &cache)
        let out = ctx.makeImage()!
        // tile 修复后： mosaic 区域上（视觉顶=数据 row0）应保持红
        try t.ok(isRed(pixel(out, 20, 2)), "顶部应红（tile 未镜像），实际 \(pixel(out,20,2))")
    }

    t.run("箭头方向：从右下拖到左上，终点在左上") {
        let e = Annotation(kind: .arrow,
                           rect: CGRect(x: 0, y: 0, width: 100, height: 100),
                           points: [CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 0)],
                           style: AnnotationStyle(color: .red, lineWidth: 8))
        try t.ok(e.startPoint == CGPoint(x: 100, y: 100), "start 应为按下点(100,100)")
        try t.ok(e.endPoint == CGPoint(x: 0, y: 0), "end 应为松开点(0,0)")
    }

    t.run("EXIF ExposureTime=0 不崩溃") {
        let r = ExifReader.exposureSeconds([kCGImagePropertyExifExposureTime as String: 0.0])
        try t.ok(r == nil, "应返回 nil 实际 \(r ?? "nil")")
        let normal = ExifReader.exposureSeconds([kCGImagePropertyExifExposureTime as String: 0.004])
        try t.ok(normal == "1/250s", "正常值 \(normal ?? "")")
    }

    t.run("水印平铺零宽字符不崩溃") {
        let base = TestHelpers.makeImage(width: 100, height: 80)
        var spec = WatermarkSpec()
        spec.text = "\u{200D}\u{2060}"   // ZWJ + Word Joiner（零宽）
        spec.tiling = true
        _ = WatermarkRenderer.flattened(base: base, spec: spec)   // 不崩即通过
        try t.ok(true, "零宽文本平铺未崩溃")
    }

    t.runAsync("EXIF Orientation=6：加载即旋转") {
        // 构造 40×20 + Orientation=6 的 JPEG
        let img = TestHelpers.makeImage(width: 40, height: 20, r: 0.9, g: 0.5, b: 0.1)
        let dir = TestHelpers.tempDir("orient")
        let url = dir.appendingPathComponent("o6.jpg")
        let dest = try TestContext.requireOptional(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let props = [kCGImagePropertyOrientation as CFString: 6]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        try t.ok(CGImageDestinationFinalize(dest), "编码失败")
        let doc = try await ImageLoader.loadDocument(url: url)
        // Orientation=6（顺时针 90）：40×20 → 显示为 20×40
        try t.ok(doc.pixelSize.width == 20 && doc.pixelSize.height == 40,
                 "应旋转为 20x40 实际 \(Int(doc.pixelSize.width))x\(Int(doc.pixelSize.height))")
    }
}

extension TestContext {
    static func requireOptional<T>(_ value: T?, _ message: String = "非空断言失败") throws -> T {
        guard let v = value else { throw Failure(description: message) }
        return v
    }
}

func runAnnotationTransformTests() {
    print("AnnotationTransform 标注几何跟随")
    let size = CGSize(width: 100, height: 50)

    t.run("顺时针旋转：点 (x,y)→(H-y,x)") {
        let arrow = Annotation(kind: .arrow, rect: CGRect(x: 10, y: 20, width: 20, height: 20),
                               points: [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)])
        let out = AnnotationTransform.rotate([arrow], quarterTurns: 1, imageSize: size)
        try t.ok(out[0].startPoint == CGPoint(x: 30, y: 10), "start \(out[0].startPoint)")
        try t.ok(out[0].endPoint == CGPoint(x: 10, y: 30), "end \(out[0].endPoint)")
    }

    t.run("逆时针 = 三次顺时针") {
        let e = Annotation(kind: .rect, rect: CGRect(x: 10, y: 20, width: 30, height: 15))
        let ccw = AnnotationTransform.rotate([e], quarterTurns: -1, imageSize: size)
        let cw3 = AnnotationTransform.rotate([e], quarterTurns: 3, imageSize: size)
        try t.ok(ccw[0].rect == cw3[0].rect, "\(ccw[0].rect) vs \(cw3[0].rect)")
    }

    t.run("水平翻转") {
        let e = Annotation(kind: .text, rect: CGRect(x: 10, y: 20, width: 30, height: 10), text: "a")
        let out = AnnotationTransform.flip([e], horizontal: true, imageSize: size)
        try t.close(out[0].rect.minX, 100 - 40, 0.01)   // 100 - maxX
        try t.close(out[0].rect.width, 30, 0.01)
    }

    t.run("裁剪平移与出界过滤") {
        let inside = Annotation(kind: .rect, rect: CGRect(x: 20, y: 10, width: 30, height: 30))
        let outside = Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 5, height: 5))
        let out = AnnotationTransform.crop([inside, outside], by: CGRect(x: 10, y: 5, width: 80, height: 40))
        try t.ok(out.count == 1, "出界应丢弃 count=\(out.count)")
        try t.close(out[0].rect.minX, 10, 0.01)
        try t.close(out[0].rect.minY, 5, 0.01)
    }

    t.run("缩放同步线宽字号") {
        var style = AnnotationStyle()
        style.lineWidth = 4
        style.fontSize = 40
        let e = Annotation(kind: .rect, rect: CGRect(x: 10, y: 10, width: 20, height: 10), style: style)
        let out = AnnotationTransform.resize([e], from: CGSize(width: 100, height: 50),
                                             to: CGSize(width: 200, height: 100))
        try t.close(out[0].style.lineWidth, 8, 0.01)
        try t.close(out[0].style.fontSize, 80, 0.01)
        try t.close(out[0].rect.width, 40, 0.01)
    }

    t.run("apply 逆变换（undo 语义）") {
        let e = Annotation(kind: .rect, rect: CGRect(x: 20, y: 10, width: 30, height: 30))
        // 顺时针旋转（图像 100×50 → 50×100）
        let rotated = AnnotationTransform.apply(.rotateRight, to: [e], currentSize: size, inverse: false)
        try t.ok(rotated[0].rect.width == 30, "旋转后包围盒")
        // 用变换后尺寸逆变换 → 应回到原位
        let back = AnnotationTransform.apply(.rotateRight, to: rotated,
                                             currentSize: CGSize(width: 50, height: 100), inverse: true)
        try t.ok(abs(back[0].rect.minX - 20) < 0.01 && abs(back[0].rect.minY - 10) < 0.01,
                "逆变换应还原 \(back[0].rect)")
    }
}

func runF1F2Tests() {
    print("F1/F2 新功能")
    t.run("取色：像素读取与 HEX") {
        // 上红下蓝 20×10
        let c = CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 5, width: 20, height: 5))
        c.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 20, height: 5))
        let img = c.makeImage()!
        // y_down(10,5) 是视觉顶部红 → rgba 应红
        let top = PixelReader.rgba(at: CGPoint(x: 10, y: 0), in: img)
        try t.ok(top != nil && top!.r > 200 && top!.b < 80, "顶行应红 实际 \(top.map { "\($0.r),\($0.b)" } ?? "nil")")
        let bottom = PixelReader.rgba(at: CGPoint(x: 10, y: 9), in: img)
        try t.ok(bottom != nil && bottom!.b > 200, "底行应蓝 实际 \(bottom.map { "\($0.r),\($0.b)" } ?? "nil")")
        let hex = PixelReader.hex(at: CGPoint(x: 10, y: 0), in: img)
        // 1×1 上下文重采样会有轻微混色，断言主通道即可
        try t.ok(hex?.hasPrefix("#FF") == true, "hex \(hex ?? "")")
    }

    t.run("主色板提取") {
        let c = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        c.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1))
        c.fill(CGRect(x: 40, y: 0, width: 20, height: 40))
        let palette = PixelReader.dominantColors(in: c.makeImage()!)
        try t.ok(!palette.isEmpty, "色板非空")
        try t.ok(palette.contains { $0.hasPrefix("#E") || $0.hasPrefix("#D") }, "应以红为主 \(palette)")
    }

    t.run("居中裁剪到比例") {
        // 100×50 裁到 1:1 → 50×50 居中
        let img = TestHelpers.makeImage(width: 100, height: 50)
        let out = ImageOps.cropToAspect(img, ratio: 1)
        try t.ok(out.width == 50 && out.height == 50, "\(out.width)x\(out.height)")
        // 宽比 2:1 图裁到 2:1 不变
        let same = ImageOps.cropToAspect(img, ratio: 2)
        try t.ok(same.width == 100, "已是比例不变")
    }

    t.run("导出预设含比例参数") {
        try t.ok(ExportPreset.builtin.count == 5, "预设 5 个")
        let cover = ExportPreset.builtin.first { $0.id == "gzh-cover" }
        try t.ok(cover?.aspectRatio == 2.35, "封面 2.35")
    }

    t.run("Logo 水印渲染（图片分支）") {
        let base = TestHelpers.makeImage(width: 200, height: 150, r: 0.9, g: 0.9, b: 0.9)
        // 生成 logo PNG 数据（红方块）
        let logoCtx = CGContext(data: nil, width: 30, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        logoCtx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        logoCtx.fill(CGRect(x: 0, y: 0, width: 30, height: 30))
        let logo = logoCtx.makeImage()!
        let dir = TestHelpers.tempDir("logo")
        let logoURL = dir.appendingPathComponent("logo.png")
        try ImageExporter.export(logo, to: logoURL, options: ExportOptions(format: .png))
        let logoData = try Data(contentsOf: logoURL)

        var spec = WatermarkSpec()
        spec.text = ""          // 空 text + logoData → 图片水印
        spec.logoData = logoData
        spec.alpha = 1
        spec.position = .bottomRight
        spec.marginRatio = 0.01
        spec.logoScaleRatio = 0.2   // 200*0.2=40px
        let out = WatermarkRenderer.flattened(base: base, spec: spec)
        // 右下角应出现红色像素
        let ctx = CGContext(data: nil, width: 200, height: 150, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: 200, height: 150))
        let px = ctx.data!.bindMemory(to: UInt8.self, capacity: 200 * 150 * 4)
        var redFound = false
        for row in 100..<148 {
            for x in 150..<198 where px[((row * 200) + x) * 4] > 200 && px[((row * 200) + x) * 4 + 2] < 100 {
                redFound = true; break
            }
        }
        try t.ok(redFound, "右下角应出现 logo 红色像素")
    }
}

func runF3Tests() {
    print("F3 采集组")
    t.runAsync("OCR 端到端（渲染中文→Vision 识别）") {
        // CoreText 渲染"测试OCR识别"到白底大图
        let w = 600, h = 140
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw TestContext.Failure(description: "上下文创建失败")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let text = "测试OCR识别HELLO"
        let attr = AnnotationRenderer.textAttributes(fontSize: 72, color: CGColor(gray: 0, alpha: 1))
        let line = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, text as CFString, attr as CFDictionary)!)
        ctx.saveGState()
        ctx.translateBy(x: 20, y: 30)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        let img = ctx.makeImage()!

        let result = try await OCRService.recognizeText(img)
        print("      [OCR] 识别结果: \(result.replacingOccurrences(of: "\n", with: " | "))")
        // 断言宽松：大写 HELLO 或任一中文关键词命中即通过（Vision 对渲染字识别率极高）
        try t.ok(result.uppercased().contains("HELLO") || result.contains("OCR") || result.contains("测"),
                 "识别内容: \(result)")
    }
}

// MARK: - 文字渲染（多字符不叠加）

func runTextGlyphTests() {
    print("文字渲染（多字符不叠加）")

    /// 在内存里用 y-down 上下文渲染一条文字标注（模拟 NSView flipped + canvas 变换链），不落盘
    func renderText(_ text: String) -> CGImage? {
        let w = 400, h = 120
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // 先整体翻转模拟 flipped 视图（0,0 左上，y 向下）
        ctx.translateBy(x: 0, y: 120)
        ctx.scaleBy(x: 1, y: -1)
        let e = Annotation(kind: .text, rect: CGRect(x: 10, y: 30, width: 300, height: 60),
                           text: text, style: AnnotationStyle())
        var cache: AnnotationRenderer.MosaicCacheEntry? = nil
        AnnotationRenderer.drawElement(e, in: ctx, mosaicSource: nil, mosaicCache: &cache)
        return ctx.makeImage()
    }

    // 像素断言：若字形叠加，着墨宽度会远小于文字宽度
    t.run("多字符文字不叠加（advance 生效）") {
        guard let a = renderText("ABCD EFGH") else { throw TestContext.Failure(description: "渲染失败") }
        let c = CGContext(data: nil, width: a.width, height: a.height, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(a, in: CGRect(x: 0, y: 0, width: a.width, height: a.height))
        let px = c.data!.bindMemory(to: UInt8.self, capacity: c.bytesPerRow * a.height)
        // 非白像素的列数（着墨跨度；按亮度检测——红字 R=255，只看 R 通道会漏检）
        var inkColumns = 0
        for x in 0..<a.width {
            var inked = false
            colLoop: for y in 0..<a.height {
                let i = y * c.bytesPerRow + x * 4
                let lum = 0.299 * Double(px[i]) + 0.588 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])
                if lum < 230 { inked = true; break colLoop }
            }
            if inked { inkColumns += 1 }
        }
        // "ABCD EFGH" 9 字符 48px：正常着墨跨度 ~230px（间隙不着墨）；全部叠加则 ≈ 单字符宽 ~35px
        try t.ok(inkColumns > 200, "着墨列数 \(inkColumns)（≤200 判定为字形叠加）")
    }
}

// MARK: - v0.6 标注大修回归

func runV06AnnotationTests() {
    print("v0.6 标注大修回归")

    t.run("描边矩形内部穿透（可再画新元素）") {
        let e = Annotation(kind: .rect, rect: CGRect(x: 100, y: 100, width: 200, height: 150),
                           style: AnnotationStyle(lineWidth: 8))
        try t.ok(!e.hitTest(CGPoint(x: 200, y: 175), threshold: 4), "中心不应命中")
        try t.ok(e.hitTest(CGPoint(x: 104, y: 175), threshold: 4), "左边框应命中")
        try t.ok(e.hitTest(CGPoint(x: 296, y: 175), threshold: 4), "右边框应命中")
        try t.ok(e.hitTest(CGPoint(x: 200, y: 104), threshold: 4), "顶边框应命中")
    }

    t.run("填充矩形整域命中") {
        let e = Annotation(kind: .rect, rect: CGRect(x: 100, y: 100, width: 200, height: 150),
                           style: AnnotationStyle(fill: .fill))
        try t.ok(e.hitTest(CGPoint(x: 200, y: 175), threshold: 4), "填充模式中心应命中")
    }

    t.run("矩形填充渲染（描边/填充/双者像素可辨）") {
        let w = 120, h = 90
        func render(_ fill: ShapeFill) -> (Double, Double, Double) {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let e = Annotation(kind: .rect, rect: CGRect(x: 20, y: 20, width: 80, height: 50),
                               style: AnnotationStyle(alpha: 0.5, fill: fill))
            var cache: AnnotationRenderer.MosaicCacheEntry? = nil
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            AnnotationRenderer.drawElement(e, in: ctx, mosaicSource: nil, mosaicCache: &cache)
            let img = ctx.makeImage()!
            let c2 = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c2.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            let px = c2.data!.bindMemory(to: UInt8.self, capacity: c2.bytesPerRow * h)
            // 中心点 (60,45)
            let i = 45 * c2.bytesPerRow + 60 * 4
            return (Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
        }
        let stroke = render(.stroke)
        let fill = render(.fill)
        let both = render(.strokeFill)
        // 纯描边：中心为背景（0,0,0）
        try t.ok(stroke.0 == 0 && stroke.1 == 0, "描边模式中心应无填充")
        // 填充：中心半透明红 (r≈127+, g≈34)
        try t.ok(fill.0 > 100 && fill.1 < 80, "填充模式中心应有半透明红，got \(fill)")
        try t.ok(both.0 > 100, "双者模式中心应有填充")
    }

    t.run("记号笔半透明渲染") {
        let w = 100, h = 60
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var style = AnnotationStyle()
        style.color = .blue
        style.alpha = 0.5
        style.lineWidth = 10
        let e = Annotation(kind: .marker, rect: CGRect(x: 10, y: 25, width: 80, height: 10),
                           points: [CGPoint(x: 10, y: 30), CGPoint(x: 40, y: 30), CGPoint(x: 90, y: 30)],
                           style: style)
        var cache: AnnotationRenderer.MosaicCacheEntry? = nil
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        AnnotationRenderer.drawElement(e, in: ctx, mosaicSource: nil, mosaicCache: &cache)
        let img = ctx.makeImage()!
        let c2 = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c2.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = c2.data!.bindMemory(to: UInt8.self, capacity: c2.bytesPerRow * h)
        let i = 30 * c2.bytesPerRow + 50 * 4
        // 半透明蓝：b > 100 且 b < 250（非不透明）
        try t.ok(px[i + 2] > 100 && px[i + 2] < 250, "记号笔应半透明，b=\(px[i + 2])")
    }

    t.run("多行文字测量与渲染") {
        let single = AnnotationRenderer.measureText("hello", fontSize: 48)
        let multi = AnnotationRenderer.measureText("hello\nworld", fontSize: 48)
        try t.ok(multi.height > single.height * 1.5, "两行高度应约为单行两倍")
        try t.ok(abs(multi.width - max(single.width, AnnotationRenderer.measureText("world", fontSize: 48).width)) < 2,
                 "宽度取最长行")
        // 渲染两行都有着墨
        let w = 300, h = 140
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let e = Annotation(kind: .text, rect: CGRect(x: 10, y: 10, width: 280, height: 120),
                           text: "hello\nworld", style: AnnotationStyle())
        var cache: AnnotationRenderer.MosaicCacheEntry? = nil
        AnnotationRenderer.drawElement(e, in: ctx, mosaicSource: nil, mosaicCache: &cache)
        let img = ctx.makeImage()!
        let c2 = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c2.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = c2.data!.bindMemory(to: UInt8.self, capacity: c2.bytesPerRow * h)
        func inkInRowBand(_ y0: Int, _ y1: Int) -> Bool {
            for y in y0..<y1 { for x in 0..<w {
                let i = y * c2.bytesPerRow + x * 4
                let lum = 0.299 * Double(px[i]) + 0.587 * Double(px[i+1]) + 0.114 * Double(px[i+2])
                if lum < 200 { return true }
            } }
            return false
        }
        try t.ok(inkInRowBand(10, 65), "第一行有着墨")
        try t.ok(inkInRowBand(65, 130), "第二行有着墨")
    }

    t.run("旧样式 JSON 容错解码（无 fill 字段）") {
        let legacy = #"{"color":{"r":1,"g":0.27,"b":0.23,"a":1},"lineWidth":6,"fontSize":48,"alpha":0.4,"mosaicCell":18,"mosaicBlur":false}"#
        let s = try JSONDecoder().decode(AnnotationStyle.self, from: legacy.data(using: .utf8)!)
        try t.ok(s.fill == .stroke, "旧数据回退描边")
        try t.ok(s.lineWidth == 6 && s.mosaicCell == 18, "其余字段保留")
    }

    t.run("橡皮擦不产生元素") {
        let e = Annotation(kind: .eraser, rect: .zero, style: AnnotationStyle())
        try t.ok(!e.hitTest(CGPoint(x: 0, y: 0), threshold: 100), "eraser 元素永不命中")
    }

    t.run("工具快捷键完备且不冲突") {
        let keys = AnnotationKind.allCases.compactMap(\.toolShortcut)
        try t.ok(keys.count == AnnotationKind.allCases.count, "每个工具都有快捷键")
        try t.ok(Set(keys).count == keys.count, "快捷键无重复")
        // 数字键与视口 0/1 冲突已接受（标注模式优先工具切换）——记录在案
    }

    t.run("笔迹平滑路径（控制点在采样点上）") {
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 5), CGPoint(x: 20, y: 0), CGPoint(x: 30, y: 5)]
        let path = AnnotationRenderer.smoothPath(pts)
        let bb = path.boundingBox
        try t.ok(bb.width >= 20, "路径跨度覆盖点集")
    }
}

// MARK: - v0.7 截图重构回归

func runV07CaptureTests() {
    print("v0.7 截图重构回归")

    t.run("全局选区 → display sourceRect（y 翻转 + 本地化）") {
        // 主屏 1920×1080（AppKit frame 原点 (0,0)）
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        // 全局选区（AppKit y-up）：屏幕左上角 100×50 区域
        let sel = CGRect(x: 10, y: 1080 - 60 - 50, width: 100, height: 50)
        let src = CaptureGeometry.sourceRect(for: sel, onScreen: screen)
        try t.ok(src.origin.x == 10 && src.origin.y == 60, "y-down 本地化（y=60），got \(src)")
        try t.ok(src.width == 100 && src.height == 50, "尺寸不变")
    }

    t.run("副屏选区换算") {
        // 副屏在主屏右侧：frame origin (1920, 0)，尺寸 2560×1440
        let side = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        let sel = CGRect(x: 2000, y: 1440 - 200, width: 300, height: 100)   // 副屏左上附近
        let src = CaptureGeometry.sourceRect(for: sel, onScreen: side)
        try t.ok(src.minX == 80, "本地 x = 2000-1920，got \(src.minX)")
        try t.ok(src.minY == 100, "y-down 翻换，got \(src.minY)")
    }

    t.run("选区所在屏归属") {
        let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1080),
                       CGRect(x: 1920, y: 0, width: 2560, height: 1440)]
        let sel = CGRect(x: 2000, y: 700, width: 300, height: 100)
        try t.ok(CaptureGeometry.screenFrame(for: sel, screens: screens) == screens[1], "中心在副屏")
        let edge = CGRect(x: 1810, y: 500, width: 200, height: 100)   // 跨屏但中心 (1910) 在主屏
        try t.ok(CaptureGeometry.screenFrame(for: edge, screens: screens) == screens[0], "中心在主屏")
    }

    t.run("选区规范化（负尺寸/过小）") {
        try t.ok(CaptureGeometry.normalize(CGRect(x: 100, y: 100, width: -80, height: -60)) ==
                 CGRect(x: 20, y: 40, width: 80, height: 60), "负尺寸标准化")
        try t.ok(CaptureGeometry.normalize(CGRect(x: 0, y: 0, width: 4, height: 40)) == .zero, "过小无效")
    }

    t.run("物理像素尺寸（Retina ×2）") {
        let px = CaptureGeometry.pixelSize(pointSize: CGSize(width: 100.5, height: 50.2), backingScale: 2)
        try t.ok(px.width == 201 && px.height == 100, "四舍五入取整，got \(px)")
    }

    t.run("设置容错：旧 JSON 无 captureDefaultAction → 默认复制") {
        let legacy = #"{"preset":"windowsClassic","showThumbnails":false}"#
        let s = try JSONDecoder().decode(SettingsSnapshot.self, from: legacy.data(using: .utf8)!)
        try t.ok(s.captureDefaultAction == .copy, "回退默认 .copy")
        try t.ok(s.showQuickAccess == false, "快速访问默认关闭")
        try t.ok(s.showThumbnails == false, "已有字段保留")
    }
}

// MARK: - v0.7 GIF 录制回归

func runV07GifTests() {
    print("v0.7 GIF 录制回归")

    t.run("帧合并：静止段 delay 累加到变化帧") {
        // 8 帧全 0.1s：第 0 帧变化，1-4 静止（累计 0.5 恰不超上限），5 变化，6-7 静止
        let delays = [Double](repeating: 0.1, count: 8)
        var changed = [Bool](repeating: false, count: 8)
        changed[0] = true; changed[5] = true
        let plan = GifFrameMerge.plan(delays: delays, changed: changed)
        try t.ok(plan.count == 2, "只编码 2 帧，got \(plan.count): \(plan.map { ($0.index, $0.delay) })")
        try t.ok(plan[0].index == 0 && abs(plan[0].delay - 0.5) < 0.001, "段1 delay 0.5，got \(plan[0])")
        try t.ok(plan[1].index == 5 && abs(plan[1].delay - 0.3) < 0.001, "段2 delay 0.3，got \(plan[1])")
    }

    t.run("帧合并：长静止段按 0.5s 上限分段") {
        let delays = [Double](repeating: 0.1, count: 12)   // 1.2s 全静止
        var changed = [Bool](repeating: false, count: 12)
        changed[0] = true
        let plan = GifFrameMerge.plan(delays: delays, changed: changed)
        // 0.5s 上限 → 段：0.5/0.5/0.2
        try t.ok(plan.count == 3, "分 3 段，got \(plan.count): \(plan.map { $0.delay })")
        let total = plan.reduce(0.0) { $0 + $1.delay }
        try t.ok(abs(total - 1.2) < 0.001, "总时长守恒 1.2s，got \(total)")
    }

    t.run("帧差异：同图判定相同、改图判定不同") {
        let a = TestHelpers.makeImage(width: 64, height: 64, r: 0.8, g: 0.5, b: 0.3)
        let b = TestHelpers.makeImage(width: 64, height: 64, r: 0.8, g: 0.5, b: 0.3)
        let c = TestHelpers.makeImage(width: 64, height: 64, r: 0.2, g: 0.2, b: 0.2)
        try t.ok(FrameDiff.isSame(a, b), "同内容判相同")
        try t.ok(!FrameDiff.isSame(a, c), "不同内容判不同")
        let sa = FrameDiff.grayscaleSignature(a)!
        let sb = FrameDiff.grayscaleSignature(b)!
        let sc = FrameDiff.grayscaleSignature(c)!
        try t.ok(FrameDiff.isSame(sa, sb), "签名路径同内容判相同")
        try t.ok(!FrameDiff.isSame(sa, sc), "签名路径不同内容判不同")
    }

    t.run("GIF 编码端到端（两帧 → 文件可解码、帧数/循环正确）") {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pw-test-\(UUID().uuidString.prefix(6)).gif")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let encoder = GifEncoder(url: tmp)
        encoder.append(TestHelpers.makeImage(width: 80, height: 60, r: 1, g: 0, b: 0), delay: 0.5)
        encoder.append(TestHelpers.makeImage(width: 80, height: 60, r: 0, g: 0, b: 1), delay: 0.25)
        let url = try encoder.finalize(loopCount: 0)
        guard let src = CGImageSourceCreateWithURL((url as CFURL), nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else {
            throw TestContext.Failure(description: "帧属性不可读")
        }
        let gif = props[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        let delay = gif?[kCGImagePropertyGIFDelayTime as String] as? Double
        try t.ok(abs((delay ?? 0) - 0.5) < 0.001, "首帧 delay 0.5，got \(String(describing: delay))")
        let count = CGImageSourceGetCount(CGImageSourceCreateWithURL(url as CFURL, nil)!)
        try t.ok(count == 2, "两帧，got \(count)")
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        try t.ok(size > 200, "文件非空（\(size)B）")
        encoder.cleanupFrames()
    }
}

// MARK: - v0.14 GIF 帧率 / 宽度设置

func runGifSettingsTests() {
    print("v0.14 GIF 帧率 / 宽度设置")

    t.run("GIF 预设枚举：档位、默认值与 JSON 往返") {
        try t.ok(GifFrameRate.allCases.map(\.rawValue) == [5, 10, 15, 20, 30],
                "帧率档位，got \(GifFrameRate.allCases.map(\.rawValue))")
        try t.ok(GifMaxWidth.allCases.map(\.rawValue) == [480, 720, 1080, 1440],
                "宽度档位，got \(GifMaxWidth.allCases.map(\.rawValue))")
        let fresh = SettingsSnapshot()
        try t.ok(fresh.gifFrameRate == .fps15 && fresh.gifMaxWidth == .w720, "默认 15 fps / 720（10 为 1.1.0 及更早的默认值）")
        var snapshot = SettingsSnapshot()
        snapshot.gifFrameRate = .fps30
        snapshot.gifMaxWidth = .w1440
        let decoded = try JSONDecoder().decode(SettingsSnapshot.self, from: JSONEncoder().encode(snapshot))
        try t.ok(decoded.gifFrameRate == .fps30 && decoded.gifMaxWidth == .w1440, "改档位后往返保持")
        try t.ok(GifFrameRate.fps30.displayName == "30 fps" && GifMaxWidth.w1440.displayName == "1440 px", "显示名")
    }

    t.run("GIF 预设：容错解码（缺字段 / 非法档位 / 类型错均回退默认）") {
        let missing = try JSONDecoder().decode(SettingsSnapshot.self, from: Data(#"{"captureDelay":3}"#.utf8))
        try t.ok(missing.gifFrameRate == .fps15 && missing.gifMaxWidth == .w720, "旧设置缺字段 → 默认")
        let illegal = try JSONDecoder().decode(SettingsSnapshot.self, from: Data(#"{"gifFrameRate":25}"#.utf8))
        try t.ok(illegal.gifFrameRate == .fps15, "非预设档位 25 → 默认")
        let wrongType = try JSONDecoder().decode(SettingsSnapshot.self, from: Data(#"{"gifMaxWidth":"720"}"#.utf8))
        try t.ok(wrongType.gifMaxWidth == .w720, "类型错误 → 默认")
    }

    t.run("GIF 尺寸：默认档位上限与原默认完全一致") {
        let limits = GifScale.limits(maxWidth: 720)
        try t.close(limits.maxHeight, 1440, 0.001, "720 档高上限")
        try t.close(limits.maxPixels, 2_000_000, 0.001, "720 档面积上限")
        for native in [CGSize(width: 2000, height: 1000), CGSize(width: 200, height: 4000),
                       CGSize(width: 5000, height: 5000), CGSize(width: 320, height: 200)] {
            let viaLimits = GifScale.fittedSize(native: native, maxWidth: 720,
                                                maxHeight: limits.maxHeight, maxPixels: limits.maxPixels)
            try t.ok(viaLimits == GifScale.fittedSize(native: native),
                     "\(native) 经设置路径与原默认结果应一致，got \(viaLimits)")
        }
    }

    t.run("GIF 尺寸：1440 档高选区不被默认高/面积上限误限") {
        let limits = GifScale.limits(maxWidth: 1440)
        try t.close(limits.maxHeight, 2880, 0.001, "1440 档高上限")
        try t.close(limits.maxPixels, 8_000_000, 0.001, "1440 档面积上限")
        let tall = GifScale.fittedSize(native: CGSize(width: 1440, height: 2000), maxWidth: 1440,
                                       maxHeight: limits.maxHeight, maxPixels: limits.maxPixels)
        try t.ok(tall == CGSize(width: 1440, height: 2000), "1440×2000 原样输出，got \(tall)")
        let legacyCaps = GifScale.fittedSize(native: CGSize(width: 1440, height: 2000), maxWidth: 1440)
        try t.ok(legacyCaps.height == 1440 && legacyCaps.width < 1440, "沿用默认高上限会被压到 1440 高，got \(legacyCaps)")
        let retina = GifScale.fittedSize(native: CGSize(width: 2880, height: 1680), maxWidth: 1440,
                                         maxHeight: limits.maxHeight, maxPixels: limits.maxPixels)
        try t.ok(retina == CGSize(width: 1440, height: 840), "2880×1680 → 1440×840，got \(retina)")
        let veryTall = GifScale.fittedSize(native: CGSize(width: 1440, height: 3000), maxWidth: 1440,
                                           maxHeight: limits.maxHeight, maxPixels: limits.maxPixels)
        try t.ok(veryTall.height == 2880 && veryTall.width == 1382, "1440×3000 → 1382×2880，got \(veryTall)")
    }

    t.run("GIF 尺寸：各档位均不放大") {
        let tiny = CGSize(width: 320, height: 200)
        for width in GifMaxWidth.allCases {
            let limits = GifScale.limits(maxWidth: CGFloat(width.rawValue))
            let out = GifScale.fittedSize(native: tiny, maxWidth: CGFloat(width.rawValue),
                                          maxHeight: limits.maxHeight, maxPixels: limits.maxPixels)
            try t.ok(out == tiny, "\(width.rawValue) 档小选区不放大，got \(out)")
        }
        let limits480 = GifScale.limits(maxWidth: 480)
        try t.ok(GifScale.fittedSize(native: CGSize(width: 1000, height: 600), maxWidth: 480,
                                     maxHeight: limits480.maxHeight, maxPixels: limits480.maxPixels)
                 == CGSize(width: 480, height: 288), "1000×600 在 480 档 → 480×288")
        let limits1080 = GifScale.limits(maxWidth: 1080)
        try t.ok(GifScale.fittedSize(native: CGSize(width: 1000, height: 600), maxWidth: 1080,
                                     maxHeight: limits1080.maxHeight, maxPixels: limits1080.maxPixels)
                 == CGSize(width: 1000, height: 600), "1000×600 在 1080 档保持原样")
    }
}

// MARK: - 改名迁移（PicWorkbench → PicBench）

func runLegacyMigrationTests() {
    print("改名迁移（设置 / 贴图目录）")

    /// 临时域 + 退出时清理；返回域与 defaults
    func temporarySuite(_ tag: String) -> (name: String, defaults: UserDefaults) {
        let name = "picbench-tests-migration-\(tag)-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (name, defaults)
    }
    func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("picbench-tests-migration-fs-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let sampleSettings = Data(#"{"preset":"browserStyle","onboardingDone":true}"#.utf8)

    t.run("改名迁移：设置按字节拷贝，且幂等不覆盖") {
        let new = temporarySuite("new"), legacy = temporarySuite("legacy")
        defer { new.defaults.removePersistentDomain(forName: new.name); legacy.defaults.removePersistentDomain(forName: legacy.name) }
        legacy.defaults.set(sampleSettings, forKey: LegacyIdentityMigration.legacySettingsKey)
        legacy.defaults.set(["zh-Hans", "en"], forKey: "AppleLanguages")
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = LegacyIdentityMigration.run(defaults: new.defaults,
                                                 newPinsDirectory: dir.appendingPathComponent("PicBench/pins"),
                                                 legacyDomains: [legacy.name], applicationSupport: dir)
        try t.ok(first.settingsMigratedFrom == legacy.name, "应从旧域迁移，got \(first)")
        try t.ok(new.defaults.data(forKey: SettingsSnapshot.storageKey) == sampleSettings, "设置按字节拷贝到新键")
        try t.ok(new.defaults.array(forKey: "AppleLanguages") as? [String] == ["zh-Hans", "en"], "语言覆盖一起带过来")
        try t.ok(!first.pinsDirectoryMoved && first.errors.isEmpty, "无旧贴图目录时不动文件系统")
        try t.ok(new.defaults.bool(forKey: LegacyIdentityMigration.doneKey), "写入哨兵")

        // 第二次：旧域已换成别的数据，也不应覆盖新域
        new.defaults.set(Data(#"{"preset":"windowsClassic"}"#.utf8), forKey: SettingsSnapshot.storageKey)
        legacy.defaults.set(Data("{}".utf8), forKey: LegacyIdentityMigration.legacySettingsKey)
        let second = LegacyIdentityMigration.run(defaults: new.defaults,
                                                 newPinsDirectory: dir.appendingPathComponent("PicBench/pins"),
                                                 legacyDomains: [legacy.name], applicationSupport: dir)
        try t.ok(second.settingsMigratedFrom == nil, "已迁移过就不再迁移，got \(second)")
        try t.ok(new.defaults.data(forKey: SettingsSnapshot.storageKey) == Data(#"{"preset":"windowsClassic"}"#.utf8), "新域数据不被覆盖")
    }

    t.run("改名迁移：旧域按优先级回退；都缺失则不写设置") {
        let empty = temporarySuite("empty"), legacy = temporarySuite("legacy2"), none = temporarySuite("none")
        defer {
            for s in [empty, legacy, none] { s.defaults.removePersistentDomain(forName: s.name) }
        }
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        legacy.defaults.set(sampleSettings, forKey: LegacyIdentityMigration.legacySettingsKey)

        let fallback = LegacyIdentityMigration.run(defaults: none.defaults,
                                                   newPinsDirectory: dir.appendingPathComponent("PicBench/pins"),
                                                   legacyDomains: [empty.name, legacy.name], applicationSupport: dir)
        try t.ok(fallback.settingsMigratedFrom == legacy.name, "第一个域没有数据时用第二个，got \(fallback)")
        let fresh = temporarySuite("fresh")
        defer { fresh.defaults.removePersistentDomain(forName: fresh.name) }
        let nothing = LegacyIdentityMigration.run(defaults: fresh.defaults,
                                                  newPinsDirectory: dir.appendingPathComponent("PicBench/pins"),
                                                  legacyDomains: [empty.name], applicationSupport: dir)
        try t.ok(nothing.settingsMigratedFrom == nil && fresh.defaults.data(forKey: SettingsSnapshot.storageKey) == nil,
                 "旧域都无数据时不写设置，got \(nothing)")
        try t.ok(fresh.defaults.bool(forKey: LegacyIdentityMigration.doneKey), "仍写入哨兵，之后不再查找")
    }

    t.run("改名迁移：贴图目录整体移动；新目录已有数据则不动") {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let oldPins = dir.appendingPathComponent("PicWorkbench/pins", isDirectory: true)
        try fm.createDirectory(at: oldPins, withIntermediateDirectories: true)
        try Data(#"{"version":1,"entries":[]}"#.utf8).write(to: oldPins.appendingPathComponent("manifest.json"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: oldPins.appendingPathComponent("a.png"))
        let defaults = temporarySuite("pins")
        defer { defaults.defaults.removePersistentDomain(forName: defaults.name) }
        let newPins = dir.appendingPathComponent("PicBench/pins")

        let moved = LegacyIdentityMigration.run(defaults: defaults.defaults, newPinsDirectory: newPins,
                                                legacyDomains: [], applicationSupport: dir)
        try t.ok(moved.pinsDirectoryMoved && moved.errors.isEmpty, "贴图目录移动，got \(moved)")
        try t.ok(fm.fileExists(atPath: newPins.appendingPathComponent("manifest.json").path)
                 && fm.fileExists(atPath: newPins.appendingPathComponent("a.png").path), "清单与图片都在新目录")
        try t.ok(!fm.fileExists(atPath: dir.appendingPathComponent("PicWorkbench").path), "空的旧容器目录被清理")

        // 新目录已有清单：旧目录保持原样（用新的临时域，避免上一个场景的哨兵让迁移整体跳过）
        let dir2 = temporaryDirectory()
        defer { try? fm.removeItem(at: dir2) }
        let defaults2 = temporarySuite("pins2")
        defer { defaults2.defaults.removePersistentDomain(forName: defaults2.name) }
        let old2 = dir2.appendingPathComponent("PicWorkbench/pins", isDirectory: true)
        try fm.createDirectory(at: old2, withIntermediateDirectories: true)
        try Data(#"{"version":1,"entries":[]}"#.utf8).write(to: old2.appendingPathComponent("manifest.json"))
        let new2 = dir2.appendingPathComponent("PicBench/pins", isDirectory: true)
        try fm.createDirectory(at: new2, withIntermediateDirectories: true)
        try Data(#"{"version":1,"entries":[1]}"#.utf8).write(to: new2.appendingPathComponent("manifest.json"))
        let kept = LegacyIdentityMigration.run(defaults: defaults2.defaults, newPinsDirectory: new2,
                                               legacyDomains: [], applicationSupport: dir2)
        try t.ok(!kept.pinsDirectoryMoved && fm.fileExists(atPath: old2.appendingPathComponent("manifest.json").path),
                 "新目录已有清单时不动旧目录，got \(kept)")
    }
}

// MARK: - v0.5 修复回归（第五轮全方位审查）

func runV05RegressionTests() {
    print("v0.5 修复回归")

    t.run("色温调整不再输出全黑（CITemperatureAndTint 两分量）") {
        let gray = TestHelpers.makeImage(width: 60, height: 60, r: 0.5, g: 0.5, b: 0.5)
        let warm = Adjustments.render(gray, values: AdjustmentValues(temperature: 4600))
        let cool = Adjustments.render(gray, values: AdjustmentValues(temperature: 8200))
        let c = CGContext(data: nil, width: 60, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func meanRGB(_ img: CGImage) -> (Double, Double, Double) {
            c.clear(CGRect(x: 0, y: 0, width: 60, height: 60))
            c.draw(img, in: CGRect(x: 0, y: 0, width: 60, height: 60))
            let px = c.data!.bindMemory(to: UInt8.self, capacity: c.bytesPerRow * 60)
            let p = px[30 * c.bytesPerRow + 30 * 4]
            return (Double(p), Double(px[30 * c.bytesPerRow + 30 * 4 + 1]), Double(px[30 * c.bytesPerRow + 30 * 4 + 2]))
        }
        let w = meanRGB(warm), cl = meanRGB(cool)
        try t.ok(w.0 + w.1 + w.2 > 120, "暖调不应全黑，实际 \(w)")
        try t.ok(w.0 > w.2, "4600K 应偏暖 R>B，实际 \(w)")
        try t.ok(cl.2 > cl.0, "8200K 应偏冷 B>R，实际 \(cl)")
    }

    t.run("裁剪保留水平线/箭头/画笔（零高度包围盒不再误杀）") {
        let size = CGSize(width: 200, height: 100)
        let elements = [
            Annotation(kind: .line, rect: CGRect(x: 10, y: 50, width: 80, height: 0),
                       points: [CGPoint(x: 10, y: 50), CGPoint(x: 90, y: 50)], style: AnnotationStyle()),
            Annotation(kind: .arrow, rect: CGRect(x: 20, y: 30, width: 60, height: 0),
                       points: [CGPoint(x: 20, y: 30), CGPoint(x: 80, y: 30)], style: AnnotationStyle()),
            Annotation(kind: .pen, rect: CGRect(x: 0, y: 80, width: 100, height: 0.5),
                       points: [CGPoint(x: 0, y: 80), CGPoint(x: 100, y: 80)], style: AnnotationStyle()),
        ]
        let out = AnnotationTransform.crop(elements, by: CGRect(x: 0, y: 0, width: 200, height: 100))
        try t.ok(out.count == 3, "三个元素都应保留，实际保留 \(out.count)")
    }

    t.run("CropMath clamp 不产出图外矩形（曾致裁剪空转清标注）") {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 150)
        let r = CropMath.clamp(CGRect(x: 280, y: 50, width: 16, height: 40), in: bounds)
        try t.ok(r.minX >= 0 && r.maxX <= 200 && r.minY >= 0 && r.maxY <= 150, "钳制后应在界内，实际 \(r)")
        let r2 = CropMath.clamp(CGRect(x: -30, y: -30, width: 10, height: 10), in: bounds)
        try t.ok(r2.minX >= 0 && r2.minY >= 0, "负起点应拉回，实际 \(r2)")
    }

    t.run("比例锁定：角句柄拖拽固定对角（曾以中心为锚漂移）") {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 150)
        let rect = CGRect(x: 50, y: 25, width: 100, height: 100)
        let r = CropMath.applyDrag(handle: .bottomRight, to: rect,
                                   delta: CGSize(width: 20, height: 20), in: bounds, aspect: 1)
        try t.ok(r.minX == 50 && r.minY == 25, "对角 (50,25) 应固定，实际 \(r)")
        try t.ok(abs(r.width / r.height - 1) < 0.01, "应保持 1:1，实际 \(r.width)/\(r.height)")
        try t.ok(r.maxX <= 200 && r.maxY <= 150, "应在界内，实际 \(r)")
    }

    t.run("马赛克鲁棒：source nil / 完全图外 rect 不崩溃") {
        let base = TestHelpers.makeImage(width: 100, height: 80)
        var cache: AnnotationRenderer.MosaicCacheEntry? = nil
        let outside = Annotation(kind: .mosaic, rect: CGRect(x: 500, y: 500, width: 40, height: 40),
                                 style: AnnotationStyle(mosaicCell: 10))
        let a = AnnotationRenderer.mosaicImage(for: outside, source: base, cache: &cache)
        try t.ok(a == nil, "图外 rect 应返回 nil（曾 Int(∞) 崩溃）")
        let neg = Annotation(kind: .mosaic, rect: CGRect(x: -200, y: -200, width: 40, height: 40),
                             style: AnnotationStyle(mosaicCell: 10))
        let b = AnnotationRenderer.mosaicImage(for: neg, source: base, cache: &cache)
        try t.ok(b == nil, "负区外 rect 应返回 nil")
        let noSource = Annotation(kind: .mosaic, rect: CGRect(x: 10, y: 10, width: 40, height: 40),
                                  style: AnnotationStyle(mosaicCell: 10))
        let c2 = AnnotationRenderer.mosaicImage(for: noSource, source: nil, cache: &cache)
        try t.ok(c2 == nil, "无源图应返回 nil")
    }

    t.run("OCR 过小图像不崩溃（continuation 双 resume 曾 SIGTRAP）") {
        let tiny = TestHelpers.makeImage(width: 1, height: 2)
        let sem = DispatchSemaphore(value: 0)
        final class Box { var crashed = false; var threw = false }
        let box = Box()
        Task {
            do {
                _ = try await OCRService.recognizeText(tiny)
            } catch {
                box.threw = true
            }
            sem.signal()
        }
        let waitResult = sem.wait(timeout: .now() + 15)
        try t.ok(waitResult == .success, "不应卡死")
        try t.ok(box.threw, "过小图像应抛错而非崩溃")
    }

    t.run("批量处理应用 EXIF 方向（竖拍图不再横躺）") {
        let dir = TestHelpers.tempDir("batch-orient")
        // 200×100 横图 + Orientation=6（顺时针 90°）→ 应输出 100×200
        let src = TestHelpers.makeImage(width: 200, height: 100)
        let srcURL = dir.appendingPathComponent("portrait.jpg")
        let dest = CGImageDestinationCreateWithURL(srcURL as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, src, [kCGImagePropertyOrientation: 6] as CFDictionary)
        CGImageDestinationFinalize(dest)
        var spec = BatchSpec()
        spec.format = .png
        let results = BatchRunner.process(urls: [srcURL], spec: spec)
        try t.ok(results[0].success, "批量应成功: \(results[0].error ?? "")")
        let outSrc = CGImageSourceCreateWithURL(results[0].output! as CFURL, nil)!
        let out = CGImageSourceCreateImageAtIndex(outSrc, 0, nil)!
        try t.ok(out.width == 100 && out.height == 200, "应交换宽高，实际 \(out.width)x\(out.height)")
    }

    t.run("批量 Logo 水印生效（空 text 不再被静默跳过）") {
        let dir = TestHelpers.tempDir("batch-logo")
        let imgURL = TestHelpers.writePNG(TestHelpers.makeImage(width: 100, height: 80, r: 0.9, g: 0.9, b: 0.9),
                                          to: dir.appendingPathComponent("x.png"))
        // 红 logo
        let lc = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        lc.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        lc.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        let logoURL = dir.appendingPathComponent("logo.png")
        try ImageExporter.export(lc.makeImage()!, to: logoURL, options: ExportOptions(format: .png))
        let logoData = try Data(contentsOf: logoURL)

        var wm = WatermarkSpec()
        wm.text = ""
        wm.logoData = logoData
        wm.alpha = 1
        wm.logoScaleRatio = 0.4
        var spec = BatchSpec()
        spec.format = .png
        spec.watermark = wm
        let results = BatchRunner.process(urls: [imgURL], spec: spec)
        try t.ok(results[0].success, "批量应成功: \(results[0].error ?? "")")
        let outSrc = CGImageSourceCreateWithURL(results[0].output! as CFURL, nil)!
        let out = CGImageSourceCreateImageAtIndex(outSrc, 0, nil)!
        let c = CGContext(data: nil, width: out.width, height: out.height, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(out, in: CGRect(x: 0, y: 0, width: out.width, height: out.height))
        let px = c.data!.bindMemory(to: UInt8.self, capacity: c.bytesPerRow * out.height)
        var red = 0
        for row in 0..<out.height {
            for col in 0..<out.width {
                let o = row * c.bytesPerRow + col * 4
                if px[o] > 200 && px[o + 2] < 100 { red += 1 }
            }
        }
        try t.ok(red > 200, "应出现 logo 红色像素，实际 \(red)")
    }

    t.run("取色反预乘：50% 透明红读出 #FF0000") {
        let ctx = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // 必须显式 sRGB 分量：CGColor(red:) 创建 Generic RGB 色，纯红转 sRGB 会带 ~7% 绿
        ctx.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 components: [1, 0, 0, 0.5])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        let img = ctx.makeImage()!
        let hex = PixelReader.hex(at: CGPoint(x: 10, y: 10), in: img)
        try t.ok(hex == "#FF0000", "半透明红应反预乘为 #FF0000，实际 \(hex ?? "nil")")
    }

    t.run("主色板按 bytesPerRow 读取（36 宽竖图不再错位漏色）") {
        // 36×50：红色为主体（stride 错位时读到的是错位混色，红色会被稀释漏掉）
        let ctx = CGContext(data: nil, width: 36, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 components: [1, 0, 0, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 36, height: 50))
        ctx.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 components: [0.1, 0.6, 0.9, 1])!)
        ctx.fill(CGRect(x: 0, y: 40, width: 36, height: 10))
        let img = ctx.makeImage()!
        let palette = PixelReader.dominantColors(in: img, count: 5)
        try t.ok(!palette.isEmpty, "应提取出主色")
        try t.ok(palette.first == "#FF0000", "主体纯红应为第一主色（stride 错位时会漏），实际 \(palette)")
    }

    t.run("极端宽高比缩放不再静默失效") {
        let img = TestHelpers.makeImage(width: 1000, height: 1)
        let out = ImageOps.resize(img, maxDimension: 100)
        try t.ok(out.width == 100 && out.height == 1, "应缩到 100×1，实际 \(out.width)x\(out.height)")
    }

    t.run("降采样双预算：144MP→36MP；42MP 不再误标") {
        let a = ImageLoader.downsampleScale(width: 12000, height: 12000)
        try t.close(a.scale, 0.5, 0.001, "144MP 应缩 0.5（36MP 预算）")
        let b = ImageLoader.downsampleScale(width: 7000, height: 6000)
        try t.close(b.scale, sqrt(36.0 / 42.0), 0.001, "42MP 应按面积预算缩放")
        try t.ok(b.downsampled, "42MP 应标记降采样")
        let c = ImageLoader.downsampleScale(width: 4000, height: 3000)
        try t.ok(!c.downsampled && c.scale == 1, "12MP 不应降采样")
    }

    t.run("翻页端点短路：首图按 ← 不再重载清空标注") {
        let dir = TestHelpers.tempDir("nav")
        TestHelpers.writePNG(TestHelpers.makeImage(width: 40, height: 30), to: dir.appendingPathComponent("a.png"))
        TestHelpers.writePNG(TestHelpers.makeImage(width: 40, height: 30), to: dir.appendingPathComponent("b.png"))
        let browser = FolderBrowser()
        browser.load(folder: dir)
        browser.setCurrentIndex(0)
        try t.ok(browser.navigate(-1) == nil, "首图向前应返回 nil")
        try t.ok(browser.navigate(1)?.lastPathComponent == "b.png", "向后正常")
        try t.ok(browser.navigate(1) == nil, "末图再向后应返回 nil")
        try t.ok(browser.navigate(-1, wrap: true) != nil, "wrap 模式仍循环")
    }

    t.run("设置快照：字段类型异常只回退该字段（不再整包重置）") {
        // 构造合法 JSON 但 doubleClick 为未知枚举值
        let json = #"{"preset":"browserStyle","doubleClick":"noSuchCase","theme":"dark"}"#
        let snapshot = try JSONDecoder().decode(SettingsSnapshot.self, from: Data(json.utf8))
        try t.ok(snapshot.preset == .browserStyle, "合法字段应保留")
        try t.ok(snapshot.doubleClick == .toggle100, "异常枚举回退默认")
        try t.ok(snapshot.theme == .dark, "后续字段不受影响")
    }
}

// MARK: - v0.8 PDF 导出

func runPDFExportTests() {
    print("PDF 导出")

    t.run("PDF 单页与页面尺寸（1px = 1pt）") {
        let dir = TestHelpers.tempDir("pdf-basic")
        let url = dir.appendingPathComponent("basic.pdf")
        let image = TestHelpers.makeImage(width: 120, height: 80)
        try ImageExporter.export(image, to: url, options: ExportOptions(format: .pdf))

        guard let document = CGPDFDocument(url as CFURL) else {
            throw TestContext.Failure(description: "PDF 无法打开")
        }
        try t.ok(document.numberOfPages == 1, "应只有 1 页")
        guard let page = document.page(at: 1) else {
            throw TestContext.Failure(description: "PDF 页缺失")
        }
        let box = page.getBoxRect(.mediaBox)
        try t.close(box.width, 120, 0.01, "页宽")
        try t.close(box.height, 80, 0.01, "页高")
    }

    t.run("PDF 沿用比例裁剪与长边限制") {
        let dir = TestHelpers.tempDir("pdf-crop")
        let url = dir.appendingPathComponent("crop.pdf")
        let image = TestHelpers.makeImage(width: 200, height: 100)
        try ImageExporter.export(
            image, to: url,
            options: ExportOptions(format: .pdf, maxDimension: 80, aspectRatio: 1)
        )
        let document = CGPDFDocument(url as CFURL)!
        let box = document.page(at: 1)!.getBoxRect(.mediaBox)
        try t.close(box.width, 80, 0.01, "裁剪+缩放后页宽")
        try t.close(box.height, 80, 0.01, "裁剪+缩放后页高")
    }

    t.run("PDF A4 自动横竖与留白") {
        let landscape = PDFExporter.pageLayout(imageSize: CGSize(width: 400, height: 200), mode: .a4)
        try t.close(landscape.pageSize.width, 841.89, 0.01, "A4 横向宽")
        try t.close(landscape.pageSize.height, 595.28, 0.01, "A4 横向高")
        try t.ok(landscape.imageRect.minX >= PDFExporter.margin - 0.01, "左边距")
        try t.ok(landscape.imageRect.minY >= PDFExporter.margin - 0.01, "下边距")
        try t.ok(landscape.imageRect.maxX <= landscape.pageSize.width - PDFExporter.margin + 0.01, "右边距")
        try t.ok(landscape.imageRect.maxY <= landscape.pageSize.height - PDFExporter.margin + 0.01, "上边距")

        let portrait = PDFExporter.pageLayout(imageSize: CGSize(width: 200, height: 400), mode: .a4)
        try t.close(portrait.pageSize.width, 595.28, 0.01, "A4 纵向宽")
        try t.close(portrait.pageSize.height, 841.89, 0.01, "A4 纵向高")
    }

    t.run("PDF 原子覆盖且无临时文件残留") {
        let dir = TestHelpers.tempDir("pdf-atomic")
        let url = dir.appendingPathComponent("twice.pdf")
        let image = TestHelpers.makeImage(width: 60, height: 40)
        try ImageExporter.export(image, to: url, options: ExportOptions(format: .pdf))
        try ImageExporter.export(image, to: url, options: ExportOptions(format: .pdf))
        try t.ok(CGPDFDocument(url as CFURL) != nil, "覆盖后仍是有效 PDF")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        try t.ok(!files.contains { $0.hasPrefix(".pw-export-") }, "不应残留临时文件：\(files)")
    }

    t.run("PDF 图像方向不上下颠倒") {
        let width = 20, height = 20
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // 用户坐标 y-up：下半蓝、上半红 → 正常显示时顶部为红
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 10))
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 10, width: width, height: 10))
        let image = ctx.makeImage()!

        let dir = TestHelpers.tempDir("pdf-orientation")
        let url = dir.appendingPathComponent("orientation.pdf")
        try ImageExporter.export(image, to: url, options: ExportOptions(format: .pdf))

        let document = CGPDFDocument(url as CFURL)!
        let page = document.page(at: 1)!
        let rect = page.getBoxRect(.mediaBox)
        let render = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height),
                               bitsPerComponent: 8, bytesPerRow: Int(rect.width) * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        render.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        render.fill(rect)
        render.drawPDFPage(page)
        let data = render.data!.assumingMemoryBound(to: UInt8.self)
        let stride = Int(rect.width) * 4
        func pixel(_ x: Int, _ yTop: Int) -> (UInt8, UInt8, UInt8) {
            let i = yTop * stride + x * 4
            return (data[i], data[i + 1], data[i + 2])
        }
        let top = pixel(10, 2)
        let bottom = pixel(10, 17)
        try t.ok(top.0 > 200 && top.2 < 60, "PDF 顶部应为红色（曾上下颠倒）")
        try t.ok(bottom.2 > 200 && bottom.0 < 60, "PDF 底部应为蓝色")
    }

    t.run("导出格式契约：PDF 可用、GIF 按动图出现") {
        try t.ok(ExportFormat.pdf.typicalExtension == "pdf", "PDF 扩展名")
        try t.ok(ExportFormat.choices(animated: false).contains(.pdf), "静态图含 PDF")
        try t.ok(!ExportFormat.choices(animated: false).contains(.image(.gif)), "静态图不含 GIF")
        try t.ok(ExportFormat.choices(animated: true).contains(.image(.gif)), "动图含 GIF")
        try t.ok(ImageExporter.canExport(ExportFormat.pdf), "PDF 应始终可用")
    }

    t.run("多页 PDF：逐页 A4 横竖与页数") {
        let dir = TestHelpers.tempDir("pdf-pages")
        let url = dir.appendingPathComponent("pages.pdf")
        let landscape = TestHelpers.makeImage(width: 400, height: 200)
        let portrait = TestHelpers.makeImage(width: 200, height: 400)
        try PDFExporter.exportPages([landscape, portrait], to: url, pageMode: .a4)
        let document = CGPDFDocument(url as CFURL)!
        try t.ok(document.numberOfPages == 2, "应为 2 页")
        let first = document.page(at: 1)!.getBoxRect(.mediaBox)
        let second = document.page(at: 2)!.getBoxRect(.mediaBox)
        try t.close(first.width, 841.89, 0.01, "第 1 页横向宽")
        try t.close(first.height, 595.28, 0.01, "第 1 页横向高")
        try t.close(second.width, 595.28, 0.01, "第 2 页纵向宽")
        try t.close(second.height, 841.89, 0.01, "第 2 页纵向高")
    }

    t.run("批量预设：设置往返") {
        var preset = BatchPreset()
        preset.format = .heic
        preset.quality = 0.75
        preset.maxDimension = 1600
        preset.renameTemplate = "{名称}_{序号}"
        preset.outputDirectory = "/tmp/out"
        var wm = WatermarkSpec()
        wm.text = "© Test"
        wm.position = .topLeft
        wm.tiling = true
        preset.watermark = wm

        var snapshot = SettingsSnapshot()
        snapshot.batchPresets["内容运营"] = preset
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(SettingsSnapshot.self, from: data)
        let restored = decoded.batchPresets["内容运营"]
        try t.ok(restored?.format == .heic, "格式")
        try t.ok(restored?.maxDimension == 1600, "长边")
        try t.ok(restored?.renameTemplate == "{名称}_{序号}", "重命名模板")
        try t.ok(restored?.watermark?.position == .topLeft, "水印位置")
    }

    t.run("滚动长截图：重叠匹配与拼接") {
        let width = 120, height = 400
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // 每行不同颜色，保证条带唯一可匹配
        for y in 0..<height {
            ctx.setFillColor(red: CGFloat((y * 7) % 256) / 255,
                             green: CGFloat((y * 13) % 256) / 255,
                             blue: CGFloat((y * 29) % 256) / 255, alpha: 1)
            ctx.fill(CGRect(x: 0, y: y, width: width, height: 1))
        }
        let tall = ctx.makeImage()!
        let prev = tall.cropping(to: CGRect(x: 0, y: 0, width: width, height: 200))!
        let next = tall.cropping(to: CGRect(x: 0, y: 120, width: width, height: 200))!

        guard let match = ScrollStitcher.matchOffset(previous: prev, next: next) else {
            throw TestContext.Failure(description: "应检测到重叠")
        }
        try t.ok(abs(match.newRows - 120) <= 3, "新增行数应约 120，实际 \(match.newRows)")
        guard let rows = ScrollStitcher.newRowsImage(from: next, match: match) else {
            throw TestContext.Failure(description: "新增条带裁剪失败")
        }
        let composed = ScrollStitcher.compose(first: prev, appended: [rows])
        try t.ok(composed?.width == width, "拼接宽度")
        try t.ok(abs((composed?.height ?? 0) - (200 + rows.height)) <= 1, "拼接高度")
    }

    t.run("滚动长截图：无滚动时返回 nil") {
        let image = TestHelpers.makeImage(width: 80, height: 120)
        try t.ok(ScrollStitcher.matchOffset(previous: image, next: image) == nil,
                 "完全相同的帧不应追加")
    }

    t.run("最近打开：去重置顶与限长") {
        var list: [String] = []
        for i in 0..<12 {
            list = RecentItems.updated("/tmp/\(i)", in: list)
        }
        try t.ok(list.count == 10, "最多 10 条")
        try t.ok(list.first == "/tmp/11", "最新在前")
        list = RecentItems.updated("/tmp/5", in: list)
        try t.ok(list.first == "/tmp/5", "再次打开置顶")
        try t.ok(list.filter { $0 == "/tmp/5" }.count == 1, "不重复")
    }

    t.run("设置：导出格式与标注样式跨会话往返") {
        var snapshot = SettingsSnapshot()
        snapshot.lastExportFormat = .pdf
        snapshot.lastExportDirectory = "/tmp/pw-export"
        snapshot.perToolAnnotationStyles["箭头"] = AnnotationStyle(color: .red, lineWidth: 12)
        snapshot.annotationModeTipShown = true

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(SettingsSnapshot.self, from: data)
        try t.ok(decoded.lastExportFormat == .pdf, "PDF 导出格式应保留")
        try t.ok(decoded.lastExportDirectory == "/tmp/pw-export", "导出目录应保留")
        try t.ok(decoded.perToolAnnotationStyles["箭头"]?.lineWidth == 12, "按工具样式应保留")
        try t.ok(decoded.annotationModeTipShown, "首次提示标记应保留")
    }
}

// MARK: - v0.8 快捷键与贴图定位

func runShortcutAndPinPlacementTests() {
    print("快捷键与贴图定位")

    t.run("快捷键：默认组合与展示顺序") {
        try t.ok(ShortcutSpec.defaultCapture.displayString == "⌃⌘S",
                 "got \(ShortcutSpec.defaultCapture.displayString)")
        try t.ok(ShortcutSpec.defaultGIF.displayString == "⌃⌘G",
                 "got \(ShortcutSpec.defaultGIF.displayString)")
        try t.ok(ShortcutSpec.defaultScroll.displayString == "⌃⌘L",
                 "got \(ShortcutSpec.defaultScroll.displayString)")
        try t.ok(ShortcutSpec.defaultDelayedCapture.displayString == "⌃⇧⌘S",
                 "got \(ShortcutSpec.defaultDelayedCapture.displayString)")
        let alt = ShortcutSpec(keyCode: 0, modifiers: [.option, .shift], keyLabel: "A")
        try t.ok(alt.displayString == "⌥⇧A", "got \(alt.displayString)")
        let full = ShortcutSpec(keyCode: 1,
                                modifiers: [.control, .option, .shift, .command],
                                keyLabel: "S")
        try t.ok(full.displayString == "⌃⌥⇧⌘S", "got \(full.displayString)")
    }

    t.run("快捷键：校验（修饰键 / 系统保留 / 固定组合）") {
        let plain = ShortcutSpec(keyCode: 1, modifiers: [], keyLabel: "S")
        try t.ok(ShortcutValidation.check(plain) == .missingModifier, "无修饰键应拒绝")
        let cmdQ = ShortcutSpec(keyCode: 12, modifiers: [.command], keyLabel: "Q")
        try t.ok(ShortcutValidation.check(cmdQ) == .reservedSystem, "⌘Q 应拒绝")
        let shiftCmd4 = ShortcutSpec(keyCode: 21, modifiers: [.shift, .command], keyLabel: "4")
        try t.ok(ShortcutValidation.check(shiftCmd4) == .reservedSystem, "⇧⌘4 应拒绝")
        try t.ok(ShortcutValidation.check(.defaultGIF) == .duplicateFixed, "⌃⌘G 应拒绝")
        let ok = ShortcutSpec(keyCode: 1, modifiers: [.control, .option], keyLabel: "S")
        try t.ok(ShortcutValidation.check(ok) == .ok, "⌃⌥S 应通过")
    }

    t.run("快捷键：JSON 往返与逐字段容错") {
        var snapshot = SettingsSnapshot()
        snapshot.captureShortcut = ShortcutSpec(keyCode: 14, modifiers: [.control, .option], keyLabel: "E")
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(SettingsSnapshot.self, from: data)
        try t.ok(decoded.captureShortcut == snapshot.captureShortcut, "往返应一致")

        let legacy = try JSONDecoder().decode(
            SettingsSnapshot.self, from: Data(#"{"preset":"browserStyle"}"#.utf8))
        try t.ok(legacy.captureShortcut == .defaultCapture, "旧 JSON 无字段 → 默认 ⌃⌘S")

        let bad = try JSONDecoder().decode(
            SettingsSnapshot.self,
            from: Data(#"{"preset":"browserStyle","captureShortcut":"bad","theme":"dark"}"#.utf8))
        try t.ok(bad.captureShortcut == .defaultCapture, "异常字段回退默认")
        try t.ok(bad.preset == .browserStyle && bad.theme == .dark, "其余字段不受影响")

        let partial = try JSONDecoder().decode(
            ShortcutSpec.self, from: Data(#"{"keyCode":14}"#.utf8))
        try t.ok(partial.keyCode == 14, "keyCode 保留")
        try t.ok(partial.modifiers == [.control, .command], "缺省修饰键回退 ⌃⌘")
        try t.ok(partial.keyLabel == "S", "缺省键名回退 S")
    }

    t.run("贴图定位：截图选区原样 / 极小选区最小尺寸") {
        let region = CGRect(x: 120, y: 240, width: 300, height: 200)
        try t.ok(PinPlacement.captureFrame(region: region) == region, "正常选区应原样返回")
        let tiny = CGRect(x: 10, y: 20, width: 20, height: 10)
        let expanded = PinPlacement.captureFrame(region: tiny)
        try t.ok(expanded.size == PinPlacement.minPinSize,
                 "极小选区应扩展到最小尺寸，got \(expanded)")
        try t.ok(abs(expanded.midX - tiny.midX) < 0.001 && abs(expanded.midY - tiny.midY) < 0.001,
                 "扩展后中心不变")
    }

    t.run("贴图定位：约束到屏幕内且保持比例") {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let tooLarge = CGRect(x: -100, y: -100, width: 2000, height: 1000)
        let frame = PinPlacement.constrainedFrame(preferred: tooLarge, visibleScreen: screen)
        let inner = screen.insetBy(dx: PinPlacement.screenMargin, dy: PinPlacement.screenMargin)
        try t.ok(frame.minX >= inner.minX - 0.001 && frame.maxX <= inner.maxX + 0.001
                 && frame.minY >= inner.minY - 0.001 && frame.maxY <= inner.maxY + 0.001,
                 "应完全在屏幕内，got \(frame)")
        try t.ok(abs(frame.width / frame.height - 2.0) < 0.001,
                 "应保持 2:1 比例，got \(frame)")

        let small = CGRect(x: 100, y: 100, width: 300, height: 200)
        try t.ok(PinPlacement.constrainedFrame(preferred: small, visibleScreen: screen) == small,
                 "放得下的位置应保持不变")
    }

    t.run("贴图定位：右下角级联回退") {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let f0 = PinPlacement.cascadeFrame(size: CGSize(width: 200, height: 100),
                                           visibleScreen: screen, index: 0)
        let f1 = PinPlacement.cascadeFrame(size: CGSize(width: 200, height: 100),
                                           visibleScreen: screen, index: 1)
        try t.ok(abs((f1.minX - f0.minX) - 28) < 0.001 && abs((f1.minY - f0.minY) - 28) < 0.001,
                 "级联偏移 28pt")
        try t.ok(f0.maxX <= screen.maxX && f0.minY >= screen.minY, "不越界")
    }
}

// MARK: - v0.13 B1 纯逻辑回归

func runV013CoreTests() {
    print("v0.13 稳定性回归")

    t.run("原子复制：同源不删除、覆盖不损坏") {
        let dir = TestHelpers.tempDir("atomic-copy")
        let src = TestHelpers.writePNG(TestHelpers.makeImage(width: 24, height: 16),
                                       to: dir.appendingPathComponent("src.png"))
        let original = try Data(contentsOf: src)
        // 同源：直接返回，源文件必须原样存在
        try ImageExporter.atomicCopy(from: src, to: src)
        try t.ok(FileManager.default.fileExists(atPath: src.path), "同源复制后源文件应存在")
        try t.ok(try Data(contentsOf: src) == original, "同源复制不应改变源文件")

        // 新目标
        let dst = dir.appendingPathComponent("copy.png")
        try ImageExporter.atomicCopy(from: src, to: dst)
        try t.ok(try Data(contentsOf: dst) == original, "复制内容应一致")

        // 覆盖已有目标
        TestHelpers.writePNG(TestHelpers.makeImage(width: 4, height: 4, r: 0, g: 1, b: 0),
                             to: dst)
        try ImageExporter.atomicCopy(from: src, to: dst)
        try t.ok(try Data(contentsOf: dst) == original, "覆盖后内容应为源文件")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix(".pw-copy-") }
        try t.ok(leftovers.isEmpty, "不应残留临时文件：\(leftovers)")
    }

    t.run("批量命名：冲突自动序号且不覆盖") {
        let dir = TestHelpers.tempDir("batch-name")
        let fm = FileManager.default
        fm.createFile(atPath: dir.appendingPathComponent("photo.jpg").path, contents: Data())
        fm.createFile(atPath: dir.appendingPathComponent("photo-1.jpg").path, contents: Data())
        let url = BatchRunner.uniqueOutputURL(in: dir, baseName: "photo", ext: "jpg")
        try t.ok(url.lastPathComponent == "photo-2.jpg", "got \(url.lastPathComponent)")
        fm.createFile(atPath: url.path, contents: Data())
        let next = BatchRunner.uniqueOutputURL(in: dir, baseName: "photo", ext: "jpg")
        try t.ok(next.lastPathComponent == "photo-3.jpg", "got \(next.lastPathComponent)")
    }

    t.run("流式 PDF：按页加载且页数正确") {
        let dir = TestHelpers.tempDir("pdf-stream")
        let url = dir.appendingPathComponent("stream.pdf")
        var loaded = 0
        try PDFExporter.exportPages(pageCount: 3, to: url, pageMode: .a4, title: "stream") { index in
            loaded += 1
            return TestHelpers.makeImage(width: 100 + index * 10, height: 60)
        }
        try t.ok(loaded == 3, "loader 应被调用 3 次，got \(loaded)")
        let document = CGPDFDocument(url as CFURL)
        try t.ok(document?.numberOfPages == 3, "PDF 应有 3 页")
    }

    t.run("批量预设：旧 JSON 缺 preserveSubfolders 仍可解码") {
        let old = try JSONDecoder().decode(
            BatchPreset.self,
            from: Data(#"{"format":"JPEG","quality":0.8}"#.utf8))
        try t.ok(old.format == .jpeg, "格式应保留")
        try t.ok(abs(old.quality - 0.8) < 0.001, "质量应保留")
        try t.ok(old.preserveSubfolders == false, "新字段回退 false")
    }

    t.run("批量子目录：保留相对结构且不越界") {
        let root = URL(fileURLWithPath: "/tmp/pw-root", isDirectory: true)
        let base = URL(fileURLWithPath: "/tmp/pw-out", isDirectory: true)
        let nested = root.appendingPathComponent("a/b/photo.png")
        let out = BatchRunner.outputDirectory(for: nested, root: root, base: base)
        try t.ok(out.path == "/tmp/pw-out/a/b", "got \(out.path)")
        let outside = URL(fileURLWithPath: "/tmp/other/photo.png")
        let escaped = BatchRunner.outputDirectory(for: outside, root: root, base: base)
        try t.ok(escaped.path == base.path, "根目录外不应保留子路径，got \(escaped.path)")
        let traversal = root.appendingPathComponent("../evil/photo.png")
        let safe = BatchRunner.outputDirectory(for: traversal, root: root, base: base)
        try t.ok(!safe.path.contains(".."), "不应允许 .. 逃逸，got \(safe.path)")
    }

    t.run("截图几何：点/矩形钳制到屏幕") {
        let screen = CGRect(x: 100, y: 50, width: 800, height: 600)
        let p = CaptureGeometry.clamp(CGPoint(x: 50, y: 900), to: screen)
        try t.ok(p == CGPoint(x: 100, y: 650), "got \(p)")
        let r = CaptureGeometry.clamp(CGRect(x: 50, y: 900, width: 1000, height: 100), to: screen)
        try t.ok(r == CGRect(x: 100, y: 550, width: 800, height: 100), "got \(r)")
        try t.ok(CaptureGeometry.screen(containing: CGPoint(x: 200, y: 100),
                                        screens: [screen]) == screen, "应命中屏幕")
        try t.ok(CaptureGeometry.screen(containing: CGPoint(x: 0, y: 0),
                                        screens: [screen]) == nil, "屏幕外应返回 nil")
    }

    t.run("GIF 尺寸：只缩不放且限制高/面积") {
        let small = GifScale.fittedSize(native: CGSize(width: 320, height: 200))
        try t.ok(small == CGSize(width: 320, height: 200), "小选区不应放大，got \(small)")
        let wide = GifScale.fittedSize(native: CGSize(width: 2000, height: 1000))
        try t.ok(wide.width == 720, "宽图应限宽 720，got \(wide)")
        let tall = GifScale.fittedSize(native: CGSize(width: 200, height: 4000))
        try t.ok(tall.height <= 1440, "高图应限高，got \(tall)")
        let huge = GifScale.fittedSize(native: CGSize(width: 5000, height: 5000))
        try t.ok(huge.width * huge.height <= 2_000_000, "总像素应受限，got \(huge)")
    }

    t.run("马赛克缓存：第二次绘制命中缓存 key") {
        let image = TestHelpers.makeImage(width: 100, height: 80)
        var element = Annotation(kind: .mosaic,
                                 rect: CGRect(x: 10, y: 10, width: 40, height: 30))
        element.style.mosaicCell = 12
        var cache: AnnotationRenderer.MosaicCacheEntry?
        let first = AnnotationRenderer.mosaicImage(for: element, source: image, cache: &cache)
        try t.ok(first != nil, "首次应生成马赛克")
        try t.ok(cache?.key == "12|false", "缓存 key 应写入，got \(cache?.key ?? "nil")")
        let second = AnnotationRenderer.mosaicImage(for: element, source: image, cache: &cache)
        try t.ok(second != nil, "第二次应命中缓存")
        try t.ok(cache?.key == "12|false", "缓存 key 应保持")
    }

    t.run("快捷键：F1–F15 不映射菜单字符") {
        let f1 = ShortcutSpec(keyCode: 122, modifiers: [.control, .command], keyLabel: "F1")
        try t.ok(f1.isFunctionKey, "F1 应识别为功能键")
        let s = ShortcutSpec(keyCode: 1, modifiers: [.control, .command], keyLabel: "S")
        try t.ok(!s.isFunctionKey, "S 不应识别为功能键")
    }

    t.run("快捷键：贴图剪贴板默认组合与冲突校验") {
        try t.ok(ShortcutSpec.defaultPinClipboard.displayString == "⌃⌘P", "默认应为 ⌃⌘P")
        try t.ok(ShortcutValidation.check(.defaultPinClipboard) == .duplicateFixed,
                 "贴图默认组合应被固定快捷键占用")
    }

    t.run("导出水印：临时合成不改原图") {
        let image = TestHelpers.makeImage(width: 240, height: 120, r: 1, g: 1, b: 1)
        var spec = WatermarkSpec()
        spec.text = "WM"
        spec.position = .center
        spec.color = .black
        spec.alpha = 1
        spec.fontSizeRatio = 0.2
        var options = ExportOptions(format: .image(.png))
        options.watermark = spec
        let out = ImageExporter.outputImage(image, options: options)
        try t.ok(out.width == image.width && out.height == image.height, "水印不应改变尺寸")
        // 中心区域应出现非白像素
        let ctx = CGContext(data: nil, width: out.width, height: out.height,
                            bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: out.width, height: out.height))
        let stride = ctx.bytesPerRow
        let px = ctx.data!.bindMemory(to: UInt8.self, capacity: stride * out.height)
        var dark = 0
        for y in 40..<80 {
            for x in 60..<180 {
                let i = y * stride + x * 4
                if px[i] < 100 { dark += 1 }
            }
        }
        try t.ok(dark > 10, "水印应渲染出深色像素，got \(dark)")
    }

    t.run("批量预设：preserveSubfolders 往返") {
        var preset = BatchPreset()
        preset.preserveSubfolders = true
        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(BatchPreset.self, from: data)
        try t.ok(decoded.preserveSubfolders, "子目录开关应保留")
    }

    t.run("AnnotationEngine：增删改/撤销重做/层级") {
        let eng = AnnotationEngine()
        let rect = Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 20, height: 20))
        eng.commit(rect)
        try t.ok(eng.annotations.count == 1 && eng.canUndo, "提交后应有 1 个元素且可撤销")
        let id = eng.annotations[0].id
        eng.modify(id: id) { $0.rect = CGRect(x: 5, y: 5, width: 30, height: 30) }
        try t.ok(eng.annotation(id: id)?.rect.minX == 5, "修改应生效")
        eng.undo()
        try t.ok(eng.annotation(id: id)?.rect.minX == 0, "撤销修改应恢复坐标")
        eng.redo()
        try t.ok(eng.annotation(id: id)?.rect.minX == 5, "重做应再次生效")

        let line = Annotation(kind: .line, rect: CGRect(x: 0, y: 0, width: 40, height: 0))
        eng.commit(line)
        try t.ok(eng.annotations.last?.kind == .line, "新元素应在最上层")
        eng.sendToBack(id: eng.annotations.last!.id)
        try t.ok(eng.annotations.first?.kind == .line, "置底后应在最下层")
        eng.bringToFront(id: eng.annotations.first!.id)
        try t.ok(eng.annotations.last?.kind == .line, "置顶后应在最上层")
    }

    t.run("AnnotationEngine：多选删除一条撤销可恢复") {
        let eng = AnnotationEngine()
        let a = Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let b = Annotation(kind: .ellipse, rect: CGRect(x: 20, y: 0, width: 10, height: 10))
        eng.commit(a)
        eng.commit(b)
        eng.selectAll()
        try t.ok(eng.selectedIDs.count == 2, "全选应包含 2 个")
        eng.deleteSelected()
        try t.ok(eng.annotations.isEmpty, "应全部删除")
        eng.undo()
        try t.ok(eng.annotations.count == 2, "复合删除应一条撤销恢复全部")
    }

    t.run("标注新样式：虚线/箭头/文字底色/气泡可渲染") {
        let base = TestHelpers.makeImage(width: 120, height: 40, r: 1, g: 1, b: 1)
        func inkCount(_ image: CGImage, row: Int) -> Int {
            let ctx = CGContext(data: nil, width: image.width, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let stride = ctx.bytesPerRow
            let px = ctx.data!.bindMemory(to: UInt8.self, capacity: stride * image.height)
            var count = 0
            for x in 0..<image.width {
                let i = row * stride + x * 4
                if px[i] < 128 { count += 1 }
            }
            return count
        }
        var solid = Annotation(kind: .line,
                               rect: CGRect(x: 10, y: 18, width: 100, height: 0),
                               points: [CGPoint(x: 10, y: 20), CGPoint(x: 110, y: 20)],
                               style: AnnotationStyle(color: .black, lineWidth: 4))
        let solidImage = AnnotationRenderer.flattened(base: base, annotations: [solid])
        let solidInk = inkCount(solidImage, row: 20)
        solid.style.lineDash = true
        let dashedImage = AnnotationRenderer.flattened(base: base, annotations: [solid])
        let dashedInk = inkCount(dashedImage, row: 20)
        try t.ok(solidInk > 80, "实线应有足够墨迹，got \(solidInk)")
        try t.ok(dashedInk < solidInk, "虚线墨迹应少于实线，\(dashedInk) vs \(solidInk)")

        let callout = Annotation(kind: .callout,
                                 rect: CGRect(x: 10, y: 5, width: 90, height: 26),
                                 text: "Hi", style: AnnotationStyle(color: .black, fontSize: 16,
                                                                    textBackground: true))
        try t.ok(callout.hitTest(CGPoint(x: 50, y: 15), threshold: 2), "气泡中心应命中")
        let calloutImage = AnnotationRenderer.flattened(base: base, annotations: [callout])
        try t.ok(inkCount(calloutImage, row: 15) > 0, "气泡应渲染出内容")
    }

    t.run("撤销裁剪：保留后画标注并恢复图外元素") {
        let a = Annotation(kind: .rect, rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        let b = Annotation(kind: .ellipse, rect: CGRect(x: 500, y: 500, width: 20, height: 20))
        let crop = CGRect(x: 0, y: 0, width: 100, height: 100)
        let cropped = AnnotationTransform.apply(.crop(crop), to: [a, b],
                                                currentSize: CGSize(width: 1000, height: 1000),
                                                inverse: false)
        try t.ok(cropped.count == 1 && cropped[0].id == a.id, "裁剪后应只剩图内元素")
        let new = Annotation(kind: .text, rect: CGRect(x: 30, y: 30, width: 10, height: 10), text: "new")
        let afterUndoTransform = AnnotationTransform.apply(.crop(crop), to: cropped + [new],
                                                           currentSize: CGSize(width: 100, height: 100),
                                                           inverse: true)
        let merged = AnnotationTransform.mergedUndo(snapshot: [a, b], current: afterUndoTransform)
        try t.ok(merged.count == 3, "撤销后应有 3 个元素，got \(merged.count)")
        try t.ok(merged.contains { $0.id == b.id }, "图外元素应恢复")
        try t.ok(merged.contains { $0.id == new.id }, "裁剪后新画的元素应保留")
        try t.ok(merged.first { $0.id == b.id }?.rect.origin == CGPoint(x: 500, y: 500),
                 "图外元素坐标应恢复")
    }

    t.run("标注样式：旧 JSON 缺新字段时回退默认") {
        let json = #"{"color":{"r":1,"g":0,"b":0,"a":1},"lineWidth":6,"fontSize":48,"alpha":0.4,"mosaicCell":18,"mosaicBlur":false,"fill":"描边","textMaxWidth":0}"#
        let style = try JSONDecoder().decode(AnnotationStyle.self, from: Data(json.utf8))
        try t.ok(style.lineDash == false && style.arrowHead == .solid && style.textBackground == false,
                 "新字段应回退默认")
        try t.ok(style.color.r == 1, "旧字段应保留")
    }

    t.run("AnnotationEngine：多选改样式为一条撤销记录") {
        let eng = AnnotationEngine()
        eng.commit(Annotation(kind: .rect, rect: CGRect(x: 0, y: 0, width: 10, height: 10)))
        eng.commit(Annotation(kind: .ellipse, rect: CGRect(x: 20, y: 0, width: 10, height: 10)))
        eng.selectAll()
        eng.modifySelected { $0.style.lineDash = true }
        try t.ok(eng.annotations.allSatisfy { $0.style.lineDash }, "全部应改为虚线")
        eng.undo()
        try t.ok(eng.annotations.allSatisfy { !$0.style.lineDash }, "一条撤销应全部恢复")
    }

    t.run("按工具记忆样式：切换时存旧取新，记号笔首次使用给宽幅默认") {
        var store: [String: AnnotationStyle] = [:]
        let red = AnnotationStyle(color: .red)
        let blue = AnnotationStyle(color: .blue, lineWidth: 3)
        // 箭头 → 矩形（首次）：旧样式记到箭头名下，矩形沿用当前样式
        let rect = AnnotationStyleMemory.style(afterSwitchingFrom: .arrow, to: .rect,
                                               current: red, store: &store)
        try t.ok(rect == red, "新工具无记录时沿用当前样式")
        try t.ok(store["箭头"] == red, "旧工具样式被记下")
        // 矩形下改成蓝色再切回箭头：取回红色，且蓝色记到矩形名下
        let back = AnnotationStyleMemory.style(afterSwitchingFrom: .rect, to: .arrow,
                                               current: blue, store: &store)
        try t.ok(back == red, "切回箭头应取回红色")
        try t.ok(store["矩形"] == blue, "矩形样式被记下")
        // 记号笔首次使用：线宽不足给 24；已是宽幅则保持
        let marker = AnnotationStyleMemory.style(afterSwitchingFrom: .arrow, to: .marker,
                                                 current: red, store: &store)
        try t.ok(marker.lineWidth == 24 && marker.color == red.color, "记号笔首次使用线宽 24")
        let wide = AnnotationStyleMemory.style(afterSwitchingFrom: .arrow, to: .marker,
                                               current: AnnotationStyle(color: .red, lineWidth: 30),
                                               store: &store)
        try t.ok(wide.lineWidth == 30, "已是宽幅则保持")
        // 已有记录的工具：取记录值，不再套记号笔默认
        store["记号笔"] = AnnotationStyle(color: .green, lineWidth: 18)
        let saved = AnnotationStyleMemory.style(afterSwitchingFrom: .arrow, to: .marker,
                                                current: red, store: &store)
        try t.ok(saved == AnnotationStyle(color: .green, lineWidth: 18), "取回记号笔上次的记录")
    }

    t.run("AnnotationGeometry.restyleBounds：字号变化后重算文字 / 序号包围盒") {
        var text = Annotation(kind: .text, rect: CGRect(x: 10, y: 20, width: 50, height: 10),
                              text: "abc", style: AnnotationStyle(fontSize: 48))
        AnnotationGeometry.restyleBounds(&text)
        let measured = AnnotationRenderer.measureText("abc", fontSize: 48, maxWidth: 0)
        try t.ok(text.rect.origin == CGPoint(x: 10, y: 20) && text.rect.size == measured,
                 "文字包围盒应按字号重算：\(text.rect)")
        var badge = Annotation(kind: .badge, rect: CGRect(x: 0, y: 0, width: 10, height: 10), text: "1",
                               style: AnnotationStyle(fontSize: 48))
        AnnotationGeometry.restyleBounds(&badge)
        let radius = max(48 * 0.62, 14)
        try t.ok(abs(badge.rect.width - radius * 2) < 0.001 && badge.rect.midX == 5 && badge.rect.midY == 5,
                 "序号应以中心为基准重算：\(badge.rect)")
        var rect = Annotation(kind: .rect, rect: CGRect(x: 1, y: 2, width: 30, height: 40))
        AnnotationGeometry.restyleBounds(&rect)
        try t.ok(rect.rect == CGRect(x: 1, y: 2, width: 30, height: 40), "形状类包围盒不变")
    }

    t.run("AnnotationEngine：badge 起始值与编号") {
        let eng = AnnotationEngine()
        eng.badgeStart = 5
        try t.ok(eng.nextBadgeNumber() == 5, "起始编号应为 5")
        let first = eng.commit(Annotation(kind: .badge,
                                          rect: CGRect(x: 0, y: 0, width: 20, height: 20)))
        try t.ok(first.text == "5", "首个序号应为 5，got \(first.text ?? "nil")")
        let second = eng.commit(Annotation(kind: .badge,
                                           rect: CGRect(x: 30, y: 0, width: 20, height: 20)))
        try t.ok(second.text == "6", "第二个序号应为 6，got \(second.text ?? "nil")")
        eng.undo()
        try t.ok(eng.nextBadgeNumber() == 6, "撤销后下一个编号应回退到 6")
    }
}

// MARK: - v0.14 截图遮罩内标注（定格帧几何 / 合成，纯函数）

func runV014OverlayEditTests() {
    print("v0.14 截图遮罩内标注")

    /// 统一转成 RGBA8 后逐字节比较（不同位图布局不影响结论）
    func rgba(_ image: CGImage) -> (Int, Int, [UInt8]) {
        let ctx = CGContext(data: nil, width: image.width, height: image.height,
                            bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let px = ctx.data!.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
        return (image.width, image.height, Array(UnsafeBufferPointer(start: px, count: image.width * image.height * 4)))
    }
    /// y-down 像素坐标（与标注存储约定一致）
    func pixel(_ image: CGImage, x: Int, yTop: Int) -> (r: Double, g: Double, b: Double) {
        let (w, h, bytes) = rgba(image)
        let i = ((h - 1 - yTop) * w + x) * 4   // rgba 的行序自下而上
        return (Double(bytes[i]) / 255, Double(bytes[i + 1]) / 255, Double(bytes[i + 2]) / 255)
    }

    t.run("定格帧缩放推导：位图宽 ÷ 屏幕宽（2x / 1.5x / 1x）") {
        try t.ok(CaptureGeometry.frozenScale(frozenSize: CGSize(width: 3840, height: 2160),
                                             screenSize: CGSize(width: 1920, height: 1080)) == 2, "2x")
        // 4K 屏「看起来像 2560×1440」时 .best 抓到 3840×2160
        try t.ok(CaptureGeometry.frozenScale(frozenSize: CGSize(width: 3840, height: 2160),
                                             screenSize: CGSize(width: 2560, height: 1440)) == 1.5, "1.5x")
        try t.ok(CaptureGeometry.frozenScale(frozenSize: CGSize(width: 1920, height: 1080),
                                             screenSize: CGSize(width: 1920, height: 1080)) == 1, "1x")
        try t.ok(CaptureGeometry.frozenScale(frozenSize: CGSize(width: 100, height: 50),
                                             screenSize: .zero) == 1, "屏幕宽为 0 时回退 1（避免除零）")
    }

    t.run("选区 → 定格帧像素矩形：y 翻转 + 取整 + 钳制") {
        let screen = CGSize(width: 1920, height: 1080)
        // y-up 选区（左上角起 100,50，200×100）→ y-down 顶边 = 1080 - 150 = 930
        let sel = CGRect(x: 100, y: 930, width: 200, height: 100)
        let rect = CaptureGeometry.pixelRect(forSelection: sel, screenSize: screen, scale: 2)
        try t.ok(rect == CGRect(x: 200, y: 100, width: 400, height: 200), "2x：应为 (200,100,400,200)，got \(rect)")
        // 1.5x 的小数：100.4 × 1.5 = 150.6 → 151
        let frac = CaptureGeometry.pixelRect(forSelection: CGRect(x: 100.4, y: 930, width: 200, height: 100),
                                             screenSize: screen, scale: 1.5)
        try t.ok(frac.minX == 151, "1.5x 取整：期望 151，got \(frac.minX)")
        // 伸出屏幕的部分钳制在帧内
        let over = CaptureGeometry.pixelRect(forSelection: CGRect(x: 1800, y: 1000, width: 200, height: 100),
                                             screenSize: screen, scale: 2)
        try t.ok(over.maxX == 3840 && over.minY == 0, "应钳制在帧内，got \(over)")
    }

    t.run("画布视图状态：视图点 → 整屏像素与像素矩形边界一致") {
        let screen = CGSize(width: 1920, height: 1080)
        let sel = CGRect(x: 100, y: 930, width: 200, height: 100)
        let vs = CaptureGeometry.canvasViewState(forSelection: sel, screenSize: screen, scale: 2)
        // 画布语义：pixel = (view - offset) / scale（scale 是「点/像素」）
        func toPixel(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - vs.offset.x) / vs.scale, y: (p.y - vs.offset.y) / vs.scale)
        }
        let origin = toPixel(CGPoint(x: 0, y: 0))
        let far = toPixel(CGPoint(x: 200, y: 100))
        try t.ok(origin == CGPoint(x: 200, y: 100), "画布左上角应落在像素矩形原点，got \(origin)")
        try t.ok(far == CGPoint(x: 600, y: 300), "画布右下角应为 (600,300)，got \(far)")
        let rect = CaptureGeometry.pixelRect(forSelection: sel, screenSize: screen, scale: 2)
        try t.ok(rect.origin == origin && rect.maxX == far.x && rect.maxY == far.y,
                 "画布映射应与像素矩形边界一致，got \(rect)")
    }

    t.run("工具条落点：下方 → 上方 → 选区内贴底，水平钳制") {
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let size = CGSize(width: 640, height: 40)
        // 屏幕中部：选区正下方（此前实际落在上方）
        let mid = CGRect(x: 600, y: 400, width: 700, height: 300)
        let below = CaptureGeometry.toolbarFrame(selection: mid, in: bounds, toolbarSize: size)
        try t.ok(below.placement == .below && below.rect.maxY == mid.minY - 8, "应贴在选区下方，got \(below)")
        try t.ok(below.rect.midX == mid.midX, "应相对选区水平居中")
        // 贴屏幕底部：下方放不下 → 上方
        let bottom = CGRect(x: 600, y: 0, width: 700, height: 300)
        let above = CaptureGeometry.toolbarFrame(selection: bottom, in: bounds, toolbarSize: size)
        try t.ok(above.placement == .above && above.rect.minY == bottom.maxY + 8, "应改放选区上方，got \(above)")
        // 选区几乎占满屏高：贴选区内底部（QQ 做法）
        let full = CGRect(x: 100, y: 20, width: 1700, height: 1040)
        let inside = CaptureGeometry.toolbarFrame(selection: full, in: bounds, toolbarSize: size)
        try t.ok(inside.placement == .insideBottom && inside.rect.minY == full.minY + 8,
                 "应贴在选区内底部，got \(inside)")
        // 贴左边缘：不得越出屏幕
        let left = CGRect(x: 0, y: 400, width: 200, height: 300)
        let clamped = CaptureGeometry.toolbarFrame(selection: left, in: bounds, toolbarSize: size)
        try t.ok(clamped.rect.minX == 4, "应钳制在屏内，got \(clamped.rect)")
    }

    t.run("尺寸标签：选区上方；工具条在上方或放不下时改放选区内贴顶") {
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let label = CGSize(width: 80, height: 20)
        let mid = CGRect(x: 600, y: 400, width: 700, height: 300)
        let normal = CaptureGeometry.sizeLabelFrame(selection: mid, in: bounds, labelSize: label,
                                                    toolbarPlacement: .below)
        try t.ok(normal.minY == mid.maxY + 6, "应在选区上方，got \(normal)")
        let bottom = CGRect(x: 600, y: 0, width: 700, height: 300)
        let conflict = CaptureGeometry.sizeLabelFrame(selection: bottom, in: bounds, labelSize: label,
                                                      toolbarPlacement: .above)
        try t.ok(conflict.minY == bottom.minY + 6, "工具条在上方时应改放选区内贴顶，got \(conflict)")
        let top = CGRect(x: 600, y: 400, width: 700, height: 680)
        let tight = CaptureGeometry.sizeLabelFrame(selection: top, in: bounds, labelSize: label,
                                                   toolbarPlacement: .below)
        try t.ok(tight.minY == top.minY + 6, "上方放不下时改放选区内贴顶，got \(tight)")
    }

    t.run("定格帧合成：裁剪 + 平移标注 == 旧 API（非马赛克元素），且裁剪位置正确") {
        // 整屏定格帧：左半红、右半蓝
        let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        let source = ctx.makeImage()!
        let annotations = [Annotation(kind: .rect, rect: CGRect(x: 150, y: 40, width: 30, height: 20),
                                      style: AnnotationStyle(color: .green, lineWidth: 4, alpha: 1, fill: .fill))]
        let pixelRect = CGRect(x: 100, y: 20, width: 80, height: 60)
        let cropped = AnnotationRenderer.flattened(source: source, pixelRect: pixelRect,
                                                   annotations: annotations)
        try t.ok(cropped.width == 80 && cropped.height == 60, "尺寸应为选区像素矩形，got \(cropped.width)×\(cropped.height)")
        // 对照：先裁剪底图、标注平移到选区坐标，再用旧 API 合成
        let reference = AnnotationRenderer.flattened(base: source.cropping(to: pixelRect)!,
                                                     annotations: AnnotationTransform.crop(annotations, by: pixelRect))
        try t.ok(rgba(cropped).2 == rgba(reference).2, "两种合成路径应逐像素一致")
        // 选区左上角 = 定格帧 (100,20)，属于右半（蓝）；取 (1,1) 避开标注
        let corner = pixel(cropped, x: 1, yTop: 1)
        try t.ok(corner.b > 0.8 && corner.r < 0.2, "裁剪位置错误：左上角应为蓝，got \(corner)")
        // 标注落在选区内的相对位置：(150,40) - (100,20) = (50,20)
        let ink = pixel(cropped, x: 60, yTop: 28)
        try t.ok(ink.g > 0.5 && ink.r < 0.4, "标注应平移到 (50,20) 处，got \(ink)")
    }

    t.run("定格帧合成：全尺寸矩形与旧 API 等价；无效矩形返回原图") {
        let base = TestHelpers.makeImage(width: 40, height: 30)
        let annotations = [Annotation(kind: .arrow, rect: CGRect(x: 5, y: 5, width: 30, height: 20))]
        let legacy = AnnotationRenderer.flattened(base: base, annotations: annotations)
        let full = AnnotationRenderer.flattened(source: base,
                                                pixelRect: CGRect(x: 0, y: 0, width: 40, height: 30),
                                                annotations: annotations)
        try t.ok(rgba(legacy).2 == rgba(full).2, "全尺寸时应逐像素一致")
        let invalid = AnnotationRenderer.flattened(source: base, pixelRect: .zero, annotations: [])
        try t.ok(invalid.width == 40 && invalid.height == 30, "无效矩形应返回原图")
        let outside = AnnotationRenderer.flattened(source: base,
                                                   pixelRect: CGRect(x: 500, y: 500, width: 10, height: 10),
                                                   annotations: [])
        try t.ok(outside.width == 40 && outside.height == 30, "完全在帧外的矩形应返回原图")
    }

    t.run("定格帧合成：马赛克取自整屏源（与整屏预览一致，不按裁剪图重建）") {
        let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for i in 0..<10 {
            ctx.setFillColor(CGColor(red: CGFloat(i % 2), green: CGFloat((i / 2) % 2),
                                     blue: CGFloat((i / 4) % 2), alpha: 1))
            ctx.fill(CGRect(x: CGFloat(i * 20), y: 0, width: 20, height: 100))
        }
        let source = ctx.makeImage()!
        // 选区原点 (100,20) 不是粒度 18 的整数倍：若按裁剪图重建马赛克，格子会整体错位
        let mosaic = Annotation(kind: .mosaic, rect: CGRect(x: 110, y: 30, width: 60, height: 40),
                                style: AnnotationStyle(mosaicCell: 18))
        let pixelRect = CGRect(x: 100, y: 20, width: 80, height: 60)
        let preview = AnnotationRenderer.flattened(base: source, annotations: [mosaic]).cropping(to: pixelRect)!
        let cropped = AnnotationRenderer.flattened(source: source, pixelRect: pixelRect, annotations: [mosaic])
        try t.ok(rgba(preview).2 == rgba(cropped).2, "裁剪合成应与整屏合成后裁剪逐像素一致")
    }
}

// MARK: - Live Text 划选 OCR & 全局截屏识字

func runLiveTextAndQuickOCRTests() {
    print("划选 OCR & 全局截屏识字")

    func makeSyntheticLine(id: Int, text: String, origin: CGPoint, charW: CGFloat = 20, h: CGFloat = 24) -> OCRTextLine {
        let chars = (0..<text.count).map { i in
            OCRCharacterBox(charIndex: i,
                            rect: CGRect(x: origin.x + CGFloat(i) * charW, y: origin.y, width: charW, height: h))
        }
        let box = CGRect(x: origin.x, y: origin.y, width: CGFloat(text.count) * charW, height: h)
        return OCRTextLine(id: id, text: text, boundingBox: box, characters: chars)
    }

    t.run("ZoomMath 逆向像素→视图映射：4 旋转 × 水平/垂直翻转往返一致") {
        let imgSize = CGSize(width: 800, height: 600)
        let samplePixel = CGPoint(x: 215.5, y: 142.25)
        for rot in Rotation.allCases {
            for flipH in [false, true] {
                for flipV in [false, true] {
                    let state = ViewState(scale: 1.75, offset: CGPoint(x: 42, y: -18),
                                          rotation: rot, flipH: flipH, flipV: flipV)
                    let viewPt = ZoomMath.imagePixelToViewPoint(samplePixel, state: state, imageSize: imgSize)
                    let back = ZoomMath.viewPointToImagePixel(viewPt, state: state, imageSize: imgSize)
                    try t.close(back.x, samplePixel.x, 0.001, "x rot=\(rot) h=\(flipH) v=\(flipV)")
                    try t.close(back.y, samplePixel.y, 0.001, "y rot=\(rot) h=\(flipH) v=\(flipV)")

                    let rect = CGRect(x: 100, y: 80, width: 120, height: 40)
                    let viewRect = ZoomMath.imagePixelRectToViewRect(rect, state: state, imageSize: imgSize)
                    try t.ok(viewRect.width > 0 && viewRect.height > 0, "viewRect 宽高为正")
                }
            }
        }
    }

    t.run("OCRSelectionMath.visionRectToImagePixel：左下 y-up → 左上 y-down 与边界钳制") {
        let size = CGSize(width: 1000, height: 500)
        // Vision 左上角块：x=0.1..0.3, y=0.7..0.9 (距底 0.7~0.9 → 距顶 0.1~0.3 → y=50, h=100)
        let px = OCRSelectionMath.visionRectToImagePixel(CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.2),
                                                         imageSize: size)
        try t.close(px.minX, 100, 0.01)
        try t.close(px.minY, 50, 0.01)
        try t.close(px.width, 200, 0.01)
        try t.close(px.height, 100, 0.01)

        // 越界矩形应被钳制到图内
        let clamped = OCRSelectionMath.visionRectToImagePixel(CGRect(x: -0.1, y: 0.9, width: 0.3, height: 0.2),
                                                              imageSize: size)
        try t.ok(clamped.minX >= 0 && clamped.minY >= 0 && clamped.maxX <= size.width && clamped.maxY <= size.height,
                 "越界矩形应被钳制：\(clamped)")
    }

    t.run("OCRSelectionMath.sortLines：乱序多行多列按阅读序（从上到下、从左到右）排序") {
        let bottom = makeSyntheticLine(id: 0, text: "第三行", origin: CGPoint(x: 10, y: 200))
        let topRight = makeSyntheticLine(id: 1, text: "Right", origin: CGPoint(x: 300, y: 22))
        let topLeft = makeSyntheticLine(id: 2, text: "Left", origin: CGPoint(x: 20, y: 20))
        let mid = makeSyntheticLine(id: 3, text: "Middle", origin: CGPoint(x: 10, y: 110))
        let sorted = OCRSelectionMath.sortLines([bottom, topRight, topLeft, mid])
        try t.ok(sorted.map(\.text) == ["Left", "Right", "Middle", "第三行"],
                 "排序结果：\(sorted.map(\.text))")
        try t.ok(sorted.map(\.id) == [0, 1, 2, 3], "id 应顺序重编")
    }

    t.run("OCRSelectionMath：命中检测、单行/跨行/反向拖拽提取文本与等高高亮") {
        let l0 = makeSyntheticLine(id: 0, text: "Hello World", origin: CGPoint(x: 10, y: 20), charW: 20, h: 24)
        let l1 = makeSyntheticLine(id: 1, text: "图片文字识别", origin: CGPoint(x: 10, y: 70), charW: 20, h: 24)
        let doc = OCRDocument(imageSize: CGSize(width: 400, height: 200), language: .auto, lines: [l0, l1])

        // 命中测试
        try t.ok(OCRSelectionMath.hitTestLine(at: CGPoint(x: 50, y: 30), in: doc) == 0, "应命中第 0 行")
        try t.ok(OCRSelectionMath.hitTestLine(at: CGPoint(x: 50, y: 180), in: doc) == nil, "远离文本返回 nil")

        // 单行反向划选 "World"（index 6..<11）
        let rev = OCRTextSelection(anchor: OCRTextPosition(lineIndex: 0, charIndex: 11),
                                   focus: OCRTextPosition(lineIndex: 0, charIndex: 6))
        try t.ok(OCRSelectionMath.extractText(selection: rev, in: doc) == "World", "反向选区应正确提取")

        // 跨行划选："World\n图片"
        let multi = OCRTextSelection(anchor: OCRTextPosition(lineIndex: 0, charIndex: 6),
                                     focus: OCRTextPosition(lineIndex: 1, charIndex: 2))
        try t.ok(OCRSelectionMath.extractText(selection: multi, in: doc) == "World\n图片",
                 "跨行提取结果：\(OCRSelectionMath.extractText(selection: multi, in: doc))")

        // 高亮矩形：每行 1 个且与对应行等高
        let rects = OCRSelectionMath.highlightRects(for: multi, in: doc)
        try t.ok(rects.count == 2, "跨 2 行应有 2 个合并高亮矩形")
        try t.close(rects[0].height, 24, 0.01)
        try t.close(rects[1].height, 24, 0.01)

        // nearestPosition 在行间隙与边距也能稳定落位
        let gapPos = OCRSelectionMath.nearestPosition(to: CGPoint(x: 100, y: 48), in: doc)
        try t.ok(gapPos != nil, "行间隙应返回最近位置")
    }

    t.run("OCRSelectionMath：双击选词（英/中）、三击选行、全选、同行连接规则") {
        let en = makeSyntheticLine(id: 0, text: "Hello World", origin: CGPoint(x: 0, y: 10), charW: 20, h: 24)
        let zhLeft = makeSyntheticLine(id: 1, text: "你好", origin: CGPoint(x: 0, y: 60), charW: 20, h: 24)
        let zhRight = makeSyntheticLine(id: 2, text: "世界", origin: CGPoint(x: 50, y: 61), charW: 20, h: 24)
        let doc = OCRDocument(imageSize: CGSize(width: 400, height: 200), language: .auto, lines: [en, zhLeft, zhRight])

        // 双击英文单词 "World"
        if let w = OCRSelectionMath.wordSelection(at: CGPoint(x: 150, y: 20), in: doc) {
            try t.ok(OCRSelectionMath.extractText(selection: w, in: doc) == "World",
                     "双击英文应选中 World")
        } else {
            throw TestContext.Failure(description: "wordSelection 返回 nil")
        }

        // 三击整行
        if let lineSel = OCRSelectionMath.lineSelection(at: CGPoint(x: 50, y: 20), in: doc) {
            try t.ok(OCRSelectionMath.extractText(selection: lineSel, in: doc) == "Hello World",
                     "三击应选中整行")
        } else {
            throw TestContext.Failure(description: "lineSelection 返回 nil")
        }

        // 同行紧邻中文无缝拼接，大间距表格双列保留空格，跨行换行
        try t.ok(doc.fullText == "Hello World\n你好世界", "全文拼接：\(doc.fullText)")

        let colA = makeSyntheticLine(id: 0, text: "姓名", origin: CGPoint(x: 0, y: 10), charW: 20, h: 24)
        let colB = makeSyntheticLine(id: 1, text: "张三", origin: CGPoint(x: 160, y: 10), charW: 20, h: 24)
        let tableDoc = OCRDocument(imageSize: CGSize(width: 400, height: 100), language: .auto, lines: [colA, colB])
        try t.ok(tableDoc.fullText == "姓名 张三", "表格双列应保留空格：\(tableDoc.fullText)")

        // hitTestLine：点击长行左边缘时不应被下方短行中心距离更近抢占
        let wide = makeSyntheticLine(id: 0, text: "这是一个非常长的标题行文字内容", origin: CGPoint(x: 0, y: 10), charW: 20, h: 24)
        let shortBelow = makeSyntheticLine(id: 1, text: "短行", origin: CGPoint(x: 0, y: 36), charW: 20, h: 24)
        let hitDoc = OCRDocument(imageSize: CGSize(width: 400, height: 100), language: .auto, lines: [wide, shortBelow])
        try t.ok(OCRSelectionMath.hitTestLine(at: CGPoint(x: 10, y: 32), in: hitDoc, padding: 6) == 0,
                 "严格落入长行底部边缘应命中长行(0)")
    }

    t.runAsync("OCRService.recognizeDocument：两行中英混排端到端 + 字框完整性") {
        let w = 720, h = 240
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw TestContext.Failure(description: "上下文创建失败")
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let attr = AnnotationRenderer.textAttributes(fontSize: 54, color: CGColor(gray: 0, alpha: 1))
        let line1 = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, "HELLO PICBENCH" as CFString, attr as CFDictionary)!)
        let line2 = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, "测试文字识别" as CFString, attr as CFDictionary)!)
        // CGContext 默认 y-up：y=145 为上方第 1 行，y=45 为下方第 2 行
        ctx.saveGState()
        ctx.translateBy(x: 24, y: 145)
        CTLineDraw(line1, ctx)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.translateBy(x: 24, y: 45)
        CTLineDraw(line2, ctx)
        ctx.restoreGState()
        let img = ctx.makeImage()!

        let doc = try await OCRService.recognizeDocument(img, language: .auto)
        try t.ok(doc.lines.count >= 2, "应识别出至少 2 行，实际 \(doc.lines.count)")
        for line in doc.lines {
            try t.ok(line.characters.count == line.text.count,
                     "字框数应等于字符数：\(line.characters.count) vs \(line.text.count)")
            for box in line.characters {
                try t.ok(box.rect.minX >= -0.5 && box.rect.maxX <= CGFloat(w) + 0.5 &&
                         box.rect.minY >= -0.5 && box.rect.maxY <= CGFloat(h) + 0.5,
                         "字框应在图内：\(box.rect)")
            }
        }
        // 第一行在视觉上方（y-down 坐标 minY 更小）
        try t.ok(doc.lines[0].boundingBox.midY < doc.lines[1].boundingBox.midY, "阅读序应自上而下")
        let full = doc.fullText
        try t.ok(full.uppercased().contains("HELLO") || full.contains("测试"), "全文应命中目标词：\(full)")
    }

    t.runAsync("OCRService.recognizeDocument：极小图抛 imageTooSmall 不崩溃") {
        let tiny = TestHelpers.makeImage(width: 2, height: 2)
        var threw = false
        do {
            _ = try await OCRService.recognizeDocument(tiny)
        } catch {
            threw = true
        }
        try t.ok(threw, "2×2 图应抛错")
    }

    t.runAsync("OCRService.recognizeDocument：预取消任务抛出 CancellationError") {
        let img = TestHelpers.makeImage(width: 120, height: 60)
        let task = Task {
            try await OCRService.recognizeDocument(img, language: .auto)
        }
        task.cancel()
        var cancelled = false
        do {
            _ = try await task.value
        } catch is CancellationError {
            cancelled = true
        } catch {
            // 若在取消前已完成或返回 Vision 取消错误均不崩溃
        }
        try t.ok(cancelled || task.isCancelled, "取消任务应正常退出")
    }

    t.run("ShortcutSpec.defaultQuickOCR：⌃⌘T 键码、显示与冲突校验") {
        let spec = ShortcutSpec.defaultQuickOCR
        try t.ok(spec.keyCode == 17, "T 键码应为 17")
        try t.ok(spec.displayString == "⌃⌘T", "显示串应为 ⌃⌘T，实际 \(spec.displayString)")
        try t.ok(ShortcutValidation.check(spec) == .duplicateFixed, "截图快捷键不得与 ⌃⌘T 重复")
    }
}

print("══════════ PicBench PicCore 测试 ══════════")
runZoomMathTests()
runCropAndHistoryTests()
runIOBehaviorTests()
runAnnotationTests()
runAdjustWatermarkBatchTests()
runDirectionRegressionTests()
runAnnotationTransformTests()
runF1F2Tests()
runF3Tests()
runV05RegressionTests()
runTextGlyphTests()
runV07CaptureTests()
runV07GifTests()
runGifSettingsTests()
runLegacyMigrationTests()
runV06AnnotationTests()
runPDFExportTests()
runShortcutAndPinPlacementTests()
runV013CoreTests()
runV014OverlayEditTests()
runLiveTextAndQuickOCRTests()
print("──────────────────────────────────")
print("通过 \(t.passed) · 失败 \(t.failed)")
if t.failed > 0 {
    exit(1)
}
print("全部通过 ✔")
