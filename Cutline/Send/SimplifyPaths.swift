// Simplify Paths in the Send window (owner's request, 07/12/2026, after the Bluetooth adapter hung on long jobs): the
// points that move a cut line less than a tolerance stay home (CutlineKit/PathSimplifier.swift). 0.025 mm always,
// which changes nothing the machine can draw; 0.05 or 0.1 mm by choice, with what it saves. Over the preview, a loupe
// shows the line as drawn and the one that goes to the machine, with its points. Hidden by `Feature.simplifyPaths`.
import CutlineKit
import SwiftUI

extension Document {
    /// The tolerance the sends use (mm): none while the feature is hidden.
    var sendTolerance: Double { Feature.simplifyPaths.isOn ? simplifyTolerance : 0 }

    /// The Send window's choice (stays in the file, with undo).
    func setSimplifyTolerance(_ mm: Double) {
        guard mm != simplifyTolerance else { return }
        registrar()
        simplifyTolerance = mm
    }
}

/// The Send window's row: the choice and what it saves on this artboard.
struct SimplifyPathsRow: View {
    let doc: Document
    let artboard: Artboard
    @Environment(Machine.self) private var machine

    var body: some View {
        let drawn = doc.layersToSend(on: artboard)
        let sent = PathSimplifier.simplify(drawn, tolerance: doc.simplifyTolerance)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Simplify Paths")
                Picker("Simplify Paths", selection: Binding(get: { doc.simplifyTolerance }, set: { doc.setSimplifyTolerance($0) })) {
                    ForEach(PathSimplifier.choices, id: \.self) { Text(verbatim: Self.text($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Group {
                Text("Leaves out points that move a line less than this. \(Self.text(PathSimplifier.automatic)) changes nothing the machine can draw; more sends less data, which helps long jobs over Bluetooth.")
                if !drawn.isEmpty { Text(verbatim: summary(drawn, sent)) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "6,936 of 20,329 points · 75 KB of 220 KB · 1 break over Bluetooth".
    private func summary(_ drawn: [CutLayer], _ sent: [CutLayer]) -> String {
        let points = PathSimplifier.points(sent), allPoints = PathSimplifier.points(drawn)
        let bytes = PathSimplifier.bytes(sent), allBytes = PathSimplifier.bytes(drawn)
        var parts = [String(localized: "\(points) of \(allPoints) points"),
                     String(localized: "\(Self.kilobytes(bytes)) of \(Self.kilobytes(allBytes))")]
        let breaks = PathSimplifier.bluetoothBreaks(bytes: bytes)
        if machine.current?.link != .usb, breaks > 0 { parts.append(String(localized: "\(breaks) breaks over Bluetooth")) }
        return parts.joined(separator: " · ")
    }

    private static func kilobytes(_ bytes: Int) -> String {
        bytes.formatted(.byteCount(style: .decimal))
    }

    /// A tolerance in the unit of Settings (0.025 mm, 0.0025 cm, 0.00098 in).
    static func text(_ mm: Double) -> String {
        let unit = LengthUnit.current
        return "\(unit.show(mm).formatted(.number.precision(.significantDigits(1...2)))) \(unit.symbol)"
    }
}

/// Where the pointer is over the Send preview. Only the loupe reads it, so moving the pointer redraws the loupe and not
/// the sheet.
@Observable
final class LoupePointer {
    var point: CGPoint?
    /// While the test cut is dragged or the view moved.
    var dragging = false
}

/// The cut lines for the loupe, in canvas mm: each object as drawn and as it goes to the machine.
struct LoupeLines {
    struct Item {
        let color: Color
        let drawn: Path
        let sent: [[CGPoint]]
        let box: CGRect
    }
    var items: [Item] = []

    init() {}

    init(doc: Document, lines: [CutLine], tolerance: Double) {
        let colors = doc.colors
        for line in lines where doc.config(line.color).sends {
            let color = colors.color(line.color)
            for (object, piece) in zip(line.objects, line.polylinesByObject) {
                let sent = piece.lines.map { PathSimplifier.simplify($0, tolerance: tolerance) }
                // The line the blade follows (outside a printed stroke: Model/PrintedStrokeCut.swift), before simplifying.
                let cut = Path(object.cutPath)
                items.append(Item(color: color, drawn: cut, sent: sent, box: cut.boundingRect))
            }
        }
    }
}

/// Keeps the loupe's lines until the document, the artboard or the tolerance changes.
final class LoupeCache {
    private var key: (Int, UUID, Double)?
    private var lines = LoupeLines()

    func lines(doc: Document, artboard: Artboard, lines cut: [CutLine]) -> LoupeLines {
        let now = (doc.version, artboard.id, doc.simplifyTolerance)
        if let key, key == now { return lines }
        key = now
        lines = LoupeLines(doc: doc, lines: cut, tolerance: doc.simplifyTolerance)
        return lines
    }
}

/// The loupe: a circle next to the pointer with 4 mm of the sheet. Gray, the line as drawn; in its color, the line the
/// machine gets, with a dot on each point sent.
struct SimplifyLoupe: View {
    let pointer: LoupePointer
    let lines: LoupeLines
    /// Canvas mm → preview points.
    let transform: CGAffineTransform
    let size: CGSize

    static let diameter = 190.0
    /// mm of the sheet across the loupe.
    static let span = 4.0

    var body: some View {
        if let p = pointer.point, !pointer.dragging {
            let d = Self.diameter
            // Up and to the right of the pointer, inside the preview.
            let center = CGPoint(x: min(max(p.x + d / 2 + 14, d / 2), size.width - d / 2),
                                 y: min(max(p.y - d / 2 - 14, d / 2), size.height - d / 2))
            Canvas { ctx, _ in draw(ctx, around: p) }
                .frame(width: d, height: d)
                .background(.white)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white, lineWidth: 3))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .position(center)
                .allowsHitTesting(false)
        }
    }

    private func draw(_ ctx: GraphicsContext, around p: CGPoint) {
        let d = Self.diameter
        let scale = hypot(transform.a, transform.b)
        let zoom = d / Self.span / max(scale, 0.0001)
        let loupe = transform
            .concatenating(CGAffineTransform(translationX: -p.x, y: -p.y))
            .concatenating(CGAffineTransform(scaleX: zoom, y: zoom))
            .concatenating(CGAffineTransform(translationX: d / 2, y: d / 2))
        let center = p.applying(transform.inverted())
        let reach = CGRect(x: center.x - Self.span, y: center.y - Self.span, width: 2 * Self.span, height: 2 * Self.span)
        let near = lines.items.filter { $0.box.insetBy(dx: -0.5, dy: -0.5).intersects(reach) }
        for item in near {
            ctx.stroke(item.drawn.applying(loupe), with: .color(.black.opacity(0.15)), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
        }
        for item in near {
            var path = Path()
            for line in item.sent where line.count >= 2 { path.addLines(line.map { $0.applying(loupe) }) }
            ctx.stroke(path, with: .color(item.color), lineWidth: 1.6)
            for line in item.sent {
                for point in line {
                    let q = point.applying(loupe)
                    guard q.x > -4, q.y > -4, q.x < d + 4, q.y < d + 4 else { continue }
                    ctx.fill(Path(ellipseIn: CGRect(x: q.x - 2.6, y: q.y - 2.6, width: 5.2, height: 5.2)), with: .color(item.color))
                }
            }
        }
        ctx.draw(Text(verbatim: SimplifyPathsRow.text(Self.span)).font(.caption2).foregroundStyle(Color.black.opacity(0.45)),
                 at: CGPoint(x: d / 2, y: d - 14))
    }
}

/// Above the preview: what the loupe is for. It goes away while the pointer is over the sheet.
struct LoupeHint: View {
    let pointer: LoupePointer

    var body: some View {
        HStack(spacing: 5) {
            Image(.zoomIn).resizable().frame(width: 12, height: 12)
            Text("Move the pointer over the sheet to zoom in")
        }
            .font(.caption)
            .foregroundStyle(.secondary)
            .opacity(pointer.point == nil ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: pointer.point == nil)
            .allowsHitTesting(false)
    }
}
