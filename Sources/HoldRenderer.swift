import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

/// 縁取りの色
enum OutlineColor: String, CaseIterable, Identifiable, Sendable {
    case yellow = "黄"
    case red = "赤"
    case green = "緑"
    case cyan = "水色"
    case white = "白"

    var id: String { rawValue }

    var ciColor: CIColor {
        switch self {
        case .yellow: return CIColor(red: 1.0, green: 0.85, blue: 0.0)
        case .red: return CIColor(red: 1.0, green: 0.2, blue: 0.2)
        case .green: return CIColor(red: 0.2, green: 1.0, blue: 0.3)
        case .cyan: return CIColor(red: 0.2, green: 0.85, blue: 1.0)
        case .white: return CIColor(red: 1.0, green: 1.0, blue: 1.0)
        }
    }
}

/// 表示・保存の設定
struct RenderSettings: Equatable, Sendable {
    /// 背景の暗さ(0 = モノクロにするだけ)
    var dim: Double = 1.2
    /// 選んだホールドに縁取りを付ける
    var outline: Bool = true
    var outlineColor: OutlineColor = .yellow
}

/// 選んだホールドは元の色、それ以外はモノクロで暗くした画像を作る
final class HoldRenderer: @unchecked Sendable {
    private let context = CIContext()

    func render(base: CGImage, mask: [UInt8], maskWidth: Int, maskHeight: Int, settings: RenderSettings) -> CGImage? {
        // 何も選んでいないときは元の画像のまま
        guard mask.contains(where: { $0 != 0 }),
              let maskCG = ImageTools.maskImage(mask, width: maskWidth, height: maskHeight)
        else { return base }

        let original = CIImage(cgImage: base)
        let extent = original.extent

        // 背景:モノクロにして暗くする
        let mono = CIFilter.colorControls()
        mono.inputImage = original
        mono.saturation = 0
        mono.brightness = 0
        mono.contrast = 1
        var background: CIImage = mono.outputImage ?? original
        if settings.dim > 0 {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = background
            exposure.ev = Float(-settings.dim)
            background = exposure.outputImage ?? background
        }

        // マスクを元画像の大きさに拡大し、境目を少しぼかす
        let scaleX: CGFloat = extent.width / CGFloat(maskWidth)
        let scaleY: CGFloat = extent.height / CGFloat(maskHeight)
        let hardMask = CIImage(cgImage: maskCG)
            .samplingLinear()
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .cropped(to: extent)
        let feather: Double = max(1.0, Double(scaleX) * 0.8)
        let softMask = hardMask.clampedToExtent()
            .applyingGaussianBlur(sigma: feather)
            .cropped(to: extent)

        let blend = CIFilter.blendWithMask()
        blend.inputImage = original
        blend.backgroundImage = background
        blend.maskImage = softMask
        var result: CIImage = blend.outputImage ?? original

        // 縁取り:ホールドの外側だけに細い線を描く(ホールドの中は隠さない)
        if settings.outline {
            let grow = CIFilter.morphologyMaximum()
            grow.inputImage = hardMask.clampedToExtent()
            grow.radius = Float(max(1.5, Double(extent.width) / 600.0))
            let difference = CIFilter.differenceBlendMode()
            difference.inputImage = grow.outputImage?.cropped(to: extent)
            difference.backgroundImage = hardMask
            if let edges = difference.outputImage?.cropped(to: extent) {
                let colorImage = CIImage(color: settings.outlineColor.ciColor).cropped(to: extent)
                let outline = CIFilter.blendWithMask()
                outline.inputImage = colorImage
                outline.backgroundImage = result
                outline.maskImage = edges
                result = outline.outputImage ?? result
            }
        }

        return context.createCGImage(result, from: extent)
    }
}
