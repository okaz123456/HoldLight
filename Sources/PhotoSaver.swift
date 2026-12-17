import Foundation
import Photos

/// 画像を「写真」アプリに保存する(追加のみの許可を使う)
enum PhotoSaver {

    enum SaveError: LocalizedError {
        case denied

        var errorDescription: String? {
            "写真への保存が許可されていません。iPhone の「設定」→「アプリ」→ HoldLight →「写真」で許可してください。"
        }
    }

    static func save(jpeg data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SaveError.denied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }
}
