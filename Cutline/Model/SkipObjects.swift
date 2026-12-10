// Skip (owner's request, 07/12/2026, after the blade went over a shape already cut and tore the paper): during a cut, or
// after it stops, the person leaves some objects out of the rest of it, as Bambu Lab's Skip Objects does on its 3D
// printers. The job keeps which document object each path came from (a group counts as one object); the machine leaves
// the skipped paths out block by block (`Cutter.setSkippedPaths`). The window is Send/SkipObjectsWindow.swift.
import CoreGraphics
import CutlineKit
import Foundation

/// One object of a job, as Skip lists it: an object of the document, or a whole outermost group.
nonisolated struct JobObject: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    /// 1, 2, 3… in the order the machine cuts them (by the first path of each).
    let number: Int
    let name: String
}

/// What Skip needs from a job: its objects, and the object each path belongs to.
nonisolated struct JobObjects: Codable, Sendable {
    var objects: [JobObject] = []
    /// For each layer of the job, the object of each of its paths.
    var pathObjects: [[UUID]] = []
    /// Each layer's cut color (to draw it in the window).
    var colors: [CMYK] = []
}

extension CutLine {
    /// The polylines (`polylines`), with the object each one comes from: the object's outermost group, or the object.
    /// Lines on top of each other in this color are cut once (Model/OverlapCut.swift), when Settings says so.
    var polylinesByObject: [(key: UUID, name: String, lines: [[CGPoint]])] {
        let lines = objects.map { object in
            let lines = object.cutPath.cutPolylines()
            return object.style.line.defaultValue.map { dash in lines.flatMap { $0.dashed(dash.map { CGFloat($0) }) } } ?? lines
        }
        let cut = CanvasObject.cutsOverlapsOnce ? OverlapCut.removeRepeats(lines) : lines
        return zip(objects, cut).map { object, lines in (object.groups.first ?? object.id, object.name, lines) }
    }
}

extension Document {
    /// The objects of what `layersToSend(on:)` sends, path by path, in the same order.
    func jobObjects(on artboard: Artboard) -> JobObjects {
        var result = JobObjects()
        var names: [UUID: String] = [:]
        var groupSizes: [UUID: Int] = [:]
        var order: [UUID] = []
        for line in cutLines(on: artboard) where config(line.color).sends {
            var keys: [UUID] = []
            for piece in line.polylinesByObject {
                keys += Array(repeating: piece.key, count: piece.lines.count)
                if names[piece.key] == nil {
                    names[piece.key] = piece.name
                }
            }
            for key in keys where !order.contains(key) { order.append(key) }
            result.pathObjects.append(keys)
            result.colors.append(line.color)
        }
        // A group shows as "Group of 3" (its objects that cut).
        for object in objects where object.goesToCutter {
            if let group = object.groups.first { groupSizes[group, default: 0] += 1 }
        }
        result.objects = order.enumerated().map { index, key in
            let name = groupSizes[key].map { String(localized: "Group of \($0)") } ?? names[key] ?? ""
            return JobObject(id: key, number: index + 1, name: name)
        }
        return result
    }
}
