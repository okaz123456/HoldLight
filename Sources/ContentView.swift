import SwiftUI
import PhotosUI
import UIKit

struct ContentView: View {
    @State private var model: EditorModel?
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showCloseConfirm = false
    @State private var errorText: String?
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    EditorView(model: model)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("閉じる") {
                                    if model.holds.isEmpty && model.comments.isEmpty && model.grade == .none {
                                        self.model = nil
                                    } else {
                                        showCloseConfirm = true
                                    }
                                }
                            }
                        }
                } else {
                    startView
                }
            }
        }
        .confirmationDialog("選択を破棄して閉じますか?", isPresented: $showCloseConfirm, titleVisibility: .visible) {
            Button("閉じる", role: .destructive) { model = nil }
            Button("キャンセル", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                open(image, fromCamera: true)
            }
            .ignoresSafeArea()
        }
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            Task { await load(newItem) }
        }
    }

    // MARK: - 最初の画面

    private var startView: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "hand.point.up.left")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("HoldLight")
                .font(.largeTitle.bold())
            Text("壁の写真でホールドを選ぶと、\n選んだホールド以外がグレーになります。\nスタート・ゴール、グレード、コメントも付けられます。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            VStack(spacing: 12) {
                Button {
                    showCamera = true
                } label: {
                    Label("カメラで撮る", systemImage: "camera")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))

                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("写真から選ぶ", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .padding(.horizontal, 32)

            if isLoading {
                ProgressView()
            }
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Spacer()
            Text("バージョン \(appVersion)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        return "\(version)(ビルド\(build))"
    }

    // MARK: - 画像を開く

    private func load(_ item: PhotosPickerItem) async {
        isLoading = true
        errorText = nil
        defer {
            isLoading = false
            pickerItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                errorText = "写真を読み込めませんでした。"
                return
            }
            open(image, fromCamera: false)
        } catch {
            errorText = "写真を読み込めませんでした。"
        }
    }

    private func open(_ image: UIImage, fromCamera: Bool) {
        guard let newModel = EditorModel(image: image, fromCamera: fromCamera) else {
            errorText = "画像を開けませんでした。"
            return
        }
        errorText = nil
        model = newModel
        Task { await newModel.prepare() }
    }
}
