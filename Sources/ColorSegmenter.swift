import Foundation
import CoreGraphics
import CoreImage

/// 方式A「色」:タップした点の色に近い隣の画素を広げて、ホールドの範囲を求める
final class ColorSegmenter: @unchecked Sendable {
    let width: Int
    let height: Int
    /// 各画素の L, a, b を順に並べた配列(作成後は変更しない)
    private let lab: [Float]

    init?(image: CGImage) {
        // 細かい模様やノイズの影響を減らすため、少しぼかしてから使う
        let source = CIImage(cgImage: image)
        let blurred = source.clampedToExtent()
            .applyingGaussianBlur(sigma: 1.2)
            .cropped(to: source.extent)
        guard let smooth = CIContext().createCGImage(blurred, from: source.extent) else { return nil }
        width = smooth.width
        height = smooth.height
        lab = ColorSegmenter.makeLab(ImageTools.rgbaPixels(smooth), count: smooth.width * smooth.height)
    }

    /// tolerance:基準色からの許容幅(Lab の距離)。大きいほど広がる
    /// maxFraction:画像全体に対する上限。超えたら壁まで広がったとみなす
    func segment(seedX: Int, seedY: Int, tolerance: Float, maxFraction: Float = 0.12) -> SegmentOutcome {
        let w = width
        let h = height
        let n = w * h
        guard seedX >= 0, seedY >= 0, seedX < w, seedY < h else { return .notFound }

        let maxCount = Int(Float(n) * maxFraction)
        let tol2: Float = tolerance * tolerance
        let step: Float = max(tolerance * 0.5, 4)
        let step2: Float = step * step
        let lightWeight: Float = 0.5   // 明るさの差は軽く見る(影・照明のむら対策)

        var region = [UInt8](repeating: 0, count: n)
        var minX = seedX
        var maxX = seedX
        var minY = seedY
        var maxY = seedY
        var tooLarge = false

        lab.withUnsafeBufferPointer { c in
            // タップ位置のまわり 5×5 の平均色を基準にする
            var sumL: Float = 0
            var sumA: Float = 0
            var sumB: Float = 0
            var k: Float = 0
            for yy in max(0, seedY - 2)...min(h - 1, seedY + 2) {
                for xx in max(0, seedX - 2)...min(w - 1, seedX + 2) {
                    let i = (yy * w + xx) * 3
                    sumL += c[i]
                    sumA += c[i + 1]
                    sumB += c[i + 2]
                    k += 1
                }
            }
            let seedL: Float = sumL / k
            let seedA: Float = sumA / k
            let seedB: Float = sumB / k

            let start = seedY * w + seedX
            var queue: [Int] = [start]
            queue.reserveCapacity(8192)
            region[start] = 1
            var head = 0

            while head < queue.count {
                let p = queue[head]
                head += 1
                let px = p % w
                let py = p / w
                let pi = p * 3

                for dir in 0..<4 {
                    var qx = px
                    var qy = py
                    switch dir {
                    case 0: qx -= 1
                    case 1: qx += 1
                    case 2: qy -= 1
                    default: qy += 1
                    }
                    if qx < 0 || qy < 0 || qx >= w || qy >= h { continue }
                    let q = qy * w + qx
                    if region[q] != 0 { continue }
                    let qi = q * 3

                    // 基準色との差
                    let dL: Float = (c[qi] - seedL) * lightWeight
                    let dA: Float = c[qi + 1] - seedA
                    let dB: Float = c[qi + 2] - seedB
                    let dSeed: Float = dL * dL + dA * dA + dB * dB
                    if dSeed > tol2 { continue }

                    // 隣の画素との差(輪郭をまたがないようにする)
                    let eL: Float = (c[qi] - c[pi]) * lightWeight
                    let eA: Float = c[qi + 1] - c[pi + 1]
                    let eB: Float = c[qi + 2] - c[pi + 2]
                    let dStep: Float = eL * eL + eA * eA + eB * eB
                    if dStep > step2 { continue }

                    region[q] = 1
                    queue.append(q)
                    if qx < minX { minX = qx }
                    if qx > maxX { maxX = qx }
                    if qy < minY { minY = qy }
                    if qy > maxY { maxY = qy }
                    if queue.count > maxCount {
                        tooLarge = true
                        break
                    }
                }
                if tooLarge { break }
            }
        }

        if tooLarge { return .tooLarge }

        // 範囲のまわりだけを切り出して、すき間と穴を埋める
        let margin = 4
        let bx0 = max(0, minX - margin)
        let by0 = max(0, minY - margin)
        let bx1 = min(w - 1, maxX + margin)
        let by1 = min(h - 1, maxY + margin)
        let bw = bx1 - bx0 + 1
        let bh = by1 - by0 + 1

        var local = [UInt8](repeating: 0, count: bw * bh)
        for y in 0..<bh {
            for x in 0..<bw {
                local[y * bw + x] = region[(y + by0) * w + (x + bx0)]
            }
        }
        local = Morphology.dilate(local, width: bw, height: bh, radius: 2)
        local = Morphology.erode(local, width: bw, height: bh, radius: 2)
        local = Morphology.fillHoles(local, width: bw, height: bh)

        var output = [UInt8](repeating: 0, count: n)
        var oMinX = Int.max
        var oMinY = Int.max
        var oMaxX = -1
        var oMaxY = -1
        for y in 0..<bh {
            for x in 0..<bw where local[y * bw + x] != 0 {
                let gx = x + bx0
                let gy = y + by0
                output[gy * w + gx] = 255
                if gx < oMinX { oMinX = gx }
                if gx > oMaxX { oMaxX = gx }
                if gy < oMinY { oMinY = gy }
                if gy > oMaxY { oMaxY = gy }
            }
        }
        if oMaxX < 0 { return .notFound }
        return .success(HoldMask(pixels: output, minX: oMinX, minY: oMinY, maxX: oMaxX, maxY: oMaxY))
    }

    // MARK: - 色の変換(sRGB → Lab)

    private static func makeLab(_ rgba: [UInt8], count: Int) -> [Float] {
        var table = [Float](repeating: 0, count: 256)
        for i in 0..<256 {
            let v: Float = Float(i) / 255
            if v <= 0.04045 {
                table[i] = v / 12.92
            } else {
                table[i] = powf((v + 0.055) / 1.055, 2.4)
            }
        }

        var output = [Float](repeating: 0, count: count * 3)
        rgba.withUnsafeBufferPointer { src in
            table.withUnsafeBufferPointer { lut in
                output.withUnsafeMutableBufferPointer { dst in
                    for i in 0..<count {
                        let r: Float = lut[Int(src[i * 4])]
                        let g: Float = lut[Int(src[i * 4 + 1])]
                        let b: Float = lut[Int(src[i * 4 + 2])]

                        var x: Float = 0.4124 * r
                        x += 0.3576 * g
                        x += 0.1805 * b
                        x /= 0.95047

                        var y: Float = 0.2126 * r
                        y += 0.7152 * g
                        y += 0.0722 * b

                        var z: Float = 0.0193 * r
                        z += 0.1192 * g
                        z += 0.9505 * b
                        z /= 1.08883

                        let fx = labF(x)
                        let fy = labF(y)
                        let fz = labF(z)
                        dst[i * 3] = 116 * fy - 16
                        dst[i * 3 + 1] = 500 * (fx - fy)
                        dst[i * 3 + 2] = 200 * (fy - fz)
                    }
                }
            }
        }
        return output
    }

    private static func labF(_ t: Float) -> Float {
        if t > 0.008856 {
            return cbrtf(t)
        }
        return 7.787 * t + 0.137931
    }
}

/// 0 / 1 の配列に対する膨張・収縮・穴埋め
enum Morphology {

    static func dilate(_ source: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        return pass(source, width: width, height: height, radius: radius, takeMax: true)
    }

    static func erode(_ source: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        return pass(source, width: width, height: height, radius: radius, takeMax: false)
    }

    /// 横方向 → 縦方向の順に、最大値(膨張)または最小値(収縮)をとる
    private static func pass(_ source: [UInt8], width w: Int, height h: Int, radius r: Int, takeMax: Bool) -> [UInt8] {
        // 範囲外は、膨張では 0、収縮では 1 とみなす(画像の端で削れないように)
        let outside: UInt8 = takeMax ? 0 : 1
        let initial: UInt8 = takeMax ? 0 : 1

        var horizontal = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var v = initial
                for d in -r...r {
                    let xx = x + d
                    let s: UInt8 = (xx < 0 || xx >= w) ? outside : source[y * w + xx]
                    v = takeMax ? max(v, s) : min(v, s)
                }
                horizontal[y * w + x] = v
            }
        }

        var result = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var v = initial
                for d in -r...r {
                    let yy = y + d
                    let s: UInt8 = (yy < 0 || yy >= h) ? outside : horizontal[yy * w + x]
                    v = takeMax ? max(v, s) : min(v, s)
                }
                result[y * w + x] = v
            }
        }
        return result
    }

    /// 周囲とつながっていない内側の穴(チョーク汚れ・ボルト穴など)を埋める
    static func fillHoles(_ mask: [UInt8], width w: Int, height h: Int) -> [UInt8] {
        var outside = [UInt8](repeating: 0, count: w * h)
        var stack: [Int] = []

        for x in 0..<w {
            for y in [0, h - 1] {
                let i = y * w + x
                if mask[i] == 0 && outside[i] == 0 {
                    outside[i] = 1
                    stack.append(i)
                }
            }
        }
        for y in 0..<h {
            for x in [0, w - 1] {
                let i = y * w + x
                if mask[i] == 0 && outside[i] == 0 {
                    outside[i] = 1
                    stack.append(i)
                }
            }
        }

        while let i = stack.popLast() {
            let x = i % w
            let y = i / w
            for dir in 0..<4 {
                var nx = x
                var ny = y
                switch dir {
                case 0: nx -= 1
                case 1: nx += 1
                case 2: ny -= 1
                default: ny += 1
                }
                if nx < 0 || ny < 0 || nx >= w || ny >= h { continue }
                let j = ny * w + nx
                if mask[j] == 0 && outside[j] == 0 {
                    outside[j] = 1
                    stack.append(j)
                }
            }
        }

        var result = mask
        for i in 0..<(w * h) where mask[i] == 0 && outside[i] == 0 {
            result[i] = 1
        }
        return result
    }
}
