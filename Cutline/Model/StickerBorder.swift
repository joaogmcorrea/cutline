// Sticker borders in the Nest (Editor/NestMode.swift; owner's request, 09/12/2026): a sticker sheet where each sticker
// gets two cuts. The kiss cut (magenta) goes around the sticker itself and only cuts the face, so it peels; the through cut
// (cyan) goes `distance` mm further out and cuts the sheet, so each sticker comes out on a piece of backing of its own.
// The Nest packs the through cuts, `spacing` apart.
//
// Only the app compiles this file (the Finder's previews don't need it).
import CoreGraphics
import Foundation

nonisolated enum StickerBorderShape: String, CaseIterable, Identifiable, Sendable {
    /// Follows the sticker's outline, with round corners (an offset of it).
    case contour
    /// A rectangle with square corners around the sticker's box (10/12/2026, the owner: round corners were a cut for nothing).
    case rectangle

    var id: Self { self }
}

nonisolated struct StickerBorderSettings: Equatable, Sendable {
    var isOn = false
    /// From the kiss cut to the through cut, mm.
    var distance = 3.0
    var shape = StickerBorderShape.contour

    static let distanceRange = 0.5...20.0
}

extension CMYK {
    /// The kiss cut: the app's default for magenta is already "Papel adesivo — meio-corte" (Model/Cutting.swift).
    static let kissCut = CMYK(c: 0, m: 100, y: 0, k: 0)
    /// The through cut around each sticker.
    static let throughCut = CMYK(c: 100, m: 0, y: 0, k: 0)
}

enum StickerBorder {
    /// The material the through cut gets in the Send window when nothing was chosen for cyan yet.
    static let throughCutMaterial = "Papel adesivo — corte total"

    /// What the border goes around: the piece's cut lines (a traced sticker's contour, not its image's box); without any,
    /// everything that shows.
    static func core(_ objects: [CanvasObject], _ doc: Document) -> [CanvasObject] {
        let shown = objects.filter { doc.visible($0) && !$0.emptyText }
        let lines = shown.filter(\.goesToCutter)
        return lines.isEmpty ? shown : lines
    }

    /// A border left by an earlier nest (or drawn the same way): a cut-only cyan line with no fill and no image whose box
    /// holds the rest of the piece. Nesting again with the borders on replaces it, so the distance can change.
    static func oldBorders(_ piece: [CanvasObject]) -> Set<Int> {
        guard piece.count > 1 else { return [] }
        var found = Set<Int>()
        for (i, o) in piece.enumerated()
        where o.strokeColor == .throughCut && o.cutsLine && o.strokeWidth == 0 && o.fill == nil && o.image == nil {
            let box = o.shapePath.boundingRect.insetBy(dx: -0.01, dy: -0.01)
            let others = piece.enumerated().filter { $0.offset != i && !found.contains($0.offset) }
            guard !others.isEmpty, others.allSatisfy({ box.contains($0.element.shapePath.boundingRect) }) else { continue }
            found.insert(i)
        }
        return found
    }

    /// The border around `objects` (page mm), or nil when nothing comes out.
    static func make(around objects: [CanvasObject], _ settings: StickerBorderSettings, _ doc: Document) -> CanvasObject? {
        let core = core(objects, doc)
        guard let first = core.first else { return nil }
        let d = min(max(settings.distance, StickerBorderSettings.distanceRange.lowerBound), StickerBorderSettings.distanceRange.upperBound)
        var border: CanvasObject
        switch settings.shape {
        case .contour:
            guard let outline = contour(core.map { $0.shapePath.cgPath }, distance: d),
                  let free = CanvasObject.freePath(outline) else { return nil }
            border = CanvasObject(shape: .shapePath(free.subpaths), frame: free.frame, strokeColor: .throughCut)
        case .rectangle:
            // The box in the sticker's own turn (its first object's), so a turned sticker gets a turned rectangle.
            let back = CanvasObject.rotation(-first.rotation, around: first.pivot)
            let box = core.reduce(CGRect.null) { $0.union($1.shapePath.cgPath.boundingBoxOfPath.applying(back)) }
            guard !box.isNull else { return nil }
            border = CanvasObject(shape: .rectangle(radius: 0), frame: box.insetBy(dx: -d, dy: -d), strokeColor: .throughCut)
            border.rotate(by: first.rotation, around: first.pivot)
        }
        border.strokeWidth = 0
        border.fill = nil
        border.cutsLine = true
        border.layer = first.layer
        border.label = String(localized: "Sticker Border")
        return border
    }

    /// The outline `distance` mm out of the paths together, as Offset Path does (Model/PathTools.swift), keeping only the
    /// outside contours: the backing has no holes.
    static func contour(_ paths: [CGPath], distance: Double) -> CGPath? {
        guard let firstPath = paths.first else { return nil }
        var shape = firstPath.normalized(using: .evenOdd)
        for p in paths.dropFirst() { shape = shape.union(p.normalized(using: .evenOdd)) }
        // Open lines have no inside: the band around them counts too.
        let all = CGMutablePath()
        for p in paths { all.addPath(p) }
        let band = all.copy(strokingWithWidth: 2 * distance, lineCap: .round, lineJoin: .round, miterLimit: 10).normalized(using: .winding)
        let grown = shape.union(band)
        let box = grown.boundingBoxOfPath
        guard !grown.isEmpty, box.width * box.height > 0.0001 else { return nil }
        return outsideOnly(grown)
    }

    /// The subpaths that aren't inside another one.
    static func outsideOnly(_ path: CGPath) -> CGPath {
        var subpaths: [CGMutablePath] = []
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                subpaths.append(CGMutablePath())
                subpaths[subpaths.count - 1].move(to: e.points[0])
            case .addLineToPoint: subpaths.last?.addLine(to: e.points[0])
            case .addQuadCurveToPoint: subpaths.last?.addQuadCurve(to: e.points[1], control: e.points[0])
            case .addCurveToPoint: subpaths.last?.addCurve(to: e.points[2], control1: e.points[0], control2: e.points[1])
            case .closeSubpath: subpaths.last?.closeSubpath()
            @unknown default: break
            }
        }
        guard subpaths.count > 1 else { return path }
        let result = CGMutablePath()
        for (i, sub) in subpaths.enumerated() {
            let box = sub.boundingBoxOfPath
            let probe = startPoint(sub)
            let inside = subpaths.enumerated().contains { j, other in
                j != i && other.boundingBoxOfPath.contains(box) && other.contains(probe, using: .evenOdd)
            }
            if !inside { result.addPath(sub) }
        }
        return result
    }

    private static func startPoint(_ path: CGPath) -> CGPoint {
        var point = CGPoint.zero
        var found = false
        path.applyWithBlock { element in
            guard !found else { return }
            point = element.pointee.points[0]
            found = true
        }
        return point
    }
}
