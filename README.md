# HoldLight

クライミング壁の写真で、タップしたホールドだけを元の色で残し、それ以外をモノクロ(グレー)にする個人用 iPhone アプリ。データは端末内だけで処理し、通信は行わない。

## 機能(v0.1)

| 機能 | 内容 |
|---|---|
| 画像の取得 | カメラで撮影、または「写真」から選ぶ |
| ホールドの選択 | タップで選択、もう一度タップで解除。ピンチで拡大、ドラッグで移動 |
| 切り出し方式 | 「色」:タップした点の色に近い範囲を広げる(既定)/「物体(iOS)」:iOS 標準の被写体切り抜き |
| 色の幅 | 「色」方式の許容幅(5〜40、既定20)。離すと最後に選んだホールドを選び直す |
| 表示 | 背景の暗さ(0 = モノクロのみ)、縁取りの有無と色 |
| 保存 | 「写真」に JPEG で保存。カメラで撮った場合は元の写真も保存できる |
| 操作 | 戻す、全解除、等倍 |

## 構成

| パス | 内容 |
|---|---|
| `Sources/MyApp.swift` | アプリの入口 |
| `Sources/ContentView.swift` | 最初の画面(撮影・写真選択) |
| `Sources/EditorView.swift` | ホールド選択画面(タップ・拡大・操作パネル) |
| `Sources/EditorModel.swift` | 選択状態、切り出し、表示更新、保存の処理 |
| `Sources/ColorSegmenter.swift` | 「色」方式の切り出し(Lab 色空間での領域拡張、穴埋め) |
| `Sources/SubjectSegmenter.swift` | 「物体(iOS)」方式(Vision の VNGenerateForegroundInstanceMaskRequest) |
| `Sources/HoldRenderer.swift` | ハイライト画像の合成(Core Image) |
| `Sources/ImageTools.swift` | 画像の向き補正・縮小・画素の取り出し |
| `Sources/CameraPicker.swift` | カメラ画面 |
| `Sources/PhotoSaver.swift` | 「写真」への保存 |
| `project.yml` | XcodeGen の設定(バンドルID `local.holdlight.app`、iOS 26 以上) |
| `.github/workflows/build-ipa.yml` | GitHub Actions で署名なし IPA を作る |

## ビルドと導入

MoguLog と同じ手順(MoguLog_環境構築・開発・導入手順 MOGU-ENV-001 の 3.3、6章、7.3、8章)。成果物の名前は `HoldLight-ipa`(中に `HoldLight.ipa`)。
