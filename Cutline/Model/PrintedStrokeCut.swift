// Cutting outside a printed stroke (owner's request, 09/12/2026). A stroke wider than 0 pt is part of the art and gets
// printed; with the cut down the middle of the path, a 10 pt stroke would be cut in half and half of it would stay on the
// sheet. So a closed shape with a printed stroke is cut along the stroke's outer edge, 0.05 mm inside it: a tiny bleed,
// so no white shows if the blade lands a hair off. Where that edge is depends on the stroke's alignment: half the width
// out of the path (centered), the whole width (outside) or the path itself (inside). The stroke's corners (sharp, round,
// bevel) shape the cut too. Open paths still cut on the line. 0 pt strokes (cut only) don't change.
//
// On by default; Settings › Machine turns it off (key `cutOutsidePrintedStrokes`), for files that expect the cut on the
// path, as Silhouette Studio cuts. Only the cut moves: the document, the print and the .studio3 keep the path.
import CoreGraphics
import Foundation

extension CanvasObject {
    static let cutOutsideStrokesKey = "cutOutsidePrintedStrokes"
    /// How far inside the stroke's outer edge the cut goes, mm (one machine step).
    static let printedStrokeInset = 0.05

    /// Whether the feature is out (`Feature.printedStrokeCut`, set by the app as it launches: the Finder's previews
    /// compile this file without the release keys, and never cut).
    static var printedStrokeCutReleased: () -> Bool = { false }

    /// Settings › Machine › "Cut outside printed strokes" (on unless turned off).
    static var cutsOutsidePrintedStrokes: Bool {
        guard printedStrokeCutReleased() else { return false }
        let defaults = UserDefaults.standard
        return defaults.object(forKey: cutOutsideStrokesKey) == nil || defaults.bool(forKey: cutOutsideStrokesKey)
    }

    /// How far out of the path the cut goes, mm: the printed stroke's outer edge less the inset (0 = on the path).
    var printedStrokeOutset: Double {
        guard strokeWidth > 0 else { return 0 }
        let width = strokeWidth * TextBox.mmPerPt
        let edge: Double = switch style.alignment {
        case .center: width / 2
        case .outside: width
        case .inside: 0
        }
        return max(0, edge - Self.printedStrokeInset)
    }

    /// The outline the blade follows (page mm): the shape's, or, with a printed stroke, the stroke's outer edge.
    var cutPath: CGPath {
        let path = shapePath.cgPath
        guard Self.cutsOutsidePrintedStrokes else { return path }
        let distance = printedStrokeOutset
        guard distance > 0, Self.allClosed(path) else { return path }
        let key = CutPathKey(object: self, distance: distance)
        if let cached = cutPathCache[id], cached.key == key { return cached.path }
        // As Offset Path does (Model/PathTools.swift): both normalized before the union, the band by the winding rule
        // (its outline loops over itself at concave corners) and the shape by even-odd (its holes). Holes shrink by the
        // same distance: the stroke inside a hole stays on the piece too.
        let band = path.copy(strokingWithWidth: 2 * distance, lineCap: .butt, lineJoin: style.join.cg,
                             miterLimit: style.miterLimit).normalized(using: .winding)
        let outer = path.normalized(using: .evenOdd).union(band)
        let result = outer.isEmpty ? path : outer
        if cutPathCache.count > 5000 { cutPathCache.removeAll() }
        cutPathCache[id] = (key, result)
        return result
    }

    /// Every subpath closed (open lines have no outside: they cut on the line).
    nonisolated static func allClosed(_ path: CGPath) -> Bool {
        var open = false, drawing = false
        path.applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint:
                if drawing { open = true }
                drawing = true
            case .closeSubpath: drawing = false
            default: break
            }
        }
        return !open && !drawing && !path.isEmpty
    }
}

/// The object as it was when its cut path was worked out (the Send window draws it on every change).
private struct CutPathKey: Equatable {
    let object: CanvasObject
    let distance: Double
}

private var cutPathCache: [UUID: (key: CutPathKey, path: CGPath)] = [:]
