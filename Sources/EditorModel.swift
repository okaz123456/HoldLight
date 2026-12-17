import SwiftUI
import UIKit
import Observation

/// 編集の操作
enum EditorMode: String, CaseIterable, Identifiable {
    case select = "選択"
    case lasso = "投げ縄"
    case eraser = "消しゴム"
    case annotate = "注釈"

    var id: String { rawValue }

    /// 指でなぞる操作か(なぞる操作のあいだは、1本指で画像を動かせない)
    var isDrawing: Bool { self == .lasso || self == .eraser }
}

/// 課題作成の段階
enum ProblemStage {
    /// ① スタートを選んでいる
    case start
    /// ② 途中のホールド・③ ゴールを選んでいる
    case route
}

/// ホールドの選び方
enum HoldSource {
    case color
    case lasso
}

/// 選んだホールド
struct SelectedHold: Identifiable {
    let id = UUID()
    var mask: HoldMask
    let seedX: Int
    let seedY: Int
    let source: HoldSource
}

/// コメント
struct HoldComment: Identifiable {
    let id = UUID()
    var text: String
    /// 中心の位置(画像の幅・高さに対する割合 0〜1)
    var center: CGPoint
}

/// 「注釈」でタップしたときに画面側がすること
enum AnnotateAction {
    case editComment(UUID, String)
    case newComment(CGPoint)
}

/// 「戻す」のための記録
private struct EditorSnapshot {
    let holds: [SelectedHold]
    let comments: [HoldComment]
    let grade: Grade
    let startPoints: Int
    let startEntries: [UUID]
    let startCenter: CGPoint?
    let goalHoldID: UUID?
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

    /// 画面に出す画像(ハイライトと注釈を描いたもの)
    private(set) var displayImage: CGImage

    var mode: EditorMode = .select
    /// 「選択」の色の幅
    var tolerance: Double = 20
    var settings = RenderSettings()
    var grade: Grade = .none
    /// 撮影した元の写真も保存する
    var saveOriginalToo = true

    private(set) var holds: [SelectedHold] = []
    private(set) var comments: [HoldComment] = []

    // スタート・ゴール
    /// 何点スタートか(2〜4)
    private(set) var startPoints: Int = 2
    /// スタートとして数えたホールド(同じホールドが複数回入ることがある)
    private(set) var startEntries: [UUID] = []
    /// S の位置を指で動かしたとき(割合 0〜1)。nil なら自動
    private(set) var startCenter: CGPoint?
    private(set) var goalHoldID: UUID?
    /// 「ゴール」を押したあと、タップでゴールを付け替えられる状態
    private(set) var isChoosingGoal = false

    private var undoStack: [EditorSnapshot] = []
    var message: String?
    private(set) var isBusy = false
    private(set) var isReady = false

    var canUndo: Bool { !undoStack.isEmpty }
    var stage: ProblemStage { startEntries.count < startPoints ? .start : .route }

    /// 操作パネルに出す、いまの段階の説明
    var stageText: String {
        switch stage {
        case .start:
            return "① スタート \(startEntries.count)/\(startPoints):スタートのホールドを選んでください。同じホールドをもう一度タップすると、もう1点として数えます。"
        case .route:
            if isChoosingGoal {
                return "③ ゴール:別のホールドをタップすると付け替えます。終わったら「完了」。"
            }
            if goalHoldID == nil {
                return "② ホールドを選び、最後にゴールのホールドを選んで「ゴール」を押してください。"
            }
            return "課題ができました。ゴールを変えるときは「ゴール」を押してください。"
        }
    }

    @ObservationIgnored private var colorSegmenter: ColorSegmenter?
    @ObservationIgnored private var combinedMask: [UInt8] = []
    @ObservationIgnored private var highlightImage: CGImage
    @ObservationIgnored private var autoStartCenter: CGPoint?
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
        highlightImage = preview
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

    // MARK: - 選択(色)

    /// x, y は作業用画像の画素の位置
    func tap(atX x: Int, y: Int) async {
        guard isReady, !isBusy else { return }
        guard x >= 0, y >= 0, x < workWidth, y < workHeight else { return }

        if let i = holdIndex(atX: x, y: y) {
            tapOnSelectedHold(holds[i].id)
            return
        }

        guard let segmenter = colorSegmenter else { return }
        isBusy = true
        let t = Float(tolerance)
        let outcome = await Task.detached(priority: .userInitiated) {
            segmenter.segment(seedX: x, seedY: y, tolerance: t)
        }.value
        isBusy = false

        switch outcome {
        case .success(let mask):
            addHold(SelectedHold(mask: mask, seedX: x, seedY: y, source: .color))
        case .tooLarge:
            message = "範囲が広がりすぎました。「色の幅」を小さくするか、「投げ縄」を使ってください。"
        default:
            message = "ホールドを見つけられませんでした。"
        }
    }

    /// 選択済みのホールドをタップしたとき(段階によって動きが変わる)
    private func tapOnSelectedHold(_ id: UUID) {
        if isChoosingGoal {
            if startEntries.contains(id) {
                message = "スタートのホールドはゴールにできません。"
                return
            }
            pushUndo()
            goalHoldID = id
            message = nil
            refreshOverlay()
            return
        }
        switch stage {
        case .start:
            // ① ではもう1点として数える
            pushUndo()
            startEntries.append(id)
            afterStartChanged()
        case .route:
            // ② では選択を外す
            pushUndo()
            message = nil
            removeHold(id)
            refresh()
        }
    }

    /// 新しく選んだホールドを加える(段階によって、スタートやゴールにする)
    private func addHold(_ hold: SelectedHold) {
        pushUndo()
        holds.append(hold)
        message = nil
        if isChoosingGoal {
            goalHoldID = hold.id
            refresh()
        } else if stage == .start {
            startEntries.append(hold.id)
            afterStartChanged()
        } else {
            refresh()
        }
    }

    /// 「色の幅」を変えたとき、最後に選んだホールドを選び直す
    func retuneLastHold() async {
        guard isReady, !isBusy, let last = holds.last, last.source == .color,
              let segmenter = colorSegmenter else { return }
        isBusy = true
        let t = Float(tolerance)
        let sx = last.seedX
        let sy = last.seedY
        let lastID = last.id
        let outcome = await Task.detached(priority: .userInitiated) {
            segmenter.segment(seedX: sx, seedY: sy, tolerance: t)
        }.value
        isBusy = false

        guard let index = holds.lastIndex(where: { $0.id == lastID }) else { return }
        switch outcome {
        case .success(let mask):
            pushUndo()
            holds[index].mask = mask
            message = nil
            refresh()
        case .tooLarge:
            message = "範囲が広がりすぎました。「色の幅」をもう少し小さくしてください。"
        default:
            message = "ホールドを見つけられませんでした。"
        }
    }

    // MARK: - 投げ縄・消しゴム

    /// points は作業用画像の画素の位置(なぞった順)
    func addLasso(points: [CGPoint]) {
        guard isReady else { return }
        guard points.count >= 8 else {
            message = "ホールドの輪郭を一周なぞってください。"
            return
        }
        let smooth = ImageTools.smoothClosed(points)
        guard let mask = ImageTools.polygonMask(smooth, width: workWidth, height: workHeight),
              mask.maxX - mask.minX >= 2, mask.maxY - mask.minY >= 2 else {
            message = "囲んだ範囲が小さすぎます。拡大してからなぞってください。"
            return
        }
        let first = points[0]
        addHold(SelectedHold(mask: mask, seedX: Int(first.x), seedY: Int(first.y), source: .lasso))
    }

    /// points は作業用画像の画素の位置、radius は消しゴムの半径(作業用画像の画素)
    func erase(points: [CGPoint], radius: CGFloat) {
        guard isReady, !holds.isEmpty, !points.isEmpty else { return }
        let r: CGFloat = max(1, radius)
        let r2: CGFloat = r * r

        // なぞった点の間も消えるように、点を補う
        var centers: [CGPoint] = [points[0]]
        if points.count > 1 {
            for i in 1..<points.count {
                let a = points[i - 1]
                let b = points[i]
                let distance: CGFloat = hypot(b.x - a.x, b.y - a.y)
                let steps = max(1, Int(distance / (r * 0.5)))
                for k in 1...steps {
                    let t = CGFloat(k) / CGFloat(steps)
                    centers.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                }
            }
        }

        let before = makeSnapshot()
        var changed = false
        for index in holds.indices {
            var mask = holds[index].mask
            if mask.isEmpty { continue }
            var touched = false
            for c in centers {
                let x0 = max(mask.minX, Int((c.x - r).rounded(.down)))
                let x1 = min(mask.maxX, Int((c.x + r).rounded(.up)))
                let y0 = max(mask.minY, Int((c.y - r).rounded(.down)))
                let y1 = min(mask.maxY, Int((c.y + r).rounded(.up)))
                if x0 > x1 || y0 > y1 { continue }
                for y in y0...y1 {
                    let dy: CGFloat = CGFloat(y) - c.y
                    let row = y * workWidth
                    for x in x0...x1 {
                        let dx: CGFloat = CGFloat(x) - c.x
                        if dx * dx + dy * dy <= r2 && mask.pixels[row + x] != 0 {
                            mask.pixels[row + x] = 0
                            touched = true
                        }
                    }
                }
            }
            if touched {
                mask.recomputeBounds(width: workWidth)
                holds[index].mask = mask
                changed = true
            }
        }

        if changed {
            appendUndo(before)
            message = nil
            let emptied = holds.filter { $0.mask.isEmpty }.map { $0.id }
            for id in emptied {
                removeHold(id)
            }
            refresh()
        }
    }

    // MARK: - スタート・ゴール

    /// 点数を変える(2〜4)
    func setStartPoints(_ value: Int) {
        let newValue = min(4, max(2, value))
        guard newValue != startPoints else { return }
        pushUndo()
        if newValue < startEntries.count {
            // 減らすときは、スタートを選び直す
            startEntries.removeAll()
            startCenter = nil
            message = "点数を減らしたので、スタートを選び直してください。"
        } else if newValue > startEntries.count && startEntries.count == startPoints {
            message = "残りのスタートを選んでください。"
        }
        startPoints = newValue
        isChoosingGoal = false
        refresh()
    }

    /// 「スタートをやり直す」
    func resetStart() {
        guard !startEntries.isEmpty else { return }
        pushUndo()
        startEntries.removeAll()
        startCenter = nil
        isChoosingGoal = false
        message = "スタートを選び直してください。選んだホールドはそのまま残っています。"
        refresh()
    }

    /// 「ゴール」ボタン(押すと最後に選んだホールドをゴールに。もう一度押すと完了)
    func goalButtonTapped() {
        if isChoosingGoal {
            isChoosingGoal = false
            message = nil
            return
        }
        guard stage == .route else {
            message = "先にスタートを選んでください。"
            return
        }
        guard let last = holds.last(where: { !startEntries.contains($0.id) }) else {
            message = "ゴールのホールドを選んでから押してください。"
            return
        }
        pushUndo()
        goalHoldID = last.id
        isChoosingGoal = true
        message = nil
        refreshOverlay()
    }

    /// 操作(選択・投げ縄など)を切り替えたとき
    func modeChanged() {
        isChoosingGoal = false
        message = nil
    }

    private func afterStartChanged() {
        if startEntries.count >= startPoints {
            startCenter = nil
            message = "スタート(\(startPoints)点)を付けました。S はドラッグで動かせます。"
        }
        refresh()
    }

    /// p の位置に S の丸があるか(割合 0〜1 で指定)
    func isOnStartBadge(normalized p: CGPoint) -> Bool {
        guard stage == .route, let center = currentStartCenter() else { return false }
        let w = CGFloat(previewImage.width)
        let h = CGFloat(previewImage.height)
        let radius = OverlayRenderer.badgeRadius(for: CGSize(width: w, height: h)) * 1.4
        let dx: CGFloat = (p.x - center.x) * w
        let dy: CGFloat = (p.y - center.y) * h
        return dx * dx + dy * dy <= radius * radius
    }

    /// S のドラッグを始めたときに1回だけ呼ぶ
    func beginMoveStartBadge() {
        pushUndo()
    }

    func moveStartBadge(to p: CGPoint) {
        startCenter = clamp(p)
        refreshOverlay()
    }

    // MARK: - 注釈(グレード・コメント)

    /// p は画像の幅・高さに対する割合(0〜1)
    func annotateTap(normalized p: CGPoint) -> AnnotateAction {
        if let comment = comment(atNormalized: p) {
            return .editComment(comment.id, comment.text)
        }
        return .newComment(p)
    }

    func addComment(_ text: String, at p: CGPoint) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pushUndo()
        comments.append(HoldComment(text: trimmed, center: clamp(p)))
        refreshOverlay()
    }

    func updateComment(id: UUID, text: String) {
        guard let i = comments.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pushUndo()
        if trimmed.isEmpty {
            comments.remove(at: i)
        } else {
            comments[i].text = trimmed
        }
        refreshOverlay()
    }

    func deleteComment(id: UUID) {
        guard let i = comments.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        comments.remove(at: i)
        refreshOverlay()
    }

    /// ドラッグを始めたときに1回だけ呼ぶ(「戻す」で元の位置に戻せるようにする)
    func beginMoveComment() {
        pushUndo()
    }

    func moveComment(id: UUID, to p: CGPoint) {
        guard let i = comments.firstIndex(where: { $0.id == id }) else { return }
        comments[i].center = clamp(p)
        refreshOverlay()
    }

    /// p の位置にあるコメント(画像の幅・高さに対する割合で指定)
    func comment(atNormalized p: CGPoint) -> HoldComment? {
        let size = CGSize(width: previewImage.width, height: previewImage.height)
        let point = CGPoint(x: p.x * size.width, y: p.y * size.height)
        let slop: CGFloat = size.width * 0.01
        for comment in comments.reversed() {
            let rect = OverlayRenderer.commentRect(CommentData(text: comment.text, center: comment.center), size: size)
            if rect.insetBy(dx: -slop, dy: -slop).contains(point) {
                return comment
            }
        }
        return nil
    }

    // MARK: - 戻す・全解除

    func undo() {
        guard let last = undoStack.popLast() else { return }
        holds = last.holds
        comments = last.comments
        grade = last.grade
        startPoints = last.startPoints
        startEntries = last.startEntries
        startCenter = last.startCenter
        goalHoldID = last.goalHoldID
        isChoosingGoal = false
        message = nil
        refresh()
    }

    /// 選んだホールドをすべて外す(スタート・ゴールも外れる。グレードとコメントは残す)
    func clearAll() {
        guard !holds.isEmpty else { return }
        pushUndo()
        holds.removeAll()
        startEntries.removeAll()
        startCenter = nil
        goalHoldID = nil
        isChoosingGoal = false
        message = nil
        refresh()
    }

    // MARK: - 表示

    /// 選択・設定・注釈をすべて表示用画像に反映する
    func refresh() {
        var combined = [UInt8](repeating: 0, count: workWidth * workHeight)
        for hold in holds where !hold.mask.isEmpty {
            let m = hold.mask
            for y in m.minY...m.maxY {
                let row = y * workWidth
                for x in m.minX...m.maxX where m.pixels[row + x] != 0 {
                    combined[row + x] = 255
                }
            }
        }
        combinedMask = combined
        autoStartCenter = computeAutoStartCenter()
        highlightImage = renderer.render(base: previewImage,
                                         mask: combined,
                                         maskWidth: workWidth,
                                         maskHeight: workHeight,
                                         settings: settings) ?? previewImage
        refreshOverlay()
    }

    /// 注釈(S・G・グレード・コメント)だけを描き直す
    func refreshOverlay() {
        displayImage = OverlayRenderer.draw(on: highlightImage, overlay: makeOverlay()) ?? highlightImage
    }

    private func makeOverlay() -> OverlayData {
        var overlay = OverlayData()
        overlay.grade = grade
        overlay.comments = comments.map { CommentData(text: $0.text, center: $0.center) }

        let w = CGFloat(workWidth)
        let h = CGFloat(workHeight)

        // スタート:点数に達したときだけ描く
        if stage == .route, let center = currentStartCenter() {
            let centerWork = CGPoint(x: center.x * w, y: center.y * h)
            let gap: CGFloat = badgeRadiusWork() * 0.15
            var ends: [CGPoint] = []
            for hold in distinctStartHolds() {
                if let end = nearestEdgePoint(of: hold.mask, toward: centerWork, gap: gap) {
                    ends.append(CGPoint(x: end.x / w, y: end.y / h))
                }
            }
            overlay.start = StartMarkerData(center: center, points: startPoints, lineEnds: ends)
        }

        // ゴール:ホールドの真上(入らなければ下)
        if let id = goalHoldID, let hold = holds.first(where: { $0.id == id }), !hold.mask.isEmpty {
            let r = badgeRadiusWork()
            let x: CGFloat = CGFloat(hold.mask.minX + hold.mask.maxX) / 2
            var y: CGFloat = CGFloat(hold.mask.minY) - r * 1.2
            if y - r < 0 {
                y = CGFloat(hold.mask.maxY) + r * 1.2
            }
            overlay.goal = CGPoint(x: x / w, y: y / h)
        }
        return overlay
    }

    // MARK: - S の位置と線

    private func badgeRadiusWork() -> CGFloat {
        let previewSize = CGSize(width: previewImage.width, height: previewImage.height)
        return OverlayRenderer.badgeRadius(for: previewSize) * CGFloat(workWidth) / CGFloat(previewImage.width)
    }

    /// スタートのホールド(重複なし、選んだ順)
    private func distinctStartHolds() -> [SelectedHold] {
        var seen = Set<UUID>()
        var result: [SelectedHold] = []
        for id in startEntries where !seen.contains(id) {
            seen.insert(id)
            if let hold = holds.first(where: { $0.id == id }), !hold.mask.isEmpty {
                result.append(hold)
            }
        }
        return result
    }

    /// いまの S の位置(割合 0〜1)。指で動かした位置があればそれを使う
    private func currentStartCenter() -> CGPoint? {
        guard stage == .route else { return nil }
        return startCenter ?? autoStartCenter
    }

    /// S の位置を自動で決める:スタートのホールドの中心の平均を起点に、
    /// まわりを少しずつ広げて探し、選んだホールドに重ならない場所を選ぶ
    private func computeAutoStartCenter() -> CGPoint? {
        guard stage == .route else { return nil }
        let starts = distinctStartHolds()
        guard !starts.isEmpty else { return nil }

        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for hold in starts {
            let c = centroid(of: hold.mask)
            sumX += c.x
            sumY += c.y
        }
        let originX: CGFloat = sumX / CGFloat(starts.count)
        let originY: CGFloat = sumY / CGFloat(starts.count)
        let r = badgeRadiusWork()

        var found: CGPoint?
        search: for ring in 0..<25 {
            let distance: CGFloat = CGFloat(ring) * r * 0.5
            let count = ring == 0 ? 1 : 16
            for k in 0..<count {
                let angle: CGFloat = -CGFloat.pi / 2 + 2 * CGFloat.pi * CGFloat(k) / CGFloat(count)
                let cx: CGFloat = originX + distance * cos(angle)
                let cy: CGFloat = originY + distance * sin(angle)
                if isClearForStartBadge(cx: cx, cy: cy, radius: r) {
                    found = CGPoint(x: cx, y: cy)
                    break search
                }
            }
        }
        let point = found ?? CGPoint(x: originX, y: originY)
        return CGPoint(x: point.x / CGFloat(workWidth), y: point.y / CGFloat(workHeight))
    }

    /// S の丸と「◯点」の札を置く範囲に、選んだホールドがないか
    private func isClearForStartBadge(cx: CGFloat, cy: CGFloat, radius r: CGFloat) -> Bool {
        let x0 = Int(cx - r * 1.3)
        let x1 = Int(cx + r * 1.3)
        let y0 = Int(cy - r * 1.3)
        let y1 = Int(cy + r * 2.6)
        if x0 < 0 || y0 < 0 || x1 >= workWidth || y1 >= workHeight { return false }
        var y = y0
        while y <= y1 {
            let row = y * workWidth
            var x = x0
            while x <= x1 {
                if combinedMask[row + x] != 0 { return false }
                x += 2
            }
            y += 2
        }
        return true
    }

    private func centroid(of mask: HoldMask) -> CGPoint {
        var sumX = 0
        var sumY = 0
        var count = 0
        for y in mask.minY...mask.maxY {
            let row = y * workWidth
            for x in mask.minX...mask.maxX where mask.pixels[row + x] != 0 {
                sumX += x
                sumY += y
                count += 1
            }
        }
        guard count > 0 else { return CGPoint(x: mask.minX, y: mask.minY) }
        return CGPoint(x: CGFloat(sumX) / CGFloat(count), y: CGFloat(sumY) / CGFloat(count))
    }

    /// ホールドの中で S にいちばん近い点(=際)。そこから S の方へ少し離した点を返す
    private func nearestEdgePoint(of mask: HoldMask, toward target: CGPoint, gap: CGFloat) -> CGPoint? {
        guard !mask.isEmpty else { return nil }
        var best = CGPoint.zero
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for y in mask.minY...mask.maxY {
            let row = y * workWidth
            let dy: CGFloat = CGFloat(y) - target.y
            for x in mask.minX...mask.maxX where mask.pixels[row + x] != 0 {
                let dx: CGFloat = CGFloat(x) - target.x
                let d: CGFloat = dx * dx + dy * dy
                if d < bestDistance {
                    bestDistance = d
                    best = CGPoint(x: x, y: y)
                }
            }
        }
        let length: CGFloat = bestDistance.squareRoot()
        guard length > 0 else { return best }
        return CGPoint(x: best.x + (target.x - best.x) / length * gap,
                       y: best.y + (target.y - best.y) / length * gap)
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
        let overlay = makeOverlay()
        let includeOriginal = isFromCamera && saveOriginalToo && !originalSaved

        let files = await Task.detached(priority: .userInitiated) { () -> (Data?, Data?) in
            var highlighted = currentRenderer.render(base: box.cgImage,
                                                     mask: mask,
                                                     maskWidth: w,
                                                     maskHeight: h,
                                                     settings: currentSettings)
            if let image = highlighted {
                highlighted = OverlayRenderer.draw(on: image, overlay: overlay)
            }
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

    private func holdIndex(atX x: Int, y: Int) -> Int? {
        let index = y * workWidth + x
        return holds.lastIndex(where: { $0.mask.pixels[index] != 0 })
    }

    /// ホールドを外し、スタート・ゴールの指定からも外す
    private func removeHold(_ id: UUID) {
        holds.removeAll { $0.id == id }
        if startEntries.contains(id) {
            startEntries.removeAll { $0 == id }
            startCenter = nil
            message = "スタートのホールドを外したので、スタートを選び直してください。"
        }
        if goalHoldID == id {
            goalHoldID = nil
        }
    }

    private func makeSnapshot() -> EditorSnapshot {
        EditorSnapshot(holds: holds,
                       comments: comments,
                       grade: grade,
                       startPoints: startPoints,
                       startEntries: startEntries,
                       startCenter: startCenter,
                       goalHoldID: goalHoldID)
    }

    private func pushUndo() {
        appendUndo(makeSnapshot())
    }

    private func appendUndo(_ snapshot: EditorSnapshot) {
        undoStack.append(snapshot)
        if undoStack.count > 30 {
            undoStack.removeFirst()
        }
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0.02), 0.98), y: min(max(p.y, 0.02), 0.98))
    }
}
