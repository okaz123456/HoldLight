import SwiftUI

/// ホールドを選ぶ画面
struct EditorView: View {
    @Bindable var model: EditorModel

    // 拡大・移動の状態
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var pinchStart: PinchStart?

    // なぞっている線(画面の座標)
    @State private var strokePoints: [CGPoint] = []
    // ドラッグで動かしているもの(コメント・S の丸)
    @State private var dragDecided = false
    @State private var draggingCommentID: UUID?
    @State private var draggingStartBadge = false

    // コメントの入力
    @State private var showCommentAlert = false
    @State private var commentDraft = ""
    @State private var editingCommentID: UUID?
    @State private var newCommentPoint: CGPoint?

    @State private var showSettings = false

    /// 消しゴムの半径(画面上のポイント)
    private let eraserRadius: CGFloat = 14

    private struct PinchStart {
        let zoom: CGFloat
        let offset: CGSize
    }

    var body: some View {
        VStack(spacing: 0) {
            canvas
            controls
        }
        .navigationTitle("ホールド選択")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
            }
        }
        .onChange(of: model.settings) { _, _ in
            model.refresh()
        }
        .onChange(of: model.grade) { _, _ in
            model.refreshOverlay()
        }
        .onChange(of: model.mode) { _, _ in
            strokePoints = []
            model.modeChanged()
        }
        .alert(editingCommentID == nil ? "コメントを追加" : "コメントを編集", isPresented: $showCommentAlert) {
            TextField("コメント", text: $commentDraft)
            Button("OK") { commitComment() }
            if editingCommentID != nil {
                Button("削除", role: .destructive) {
                    if let id = editingCommentID {
                        model.deleteComment(id: id)
                    }
                }
            }
            Button("キャンセル", role: .cancel) {}
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
        }
    }

    // MARK: - 画像の表示

    private var canvas: some View {
        GeometryReader { geo in
            let container: CGSize = geo.size
            let fitted: CGSize = fittedSize(in: container)
            ZStack {
                Color.black
                Image(decorative: model.displayImage, scale: 1)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
                    .scaleEffect(zoom)
                    .offset(offset)
                strokeOverlay
                if model.isBusy {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
            }
            .frame(width: container.width, height: container.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(magnifyGesture(container: container)
                .simultaneously(with: dragGesture(container: container, fitted: fitted)))
            .onTapGesture(coordinateSpace: .local) { location in
                handleTap(at: location, container: container, fitted: fitted)
            }
        }
    }

    /// なぞっている途中の線
    @ViewBuilder
    private var strokeOverlay: some View {
        if model.mode == .lasso && strokePoints.count > 1 {
            Path { path in
                path.addLines(strokePoints)
            }
            .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        } else if model.mode == .eraser && !strokePoints.isEmpty {
            Path { path in
                path.addLines(strokePoints)
            }
            .stroke(Color.red.opacity(0.45),
                    style: StrokeStyle(lineWidth: eraserRadius * 2, lineCap: .round, lineJoin: .round))
        }
    }

    /// 画面に収まる画像の大きさ
    private func fittedSize(in container: CGSize) -> CGSize {
        let imageWidth = CGFloat(model.displayImage.width)
        let imageHeight = CGFloat(model.displayImage.height)
        guard imageWidth > 0, imageHeight > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale: CGFloat = min(container.width / imageWidth, container.height / imageHeight)
        return CGSize(width: imageWidth * scale, height: imageHeight * scale)
    }

    /// 画面上の位置を、画像の幅・高さに対する割合(0〜1)に直す
    private func normalizedPoint(_ point: CGPoint, container: CGSize, fitted: CGSize) -> CGPoint {
        let centerX: CGFloat = container.width / 2
        let centerY: CGFloat = container.height / 2
        let px: CGFloat = centerX + (point.x - centerX - offset.width) / zoom
        let py: CGFloat = centerY + (point.y - centerY - offset.height) / zoom
        let u: CGFloat = (px - (centerX - fitted.width / 2)) / max(fitted.width, 1)
        let v: CGFloat = (py - (centerY - fitted.height / 2)) / max(fitted.height, 1)
        return CGPoint(x: u, y: v)
    }

    /// 画面上の位置を、作業用画像の画素の位置に直す
    private func workPoint(_ point: CGPoint, container: CGSize, fitted: CGSize) -> CGPoint {
        let n = normalizedPoint(point, container: container, fitted: fitted)
        return CGPoint(x: n.x * CGFloat(model.workWidth), y: n.y * CGFloat(model.workHeight))
    }

    // MARK: - 操作(ピンチ・ドラッグ・タップ)

    /// 2本指で拡大・縮小(指の位置を中心にする)
    private func magnifyGesture(container: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchStart == nil {
                    pinchStart = PinchStart(zoom: zoom, offset: offset)
                    strokePoints = []
                }
                guard let start = pinchStart else { return }
                let newZoom: CGFloat = min(8, max(1, start.zoom * value.magnification))
                let centerX: CGFloat = container.width / 2
                let centerY: CGFloat = container.height / 2
                let anchor = CGPoint(x: value.startAnchor.x * container.width,
                                     y: value.startAnchor.y * container.height)
                // ピンチを始めた位置にあった画像の点が、指の下にとどまるようにする
                let px: CGFloat = centerX + (anchor.x - centerX - start.offset.width) / start.zoom
                let py: CGFloat = centerY + (anchor.y - centerY - start.offset.height) / start.zoom
                offset = CGSize(width: anchor.x - centerX - newZoom * (px - centerX),
                                height: anchor.y - centerY - newZoom * (py - centerY))
                zoom = newZoom
            }
            .onEnded { _ in
                pinchStart = nil
                lastOffset = offset
                if zoom <= 1.01 {
                    resetZoom()
                }
            }
    }

    /// 1本指のドラッグ:「投げ縄」「消しゴム」はなぞる。
    /// 「選択」「注釈」は、S の丸やコメントの上から始めればそれを動かし、それ以外は画像を動かす
    private func dragGesture(container: CGSize, fitted: CGSize) -> some Gesture {
        DragGesture(minimumDistance: model.mode.isDrawing ? 0 : 8, coordinateSpace: .local)
            .onChanged { value in
                if pinchStart != nil { return }
                switch model.mode {
                case .lasso, .eraser:
                    strokePoints.append(value.location)
                case .select, .annotate:
                    if !dragDecided {
                        dragDecided = true
                        let start = normalizedPoint(value.startLocation, container: container, fitted: fitted)
                        if model.mode == .annotate, let comment = model.comment(atNormalized: start) {
                            draggingCommentID = comment.id
                            model.beginMoveComment()
                        } else if model.isOnStartBadge(normalized: start) {
                            draggingStartBadge = true
                            model.beginMoveStartBadge()
                        }
                    }
                    let current = normalizedPoint(value.location, container: container, fitted: fitted)
                    if let id = draggingCommentID {
                        model.moveComment(id: id, to: current)
                    } else if draggingStartBadge {
                        model.moveStartBadge(to: current)
                    } else {
                        pan(by: value.translation)
                    }
                }
            }
            .onEnded { _ in
                switch model.mode {
                case .lasso:
                    let points = strokePoints.map { workPoint($0, container: container, fitted: fitted) }
                    model.addLasso(points: points)
                case .eraser:
                    let points = strokePoints.map { workPoint($0, container: container, fitted: fitted) }
                    let radius: CGFloat = eraserRadius / max(fitted.width * zoom, 1) * CGFloat(model.workWidth)
                    model.erase(points: points, radius: radius)
                case .select, .annotate:
                    break
                }
                strokePoints = []
                dragDecided = false
                draggingCommentID = nil
                draggingStartBadge = false
                lastOffset = offset
            }
    }

    private func pan(by translation: CGSize) {
        offset = CGSize(width: lastOffset.width + translation.width,
                        height: lastOffset.height + translation.height)
    }

    private func resetZoom() {
        zoom = 1
        offset = .zero
        lastOffset = .zero
    }

    private func handleTap(at point: CGPoint, container: CGSize, fitted: CGSize) {
        guard fitted.width > 0, fitted.height > 0 else { return }
        let p = normalizedPoint(point, container: container, fitted: fitted)
        guard p.x >= 0, p.x < 1, p.y >= 0, p.y < 1 else { return }

        switch model.mode {
        case .select:
            let x = Int(p.x * CGFloat(model.workWidth))
            let y = Int(p.y * CGFloat(model.workHeight))
            Task { await model.tap(atX: x, y: y) }
        case .annotate:
            switch model.annotateTap(normalized: p) {
            case .editComment(let id, let text):
                editingCommentID = id
                newCommentPoint = nil
                commentDraft = text
                showCommentAlert = true
            case .newComment(let position):
                editingCommentID = nil
                newCommentPoint = position
                commentDraft = ""
                showCommentAlert = true
            }
        case .lasso, .eraser:
            break
        }
    }

    private func commitComment() {
        if let id = editingCommentID {
            model.updateComment(id: id, text: commentDraft)
        } else if let position = newCommentPoint {
            model.addComment(commentDraft, at: position)
        }
        editingCommentID = nil
        newCommentPoint = nil
    }

    // MARK: - 操作パネル

    private var controls: some View {
        VStack(spacing: 10) {
            if let message = model.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Picker("操作", selection: $model.mode) {
                ForEach(EditorMode.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)

            modeRow

            HStack(spacing: 8) {
                Button("戻す") { model.undo() }
                    .disabled(!model.canUndo || model.isBusy)
                Button("全解除") { model.clearAll() }
                    .disabled(model.holds.isEmpty || model.isBusy)
                Button("等倍") { resetZoom() }
                    .disabled(zoom == 1 && offset == .zero)
                Spacer()
                Button {
                    Task { await model.saveToPhotos() }
                } label: {
                    Label("保存", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy)
            }
            .buttonStyle(.bordered)

            Text(statusText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background(.bar)
    }

    private var statusText: String {
        let goal = model.goalHoldID == nil ? "なし" : "あり"
        let start = min(model.startEntries.count, model.startPoints)
        return "ホールド \(model.holds.count) 個 ・ スタート \(start)/\(model.startPoints) ・ ゴール \(goal) ・ コメント \(model.comments.count)"
    }

    /// スタートの点数・やり直し・ゴールの行と、いまの段階の説明
    private var problemRow: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text("スタート")
                    .font(.subheadline)
                Picker("スタートの点数", selection: Binding(
                    get: { model.startPoints },
                    set: { model.setStartPoints($0) }
                )) {
                    Text("2点").tag(2)
                    Text("3点").tag(3)
                    Text("4点").tag(4)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 150)
                Button("やり直す") { model.resetStart() }
                    .disabled(model.startEntries.isEmpty || model.isBusy)
                Spacer(minLength: 0)
                Button(model.isChoosingGoal ? "完了" : "ゴール") { model.goalButtonTapped() }
                    .buttonStyle(.borderedProminent)
                    .tint(model.isChoosingGoal ? Color.gray : Color.red)
                    .disabled(model.isBusy)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            hint(model.stageText)
        }
    }

    /// 操作ごとの説明と設定
    @ViewBuilder
    private var modeRow: some View {
        switch model.mode {
        case .select:
            VStack(spacing: 4) {
                problemRow
                HStack {
                    Text("色の幅")
                        .font(.subheadline)
                    Slider(value: $model.tolerance, in: 5...40, step: 1, onEditingChanged: { editing in
                        if !editing {
                            Task { await model.retuneLastHold() }
                        }
                    })
                    Text("\(Int(model.tolerance))")
                        .font(.subheadline.monospacedDigit())
                        .frame(width: 28, alignment: .trailing)
                }
            }
        case .lasso:
            VStack(spacing: 4) {
                problemRow
                hint("輪郭を指でなぞって一周すると、囲んだ内側を選択します。2倍以上に拡大すると正確です(移動は「選択」で)。")
            }
        case .eraser:
            hint("選択がはみ出した部分を指でなぞって消します。")
        case .annotate:
            VStack(spacing: 4) {
                HStack {
                    Text("グレード")
                        .font(.subheadline)
                    Picker("グレード", selection: $model.grade) {
                        ForEach(Grade.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                    Spacer()
                }
                hint("タップでコメントを追加。コメントはタップで編集・削除、ドラッグで移動。S の丸もドラッグで動かせます。")
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 表示の設定

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("表示") {
                    VStack(alignment: .leading) {
                        Text("背景の暗さ")
                        Slider(value: $model.settings.dim, in: 0...2.5)
                    }
                    Toggle("縁取り", isOn: $model.settings.outline)
                    Picker("縁の色", selection: $model.settings.outlineColor) {
                        ForEach(OutlineColor.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .disabled(!model.settings.outline)
                }
                if model.isFromCamera {
                    Section("保存") {
                        Toggle("撮影した元の写真も保存", isOn: $model.saveOriginalToo)
                    }
                }
            }
            .navigationTitle("表示の設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { showSettings = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
