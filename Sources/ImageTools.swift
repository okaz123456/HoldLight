import UIKit
import CoreGraphics

/// 画像をスレッドをまたいで渡すための入れ物(作成後に中身は変えない)
struct ImageBox: @unchecked Sendable {
    let cgImage: CGImage
}

/// 選んだホールド1個分の範囲
struct HoldMask: Sendable {
    /// 作業用サイズの配列。0 以外が選択範囲
    let pixels: [UInt8]
    let minX: Int
    let minY: Int
    let maxX: Int
    let maxY: Int
}

/// 切り出しの結果
enum SegmentOutcome: Sendable {
    case success(HoldMask)
    case tooLarge
    case notFound
    case unavailable
}

enum ImageTools {

    /// 写真の向きを補正し、長辺が maxSide 以下になるように縮小する
    static func uprightImage(_ image: UIImage, maxSide: CGFloat) -> CGImage? {
        let pixelWidth: CGFloat = image.size.width * image.scale
        let pixelHeight: CGFloat = image.size.height * image.scale
        let longSide: CGFloat = max(pixelWidth, pixelHeight)
        guard longSide > 0 else { return nil }
        let ratio: CGFloat = min(1.0, maxSide / longSide)
        let target = CGSize(width: floor(pixelWidth * ratio), height: floor(pixelHeight * ratio))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let result = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return result.cgImage
    }

    /// CGImage を長辺 maxSide 以下に縮小する
    static func resized(_ image: CGImage, maxSide: Int) -> CGImage? {
        let width = image.width
        let height = image.height
        let ratio: Double = min(1.0, Double(maxSide) / Double(max(width, height)))
        let targetWidth = max(1, Int((Double(width) * ratio).rounded()))
        let targetHeight = max(1, Int((Double(height) * ratio).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                      width: targetWidth,
                                      height: targetHeight,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }

    /// RGBA(各8bit)の画素配列を取り出す。先頭の行が画像の上端
    static func rgbaPixels(_ image: CGImage) -> [UInt8] {
        let width = image.width
        let height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return buffer }
        buffer.withUnsafeMutableBytes { raw in
            if let context = CGContext(data: raw.baseAddress,
                                       width: width,
                                       height: height,
                                       bitsPerComponent: 8,
                                       bytesPerRow: width * 4,
                                       space: space,
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        return buffer
    }

    /// 0 / 255 の配列をグレースケール画像にする
    static func maskImage(_ mask: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(mask) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width,
                       height: height,
                       bitsPerComponent: 8,
                       bitsPerPixel: 8,
                       bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: true,
                       intent: .defaultIntent)
    }
}
