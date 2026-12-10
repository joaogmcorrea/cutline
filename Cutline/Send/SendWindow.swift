// Send window (Silhouette Studio style): sheet preview, machine, "cut by line color"
// and the chosen color's settings (horizontal sliders).
import AppKit
import CutlineKit
import SwiftUI
import UniformTypeIdentifiers

struct SendWindow: View {
    @Bindable var doc: Document
    @Environment(Machine.self) private var machine
    @Environment(\.dismiss) private var close
    @State private var chosenColor: CMYK?
    @State private var materialName = ""
    @State private var savingMaterial = false
    @State private var deletingMaterial = false
    /// This document's job where the machine didn't find the marks (opens the tips window).
    @State private var marksNotice: Job?
    @State private var showConnectionHelp = false
    /// Color being dragged in the table (to change the cut order).
    @State private var dragging: CMYK?
    /// The job this window sent: the window closes once the machine starts cutting it (the toolbar's button
    /// becomes the queue). Until then it stays, to show what keeps it from cutting (no mat, Studio open…).
    @State private var closesWhenCutting: Job.ID?
    private var global: GlobalSettings { .shared }

    private var marksNotRead: Job? {
        machine.queue.first { $0.origin == ObjectIdentifier(doc) && $0.status == .marksNotFound }
    }

    /// This document's last send (the footer shows how it is going).
    private var lastSend: Job? { machine.queue.last { $0.origin == ObjectIdentifier(doc) } }

    /// The job sent from here: true once the machine starts cutting it, false if it stopped before (an error), nil
    /// meanwhile.
    private var sentJobStarted: Bool? {
        guard let id = closesWhenCutting, let job = machine.queue.first(where: { $0.id == id }) else { return nil }
        if job.clock != nil { return true }
        return job.status.didStop ? false : nil
    }

    /// Another job is on the machine: Send puts this one in the queue (the button says Add to Queue).
    private var machineBusy: Bool { Feature.cutQueue.isOn && machine.cuttingJob != nil }

    var body: some View {
        let artboard = doc.sendArtboard
        let lines = doc.cutLines(on: artboard)
        let current = lines.first { $0.color == chosenColor } ?? lines.first
        HStack(spacing: 0) {
            SheetPreview(doc: doc, artboard: artboard, lines: lines, highlight: current?.color)
                .padding(28)
                .frame(width: 380)
                .frame(maxHeight: .infinity)
                .background(.black.opacity(0.06))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    StudioNotice()
                    if doc.artboards.count > 1 { artboardChoice(artboard) }
                    MachineCard(withMat: doc.withMat, base: doc.base(to: machine.hardware))
                    if doc.sheetFrame(artboard).turned { turnedNotice }
                    sizeWarning(artboard)
                    if Feature.trackEnhancing.isOn { trackEnhancingOption }
                    if Feature.simplifyPaths.isOn { SimplifyPathsRow(doc: doc, artboard: artboard) }
                    if !machine.queue.isEmpty { QueueList() }
                    table(lines, current: current?.color)
                    dontCutNotice(artboard)
                    if doc.marks { printAndCut }
                    if let current { detail(current) }
                }
                .padding(20)
            }
        }
        .overlay(alignment: .topLeading) {
            Button("Close", image: .close) { close() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
                .help("Close")
                .padding(12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer(lines, current: current?.color) }
        .frame(width: 1000, height: 680)
        .task {
            // The active artboard, to start (the menu above the machine picks another).
            doc.sendArtboardID = doc.activeArtboardID
            #if DEBUG
            // CUTLINE_TEST_SEND_ARTBOARD=2: the 2nd artboard instead.
            if let n = DebugHooks.sendArtboard, doc.artboards.indices.contains(n - 1) { chooseArtboard(doc.artboards[n - 1]) }
            #endif
            if case .disconnected = machine.state { await machine.connect() }
            if case .failure = machine.state { await machine.connect() }
            #if DEBUG
            // CUTLINE_TEST_TOOL=2:foil: the first color goes to holder 2 with that tool (raw value or case name). Only in
            // the document: `setConfig` would also remember it in the app's settings, which are the owner's.
            if let (holder, tool) = DebugHooks.testTool, let first = doc.cutLines.first {
                var config = doc.config(first.color)
                config.holder = holder
                config.tool = tool
                doc.cuts[first.color] = config
            }
            // CUTLINE_TEST_SEND=1 (only with the simulated machine): sends by itself, without pinning the settings in the file.
            // (As the Send button: the window closes once the machine starts cutting.)
            if DebugHooks.sendForTest {
                let job = doc.job(name: "Teste", artboard: doc.sendArtboard, tolerance: doc.sendTolerance)
                machine.enqueue(job)
                if Feature.cutQueue.isOn { closesWhenCutting = job.id }
            }
            if DebugHooks.registerMarksForTest, let job = doc.marksCheckJob() { machine.enqueue(job) }
            // CUTLINE_TEST_TEST_SHAPE=x,y[,side]: turns on the test shape at x,y mm (and that size).
            // (x,y from the artboard's corner.)
            let corner = doc.sendArtboard.rect.origin
            if let (target, side) = DebugHooks.testShape {
                doc.testShape = true
                if let side { doc.resizeTest(to: side) }
                doc.moveTest(to: CGPoint(x: corner.x + target.x, y: corner.y + target.y))
            }
            // CUTLINE_TEST_TEST_CUT=x,y[,side] (with CUTLINE_SIMULATE): the same, and sends the test cut.
            if let (target, side) = DebugHooks.testCut, let color = doc.cutLines(on: doc.sendArtboard).first?.color {
                doc.testShape = true
                if let side { doc.resizeTest(to: side) }
                doc.moveTest(to: CGPoint(x: corner.x + target.x, y: corner.y + target.y))
                machine.enqueue(doc.testJob(color))
            }
            // CUTLINE_TEST_ORDER=1: the last color goes to the top, the same way as dragging.
            if ProcessInfo.processInfo.environment["CUTLINE_TEST_ORDER"] != nil, let last = doc.cutLines(on: doc.sendArtboard).last {
                doc.moveLine(last.color, to: 0)
            }
            #endif
        }
        .onChange(of: marksNotRead?.id, initial: true) { _, updated in if updated != nil { marksNotice = marksNotRead } }
        .onChange(of: sentJobStarted) { _, started in
            guard let started else { return }
            if started { close() } else { closesWhenCutting = nil }
        }
        .sheet(item: $marksNotice) { MarksWindow(job: $0) }
    }

    // MARK: Artboard

    /// Which artboard goes to the machine (with more than one): the active one to start.
    private func artboardChoice(_ artboard: Artboard) -> some View {
        HStack(spacing: 8) {
            Text("Artboard").font(.headline)
            Picker("Artboard", selection: Binding(get: { artboard.id }, set: { id in
                if let chosen = doc.artboards.first(where: { $0.id == id }) { chooseArtboard(chosen) }
            })) {
                ForEach(Array(doc.artboards.enumerated()), id: \.element.id) { i, a in
                    Text(verbatim: "\(i + 1) – \(a.title(i)) · \(LengthUnit.current.text(a.size))").tag(a.id)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Only what is on this artboard is cut, with its marks; the preview shows how the sheet goes on the mat")
        }
    }

    /// Another artboard: the test cut keeps its place from the corner (within the new one).
    private func chooseArtboard(_ chosen: Artboard) {
        let old = doc.sendArtboard.rect.origin, t = doc.testPosition
        doc.sendArtboardID = chosen.id
        doc.moveTest(to: CGPoint(x: chosen.rect.minX + t.x - old.x, y: chosen.rect.minY + t.y - old.y))
    }

    /// A landscape artboard goes on the mat turned, as in Silhouette Studio (the preview shows it so).
    private var turnedNotice: some View {
        Label {
            Text("**Landscape:** the sheet goes on the mat turned a quarter turn clockwise, as in Silhouette Studio: its left edge goes into the machine first and its top edge runs along the right side, as the preview shows.")
        } icon: {
            Image(.pageLandscape)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The artboard is wider than the machine cuts, or doesn't fit the mat: what is past it isn't cut.
    @ViewBuilder
    private func sizeWarning(_ artboard: Artboard) -> some View {
        if let text = SendSize.warning(size: doc.sheetFrame(artboard).fedSize, hardware: machine.hardware, mat: doc.base(to: machine.hardware),
                                       machineName: machine.modelName) {
            Label(text, image: .warning)
                .foregroundStyle(.orange)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Don't Cut

    /// How many objects on this artboard are set to Don't Cut (they aren't sent); Show selects them on the canvas.
    @ViewBuilder
    private func dontCutNotice(_ artboard: Artboard) -> some View {
        let count = doc.dontCutObjects(on: artboard).count
        if count > 0 {
            HStack(spacing: 8) {
                Capsule()
                    .fill(Document.dontCutGray)
                    .frame(width: 26, height: 2)
                (count == 1 ? Text("1 object is set to Don't Cut") : Text("\(count) objects are set to Don't Cut"))
                    .font(.callout)
                Spacer()
                Button("Show") {
                    doc.selectDontCut(on: artboard)
                    close()
                }
                .controlSize(.small)
                .help("Close this window and select them on the canvas")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: Table by color

    private func table(_ lines: [CutLine], current: CMYK?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cut by line color").font(.headline)
            if lines.count > 1 {
                Text("The machine cuts from top to bottom. Drag a color (or use the arrows) to change the order.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                    tableRow(line, index: index, total: lines.count, chosen: line.color == current)
                        // Dragging the whole row changes the order right away, while it passes over the others.
                        .onDrag {
                            dragging = line.color
                            return NSItemProvider(object: line.color.summaryText as NSString)
                        }
                        .onDrop(of: [.text], delegate: ColorDrop(color: line.color, doc: doc, dragging: $dragging))
                }
            }
        }
    }

    private func tableRow(_ line: CutLine, index: Int, total: Int, chosen: Bool) -> some View {
        let config = doc.config(line.color)
        return HStack(spacing: 10) {
            Image(.dragHandle)
                .foregroundStyle(.tertiary)
                .opacity(total > 1 ? 1 : 0)
                .help("Drag to change the cutting order")
            Toggle("On", isOn: link(line.color).enabled)
                .labelsHidden()
                .toggleStyle(.checkbox)
            Text("\(index + 1)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 14)
            RoundedRectangle(cornerRadius: 4)
                .fill(doc.colors.color(line.color))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.15)))
                .frame(width: 26, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(Material.show(config.material))
                Text(verbatim: [String(localized: "\(line.objects.count) objects"),
                                config.enabled ? nil : String(localized: "doesn't cut"), config.modified ? String(localized: "modified") : nil].compactMap(\.self).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .opacity(config.sends ? 1 : 0.45)
            Spacer()
            HStack(spacing: 2) {
                Button("Cut Earlier", image: .arrowUp) { doc.moveLine(line.color, upward: true) }
                    .disabled(index == 0)
                Button("Cut Later", image: .arrowDown) { doc.moveLine(line.color, upward: false) }
                    .disabled(index == total - 1)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(chosen ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { chosenColor = line.color }
    }

    /// Per send, not per material: the machine does it once, before the first color.
    private var trackEnhancingOption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Track Enhancing", isOn: Binding(get: { doc.trackEnhancing }, set: { doc.setTrackEnhancing($0) }))
                .toggleStyle(.checkbox)
            Text("Before cutting, the rollers run the sheet forward and back to mark their tracks, so thick or slippery material doesn’t slip. Done once per send.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 20)
        }
    }

    // MARK: Print & Cut

    /// Print & Cut reminder and notice of cuts that go past the area between the marks.
    private var printAndCut: some View {
        let outside = doc.objectsOutsideMarks(doc.sendArtboard)
        return VStack(alignment: .leading, spacing: 6) {
            Label {
                Text("**Print & Cut:** print the page at 100% (⌘P) and place the sheet on the mat in the same position as on screen, with the square in the top-left corner. The machine reads the marks before cutting (up to 40 s).")
            } icon: {
                Image(.registrationMarks)
            }
            Text(marksDescription)
                .foregroundStyle(.secondary)
            if outside > 0 {
                Label("\(outside) objects go past the area between the marks — whatever is outside isn’t cut.", image: .warning)
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Where the machine will look for the marks (it must be where the sheet was printed).
    private var marksDescription: String {
        let c = doc.marksConfig, unit = LengthUnit.current
        let length = { (v: Double) in unit.text(v) }
        let margin = c.margin.map { String(localized: "\(length($0)) from the edge") }
            ?? String(localized: "margins of \(length(c.left)), \(length(c.top)), \(length(c.right)) and \(length(c.bottom))")
        return String(localized: "Marks \(margin), \(length(c.length)) corner marks. Change them in the Page panel.")
    }

    // MARK: Chosen color detail

    /// How deep the blade the machine says is in the color's holder goes (a Kraft Blade: 20 or 30); the AutoBlade's
    /// when it doesn't say.
    private func bladeSpan(_ config: CutConfig) -> ClosedRange<Int> {
        CutterBlade.inHolder(config.holder, answer: machine.tools)?.depthRange ?? CutSettings.bladeRange
    }

    private func detail(_ line: CutLine) -> some View {
        let color = line.color
        let config = doc.config(color)
        let defaultValue = config.materialValues ?? config.settings
        let settings = link(color).settings
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("Material", selection: Binding(
                    get: { config.material },
                    set: { name in
                        guard let material = global.material(name) else { return }
                        var newOne = config
                        newOne.material = name
                        newOne.settings = material.settings
                        doc.setConfig(newOne, to: color)
                    })) {
                    ForEach(Material.all) { Text(Material.show($0.name)).tag($0.name) }
                    if !global.materials.isEmpty {
                        Divider()
                        Section("My Materials") {
                            ForEach(global.materials) { Text($0.name).tag($0.name) }
                        }
                    }
                    // A material that came with the file and doesn't exist on this Mac: still shows.
                    if global.material(config.material) == nil {
                        Divider()
                        Text("\(config.material) (from file)").tag(config.material)
                    }
                }
                materialMenu(config, color: color)
            }
            ToolChoice(doc: doc, color: color)

            HStack(spacing: 6) {
                Text("Settings").fontWeight(.semibold)
                Text(config.modified ? "· modified" : global.material(config.material) == nil ? "· from file" : "· from material")
                    .foregroundStyle(.secondary)
                if config.modified {
                    Button("Revert") {
                        var newOne = config
                        newOne.settings = defaultValue
                        doc.setConfig(newOne, to: color)
                    }
                    .buttonStyle(.link)
                }
            }

            // One row per setting (compact horizontal slider).
            VStack(spacing: 10) {
                SettingsEditor(title: "Force", unit: "pressure", span: CutSettings.forceRange, value: settings.force,
                       defaultValue: defaultValue.force) { Image(.force).resizable().scaledToFit() }
                SettingsEditor(title: "Speed", unit: "cm/s", span: 1...machine.maxSpeed, value: settings.speed,
                       defaultValue: defaultValue.speed) { Image(.speed).resizable().scaledToFit() }
                SettingsEditor(title: "Blade", unit: "depth", span: bladeSpan(config), value: settings.blade,
                       defaultValue: defaultValue.blade) { Image(.blade).resizable().scaledToFit() }
                    // Pen, foil, emboss and Heat Pen have no blade depth (the driver doesn't send it).
                    .disabled(config.tool != .blade)
                    .opacity(config.tool != .blade ? 0.35 : 1)
                    .overlay {
                        if config.tool != .blade {
                            Text("Not used with \(config.tool.name)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.background, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                        }
                    }
                SettingsEditor(title: "Passes", unit: "repeats", span: CutSettings.passesRange, value: settings.passes,
                       defaultValue: defaultValue.passes) { Image(.passes).resizable().scaledToFit() }
            }
            .padding(.vertical, 4)
            .disabled(!config.sends)
            .opacity(config.sends ? 1 : 0.4)

            if config.tool != .blade {
                Label {
                    Text("Pen, foil, emboss and Heat Pen usually go before the blade (drag this color up), so the piece doesn’t come loose first.")
                } icon: {
                    Image(.info).resizable().scaledToFit().frame(width: 13, height: 13)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Text("Saved in this file and remembered by the app for this color in future files.")
                .font(.caption)
                .foregroundStyle(.secondary)

            let (mm, seconds) = estimate(line, config.settings)
            HStack(spacing: 14) {
                Text("**\(mm / 10, format: .number.precision(.fractionLength(1))) cm** of cutting")
                if config.settings.passes > 1 {
                    Text("≈ \(Text(tempo(seconds)).fontWeight(.semibold)) in \(config.settings.passes) passes")
                } else {
                    Text("≈ \(Text(tempo(seconds)).fontWeight(.semibold))")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    /// Save the settings as your own material, update or delete one of "My materials".
    private func materialMenu(_ config: CutConfig, color: CMYK) -> some View {
        let own = global.isUserMaterial(config.material)
        return Menu {
            Button("Save Settings as Material…") {
                materialName = ""
                savingMaterial = true
            }
            if own {
                Button("Update “\(config.material)” with These Settings") {
                    global.saveMaterial(config.material, settings: config.settings)
                }
                .disabled(!config.modified)
                Divider()
                Button("Delete “\(config.material)”…", role: .destructive) { deletingMaterial = true }
            }
        } label: {
            Image(.plus)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("My Materials")
        .alert("Save as Material", isPresented: $savingMaterial) {
            TextField("Material name", text: $materialName)
            Button("Save") {
                let name = materialName.trimmingCharacters(in: .whitespaces)
                guard global.saveMaterial(name, settings: config.settings) else { return }
                var newOne = config
                newOne.material = name
                doc.setConfig(newOne, to: color)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Force \(config.settings.force), speed \(config.settings.speed), blade \(config.settings.blade), \(String(localized: "\(config.settings.passes) passes")). Available in every file.")
        }
        .confirmationDialog("Delete “\(config.material)” from My Materials?", isPresented: $deletingMaterial) {
            Button("Delete", role: .destructive) { global.deleteMaterial(config.material) }
        } message: {
            Text("Files that use this material keep the settings saved in them.")
        }
    }

    // MARK: Footer

    private func footer(_ lines: [CutLine], current: CMYK?) -> some View {
        let layers = doc.layersToSend(on: doc.sendArtboard)
        let seconds = lines.reduce(0.0) { total, line in
            let config = doc.config(line.color)
            return config.sends ? total + estimate(line, config.settings).1 : total
        }
        return HStack(spacing: 14) {
            status
                // An error and its buttons come before the summary of the colors and the time when the bar is short.
                .layoutPriority(1)
            Spacer()
            if !layers.isEmpty {
                Text(verbatim: String(localized: "\(layers.count) colors") + " · ≈ " + tempo(seconds))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            testControls
            Button("Test Cut") {
                if let current { machine.enqueue(doc.testJob(current)) }
            }
            .controlSize(.large)
            .fixedSize()
            .disabled(current == nil || machine.studioOpen || !doc.testShape)
            .help(!doc.testShape ? "Turn on Test Shape to place the test on the sheet" as LocalizedStringKey
                  : current.map { "Cuts only the square with the C, where it is marked on the sheet, with the settings of \(Material.show(doc.config($0).material))" as LocalizedStringKey }
                  ?? "Cuts only the square with the C, where it is marked on the sheet")
            if doc.marks {
                // Reads the marks and points at them with the tool up, without cutting (CutlineKit/MarksCheck.swift).
                Button("Register Marks") {
                    if let job = doc.marksCheckJob() { machine.enqueue(job) }
                }
                .controlSize(.large)
                .disabled(machine.studioOpen)
                .help("Reads the registration marks without cutting, then moves the tool (raised) to the corner of each mark, stopping at each one. Everything the machine does goes into a log in Library › Logs › Cutline.")
            }
            Button {
                // Goes into the queue: if the machine is busy, it cuts when the previous one is done. Busy: the window
                // closes now (nothing to follow here); free: once the machine starts cutting.
                doc.pinSendSettings()
                let nsWindow = NSApp.keyWindow.map { $0.sheetParent ?? $0 }
                let busy = machineBusy
                let job = doc.job(name: nsWindow?.title ?? String(localized: "Untitled"), artboard: doc.sendArtboard,
                                  tolerance: doc.sendTolerance)
                machine.enqueue(job)
                // Without the cutQueue feature the window stays open, as in 1.9.0 (the toolbar isn't the queue).
                if Feature.cutQueue.isOn {
                    if busy { close() } else { closesWhenCutting = job.id }
                }
            } label: {
                Group {
                    if machineBusy { Label("Add to Queue", image: .queueAdd) } else { Label("Send", image: .needle) }
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .fixedSize()
            .keyboardShortcut(.defaultAction)
            .disabled(layers.isEmpty || machine.studioOpen)
            .help(machine.studioOpen ? "Close Silhouette Studio to send" as LocalizedStringKey
                  : machine.pending > 0 ? "Goes into the queue: the machine cuts it when it finishes the previous job" : "Send to the cutter")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// Test Shape on/off and its size (the corner handle on the sheet does the same).
    private var testControls: some View {
        HStack(spacing: 8) {
            Toggle("Test Shape", isOn: $doc.testShape)
                .toggleStyle(.checkbox)
                // On one line: with an error and its buttons in the bar it used to break into "Test / Sha / pe".
                .fixedSize()
                .help("Shows the test cut on the sheet: drag it to move it, or its corner to resize it")
            HStack(spacing: 8) {
                // Whole mm, without a step (a step draws a tick for each mm).
                Slider(value: Binding(get: { doc.testSide }, set: { doc.resizeTest(to: $0.rounded()) }), in: TestCut.sides)
                    .controlSize(.small)
                    .frame(width: 90)
                    .help("Size of the test cut")
                Text(verbatim: LengthUnit.current.text(doc.testSide))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .leading)
            }
            .disabled(!doc.testShape)
            .opacity(doc.testShape ? 1 : 0.45)
        }
    }

    @ViewBuilder
    private var status: some View {
        if machine.studioOpen {
            Label("Close Silhouette Studio to send.", image: .warning)
                .foregroundStyle(.orange)
        } else if marksNotRead != nil {
            HStack(spacing: 8) {
                Label("The machine couldn’t find the registration marks.", image: .warning)
                    .foregroundStyle(.orange)
                Button("What to check") { marksNotice = marksNotRead }
            }
        } else if let lastOne = lastSend, case .failure(let text) = lastOne.status {
            HStack(spacing: 8) {
                Label(text, image: .warning)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    // Wraps onto two lines before squeezing the rest of the bar; the buttons keep their whole names.
                    .frame(maxWidth: 200, alignment: .leading)
                if lastOne.canContinue {
                    Button("Continue Cut") { machine.continueCut(lastOne.id) }
                        .help("Continue Cut: from where the machine stopped. Leave the mat where it is.")
                        .fixedSize()
                }
                Button(lastOne.canContinue ? "Start Over" as LocalizedStringKey : "Try Again") { machine.retry(lastOne.id) }
                    .fixedSize()
                connectionHelp
            }
        } else if let other = machine.cuttingJob, other.origin != ObjectIdentifier(doc), lastSend?.status != .waiting {
            Label("\(machine.modelName) is cutting “\(other.name)”. Send puts this one in the queue.", image: .clock)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        } else if let lastOne = lastSend, lastOne.status == .waiting {
            let front = machine.ahead(of: lastOne.id)
            Label(front == 0 ? "In the queue: it’s next." as LocalizedStringKey : "In the queue: \(front) jobs ahead.", image: .clock)
                .foregroundStyle(.secondary)
        } else {
            machineStatus
        }
    }

    @ViewBuilder
    private var machineStatus: some View {
        switch machine.state {
        case .sending(let text):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text)
            }
        case .sent:
            Label("Sent. The machine finished cutting.", image: .checkCircle)
                .foregroundStyle(.green)
        case .failure(let message):
            HStack(spacing: 8) {
                Label(message, image: .warning)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                connectionHelp
            }
        default:
            EmptyView()
        }
    }

    /// When the failure was the connection itself: how to bring the machine back (Send/ConnectionHelp.swift) and
    /// Silhouette's connection troubleshooting page.
    @ViewBuilder
    private var connectionHelp: some View {
        if machine.connectionTrouble {
            // Only the icon: the bottom bar is full (a text button squeezed Test Shape onto three lines).
            Button { showConnectionHelp.toggle() } label: {
                Image(.info).resizable().scaledToFit().frame(width: 14, height: 14)
            }
            .accessibilityLabel("Connection Help")
            .help("What to do when the machine doesn’t connect")
            .popover(isPresented: $showConnectionHelp, arrowEdge: .top) {
                ConnectionHelpTip(bluetooth: machine.current?.link != .usb, url: machine.troubleshootingURL)
            }
        }
    }

    // MARK: Support

    private func link(_ color: CMYK) -> Binding<CutConfig> {
        Binding(get: { doc.config(color) }, set: { doc.setConfig($0, to: color) })
    }

    /// Length × passes ÷ speed (≈ cm/s).
    private func estimate(_ line: CutLine, _ settings: CutSettings) -> (Double, Double) {
        let mm = line.lengthMM
        return (mm, mm / 10 * Double(settings.passes) / Double(max(settings.speed, 1)))
    }

    private func tempo(_ seconds: Double) -> String {
        seconds < 60 ? "\(max(1, Int(seconds.rounded()))) s" : "\(Int(seconds) / 60) min \(Int(seconds) % 60) s"
    }
}

/// The artboard being sent, with the cuts: the chosen color highlighted; the disabled ones disappear. With Print & Cut,
/// with the marks. With Test Shape on, the test cut shows dashed: dragging it moves it, dragging its corner handle
/// resizes it. It zooms (the buttons at the bottom, pinching, ⌘ or ⌥ with the scroll wheel) up to 8×; zoomed in, scrolling or
/// dragging outside the test cut moves around.
struct SheetPreview: View {
    let doc: Document
    let artboard: Artboard
    let lines: [CutLine]
    let highlight: CMYK?
    /// What the drag started on: moving the test (from that corner, in mm), resizing it, or moving the zoomed view
    /// (from that offset).
    @State private var testDrag: TestDrag?
    /// 1 = the whole sheet; `pan` moves the zoomed view (points).
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    /// The zoom and offset when a pinch started.
    @State private var pinchStart: (zoom: Double, pan: CGSize)?
    /// The pointer over the preview (for the scroll wheel), in its points.
    @State private var hoverPoint: CGPoint?
    @State private var previewSize = CGSize.zero
    @State private var scrollMonitor: Any?
    /// What prints (fills, images, printed strokes) and the print bleed, under the cut lines, like Studio's send preview.
    @State private var art = SheetArt()
    @State private var bleedPreview = BleedPreview()
    /// Simplify Paths (Send/SimplifyPaths.swift): the loupe over the sheet.
    @State private var pointer = LoupePointer()
    @State private var loupeCache = LoupeCache()
    @Environment(\.displayScale) private var displayScale

    private enum TestDrag {
        case move(CGPoint)
        case resize
        case pan(CGSize)
    }

    static let maxZoom = 8.0
    private static let zoomSteps = [1.0, 1.5, 2, 3, 4, 6, 8]

    /// Size of the corner handle, in points.
    private static let handle = 6.0

    /// Canvas mm → preview points: the artboard in the middle, as it goes on the mat (a turned one, turned:
    /// `Document.sheetFrame`). The scale is the same on both axes.
    private static func transform(_ size: CGSize, _ frame: SheetFrame) -> CGAffineTransform {
        let m = 8.0, fed = frame.fedSize
        let scale = min(size.width / (fed.width + 2 * m), size.height / (fed.height + 2 * m))
        return frame.toFed.concatenating(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: (size.width - fed.width * scale) / 2,
                                                           ty: (size.height - fed.height * scale) / 2))
    }

    /// Points per mm of a preview transform (it may be turned).
    private static func scale(_ t: CGAffineTransform) -> Double { hypot(t.a, t.b) }

    /// The fitted transform, zoomed around the preview's middle and moved by `pan`.
    private func viewTransform(_ size: CGSize, _ frame: SheetFrame) -> CGAffineTransform {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        return Self.transform(size, frame).concatenating(CGAffineTransform(translationX: -c.x, y: -c.y))
            .concatenating(CGAffineTransform(scaleX: zoom, y: zoom))
            .concatenating(CGAffineTransform(translationX: c.x + pan.width, y: c.y + pan.height))
    }

    /// Zooms to `newZoom` keeping the point `q` (preview points) where it is.
    private func zoom(to newZoom: Double, around q: CGPoint, from start: (zoom: Double, pan: CGSize)? = nil) {
        let (z, p) = start ?? (zoom, pan)
        let z2 = min(max(newZoom, 1), Self.maxZoom)
        let c = CGPoint(x: previewSize.width / 2, y: previewSize.height / 2)
        let k = z2 / z
        zoom = z2
        pan = clamped(CGSize(width: q.x - c.x - (q.x - c.x - p.width) * k, height: q.y - c.y - (q.y - c.y - p.height) * k))
    }

    /// Keeps the zoomed sheet over the preview's middle (no offset at 1×).
    private func clamped(_ offset: CGSize) -> CGSize {
        guard zoom > 1, previewSize.width > 0 else { return .zero }
        let c = CGPoint(x: previewSize.width / 2, y: previewSize.height / 2)
        let r = artboard.rect.applying(Self.transform(previewSize, doc.sheetFrame(artboard)))
        return CGSize(width: min(max(offset.width, -(r.maxX - c.x) * zoom), -(r.minX - c.x) * zoom),
                      height: min(max(offset.height, -(r.maxY - c.y) * zoom), -(r.minY - c.y) * zoom))
    }

    /// The next zoom step in or out (the buttons), around the middle.
    private func step(_ direction: Int) {
        let next = direction > 0 ? Self.zoomSteps.first { $0 > zoom + 0.01 } : Self.zoomSteps.last { $0 < zoom - 0.01 }
        zoom(to: next ?? (direction > 0 ? Self.maxZoom : 1), around: CGPoint(x: previewSize.width / 2, y: previewSize.height / 2))
    }

    var body: some View {
        GeometryReader { geometry in
            let t = viewTransform(geometry.size, doc.sheetFrame(artboard))
            sheet
                .overlay(alignment: .topLeading) {
                    // Over the corner handle the pointer shows it resizes.
                    if doc.testShape {
                        let corner = CGPoint(x: doc.testBox.maxX, y: doc.testBox.maxY).applying(t)
                        Color.clear
                            .frame(width: 3 * Self.handle, height: 3 * Self.handle)
                            .contentShape(Rectangle())
                            .pointerStyle(.frameResize(position: .bottomTrailing))
                            .offset(x: corner.x - 1.5 * Self.handle, y: corner.y - 1.5 * Self.handle)
                    }
                }
                .overlay {
                    if Feature.simplifyPaths.isOn {
                        SimplifyLoupe(pointer: pointer, lines: loupeCache.lines(doc: doc, artboard: artboard, lines: lines),
                                      transform: t, size: geometry.size)
                    }
                }
                .gesture(dragTest(t))
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { value in
                        if pinchStart == nil { pinchStart = (zoom, pan) }
                        zoom(to: pinchStart!.zoom * value.magnification, around: value.startLocation, from: pinchStart)
                    }
                    .onEnded { _ in pinchStart = nil })
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hoverPoint = p } else { hoverPoint = nil }
                    if Feature.simplifyPaths.isOn { pointer.point = hoverPoint }
                }
                .help(doc.testShape ? Text("Drag the test cut (the dashed square) to where you want to test on the sheet, or its corner to resize it")
                      : Text(verbatim: ""))
                .onAppear { previewSize = geometry.size }
                .onChange(of: geometry.size) { _, size in
                    previewSize = size
                    pan = clamped(pan)
                }
        }
        .clipped()
        .overlay(alignment: .bottom) { zoomControls.offset(y: 24) }
        .overlay(alignment: .top) {
            if Feature.simplifyPaths.isOn { LoupeHint(pointer: pointer).offset(y: -20) }
        }
        .onAppear {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in scrolled(event) ? nil : event }
            #if DEBUG
            if let p = DebugHooks.loupePoint { pointer.point = p }
            if let z = DebugHooks.sendPreviewZoom {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    zoom(to: z.zoom, around: z.point ?? CGPoint(x: previewSize.width / 2, y: previewSize.height / 2))
                }
            }
            #endif
        }
        .onDisappear {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            scrollMonitor = nil
        }
    }

    /// −, the zoom (a click fits the whole sheet) and +, below the preview.
    private var zoomControls: some View {
        HStack(spacing: 2) {
            Button { step(-1) } label: { Image(.zoomOut).resizable().frame(width: 15, height: 15).frame(width: 24, height: 22) }
                .disabled(zoom <= 1)
                .help("Zoom Out")
            Button {
                zoom = 1
                pan = .zero
            } label: {
                Text(verbatim: "\(Int((zoom * 100).rounded()))%").monospacedDigit().frame(minWidth: 42)
            }
            .help("Show the whole sheet")
            Button { step(1) } label: { Image(.zoomIn).resizable().frame(width: 15, height: 15).frame(width: 24, height: 22) }
                .disabled(zoom >= Self.maxZoom)
                .help("Zoom In")
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .padding(.horizontal, 4)
    }

    /// The scroll wheel over the preview: with ⌘ or ⌥ it zooms around the pointer; zoomed in, it moves around. Elsewhere
    /// (the settings column) it scrolls as usual.
    private func scrolled(_ event: NSEvent) -> Bool {
        guard let p = hoverPoint, event.window?.isKeyWindow == true || event.window?.sheetParent != nil else { return false }
        let dx = event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 10)
        let dy = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)
        if !event.modifierFlags.isDisjoint(with: [.command, .option]) {
            zoom(to: zoom * exp(dy * (event.hasPreciseScrollingDeltas ? 0.01 : 0.02)), around: p)
            return true
        }
        guard zoom > 1 else { return false }
        pan = clamped(CGSize(width: pan.width + dx, height: pan.height + dy))
        return true
    }

    /// Drag the test cut or its corner; clicking elsewhere on the sheet moves it there. Nothing with Test Shape off.
    private func dragTest(_ t: CGAffineTransform) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                pointer.dragging = true
                guard doc.testShape || zoom > 1 else { return }
                let toMM = t.inverted()
                let box = doc.testBox
                if testDrag == nil {
                    let p = gesture.startLocation.applying(toMM)
                    let grab = 1.5 * Self.handle / Self.scale(t)
                    if doc.testShape, abs(p.x - box.maxX) <= grab && abs(p.y - box.maxY) <= grab {
                        testDrag = .resize
                    } else if doc.testShape, box.insetBy(dx: -3, dy: -3).contains(p) {
                        testDrag = .move(box.origin)
                    } else if zoom > 1 {
                        // Zoomed in, a drag outside the test cut moves around (a click still puts the test there, on release).
                        testDrag = .pan(pan)
                    } else {
                        testDrag = .move(CGPoint(x: p.x - box.width / 2, y: p.y - box.height / 2))
                    }
                }
                switch testDrag {
                case .pan(let start):
                    pan = clamped(CGSize(width: start.width + gesture.translation.width, height: start.height + gesture.translation.height))
                case .move(let start):
                    // The pointer's way in canvas mm (the preview may be turned).
                    let a = gesture.startLocation.applying(toMM), b = gesture.location.applying(toMM)
                    doc.moveTest(to: CGPoint(x: start.x + b.x - a.x, y: start.y + b.y - a.y))
                case .resize:
                    // Square from the top-left corner to the pointer, in whole mm (like the slider), without
                    // pushing past the area.
                    let p = gesture.location.applying(toMM), area = doc.testAreaOf
                    doc.resizeTest(to: min(max(p.x - box.minX, p.y - box.minY).rounded(), area.maxX - box.minX, area.maxY - box.minY))
                case nil:
                    break
                }
            }
            .onEnded { gesture in
                // Zoomed in, a click outside the test cut (without dragging) still puts the test there.
                if case .pan = testDrag, doc.testShape, hypot(gesture.translation.width, gesture.translation.height) < 3 {
                    let p = gesture.startLocation.applying(t.inverted()), box = doc.testBox
                    doc.moveTest(to: CGPoint(x: p.x - box.width / 2, y: p.y - box.height / 2))
                }
                testDrag = nil
                pointer.dragging = false
            }
    }

    private var sheet: some View {
        Canvas { ctx, size in
            let m = 8.0
            let sheet = artboard.rect, frame = doc.sheetFrame(artboard)
            let t = viewTransform(size, frame)
            let scale = Self.scale(t)
            ctx.fill(Path(roundedRect: sheet.insetBy(dx: -m, dy: -m).applying(t), cornerRadius: 3 * scale),
                     with: .color(.gray.opacity(0.35)))
            var shadow = ctx
            shadow.addFilter(.shadow(color: .black.opacity(0.18), radius: 10, y: 4))
            shadow.fill(Path(sheet.applying(t)), with: .color(.white))
            // The printed art, a little faded so the cut lines stand out, with the print bleed under it.
            var printed = ctx
            printed.opacity = 0.7
            // Only the artboard (the art next to it isn't on this sheet).
            printed.clip(to: Path(sheet.applying(t)))
            let bleed = doc.marks && doc.bleed.enabled ? bleedPreview.pieces(for: doc) : []
            if !bleed.isEmpty {
                printed.withCGContext { cg in
                    cg.concatenate(t)
                    PrintBleed.draw(bleed, in: cg)
                }
            }
            if let image = art.image(for: doc, size: size, transform: t, scale: displayScale) {
                printed.draw(Image(decorative: image, scale: displayScale), in: CGRect(origin: .zero, size: size))
            }
            if doc.marks {
                for rectangle in doc.marksConfig.rectangles(on: frame) { ctx.fill(Path(rectangle.applying(t)), with: .color(.black)) }
            }
            let colors = doc.colors
            // Lines set to Don't Cut (Model/DontCut.swift): light gray, under the ones that cut.
            for object in doc.dontCutObjects(on: artboard) {
                let dashed = object.style.line.defaultValue?.map { CGFloat($0 * scale) } ?? []
                ctx.stroke(object.shapePath.applying(t), with: .color(Document.dontCutGray), style: StrokeStyle(lineWidth: 0.8, dash: dashed))
            }
            for line in lines where doc.config(line.color).sends {
                let strong = line.color == highlight
                for object in line.objects {
                    let dashed = object.style.line.defaultValue?.map { CGFloat($0 * scale) } ?? []
                    // Where the blade goes: outside a printed stroke, on its outer edge (Model/PrintedStrokeCut.swift).
                    ctx.stroke(Path(object.cutPath).applying(t), with: .color(colors.color(line.color).opacity(strong ? 1 : 0.35)),
                               style: StrokeStyle(lineWidth: strong ? 1.6 : 0.8, dash: dashed))
                }
            }
            guard doc.testShape else { return }
            var test = Path()
            for shapePath in TestCut.paths(in: doc.testPosition, side: doc.testSide) { test.addLines(shapePath.map { $0.applying(t) }) }
            ctx.stroke(test, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
            // Corner handle (resizes), like the canvas's selection handles.
            let h = Self.handle
            let corner = CGPoint(x: doc.testBox.maxX, y: doc.testBox.maxY).applying(t)
            let knob = Path(CGRect(x: corner.x - h / 2, y: corner.y - h / 2, width: h, height: h))
            ctx.fill(knob, with: .color(.white))
            ctx.stroke(knob, with: .color(.accentColor), lineWidth: 1)
        }
    }
}

/// Cutter card: illustration, model, connection and status; with more than one in range, the choice.
struct MachineCard: View {
    @Environment(Machine.self) private var machine
    /// The document's cutting mat (in the Send window); nil in the toolbar's machine menu.
    var withMat: Bool?
    /// The mat that goes to the machine (in the Send window).
    var base: CuttingMat?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                PortraitIllustration()
                    .frame(width: 96, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(machine.info == nil ? machine.current?.model ?? String(localized: "Silhouette cutter") : machine.modelName)
                        .font(.headline)
                    Text([machine.current?.link == .usb ? "USB" : "Bluetooth", machine.current?.serial.map { String(localized: "S/N \($0)") }, machine.firmware]
                        .compactMap(\.self).joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let withMat {
                        Text(withMat ? "\(base?.name ?? String(localized: "With cutting mat")) · change it in the Page panel"
                             : "No cutting mat (sheet fed directly) · change it in the Page panel")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                state
            }
            if case .choose(let list) = machine.state {
                choice(list)
            }
        }
        .padding(12)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
    }

    private func choice(_ list: [DiscoveredCutter]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Found \(list.count) cutters. Which one?")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(list) { cutter in
                HStack {
                    Text(Self.label(cutter))
                    Spacer()
                    Button("Connect") { Task { await machine.connect(cutter) } }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.leading, 110)
    }

    /// "Portrait 4 · No. 0000001" (on the cable, "· USB") — the serial number tells apart machines of the same model.
    static func label(_ cutter: DiscoveredCutter) -> String {
        [cutter.model, cutter.serial.map { String(localized: "S/N \($0)") }, cutter.link == .usb ? "USB" : nil]
            .compactMap(\.self).joined(separator: " · ")
    }

    @ViewBuilder
    private var state: some View {
        if machine.studioOpen {
            indicator(.orange, "Silhouette Studio open")
        } else {
            connectionState
        }
    }

    @ViewBuilder
    private var connectionState: some View {
        switch machine.state {
        case .disconnected, .failure:
            HStack(spacing: 8) {
                indicator(.secondary, "Disconnected")
                Button("Connect") { Task { await machine.connect() } }
            }
        case .connecting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking for the machine…").foregroundStyle(.secondary)
            }
        case .sending:
            indicator(.accentColor, "Cutting")
        case .connected, .sent:
            HStack(spacing: 8) {
                switch machine.info?.status {
                case .unloaded: indicator(.orange, withMat == false ? "Load the sheet" : "No mat — load the mat")
                case .moving: indicator(.accentColor, "Moving")
                default: indicator(.green, "Ready")
                }
                Button("Check", image: .refresh) { Task { await machine.connect() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Check the machine status again")
                if machine.discovered.count > 1 { switchMachine }
            }
        case .choose:
            indicator(.orange, "Choose the machine")
        }
    }

    private var switchMachine: some View {
        Menu("Switch Machine", image: .swap) {
            ForEach(machine.discovered) { cutter in
                Button(Self.label(cutter)) { Task { await machine.connect(cutter) } }
                    .disabled(cutter == machine.current)
            }
        }
        .labelStyle(.iconOnly)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Switch Machine")
    }

    private func indicator(_ color: Color, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.callout)
        }
    }
}

/// Drawing of the Portrait 4 (from the prototype, viewBox 96 × 44).
struct PortraitIllustration: View {
    var body: some View {
        Canvas { ctx, size in
            let e = min(size.width / 96, size.height / 44)
            ctx.scaleBy(x: e, y: e)
            let line = GraphicsContext.Shading.color(.primary)
            var pointSize = Path()
            pointSize.move(to: CGPoint(x: 10, y: 14))
            pointSize.addQuadCurve(to: CGPoint(x: 6, y: 18), control: CGPoint(x: 8, y: 14))
            pointSize.addLine(to: CGPoint(x: 4, y: 30))
            pointSize.addQuadCurve(to: CGPoint(x: 9, y: 36), control: CGPoint(x: 3.5, y: 36))
            pointSize.addLine(to: CGPoint(x: 87, y: 36))
            pointSize.addQuadCurve(to: CGPoint(x: 92, y: 30), control: CGPoint(x: 92.5, y: 36))
            pointSize.addLine(to: CGPoint(x: 90, y: 18))
            pointSize.addQuadCurve(to: CGPoint(x: 86, y: 14), control: CGPoint(x: 88, y: 14))
            pointSize.closeSubpath()
            ctx.fill(pointSize, with: .color(.primary.opacity(0.06)))
            ctx.stroke(pointSize, with: line, lineWidth: 1.4)

            var lid = Path()
            lid.move(to: CGPoint(x: 14, y: 14))
            lid.addQuadCurve(to: CGPoint(x: 26, y: 7), control: CGPoint(x: 16, y: 7))
            lid.addLine(to: CGPoint(x: 70, y: 7))
            lid.addQuadCurve(to: CGPoint(x: 82, y: 14), control: CGPoint(x: 80, y: 7))
            ctx.fill(lid, with: .color(.primary.opacity(0.1)))
            ctx.stroke(lid, with: line, lineWidth: 1.4)

            ctx.stroke(Path { $0.move(to: CGPoint(x: 8, y: 24)); $0.addLine(to: CGPoint(x: 88, y: 24)) },
                       with: .color(.primary.opacity(0.55)), lineWidth: 1)
            ctx.fill(Path(roundedRect: CGRect(x: 12, y: 25.5, width: 72, height: 2.2), cornerRadius: 1), with: .color(.primary.opacity(0.8)))
            var base = Path()
            base.move(to: CGPoint(x: 6.5, y: 36))
            base.addQuadCurve(to: CGPoint(x: 11, y: 39.5), control: CGPoint(x: 7, y: 39.5))
            base.addLine(to: CGPoint(x: 85, y: 39.5))
            base.addQuadCurve(to: CGPoint(x: 89.5, y: 36), control: CGPoint(x: 89, y: 39.5))
            ctx.stroke(base, with: .color(.primary.opacity(0.6)), lineWidth: 1.2)
            ctx.stroke(Path(ellipseIn: CGRect(x: 78, y: 17, width: 4, height: 4)), with: line, lineWidth: 1.1)
            ctx.stroke(Path { $0.move(to: CGPoint(x: 30, y: 31)); $0.addLine(to: CGPoint(x: 66, y: 31)) },
                       with: .color(.primary.opacity(0.35)), lineWidth: 1)
        }
    }
}

/// Dropping a dragged color on another table row: it takes that row's place.
private struct ColorDrop: DropDelegate {
    let color: CMYK
    let doc: Document
    @Binding var dragging: CMYK?

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != color, let destination = doc.cutLines.firstIndex(where: { $0.color == color }) else { return }
        withAnimation(.snappy(duration: 0.2)) { doc.moveLine(dragging, to: destination) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// The send preview's printed art as one image, redrawn only when the objects or the preview's size change (dragging
/// the test cut redraws the preview many times a second).
@Observable
final class SheetArt {
    @ObservationIgnored private var key: Int?
    @ObservationIgnored private var cached: CGImage?

    /// nil when nothing on the sheet prints (only cut lines).
    func image(for doc: Document, size: CGSize, transform t: CGAffineTransform, scale: CGFloat) -> CGImage? {
        var hasher = Hasher()
        hasher.combine(doc.objects)
        for layer in doc.layers { hasher.combine(layer.id); hasher.combine(layer.visible) }
        hasher.combine(doc.images.count)
        hasher.combine(ObjectIdentifier(doc.colors))
        hasher.combine(t.tx)
        hasher.combine(t.ty)
        hasher.combine(t.a)
        hasher.combine(t.b)
        hasher.combine(size.width)
        hasher.combine(size.height)
        hasher.combine(scale)
        let updated = hasher.finalize()
        if updated == key { return cached }
        key = updated
        cached = nil
        let prints = doc.objects.contains { doc.visible($0) && ($0.fill != nil || $0.image != nil || $0.strokeWidth > 0) }
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard prints, w > 0, h > 0,
              let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: ColorConverter.screenSpace,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Preview points with y down, then the page in mm (the print draws in points: undo its scale).
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: scale, y: -scale)
        cg.concatenate(t)
        cg.scaleBy(x: 1 / Printing.pointsPerMM, y: 1 / Printing.pointsPerMM)
        Printing.render(doc, in: cg, marks: false, screenColors: true)
        cached = cg.makeImage()
        return cached
    }
}

