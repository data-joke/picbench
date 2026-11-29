import Foundation
import CoreGraphics
import CoreImage

// MARK: - 调整参数

public struct AdjustmentValues: Codable, Equatable, Sendable {
    /// 亮度 -0.5~0.5（0 = 原图）
    public var brightness: Double = 0
    /// 对比度 0.5~1.5（1 = 原图）
    public var contrast: Double = 1
    /// 饱和度 0~2（1 = 原图）
    public var saturation: Double = 1
    /// 色温 3000~9000（6500 = 中性）
    public var temperature: Double = 6500
    /// 锐化 0~1（0 = 关）
    public var sharpen: Double = 0

    public init(brightness: Double = 0, contrast: Double = 1, saturation: Double = 1,
                temperature: Double = 6500, sharpen: Double = 0) {
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.temperature = temperature
        self.sharpen = sharpen
    }

    public var isIdentity: Bool {
        self == AdjustmentValues()
    }

    /// 滤镜预设
    public struct Preset: Identifiable {
        public let id: String
        public let name: String
        public let values: AdjustmentValues
    }

    public static let presets: [Preset] = [
        Preset(id: "original", name: "原片", values: AdjustmentValues()),
        Preset(id: "mono", name: "黑白", values: AdjustmentValues(saturation: 0)),
        Preset(id: "vintage", name: "复古", values: AdjustmentValues(contrast: 1.1, saturation: 0.8, temperature: 5200)),
        Preset(id: "cool", name: "冷调", values: AdjustmentValues(contrast: 1.05, temperature: 8200)),
        Preset(id: "warm", name: "暖调", values: AdjustmentValues(saturation: 1.1, temperature: 4600)),
    ]
}

// MARK: - 渲染

public enum Adjustments {

    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// 应用调整滤镜链
    public static func apply(_ values: AdjustmentValues, to input: CIImage) -> CIImage {
        var image = input

        // 色温（CITemperatureAndTint 的 inputNeutral/targetNeutral 是两分量向量 [温度, tint]；
        // 此前传三分量 RGB 向量，输出全黑——复古/冷调/暖调预设全灭，实测修正）
        if values.temperature != 6500 {
            let t = (values.temperature - 6500) / 6500   // -0.54~0.38
            if let filter = CIFilter(name: "CITemperatureAndTint") {
                filter.setValue(image, forKey: kCIInputImageKey)
                filter.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
                // 目标温度 <6500 = 暖（R>B），>6500 = 冷（B>R）
                filter.setValue(CIVector(x: 6500 + CGFloat(t) * 3000, y: 0), forKey: "inputTargetNeutral")
                image = filter.outputImage ?? image
            }
        }

        // 亮度/对比/饱和
        if values.brightness != 0 || values.contrast != 1 || values.saturation != 1 {
            if let filter = CIFilter(name: "CIColorControls") {
                filter.setValue(image, forKey: kCIInputImageKey)
                filter.setValue(Float(values.brightness), forKey: kCIInputBrightnessKey)
                filter.setValue(Float(values.contrast), forKey: kCIInputContrastKey)
                filter.setValue(Float(values.saturation), forKey: kCIInputSaturationKey)
                image = filter.outputImage ?? image
            }
        }

        // 锐化
        if values.sharpen > 0 {
            if let filter = CIFilter(name: "CISharpenLuminance") {
                filter.setValue(image, forKey: kCIInputImageKey)
                filter.setValue(Float(values.sharpen), forKey: kCIInputSharpnessKey)
                image = filter.outputImage ?? image
            }
        }
        return image.cropped(to: input.extent)
    }

    /// CGImage 全量渲染（保留源色彩空间；此前统一输出 DeviceRGB，宽色域图被降级）
    public static func render(_ image: CGImage, values: AdjustmentValues) -> CGImage {
        guard !values.isIdentity else { return image }
        let ci = CIImage(cgImage: image)
        let out = apply(values, to: ci)
        let cs = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return context.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: cs) ?? image
    }
}
