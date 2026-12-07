// Simplify Paths: leaves out the points that move a cut line less than a tolerance, so less goes to the machine.
// On 07/12/2026 the job that hung the Portrait's Bluetooth adapter after 220 KB had 20,329 points in 118 paths; half
// of them sat within 0.025 mm of the line through their neighbors, closer than the machine can tell apart (it moves in
// steps of 0.05 mm, `GPGL.su`). Without them the same cut is 107 KB; at 0.05 mm it is 75 KB.
import CoreGraphics

public enum PathSimplifier {
    /// Half a machine step: what is left out falls inside the rounding the machine already does. Always on.
    public static let automatic = 0.025
    /// The choices of the Send window's Simplify Paths row, in mm.
    public static let choices = [automatic, 0.05, 0.1]

    /// Douglas–Peucker: the first and last points stay, and so does every point farther than `tolerance` (mm) from the
    /// line that would replace it. A path keeps its ends, so it stays the same path (Continue Cut and Skip count paths).
    public static func simplify(_ path: [CGPoint], tolerance: Double) -> [CGPoint] {
        guard tolerance > 0, path.count > 2 else { return path }
        var keep = [Bool](repeating: false, count: path.count)
        keep[0] = true
        keep[path.count - 1] = true
        var spans = [(0, path.count - 1)]
        while let (a, b) = spans.popLast() {
            let start = path[a], end = path[b]
            let dx = end.x - start.x, dy = end.y - start.y, length = hypot(dx, dy)
            var farthest = 0.0, index = a
            for i in (a + 1)..<b {
                let p = path[i]
                // A closed path starts and ends on the same point: the distance to it.
                let distance = length == 0 ? hypot(p.x - start.x, p.y - start.y)
                    : abs(dy * (p.x - start.x) - dx * (p.y - start.y)) / length
                if distance > farthest { farthest = distance; index = i }
            }
            if farthest > tolerance {
                keep[index] = true
                if index - a > 1 { spans.append((a, index)) }
                if b - index > 1 { spans.append((index, b)) }
            }
        }
        return path.indices.filter { keep[$0] }.map { path[$0] }
    }

    /// Every path of every layer, simplified.
    public static func simplify(_ layers: [CutLayer], tolerance: Double) -> [CutLayer] {
        guard tolerance > 0 else { return layers }
        return layers.map { layer in
            var simplified = layer
            simplified.paths = layer.paths.map { simplify($0, tolerance: tolerance) }
            return simplified
        }
    }

    /// The points the machine gets: every pass sends the paths again.
    public static func points(_ layers: [CutLayer]) -> Int {
        layers.reduce(0) { total, layer in
            total + layer.paths.reduce(0) { $0 + ($1.count >= 2 ? $1.count : 0) } * max(layer.settings.passes, 1)
        }
    }

    /// About how many bytes the paths take on the way to the machine: one `M`/`D` command per point (`GPGL.move`/`draw`,
    /// with its separator), every pass again. The setup and the status requests are left out, as in
    /// `Cutter.bytesSent`.
    public static func bytes(_ layers: [CutLayer]) -> Int {
        layers.reduce(0) { total, layer in
            let once = layer.paths.reduce(0) { sum, path in
                guard path.count >= 2 else { return sum }
                return path.reduce(sum) { $0 + 3 + digits(GPGL.su(mm: $1.y)) + digits(GPGL.su(mm: $1.x)) }
            }
            return total + once * max(layer.settings.passes, 1)
        }
    }

    /// The planned breaks a job this size takes over Bluetooth (`Cutter.bluetoothBreakBytes`).
    public static func bluetoothBreaks(bytes: Int) -> Int { max(0, (bytes - 1) / Cutter.bluetoothBreakBytes) }

    private static func digits(_ n: Int) -> Int { String(n).count }
}
