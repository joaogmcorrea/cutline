// Object › Tiling… (Editor/TileWindow.swift): splits a design bigger than the mat into pieces that fit it, to cut them one by
// one and put them together, as Silhouette Studio's tiling. Like Nest, it takes the selection, or else everything on the
// active artboard. A grid of pieces the chosen size (with an overlap, if any) covers the design from its top-left corner;
// each piece with something in it becomes a new artboard that size, laid out as the grid, to the right of the artboards
// already there. On it goes the part of each object that falls in that piece: closed shapes cut by the piece's rectangle,
// open lines clipped (the Pathfinder's Crop, Model/Pathfinder.swift), texts and shapes as paths, images clipped where they
// are. An object that fits whole in a piece goes as it is (a text stays text). The pieces are named by row and column,
// as a map (A1, A2… B1…), and can carry that name in a corner, as a small text that doesn't cut. The originals go away.
// All of it is one undo step. Nothing new in the file: artboards and objects as always.
import CoreGraphics
import Foundation

/// What the Tiling window asks for.
struct TileSettings: Equatable {
    /// One piece, in mm (what the machine cuts at once: the mat's cut area).
    var size: CGSize
    /// How much neighboring pieces share, in mm (0 = they meet edge to edge).
    var overlap = 0.0
    /// Each piece's name (A1, B2…) in a corner, as a small text that doesn't cut.
    var numbered = true

    static let overlapRange = 0.0...20.0
    /// The smallest piece side (the artboards' own limit).
    static let minSide = Artboard.sides.lowerBound

    /// The overlap that can really be used: never as much as half a piece.
    var usableOverlap: Double {
        let limit = max(min(size.width, size.height) / 2 - 0.5, 0)
        return min(max(overlap.isFinite ? overlap : 0, Self.overlapRange.lowerBound), min(Self.overlapRange.upperBound, limit))
    }
}

/// The grid of pieces over the design, in canvas mm.
struct TileGrid: Equatable {
    var origin: CGPoint
    var size: CGSize
    var overlap: Double
    var columns: Int
    var rows: Int

    init(covering box: CGRect, settings: TileSettings) {
        size = CGSize(width: max(settings.size.width, TileSettings.minSide), height: max(settings.size.height, TileSettings.minSide))
        overlap = settings.usableOverlap
        origin = box.origin
        let stepX = size.width - overlap, stepY = size.height - overlap
        // Enough pieces for the whole box (a hair of slack, so a design exactly one piece wide isn't two).
        columns = max(1, Int(((box.width - overlap) / stepX - 1e-6).rounded(.up)))
        rows = max(1, Int(((box.height - overlap) / stepY - 1e-6).rounded(.up)))
    }

    var count: Int { columns * rows }

    /// The piece in that row and column (from 0), on the canvas.
    func rect(row: Int, column: Int) -> CGRect {
        CGRect(x: origin.x + Double(column) * (size.width - overlap), y: origin.y + Double(row) * (size.height - overlap),
               width: size.width, height: size.height)
    }

    /// The piece's name, as a map: the row's letter and the column's number (A1, A2… B1…; after Z, AA).
    static func name(row: Int, column: Int) -> String {
        var letters = "", n = row
        repeat {
            letters = String(UnicodeScalar(UInt8(65 + n % 26))) + letters
            n = n / 26 - 1
        } while n >= 0
        return letters + String(column + 1)
    }
}

extension Document {
    /// What Object › Tiling… divides: the selection, or else everything on the active artboard that can be changed.
    var tileTargets: [CanvasObject] {
        if !selection.isEmpty { return objects.filter { selection.contains($0.id) && !$0.emptyText && !untouchable($0) } }
        let artboard = activeArtboard
        return objects.filter { !$0.emptyText && !untouchable($0) && self.artboard(of: $0)?.id == artboard.id }
    }

    var canTile: Bool { textEditing == nil && nest == nil && !tileTargets.isEmpty }

    /// The box the grid covers: the targets' outlines on the canvas.
    func tileBox(_ targets: [CanvasObject]) -> CGRect? {
        let box = targets.reduce(CGRect.null) { $0.union($1.shapePath.cgPath.boundingBoxOfPath) }
        return box.isNull || box.isInfinite ? nil : box
    }

    /// The grid for these settings over what Tile divides (nil when there is nothing).
    func tileGrid(_ settings: TileSettings) -> TileGrid? {
        tileBox(tileTargets).map { TileGrid(covering: $0, settings: settings) }
    }

    /// Which pieces of the grid have something in them (by row and column).
    func occupiedTiles(_ grid: TileGrid, targets: [CanvasObject]) -> Set<[Int]> {
        let rule = CGPathFillRule.evenOdd
        var found = Set<[Int]>()
        let paths = targets.map { ($0.shapePath.cgPath, Self.isOpen($0)) }
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                let r = grid.rect(row: row, column: column), piece = CGPath(rect: r, transform: nil)
                if paths.contains(where: { path, open in
                    // A straight line's box has no height (or width): a hair wider, so it still meets the piece.
                    let box = path.boundingBoxOfPath.insetBy(dx: -0.001, dy: -0.001)
                    guard box.intersects(r) else { return false }
                    if r.contains(box) { return true }
                    return open ? !path.lineIntersection(piece, using: rule).isEmpty : path.intersects(piece, using: rule)
                }) {
                    found.insert([row, column])
                }
            }
        }
        return found
    }

    /// A line (only open subpaths): it is clipped as a line, not as an area.
    private static func isOpen(_ object: CanvasObject) -> Bool {
        if case .text = object.shape { return false }
        guard object.image == nil else { return false }
        let nodes = object.absoluteNodes
        return !nodes.isEmpty && nodes.allSatisfy { !$0.closed }
    }

    /// Divides the targets into pieces on new artboards (see the top of the file). Returns a notice when it can't; on success
    /// the new pieces are selected and the 1st new artboard is active. One undo step.
    @discardableResult
    func tile(_ settings: TileSettings) -> String? {
        let targets = tileTargets
        guard let box = tileBox(targets) else { return String(localized: "There is nothing to tile.") }
        let grid = TileGrid(covering: box, settings: settings)
        let rule = CGPathFillRule.evenOdd
        let sources = targets.map { (object: $0, path: $0.shapePath.cgPath, open: Self.isOpen($0)) }

        // Each piece of the grid: what falls in it, moved to the corner of its new artboard.
        var piecesOf: [CanvasObject.ID: [CanvasObject]] = [:]   // by original, for the stacking order
        var newArtboards: [Artboard] = []
        var labels: [CanvasObject] = []
        let gap = Self.artboardGap
        let start = CGPoint(x: artboardsBox.maxX + gap, y: artboards[0].rect.minY)
        let labelLayer = targets.last?.layer ?? activeLayer
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                let r = grid.rect(row: row, column: column), piece = CGPath(rect: r, transform: nil)
                let place = CGPoint(x: start.x + Double(column) * (grid.size.width + gap), y: start.y + Double(row) * (grid.size.height + gap))
                let dx = place.x - r.minX, dy = place.y - r.minY
                // The groups go on inside the piece (new ids, so pieces of different artboards don't move together).
                var groupsHere: [UUID: UUID] = [:]
                var any = false
                for source in sources {
                    guard var part = Self.part(of: source.object, path: source.path, open: source.open, in: r, piece: piece, rule: rule) else { continue }
                    part.id = UUID()
                    part.frame = part.frame.offsetBy(dx: dx, dy: dy)
                    part.groups = part.groups.map { old in
                        if let new = groupsHere[old] { return new }
                        let new = UUID()
                        groupsHere[old] = new
                        return new
                    }
                    piecesOf[source.object.id, default: []].append(part)
                    any = true
                }
                guard any else { continue }
                let name = TileGrid.name(row: row, column: column)
                newArtboards.append(Artboard(name: String(localized: "Piece \(name)"), rect: CGRect(origin: place, size: grid.size)))
                if settings.numbered { labels.append(Self.tileLabel(name, in: CGRect(origin: place, size: grid.size), layer: labelLayer)) }
            }
        }
        guard !newArtboards.isEmpty else { return String(localized: "There is nothing to tile.") }

        registrar()
        let targetIDs = Set(targets.map(\.id))
        var result: [CanvasObject] = []
        for object in objects {
            if targetIDs.contains(object.id) { result.append(contentsOf: piecesOf[object.id] ?? []) } else { result.append(object) }
        }
        result.append(contentsOf: labels)
        objects = result
        artboards.append(contentsOf: newArtboards)
        activeArtboardID = newArtboards[0].id
        selection = Set(piecesOf.values.flatMap { $0.map(\.id) })
        anchorFirstArtboard()
        return nil
    }

    /// The part of an object inside the rectangle `r` (canvas mm), still at its place on the canvas; nil when nothing of it
    /// is there. Whole inside: the object as it is.
    private static func part(of object: CanvasObject, path: CGPath, open: Bool, in r: CGRect, piece: CGPath,
                             rule: CGPathFillRule) -> CanvasObject? {
        // A straight line's box has no height (or width): a hair wider, so it still meets the piece.
        let box = path.boundingBoxOfPath.insetBy(dx: -0.001, dy: -0.001)
        if r.contains(box) { return object }
        guard box.intersects(r) else { return nil }
        let cut = open ? path.lineIntersection(piece, using: rule) : path.intersection(piece, using: rule)
        let cutBox = cut.boundingBoxOfPath
        guard !cut.isEmpty, open || cutBox.width * cutBox.height > 0.0001, let free = CanvasObject.freePath(cut) else { return nil }
        // Where the image is on the canvas, to keep it there (pixel → canvas mm).
        let imagePlace = object.imageToPage
        var part = object
        if case .text(let text) = object.shape, part.label == nil {
            let name = text.content.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { part.label = name }
        }
        part.shape = .shapePath(free.subpaths)
        part.polygon = nil
        part.textPath = nil
        part.rotation = 0   // the outline is on the canvas already
        part.frame = free.frame
        if let imagePlace {
            part.placeImage(imagePlace.concatenating(part.unrotatedFrameToPage.inverted()))
        }
        return part
    }

    /// The piece's name in its bottom-right corner (the Print & Cut marks take the other corners): a small gray text that
    /// prints but doesn't cut.
    private static func tileLabel(_ name: String, in r: CGRect, layer: UUID?) -> CanvasObject {
        var text = TextBox(content: name)
        text.style.size = 10
        let size = text.naturalSize
        let margin = 4.0
        let frame = CGRect(x: r.maxX - margin - size.width, y: r.maxY - margin - size.height, width: size.width, height: size.height)
        let gray = CMYK(c: 0, m: 0, y: 0, k: 60)
        var label = CanvasObject(shape: .text(text), frame: frame, strokeColor: gray, strokeWidth: 0, fill: gray)
        label.cutsLine = false
        label.layer = layer
        label.label = String(localized: "Piece \(name)")
        return label
    }
}
