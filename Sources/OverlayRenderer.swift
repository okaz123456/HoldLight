import Foundation
import CoreGraphics
import CoreText

/// グレード
enum Grade: String, CaseIterable, Identifiable, Sendable {
    case none = "なし"
    case q7 = "7Q"
    case q6 = "6Q"
    case q5 = "5Q"
    case q4 = "4Q"
    case q3 = "3Q"
    case q2 = "2Q"
    case q1 = "1Q"
    case d1 = "1D"
    case d2 = "2D"
    case d3 = "3D"

    var id: String { rawValue }
}

/// スタートの印(位置はすべて画像の幅・高さに対する割合 0〜1)
struct StartMarkerData: Sendable, Equatable {
    /// S の丸の中心
    let center: CGPoint
    /// 何点スタートか(S の下に表示)
    let points: Int
    /// 線の端(スタートの各ホールドの際)
    let lineEnds: [CGPoint]
}

/// コメント(中心の位置は画像の幅・高さに対する割合 0〜1)
struct CommentData: Sendable, Equatable {
    let text: String
    let center: CGPoint
}

/// 画像に重ねて描く注釈
struct OverlayData: Sendable, Equatable {
    var start: StartMarkerData?
    /// G の丸の中心
    var goal: CGPoint?
    var grade: Grade = .none
    var comments: [CommentData] = []

    var isEmpty: Bool { start == nil && goal == nil && grade == .none && comments.isEmpty }
}

/// S・G の印、グレード、コメントを画像に描き込む。
/// 大きさは画像の幅に比例させるので、表示用と保存用で同じ見た目になる
enum OverlayRenderer {

    // MARK: - 大きさ

    static func badgeRadius(for size: CGSize) -> CGFloat {
        max(10, size.width * 0.025)
    }

    static func commentFontSize(for size: CGSize) -> CGFloat {
        max(12, size.width * 0.032)
    }

    static func gradeFontSize(for size: CGSize) -> CGFloat {
        max(16, size.width * 0.06)
    }

    // MARK: - 色

    private static var white: CGColor { CGColor(red: 1, green: 1, blue: 1, alpha: 1) }
    private static var black: CGColor { CGColor(red: 0, green: 0, blue: 0, alpha: 1) }
    private static var startColor: CGColor { CGColor(red: 0.10, green: 0.66, blue: 0.30, alpha: 1) }
    private static var goalColor: CGColor { CGColor(red: 0.90, green: 0.15, blue: 0.18, alpha: 1) }
    private static var commentBackground: CGColor { CGColor(red: 1, green: 1, blue: 1, alpha: 0.9) }
    private static var gradeBackground: CGColor { CGColor(red: 0, green: 0, blue: 0, alpha: 0.7) }

    // MARK: - 描画

    static func draw(on image: CGImage, overlay: OverlayData) -> CGImage? {
        if overlay.isEmpty { return image }
        let width = image.width
        let height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // ここから先は左上を原点にして描く
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        let size = CGSize(width: width, height: height)
        if let start = overlay.start {
            drawStart(context, start: start, size: size)
        }
        if let goal = overlay.goal {
            let center = CGPoint(x: goal.x * size.width, y: goal.y * size.height)
            drawBadge(context, label: "G", color: goalColor, center: center, radius: badgeRadius(for: size))
        }
        for comment in overlay.comments {
            drawComment(context, comment: comment, size: size)
        }
        if overlay.grade != .none {
            drawGrade(context, grade: overlay.grade, size: size)
        }
        return context.makeImage()
    }

    /// コメントの枠(画素の座標、左上が原点)。タップの判定にも使う
    static func commentRect(_ comment: CommentData, size: CGSize) -> CGRect {
        let fontSize = commentFontSize(for: size)
        let text = makeLine(singleLine(comment.text), fontSize: fontSize, color: black)
        let padX: CGFloat = fontSize * 0.5
        let padY: CGFloat = fontSize * 0.3
        let boxWidth: CGFloat = text.width + padX * 2
        let boxHeight: CGFloat = text.ascent + text.descent + padY * 2
        let cx: CGFloat = comment.center.x * size.width
        let cy: CGFloat = comment.center.y * size.height
        return CGRect(x: cx - boxWidth / 2, y: cy - boxHeight / 2, width: boxWidth, height: boxHeight)
    }

    /// S の丸、各ホールドへの線、「◯点」の札
    private static func drawStart(_ context: CGContext, start: StartMarkerData, size: CGSize) {
        let radius = badgeRadius(for: size)
        let center = CGPoint(x: start.center.x * size.width, y: start.center.y * size.height)

        // 線(白いふち → 緑の順に重ねる)。S の丸の縁から、ホールドの際まで
        let lineWidth: CGFloat = max(2, radius * 0.18)
        context.setLineCap(.round)
        for pass in 0..<2 {
            context.setStrokeColor(pass == 0 ? white : startColor)
            context.setLineWidth(pass == 0 ? lineWidth + max(2, radius * 0.12) : lineWidth)
            for end in start.lineEnds {
                let target = CGPoint(x: end.x * size.width, y: end.y * size.height)
                let dx: CGFloat = target.x - center.x
                let dy: CGFloat = target.y - center.y
                let length: CGFloat = (dx * dx + dy * dy).squareRoot()
                if length <= radius { continue }
                let from = CGPoint(x: center.x + dx / length * radius, y: center.y + dy / length * radius)
                context.beginPath()
                context.move(to: from)
                context.addLine(to: target)
                context.strokePath()
            }
        }

        drawBadge(context, label: "S", color: startColor, center: center, radius: radius)

        // 「◯点」の札
        let label = makeLine("\(start.points)点", fontSize: radius * 0.75, color: white)
        let padX: CGFloat = radius * 0.3
        let padY: CGFloat = radius * 0.15
        let tagWidth: CGFloat = label.width + padX * 2
        let tagHeight: CGFloat = label.ascent + label.descent + padY * 2
        let tag = CGRect(x: center.x - tagWidth / 2, y: center.y + radius * 1.15, width: tagWidth, height: tagHeight)
        let corner: CGFloat = tagHeight / 2
        context.addPath(CGPath(roundedRect: tag, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.setFillColor(startColor)
        context.fillPath()
        context.addPath(CGPath(roundedRect: tag, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.setStrokeColor(white)
        context.setLineWidth(max(1.5, radius * 0.08))
        context.strokePath()
        context.textPosition = CGPoint(x: tag.minX + padX, y: tag.minY + padY + label.ascent)
        CTLineDraw(label.line, context)
    }

    private static func drawBadge(_ context: CGContext, label: String, color: CGColor, center: CGPoint, radius: CGFloat) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(color)
        context.fillEllipse(in: rect)
        let ringWidth: CGFloat = radius * 0.14
        context.setStrokeColor(white)
        context.setLineWidth(ringWidth)
        context.strokeEllipse(in: rect.insetBy(dx: ringWidth / 2, dy: ringWidth / 2))

        let text = makeLine(label, fontSize: radius * 1.25, color: white)
        let baseline: CGFloat = center.y + (text.ascent - text.descent) / 2
        context.textPosition = CGPoint(x: center.x - text.width / 2, y: baseline)
        CTLineDraw(text.line, context)
    }

    private static func drawComment(_ context: CGContext, comment: CommentData, size: CGSize) {
        let fontSize = commentFontSize(for: size)
        let rect = commentRect(comment, size: size)
        let corner: CGFloat = min(fontSize * 0.35, rect.height / 2, rect.width / 2)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.setFillColor(commentBackground)
        context.fillPath()

        let text = makeLine(singleLine(comment.text), fontSize: fontSize, color: black)
        let padY: CGFloat = fontSize * 0.3
        context.textPosition = CGPoint(x: rect.midX - text.width / 2, y: rect.minY + padY + text.ascent)
        CTLineDraw(text.line, context)
    }

    private static func drawGrade(_ context: CGContext, grade: Grade, size: CGSize) {
        let fontSize = gradeFontSize(for: size)
        let text = makeLine(grade.rawValue, fontSize: fontSize, color: white)
        let padX: CGFloat = fontSize * 0.45
        let padY: CGFloat = fontSize * 0.25
        let margin: CGFloat = size.width * 0.03
        let boxWidth: CGFloat = text.width + padX * 2
        let boxHeight: CGFloat = text.ascent + text.descent + padY * 2
        let rect = CGRect(x: size.width - margin - boxWidth, y: margin, width: boxWidth, height: boxHeight)
        let corner: CGFloat = min(fontSize * 0.3, boxHeight / 2)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.setFillColor(gradeBackground)
        context.fillPath()

        context.textPosition = CGPoint(x: rect.minX + padX, y: rect.minY + padY + text.ascent)
        CTLineDraw(text.line, context)
    }

    // MARK: - 文字

    private struct TextLine {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
    }

    private static func makeLine(_ string: String, fontSize: CGFloat, color: CGColor) -> TextLine {
        let font: CTFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        return TextLine(line: line, width: width, ascent: ascent, descent: descent)
    }

    private static func singleLine(_ text: String) -> String {
        let trimmed = text.replacingOccurrences(of: "\n", with: " ")
        return trimmed.isEmpty ? " " : trimmed
    }
}
