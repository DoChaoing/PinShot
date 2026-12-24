import CoreGraphics
import CoreText
import Foundation

package enum EditTool: String, CaseIterable, Sendable {
    case pen = "画笔", arrow = "箭头", rectangle = "矩形", text = "文字", mosaic = "马赛克", cover = "遮挡", crop = "裁剪"

    var icon: String {
        switch self {
        case .pen: "pencil.tip"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .text: "character.textbox"
        case .mosaic: "square.grid.3x3.fill"
        case .cover: "rectangle.fill"
        case .crop: "crop"
        }
    }
}

package enum InkColor: String, CaseIterable, Sendable {
    case red = "红", orange = "橙", green = "绿", blue = "蓝", black = "黑", white = "白"
    var cg: CGColor {
        switch self {
        case .red: CGColor(red: 1, green: 0.19, blue: 0.23, alpha: 1)
        case .orange: CGColor(red: 1, green: 0.62, blue: 0.02, alpha: 1)
        case .green: CGColor(red: 0, green: 0.75, blue: 0.44, alpha: 1)
        case .blue: CGColor(red: 0.04, green: 0.47, blue: 1, alpha: 1)
        case .black: CGColor(gray: 0.04, alpha: 1)
        case .white: CGColor(gray: 1, alpha: 1)
        }
    }
}

/// All operations use points relative to the original image, with y increasing downward.
/// The undo stack contains geometry and text, never one full-size bitmap per step.
package struct ImageEdits: Sendable {
    struct Mark: Sendable {
        let tool: EditTool
        let points: [CGPoint]
        let color: InkColor
        let width: CGFloat
        let text: String

        var rect: CGRect {
            let first = points[0], last = points.last!
            return CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                          width: abs(first.x - last.x), height: abs(first.y - last.y))
        }

        var path: CGPath {
            let path = CGMutablePath()
            let first = points[0], end = points.last!
            switch tool {
            case .pen:
                path.addLines(between: points)
                if points.count == 1 {
                    path.move(to: first)
                    path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y))
                }
            case .arrow:
                let angle = atan2(end.y - first.y, end.x - first.x)
                let length = min(hypot(end.y - first.y, end.x - first.x) * 0.45, width * 4 + 6)
                path.move(to: first)
                path.addLine(to: end)
                for a in [angle - 0.52, angle + 0.52] {
                    path.move(to: end)
                    path.addLine(to: CGPoint(x: end.x - length * cos(a), y: end.y - length * sin(a)))
                }
            case .rectangle, .mosaic, .cover, .crop: path.addRect(rect)
            case .text: break
            }
            return path
        }
    }

    package let source: Shot
    private var marks: [Mark] = []
    private var future: [Mark] = []
    private var mosaic: CGImage?
    package var canUndo: Bool { !marks.isEmpty }
    package var canRedo: Bool { !future.isEmpty }
    package var visible: CGRect {
        marks.last(where: { $0.tool == .crop })?.rect ?? CGRect(origin: .zero, size: source.size)
    }
    var pixelSize: CGSize {
        CGSize(width: (visible.width * CGFloat(source.image.width) / source.size.width).rounded(),
               height: (visible.height * CGFloat(source.image.height) / source.size.height).rounded())
    }

    package init(_ source: Shot) { self.source = source }

    package mutating func add(_ tool: EditTool, _ input: [CGPoint], color: InkColor = .red,
                              width: CGFloat = 3, text: String = "") {
        guard !input.isEmpty, width > 0 else { return }
        let area = visible
        let points = input.map { $0.clamped(to: area) }
        var mark = Mark(tool: tool, points: points, color: color, width: width, text: text)
        switch tool {
        case .text:
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        case .arrow:
            guard hypot(mark.rect.width, mark.rect.height) > 1 else { return }
        case .pen: break
        case .rectangle, .mosaic, .cover, .crop:
            guard !mark.rect.isEmpty else { return }
            if tool == .crop {
                let pixels = CGSize(width: source.image.width, height: source.image.height)
                let geometry = CaptureGeometry(screen: CGRect(origin: .zero, size: source.size), pixels: pixels)
                guard let box = geometry.pixelRect(mark.rect), box.width >= 2, box.height >= 2 else { return }
                let aligned = box.applying(CGAffineTransform(scaleX: source.size.width / pixels.width,
                                                           y: source.size.height / pixels.height))
                guard aligned != area else { return }
                mark = Mark(tool: tool, points: [aligned.origin, CGPoint(x: aligned.maxX, y: aligned.maxY)],
                            color: color, width: width, text: "")
            }
            if tool == .mosaic, mosaic == nil { mosaic = makeMosaic() }
        }
        marks.append(mark)
        future.removeAll()
    }

    package mutating func undo() {
        if let mark = marks.popLast() { future.append(mark) }
    }

    package mutating func redo() {
        if let mark = future.popLast() { marks.append(mark) }
    }

    private func bitmap(width: Int, height: Int) -> CGContext? {
        let space = source.image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space ?? CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private func makeMosaic() -> CGImage? {
        let w = max(1, Int(source.size.width / 14)), h = max(1, Int(source.size.height / 14))
        guard let ctx = bitmap(width: w, height: h) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(source.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private func drawImage(_ image: CGImage, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: source.size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: source.size))
        ctx.restoreGState()
    }

    private func drawText(_ mark: Mark, in ctx: CGContext) {
        let size = mark.width * 3 + 12
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let string = NSAttributedString(string: mark.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): mark.color.cg,
        ])
        let line = CTLineCreateWithAttributedString(string)
        ctx.translateBy(x: mark.points[0].x, y: mark.points[0].y + CTFontGetAscent(font))
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
    }

    // Both the AppKit preview and the full-resolution export call this renderer.
    func draw(in ctx: CGContext, target: CGRect) {
        let area = visible
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: target)
        ctx.translateBy(x: target.minX, y: target.minY)
        ctx.scaleBy(x: target.width / area.width, y: target.height / area.height)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        drawImage(source.image, in: ctx)
        for mark in marks {
            ctx.saveGState()
            switch mark.tool {
            case .crop, .cover: break
            case .text: drawText(mark, in: ctx)
            case .mosaic:
                ctx.clip(to: mark.rect)
                ctx.setFillColor(gray: 0.17, alpha: 1)
                ctx.fill(mark.rect)
                ctx.interpolationQuality = .none
                if let mosaic { drawImage(mosaic, in: ctx) }
            case .arrow, .rectangle, .pen:
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.setLineWidth(mark.width)
                ctx.setStrokeColor(mark.color.cg)
                ctx.addPath(mark.path)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
        // Opaque covers are always last: a subsequent mosaic of the source must
        // never reveal a previously covered area. Round outward to whole pixels.
        ctx.setShouldAntialias(false)
        ctx.setFillColor(gray: 0, alpha: 1)
        for mark in marks where mark.tool == .cover {
            ctx.fill(ctx.convertToUserSpace(ctx.convertToDeviceSpace(mark.rect).integral))
        }
    }

    package func render() throws -> Shot {
        guard !marks.isEmpty else { return source }
        if marks.allSatisfy({ $0.tool == .crop }) { return try source.cropped(to: visible) }
        let size = pixelSize
        guard let ctx = bitmap(width: Int(size.width), height: Int(size.height)) else { throw ShotError.invalidImage }
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        draw(in: ctx, target: CGRect(origin: .zero, size: size))
        guard let output = ctx.makeImage() else { throw ShotError.invalidImage }
        return Shot(output, size: visible.size)
    }
}
