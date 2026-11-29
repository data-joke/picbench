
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

    public static func recognizeText(_ image: CGImage,
                                     language: OCRLanguage = .auto) async throws -> String {
        // Vision 对任一边 ≤2px 的图像报 Code=13，提前拦截
        guard image.width > 2, image.height > 2 else {
            throw OCRError.imageTooSmall
        }
        let once = OnceResume()
        return try await withCheckedThrowingContinuation { cont in
            let request = VNRecognizeTextRequest { req, error in
                once.run {
                    if let error {
                        cont.resume(throwing: error)
                        return
                    }
                    let lines = (req.results ?? []).compactMap { obs -> String? in
                        guard let recognized = obs as? VNRecognizedTextObservation else { return nil }
                        return recognized.topCandidates(1).first?.string
                    }
                    cont.resume(returning: lines.joined(separator: "\n"))
                }
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = language.visionLanguages
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try handler.perform([request])
                } catch {
                    once.run {
                        cont.resume(throwing: error)
                    }
                }
            }
        }
    }
}
