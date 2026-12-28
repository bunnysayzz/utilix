import AppKit
import CoreImage
import Foundation

// MARK: - Screenshot annotation engine
//
// Shapes live in NORMALIZED coordinates (0...1 of the base image) so one
// model renders at any scale and survives crop/resize. Rendering is Core
// Graphics (headless-safe, unit-tested); the editor window owns tool state
// and panels. Blur is a CIFilter pixellate over the region (no capture
// permission needed — it transforms pixels we already hold).
enum AnnotShape: Equatable {
    case arrow(from: CGPoint, to: CGPoint, width: CGFloat)
    case line(from: CGPoint, to: CGPoint, width: CGFloat)
    case box(rect: CGRect, width: CGFloat)
    case ellipse(rect: CGRect, width: CGFloat)
    case highlight(rect: CGRect)
    case text(at: CGPoint, string: String, size: CGFloat)
    case stepNumber(at: CGPoint, index: Int)
    case blur(rect: CGRect)
    /// Another capture composed onto this canvas (Multi-Snap): placed by `rect`
    /// and draggable like every other object, so the user decides where the
    /// second shot sits instead of the app guessing. Reference semantics for
    /// the pixels: two layers are the same layer only when they draw the same
    /// capture (see `==`, written by hand because CGImage is not Equatable).
    case image(rect: CGRect, image: CGImage)

    /// Badge radius for a step number, in canvas pixels: scales with the image
    /// so the dot reads the same on a Retina capture and on a small crop.
    static func stepRadius(for size: CGSize) -> CGFloat {
        max(11, size.height / 55)
    }

    static func == (lhs: AnnotShape, rhs: AnnotShape) -> Bool {
        switch (lhs, rhs) {
        case let (.arrow(af, at, aw), .arrow(bf, bt, bw)):
            return af == bf && at == bt && aw == bw
        case let (.line(af, at, aw), .line(bf, bt, bw)):
            return af == bf && at == bt && aw == bw
        case let (.box(ar, aw), .box(br, bw)):
            return ar == br && aw == bw
        case let (.ellipse(ar, aw), .ellipse(br, bw)):
            return ar == br && aw == bw
        case let (.highlight(ar), .highlight(br)):
            return ar == br
        case let (.text(ap, as1, az), .text(bp, bs, bz)):
            return ap == bp && as1 == bs && az == bz
        case let (.stepNumber(ap, ai), .stepNumber(bp, bi)):
            return ap == bp && ai == bi
        case let (.blur(ar), .blur(br)):
            return ar == br
        case let (.image(ar, ai), .image(br, bi)):
            return ar == br && ai === bi
        default:
            return false
        }
    }

    /// Normalized from pixel rect (0...1). Degenerate rects (a click, not
    /// a drag) return nil — the editor treats those as cancels, never
    /// zero-area shapes.
    static func normalizedRect(_ rect: CGRect, in size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        let nx = rect.minX / size.width
        let ny = rect.minY / size.height
        let nw = rect.width / size.width
        let nh = rect.height / size.height
        guard nw > 0.002 || nh > 0.002 else { return nil }
        return CGRect(x: nx, y: ny, width: nw, height: nh)
    }

    static func denormalizedRect(_ rect: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
               width: rect.width * size.width, height: rect.height * size.height)
    }
}

enum AnnotEngine {
    static let accent = NSColor(red: 1.0, green: 0.388, blue: 0.388, alpha: 1)

    /// Renders base + shapes into a new image (nil only when the context
    /// itself fails). Text draws via CTLine (AppKit-free, headless-safe).
    static func render(base: CGImage, shapes: [AnnotShape]) -> CGImage? {
        let w = base.width
        let h = base.height
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        // CGImage origin is bottom-left; callers pass top-left UI rects, so
        // flip once here (single source of truth for the flip).
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        let size = CGSize(width: w, height: h)
        for shape in shapes {
            draw(shape, in: ctx, size: size)
        }
        return ctx.makeImage()
    }

    private static func draw(_ shape: AnnotShape, in ctx: CGContext, size: CGSize) {
        switch shape {
        case .arrow(let from, let to, let width):
            let a = CGPoint(x: from.x * size.width, y: from.y * size.height)
            let b = CGPoint(x: to.x * size.width, y: to.y * size.height)
            accent.setStroke()
            ctx.setLineWidth(max(2, width))
            ctx.setLineCap(.round)
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.strokePath()
            // Arrowhead: two barbs at 150° from the shaft.
            let angle = atan2(b.y - a.y, b.x - a.x)
            let headLen = max(10, width * 4)
            for barb in [angle + .pi * 5 / 6, angle - .pi * 5 / 6] {
                ctx.move(to: b)
                ctx.addLine(to: CGPoint(x: b.x + headLen * cos(barb),
                                        y: b.y + headLen * sin(barb)))
                ctx.strokePath()
            }
        case .line(let from, let to, let width):
            let a = CGPoint(x: from.x * size.width, y: from.y * size.height)
            let b = CGPoint(x: to.x * size.width, y: to.y * size.height)
            accent.setStroke()
            ctx.setLineWidth(max(2, width))
            ctx.setLineCap(.round)
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.strokePath()
        case .box(let rect, let width):
            accent.setStroke()
            ctx.setLineWidth(max(2, width))
            ctx.stroke(AnnotShape.denormalizedRect(rect, in: size))
        case .ellipse(let rect, let width):
            accent.setStroke()
            ctx.setLineWidth(max(2, width))
            ctx.strokeEllipse(in: AnnotShape.denormalizedRect(rect, in: size))
        case .highlight(let rect):
            // Marker wash: ember at 32% under multiply, so text beneath stays
            // readable (the point of a highlight) and the single-accent
            // identity holds on the exported image.
            ctx.saveGState()
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(accent.withAlphaComponent(0.32).cgColor)
            ctx.fill(AnnotShape.denormalizedRect(rect, in: size))
            ctx.restoreGState()
        case .text(let at, let string, let sizePt):
            let p = CGPoint(x: at.x * size.width, y: at.y * size.height)
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, sizePt, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: accent,
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
            drawText(line, at: p, ascent: CTFontGetAscent(font), in: ctx)
        case .stepNumber(let at, let index):
            let p = CGPoint(x: at.x * size.width, y: at.y * size.height)
            let radius = AnnotShape.stepRadius(for: size)
            accent.setFill()
            ctx.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius,
                                       width: radius * 2, height: radius * 2))
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, radius * 1.15, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white,
            ]
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: String(index), attributes: attrs))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            // Centered on the dot, and upright: the same text-matrix
            // compensation the text tool uses.
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: p.x - textWidth / 2, y: p.y + (ascent - descent) / 2)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        case .image(let rect, let shot):
            // Same flipped space as the base draw, so the layer lands the right
            // way up at the rect the placement math chose.
            ctx.draw(shot, in: AnnotShape.denormalizedRect(rect, in: size))
        case .blur(let rect):
            // Pixellate the region in place: crop → filter → draw back.
            let pixel = AnnotShape.denormalizedRect(rect, in: size).integral
            guard pixel.width >= 4, pixel.height >= 4,
                  let cropped = baseImageCrop(ctx: ctx, rect: pixel, size: size) else { return }
            let ci = CIImage(cgImage: cropped)
            guard let filter = CIFilter(name: "CIPixellate") else { return }
            filter.setValue(ci, forKey: kCIInputImageKey)
            filter.setValue(max(8, min(pixel.width, pixel.height) / 12), forKey: kCIInputScaleKey)
            guard let out = filter.outputImage,
                  let cg = CIContext().createCGImage(out, from: out.extent) else { return }
            ctx.draw(cg, in: pixel)
        }
    }

    /// Draws a Core Text line at a top-left origin. The canvas is flipped for
    /// image drawing, so an unadjusted CTLineDraw renders MIRRORED text in the
    /// exported file (the AppKit preview looked right, which is how that
    /// survived): the compensating text matrix keeps glyphs upright, and the
    /// baseline moves down by the ascent so the ink lands below the point,
    /// exactly as the preview draws it.
    private static func drawText(_ line: CTLine, at point: CGPoint, ascent: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: point.x, y: point.y + ascent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Snapshots the already-drawn canvas region for the blur source.
    private static func baseImageCrop(ctx: CGContext, rect: CGRect, size: CGSize) -> CGImage? {
        guard let full = ctx.makeImage() else { return nil }
        // Canvas is flipped (see render): flip the crop rect back to
        // image coordinates before cropping.
        let flipped = CGRect(x: rect.minX, y: size.height - rect.maxY,
                             width: rect.width, height: rect.height)
        return full.cropping(to: flipped.integral)
    }

    /// Crops the base to a normalized rect (nil on degenerate input).
    static func crop(base: CGImage, to rect: CGRect) -> CGImage? {
        let pixel = AnnotShape.denormalizedRect(rect, in: CGSize(width: base.width, height: base.height)).integral
        guard pixel.width >= 2, pixel.height >= 2 else { return nil }
        return base.cropping(to: pixel)
    }

    // MARK: - Canvas geometry
    //
    // The editor fits the shot to the window and has a select tool, and both are
    // pure math between the image and the view. Kept here (rather than inside the
    // AppKit view) so the placement rules are pinned by test: a hit test that
    // disagrees with the drawing by a few points reads as "clicking the box does
    // nothing", which is the kind of bug nobody can describe in a bug report.

    /// Aspect-fit rect of an image inside a view's bounds, never magnified past
    /// 1:1. The editor dropped its 100%/200% zoom control (it could not fit the
    /// window it opens in), so this is the one mapping between the shot and the
    /// view: a capture bigger than the window is scaled down to fit, and a small
    /// crop keeps its own pixels instead of being blown up into a blur.
    static func canvasFit(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        let fitted = fitRect(imageSize: imageSize, in: bounds)
        guard fitted.width > 0, imageSize.width > 0, imageSize.height > 0,
              fitted.width > imageSize.width else { return fitted }
        // 1:1, centered in the same bounds fitRect would have used.
        return CGRect(x: bounds.minX + (bounds.width - imageSize.width) / 2,
                      y: bounds.minY + (bounds.height - imageSize.height) / 2,
                      width: imageSize.width, height: imageSize.height)
    }

    /// Aspect-fit rect of an image inside a view's bounds.
    static func fitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: bounds.minX + (bounds.width - size.width) / 2,
                      y: bounds.minY + (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Inverse of the canvas mapping: a point in view coordinates -> normalized
    /// image coordinates, given the image's rect inside the view. The canvas
    /// normalized by the *view* size, which only equals the image rect when the
    /// shot is drawn 1:1: on the fitted canvas (the only mode the editor has now)
    /// every drag was offset by the letterbox margins and sized by the view, so
    /// the outline appeared somewhere else than the drag, and the saved file
    /// inherited it. Pure, so the round trip is pinned by test.
    static func normalizedPoint(_ point: CGPoint, inFit fit: CGRect) -> CGPoint? {
        guard fit.width > 0, fit.height > 0 else { return nil }
        return CGPoint(x: (point.x - fit.minX) / fit.width,
                       y: (point.y - fit.minY) / fit.height)
    }

    /// Same mapping for a dragged rect (box, blur, crop), keeping the sliver
    /// rejection `AnnotShape.normalizedRect` applies to a click with no drag.
    static func normalizedRect(_ rect: CGRect, inFit fit: CGRect) -> CGRect? {
        guard fit.width > 0, fit.height > 0 else { return nil }
        let local = CGRect(x: rect.minX - fit.minX, y: rect.minY - fit.minY,
                           width: rect.width, height: rect.height)
        return AnnotShape.normalizedRect(local, in: fit.size)
    }

    /// Topmost shape under `point` (view coordinates), or nil. Searched last
    /// first, because the last shape drawn is the one the user sees on top.
    static func hitTest(shapes: [AnnotShape], at point: CGPoint, fit: CGRect,
                        imageSize: CGSize, tolerance: CGFloat = 6) -> Int? {
        guard fit.width > 0, fit.height > 0 else { return nil }
        for (index, shape) in shapes.enumerated().reversed() {
            let box = bounds(of: shape, in: fit, imageSize: imageSize)
            switch shape {
            case .arrow(let from, let to, _), .line(let from, let to, _):
                let a = map(from, through: fit), b = map(to, through: fit)
                if distance(from: point, toSegment: a, b) <= max(tolerance, 8) { return index }
            case .stepNumber(let at, _):
                // Circular target, not the bounding box: the badge is a dot, and
                // the corner of its box should not grab it.
                let center = map(at, through: fit)
                let scale = imageSize.height > 0 ? fit.height / imageSize.height : 1
                let radius = AnnotShape.stepRadius(for: imageSize) * scale
                if hypot(point.x - center.x, point.y - center.y) <= radius + tolerance { return index }
            case .box, .blur, .image, .ellipse, .highlight, .text:
                if box.insetBy(dx: -tolerance, dy: -tolerance).contains(point) { return index }
            }
        }
        return nil
    }

    /// Outline of a shape in view coordinates: the selection chrome's frame and
    /// the click target for everything that is not an arrow.
    static func bounds(of shape: AnnotShape, in fit: CGRect, imageSize: CGSize) -> CGRect {
        switch shape {
        case .arrow(let from, let to, _), .line(let from, let to, _):
            let a = map(from, through: fit), b = map(to, through: fit)
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                          width: abs(b.x - a.x), height: abs(b.y - a.y))
        case .box(let rect, _), .blur(let rect), .image(let rect, _),
             .ellipse(let rect, _), .highlight(let rect):
            return map(rect, through: fit)
        case .stepNumber(let at, _):
            let center = map(at, through: fit)
            let scale = imageSize.height > 0 ? fit.height / imageSize.height : 1
            let radius = AnnotShape.stepRadius(for: imageSize) * scale
            return CGRect(x: center.x - radius, y: center.y - radius,
                          width: radius * 2, height: radius * 2)
        case .text(let at, let string, let sizePt):
            let origin = map(at, through: fit)
            // Font size in view points: the render uses image pixels, so the
            // preview (and this box) scale by the fit ratio.
            let size = imageSize.height > 0 ? sizePt * fit.height / imageSize.height : sizePt
            let preview = max(10, size)
            return CGRect(x: origin.x, y: origin.y,
                          width: max(12, CGFloat(string.count) * preview * 0.62),
                          height: preview * 1.25)
        }
    }

    /// Moves a shape by a normalized delta, clamped so it cannot be pushed off
    /// the image (a shape dragged off the edge is unreachable without undo).
    static func moved(_ shape: AnnotShape, by delta: CGPoint) -> AnnotShape {
        func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
        switch shape {
        case .arrow(let from, let to, let width):
            // Keep the arrow's shape: clamp the translation so both ends stay
            // inside, rather than clamping each end separately.
            let dx = min(max(delta.x, -min(from.x, to.x)), 1 - max(from.x, to.x))
            let dy = min(max(delta.y, -min(from.y, to.y)), 1 - max(from.y, to.y))
            return .arrow(from: CGPoint(x: from.x + dx, y: from.y + dy),
                          to: CGPoint(x: to.x + dx, y: to.y + dy), width: width)
        case .line(let from, let to, let width):
            // Same translation clamp as the arrow: keep the line's shape.
            let dx = min(max(delta.x, -min(from.x, to.x)), 1 - max(from.x, to.x))
            let dy = min(max(delta.y, -min(from.y, to.y)), 1 - max(from.y, to.y))
            return .line(from: CGPoint(x: from.x + dx, y: from.y + dy),
                         to: CGPoint(x: to.x + dx, y: to.y + dy), width: width)
        case .box(let rect, let width):
            return .box(rect: movedRect(rect, by: delta), width: width)
        case .ellipse(let rect, let width):
            return .ellipse(rect: movedRect(rect, by: delta), width: width)
        case .highlight(let rect):
            return .highlight(rect: movedRect(rect, by: delta))
        case .blur(let rect):
            return .blur(rect: movedRect(rect, by: delta))
        case .text(let at, let string, let size):
            return .text(at: CGPoint(x: clamp(at.x + delta.x), y: clamp(at.y + delta.y)),
                         string: string, size: size)
        case .stepNumber(let at, let index):
            return .stepNumber(at: CGPoint(x: clamp(at.x + delta.x), y: clamp(at.y + delta.y)),
                               index: index)
        case .image(let rect, let shot):
            return .image(rect: movedRect(rect, by: delta), image: shot)
        }
    }

    // MARK: - Multi-Snap canvas growth

    /// Re-normalizes shapes after the canvas size changes, so every object keeps
    /// the pixel position it already had. A new shot grows the canvas, and
    /// normalized coordinates are relative to the canvas size: without this the
    /// existing markup would slide down (or stretch sideways) the moment a
    /// second capture was added.
    static func renormalized(_ shapes: [AnnotShape], from old: CGSize, to new: CGSize) -> [AnnotShape] {
        guard old.width > 0, old.height > 0, new.width > 0, new.height > 0,
              old != new else { return shapes }
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x * old.width / new.width, y: p.y * old.height / new.height)
        }
        func rect(_ r: CGRect) -> CGRect {
            let px = AnnotShape.denormalizedRect(r, in: old)
            return CGRect(x: px.minX / new.width, y: px.minY / new.height,
                          width: px.width / new.width, height: px.height / new.height)
        }
        return shapes.map { shape in
            switch shape {
            case .arrow(let from, let to, let width):
                return .arrow(from: point(from), to: point(to), width: width)
            case .line(let from, let to, let width):
                return .line(from: point(from), to: point(to), width: width)
            case .box(let r, let width):
                return .box(rect: rect(r), width: width)
            case .ellipse(let r, let width):
                return .ellipse(rect: rect(r), width: width)
            case .highlight(let r):
                return .highlight(rect: rect(r))
            case .blur(let r):
                return .blur(rect: rect(r))
            case .text(let at, let string, let size):
                // Text size is in canvas pixels: growth adds space, it does not
                // rescale the content, so the point size is carried over.
                return .text(at: point(at), string: string, size: size)
            case .stepNumber(let at, let index):
                return .stepNumber(at: point(at), index: index)
            case .image(let r, let shot):
                return .image(rect: rect(r), image: shot)
            }
        }
    }

    /// A transparent canvas of `size` with `base` drawn at the top left, used
    /// when a Multi-Snap shot makes the canvas bigger: a layer placed outside
    /// the old bounds would otherwise be clipped away.
    static func enlarged(_ base: CGImage, to size: CGSize) -> CGImage? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 0, h > 0 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        return ctx.makeImage()
    }

    private static func movedRect(_ rect: CGRect, by delta: CGPoint) -> CGRect {
        let x = min(max(rect.origin.x + delta.x, 0), max(0, 1 - rect.width))
        let y = min(max(rect.origin.y + delta.y, 0), max(0, 1 - rect.height))
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    private static func map(_ point: CGPoint, through fit: CGRect) -> CGPoint {
        CGPoint(x: fit.minX + point.x * fit.width, y: fit.minY + point.y * fit.height)
    }

    private static func map(_ rect: CGRect, through fit: CGRect) -> CGRect {
        CGRect(x: fit.minX + rect.minX * fit.width, y: fit.minY + rect.minY * fit.height,
               width: rect.width * fit.width, height: rect.height * fit.height)
    }

    private static func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0.0001 else { return hypot(point.x - a.x, point.y - a.y) }
        var t = ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared
        t = min(max(t, 0), 1)
        return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
    }
}

// MARK: - Multi-Snap placement

/// Where a Multi-Snap shot lands and how much the canvas has to grow.
///
/// Mature tools all do this the same way: the shot is added to the *current*
/// canvas and the user drags it (Shottr's "Add Capture" button, CleanShot X's
/// drag-into-the-editor, macshot's editor button that composes extra regions
/// into one image). What those tools do not spell out is the canvas algebra, so
/// that lives here as pure math: a wrong answer shows up as a shot pasted
/// off-canvas, which is exactly the kind of thing a test can pin and a screen
/// cannot explain.
enum MultiSnapPlacement {
    /// Stacking axis for the next shot.
    enum Axis: String, CaseIterable {
        case below, right
        var label: String {
            switch self {
            case .below: return "Below"
            case .right: return "Right"
            }
        }
    }

    /// The gap between the two shots, in canvas pixels. Scaled to the canvas so
    /// a 2880px Retina shot does not get a hairline seam and a small crop does
    /// not get a wide band.
    static func gap(canvas: CGSize, shot: CGSize) -> CGFloat {
        let reference = max(canvas.width, canvas.height, shot.width, shot.height)
        guard reference > 0, reference.isFinite else { return 16 }
        return min(64, max(12, (reference * 0.02).rounded()))
    }

    /// Rect for the incoming shot inside the ENLARGED canvas (top-left UI
    /// pixels, the space AnnotShape uses) plus the enlarged canvas size. The
    /// canvas grows only along the stacking axis; the other axis takes the
    /// larger of the two so nothing is cut off.
    static func place(canvas: CGSize, shot: CGSize, axis: Axis,
                      gap: CGFloat) -> (rect: CGRect, canvas: CGSize) {
        let canvasW = max(0, canvas.width), canvasH = max(0, canvas.height)
        let shotW = max(1, shot.width), shotH = max(1, shot.height)
        let spacing = max(0, gap)
        switch axis {
        case .below:
            let y = canvasH > 0 ? canvasH + spacing : 0
            return (CGRect(x: 0, y: y, width: shotW, height: shotH),
                    CGSize(width: max(canvasW, shotW), height: y + shotH))
        case .right:
            let x = canvasW > 0 ? canvasW + spacing : 0
            return (CGRect(x: x, y: 0, width: shotW, height: shotH),
                    CGSize(width: x + shotW, height: max(canvasH, shotH)))
        }
    }
}

// MARK: - Pasteboard payload
//
// One image, two representations: PNG is what chat apps, browsers, and most
// editors take, TIFF is what native AppKit destinations (Pages, Keynote, Mail,
// Preview) prefer. Both are written from the same pixels so a paste never
// depends on which app is asking — the Copy button and a drag out of the canvas
// share this exact payload.

enum AnnotPasteboard {

    static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func tiffData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .tiff, properties: [:])
    }

    /// A pasteboard item carrying both, or nil when neither could be encoded
    /// (the caller reports that honestly instead of putting nothing on the
    /// pasteboard, which reads as "copy did nothing").
    static func item(for image: CGImage) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        var wrote = false
        if let png = pngData(image) {
            item.setData(png, forType: .png)
            wrote = true
        }
        if let tiff = tiffData(image) {
            item.setData(tiff, forType: .tiff)
            wrote = true
        }
        return wrote ? item : nil
    }

    /// Writes both representations onto the general pasteboard.
    @discardableResult
    static func copy(_ image: CGImage) -> Bool {
        guard let item = item(for: image) else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
