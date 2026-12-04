// Knife and Eraser (as Illustrator's): dragging across shapes splits them along the drag, or erases a band as wide as
// the eraser. With a selection they act on the selected objects only; without one, on every visible, unlocked object the
// drag touches. Loose images are left out; an image inside a shape stays where it was in each piece. Each drag is one
// undo step. The tools only show with `Feature.knifeEraser` (ReleaseGate.swift).
import CoreGraphics
import Foundation

/// The eraser's size (the control bar's field, `[` and `]`), kept by the app.
nonisolated enum EraserSize {
    /// UserDefaults key (Portuguese, like the others on disk).
    static let key = "diametroBorracha"
    static let defaultValue = 5.0
    static let range = 0.5...100.0

    static var current: Double {
        let stored = UserDefaults.standard.object(forKey: key) as? Double ?? defaultValue
        return min(max(stored, range.lowerBound), range.upperBound)
    }

    /// `[` and `]`: steps that grow with the size, as Illustrator's (0.5 mm while small, then 1, 2 and 5 mm).
    static func stepped(_ value: Double, up: Bool) -> Double {
        let step = value < 3 || (!up && value <= 3) ? 0.5 : value < 10 || (!up && value <= 10) ? 1 : value < 30 || (!up && value <= 30) ? 2 : 5
        let next = up ? (value / step + 1e-9).rounded(.down) * step + step : (value / step - 1e-9).rounded(.up) * step - step
        return min(max(next, range.lowerBound), range.upperBound)
    }
}

nonisolated enum Blade {
    /// The knife's cut is a band this wide (mm): the two sides become separate pieces, 0.01 mm apart (far below what a
    /// blade can tell apart).
    static let knifeWidth = 0.01

    /// The drag as a line through its points (repeated points dropped).
    static func polyline(_ points: [CGPoint]) -> CGMutablePath {
        let path = CGMutablePath()
        var last: CGPoint?
        for p in points {
            if let last, hypot(p.x - last.x, p.y - last.y) < 1e-6 { continue }
            if last == nil { path.move(to: p) } else { path.addLine(to: p) }
            last = p
        }
        return path
    }

    /// The knife's band along the drag; nil when the drag is a single point.
    static func knifeBand(_ points: [CGPoint]) -> CGPath? {
        let line = polyline(points)
        guard line.boundingBoxOfPath.width + line.boundingBoxOfPath.height > 0.05 else { return nil }
        return line.copy(strokingWithWidth: knifeWidth, lineCap: .butt, lineJoin: .miter, miterLimit: 10).normalized(using: .winding)
    }

    /// The eraser's band: the drag with round ends, `diameter` wide (a click erases a circle).
    static func eraserBand(_ points: [CGPoint], diameter: Double) -> CGPath? {
        guard let first = points.first, diameter > 0 else { return nil }
        let line = polyline(points)
        if line.boundingBoxOfPath.width + line.boundingBoxOfPath.height < 1e-6 {
            return CGPath(ellipseIn: CGRect(x: first.x - diameter / 2, y: first.y - diameter / 2, width: diameter, height: diameter), transform: nil)
        }
        return line.copy(strokingWithWidth: diameter, lineCap: .round, lineJoin: .round, miterLimit: 10).normalized(using: .winding)
    }

    /// Each subpath of a path on its own.
    static func subpathsSeparated(_ path: CGPath) -> [CGPath] {
        var result: [CGPath] = []
        var current: CGMutablePath?
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                if let current, !current.isEmpty { result.append(current) }
                current = CGMutablePath()
                current?.move(to: e.points[0])
            case .addLineToPoint: current?.addLine(to: e.points[0])
            case .addQuadCurveToPoint: current?.addQuadCurve(to: e.points[1], control: e.points[0])
            case .addCurveToPoint: current?.addCurve(to: e.points[2], control1: e.points[0], control2: e.points[1])
            case .closeSubpath: current?.closeSubpath()
            @unknown default: break
            }
        }
        if let current, !current.isEmpty { result.append(current) }
        return result
    }
}

extension Document {
    /// The Knife tool: splits the shapes the drag crosses along it (closed shapes into closed pieces, open lines into
    /// separate stretches). A drag that only goes into a shape without crossing it leaves it as it was. True if anything changed.
    @discardableResult
    func knife(along points: [CGPoint]) -> Bool {
        guard let band = Blade.knifeBand(points) else { return false }
        return applyBlade(band, splitOnly: true)
    }

    /// The Eraser tool: takes a band `diameter` mm wide along the drag out of the shapes it touches; what is left apart
    /// becomes separate objects, and an object erased whole goes away. True if anything changed.
    @discardableResult
    func erase(along points: [CGPoint], diameter: Double) -> Bool {
        guard let band = Blade.eraserBand(points, diameter: diameter) else { return false }
        return applyBlade(band, splitOnly: false)
    }

    /// The objects a drag can change: the selected ones (or all, without a selection) that are visible, unlocked and not
    /// a loose image, whose box touches the band's.
    private func bladeTargets(near box: CGRect) -> [CanvasObject] {
        let pool = selection.isEmpty ? objects : objects.filter { selection.contains($0.id) }
        return pool.filter { o in
            !untouchable(o) && !(o.image != nil && o.imageFit == nil) && o.shapePath.boundingRect.intersects(box)
        }
    }

    private func applyBlade(_ band: CGPath, splitOnly: Bool) -> Bool {
        var results: [CanvasObject.ID: [CanvasObject]] = [:]
        for object in bladeTargets(near: band.boundingBoxOfPath) {
            if let pieces = Self.pieces(of: object, without: band, splitOnly: splitOnly) { results[object.id] = pieces }
        }
        guard !results.isEmpty else { return false }
        registrar()
        objects = objects.flatMap { results[$0.id] ?? [$0] }
        // The selected objects that were cut stay selected as their pieces.
        let ids = Set(objects.map(\.id))
        selection = Set(selection.flatMap { id in results[id]?.map(\.id) ?? [id] }).intersection(ids)
        return true
    }

    /// What is left of an object without the band, as objects (in its place, with its colors, layer and groups; the
    /// first piece keeps its id); nil = untouched. The parts of the object the band doesn't touch (the other letters of a
    /// text, the other shapes of a compound path) stay together in one object; each piece of a part it touches becomes an
    /// object. `splitOnly` (the knife): a part only changes when it comes apart (a cut that goes in without crossing it
    /// leaves it as it was).
    static func pieces(of object: CanvasObject, without band: CGPath, splitOnly: Bool) -> [CanvasObject]? {
        let path = object.shapePath.cgPath
        guard !path.isEmpty else { return nil }
        let rule = CGPathFillRule.evenOdd
        let open = object.absoluteNodes.allSatisfy { !$0.closed }
        // Each part of the object (a shape with its holes; a stretch of line), and what the band leaves of it.
        let partsBefore: [CGPath] = open ? Blade.subpathsSeparated(path) : path.normalized(using: .evenOdd).componentsSeparated(using: rule)
        let kept = CGMutablePath()
        var cut: [CGPath] = []
        var changed = false
        for part in partsBefore {
            let touched = open ? !part.lineIntersection(band, using: rule).isEmpty : part.intersects(band, using: rule)
            let left: [CGPath] = !touched ? [] : open
                ? Blade.subpathsSeparated(part.lineSubtracting(band, using: rule)).filter { length(of: $0) > 0.05 }
                : part.subtracting(band, using: rule).componentsSeparated(using: rule).filter {
                    let box = $0.boundingBoxOfPath
                    return box.width * box.height > 0.0001
                }
            if !touched || (splitOnly && left.count < 2) {
                kept.addPath(part)
            } else {
                cut += left
                changed = true
            }
        }
        guard changed else { return nil }
        let parts: [CGPath] = (kept.isEmpty ? [] : [kept]) + cut
        let placement = object.hasImageInside ? object.imageToPage : nil
        var first = true
        return parts.compactMap { part in
            guard let free = CanvasObject.freePath(part) else { return nil }
            var piece = object
            if !first { piece.id = UUID() }
            first = false
            piece.shape = .shapePath(free.subpaths)
            piece.polygon = nil
            piece.textPath = nil
            piece.rotation = 0   // the outline is on the page already
            piece.frame = free.frame
            // The image inside stays where it was on the page (each piece shows its part of it).
            if let placement, var fit = object.imageFit {
                fit.adopt(placement, in: free.frame.standardized)
                piece.imageFit = fit
            }
            return piece
        }
    }

    /// A rough length (mm) of an open path: its polygon through the points it is drawn with.
    private static func length(of path: CGPath) -> Double {
        var total = 0.0
        var last: CGPoint?
        path.applyWithBlock { element in
            let e = element.pointee
            let p: CGPoint? = switch e.type {
            case .moveToPoint, .addLineToPoint: e.points[0]
            case .addQuadCurveToPoint: e.points[1]
            case .addCurveToPoint: e.points[2]
            default: nil
            }
            if let p {
                if let last, e.type != .moveToPoint { total += hypot(p.x - last.x, p.y - last.y) }
                last = p
            }
        }
        return total
    }
}
