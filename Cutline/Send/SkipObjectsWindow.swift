// Skip Objects (Model/SkipObjects.swift): the sheet with the job's sheet of paper and the list of its objects. A click on
// an object (on the sheet or in the list) marks it, in red; Skip Objects asks once ("can't be undone") and leaves them
// out of the rest of the cut. As in the mockup approved on 07/12/2026 (`_dev/prototipos/skip-objects/`), modeled on
// Bambu Lab's Skip Objects.
import AppKit
import CutlineKit
import SwiftUI

@MainActor
enum SkipObjectsSheet {
    private static var window: NSWindow?

    /// Opens over the frontmost window (or on its own when there is none).
    static func open(_ machine: Machine, job id: Job.ID) {
        if let window { window.makeKeyAndOrderFront(nil); return }
        guard let job = machine.queue.first(where: { $0.id == id }) else { return }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 600),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        sheet.title = String(localized: "Skip Objects · \(job.name)")
        sheet.isReleasedWhenClosed = false
        sheet.contentView = NSHostingView(rootView: SkipObjectsView(jobID: id, close: { close() }).environment(machine))
        window = sheet
        if let parent = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.attachedSheet == nil }) {
            parent.beginSheet(sheet)
        } else {
            sheet.center()
            sheet.makeKeyAndOrderFront(nil)
        }
    }

    static func close() {
        guard let window else { return }
        if let parent = window.sheetParent { parent.endSheet(window) } else { window.close() }
        self.window = nil
    }

    /// The question before skipping, over the sheet.
    static func confirm(_ count: Int, then skip: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Skip \(count) objects?")
        alert.informativeText = String(localized: "They won’t be cut in this job. This can’t be undone, only with Start Over.")
        let button = alert.addButton(withTitle: String(localized: "Skip"))
        button.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        let answer: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { skip() } }
        if let window { alert.beginSheetModal(for: window, completionHandler: answer) } else { answer(alert.runModal()) }
    }
}

struct SkipObjectsView: View {
    @Environment(Machine.self) private var machine
    let jobID: Job.ID
    let close: () -> Void
    @State private var selected: Set<UUID>

    /// `selected`: objects already marked (the hidden tests' photo).
    init(jobID: Job.ID, selected: Set<UUID> = [], close: @escaping () -> Void) {
        self.jobID = jobID
        self.close = close
        _selected = State(initialValue: selected)
    }

    private var job: Job? { machine.queue.first { $0.id == jobID } }

    var body: some View {
        if let job {
            let states = job.skipStates()
            HStack(spacing: 0) {
                SkipSheetPreview(job: job, states: states, selected: selected) { toggle($0, job: job, states: states) }
                    .frame(width: 420)
                    .frame(maxHeight: .infinity)
                    .background(Color(nsColor: .underPageBackgroundColor))
                Divider()
                side(job, states)
            }
            .frame(minWidth: 760, minHeight: 540)
            .onChange(of: states) {
                // An object the machine got to in the meantime can't be skipped any more.
                selected = selected.filter { pickable(states[$0], job: job) }
            }
        } else {
            Text("This job is no longer in the queue.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { close() }
        }
    }

    private func side(_ job: Job, _ states: [UUID: SkipState]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Choose what not to cut.").font(.headline)
                Text("Skipped objects aren’t cut in this job. The document doesn’t change.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            List(job.cutObjects.objects) { object in
                row(object, states[object.id] ?? .toCut, job: job)
            }
            .listStyle(.bordered)
            HStack(spacing: 14) {
                Button("Clear") { selected = [] }
                    .disabled(selected.isEmpty)
                Button("Select All") {
                    selected = Set(job.cutObjects.objects.map(\.id).filter { pickable(states[$0], job: job) })
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            Divider()
            HStack(spacing: 10) {
                Text(selected.isEmpty ? String(localized: "No objects selected") : String(localized: "\(selected.count) objects selected"))
                    .foregroundStyle(selected.isEmpty ? Color.secondary : Color.red)
                    .fixedSize()
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button {
                    let chosen = selected
                    SkipObjectsSheet.confirm(chosen.count) {
                        machine.skip(chosen, in: jobID)
                        close()
                    }
                } label: {
                    Label("Skip Objects", image: .jobSkip)
                }
                .tint(.red)
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty)
            }
        }
        .padding(16)
    }

    private func row(_ object: JobObject, _ state: SkipState, job: Job) -> some View {
        let canPick = pickable(state, job: job)
        let isSelected = selected.contains(object.id)
        return HStack(spacing: 8) {
            switch state {
            case .cut: Image(systemName: "checkmark").foregroundStyle(SkipSheetPreview.cutColor).frame(width: 16)
            case .skipped: Image(.jobSkip).resizable().frame(width: 13, height: 13).foregroundStyle(.secondary).frame(width: 16)
            default:
                Image(systemName: isSelected ? "xmark.square.fill" : "square")
                    .foregroundStyle(isSelected ? Color.red : Color.secondary)
                    .frame(width: 16)
            }
            Text(verbatim: "\(object.number) · \(object.name)")
                .lineLimit(1)
                .foregroundStyle(canPick ? Color.primary : Color.secondary)
            Spacer(minLength: 6)
            switch state {
            case .cut: Text("Already cut").font(.caption).foregroundStyle(.secondary)
            case .cuttingNow: Text("Cutting now").font(.caption).foregroundStyle(.orange)
            case .skipped: Text("Skipped").font(.caption).foregroundStyle(.secondary)
            case .toCut: EmptyView()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { toggle(object.id, job: job, states: job.skipStates()) }
    }

    /// Cut or skipped: no. The one the machine is on: only paused or stopped (cutting, it finishes it).
    private func pickable(_ state: SkipState?, job: Job) -> Bool {
        switch state {
        case .toCut: true
        case .cuttingNow: !job.inProgress || machine.paused
        default: false
        }
    }

    private func toggle(_ id: UUID, job: Job, states: [UUID: SkipState]) {
        guard pickable(states[id], job: job) else { return }
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }
}

/// The job's sheet of paper with its paths, colored by state; a click picks the object under it.
struct SkipSheetPreview: View {
    let job: Job
    let states: [UUID: SkipState]
    let selected: Set<UUID>
    let pick: (UUID) -> Void

    static let cutColor = Color(red: 0.5, green: 0.85, blue: 0.6)
    static let toCutColor = Color(white: 0.25)

    var body: some View {
        GeometryReader { geo in
            let media = job.media
            let scale = min((geo.size.width - 36) / media.width, (geo.size.height - 36) / media.height)
            let size = CGSize(width: media.width * scale, height: media.height * scale)
            let origin = CGPoint(x: (geo.size.width - size.width) / 2, y: (geo.size.height - size.height) / 2)
            Canvas { ctx, _ in
                ctx.fill(Path(CGRect(origin: origin, size: size)), with: .color(.white))
                for (layer, paths) in job.layers.map(\.paths).enumerated() {
                    let objects = job.cutObjects.pathObjects.indices.contains(layer) ? job.cutObjects.pathObjects[layer] : []
                    for (index, points) in paths.enumerated() where points.count > 1 {
                        let object = objects.indices.contains(index) ? objects[index] : nil
                        let path = Self.path(points, scale: scale, origin: origin)
                        let state = object.flatMap { states[$0] } ?? .toCut
                        if let object, selected.contains(object) {
                            if Self.closed(points) { ctx.fill(path, with: .color(.red.opacity(0.3))) }
                            ctx.stroke(path, with: .color(.red), lineWidth: 2)
                            continue
                        }
                        switch state {
                        case .cut: ctx.stroke(path, with: .color(Self.cutColor), lineWidth: 1)
                        case .skipped: ctx.stroke(path, with: .color(Document.dontCutGray), lineWidth: 1)
                        case .cuttingNow:
                            ctx.stroke(path, with: .color(.orange.opacity(0.3)), lineWidth: 5)
                            ctx.stroke(path, with: .color(.orange), lineWidth: 1.6)
                        // Dark gray, not the cut color: red is only for the ones marked (a red cut line would look marked).
                        case .toCut: ctx.stroke(path, with: .color(Self.toCutColor), lineWidth: 1)
                        }
                    }
                }
                // The objects' numbers, at the top right of each.
                for (object, box) in boxes(scale: scale, origin: origin) {
                    let text = Text(verbatim: "\(object.number)").font(.system(size: 9)).foregroundColor(selected.contains(object.id) ? .red : .gray)
                    ctx.draw(text, at: CGPoint(x: box.maxX + 2, y: box.minY), anchor: .bottomLeading)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { point in
                let mm = CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
                if let id = hit(mm, tolerance: 4 / scale) { pick(id) }
            }
        }
    }

    /// Each object's box on screen (only kiss-cut-sized ones get a number: an object as big as the sheet doesn't).
    private func boxes(scale: Double, origin: CGPoint) -> [(JobObject, CGRect)] {
        var rects: [UUID: CGRect] = [:]
        for (layer, paths) in job.layers.map(\.paths).enumerated() where job.cutObjects.pathObjects.indices.contains(layer) {
            for (index, points) in paths.enumerated() where job.cutObjects.pathObjects[layer].indices.contains(index) {
                let id = job.cutObjects.pathObjects[layer][index]
                let box = Self.path(points, scale: scale, origin: origin).boundingRect
                rects[id] = rects[id].map { $0.union(box) } ?? box
            }
        }
        return job.cutObjects.objects.compactMap { object in rects[object.id].map { (object, $0) } }
    }

    /// The object under a point (mm): inside a closed path or near a line; the smallest one wins (a sticker inside the
    /// strip around it).
    private func hit(_ point: CGPoint, tolerance: Double) -> UUID? {
        var best: (UUID, Double)?
        for (layer, paths) in job.layers.map(\.paths).enumerated() where job.cutObjects.pathObjects.indices.contains(layer) {
            for (index, points) in paths.enumerated() where points.count > 1 && job.cutObjects.pathObjects[layer].indices.contains(index) {
                let path = Self.path(points, scale: 1, origin: .zero)
                let box = path.boundingRect
                let inside = Self.closed(points) && path.contains(point)
                let near = !inside && box.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
                    && Self.distance(point, points) <= tolerance
                guard inside || near else { continue }
                let area = box.width * box.height
                if best == nil || area < best!.1 { best = (job.cutObjects.pathObjects[layer][index], area) }
            }
        }
        return best?.0
    }

    private static func path(_ points: [CGPoint], scale: Double, origin: CGPoint) -> Path {
        Path { p in
            p.addLines(points.map { CGPoint(x: origin.x + $0.x * scale, y: origin.y + $0.y * scale) })
        }
    }

    private static func closed(_ points: [CGPoint]) -> Bool {
        guard let first = points.first, let last = points.last, points.count > 2 else { return false }
        return hypot(first.x - last.x, first.y - last.y) < 0.01
    }

    private static func distance(_ p: CGPoint, _ points: [CGPoint]) -> Double {
        zip(points, points.dropFirst()).map { a, b in
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
        }.min() ?? .infinity
    }
}
