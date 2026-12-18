// The Nest's search (`Feature.nestSearch`; owner's request, 15/12/2026: eleven stickers fitted by hand where the Nest
// fitted ten). The nest of Model/Nesting.swift places a piece at a time and, among its turns, takes the one whose bottom
// edge ends highest: it never picks a taller turn, even when that fits more pieces on the sheet. Here whole sheets are
// laid out and compared instead.
//
// For that a whole sheet has to cost almost nothing. The pieces and the sheet are the same pictures as the nest's
// (`Nester.picture`, `NestBoard`), kept as rows of bits. For each piece at each turn there is a map of where its corner
// can't go on the empty sheet, and for each pair of pieces a map of where the second can't go once the first is placed
// (made the first time the pair meets, and kept). Placing a piece is then an OR of a few rows, and the next free place is
// the first zero bit. Under the nest's own rule this gives the very same sheet as the nest, many times faster.
//
// The search starts from that sheet, so it is never worse: every piece at one turn, and at a turn and its opposite in
// turns; then, piece by piece, each turn it could take with the rest of the sheet finished by the nest's rule, keeping
// the best whole sheet (the pilot; a Fill runs it once more led by the height, which sometimes fits another piece); then
// changes drawn by lot to the list of turns (and, with a fixed list of pieces, to their order). What comes back is
// always the best sheet by the criteria in `better`. Same pieces, same result on any Mac: the work is counted, not
// timed, the lots come from a fixed seed, and it all runs on one thread.
//
// Everything here is plain geometry and runs off the main thread.
import CoreGraphics
import Foundation

// MARK: - Rows of bits

/// Rows of bits, 64 to a word: a picture the search combines a word at a time.
nonisolated struct NestBits: Sendable {
    let width: Int
    let height: Int
    /// Words in a row.
    let span: Int
    var words: [UInt64]

    init(width: Int, height: Int, filled: Bool = false) {
        self.width = width
        self.height = height
        span = (width + 63) / 64
        words = [UInt64](repeating: filled ? ~0 : 0, count: span * height)
    }

    @inline(__always) private func ends(_ lo: Int, _ hi: Int) -> (Int, Int, UInt64, UInt64) {
        let w0 = lo >> 6, w1 = (hi - 1) >> 6
        return (w0, w1, ~UInt64(0) << UInt64(lo & 63), ~UInt64(0) >> UInt64(63 - ((hi - 1) & 63)))
    }

    /// Sets the bits [lo, hi) of row y.
    mutating func set(_ y: Int, _ lo: Int, _ hi: Int) {
        guard hi > lo else { return }
        let base = y * span
        let (w0, w1, m0, m1) = ends(lo, hi)
        if w0 == w1 { words[base + w0] |= m0 & m1; return }
        words[base + w0] |= m0
        if w1 > w0 + 1 { for w in (w0 + 1)..<w1 { words[base + w] = ~0 } }
        words[base + w1] |= m1
    }

    /// Clears the bits [lo, hi) of row y.
    mutating func clear(_ y: Int, _ lo: Int, _ hi: Int) {
        guard hi > lo else { return }
        let base = y * span
        let (w0, w1, m0, m1) = ends(lo, hi)
        if w0 == w1 { words[base + w0] &= ~(m0 & m1); return }
        words[base + w0] &= ~m0
        if w1 > w0 + 1 { for w in (w0 + 1)..<w1 { words[base + w] = 0 } }
        words[base + w1] &= ~m1
    }

    /// dst[x] |= src[x + shift], on rows of `dn` and `sn` words.
    @inline(__always) static func orDown(_ dst: UnsafeMutablePointer<UInt64>, _ dn: Int, _ src: UnsafePointer<UInt64>, _ sn: Int,
                                         _ shift: Int) {
        let ws = shift >> 6, bs = UInt64(shift & 63)
        var i = 0
        while i < dn {
            let j = i + ws
            if j >= sn { break }
            var v = src[j] >> bs
            if bs != 0 && j + 1 < sn { v |= src[j + 1] << (64 - bs) }
            dst[i] |= v
            i += 1
        }
    }

    /// dst[x + shift] |= src[x], on rows of `dn` and `sn` words.
    @inline(__always) static func orUp(_ dst: UnsafeMutablePointer<UInt64>, _ dn: Int, _ src: UnsafePointer<UInt64>, _ sn: Int,
                                       _ shift: Int) {
        let ws = shift >> 6, bs = UInt64(shift & 63)
        var j = 0
        while j < sn {
            let i = j + ws
            if i >= dn { break }
            dst[i] |= src[j] << bs
            if bs != 0 && i + 1 < dn { dst[i + 1] |= src[j] >> (64 - bs) }
            j += 1
        }
    }

    /// The picture turned half a turn: bit (x, y) goes to (width − 1 − x, height − 1 − y).
    func turnedHalf() -> NestBits {
        var out = NestBits(width: width, height: height)
        let slack = span * 64 - width
        for y in 0..<height {
            let from = y * span, to = (height - 1 - y) * span
            // The row's words backwards, each with its bits backwards: the row reversed, `slack` bits too high.
            var carry: UInt64 = 0
            for i in stride(from: span - 1, through: 0, by: -1) {
                let v = Self.reversed(words[from + span - 1 - i])
                out.words[to + i] = slack == 0 ? v : (v >> UInt64(slack)) | carry
                carry = slack == 0 ? 0 : v << UInt64(64 - slack)
            }
        }
        return out
    }

    @inline(__always) private static func reversed(_ value: UInt64) -> UInt64 {
        var v = value.byteSwapped
        v = ((v >> 4) & 0x0F0F_0F0F_0F0F_0F0F) | ((v & 0x0F0F_0F0F_0F0F_0F0F) << 4)
        v = ((v >> 2) & 0x3333_3333_3333_3333) | ((v & 0x3333_3333_3333_3333) << 2)
        v = ((v >> 1) & 0x5555_5555_5555_5555) | ((v & 0x5555_5555_5555_5555) << 1)
        return v
    }
}

// MARK: - What comes back

nonisolated enum NestSearch {
    /// How much a search may work, in map words: one for each 64-bit word of the bit maps it writes, scans or copies, plus
    /// a fixed charge for each map laid on a sheet and each place asked for (what those cost besides their words).
    /// Counting the work (not the time) gives the same result on a slow Mac and on a fast one. Sized on an M4 Pro
    /// (15/12/2026), where a map word takes about half a nanosecond: the pilots stop at twice `budget`, and the changes
    /// by lot work `budget` more after them. One design ends its pilots at once, so it takes about 0.25 s; many designs
    /// may take three times that.
    static let budget = 500_000_000
    /// The most memory the maps may take, bytes: past it the search stops with the best it has (many different designs
    /// make a map for every pair of them at every pair of turns).
    static let mapBudget = 32 << 20
    /// The lots are always drawn from this.
    static let seed: UInt64 = 0x00C0_FFEE_2026_1215

    /// How a sheet scores, for the comparisons (and for the lab): what the first sheet holds.
    struct Score: Sendable, Equatable {
        /// Pieces on the sheet.
        var pieces = 0
        /// Fill: copies added of each design, in the caller's order.
        var added: [Int] = []
        /// Cells the pieces themselves take.
        var cells = 0
        /// The first row below every piece.
        var bottom = 0
        /// Pieces at a turn that isn't a multiple of 90°.
        var diagonals = 0
    }

    /// Why a search ended.
    enum End: String, Sendable {
        /// Only the nest's rule was asked for.
        case rule
        /// Every piece has one picture whatever the turn (and, with a fixed list, they are all the same piece).
        case nothingToChoose
        /// The work budget ran out (the usual end).
        case budget
        /// The maps reached their memory budget.
        case maps
    }

    struct Stats: Sendable {
        /// Whole sheets laid out.
        var sheets = 0
        /// The work done, in map words (`budget`).
        var work = 0
        var maps = 0
        var mapBytes = 0
        var end = End.rule
        /// The nest's rule, and the best sheet after each step ("turns", "pilot", "changes"), with the work so far.
        var steps: [(name: String, score: Score, work: Int)] = []
    }

    struct Outcome: Sendable {
        var result: NestResult
        /// Fill: copies added of each design. The result's items are numbered design by design: the pieces asked for,
        /// then the copies.
        var added: [Int] = []
        /// The result beats the nest's rule (otherwise it is the rule's own result).
        var better = false
        var stats = Stats()
    }

    /// False when a search would have nothing to choose, known before any picture is made: one turn only, in a Fill or
    /// with pieces of one shape. (Pieces that look the same at every turn are only known later: `End.nothingToChoose`.)
    static func hasChoices(_ items: [NestItem], fill: Bool, settings: NestSettings) -> Bool {
        settings.turn.angles.count > 1 || (!fill && Set(items.map(\.shape)).count > 1)
    }

    /// A fixed list of pieces: as `Nester.nest`, with the first sheet searched. What doesn't fit on it goes to the other
    /// sheets by the nest's rule, and the search's sheet is kept only when the whole isn't worse (no more sheets, no more
    /// pieces left without one). With `budget` 0, the nest's rule alone. Nil when cancelled.
    static func nest(shapes: [NestShape], items: [NestItem], first: NestSheet, extra: NestSheet?, settings: NestSettings,
                     budget: Int = NestSearch.budget) -> Outcome? {
        let engine = NestLayout(shapes: shapes, settings: settings, first: first, extra: extra, budget: budget)
        return engine.nest(items)
    }

    /// "Fill the artboard": the pieces asked for (`pieces`, design by design), then copies of each design in turns, the
    /// biggest first, while they fit (`Nester.fill`'s way); the search only picks the turns. `designs` is the shape a copy
    /// has; `spare`, the pieces of each design already in the document beyond the ones asked for, which the first copies
    /// are. The copies counted and the layout come from the same sheet. When the pieces asked for don't all fit by the
    /// nest's rule (today: no copies), the search first looks for a sheet that holds them all, and fills on from it.
    /// With `budget` 0, what the nest does today: the copies counted by `Nester.fill`, less the ones `Nester.nest` then
    /// leaves out. Nil when cancelled.
    static func fill(shapes: [NestShape], pieces: [[NestItem]], spare: [[NestItem]], designs: [Int], first: NestSheet,
                     extra: NestSheet?, settings: NestSettings, limit: Int = 500, budget: Int = NestSearch.budget) -> Outcome? {
        let engine = NestLayout(shapes: shapes, settings: settings, first: first, extra: extra, budget: budget)
        return engine.fill(pieces: pieces, spare: spare, designs: designs, limit: limit)
    }
}

// MARK: - The lots

/// SplitMix64: the same numbers from the same seed, on any Mac and any system.
nonisolated private struct Lots {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A number from 0 to n − 1.
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

// MARK: - The layout engine

/// A piece placed: its candidate (shape × turns + turn) and the cell of its picture's corner.
nonisolated private struct Placed {
    var candidate: Int
    var x: Int
    var y: Int
}

/// A picture with what the maps need of it.
nonisolated private struct Outline {
    let mask: NestMask
    var runs: Int { mask.runs.count / 3 }
    /// Level k: each cell OR'ed with the 2^k − 1 cells to its left (so a run of another picture checks in two reads).
    var spread: [NestBits] = []
}

/// A picture's cells, to find the candidates that draw the very same one.
nonisolated private struct Picture: Hashable {
    let width: Int
    let height: Int
    let runs: [Int32]
}

/// A sheet being laid out.
nonisolated private struct Sheet {
    /// 0 the first sheet, 1 the extra ones.
    let board: Int
    /// For each candidate, the cells its corner can't take (nil until it is asked for; kept by `mapsOf` the candidate).
    var free: [NestBits?]
    /// How many of the placed pieces are already in the candidate's map.
    var applied: [Int]
    /// The first word of the map that may still have a free cell (it only moves forward).
    var cursor: [Int]
    /// Shapes that no longer fit at any turn.
    var gone: [Bool]
    var placed: [Placed] = []
    var bottom = 0
    var diagonals = 0
    var cells = 0
}

/// What a sheet is asked to hold.
nonisolated private struct Plan {
    /// The shape of each piece of the list, in placing order.
    var order: [Int]
    /// Fill: every piece of the list must fit, then the copies come in rounds.
    var fill = false
    /// Fill: the designs in the order they take turns.
    var rounds: [Int] = []
    /// Fill: the shape of each design's n-th copy (`first`, then `shape` for ever).
    var copies: [(first: [Int], shape: Int)] = []
    var limit = 0

    func copyShape(_ design: Int, _ n: Int) -> Int {
        n < copies[design].first.count ? copies[design].first[n] : copies[design].shape
    }
}

/// A plan on its way down a sheet.
nonisolated private struct Run {
    var sheet: Sheet
    /// The next place of the list.
    var next = 0
    /// For each place of the list already tried: placed or left out.
    var fit: [Bool] = []
    /// Fill: the round being run, and where it is.
    var round: [Int] = []
    var at = 0
    var active: [Int] = []
    var added: [Int] = []
    var total = 0
    /// Fill: for each placed piece, its place in the list, or −1 − design for a copy.
    var source: [Int] = []
    /// Fill: a piece of the list didn't fit.
    var failed = false
}

nonisolated private final class NestLayout {
    let shapes: [NestShape]
    let settings: NestSettings
    let sheets: [NestSheet]
    /// What doesn't fit on the first sheet goes to copies of the second one.
    let hasExtra: Bool
    let angles: [Double]
    let turns: Int
    let budget: Int
    /// The pilots stop when the work reaches this.
    let pilotLimit: Int
    /// What laying a map on a sheet and asking for a place cost besides their words, in map words (measured).
    private static let laidCharge = 100
    private static let askCharge = 80
    /// Bytes of maps allowed (the nest's rule alone, for the lab, has no limit).
    private var mapLimit: Int

    /// The candidates: shape × turns + turn. A turn that draws the same picture as an earlier one of its shape stands for
    /// it (`same`), so it is tried once.
    private var outlines: [Outline?]
    private var same: [Int]
    private var wide: [Int]
    private var tall: [Int]
    /// Each shape's turns that draw different pictures, as candidates (empty until `prepare`).
    private var distinct: [[Int]]
    /// The candidate whose maps a candidate uses: the first one, of any shape, with the very same picture. Pieces already
    /// on the page at several turns are shapes of their own, and their turns draw the same few pictures: without this
    /// every one of them had maps of its own, and three designs at four turns filled the 32 MB.
    private var mapsOf: [Int]
    private var pictures: [Picture: Int] = [:]
    private var prepared: [Bool]
    private var ownCells: [Int]
    private let diagonal: [Bool]

    /// The sheets' pictures (made when first laid on), and for each candidate where its corner can't go on the empty sheet.
    private var boards: [NestBoard?] = [nil, nil]
    private var boardOutline: [Outline?] = [nil, nil]
    private var size: [(width: Int, height: Int, span: Int)] = [(0, 0, 0), (0, 0, 0)]
    private var blocked: [[NestBits?]]
    private var tooBig: [[Bool]]
    /// Where the second candidate can't go once the first is placed, by `first × count + second`.
    private var pairs: [Int: NestBits] = [:]

    private var stats = NestSearch.Stats()
    private var work = 0
    private var mapsFull = false
    private var cancelled = false

    init(shapes: [NestShape], settings: NestSettings, first: NestSheet, extra: NestSheet?, budget: Int) {
        self.shapes = shapes
        self.settings = settings
        sheets = [first, extra ?? first]
        hasExtra = extra != nil
        angles = settings.turn.angles
        turns = angles.count
        self.budget = budget
        pilotLimit = 2 * budget
        mapLimit = budget > 0 ? NestSearch.mapBudget : Int.max
        let count = shapes.count * angles.count
        outlines = Array(repeating: nil, count: count)
        same = Array(0..<count)
        mapsOf = Array(0..<count)
        wide = Array(repeating: 0, count: count)
        tall = Array(repeating: 0, count: count)
        distinct = Array(repeating: [], count: shapes.count)
        prepared = Array(repeating: false, count: shapes.count)
        ownCells = Array(repeating: 0, count: shapes.count)
        diagonal = angles.map { $0.truncatingRemainder(dividingBy: 90) != 0 }
        blocked = [Array(repeating: nil, count: count), Array(repeating: nil, count: count)]
        tooBig = [Array(repeating: false, count: count), Array(repeating: false, count: count)]
    }

    // MARK: Pictures and maps

    /// The pictures of a shape at every turn; the ones that come out the same count as one.
    private func prepare(_ shape: Int) {
        guard !prepared[shape] else { return }
        prepared[shape] = true
        ownCells[shape] = Nester.ownCells(shapes[shape])
        for t in 0..<turns {
            let c = shape * turns + t
            let mask = Nester.picture(shapes[shape], angle: angles[t], settings: settings)
            if let twin = distinct[shape].first(where: { other in
                let m = outlines[other]!.mask
                return m.width == mask.width && m.height == mask.height && m.runs == mask.runs
            }) {
                same[c] = twin
            } else {
                outlines[c] = Outline(mask: mask)
                distinct[shape].append(c)
                let picture = Picture(width: mask.width, height: mask.height, runs: mask.runs)
                if let first = pictures[picture] { mapsOf[c] = first } else { pictures[picture] = c }
            }
            wide[c] = mask.width
            tall[c] = mask.height
        }
    }

    /// The sheet's picture, made the first time it is laid on.
    private func board(_ index: Int) -> NestBoard {
        if let b = boards[index] { return b }
        let b = NestBoard(sheets[index], settings: settings)
        boards[index] = b
        size[index] = (b.width, b.height, (b.width + 63) / 64)
        // The taken cells as a picture, like a piece's.
        var runs: [Int32] = []
        let cells = b.cells, w = b.width
        for y in 0..<b.height {
            var x = 0
            while x < w {
                if cells[y * w + x] != 0 {
                    let start = x
                    while x < w, cells[y * w + x] != 0 { x += 1 }
                    runs.append(contentsOf: [Int32(y), Int32(start), Int32(x)])
                } else {
                    x += 1
                }
            }
        }
        boardOutline[index] = Outline(mask: NestMask(width: w, height: b.height, runs: runs, origin: .zero, angle: 0))
        return b
    }

    /// The picture as bits, each cell with the 2^level − 1 to its left; every level is as much wider.
    private static func spread(_ outline: inout Outline, upTo level: Int) {
        let m = outline.mask
        if outline.spread.isEmpty {
            var bits = NestBits(width: m.width, height: m.height)
            var k = 0
            while k < m.runs.count {
                bits.set(Int(m.runs[k]), Int(m.runs[k + 1]), Int(m.runs[k + 2]))
                k += 3
            }
            outline.spread.append(bits)
        }
        while outline.spread.count <= level {
            let prev = outline.spread[outline.spread.count - 1]
            let reach = 1 << (outline.spread.count - 1)
            var next = NestBits(width: prev.width + reach, height: prev.height)
            let span = next.span
            next.words.withUnsafeMutableBufferPointer { dst in
                prev.words.withUnsafeBufferPointer { src in
                    for y in 0..<prev.height {
                        let d = dst.baseAddress! + y * span, s = src.baseAddress! + y * prev.span
                        NestBits.orUp(d, span, s, prev.span, 0)
                        NestBits.orUp(d, span, s, prev.span, reach)
                    }
                }
            }
            outline.spread.append(next)
        }
    }

    /// Where `moving`'s corner can't be, from `still`'s corner, without the two overlapping: bit
    /// (dx + moving.width − 1, dy + moving.height − 1). Each run of `moving` reads `still`'s rows spread as long as the
    /// run is (two reads of the level below its length), so a row with many runs costs no more than its runs.
    private static func collide(still: inout Outline, moving: Outline, work: inout Int) -> NestBits {
        let a = still.mask, b = moving.mask
        var out = NestBits(width: a.width + b.width - 1, height: a.height + b.height - 1)
        var longest = 1
        var k = 0
        while k < b.runs.count {
            longest = max(longest, Int(b.runs[k + 2] - b.runs[k + 1]))
            k += 3
        }
        var top = 0
        while (2 << top) <= longest { top += 1 }
        spread(&still, upTo: top)
        let tables = still.spread
        let span = out.span
        var done = 0
        out.words.withUnsafeMutableBufferPointer { dst in
            var k = 0
            while k < b.runs.count {
                let row = Int(b.runs[k]), end = Int(b.runs[k + 2]), length = end - Int(b.runs[k + 1])
                var level = 0
                while (2 << level) <= length { level += 1 }
                let rest = length - (1 << level), shift = b.width - end
                let table = tables[level]
                table.words.withUnsafeBufferPointer { src in
                    for y in 0..<a.height {
                        let d = dst.baseAddress! + (y - row + b.height - 1) * span, s = src.baseAddress! + y * table.span
                        NestBits.orUp(d, span, s, table.span, shift)
                        if rest > 0 { NestBits.orUp(d, span, s, table.span, shift + rest) }
                    }
                }
                done += 2 * a.height * table.span
                k += 3
            }
        }
        work += done + out.words.count
        return out
    }

    /// `collide`, reading whichever of the two pictures makes it cheaper (a piece of text has thousands of runs).
    private static func noFit(still: inout Outline, moving: inout Outline, work: inout Int) -> NestBits {
        let direct = moving.runs * still.mask.height * (still.mask.width / 64 + 2)
        let turned = still.runs * moving.mask.height * (moving.mask.width / 64 + 2)
        if direct <= turned { return collide(still: &still, moving: moving, work: &work) }
        // The same map seen from the other piece is this one turned half a turn.
        return collide(still: &moving, moving: still, work: &work).turnedHalf()
    }

    private func room(for bytes: Int) -> Bool {
        if stats.mapBytes + bytes > mapLimit { mapsFull = true }
        return !mapsFull
    }

    /// The map of a pair of candidates; nil when the maps are full.
    private func pair(_ placed: Int, _ candidate: Int) -> NestBits? {
        let placed = mapsOf[placed], candidate = mapsOf[candidate]
        let key = placed * outlines.count + candidate
        if let m = pairs[key] { return m }
        let bytes = ((wide[placed] + wide[candidate] + 62) / 64) * (tall[placed] + tall[candidate] - 1) * 8
        guard room(for: bytes) else { return nil }
        var still = outlines[placed]!
        let m: NestBits
        if placed == candidate {
            m = Self.collide(still: &still, moving: still, work: &work)
        } else {
            var moving = outlines[candidate]!
            m = Self.noFit(still: &still, moving: &moving, work: &work)
            outlines[candidate] = moving
        }
        outlines[placed] = still
        pairs[key] = m
        stats.maps += 1
        stats.mapBytes += m.words.count * 8
        return m
    }

    /// Where the candidate's corner can't go on the empty sheet; nil when it fits nowhere or the maps are full.
    private func emptySheet(_ index: Int, _ candidate: Int) -> NestBits? {
        let candidate = mapsOf[candidate]
        if let b = blocked[index][candidate] { return b }
        if tooBig[index][candidate] { return nil }
        let (width, height, span) = size[index]
        let w = wide[candidate], h = tall[candidate]
        guard w <= width, h <= height else {
            tooBig[index][candidate] = true
            return nil
        }
        guard room(for: span * height * 8) else { return nil }
        var sheet = boardOutline[index]!, piece = outlines[candidate]!
        let hits = Self.noFit(still: &sheet, moving: &piece, work: &work)
        boardOutline[index] = sheet
        outlines[candidate] = piece
        var map = NestBits(width: width, height: height, filled: true)
        map.words.withUnsafeMutableBufferPointer { dst in
            hits.words.withUnsafeBufferPointer { src in
                for y in 0...(height - h) {
                    let d = dst.baseAddress! + y * span
                    for i in 0..<span { d[i] = 0 }
                    NestBits.orDown(d, span, src.baseAddress! + (y + h - 1) * hits.span, hits.span, w - 1)
                }
            }
        }
        // Past the last place where the picture is whole on the sheet, and in the words' unused bits: taken.
        for y in 0...(height - h) { map.set(y, width - w + 1, span * 64) }
        blocked[index][candidate] = map
        stats.mapBytes += map.words.count * 8
        work += map.words.count
        return map
    }

    // MARK: Placing

    private func empty(_ boardIndex: Int) -> Sheet {
        _ = board(boardIndex)
        let n = outlines.count
        return Sheet(board: boardIndex, free: Array(repeating: nil, count: n), applied: Array(repeating: 0, count: n),
                     cursor: Array(repeating: 0, count: n), gone: Array(repeating: false, count: shapes.count))
    }

    /// The first free place for a candidate, rows first: the highest, then the leftmost (the nest's place for one turn).
    private func firstFree(_ s: inout Sheet, _ c: Int) -> (x: Int, y: Int)? {
        // The map, what is applied to it and its cursor belong to the picture, whichever candidates draw it.
        let c = mapsOf[c]
        let (_, height, span) = size[s.board]
        let total = span * height
        var i = s.cursor[c]
        if i >= total { return nil }
        work += Self.askCharge
        if s.free[c] == nil {
            guard let map = emptySheet(s.board, c) else {
                if !mapsFull { s.cursor[c] = total }
                return nil
            }
            s.free[c] = map
        }
        if s.applied[c] < s.placed.count {
            // Rows above the cursor are full already.
            let firstRow = i / span
            let w = wide[c], h = tall[c]
            for k in s.applied[c]..<s.placed.count {
                let p = s.placed[k]
                guard let map = pair(p.candidate, c) else { return nil }
                let ox = p.x - (w - 1), oy = p.y - (h - 1)
                let v0 = max(0, firstRow - oy), v1 = min(map.height, height - oy)
                guard v1 > v0 else { continue }
                let from = map.span
                work += (v1 - v0) * from + Self.laidCharge
                s.free[c]!.words.withUnsafeMutableBufferPointer { dst in
                    map.words.withUnsafeBufferPointer { src in
                        for v in v0..<v1 {
                            let d = dst.baseAddress! + (oy + v) * span, sp = src.baseAddress! + v * from
                            if ox >= 0 { NestBits.orUp(d, span, sp, from, ox) } else { NestBits.orDown(d, span, sp, from, -ox) }
                        }
                    }
                }
            }
            s.applied[c] = s.placed.count
        }
        let start = i
        let bit: Int = s.free[c]!.words.withUnsafeBufferPointer { w in
            while i < total, w[i] == ~0 { i += 1 }
            return i < total ? (~w[i]).trailingZeroBitCount : -1
        }
        work += i - start + 1
        s.cursor[c] = i
        guard bit >= 0 else { return nil }
        return ((i % span) * 64 + bit, i / span)
    }

    private func place(_ s: inout Sheet, _ c: Int, _ x: Int, _ y: Int) {
        s.placed.append(Placed(candidate: c, x: x, y: y))
        s.bottom = max(s.bottom, y + tall[c])
        if diagonal[c % turns] { s.diagonals += 1 }
        s.cells += ownCells[c / turns]
    }

    /// The nest's rule for a shape: among its turns, the highest bottom edge, then the leftmost.
    private func ruleSpot(_ s: inout Sheet, _ shape: Int) -> Placed? {
        if s.gone[shape] { return nil }
        var best: Placed?
        var bestScore = Int.max
        let row = size[s.board].width + 1
        for c in distinct[shape] {
            guard let p = firstFree(&s, c) else { continue }
            let score = (p.y + tall[c]) * row + p.x
            if score < bestScore {
                bestScore = score
                best = Placed(candidate: c, x: p.x, y: p.y)
            }
        }
        if best == nil, !mapsFull { s.gone[shape] = true }
        return best
    }

    /// One piece of `shape`: at `turn` when it fits there (−1: the nest's rule), else by the nest's rule.
    private func step(_ s: inout Sheet, _ shape: Int, _ turn: Int) -> Bool {
        if turn >= 0, !s.gone[shape] {
            let c = same[shape * turns + turn]
            if let p = firstFree(&s, c) {
                place(&s, c, p.x, p.y)
                return true
            }
        }
        if let b = ruleSpot(&s, shape) {
            place(&s, b.candidate, b.x, b.y)
            return true
        }
        return false
    }

    /// Brings every map already asked for up to the placed pieces (before the sheet is copied for each turn to try, so
    /// the copies don't each do it).
    private func catchUp(_ s: inout Sheet) {
        for c in s.free.indices where s.free[c] != nil && s.applied[c] < s.placed.count { _ = firstFree(&s, c) }
    }

    /// Map words a copy of the sheet may have to copy before writing on them.
    private func copyCost(_ s: Sheet) -> Int {
        let (_, height, span) = size[s.board]
        return s.free.reduce(0) { $0 + ($1 == nil ? 0 : span * height) }
    }

    // MARK: A plan down a sheet

    private func start(_ plan: Plan) -> Run {
        var run = Run(sheet: empty(0))
        if plan.fill {
            run.active = plan.rounds
            run.added = Array(repeating: 0, count: plan.copies.count)
        }
        return run
    }

    /// The shape of the piece that comes next; nil when the sheet is done.
    private func upcoming(_ run: inout Run, _ plan: Plan) -> Int? {
        if run.failed { return nil }
        if run.next < plan.order.count { return plan.order[run.next] }
        guard plan.fill else { return nil }
        if run.at >= run.round.count {
            // As `Nester.fill`: a round is the designs still fitting when it starts, and the limit is read between rounds.
            guard !run.active.isEmpty, run.total < plan.limit else { return nil }
            run.round = run.active
            run.at = 0
        }
        let design = run.round[run.at]
        return plan.copyShape(design, run.added[design])
    }

    /// What happened to the piece `upcoming` gave.
    private func advance(_ run: inout Run, _ plan: Plan, placed: Bool) {
        if run.next < plan.order.count {
            run.fit.append(placed)
            if placed { run.source.append(run.next) } else if plan.fill { run.failed = true }
            run.next += 1
        } else {
            let design = run.round[run.at]
            if placed {
                run.added[design] += 1
                run.total += 1
                run.source.append(-1 - design)
            } else {
                run.active.removeAll { $0 == design }
            }
            run.at += 1
        }
    }

    /// The turn `genome` asks of the upcoming piece: by its place in the list, or in a Fill by how many are placed.
    private func wanted(_ run: Run, _ plan: Plan, _ genome: [Int]) -> Int {
        let k = plan.fill ? run.sheet.placed.count : run.next
        return k < genome.count ? genome[k] : -1
    }

    /// The rest of the sheet: each piece at its turn in `genome` when it fits there, else (and past its end) by the
    /// nest's rule. This is one whole sheet: the task's cancellation is read here.
    private func finish(_ run: inout Run, _ plan: Plan, _ genome: [Int] = []) {
        stats.sheets += 1
        if Task.isCancelled { cancelled = true }
        while !stopped, let shape = upcoming(&run, plan) {
            advance(&run, plan, placed: step(&run.sheet, shape, wanted(run, plan, genome)))
        }
    }

    private func layOut(_ plan: Plan, _ genome: [Int] = []) -> Run {
        var run = start(plan)
        finish(&run, plan, genome)
        return run
    }

    /// Cancelled, or the maps are full: the sheet being laid out is not to be used.
    private var stopped: Bool { cancelled || mapsFull }

    private func score(_ run: Run) -> NestSearch.Score {
        NestSearch.Score(pieces: run.sheet.placed.count, added: run.added, cells: run.sheet.cells, bottom: run.sheet.bottom,
                         diagonals: run.sheet.diagonals)
    }

    /// Fill: more whole rounds (the copies of each design, from the fewest up), then more area covered, then fewer pieces
    /// at a diagonal turn, then the sheet that ends higher. A fixed list: more pieces on the sheet, then more area, then
    /// less height, then fewer diagonals.
    /// `heightFirst` (a Fill): the height before the diagonals, which is how a search finds its way to one more piece
    /// (a lower sheet has room for it); what the search gives back is always chosen without it.
    private static func better(_ a: NestSearch.Score, _ b: NestSearch.Score, fill: Bool, heightFirst: Bool = false) -> Bool {
        if fill {
            let x = a.added.sorted(), y = b.added.sorted()
            if x != y { return y.lexicographicallyPrecedes(x) }
            if a.cells != b.cells { return a.cells > b.cells }
            if heightFirst, a.bottom != b.bottom { return a.bottom < b.bottom }
            if a.diagonals != b.diagonals { return a.diagonals < b.diagonals }
            return a.bottom < b.bottom
        }
        if a.pieces != b.pieces { return a.pieces > b.pieces }
        if a.cells != b.cells { return a.cells > b.cells }
        if a.bottom != b.bottom { return a.bottom < b.bottom }
        return a.diagonals < b.diagonals
    }

    private func better(_ a: Run, _ b: Run, _ plan: Plan, heightFirst: Bool = false) -> Bool {
        if a.failed != b.failed { return b.failed }
        return Self.better(score(a), score(b), fill: plan.fill, heightFirst: heightFirst)
    }

    // MARK: The search

    /// The pilot: piece by piece, every turn that fits is tried with the rest of the sheet finished by the nest's rule,
    /// and the piece takes the turn of the best whole sheet seen so far. `rule` is the nest's own sheet.
    private func pilot(_ plan: Plan, rule: Run, heightFirst: Bool = false, until: ((Run) -> Bool)? = nil) -> Run {
        var run = start(plan)
        var best = rule
        while !stopped, work < pilotLimit, let shape = upcoming(&run, plan) {
            catchUp(&run.sheet)
            var top: Run?
            var choice: Placed?
            for c in distinct[shape] {
                guard let p = firstFree(&run.sheet, c) else { continue }
                var child = run
                work += copyCost(run.sheet)
                place(&child.sheet, c, p.x, p.y)
                advance(&child, plan, placed: true)
                finish(&child, plan)
                if stopped { return best }
                if top == nil || better(child, top!, plan, heightFirst: heightFirst) {
                    top = child
                    choice = Placed(candidate: c, x: p.x, y: p.y)
                }
            }
            if stopped { return best }
            guard let top, let choice else {
                advance(&run, plan, placed: false)
                continue
            }
            if better(best, top, plan, heightFirst: heightFirst) {
                // The best sheet so far goes another way from here: follow it (it starts with the same pieces).
                let p = best.sheet.placed[run.sheet.placed.count]
                place(&run.sheet, p.candidate, p.x, p.y)
            } else {
                best = top
                if let until, until(best) { return best }
                place(&run.sheet, choice.candidate, choice.x, choice.y)
            }
            advance(&run, plan, placed: true)
        }
        return best
    }

    /// The turn of each piece of a run, as a list for `finish`: by place in the list, or in a Fill by placed piece.
    private func genome(of run: Run, _ plan: Plan) -> [Int] {
        if plan.fill { return run.sheet.placed.map { $0.candidate % turns } }
        var g: [Int] = [], k = 0
        for fit in run.fit {
            if fit {
                g.append(run.sheet.placed[k].candidate % turns)
                k += 1
            } else {
                g.append(-1)
            }
        }
        return g
    }

    /// The whole search on the first sheet, from the nest's own sheet (`rule`). Returns the best run and the plan it is
    /// of (a fixed list may come back in another order). With `until`, it stops as soon as its best sheet passes it.
    private func search(_ plan: Plan, rule: Run, until: ((Run) -> Bool)? = nil) -> (run: Run, plan: Plan) {
        var best = rule
        let enough = { (run: Run) -> Bool in until?(run) ?? false }
        if enough(best) { return (best, plan) }
        var shapesUsed = [Bool](repeating: false, count: shapes.count)
        for shape in plan.order { shapesUsed[shape] = true }
        for copy in plan.copies {
            shapesUsed[copy.shape] = true
            for shape in copy.first { shapesUsed[shape] = true }
        }
        let used = shapesUsed.indices.filter { shapesUsed[$0] }
        // A turn to choose: some piece has more than one picture. An order to choose: a fixed list of different pieces.
        let choices = used.contains { distinct[$0].count > 1 }
        guard choices || (!plan.fill && used.count > 1) else {
            stats.end = .nothingToChoose
            return (best, plan)
        }
        stats.end = .budget
        if choices {
            // Every piece at one turn; then at a turn and its opposite, in turns.
            let most = plan.order.count + (plan.fill ? plan.limit + plan.rounds.count : 0)
            for t in 0..<turns where !stopped && !enough(best) {
                let run = layOut(plan, Array(repeating: t, count: most))
                if !stopped, !run.failed, better(run, best, plan) { best = run }
            }
            if turns % 2 == 0 {
                let half = turns / 2
                for t in 0..<half where !stopped && !enough(best) {
                    let run = layOut(plan, (0..<most).map { $0 % 2 == 0 ? t : t + half })
                    if !stopped, !run.failed, better(run, best, plan) { best = run }
                }
            }
            if enough(best) { return (best, plan) }
            stats.steps.append(("turns", score(best), work))
            if !stopped {
                let piloted = pilot(plan, rule: rule, until: until)
                if better(piloted, best, plan) { best = piloted }
                if enough(best) { return (best, plan) }
            }
            // A Fill once more, led by the height: sometimes that pilot is the one that fits another piece.
            if plan.fill, !stopped, work < pilotLimit {
                let piloted = pilot(plan, rule: rule, heightFirst: true)
                if better(piloted, best, plan) { best = piloted }
            }
            stats.steps.append(("pilot", score(best), work))
        }
        // Changes drawn by lot. The walk keeps a change when its sheet is no worse, led by the height; the best sheet it
        // passes by, chosen as always, is what comes back.
        var lots = Lots(state: NestSearch.seed)
        var bestPlan = plan
        var walk = best
        var walkPlan = plan
        var list = genome(of: best, plan)
        let end = work + budget
        while !stopped, work < end {
            var p = walkPlan
            var g = list
            if plan.fill {
                g.append(lots.below(turns))
                switch lots.below(4) {
                case 0:
                    g[lots.below(g.count)] = lots.below(turns)
                case 1:
                    let i = lots.below(g.count), j = lots.below(g.count)
                    g.swapAt(i, j)
                case 2:
                    let i = lots.below(g.count), n = 1 + lots.below(4), t = lots.below(turns)
                    for k in i..<min(g.count, i + n) { g[k] = t }
                default:
                    for _ in 0..<2 { g[lots.below(g.count)] = lots.below(turns) }
                }
            } else {
                let n = g.count
                guard n > 0 else { break }
                switch lots.below(choices ? 4 : 2) {
                case 0:
                    let i = lots.below(n), j = lots.below(n)
                    p.order.swapAt(i, j)
                    g.swapAt(i, j)
                case 1:
                    let i = lots.below(n), j = lots.below(n)
                    let shape = p.order.remove(at: i), t = g.remove(at: i)
                    p.order.insert(shape, at: j)
                    g.insert(t, at: j)
                case 2:
                    g[lots.below(n)] = lots.below(2) == 0 ? -1 : lots.below(turns)
                default:
                    for _ in 0..<2 { g[lots.below(n)] = lots.below(turns) }
                }
            }
            let run = layOut(p, g)
            if stopped { break }
            if !run.failed, !better(walk, run, p, heightFirst: true) {
                walk = run
                walkPlan = p
                list = plan.fill ? genome(of: run, p) : g
                if better(run, best, p) {
                    best = run
                    bestPlan = p
                    if enough(best) { return (best, bestPlan) }
                }
            }
        }
        if mapsFull { stats.end = .maps }
        stats.steps.append(("changes", score(best), work))
        return (best, bestPlan)
    }

    // MARK: The nest's rule, sheet after sheet

    /// Pieces on their sheets.
    private struct Laid {
        /// For each sheet, its pieces: the item and where.
        var sheets: [[(item: Int, piece: Placed)]] = [[]]
        var tooBig: [Int] = []
        var leftOut: [Int] = []
        var count = 1
        /// The first sheet's score.
        var first = NestSearch.Score()
    }

    /// `Nester.nest`'s loop from sheet `number` on, for the items still to place (in placing order).
    private func ruleSheets(_ items: [NestItem], _ waiting: [Int], from first: Int, into laid: inout Laid) {
        var pending = waiting
        var number = first
        while !pending.isEmpty, number <= Nester.maxSheets {
            var sheet = empty(number == 0 || !hasExtra ? 0 : 1)
            var rest: [Int] = []
            var here: [(item: Int, piece: Placed)] = []
            stats.sheets += 1
            for index in pending {
                if Task.isCancelled { cancelled = true }
                if stopped { return }
                if step(&sheet, items[index].shape, -1) {
                    here.append((index, sheet.placed[sheet.placed.count - 1]))
                } else {
                    rest.append(index)
                }
            }
            if stopped { return }
            while laid.sheets.count <= number { laid.sheets.append([]) }
            laid.sheets[number] = here
            if number == 0 {
                laid.first = NestSearch.Score(pieces: here.count, cells: sheet.cells, bottom: sheet.bottom, diagonals: sheet.diagonals)
            }
            if number == 0, !hasExtra {
                laid.leftOut = rest
                break
            }
            if here.isEmpty && number > 0 {
                laid.tooBig = rest
                break
            }
            if number > 0 { laid.count = number + 1 }
            pending = rest
            number += 1
            if number > Nester.maxSheets { laid.tooBig = rest }
        }
    }

    /// The items in the nest's placing order: the biggest first, then as they come.
    private func bySize(_ items: [NestItem]) -> [Int] {
        items.indices.sorted { a, b in
            let x = ownCells[items[a].shape], y = ownCells[items[b].shape]
            return x != y ? x > y : a < b
        }
    }

    /// The whole of `Nester.nest`; nil when stopped.
    private func ruleNest(_ items: [NestItem]) -> Laid? {
        var laid = Laid()
        ruleSheets(items, bySize(items), from: 0, into: &laid)
        return stopped ? nil : laid
    }

    /// The nest's result for what was laid: the same numbers `Nester.nest` gives.
    private func result(_ laid: Laid, _ items: [NestItem]) -> NestResult {
        var result = NestResult()
        let base = board(0)
        let cell = Nester.cell
        result.freeArea = Double(base.freeCells) * cell * cell
        for (number, sheet) in laid.sheets.enumerated() {
            for (index, piece) in sheet {
                result.placements.append(Nester.placement(index, items[index], picture: outlines[piece.candidate]!.mask, x: piece.x,
                                                          y: piece.y, on: sheets[number == 0 ? 0 : 1], number: number, shapes: shapes))
            }
        }
        result.tooBig = laid.tooBig
        result.leftOut = laid.leftOut
        result.sheets = laid.count
        if settings.spacing == 0 {
            result.placements = Compaction.touch(result.placements, shapes: shapes, items: items, first: sheets[0],
                                                 extra: hasExtra ? sheets[1] : nil)
        }
        let onFirst = result.placements.filter { $0.sheet == 0 }
        result.usedArea = onFirst.reduce(0) { $0 + Double(ownCells[items[$1.item].shape]) * cell * cell }
        result.leftover = base.leftover(below: laid.first.bottom - 1)
        return result
    }

    private func outcome(_ result: NestResult, added: [Int] = [], better: Bool) -> NestSearch.Outcome {
        var s = stats
        s.work = work
        return NestSearch.Outcome(result: result, added: added, better: better, stats: s)
    }

    // MARK: A fixed list

    func nest(_ items: [NestItem]) -> NestSearch.Outcome? {
        for item in items { prepare(item.shape) }
        // The nest's rule comes first: the search starts from it and is measured against it.
        guard let rule = ruleNest(items) else { return nil }
        stats.steps.append(("rule", rule.first, work))
        let today = result(rule, items)
        guard budget > 0 else { return outcome(today, better: false) }
        guard let found = searchList(items, rule: rule) else { return cancelled ? nil : outcome(today, better: false) }
        return outcome(result(found, items), better: true)
    }

    /// The first sheet searched, the rest by the nest's rule; nil when that isn't better than the rule's own (or when
    /// cancelled).
    private func searchList(_ items: [NestItem], rule: Laid) -> Laid? {
        guard let first = searchFirst(items) else { return nil }
        return listLaid(first.best, first.plan, first.order, items, rule: rule)
    }

    /// A fixed list's first sheet, searched: the best run, the plan it is of and the items in the nest's placing order.
    /// With `until`, the search stops as soon as its best sheet passes it. Nil when stopped before it began, or cancelled.
    private func searchFirst(_ items: [NestItem], until: ((Run) -> Bool)? = nil) -> (best: Run, plan: Plan, order: [Int])? {
        let order = bySize(items)
        let plan = Plan(order: order.map { items[$0].shape })
        let start = layOut(plan)
        if stopped { return nil }
        let (best, bestPlan) = search(plan, rule: start, until: until)
        if cancelled { return nil }
        return (best, bestPlan, order)
    }

    /// The searched first sheet of a fixed list as pieces on their sheets, the rest by the nest's rule; nil when that
    /// isn't better than the rule's own (or when cancelled).
    private func listLaid(_ best: Run, _ bestPlan: Plan, _ order: [Int], _ items: [NestItem], rule: Laid) -> Laid? {
        guard Self.better(score(best), rule.first, fill: false) else { return nil }
        // The pieces of a shape are all the same: the first ones of the list take the places, as in the nest.
        var waiting = [[Int]](repeating: [], count: shapes.count)
        for index in order.reversed() { waiting[items[index].shape].append(index) }
        var laid = Laid()
        var k = 0
        for (place, fit) in best.fit.enumerated() where fit {
            laid.sheets[0].append((waiting[bestPlan.order[place]].removeLast(), best.sheet.placed[k]))
            k += 1
        }
        laid.first = score(best)
        var placed = [Bool](repeating: false, count: items.count)
        for (index, _) in laid.sheets[0] { placed[index] = true }
        let rest = order.filter { !placed[$0] }
        if hasExtra {
            // What is left goes on as in the nest's loop after its first sheet (whatever maps that takes), and the whole
            // must not be worse.
            mapLimit = .max
            mapsFull = false
            if !rest.isEmpty { ruleSheets(items, rest, from: 1, into: &laid) }
            if stopped { return nil }
            guard laid.tooBig.count <= rule.tooBig.count, laid.count <= rule.count else { return nil }
        } else {
            laid.leftOut = rest
        }
        return laid
    }

    // MARK: Fill

    func fill(pieces: [[NestItem]], spare: [[NestItem]], designs: [Int], limit: Int) -> NestSearch.Outcome? {
        for d in designs.indices {
            prepare(designs[d])
            for item in pieces[d] + spare[d] { prepare(item.shape) }
        }
        let asked = pieces.flatMap { $0 }
        let none = Array(repeating: 0, count: designs.count)
        /// The items with `added` copies: design by design, the pieces asked for, then the copies.
        func numbered(_ added: [Int]) -> [NestItem] {
            designs.indices.flatMap { d in
                pieces[d] + (0..<added[d]).map { n in n < spare[d].count ? spare[d][n] : NestItem(shape: designs[d], offset: .zero) }
            }
        }
        /// A Fill's sheet as a result: each placed piece back to its item. `askedItem`: for each place of the plan's
        /// list, which of the pieces asked for (as `asked` numbers them).
        func filled(_ best: Run, askedItem: [Int]) -> NestSearch.Outcome {
            let found = numbered(best.added)
            var firstOf: [Int] = [], count = 0
            for d in designs.indices {
                firstOf.append(count)
                count += pieces[d].count + best.added[d]
            }
            var askedAt: [Int] = []
            for d in designs.indices { askedAt += pieces[d].indices.map { firstOf[d] + $0 } }
            var copy = none
            var onSheet = Laid()
            for (n, piece) in best.sheet.placed.enumerated() {
                let source = best.source[n]
                if source >= 0 {
                    onSheet.sheets[0].append((askedAt[askedItem[source]], piece))
                } else {
                    let d = -1 - source
                    onSheet.sheets[0].append((firstOf[d] + pieces[d].count + copy[d], piece))
                    copy[d] += 1
                }
            }
            onSheet.first = score(best)
            return outcome(result(onSheet, found), added: best.added, better: true)
        }
        // What the nest does today. First `Nester.fill`: the pieces asked for, the biggest first, then a copy of each
        // design in turns (the biggest design first), every copy with the design's shape.
        let listOrder = asked.indices.sorted { ownCells[asked[$0].shape] > ownCells[asked[$1].shape] }
        let roundOrder = designs.indices.sorted { ownCells[designs[$0]] > ownCells[designs[$1]] }
        var plan = Plan(order: listOrder.map { asked[$0].shape }, fill: true, rounds: roundOrder,
                        copies: designs.map { (first: [], shape: $0) }, limit: limit)
        let counted = layOut(plan)
        if stopped { return nil }
        if counted.failed {
            // The pieces asked for don't all fit by the nest's rule: today, no copies, and the list is nested as it is.
            guard let rule = ruleNest(asked) else { return nil }
            stats.steps.append(("rule", rule.first, work))
            let today = result(rule, asked)
            guard budget > 0 else { return outcome(today, added: none, better: false) }
            // The search may fit them all on the sheet: it stops as soon as it does, and the copies come in rounds from
            // there, as in any Fill (the owner's own case, 15/12/2026: eleven placed by hand, ten by the nest's rule).
            guard let first = searchFirst(asked, until: { $0.sheet.placed.count == asked.count }) else {
                return cancelled ? nil : outcome(today, added: none, better: false)
            }
            if first.best.sheet.placed.count == asked.count, !stopped {
                let whole = Plan(order: first.plan.order, fill: true, rounds: roundOrder,
                                 copies: designs.indices.map { d in (first: spare[d].map(\.shape), shape: designs[d]) }, limit: limit)
                let start = layOut(whole, genome(of: first.best, first.plan))
                if cancelled { return nil }
                if !stopped, !start.failed {
                    let (best, _) = search(whole, rule: start)
                    if cancelled { return nil }
                    if !best.failed {
                        // The pieces of a shape are all the same: the first ones of the list take the places.
                        var waiting = [[Int]](repeating: [], count: shapes.count)
                        for index in first.order.reversed() { waiting[asked[index].shape].append(index) }
                        return filled(best, askedItem: first.plan.order.map { waiting[$0].removeLast() })
                    }
                }
            }
            guard let found = listLaid(first.best, first.plan, first.order, asked, rule: rule) else {
                return cancelled ? nil : outcome(today, added: none, better: false)
            }
            return outcome(result(found, asked), added: none, better: true)
        }
        // Then `Nester.nest` places them all in its own order, and what it leaves off the first sheet comes off the copies.
        var added = counted.added
        var items = numbered(added)
        guard var rule = ruleNest(items) else { return nil }
        var design: [Int] = []
        for d in designs.indices { design += Array(repeating: d, count: pieces[d].count + added[d]) }
        var off: [Int] = rule.tooBig + rule.leftOut
        for (number, sheet) in rule.sheets.enumerated() where number > 0 { off += sheet.map(\.item) }
        if !off.isEmpty {
            for index in off { added[design[index]] -= 1 }
            added = added.map { max(0, $0) }
            items = numbered(added)
            guard let again = ruleNest(items) else { return nil }
            rule = again
        }
        var ruleScore = rule.first
        ruleScore.added = added
        stats.steps.append(("rule", ruleScore, work))
        let today = outcome(result(rule, items), added: added, better: false)
        guard budget > 0 else { return today }

        // The search: the same taking of turns, each copy with the shape it will really have.
        plan.copies = designs.indices.map { d in (first: spare[d].map(\.shape), shape: designs[d]) }
        let start = spare.allSatisfy(\.isEmpty) ? counted : layOut(plan)
        if stopped { return cancelled ? nil : today }
        guard !start.failed else { return today }
        let (best, _) = search(plan, rule: start)
        if cancelled { return nil }
        // Today's sheet with pieces off it loses to one with them all on.
        let whole = rule.count == 1 && rule.tooBig.isEmpty && rule.leftOut.isEmpty
        guard !best.failed, !whole || Self.better(score(best), ruleScore, fill: true) else {
            return outcome(today.result, added: added, better: false)
        }
        return filled(best, askedItem: listOrder)
    }
}
