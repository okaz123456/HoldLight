import SwiftUI
import UIKit
import Observation

/// ホールドの切り出し方式
enum SegmentMethod: String, CaseIterable, Identifiable {
    case color = "色"
    case subject = "物体(iOS)"

    var id: String { rawValue }
}

/// 選んだホールド
struct SelectedHold: Identifiable {
    let id = UUID()
    let mask: HoldMask
    let seedX: Int
    let seedY: Int
    let method: SegmentMethod
}

/// 編集画面の状態と処理
@MainActor
@Observable
final class EditorModel {

    // 画像(すべて向き補正済み)
    /// 保存用(長辺 最大 4032px)
    let fullImage: CGImage
    /// 表示用(長辺 最大 2048px)
    let previewImage: CGImage
    /// 切り出しに使う作業用(長辺 最大 1280px)
    let workImage: CGImage
    let workWidth: Int
    let workHeight: Int
    /// カメラで撮った写真か(写真アプリにまだ無い)
    let isFromCamera: Bool

    /// 画面に出す画像(ハイライト後)
    private(set) var displayImage: CGImage

    var method: SegmentMethod = .color
    /// 「色」方式の許容幅
    var tolerance: Double = 20
    var settings = RenderSettings()
    /// 撮影した元の写真も保存する
    var saveOriginalToo = true

    private(set) var holds: [SelectedHold] = []
    var message: String?
    private(set) var isBusy = false
    private(set) var isReady = false

    @ObservationIgnored private var colorSegmenter: ColorSegmenter?
    @ObservationIgnored private var subjectSegmenter: SubjectSegmenter?
    @ObservationIgnored private var subjectFailed = false
    @ObservationIgnored private var combinedMask: [UInt8] = []
    @ObservationIgnored private var originalSaved = false
    private let renderer = HoldRenderer()

    init?(image: UIImage, fromCamera: Bool) {
        guard let full = ImageTools.uprightImage(image, maxSide: 4032),
              let preview = ImageTools.resized(full, maxSide: 2048),
              let work = ImageTools.resized(full, maxSide: 1280)
        else { return nil }
        fullImage = full
        previewImage = preview
        workImage = work
        workWidth = work.width
        workHeight = work.height
        displayImage = preview
        isFromCamera = fromCamera
        combinedMask = [UInt8](repeating: 0, count: work.width * work.height)
    }

    /// 画像を開いた直後に1回だけ呼ぶ(色の解析)
    func prepare() async {
        guard !isReady else { return }
        isBusy = true
        message = "画像を解析しています…"
        let box = ImageBox(cgImage: workImage)
        let segmenter = await Task.detached(priority: .userInitiated) {
            ColorSegmenter(image: box.cgImage)
        }.value
        colorSegmenter = segmenter
        isReady = true
        isBusy = false
        message = segmenter == nil ? "画像を解析できませんでした。" : nil
    }

    // MARK: - タップ

    /// x, y は作業用画像の画素の位置
    func tap(atX x: Int, y: Int) async {
        guard isReady, !isBusy else { return }
        guard x >= 0, y >= 0, x < workWidth, y < workHeight else { return }

        // 選択済みのホールドをタップしたら選択を外す
        let index = y * workWidth + x
        if let i = holds.lastIndex(where: { $0.mask.pixels[index] != 0 }) {
            holds.remove(at: i)
            message = nil
            refresh()
            return
        }

        isBusy = true
        let currentMethod = method
        let outcome = await segment(method: currentMethod, x: x, y: y)
        isBusy = false

        switch outcome {
        case .success(let mask):
            holds.append(SelectedHold(mask: mask, seedX: x, seedY: y, method: currentMethod))
            message = nil
            refresh()
        default:
            message = text(for: outcome, method: currentMethod)
        }
    }

    /// 「色の幅」を変えたとき、最後に選んだホールドを選び直す
    func retuneLastHold() async {
        guard isReady, !isBusy, let last = holds.last, last.method == .color else { return }
        isBusy = true
        let outcome = await segment(method: .color, x: last.seedX, y: last.seedY)
        isBusy = false

        guard holds.last?.id == last.id else { return }
        switch outcome {
        case .success(let mask):
            holds[holds.count - 1] = SelectedHold(mask: mask, seedX: last.seedX, seedY: last.seedY, method: .color)
            message = nil
            refresh()
        default:
            message = text(for: outcome, method: .color)
        }
    }

    func undo() {
        guard !holds.isEmpty else { return }
        holds.removeLast()
        message = nil
        refresh()
    }

    func clearAll() {
        holds.removeAll()
        message = nil
        refresh()
    }

    // MARK: - 表示

    /// 選択と設定を表示用画像に反映する
    func refresh() {
        var combined = [UInt8](repeating: 0, count: workWidth * workHeight)
        for hold in holds {
            let m = hold.mask
            for y in m.minY...m.maxY {
                let row = y * workWidth
                for x in m.minX...m.maxX where m.pixels[row + x] != 0 {
                    combined[row + x] = 255
                }
            }
        }
        combinedMask = combined
        displayImage = renderer.render(base: previewImage,
                                       mask: combined,
                                       maskWidth: workWidth,
                                       maskHeight: workHeight,
                                       settings: settings) ?? previewImage
    }

    // MARK: - 保存

    func saveToPhotos() async {
        guard !isBusy else { return }
        isBusy = true
        message = "保存しています…"

        let box = ImageBox(cgImage: fullImage)
        let mask = combinedMask
        let w = workWidth
        let h = workHeight
        let currentSettings = settings
        let currentRenderer = renderer
        let includeOriginal = isFromCamera && saveOriginalToo && !originalSaved

        let files = await Task.detached(priority: .userInitiated) { () -> (Data?, Data?) in
            let highlighted = currentRenderer.render(base: box.cgImage,
                                                     mask: mask,
                                                     maskWidth: w,
                                                     maskHeight: h,
                                                     settings: currentSettings)
            let highlightData = highlighted.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.92) }
            let originalData = includeOriginal ? UIImage(cgImage: box.cgImage).jpegData(compressionQuality: 0.92) : nil
            return (highlightData, originalData)
        }.value

        defer { isBusy = false }
        guard let highlightData = files.0 else {
            message = "保存用の画像を作れませんでした。"
            return
        }
        do {
            if let originalData = files.1 {
                try await PhotoSaver.save(jpeg: originalData)
                originalSaved = true
            }
            try await PhotoSaver.save(jpeg: highlightData)
            message = files.1 == nil ? "写真に保存しました。" : "元の写真とハイライト画像を保存しました。"
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: - 内部処理

    private func segment(method: SegmentMethod, x: Int, y: Int) async -> SegmentOutcome {
        switch method {
        case .color:
            guard let segmenter = colorSegmenter else { return .unavailable }
            let t = Float(tolerance)
            return await Task.detached(priority: .userInitiated) {
                segmenter.segment(seedX: x, seedY: y, tolerance: t)
            }.value

        case .subject:
            guard let segmenter = await loadSubjectSegmenter() else { return .unavailable }
            let w = workWidth
            let h = workHeight
            return await Task.detached(priority: .userInitiated) {
                segmenter.mask(atX: x, y: y, width: w, height: h)
            }.value
        }
    }

    /// 「物体(iOS)」方式の解析は、初めて使うときに1回だけ行う
    private func loadSubjectSegmenter() async -> SubjectSegmenter? {
        if let segmenter = subjectSegmenter { return segmenter }
        if subjectFailed { return nil }
        message = "物体を解析しています(数秒かかります)…"
        let box = ImageBox(cgImage: workImage)
        let segmenter = await Task.detached(priority: .userInitiated) {
            try? SubjectSegmenter(image: box.cgImage)
        }.value
        if let segmenter {
            subjectSegmenter = segmenter
        } else {
            subjectFailed = true
        }
        return segmenter
    }

    private func text(for outcome: SegmentOutcome, method: SegmentMethod) -> String? {
        switch (outcome, method) {
        case (.success, _):
            return nil
        case (.tooLarge, .color):
            return "範囲が広がりすぎました。「色の幅」を小さくするか、ホールドの中央をタップしてください。"
        case (.tooLarge, .subject):
            return "壁全体が1つの物体と判定されました。「色」方式を使ってください。"
        case (.notFound, .color):
            return "ホールドを見つけられませんでした。"
        case (.notFound, .subject):
            return "この位置には物体が見つかりませんでした。「色」方式も試してください。"
        case (.unavailable, .color):
            return "画像の解析が終わっていません。"
        case (.unavailable, .subject):
            return "この画像では「物体(iOS)」方式が使えません。「色」方式を使ってください。"
        }
    }
}
