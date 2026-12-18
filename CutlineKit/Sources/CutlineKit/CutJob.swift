// Cut job: several layers, each with its own force/speed/blade/passes.
// Port of `nucleo.cortar()`, from the Python prototype that checked the driver (outside the repository).
import CoreGraphics
import Foundation

/// Settings of one cut. Portrait 3/4 ranges: speed 1–30 (1–10 on the older ones),
/// force 1–33, blade 1–10 (AutoBlade; up to 30 with a Kraft Blade, `CutterBlade.maxDepth`), passes 1–5.
public struct CutSettings: Sendable, Hashable, Codable {
    public var speed: Int
    public var force: Int
    public var blade: Int
    public var passes: Int

    public init(speed: Int, force: Int, blade: Int, passes: Int) {
        self.speed = speed
        self.force = force
        self.blade = blade
        self.passes = passes
    }

    public static let forceRange = 1...33
    /// The AutoBlade's, used when the machine doesn't say which blade it has.
    public static let bladeRange = 1...10
    /// Any blade's (`CutterBlade.maxDepth`): what a cut accepts.
    public static let anyBladeRange = 1...30
    public static let passesRange = 1...5
}

/// What is in the tool holder. Everything but the blade draws, presses or heats: no blade offset, no AutoBlade.
/// The raw values go into .cutline files (in Portuguese, like the rest of that format).
public enum CutTool: String, Sendable, Hashable, Codable, CaseIterable {
    case blade = "lamina", pen = "caneta", foil, emboss = "gravacao", heatPen = "canetaTermica"
}

/// Paths cut with the same settings (in the app: one line color).
public struct CutLayer: Sendable, Codable {
    public var name: String
    /// In mm, page coordinates (origin at the top-left corner).
    public var paths: [[CGPoint]]
    public var settings: CutSettings
    /// Tool holder 1 or 2 (2 only on machines with two, `Hardware.hasTwoTools`).
    public var holder: Int
    public var tool: CutTool

    public init(name: String, paths: [[CGPoint]], settings: CutSettings, holder: Int = 1, tool: CutTool = .blade) {
        self.name = name
        self.paths = paths
        self.settings = settings
        self.holder = holder
        self.tool = tool
    }
}

/// Where the cut is: layer (1…n) and pass (1…n), to show progress.
public struct CutProgress: Sendable {
    public let layer: Int
    public let layerCount: Int
    public let layerName: String
    public let pass: Int
    public let passCount: Int
    /// Waiting for the Heat Pen to heat up: about this many seconds left (0 = any moment now).
    public var heatingSecondsLeft: Int? = nil
}

/// One path of a job: its layer and its place in that layer's paths (Skip leaves paths out by these).
public struct PathKey: Sendable, Hashable, Codable {
    public var layer: Int
    public var path: Int

    public init(layer: Int, path: Int) {
        self.layer = layer
        self.path = path
    }
}

/// How far a cut got, to resume it: the layer and the pass (0-based) the machine was on, and how many of that layer's
/// paths, from the first, it had finished in that pass. It counts only what the machine said it finished.
public struct CutCheckpoint: Sendable, Hashable, Codable, Comparable {
    public var layer: Int
    public var pass: Int
    public var pathsDone: Int

    public static func < (a: CutCheckpoint, b: CutCheckpoint) -> Bool {
        (a.layer, a.pass, a.pathsDone) < (b.layer, b.pass, b.pathsDone)
    }

    public init(layer: Int, pass: Int, pathsDone: Int) {
        self.layer = layer
        self.pass = pass
        self.pathsDone = pathsDone
    }

    /// The same point, moved past a pass with nothing left in it (nil = the whole job was cut).
    public func normalized(for layers: [CutLayer]) -> CutCheckpoint? {
        var point = self
        while layers.indices.contains(point.layer) {
            let layer = layers[point.layer]
            if point.pass < max(layer.settings.passes, 1), point.pathsDone < layer.paths.count { return point }
            if point.pass + 1 < max(layer.settings.passes, 1) {
                point = CutCheckpoint(layer: point.layer, pass: point.pass + 1, pathsDone: 0)
            } else {
                point = CutCheckpoint(layer: point.layer + 1, pass: 0, pathsDone: 0)
            }
        }
        return nil
    }
}

public struct MachineInfo: Sendable {
    public let model: String
    public let firmware: String
    public let status: Cutter.Status
    /// New protocol (Portrait 3/4, Cameo 4/5): blade set by the machine.
    public let autoblade: Bool
    public let maxSpeed: Int
    /// Two tool holders (Cameo 3 onward); the Heat Pen and the emboss tool, by model.
    public let twoHolders: Bool
    public let heatPen: Bool
    public let emboss: Bool
}

extension Cutter {
    public static let a4 = CGSize(width: 210, height: 297)

    public func info() async throws -> MachineInfo {
        let autoblade = hardware.isCameo4Line
        let status = try await status()
        let firmware = try await firmwareVersion() ?? ""
        return MachineInfo(model: hardware.name, firmware: firmware.trimmingCharacters(in: .whitespacesAndNewlines),
                           status: status, autoblade: autoblade, maxSpeed: autoblade ? 30 : 10,
                           twoHolders: hardware.hasTwoTools, heatPen: hardware.hasHeatPen, emboss: hardware.hasEmboss)
    }

    public nonisolated func validate(_ settings: CutSettings, maxSpeed: Int) throws {
        guard (1...maxSpeed).contains(settings.speed) else {
            throw CutterError.invalidSettings(localized("Speed must be between 1 and \(maxSpeed) on this model."))
        }
        guard CutSettings.forceRange.contains(settings.force) else {
            throw CutterError.invalidSettings(localized("Force must be between 1 and 33."))
        }
        guard CutSettings.anyBladeRange.contains(settings.blade) else {
            throw CutterError.invalidSettings(localized("Blade must be between 1 and 30."))
        }
        guard CutSettings.passesRange.contains(settings.passes) else {
            throw CutterError.invalidSettings(localized("Passes must be between 1 and 5."))
        }
    }

    /// Cuts the layers in the given order (on stickers: first the inner kiss cut, last
    /// the outer die cut). With `registration`, reads the marks first and only goes back to the origin at the end,
    /// so the registration isn't lost. `cuttingMat` false = no cutting mat (the machine pulls the sheet directly, `TG0`);
    /// `mat` picks the mat (nil = the machine's default). `trackEnhancing`: the rollers run the media forward and back
    /// before cutting (`FY0`); it goes once per job, in the first layer's setup. `studioOrder` (Print & Cut): the order
    /// Silhouette Studio sends — the marks are read right after the init and the mat, then the work area is set to the
    /// area between them, and only then the tool (`PlotOptions.studioRegistration`).
    /// `resume`: starts where a cut that stopped got to (without marks the tool goes back to the origin first; the
    /// setup and the marks go again, the paths already cut don't; the path the machine was on when it stopped is cut
    /// again from its start). `onCheckpoint` gets the cut's point after each block the machine finishes; `onSent`, the
    /// point the machine has received up to (the paths in between are the ones it is cutting). The paths in
    /// `skippedPaths` (Skip) are left out, even ones skipped during the cut.
    /// Over Bluetooth it throws `CutterError.plannedBreak` with the point to go on from, between two paths, once
    /// `breakAfterBytes` went on the connection; the tool is back at the origin by then.
    @discardableResult
    public func cut(_ layers: [CutLayer], info: MachineInfo, media: CGSize = Cutter.a4,
                    registration: Registration? = nil, cuttingMat: Bool = true, mat: CuttingMat? = nil,
                    trackEnhancing: Bool = false, studioOrder: Bool = false, resume: CutCheckpoint? = nil,
                    onProgress: (@Sendable (CutProgress) -> Void)? = nil,
                    onSent: (@Sendable (CutCheckpoint) -> Void)? = nil,
                    onCheckpoint: (@Sendable (CutCheckpoint) -> Void)? = nil) async throws -> Status {
        guard !layers.isEmpty else { throw CutterError.invalidSettings(localized("Nothing to cut.")) }
        for layer in layers { try validate(layer.settings, maxSpeed: info.maxSpeed) }
        try validateTools(layers, info: info)

        if registration == nil {
            let points = layers.flatMap(\.paths).flatMap { $0 }
            let outside = points.contains { $0.x < 0 || $0.y < 0 || $0.x > media.width || $0.y > media.height }
            if outside {
                throw CutterError.outOfBounds(localized("The shapes go past the mat (\(Int(media.width)) × \(Int(media.height)) mm)."))
            }
        }
        if info.status == .unloaded, !isSimulated { throw CutterError.mediaNotLoaded }

        let total = layers.reduce(0) { $0 + $1.settings.passes }
        let start = resume?.normalized(for: layers) ?? CutCheckpoint(layer: 0, pass: 0, pathsDone: 0)
        if let resume {
            guard resume.normalized(for: layers) != nil else { throw CutterError.invalidSettings(localized("Nothing to cut.")) }
            log("Resuming: layer \(start.layer + 1), pass \(start.pass + 1), from path \(start.pathsDone + 1)")
        }
        // Passes before the starting point (already cut).
        var count = layers.prefix(start.layer).reduce(0) { $0 + $1.settings.passes } + start.pass
        var firstPlot = true
        // How far the machine got (the planned Bluetooth break goes on from here).
        var reachedNow = start
        // Heat Pen, in Silhouette Studio's order: on and hot before the job starts (before the init, the mat and the
        // marks); off at the end, or when the job stops.
        var heatPenOn = false
        do {
            // A cut that stopped by itself (a dropped connection) may have left the tool where it was: it goes back to
            // the origin before the job's start is sent again (`Cutter.moveToOrigin`). Not with registration marks:
            // there the machine works in the marks' frame, and what the job's start does from there wasn't studied.
            if resume != nil, registration == nil, hardware.isCameo3On { try await moveToOrigin() }
            if let first = layers.indices.first(where: { $0 >= start.layer && layers[$0].tool == .heatPen }) {
                heatPenOn = true
                let layer = layers[first]
                try await heatUpHeatPen { seconds in
                    onProgress?(CutProgress(layer: first + 1, layerCount: layers.count, layerName: layer.name,
                                            pass: 1, passCount: layer.settings.passes, heatingSecondsLeft: seconds))
                }
            }
            for (index, layer) in layers.enumerated() where index >= start.layer {
                let s = layer.settings
                let toolNote = layer.holder == 1 && layer.tool == .blade ? "" : " holder=\(layer.holder) tool=\(layer.tool.rawValue)"
                log("== \(layer.name): speed=\(s.speed) force=\(s.force) blade=\(s.blade) passes=\(s.passes)" + toolNote)
                if !info.autoblade, layer.tool == .blade { log("! Manual blade: check that it is set to \(s.blade).") }
                // Finishes the previous layer before changing the configuration.
                if index > start.layer, !isSimulated { try await waitForReady(timeout: 300) }

                var setup = SetupOptions()
                setup.speed = s.speed
                setup.pressure = s.force
                setup.depth = s.blade
                setup.autoblade = info.autoblade && layer.tool == .blade
                setup.toolholder = layer.holder
                setup.pen = layer.tool != .blade
                setup.cuttingMat = cuttingMat ? (mat ?? hardware.defaultCuttingMat) : CuttingMat.none
                setup.mediaWidth = media.width
                setup.mediaHeight = media.height
                setup.skipInit = index > start.layer
                setup.trackEnhancing = trackEnhancing
                // Studio order: the first layer's tool goes after the marks are read.
                let readFirst = studioOrder && registration != nil && index == start.layer
                setup.toolSettings = !readFirst
                try await self.setup(setup)

                if readFirst, let registration {
                    onProgress?(CutProgress(layer: index + 1, layerCount: layers.count, layerName: layer.name,
                                            pass: (index == start.layer ? start.pass : 0) + 1, passCount: s.passes))
                    log("Reading the registration marks (up to ~40 s)…")
                    var marks = PlotOptions()
                    marks.mediaWidth = media.width
                    marks.mediaHeight = media.height
                    marks.registration = registration
                    marks.studioRegistration = true
                    marks.skipReset = true
                    try await self.plot([], marks)
                    setup.skipInit = true
                    setup.toolSettings = true
                    try await self.setup(setup)
                }

                let firstPass = index == start.layer ? start.pass : 0
                for pass in firstPass..<s.passes {
                    count += 1
                    let skip = index == start.layer && pass == start.pass ? start.pathsDone : 0
                    if !(readFirst && pass == firstPass) {
                        onProgress?(CutProgress(layer: index + 1, layerCount: layers.count, layerName: layer.name,
                                                pass: pass + 1, passCount: s.passes))
                    }
                    var plot = PlotOptions()
                    plot.mediaWidth = media.width
                    plot.mediaHeight = media.height
                    plot.endPosition = .start
                    plot.registration = registration
                    plot.studioRegistration = studioOrder && registration != nil
                    // With the Studio order the marks were already read (above).
                    plot.skipInit = !firstPlot || plot.studioRegistration
                    plot.skipReset = registration != nil ? count < total : pass < s.passes - 1
                    if registration != nil, firstPlot, !studioOrder { log("Reading the registration marks (up to ~40 s)…") }
                    firstPlot = false
                    try await self.plot(Array(layer.paths.dropFirst(skip)), plot,
                                        isSkipped: { self.skippedPaths.contains(PathKey(layer: index, path: skip + $0)) },
                                        onPathsSent: { onSent?(CutCheckpoint(layer: index, pass: pass, pathsDone: skip + $0)) }) { done in
                        reachedNow = CutCheckpoint(layer: index, pass: pass, pathsDone: skip + done)
                        onCheckpoint?(reachedNow)
                    }
                }
            }
        } catch is PlannedBreak {
            // The tool waits at the origin, where the next connection expects it (`Cutter.returnToOrigin`). The Heat
            // Pen stays on: the job goes on in a moment.
            do {
                try await returnToOrigin(endRegistration: studioOrder && registration != nil)
            } catch {
                if heatPenOn { try? await turnOffHeatPen() }
                throw error
            }
            throw CutterError.plannedBreak(reachedNow)
        } catch {
            if heatPenOn { try? await turnOffHeatPen() }
            throw error
        }
        let status: Status = isSimulated ? .ready : try await waitForReady(timeout: 300)
        if heatPenOn { try await turnOffHeatPen() }
        return status
    }

    /// Holder 2 only where there are two holders; the Heat Pen only where the model takes it; and one tool per holder in
    /// the job (Cutline doesn't stop to swap tools, so on a one-holder machine colors with different tools go in separate
    /// jobs).
    public nonisolated func validateTools(_ layers: [CutLayer], info: MachineInfo) throws {
        for layer in layers {
            guard (1...2).contains(layer.holder), layer.holder == 1 || info.twoHolders else {
                throw CutterError.invalidSettings(localized("This machine has one tool holder: “\(layer.name)” is set to holder 2."))
            }
            if layer.tool == .heatPen, !info.heatPen {
                throw CutterError.invalidSettings(localized("This machine doesn’t take the Heat Pen (“\(layer.name)”)."))
            }
        }
        for holder in 1...2 {
            let tools = Set(layers.filter { $0.holder == holder }.map(\.tool))
            guard tools.count <= 1 else {
                throw CutterError.invalidSettings(info.twoHolders
                    ? localized("Tool holder \(holder) has colors with different tools. Use the other holder, or send them separately (turn the other colors off).")
                    : localized("Colors with different tools have to be sent separately: turn the other colors off, cut, swap the tool and send the rest."))
            }
        }
    }

    /// Heat Pen (Studio's commands): `TS0,1` turns it on; while it heats the machine's status (`ESC ENQ`) answers 6, and
    /// `TS2` says how the pen is (−1 error, 0 ready, 1 heating). Studio says it takes about 3 minutes; Cutline waits up to
    /// 6 and keeps the progress going.
    func heatUpHeatPen(_ onProgress: (Int) -> Void) async throws {
        try await send("TS0,1")
        log("Heat Pen: on, heating…")
        if isSimulated {
            log("Heat Pen: simulated, ready at once.")
            return
        }
        let start = Date()
        let typical = 180.0, limit = 360.0
        while true {
            let state = try await status()
            let response = try await query("TS2")
            let value = response.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            log("Heat Pen: status \(state), TS2 '\(response ?? "None")'")
            // Ready: the machine no longer says "heating" (6) and the pen says 0 (without an answer from the pen, the
            // machine's status decides).
            let heating = state == .other("6")
            if !heating, value == 0 || (value == nil && state == .ready) {
                log("Heat Pen: ready.")
                return
            }
            if value == -1 {
                throw CutterError.invalidSettings(localized("The Heat Pen reported an error. Check that it is plugged into the machine and in the tool holder."))
            }
            let elapsed = Date().timeIntervalSince(start)
            if elapsed > limit {
                throw CutterError.invalidSettings(localized("The Heat Pen didn’t heat up in 6 minutes."))
            }
            onProgress(max(0, Int(typical - elapsed)))
            try await Task.sleep(for: .seconds(3))
        }
    }

    /// `TS0,0`: at the end of the job, or when it stops.
    func turnOffHeatPen() async throws {
        try await send("TS0,0")
        log("Heat Pen: off.")
    }
}
