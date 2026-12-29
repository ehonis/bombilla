import AppKit
import CoreText
import EditorCore
import Foundation

/// Text and shape layers, drawn by the editor itself on a clear canvas.
enum NativeLayer {
    static func draw(_ layer: CodeLayer, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let canvas = CGSize(width: width, height: height)
        if layer.engine == .text { text(Values(layer), ctx, canvas) } else { shape(Values(layer), ctx, canvas) }
        return ctx.makeImage()
    }

    private struct Values {
        let layer: CodeLayer
        let defaults: [LayerParam]
        init(_ l: CodeLayer) { layer = l; defaults = l.engine == .text ? CodeLayer.textParams : CodeLayer.shapeParams }
        private func value(_ n: String) -> ParamValue? { layer[n] ?? defaults.first { $0.name == n }?.value }
        func number(_ n: String) -> CGFloat { CGFloat(value(n)?.double ?? 0) }
        func string(_ n: String) -> String { value(n)?.string ?? "" }
        func color(_ n: String) -> CGColor {
            let c = RGBA(string(n)) ?? RGBA("#FFFFFF")!
            return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        }
        func shadow(_ ctx: CGContext) {
            let blur = number("shadow")
            if blur > 0 { ctx.setShadow(offset: CGSize(width: 0, height: -blur / 4), blur: blur, color: color("shadowColor")) }
        }
    }

    // MARK: text

    private static func font(_ family: String, _ weight: String, _ size: CGFloat) -> CTFont {
        let weights: [String: NSFont.Weight] = ["light": .light, "regular": .regular, "medium": .medium, "semibold": .semibold,
                                                "bold": .bold, "heavy": .heavy, "black": .black]
        let w = weights[weight] ?? .bold
        if family.isEmpty || family.lowercased() == "system" { return NSFont.systemFont(ofSize: size, weight: w) as CTFont }
        let d = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute: [kCTFontWeightTrait: w.rawValue],
        ] as CFDictionary)
        let f = CTFontCreateWithFontDescriptor(d, size, nil)
        // A family that is not installed comes back as another one: a name may also be one exact font.
        if (CTFontCopyFamilyName(f) as String).caseInsensitiveCompare(family) != .orderedSame, let exact = NSFont(name: family, size: size) { return exact as CTFont }
        return f
    }

    private static func textLayout(_ v: Values, _ canvas: CGSize) -> (frame: CTFrame, box: CGRect, at: CGRect, line: NSAttributedString) {
        let align: CTTextAlignment = switch v.string("align") { case "left": .left; case "right": .right; default: .center }
        let size = v.number("size"), f = font(v.string("font"), v.string("weight"), size)
        let style = NSMutableParagraphStyle()
        style.alignment = align == .left ? .left : align == .right ? .right : .center
        style.lineHeightMultiple = 0
        let line = size * v.number("lineHeight")
        style.minimumLineHeight = line
        style.maximumLineHeight = line
        let s = NSAttributedString(string: v.string("text"), attributes: [
            .init(kCTFontAttributeName as String): f, .init(kCTForegroundColorAttributeName as String): v.color("color"),
            .init(kCTKernAttributeName as String): v.number("tracking"), .paragraphStyle: style,
        ])
        let setter = CTFramesetterCreateWithAttributedString(s)
        let wrap = v.number("width") > 0 ? v.number("width") : CGFloat.greatestFiniteMagnitude
        let fits = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: wrap, height: .greatestFiniteMagnitude), nil)
        // Whole pixels, so the text is as sharp as it can be.
        let w = ceil(wrap < .greatestFiniteMagnitude ? wrap : fits.width) + 2, h = ceil(fits.height) + 2
        let at = CGRect(x: ((canvas.width - w) / 2).rounded(), y: ((canvas.height - h) / 2).rounded(), width: w, height: h)
        let pad = v.number("padding")
        return (CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: at, transform: nil), nil), at.insetBy(dx: -pad, dy: -pad), at, s)
    }

    private static func text(_ v: Values, _ ctx: CGContext, _ canvas: CGSize) {
        let l = textLayout(v, canvas)
        let back = v.color("background")
        if back.alpha > 0 {
            let r = min(v.number("radius"), min(l.box.width, l.box.height) / 2)
            ctx.addPath(CGPath(roundedRect: l.box, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.setFillColor(back)
            ctx.fillPath()
        }
        ctx.saveGState()
        v.shadow(ctx)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let outline = v.number("outline")
        if outline > 0 {
            // The outline goes around the letters: drawn twice as wide, the
            // letters over it.
            ctx.setTextDrawingMode(.stroke)
            ctx.setLineWidth(outline * 2)
            ctx.setLineJoin(.round)
            let s = NSMutableAttributedString(attributedString: l.line)
            s.removeAttribute(.init(kCTForegroundColorAttributeName as String), range: NSRange(location: 0, length: s.length))
            s.addAttribute(.init(kCTForegroundColorFromContextAttributeName as String), value: true, range: NSRange(location: 0, length: s.length))
            ctx.setStrokeColor(v.color("outlineColor"))
            CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(s), CFRange(), CGPath(rect: l.at, transform: nil), nil), ctx)
            ctx.setTextDrawingMode(.fill)
        }
        CTFrameDraw(l.frame, ctx)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // MARK: shapes

    private static func shapeBox(_ v: Values, _ canvas: CGSize) -> CGRect {
        let w = v.number("width"), h = v.number("height")
        return CGRect(x: (canvas.width - w) / 2, y: (canvas.height - h) / 2, width: w, height: h)
    }

    private static func shape(_ v: Values, _ ctx: CGContext, _ canvas: CGSize) {
        let box = shapeBox(v, canvas), kind = v.string("shape"), stroke = v.number("stroke")
        v.shadow(ctx)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { ctx.endTransparencyLayer() }
        let path = CGMutablePath()
        switch kind {
        case "ellipse": path.addEllipse(in: box)
        case "triangle": path.addLines(between: [CGPoint(x: box.midX, y: box.maxY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.minX, y: box.minY)]); path.closeSubpath()
        case "line", "arrow":
            // Across the box, as thick as the box is high unless a thickness is set.
            let t = stroke > 0 ? stroke : box.height, y = box.midY
            let head = kind == "arrow" ? min(t * 3, box.width) : 0
            ctx.setFillColor(v.color("fill"))
            ctx.fill(CGRect(x: box.minX, y: y - t / 2, width: box.width - head, height: t))
            if head > 0 {
                ctx.addLines(between: [CGPoint(x: box.maxX - head, y: y + head / 2), CGPoint(x: box.maxX, y: y), CGPoint(x: box.maxX - head, y: y - head / 2)])
                ctx.fillPath()
            }
            return
        default:
            let r = min(v.number("radius"), min(box.width, box.height) / 2)
            path.addRoundedRect(in: box, cornerWidth: r, cornerHeight: r)
        }
        ctx.addPath(path)
        ctx.setFillColor(v.color("fill"))
        ctx.fillPath()
        if stroke > 0 {
            // Inside the shape, so its size stays what was asked for.
            ctx.addPath(path)
            ctx.clip()
            ctx.addPath(path)
            ctx.setLineWidth(stroke * 2)
            ctx.setStrokeColor(v.color("strokeColor"))
            ctx.strokePath()
        }
    }
}
