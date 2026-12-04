// Object › Tiling… (and the right click): the window that splits a design bigger than the mat into pieces (Model/Tiling.swift).
// The piece's size (a cutting mat's cut area, a paper size or a custom one) and orientation, the overlap and whether the
// pieces get their names; a small picture of the design with the grid over it, and how many pieces it makes. Split is one
// undo step; Cancel changes nothing.
import CutlineKit
import SwiftUI

/// The Tiling window open on each document (the document's own type stays without it: the Finder's previews compile it).
@Observable
final class TileCenter {
    static let shared = TileCenter()
    var open: Set<ObjectIdentifier> = []
}

extension Document {
    /// Object › Tiling…: opens the window (when there is something to tile).
    func startTile() {
        guard canTile else { return }
        finishText()
        TileCenter.shared.open.insert(ObjectIdentifier(self))
    }

    var tileWindowOpen: Bool { TileCenter.shared.open.contains(ObjectIdentifier(self)) }
}

/// Opens the window (in the window's `.background`, like the Rotate window's sheet).
struct TileSheet: ViewModifier {
    @Bindable var doc: Document

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { doc.tileWindowOpen },
                                           set: { if !$0 { TileCenter.shared.open.remove(ObjectIdentifier(doc)) } })) {
            TileWindow(doc: doc)
        }
    }
}

/// The last choices, while the app is open (as the Rotate window remembers its angle).
@MainActor
enum TileChoices {
    /// nil = custom.
    static var preset: PagePreset?
    static var custom = PagePreset.mat12x12.size
    static var landscape = false
    static var overlap = 0.0
    static var numbered = true
}

struct TileWindow: View {
    @Bindable var doc: Document
    @Environment(\.dismiss) private var dismiss
    @AppStorage(LengthUnit.key) private var unit = LengthUnit.mm

    /// nil = custom.
    @State private var preset: PagePreset? = .mat12x12
    /// The piece's width and height (mm), in the orientation chosen.
    @State private var width: Double = PagePreset.mat12x12.size.width
    @State private var height: Double = PagePreset.mat12x12.size.height
    @State private var overlap = 0.0
    @State private var numbered = true
    @State private var notice: String?

    private var settings: TileSettings {
        TileSettings(size: CGSize(width: max(width, TileSettings.minSide), height: max(height, TileSettings.minSide)),
                     overlap: overlap, numbered: numbered)
    }

    var body: some View {
        let targets = doc.tileTargets
        let grid = doc.tileBox(targets).map { TileGrid(covering: $0, settings: settings) }
        let occupied = grid.map { doc.occupiedTiles($0, targets: targets) } ?? []
        VStack(alignment: .leading, spacing: 14) {
            Text("Tiling").font(.headline)
            Text(doc.selection.isEmpty ? "Splits the artboard’s artwork into pieces that fit the mat, each one on its own artboard."
                 : "Splits the selection into pieces that fit the mat, each one on its own artboard." as LocalizedStringKey)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                GridRow {
                    Text("Piece size:").gridColumnAlignment(.trailing)
                    Picker("Piece size:", selection: $preset) {
                        ForEach(PagePreset.allCases.filter(\.isMat)) { Text($0.name).tag(PagePreset?.some($0)) }
                        Divider()
                        ForEach(PagePreset.allCases.filter { !$0.isMat }) { Text($0.name).tag(PagePreset?.some($0)) }
                        Divider()
                        Text("Custom").tag(PagePreset?.none)
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }
                GridRow {
                    Text("Width:")
                    length($width)
                }
                GridRow {
                    Text("Height:")
                    length($height)
                }
                GridRow {
                    Text("Orientation:")
                    Picker("Orientation:", selection: Binding(get: { width > height }, set: { landscape in
                        if (width > height) != landscape { (width, height) = (height, width) }
                    })) {
                        Text("Portrait").tag(false)
                        Text("Landscape").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .disabled(abs(width - height) < 0.01)
                }
                GridRow {
                    Text("Overlap:")
                    length($overlap)
                }
            }
            Toggle("Name the pieces (A1, A2, B1…)", isOn: $numbered)
                .help("Each piece’s name in its bottom-right corner, as a small gray text that prints but doesn’t cut.")
            if let grid {
                TilePreview(targets: targets, grid: grid, occupied: occupied)
                    .frame(height: 220)
                    .frame(maxWidth: .infinity)
                Text(summary(grid, occupied: occupied.count)).font(.callout)
            }
            if let notice { Text(notice).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button("Split") { tile() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(grid == nil || occupied.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear(perform: start)
        .onChange(of: preset) { _, new in
            guard let new else { return }
            let s = new.size, landscape = width > height
            let size = landscape ? CGSize(width: max(s.width, s.height), height: min(s.width, s.height)) : s
            if abs(size.width - width) > 0.001 || abs(size.height - height) > 0.001 { (width, height) = (size.width, size.height) }
        }
        .onChange(of: width) { _, _ in followPreset() }
        .onChange(of: height) { _, _ in followPreset() }
    }

    /// "3 × 2 = 6 pieces", and how many of them get an artboard (the empty ones don't).
    private func summary(_ grid: TileGrid, occupied: Int) -> String {
        guard grid.count > 1 else { return String(localized: "It already fits in one piece.") }
        let base = String(localized: "\(grid.rows) × \(grid.columns) = \(grid.count) pieces",
                          comment: "Rows × columns = pieces, in the Tiling window")
        guard occupied < grid.count else { return base }
        return base + " · " + String(localized: "\(occupied) with artwork become artboards")
    }

    /// A typed size that is no longer the preset's turns the menu to Custom; one that is a preset's (either way) picks it.
    private func followPreset() {
        let size = CGSize(width: width, height: height)
        if let p = preset, PagePreset.matching(size) == p { return }
        preset = PagePreset.matching(size)
    }

    private func start() {
        // The mat chosen for sending this document, when it is one of the presets; else the last one used.
        let matSize = doc.withMat ? doc.cuttingMatSetting?.sizeMM : nil
        let chosen = matSize.flatMap(PagePreset.matching) ?? TileChoices.preset
        let base = chosen?.size ?? TileChoices.custom
        let landscape = TileChoices.landscape && base.width != base.height
        let size = landscape ? CGSize(width: max(base.width, base.height), height: min(base.width, base.height))
            : CGSize(width: min(base.width, base.height), height: max(base.width, base.height))
        (width, height) = (size.width, size.height)
        preset = chosen
        overlap = TileChoices.overlap
        numbered = TileChoices.numbered
        #if DEBUG
        DebugHooks.driveTileWindow(preset: $preset, width: $width, height: $height, overlap: $overlap, numbered: $numbered,
                                   tile: { tile() }, cancel: { close() })
        #endif
    }

    /// A length in mm, shown and typed in the Settings unit.
    private func length(_ mm: Binding<Double>) -> some View {
        TileNumberEntry(value: Binding(get: { unit.show(mm.wrappedValue) }, set: { mm.wrappedValue = unit.mm($0) }),
                        digits: unit.fractionDigits, step: unit == .mm ? 1 : 0.1, suffix: unit.symbol)
    }

    private func close() {
        TileCenter.shared.open.remove(ObjectIdentifier(doc))
        dismiss()
    }

    private func tile() {
        TileChoices.preset = preset
        TileChoices.custom = CGSize(width: width, height: height)
        TileChoices.landscape = width > height
        TileChoices.overlap = settings.usableOverlap
        TileChoices.numbered = numbered
        if let problem = doc.tile(settings) {
            notice = problem
            return
        }
        close()
    }
}

/// The design's outlines, small, with the grid of pieces over it: the ones with artwork named, the empty ones shaded.
private struct TilePreview: View {
    let targets: [CanvasObject]
    let grid: TileGrid
    let occupied: Set<[Int]>

    var body: some View {
        let paths = targets.map { $0.shapePath.cgPath }
        Canvas { ctx, size in
            let area = CGRect(origin: grid.origin, size: CGSize(
                width: Double(grid.columns) * (grid.size.width - grid.overlap) + grid.overlap,
                height: Double(grid.rows) * (grid.size.height - grid.overlap) + grid.overlap))
            let scale = min((size.width - 2) / area.width, (size.height - 2) / area.height)
            let offset = CGPoint(x: (size.width - area.width * scale) / 2, y: (size.height - area.height * scale) / 2)
            let toView = CGAffineTransform(translationX: -area.minX, y: -area.minY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: offset.x, y: offset.y))
            // The pieces: white with artwork, gray without.
            for row in 0..<grid.rows {
                for column in 0..<grid.columns {
                    let r = grid.rect(row: row, column: column).applying(toView)
                    ctx.fill(Path(r), with: .color(occupied.contains([row, column]) ? .white : Color.gray.opacity(0.25)))
                }
            }
            // The design.
            for path in paths {
                guard let p = path.copy(using: [toView]) else { continue }
                ctx.fill(Path(p), with: .color(Color.black.opacity(0.18)), style: FillStyle(eoFill: true))
                ctx.stroke(Path(p), with: .color(.black.opacity(0.7)), lineWidth: 0.75)
            }
            // The grid over it, and the names.
            for row in 0..<grid.rows {
                for column in 0..<grid.columns {
                    let r = grid.rect(row: row, column: column).applying(toView)
                    ctx.stroke(Path(r), with: .color(.accentColor), lineWidth: 1)
                    guard occupied.contains([row, column]) else { continue }
                    let name = Text(verbatim: TileGrid.name(row: row, column: column)).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    ctx.draw(name, at: CGPoint(x: r.maxX - 4, y: r.maxY - 3), anchor: .bottomTrailing)
                }
            }
        }
        .background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel(Text("Preview of the pieces"))
    }
}

/// A number typed as text (read on every key, so Return's Tile sees what was typed; a comma works as the decimal point
/// too), with the arrows; as the shape windows' (Editor/ShapeSizeWindow.swift).
private struct TileNumberEntry: View {
    @Binding var value: Double
    let digits: Int
    let step: Double
    var width = 96.0
    var suffix = ""
    @State private var text = ""

    var body: some View {
        HStack(spacing: 6) {
            TextField("", text: $text)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: width)
                .stepperArrows($value, step: step)
            if !suffix.isEmpty { Text(verbatim: suffix).foregroundStyle(.secondary).fixedSize() }
        }
        .onAppear { text = format(value) }
        .onChange(of: text) { _, typed in
            if let v = StepperArrows.number(typed), v != value { value = v }
        }
        .onChange(of: value) { _, v in
            if StepperArrows.number(text) != v { text = format(v) }
        }
    }

    private func format(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...digits)).grouping(.never)) }
}
