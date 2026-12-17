import UIKit
import CoreGraphics

/// 画像をスレッドをまたいで渡すための入れ物(作成後に中身は変えない)
struct ImageBox: @unchecked Sendable {
    let cgImage: CGImage
}

/// 選んだホールド1個分の範囲
struct HoldMask: Sendable {
    /// 作業用サイズの配列。0 以外が選択範囲
    var pixels: [UInt8]
    var minX: Int
    var minY: Int
    var maxX: Int
    var maxY: Int

    /// 範囲が空になったか
    var isEmpty: Bool { maxX < minX || maxY < minY }

    /// 消しゴムで削ったあとに、範囲の外枠を求め直す
    mutating func recomputeBounds(width: Int) {
        var nMinX = Int.max
        var nMinY = Int.max
        var nMaxX = -1
        var nMaxY = -1
        if !isEmpty {
            for y in minY...maxY {
                let row = y * width
                for x in minX...maxX where pixels[row + x] != 0 {
                    if x < nMinX { nMinX = x }
                    if x > nMaxX { nMaxX = x }
                    if y < nMinY { nMinY = y }
                    if y > nMaxY { nMaxY = y }
                }
            }
        }
        if nMaxX < 0 {
            minX = 0
            minY = 0
            maxX = -1
            maxY = -1
        } else {
            minX = nMinX
            minY = nMinY
            maxX = nMaxX
            maxY = nMaxY
        }
    }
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

    /// 投げ縄:なぞった線(画素の座標、左上が原点)で囲まれた内側を選択範囲にする
    static func polygonMask(_ points: [CGPoint], width: Int, height: Int) -> HoldMask? {
        guard points.count >= 3 else { return nil }
        var buffer = [UInt8](repeating: 0, count: width * height)
        let space = CGColorSpaceCreateDeviceGray()
        buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width,
                                          space: space,
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            // 左上を原点にする
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.setShouldAntialias(false)
            context.setFillColor(gray: 1, alpha: 1)
            context.beginPath()
            context.addLines(between: points)
            context.closePath()
            context.fillPath()
        }

        var minX = Int.max
        var minY = Int.max
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where buffer[row + x] != 0 {
                buffer[row + x] = 255
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        if maxX < 0 { return nil }
        return HoldMask(pixels: buffer, minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    /// なぞった線のガタつきを、前後の点の平均でならす(閉じた線として扱う)
    static func smoothClosed(_ points: [CGPoint], window: Int = 9) -> [CGPoint] {
        let n = points.count
        guard n > window else { return points }
        let half = window / 2
        var result: [CGPoint] = []
        result.reserveCapacity(n)
        for i in 0..<n {
            var sx: CGFloat = 0
            var sy: CGFloat = 0
            for k in -half...half {
                let p = points[(i + k + n) % n]
                sx += p.x
                sy += p.y
            }
            result.append(CGPoint(x: sx / CGFloat(window), y: sy / CGFloat(window)))
        }
        return result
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
