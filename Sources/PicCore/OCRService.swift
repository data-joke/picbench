import Foundation
import CoreGraphics
@preconcurrency import Vision

// MARK: - 本地 OCR（Vision，中文+英文）

/// 一次性 resume 闸门：Vision 对过小图像会先经 completion 回调报错、
/// perform 再抛同一错误，双路 resume continuation 会 SIGTRAP（实测 1×2 图必崩）
final class OnceResume: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}

/// 线程安全的请求取消盒（跨 Task cancellation handler 与后台队列共享）
private final class RequestCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: VNRecognizeTextRequest?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func install(_ req: VNRecognizeTextRequest) {
        lock.lock()
        let alreadyCancelled = cancelled
        request = req
        lock.unlock()
        if alreadyCancelled {
            req.cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let req = request
        lock.unlock()
        req?.cancel()
    }
}

/// OCR 识别语言（auto = 中英混合，保持旧行为）
public enum OCRLanguage: String, Codable, CaseIterable, Sendable {
    case auto
    case chinese
    case english

    public var displayName: String {
        switch self {
        case .auto: return "自动（中英）"
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }

    public var visionLanguages: [String] {
        switch self {
        case .auto: return ["zh-Hans", "en-US"]
        case .chinese: return ["zh-Hans"]
        case .english: return ["en-US"]
        }
    }
}

public enum OCRService {
    public enum OCRError: Error, LocalizedError {
        case imageTooSmall
        public var errorDescription: String? {
            switch self {
            case .imageTooSmall: return "图像尺寸太小，无法识别文字"
            }
        }
    }

    /// 识别纯文本（供全局截屏 OCR 与全文面板使用，不做逐字包围盒查询以保持最低耗时）
    public static func recognizeText(_ image: CGImage,
                                     language: OCRLanguage = .auto) async throws -> String {
        let doc = try await performOCR(image, language: language, includeCharacters: false)
        return doc.fullText
    }

    /// 识别结构化布局（含阅读序行框与逐字包围盒，供主窗口划选文字模式使用）
    public static func recognizeDocument(_ image: CGImage,
                                         language: OCRLanguage = .auto) async throws -> OCRDocument {
        try await performOCR(image, language: language, includeCharacters: true)
    }

    // MARK: - 核心执行

    private static func performOCR(_ image: CGImage,
                                   language: OCRLanguage,
                                   includeCharacters: Bool) async throws -> OCRDocument {
        // Vision 对任一边 ≤2px 的图像报 Code=13，提前拦截
        guard image.width > 2, image.height > 2 else {
            throw OCRError.imageTooSmall
        }
        try Task.checkCancellation()

        let originalSize = CGSize(width: image.width, height: image.height)
        // 超大照片（>16MP 且非窄长截图）降采样后喂 Vision，缩短 Intel 耗时；坐标仍按原图尺寸还原
        let inputImage = preparedImageForVision(image)
        let cancelBox = RequestCancelBox()

        return try await withTaskCancellationHandler {
            let once = OnceResume()
            return try await withCheckedThrowingContinuation { cont in
                let request = VNRecognizeTextRequest { req, error in
                    once.run {
                        // GCD / Vision 回调脱离 Swift Task 上下文，必须读 cancelBox 而非 Task.isCancelled；
                        // 且先于 error 判断，避免 request.cancel() 触发的取消错误被误报为识别失败
                        if cancelBox.isCancelled {
                            cont.resume(throwing: CancellationError())
                            return
                        }
                        if let error {
                            cont.resume(throwing: error)
                            return
                        }
                        let observations = (req.results ?? []).compactMap { $0 as? VNRecognizedTextObservation }
                        let doc = buildDocument(from: observations,
                                                imageSize: originalSize,
                                                language: language,
                                                includeCharacters: includeCharacters)
                        cont.resume(returning: doc)
                    }
                }
                request.recognitionLevel = .accurate
                request.recognitionLanguages = language.visionLanguages
                request.usesLanguageCorrection = true
                cancelBox.install(request)

                let handler = VNImageRequestHandler(cgImage: inputImage, options: [:])
                DispatchQueue.global(qos: .userInitiated).async {
                    if cancelBox.isCancelled {
                        once.run { cont.resume(throwing: CancellationError()) }
                        return
                    }
                    do {
                        try handler.perform([request])
                    } catch {
                        once.run {
                            if cancelBox.isCancelled {
                                cont.resume(throwing: CancellationError())
                            } else {
                                cont.resume(throwing: error)
                            }
                        }
                    }
                }
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    /// 超大常规图降采样保护（排除窄长截图，避免小字模糊）
    private static func preparedImageForVision(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        guard w * h > 16_000_000, min(w, h) > 2500 else { return image }
        let scale = 3200.0 / Double(min(w, h))
        let target = CGSize(width: max(3, (Double(w) * scale).rounded()),
                            height: max(3, (Double(h) * scale).rounded()))
        return ImageOps.resize(image, to: target)
    }

    /// 将 Vision 识别观察对象转为像素 y-down 坐标的阅读序 `OCRDocument`
    private static func buildDocument(from observations: [VNRecognizedTextObservation],
                                      imageSize: CGSize,
                                      language: OCRLanguage,
                                      includeCharacters: Bool) -> OCRDocument {
        var rawLines: [OCRTextLine] = []
        rawLines.reserveCapacity(observations.count)
        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let text = candidate.string
            guard !text.isEmpty else { continue }
            let lineRect = OCRSelectionMath.visionRectToImagePixel(obs.boundingBox, imageSize: imageSize)
            guard lineRect.width > 0, lineRect.height > 0 else { continue }

            let charBoxes: [OCRCharacterBox]
            if includeCharacters {
                charBoxes = extractCharacterBoxes(for: candidate,
                                                  text: text,
                                                  lineRect: lineRect,
                                                  imageSize: imageSize)
            } else {
                // 纯文本路径无需逐字框，用整行均分占位（仅 fullText 切片需要 count 对齐）
                charBoxes = interpolatedBoxes(count: text.count, within: lineRect)
            }

            rawLines.append(OCRTextLine(id: rawLines.count,
                                        text: text,
                                        boundingBox: lineRect,
                                        characters: charBoxes,
                                        confidence: candidate.confidence))
        }
        let sorted = OCRSelectionMath.sortLines(rawLines)
        return OCRDocument(imageSize: imageSize, language: language, lines: sorted)
    }

    /// 提取每个 Swift Character 的像素包围盒，缺失项（空格/特殊符号）按相邻字框插值补齐
    private static func extractCharacterBoxes(for candidate: VNRecognizedText,
                                              text: String,
                                              lineRect: CGRect,
                                              imageSize: CGSize) -> [OCRCharacterBox] {
        let count = text.count
        guard count > 0 else { return [] }
        var rawRects: [CGRect?] = []
        rawRects.reserveCapacity(count)

        var idx = text.startIndex
        while idx < text.endIndex {
            let next = text.index(after: idx)
            if let box = try? candidate.boundingBox(for: idx..<next) {
                let px = OCRSelectionMath.visionRectToImagePixel(box.boundingBox, imageSize: imageSize)
                rawRects.append(px.width > 0.2 ? px : nil)
            } else {
                rawRects.append(nil)
            }
            idx = next
        }

        // 若全部缺失则退回整行等分
        if rawRects.allSatisfy({ $0 == nil }) {
            return interpolatedBoxes(count: count, within: lineRect)
        }

        // 逐段插值填补 nil 空洞，保证字符框无缺失且横向连续
        var filled: [CGRect] = Array(repeating: .zero, count: count)
        var i = 0
        while i < count {
            if let r = rawRects[i] {
                filled[i] = r
                i += 1
                continue
            }
            // 找到连续 nil 区间 [i..<j]
            var j = i
            while j < count && rawRects[j] == nil { j += 1 }
            let leftEdge: CGFloat = (i > 0) ? filled[i - 1].maxX : lineRect.minX
            let rightEdge: CGFloat = (j < count) ? (rawRects[j]?.minX ?? lineRect.maxX) : lineRect.maxX
            let span = max(0, rightEdge - leftEdge)
            let gapCount = CGFloat(j - i)
            let step = span / max(1, gapCount)
            for k in i..<j {
                let x = leftEdge + CGFloat(k - i) * step
                filled[k] = CGRect(x: x, y: lineRect.minY, width: max(step, 0.5), height: lineRect.height)
            }
            i = j
        }

        return filled.enumerated().map { OCRCharacterBox(charIndex: $0.offset, rect: $0.element) }
    }

    private static func interpolatedBoxes(count: Int, within lineRect: CGRect) -> [OCRCharacterBox] {
        guard count > 0 else { return [] }
        let step = lineRect.width / CGFloat(count)
        return (0..<count).map { i in
            OCRCharacterBox(charIndex: i,
                            rect: CGRect(x: lineRect.minX + CGFloat(i) * step,
                                         y: lineRect.minY,
                                         width: step,
                                         height: lineRect.height))
        }
    }
}
