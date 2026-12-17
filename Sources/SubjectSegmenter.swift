import Foundation
import CoreGraphics
import CoreVideo
import Vision

/// 方式B「物体(iOS)」:iOS 標準の「被写体の切り抜き」で物体ごとの範囲を求める
final class SubjectSegmenter: @unchecked Sendable {
    /// 物体の番号を並べた配列(0 は背景)。先頭の行が画像の上端
    private let labels: [UInt8]
    private let labelWidth: Int
    private let labelHeight: Int

    /// 画像1枚につき1回だけ解析する(数秒かかることがある)
    init?(image: CGImage) throws {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        guard let observation = request.results?.first else { return nil }

        let buffer = observation.instanceMask
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let pointer = base.assumingMemoryBound(to: UInt8.self)

        var values = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                values[y * w + x] = pointer[y * bytesPerRow + x]
            }
        }
        labels = values
        labelWidth = w
        labelHeight = h
    }

    /// タップした位置(作業用サイズの座標)にある物体の範囲を返す
    func mask(atX x: Int, y: Int, width: Int, height: Int, maxFraction: Double = 0.4) -> SegmentOutcome {
        guard x >= 0, y >= 0, x < width, y < height else { return .notFound }
        let lx = min(labelWidth - 1, x * labelWidth / width)
        let ly = min(labelHeight - 1, y * labelHeight / height)
        let target = labels[ly * labelWidth + lx]
        if target == 0 { return .notFound }

        var output = [UInt8](repeating: 0, count: width * height)
        var count = 0
        var minX = Int.max
        var minY = Int.max
        var maxX = -1
        var maxY = -1
        for yy in 0..<height {
            let sy = min(labelHeight - 1, yy * labelHeight / height)
            for xx in 0..<width {
                let sx = min(labelWidth - 1, xx * labelWidth / width)
                if labels[sy * labelWidth + sx] == target {
                    output[yy * width + xx] = 255
                    count += 1
                    if xx < minX { minX = xx }
                    if xx > maxX { maxX = xx }
                    if yy < minY { minY = yy }
                    if yy > maxY { maxY = yy }
                }
            }
        }
        if maxX < 0 { return .notFound }
        // 壁全体が1つの物体と判定された場合は使わない
        if Double(count) > Double(width * height) * maxFraction { return .tooLarge }
        return .success(HoldMask(pixels: output, minX: minX, minY: minY, maxX: maxX, maxY: maxY))
    }
}
