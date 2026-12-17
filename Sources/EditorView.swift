import SwiftUI

/// ホールドを選ぶ画面
struct EditorView: View {
    @Bindable var model: EditorModel

    // 拡大・移動の状態
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            canvas
            controls
        }
        .navigationTitle("ホールド選択")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.settings) { _, _ in
            model.refresh()
        }
    }

    // MARK: - 画像の表示(タップ・ピンチ・ドラッグ)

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
                if model.isBusy {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
            }
            .frame(width: container.width, height: container.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(magnifyGesture.simultaneously(with: panGesture))
            .onTapGesture(coordinateSpace: .local) { location in
                handleTap(at: location, container: container, fitted: fitted)
            }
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

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(8, max(1, lastZoom * value.magnification))
            }
            .onEnded { _ in
                lastZoom = zoom
                if zoom <= 1.01 {
                    resetZoom()
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                offset = CGSize(width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height)
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func resetZoom() {
        zoom = 1
        lastZoom = 1
        offset = .zero
        lastOffset = .zero
    }

    /// 画面上のタップ位置を、作業用画像の画素の位置に直す
    private func handleTap(at point: CGPoint, container: CGSize, fitted: CGSize) {
        guard fitted.width > 0, fitted.height > 0 else { return }
        let centerX: CGFloat = container.width / 2
        let centerY: CGFloat = container.height / 2
        // 拡大・移動を元に戻す
        let px: CGFloat = centerX + (point.x - centerX - offset.width) / zoom
        let py: CGFloat = centerY + (point.y - centerY - offset.height) / zoom
        // 画像の左上を原点にした割合(0〜1)
        let u: CGFloat = (px - (centerX - fitted.width / 2)) / fitted.width
        let v: CGFloat = (py - (centerY - fitted.height / 2)) / fitted.height
        guard u >= 0, u < 1, v >= 0, v < 1 else { return }
        let x = Int(u * CGFloat(model.workWidth))
        let y = Int(v * CGFloat(model.workHeight))
        Task { await model.tap(atX: x, y: y) }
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

            Picker("方式", selection: $model.method) {
                ForEach(SegmentMethod.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)

            if model.method == .color {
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

            HStack {
                Text("背景の暗さ")
                    .font(.subheadline)
                Slider(value: $model.settings.dim, in: 0...2.5)
            }

            HStack {
                Toggle("縁取り", isOn: $model.settings.outline)
                    .fixedSize()
                Picker("縁の色", selection: $model.settings.outlineColor) {
                    ForEach(OutlineColor.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!model.settings.outline)
                Spacer()
            }

            if model.isFromCamera {
                Toggle("撮影した元の写真も保存", isOn: $model.saveOriginalToo)
                    .font(.subheadline)
            }

            HStack(spacing: 8) {
                Button("戻す") { model.undo() }
                    .disabled(model.holds.isEmpty || model.isBusy)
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

            Text("選択中 \(model.holds.count) 個 ・ タップで選択、もう一度タップで解除 ・ ピンチで拡大")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background(.bar)
    }
}
