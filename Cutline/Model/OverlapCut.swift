// Lines on top of each other are cut once (owner's request, 09/12/2026): two squares sharing a side had that side cut
// twice, once for each square, which the paper doesn't need and can tear. In one cut color, a stretch that lies along a
// line already sent (within 0.05 mm, one machine step, and running the same way or the opposite way) comes out of the later
// object's paths. Different colors are left alone: each one has its own material (a kiss cut under a through cut still gets
// both). To cut twice on purpose, a color's passes still do it.
//
// Where lines only cross, nothing comes out (the "same way" test). Covered stretches shorter than `minRemoved` stay, so a line
// that just continues another isn't nicked at the joint; pieces left shorter than `minKept` go. Done on the polylines after
// the dashes (CutLine.polylinesByObject, Model/SkipObjects.swift), so sending, Skip and Simplify see the same paths.
//
// On by default; Settings › Machine turns it off (key `cutOverlapsOnce`). A drawing without overlaps sends exactly what it
// sent before.
import CoreGraphics
import Foundation

extension CanvasObject {
    static let cutOverlapsOnceKey = "cutOverlapsOnce"

    /// Whether the feature is out (`Feature.overlapCutOnce`, set by the app as it launches: the Finder's previews compile this
    /// file without the release keys, and never cut).
    static var overlapCutReleased: () -> Bool = { false }

    /// Settings › Machine › "Cut overlapping lines once" (on unless turned off).
    static var cutsOverlapsOnce: Bool {
        guard overlapCutReleased() else { return false }
        let defaults = UserDefaults.standard
        return defaults.object(forKey: cutOverlapsOnceKey) == nil || defaults.bool(forKey: cutOverlapsOnceKey)
    }
}

nonisolated enum OverlapCut {
    /// How close a line must run to one already sent to count as the same line, mm.
    static let tolerance = 0.05
    /// Sample spacing along a line, mm.
    static let step = 0.1
    /// Covered stretches shorter than this stay in the cut, mm.
    static let minRemoved = 0.3
    /// Pieces left shorter than this are dropped, mm.
    static let minKept = 0.1
    /// |sin| of the largest angle between two lines that still run "the same way" (about 6°).
    static let parallel = 0.1

    /// Each object's polylines (mm, in cut order), with the stretches already cut by an earlier polyline taken out. One entry
    /// per object, as given (an entry may end up empty).
    static func removeRepeats(_ objects: [[[CGPoint]]]) -> [[[CGPoint]]] {
        var index = SegmentIndex()
        return objects.map { lines in
            var kept: [[CGPoint]] = []
            for line in lines {
                kept += uncovered(line, index)
                // Only after the whole polyline: its own segments meet at its nodes.
                index.add(line)
            }
            return kept
        }
    }

    private struct Run {
        var start: Double
        var end: Double
        var covered: Bool
        var length: Double { end - start }
    }

    /// The parts of `line` no earlier polyline covers; the line itself, untouched, when nothing covers it.
    static func uncovered(_ line: [CGPoint], _ index: SegmentIndex) -> [[CGPoint]] {
        guard line.count >= 2, !index.isEmpty else { return [line] }
        var cumulative = [0.0]
        for i in 1..<line.count { cumulative.append(cumulative[i - 1] + distance(line[i - 1], line[i])) }
        let total = cumulative[line.count - 1]
        guard total > 0 else { return [line] }
        // Runs of covered and uncovered samples along the line.
        var runs: [Run] = []
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let length = cumulative[i] - cumulative[i - 1]
            guard length > 0 else { continue }
            let direction = CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length)
            let count = max(1, Int((length / step).rounded(.up)))
            for j in 0..<count {
                let t = (Double(j) + 0.5) / Double(count)
                let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                let covered = index.covers(p, direction)
                let start = cumulative[i - 1] + length * Double(j) / Double(count)
                let end = cumulative[i - 1] + length * Double(j + 1) / Double(count)
                if let last = runs.last, last.covered == covered { runs[runs.count - 1].end = end } else {
                    runs.append(Run(start: start, end: end, covered: covered))
                }
            }
        }
        guard runs.contains(where: \.covered) else { return [line] }
        let closed = distance(line[0], line[line.count - 1]) < 1e-6
        // A closed line goes on past its start: the last run and the first are one.
        if closed, runs.count > 1, runs[0].covered == runs[runs.count - 1].covered {
            let last = runs.removeLast()
            runs[0] = Run(start: last.start, end: runs[0].end + total, covered: last.covered)
        }
        // Short covered stretches stay; then the neighbors join again.
        for i in runs.indices where runs[i].covered && runs[i].length < minRemoved { runs[i].covered = false }
        guard runs.contains(where: \.covered) else { return [line] }
        var merged: [Run] = []
        for run in runs {
            if let last = merged.last, !last.covered, !run.covered { merged[merged.count - 1].end = max(last.end, run.end) } else {
                merged.append(run)
            }
        }
        if closed, merged.count > 1, !merged[0].covered, !merged[merged.count - 1].covered {
            let last = merged.removeLast()
            merged[0] = Run(start: last.start, end: merged[0].end + (merged[0].start < last.start ? total : 0), covered: false)
        }
        return merged.filter { !$0.covered && $0.length >= minKept }.map { piece(line, cumulative, $0.start, $0.end, closed: closed) }
    }

    /// The part of `line` between two distances along it (past the end, a closed line goes on from its start).
    private static func piece(_ line: [CGPoint], _ cumulative: [Double], _ from: Double, _ to: Double, closed: Bool) -> [CGPoint] {
        let total = cumulative[cumulative.count - 1]
        if closed, to > total + 1e-9 {
            if from >= total - 1e-9 { return piece(line, cumulative, from - total, to - total, closed: false) }
            let first = piece(line, cumulative, from, total, closed: false)
            let second = piece(line, cumulative, 0, to - total, closed: false)
            return first + second.dropFirst()
        }
        func point(at s: Double) -> CGPoint {
            let s = min(max(s, 0), total)
            var i = 1
            while i < cumulative.count - 1, cumulative[i] < s { i += 1 }
            let length = cumulative[i] - cumulative[i - 1]
            let t = length > 0 ? (s - cumulative[i - 1]) / length : 0
            return CGPoint(x: line[i - 1].x + (line[i].x - line[i - 1].x) * t, y: line[i - 1].y + (line[i].y - line[i - 1].y) * t)
        }
        var points = [point(at: from)]
        for i in cumulative.indices where cumulative[i] > from + 1e-9 && cumulative[i] < to - 1e-9 { points.append(line[i]) }
        points.append(point(at: to))
        return points
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(b.x - a.x, b.y - a.y) }

    /// The segments sent so far, on a grid of 1 mm cells.
    struct SegmentIndex {
        private var segments: [(CGPoint, CGPoint)] = []
        private var cells: [Int64: [Int32]] = [:]
        private static let cell = 1.0

        var isEmpty: Bool { segments.isEmpty }

        private static func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }

        mutating func add(_ line: [CGPoint]) {
            guard line.count >= 2 else { return }
            for i in 1..<line.count {
                let a = line[i - 1], b = line[i]
                let length = OverlapCut.distance(a, b)
                guard length > 0 else { continue }
                let number = Int32(segments.count)
                segments.append((a, b))
                // In pieces of up to a cell, so a long slanted segment doesn't fill the cells of its whole box.
                let parts = max(1, Int((length / Self.cell).rounded(.up)))
                var seen = Set<Int64>()
                for k in 0..<parts {
                    let t0 = Double(k) / Double(parts), t1 = Double(k + 1) / Double(parts)
                    let p = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                    let q = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                    let r = OverlapCut.tolerance
                    let x0 = Int(((min(p.x, q.x) - r) / Self.cell).rounded(.down)), x1 = Int(((max(p.x, q.x) + r) / Self.cell).rounded(.down))
                    let y0 = Int(((min(p.y, q.y) - r) / Self.cell).rounded(.down)), y1 = Int(((max(p.y, q.y) + r) / Self.cell).rounded(.down))
                    for x in x0...x1 {
                        for y in y0...y1 where seen.insert(Self.key(x, y)).inserted { cells[Self.key(x, y), default: []].append(number) }
                    }
                }
            }
        }

        /// A segment sent before runs through `p` (within the tolerance) the same way as `direction` (or the opposite way).
        func covers(_ p: CGPoint, _ direction: CGVector) -> Bool {
            let key = Self.key(Int((p.x / Self.cell).rounded(.down)), Int((p.y / Self.cell).rounded(.down)))
            guard let list = cells[key] else { return false }
            let r2 = OverlapCut.tolerance * OverlapCut.tolerance
            for number in list {
                let (a, b) = segments[Int(number)]
                let dx = b.x - a.x, dy = b.y - a.y
                let length2 = dx * dx + dy * dy
                let length = length2.squareRoot()
                // The same way: the angle between them is small.
                guard abs(dx * direction.dy - dy * direction.dx) <= OverlapCut.parallel * length else { continue }
                let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length2, 0), 1)
                let ex = a.x + dx * t - p.x, ey = a.y + dy * t - p.y
                if ex * ex + ey * ey <= r2 { return true }
            }
            return false
        }
    }
}
