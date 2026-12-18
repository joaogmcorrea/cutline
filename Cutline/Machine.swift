// Connection to the cutter (USB cable or Bluetooth LE, through CutlineKit) and the job queue.
// One operation at a time: the Cutter doesn't accept commands in parallel, and the queue only sends the next job
// when the machine says it finished the previous one. With Silhouette Studio open, nothing connects or cuts:
// both can't use the cutter at the same time.
import AppKit
import Foundation
import Observation
import CutlineKit

@Observable
final class Machine {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting
        /// More than one cutter in range and none used before: the user chooses.
        case choose([DiscoveredCutter])
        case connected
        case sending(String)
        case sent
        case failure(String)
    }

    private(set) var state = ConnectionState.disconnected
    private(set) var info: MachineInfo?
    /// Latest driver messages (for diagnostics).
    private(set) var logLines: [String] = []
    /// What the machine says is in its tool holders ("2,8" = AutoBlade in 1, Foil in 2), Cameo 4 onward; read when it
    /// connects and before each job (Send/ToolChoice.swift decodes it).
    private(set) var tools: String?
    /// Cutters seen in the last search (to switch when there is more than one).
    private(set) var discovered: [DiscoveredCutter] = []
    /// The connected cutter (or the last one used).
    private(set) var current: DiscoveredCutter?

    /// Jobs sent in this session: waiting, cutting and the finished ones (until cleared).
    private(set) var queue: [Job] = []

    /// Silhouette Studio open (it or its Bluetooth helper): while it is, Cutline doesn't connect or send.
    private(set) var studioOpen = false

    /// The last failure was the connection itself (machine not found, connection dropped, no confirmation): the
    /// Send window offers Silhouette's connection troubleshooting page. On 07/12/2026 the owner's Portrait 4 stopped
    /// advertising over Bluetooth until its Bluetooth module was reseated; Studio couldn't find it either.
    private(set) var connectionTrouble = false

    /// Silhouette's connection troubleshooting page (the one Studio links to), at the Bluetooth section unless the
    /// machine was on the cable.
    var troubleshootingURL: URL {
        let page = "https://silhouetteamerica.freshdesk.com/support/solutions/articles/35000275242-connection-troubleshooting"
        let bluetooth = "#Silhouette-Studio-Can't-Connect-to-Machine-via-Bluetooth"
        let text = current?.link == .usb ? page : page + bluetooth.replacingOccurrences(of: "'", with: "%27")
        return URL(string: text)!
    }

    /// The job being cut is paused (Pause): the machine raised the blade and waits for Resume.
    private(set) var paused = false
    /// Stop was asked for the job being cut: it ends in a moment, as "Stopped".
    private(set) var stopping = false

    private var cutter: Cutter?
    private var busy = false
    private var processing = false
    /// The planned Bluetooth break is connecting again: Pause and Stop wait for the new connection (`renewBluetooth`).
    private var renewing = false
    /// Someone wanted the machine (or it was connected) while Studio was open: connects when it closes.
    private var connectAfterStudio = false
    @ObservationIgnored private var studioObservers: [NSObjectProtocol] = []
    /// The Bluetooth search that runs after connecting on the cable (it adds the Bluetooth machines to Switch Machine).
    @ObservationIgnored private var bluetoothSearch: Task<Void, Never>?
    /// The log of the job being cut, when it uses a beta feature with the beta logs on (Beta.swift).
    @ObservationIgnored private var betaLog: BetaLog?

    #if DEBUG
    /// CUTLINE_SIMULATE=1: no machine, like the test's `--simular`.
    private let simulate = ProcessInfo.processInfo.environment["CUTLINE_SIMULATE"] != nil
    /// CUTLINE_SIMULATE_MODEL=Silhouette_Cameo4: the simulated model (the Portrait 4 by default).
    private let simulatedModel = ProcessInfo.processInfo.environment["CUTLINE_SIMULATE_MODEL"].flatMap(Hardware.named) ?? .portrait4
    #else
    private let simulate = false
    private let simulatedModel = Hardware.portrait4
    #endif

    /// "Silhouette_Portrait4" → "Portrait 4".
    var modelName: String {
        guard let name = info?.model else { return "Silhouette" }
        return name.replacingOccurrences(of: "Silhouette_", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"([A-Za-z])(\d)"#, with: "$1 $2", options: .regularExpression)
    }

    /// "Portrait 4 V1.05" → "Firmware 1.05".
    var firmware: String? {
        guard let text = info?.firmware, let v = text.range(of: #"V[\d.]+"#, options: .regularExpression) else { return nil }
        return "Firmware " + text[v].dropFirst()
    }

    var maxSpeed: Int { info?.maxSpeed ?? 30 }

    /// The connected model (or the last one used); with none, the Portrait 4 (the Page panel's mats follow it).
    var hardware: Hardware {
        info.flatMap { Hardware.named($0.model) } ?? Hardware.match(current) ?? .portrait4
    }

    init() {
        current = Self.last
        watchStudio()
        restoreUnfinishedCut()
        // Beta logs that didn't go before (offline, or Cutline closed).
        BetaUploader.flush()
    }

    /// Connects (if needed) and reads model, firmware and status. With `chosen`, switches to it.
    func connect(_ chosen: DiscoveredCutter? = nil) async {
        guard !studioOpen else {
            connectAfterStudio = true
            return
        }
        guard !busy else { return }
        busy = true
        defer {
            busy = false
            // The queue may have been waiting for the connection (or for the machine choice).
            Task { await processQueue() }
        }
        if let chosen, chosen != current || cutter == nil {
            await cutter?.close()
            cutter = nil
            info = nil
        }
        state = .connecting
        do {
            let cutter = try await connectedCutter(chosen)
            info = try await cutter.info()
            tools = await readTools(cutter)
            state = .connected
        } catch MachineError.choose(let list) {
            #if DEBUG
            if Self.simulatedFound != nil { NSLog("CUTLINE_TEST choose: %ld machines", list.count) }
            #endif
            state = .choose(list)
        } catch {
            note("error: \(error.localizedDescription)")
            await failed(error)
        }
    }

    // MARK: Queue

    /// Puts the job in the queue; starts right away if the machine is free. With `registration` (Print & Cut), the
    /// machine reads the marks on the printed sheet before the first cut.
    func enqueue(_ job: Job) {
        guard !job.layers.isEmpty || job.marksCheck else { return }
        queue.append(job)
        Task { await processQueue() }
    }

    /// Removes from the queue (the one being cut stays: the machine already received the commands).
    func removeItem(_ id: Job.ID) {
        if id == savedCutID, !(queue.first { $0.id == id }?.inProgress ?? true) {
            UnfinishedCut.clear(simulated: simulate)
            savedCutID = nil
        }
        queue.removeAll { $0.id == id && !$0.inProgress }
        Task { await processQueue() }
    }

    /// Puts the stopped job back in the queue (in the same place: it is the first to go), to cut from the start.
    func retry(_ id: Job.ID) {
        guard let i = queue.firstIndex(where: { $0.id == id }), queue[i].status.didStop else { return }
        queue[i].status = .waiting
        queue[i].continuing = false
        // Start Over cuts everything again, the skipped objects too.
        queue[i].skipped = []
        queue[i].sentPoint = nil
        Task { await processQueue() }
    }

    /// Skip (Model/SkipObjects.swift): these objects leave the rest of the job. Cutting, the machine leaves them out
    /// from its next block (the one it has goes on); paused on one of them, the cut stops (the machine drops what it
    /// received) and Continue Cut goes on without them; stopped, Continue Cut leaves them out.
    func skip(_ objects: Set<UUID>, in id: Job.ID) {
        guard let i = queue.firstIndex(where: { $0.id == id }), !objects.isEmpty else { return }
        queue[i].skipped.formUnion(objects)
        let job = queue[i]
        if id == savedCutID { UnfinishedCut.skip(job.skipped, simulated: simulate) }
        note("skip: \(objects.count) objects (\(job.skipped.count) in all)")
        guard job.inProgress, let cutter else { return }
        let paths = job.skippedPaths
        let onTheOneItHas = paused && !job.pathsCuttingNow.isDisjoint(with: paths)
        Task {
            await cutter.setSkippedPaths(paths)
            if onTheOneItHas { self.stop() }
        }
    }

    /// Puts the stopped job back in the queue to continue where the machine got to (the path it was on is cut again
    /// from its start). The mat has to be where it was.
    func continueCut(_ id: Job.ID) {
        guard let i = queue.firstIndex(where: { $0.id == id }), queue[i].canContinue else { return }
        queue[i].status = .waiting
        queue[i].continuing = true
        Task { await processQueue() }
    }

    /// The job kept on disk (UnfinishedCut.swift): the one cutting, or the last one that stopped.
    @ObservationIgnored private var savedCutID: Job.ID?

    /// A cut that didn't finish when Cutline last closed comes back to the queue, stopped: nothing goes to the
    /// machine until the person chooses Continue Cut, Try Again or removes it.
    private func restoreUnfinishedCut() {
        guard let (saved, point) = UnfinishedCut.load(simulated: simulate) else { return }
        var job = Job(name: saved.name, origin: ObjectIdentifier(Machine.self), layers: saved.layers,
                      logLines: saved.registration, withMat: saved.withMat, base: saved.base,
                      trackEnhancing: saved.trackEnhancing, media: saved.media)
        job.reachedPoint = point
        job.cutObjects = saved.cutObjects ?? JobObjects()
        job.skipped = UnfinishedCut.loadSkipped(simulated: simulate)
        job.status = .failure(String(localized: "This cut didn’t finish: Cutline closed before the end."))
        queue.append(job)
        savedCutID = job.id
    }

    /// The machine finished another block: keeps the point (in the queue and on disk).
    private func reached(_ point: CutCheckpoint, _ id: Job.ID) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        if let before = queue[i].reachedPoint, before >= point { return }
        queue[i].reachedPoint = point
        if id == savedCutID { UnfinishedCut.reached(point, simulated: simulate) }
    }

    /// The machine received up to here (Skip shows the paths in between as the ones it is cutting).
    private func sent(_ point: CutCheckpoint, _ id: Job.ID) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        if let before = queue[i].sentPoint, before >= point { return }
        queue[i].sentPoint = point
    }

    func clearFinished() { queue.removeAll { $0.status == .done } }

    /// The job that stopped the queue (error or marks not found), if any.
    var stopped: Job? { queue.first { $0.status.didStop } }

    /// How many jobs go before this one (0 = it's next or already cutting).
    func ahead(of id: Job.ID) -> Int {
        let activeOnes = queue.filter { $0.status == .waiting || $0.inProgress }
        return activeOnes.firstIndex { $0.id == id } ?? 0
    }

    /// Waiting or cutting.
    var pending: Int { queue.filter { $0.status == .waiting || $0.inProgress }.count }

    /// The job the machine is on (checking, waiting for it or cutting).
    var cuttingJob: Job? { queue.first { $0.inProgress } }

    /// The machine pauses and cancels by itself (Cameo 4 and 5, Portrait 3 and 4); on the others there is only Stop.
    var canPause: Bool { hardware.canPause }

    /// Pause works once the machine is cutting (not while Cutline checks it or waits for it).
    var canPauseNow: Bool { canPause && cuttingJob?.clock != nil && !stopping }

    /// Pauses the cut: the machine raises the blade and stops where it is, until Resume. Don't unload the mat meanwhile.
    func pause() {
        guard canPauseNow, !paused, cutter != nil || renewing, let id = cuttingJob?.id else { return }
        paused = true
        clock(id) { $0.pause() }
        if let cutter { Task { await cutter.pause() } }
    }

    func resume() {
        guard paused, cutter != nil || renewing, let id = cuttingJob?.id else { return }
        paused = false
        clock(id) { $0.resume() }
        if let cutter { Task { await cutter.resume() } }
    }

    /// Stops the job being cut. What was cut stays cut; the queue waits, as after an error.
    func stop() {
        guard cuttingJob != nil, !stopping, cutter != nil || renewing else { return }
        stopping = true
        if let cutter { Task { await cutter.stop() } }
    }

    private func clock(_ id: Job.ID, _ change: (inout CutClock) -> Void) {
        guard let i = queue.firstIndex(where: { $0.id == id }), queue[i].clock != nil else { return }
        change(&queue[i].clock!)
    }

    /// The machine started this layer's pass (1-based, as `CutProgress`): the clock goes to it.
    private func reached(layer: Int, pass: Int, _ id: Job.ID) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        let before = queue[i].layers.prefix(layer - 1).reduce(0) { $0 + max($1.settings.passes, 1) }
        if queue[i].clock == nil {
            queue[i].clock = CutClock(passes: queue[i].passSeconds)
            if paused { queue[i].clock?.pause() }
        }
        queue[i].clock?.reached(before + pass - 1)
        queue[i].clock?.layer = layer
    }

    /// Sends the waiting jobs, one at a time; stops at the first one that fails.
    private func processQueue() async {
        guard !processing else { return }
        processing = true
        defer { processing = false }
        while !busy, !studioOpen, stopped == nil, let next = queue.first(where: { $0.status == .waiting }) {
            guard await cutJob(next) else { break }
        }
        // Studio opened during a cut: once the cut is done, the machine is free for it.
        if studioOpen, !busy { await drop() }
    }

    /// Cuts a job. False = the queue has to wait for the user (choose the machine).
    private func cutJob(_ job: Job) async -> Bool {
        busy = true
        defer { busy = false }
        let id = job.id
        defer {
            paused = false
            stopping = false
            if let cutter { Task { await cutter.clearHold() } }
        }
        // The Mac doesn't sleep in the middle of a cut (Silhouette's troubleshooting: a sleeping Mac stops the job).
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Cutting")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        do {
            if cutter == nil { state = .connecting }
            var cutter = try await connectedCutter(nil)
            await cutter.clearHold()
            display(String(localized: "Checking the machine…"), id)
            await cutter.clearTranscript()
            var info = try await cutter.info()
            // Still cutting a previous job (left in the machine's memory): wait for it to finish
            // before sending another.
            if info.status == .moving, !simulate {
                display(String(localized: "Waiting for the machine to finish the previous job…"), id)
                _ = try await cutter.waitForReady(timeout: 600)
                info = try await cutter.info()
            }
            self.info = info
            tools = await readTools(cutter)
            guard info.status != .unloaded || simulate else {
                let text = job.withMat ? String(localized: "Load the mat into the machine and try again.")
                    : String(localized: "Load the sheet into the machine and try again.")
                status(.failure(text), id)
                state = .connected
                return true
            }
            if let registration = job.logLines, registration.quad {
                betaLog = BetaLog(.quadMarks, header: betaHeader(job, registration))
                guard hardware.quadRegmarks else {
                    betaLog?.add("✕ \(info.model) doesn’t read 4 marks: not sent")
                    betaLog?.finish(failed: false)
                    betaLog = nil
                    status(.failure(String(localized: "This sheet has 4 registration marks, which only the CAMEO 5 Alpha reads. Choose 3 marks in the Page panel and print the sheet again.")), id)
                    state = .connected
                    return true
                }
            }
            #if DEBUG
            if job.logLines != nil, DebugHooks.marksFail { throw CutterError.registrationMarksNotFound("simulado") }
            // CUTLINE_SIMULATE_FAIL=1: the job stops as if the machine hadn't answered (the error's log and transcript).
            if simulate, ProcessInfo.processInfo.environment["CUTLINE_SIMULATE_FAIL"] != nil { throw CutterError.timeout }
            #endif
            if job.marksCheck, let registration = job.logLines {
                try await checkMarks(job, registration, cutter)
                await finishBetaLog(id)
                await saveTranscript()
                return true
            }
            // Kept on disk from here on, with how far the machine gets: if the cut stops (or Cutline closes), it can
            // continue from there.
            var point = job.continuing ? job.reachedPoint : nil
            if point == nil {
                if let i = queue.firstIndex(where: { $0.id == id }) { queue[i].reachedPoint = nil }
                UnfinishedCut.start(.init(name: job.name, layers: job.layers, registration: job.logLines,
                                          withMat: job.withMat, base: job.base, trackEnhancing: job.trackEnhancing,
                                          media: job.media, date: .now, cutObjects: job.cutObjects), simulated: simulate)
                if !job.skipped.isEmpty { UnfinishedCut.skip(job.skipped, simulated: simulate) }
            }
            if let i = queue.firstIndex(where: { $0.id == id }) { queue[i].sentPoint = nil }
            savedCutID = id
            // Over Bluetooth the cut takes planned breaks (`Cutter.bluetoothBreakBytes`): it connects again and goes
            // on from where the machine got, as Continue Cut, without anyone touching the mat.
            while true {
                await cutter.setSkippedPaths(queue.first { $0.id == id }?.skippedPaths ?? [])
                #if DEBUG
                // CUTLINE_BREAK_AFTER=20000: the planned break after that many bytes, also in the simulation.
                if let bytes = ProcessInfo.processInfo.environment["CUTLINE_BREAK_AFTER"].flatMap(Int.init) {
                    await cutter.setBreakAfterBytes(bytes)
                }
                #endif
                let firstStep = point?.normalized(for: job.layers) ?? CutCheckpoint(layer: 0, pass: 0, pathsDone: 0)
                do {
                    try await cutter.cut(job.layers, info: info, media: job.media, registration: job.logLines,
                                            cuttingMat: job.withMat, mat: job.base, trackEnhancing: job.trackEnhancing,
                                            studioOrder: Self.studioOrder, resume: point) { [weak self] progress in
                        if let seconds = progress.heatingSecondsLeft {
                            let text = seconds > 0
                                ? String(localized: "Heating the Heat Pen… about \(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))) left")
                                : String(localized: "Heating the Heat Pen…")
                            Task { @MainActor in self?.display(text, id) }
                            return
                        }
                        let color = progress.passCount > 1
                            ? String(localized: "color \(progress.layer) of \(progress.layerCount) — pass \(progress.pass) of \(progress.passCount)")
                            : String(localized: "color \(progress.layer) of \(progress.layerCount)")
                        // Reading the marks (up to ~40 s) comes right before the first cut (or the first one it continues).
                        let marks = job.logLines != nil && progress.layer == firstStep.layer + 1 && progress.pass == firstStep.pass + 1
                        let text = marks ? String(localized: "Reading the registration marks and cutting \(color)…") : String(localized: "Cutting \(color)…")
                        Task { @MainActor in
                            self?.reached(layer: progress.layer, pass: progress.pass, id)
                            self?.display(text, id)
                        }
                    } onSent: { [weak self] point in
                        Task { @MainActor in self?.sent(point, id) }
                    } onCheckpoint: { [weak self] point in
                        Task { @MainActor in self?.reached(point, id) }
                    }
                    break
                } catch CutterError.plannedBreak(let reachedPoint) {
                    reached(reachedPoint, id)
                    point = reachedPoint
                    (cutter, info) = try await renewBluetooth(id)
                }
            }
            status(.done, id)
            state = .sent
            UnfinishedCut.clear(simulated: simulate)
            savedCutID = nil
        } catch MachineError.choose(let list) {
            status(.waiting, id)
            state = .choose(list)
            return false
        } catch CutterError.stopped {
            // The connection is still good; the queue waits (Try Again cuts the job from the start).
            status(.stopped, id)
            state = .connected
        } catch CutterError.registrationMarksNotFound(_) {
            // The connection is still good: the notice stays on the job (and in the tips window).
            status(.marksNotFound, id)
            state = .connected
        } catch {
            status(.failure(error.localizedDescription), id)
            note("error: \(error.localizedDescription)")
            // Before `failed`, which drops the connection (and with it the transcript of what was sent).
            await finishBetaLog(id, failure: error)
            await saveTranscript(failure: error)
            await failed(error)
            return true
        }
        await finishBetaLog(id)
        await saveTranscript()
        return true
    }

    /// The planned Bluetooth break: the machine finished the paths up to the break and waits, the tool back at the
    /// origin and the mat where it is. Drops the connection, connects to the same machine again and reads it, for the
    /// cut to go on.
    private func renewBluetooth(_ id: Job.ID) async throws -> (Cutter, MachineInfo) {
        display(String(localized: "Renewing the Bluetooth connection…"), id)
        note("planned Bluetooth break: connecting again")
        renewing = true
        defer { renewing = false }
        #if DEBUG
        if simulate, let point = queue.first(where: { $0.id == id })?.reachedPoint {
            NSLog("CUTLINE_TEST break: at %ld,%ld,%ld", point.layer, point.pass, point.pathsDone)
        }
        #endif
        await cutter?.close()
        cutter = nil
        try await Task.sleep(for: .seconds(2))
        // Stop during the break: the job ends here, as Stopped (Continue Cut goes on from the break).
        if stopping { throw CutterError.stopped }
        let newOne = try await connectedCutter(current)
        await newOne.clearHold()
        if stopping { throw CutterError.stopped }
        // Paused during the break: the machine waits again before its next block.
        if paused { await newOne.pause() }
        let info = try await newOne.info()
        self.info = info
        return (newOne, info)
    }

    private func display(_ text: String, _ id: Job.ID) {
        state = .sending(text)
        status(.cutting(text), id)
    }

    private func status(_ newOne: Job.JobStatus, _ id: Job.ID) {
        if let i = queue.firstIndex(where: { $0.id == id }) { queue[i].status = newOne }
    }

    private enum MachineError: Error {
        case choose([DiscoveredCutter])
    }

    /// The current connection, or a new one: the chosen one; else the only one in range; else the last one used;
    /// else asks the user to choose.
    private func connectedCutter(_ chosen: DiscoveredCutter?) async throws -> Cutter {
        if let cutter { return cutter }
        let log: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor in self?.note(line) }
        }
        let target: DiscoveredCutter
        if let chosen {
            target = chosen
        } else {
            let list = try await discover(log: log)
            discovered = list
            #if DEBUG
            if Self.simulatedFound != nil { NSLog("CUTLINE_TEST machines: %@", list.map { "\($0.link.rawValue):\($0.name)" }.joined(separator: ", ")) }
            #endif
            if list.count == 1 {
                target = list[0]
            } else if let last = Self.last, let same = list.first(where: { $0.isSameMachine(as: last) }) {
                // The last one used, even if it's now on the other link.
                target = same
            } else {
                throw MachineError.choose(list)
            }
        }
        let newOne = simulate ? Cutter.simulated(Hardware.match(target) ?? simulatedModel, tools: Self.simulatedTools, log: log)
            : target.link == .usb ? try await Cutter.connectUSB(identifier: target.id, log: log)
            : try await Cutter.connectBluetooth(identifier: target.id, log: log)
        cutter = newOne
        current = target
        connectionTrouble = false
        #if DEBUG
        if Self.simulatedFound != nil { NSLog("CUTLINE_TEST connected: %@:%@", target.link.rawValue, target.name) }
        #endif
        if !simulate {
            Self.last = target
            MachineLinks.remember(target)
        }
        return newOne
    }

    /// Searches the cable and Bluetooth and lists every machine once (the cable and Bluetooth versions of one machine
    /// become the link Settings › Machine chooses for it). With machines only on the cable and nothing that needs
    /// Bluetooth, connects right away and Bluetooth is searched in the background, for Switch Machine.
    private func discover(log: @escaping @Sendable (String) -> Void) async throws -> [DiscoveredCutter] {
        #if DEBUG
        if let fake = Self.simulatedFound {
            return try await discover(usb: fake.usb, bluetooth: {
                try await Task.sleep(for: .seconds(1))
                if fake.bluetooth.isEmpty { throw CutterError.notFound("a Silhouette cutter") }
                return fake.bluetooth
            })
        }
        #endif
        #if DEBUG
        // CUTLINE_SIMULATE=2: two simulated machines, to see the choice.
        if simulate {
            let twoOf = ProcessInfo.processInfo.environment["CUTLINE_SIMULATE"] == "2"
            let model = simulatedModel.name.replacingOccurrences(of: "Silhouette_", with: "")
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: #"([A-Za-z])(\d)"#, with: "$1 $2", options: .regularExpression)
            let names = twoOf ? ["\(model)-0000001", "\(model)-0000002"] : ["\(model)-0000001"]
            return names.enumerated().map {
                DiscoveredCutter(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0.offset + 1)")!, name: $0.element)
            }
        }
        #endif
        return try await discover(usb: Cutter.findUSB(log: log), bluetooth: { try await Cutter.findBluetooth(log: log) })
    }

    private func discover(usb: [DiscoveredCutter],
                          bluetooth: @escaping @Sendable () async throws -> [DiscoveredCutter]) async throws -> [DiscoveredCutter] {
        bluetoothSearch?.cancel()
        // The cable answers at once; Bluetooth takes seconds (15 when nothing is in range). Waits for it only if a
        // machine may be there: none on the cable, the last one used isn't on the cable, or one is set to Bluetooth.
        let lastOnCable = Self.last.map { last in usb.contains { $0.isSameMachine(as: last) } } ?? true
        if !usb.isEmpty, lastOnCable, !MachineLinks.anyPrefersBluetooth {
            bluetoothSearch = Task { [weak self] in
                guard let found = try? await bluetooth(), !found.isEmpty, !Task.isCancelled, let self else { return }
                discovered = DiscoveredCutter.merged(usb: usb, bluetooth: found, preferred: MachineLinks.preferred)
                #if DEBUG
                if Self.simulatedFound != nil { NSLog("CUTLINE_TEST machines after Bluetooth: %@", discovered.map { "\($0.link.rawValue):\($0.name)" }.joined(separator: ", ")) }
                #endif
            }
            return usb
        }
        let found: [DiscoveredCutter]
        do {
            found = try await bluetooth()
        } catch {
            // Bluetooth off, without permission or nothing in range: the cable, if there's a machine on it.
            if usb.isEmpty { throw error }
            found = []
        }
        return DiscoveredCutter.merged(usb: usb, bluetooth: found, preferred: MachineLinks.preferred)
    }

    #if DEBUG
    /// CUTLINE_SIMULATE_FOUND="usb:Cameo 3-0000001;bluetooth:CAMEO 5-0000002": what the two searches find (with
    /// CUTLINE_SIMULATE, which connects to a simulated machine of the chosen one's model). Bluetooth answers in 1 s.
    private static let simulatedFound: (usb: [DiscoveredCutter], bluetooth: [DiscoveredCutter])? = {
        guard let text = ProcessInfo.processInfo.environment["CUTLINE_SIMULATE_FOUND"] else { return nil }
        let cutters = text.split(separator: ";").enumerated().compactMap { index, item -> DiscoveredCutter? in
            let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let link = DiscoveredCutter.Link(rawValue: parts[0]) else { return nil }
            return DiscoveredCutter(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1))!,
                                    name: parts[1], link: link)
        }
        return (cutters.filter { $0.link == .usb }, cutters.filter { $0.link == .bluetooth })
    }()
    #endif

    /// Last cutter used on this Mac (UserDefaults).
    private static var last: DiscoveredCutter? {
        get {
            UserDefaults.standard.data(forKey: "ultimaMaquina").flatMap { try? JSONDecoder().decode(DiscoveredCutter.self, from: $0) }
        }
        set {
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "ultimaMaquina")
        }
    }

    private func failed(_ error: Error) async {
        // Job errors (mat, settings, limits) keep the connection — the message stays on the queued job;
        // the others drop the connection, to connect again next time.
        let fromJob: Bool = switch error as? CutterError {
        case .mediaNotLoaded, .invalidSettings, .outOfBounds, .registrationMarksNotFound: true
        default: false
        }
        state = fromJob && cutter != nil ? .connected : .failure(error.localizedDescription)
        connectionTrouble = switch error as? CutterError {
        case .notFound, .disconnected, .timeout, .bluetoothUnavailable: true
        default: false
        }
        if !fromJob {
            await cutter?.close()
            cutter = nil
        }
    }

    // MARK: Silhouette Studio

    /// Studio and its Bluetooth (ss_bluetooth, srt_helper) live inside "Silhouette Studio.app"; the
    /// helpers have generic identifiers, so the app path counts too.
    nonisolated private static func isStudio(_ app: NSRunningApplication) -> Bool {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        let id = app.bundleIdentifier ?? ""
        return id.hasPrefix("com.silhouettesoftware.") || id.hasPrefix("com.aspexsoftware.")
            || app.bundleURL?.path.contains("/Silhouette Studio") == true
    }

    nonisolated private static var studioProcesses: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter(isStudio)
    }

    /// CUTLINE_TEST_IGNORE_STUDIO=1 pretends Studio is closed (to test the simulated send with it open).
    nonisolated private static var studioRunning: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CUTLINE_TEST_IGNORE_STUDIO"] != nil { return false }
        #endif
        return !studioProcesses.isEmpty
    }

    /// Follows Studio opening and closing while Cutline is open.
    private func watchStudio() {
        studioOpen = Self.studioRunning
        let center = NSWorkspace.shared.notificationCenter
        studioObservers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notice in
                guard let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      Self.isStudio(app) else { return }
                MainActor.assumeIsolated { self?.studioChanged() }
            }
        }
    }

    private func studioChanged() {
        let opened = Self.studioRunning
        guard opened != studioOpen else { return }
        studioOpen = opened
        if opened {
            // Idle, the machine goes to Studio; cutting, the cut finishes first (in `processQueue`).
            if cutter != nil { connectAfterStudio = true }
            if !busy { Task { await drop() } }
        } else if connectAfterStudio || pending > 0 {
            connectAfterStudio = false
            // Studio's Bluetooth takes a moment to release the machine.
            Task {
                try? await Task.sleep(for: .seconds(2))
                await connect()
            }
        }
    }

    /// Closes the connection so Studio can use the machine.
    private func drop() async {
        guard cutter != nil else { return }
        await cutter?.close()
        cutter = nil
        info = nil
        state = .disconnected
    }

    /// "Quit Silhouette Studio" button: asks it to quit, like its ⌘Q (if something is unsaved, Studio
    /// itself asks). The helpers quit along; if one is left behind, a second click closes it.
    func quitStudio() {
        let processes = Self.studioProcesses
        let mainOnes = processes.filter { !($0.bundleURL?.path.contains(".app/Contents/") ?? false) }
        for app in mainOnes.isEmpty ? processes : mainOnes { app.terminate() }
    }

    /// The tools in the holders (nil where the machine can't tell). CUTLINE_SIMULATE_TOOLS=2,8 pretends an answer.
    private func readTools(_ cutter: Cutter) async -> String? {
        #if DEBUG
        if simulate { return Self.simulatedTools }
        #endif
        return try? await cutter.toolSetup()
    }

    /// What the simulated machine says is in its holders (CUTLINE_SIMULATE_TOOLS, debug build only).
    private static var simulatedTools: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["CUTLINE_SIMULATE_TOOLS"]
        #else
        nil
        #endif
    }

    private func note(_ line: String) {
        betaLog?.add(line)
        logLines.append(line)
        if logLines.count > 300 { logLines.removeFirst(logLines.count - 300) }
    }

    /// Transcript of the commands sent, in ~/Library/Logs/Cutline (like the test's logs/*.gpgl).
    /// Print & Cut always goes in Silhouette Studio's order (CutlineKit `cut(studioOrder:)`): the work area set to the area
    /// between the marks right after they are read is what makes the machine fit the cut to the marks it measured. Without
    /// it, a sheet printed at 91 % (fit to page) was cut at the file's size, off the art; with it, the same sheet cut right on
    /// the Portrait 4 (08/11/2026). The driver keeps the old order as its default, the one checked against the Python driver.
    static let studioOrder = true

    /// ~/Library/Logs/Cutline: the transcripts, the errors and the detailed logs.
    static var logsFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Cutline") }
    /// Settings › Machine › Logs (off by default): the driver's messages saved after every cut, not only on errors.
    /// Local only, never sent: unlike the beta logs (Beta.swift), they cover every cut and stay on the Mac.
    static let detailedLogsKey = "detailedLogs"

    /// Register Marks: the machine reads the marks and points at them without cutting. The timeline goes next to the
    /// transcripts, to compare with a video of the machine.
    private func checkMarks(_ job: Job, _ registration: Cutter.Registration, _ cutter: Cutter) async throws {
        let id = job.id
        let (events, error) = await cutter.checkMarks(registration, media: job.media, cuttingMat: job.withMat, mat: job.base,
                                                      studioOrder: Self.studioOrder) { [weak self] step in
            let text = switch step {
            case .reading: String(localized: "Reading the registration marks…")
            case .pointing(.square) where registration.quad: String(localized: "Moving to the top-left corner mark…")
            case .pointing(.bottomRight) where registration.quad: String(localized: "Moving to the bottom-right corner mark…")
            case .pointing(.squareAgain) where registration.quad: String(localized: "Moving to the top-left corner mark again…")
            case .pointing(.square): String(localized: "Moving to the square…")
            case .pointing(.topRight): String(localized: "Moving to the top-right corner mark…")
            case .pointing(.bottomRight): String(localized: "Moving to the bottom-right corner (no mark)…")
            case .pointing(.bottomLeft): String(localized: "Moving to the bottom-left corner mark…")
            case .pointing(.squareAgain): String(localized: "Moving to the square again…")
            case .returning: String(localized: "Going back to the start…")
            }
            Task { @MainActor in self?.display(text, id) }
        }
        saveTimeline(events)
        if let error { throw error }
        status(.done, id)
        state = .connected
    }

    /// The marks check's timeline, one line per event: seconds from the start, the Mac's clock, what was sent (→),
    /// received (←) or noted (#).
    private func saveTimeline(_ events: [MarksCheckEvent]) {
        guard !events.isEmpty else { return }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Cutline")
        let format = DateFormatter()
        format.dateFormat = "yyyyMMdd-HHmmss"
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss.SSS"
        let name = format.string(from: Date()) + (simulate ? "-simulado" : "") + "-register-marks.txt"
        var lines = ["Cutline \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · Register Marks",
                     "seconds from the start · the Mac's clock · → sent to the machine, ← received, # notes", ""]
        lines += events.map { String(format: "%9.3f s   ", $0.seconds) + clock.string(from: $0.date) + "   " + $0.text }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
    }

    /// Ends the beta log of the job (if it has one): the setup commands that were sent (→), without the cut's paths
    /// (only how many), and whether it failed. Then it is saved and, with sending on, sent.
    private func finishBetaLog(_ id: Job.ID, failure: Error? = nil) async {
        guard let log = betaLog else { return }
        // The driver's last messages come in tasks of their own.
        for _ in 0..<5 { await Task.yield() }
        betaLog = nil
        if let cutter {
            // A path command can come right after a status query (ESC 5) in the same piece.
            let isPath = { (piece: Substring) in
                let command = piece.drop { $0.asciiValue.map { $0 < 0x20 } ?? false }
                return command.hasPrefix("M") || command.hasPrefix("D") || command.hasPrefix("BZ")
            }
            let commands = String(decoding: await cutter.transcript, as: UTF8.self).split(separator: "\u{03}")
            let setup = commands.filter { !isPath($0) }
            log.add("→ " + setup.prefix(120).map { Cutter.printable(Data($0.utf8)) }.joined(separator: " ")
                    + (setup.count > 120 ? " … (\(setup.count - 120) more)" : ""))
            log.add("\(commands.count - setup.count) path commands sent (not kept)")
        }
        let status = queue.first { $0.id == id }?.status
        if let failure { log.add("✕ \(failure.localizedDescription) (\(String(describing: failure)))") }
        switch status {
        case .marksNotFound: log.add("✕ the machine didn’t find the marks")
        case .stopped: log.add("stopped by the person")
        case .failure(let text) where failure == nil: log.add("✕ \(text)")
        default: break
        }
        log.finish(failed: failure != nil || status == .marksNotFound || { if case .failure = status { true } else { false } }())
    }

    /// The beta log's first lines: the machine, the connection and the marks, with no names.
    private func betaHeader(_ job: Job, _ registration: Cutter.Registration) -> [String] {
        let number = { (v: Double) in v.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))) }
        let link = current.map { $0.link == .usb ? "USB" : "Bluetooth" } ?? "?"
        return ["\(info?.model ?? "?") · \(info?.firmware ?? "?") · \(link)",
                "Sheet \(number(job.media.width)) × \(number(job.media.height)) mm · \(job.withMat ? "mat \(job.base?.rawValue ?? "default")" : "no mat")",
                "Marks area \(number(registration.width)) × \(number(registration.length)) mm from x \(number(registration.originX)), "
                    + "y \(number(registration.originY)) · corner marks \(number(registration.markLength)) mm, lines \(number(registration.markThickness)) mm"
                    + (job.marksCheck ? " · Register Marks" : "")]
    }

    /// With `failure`, the job stopped on an error: the transcript gets "-failed" and, beside it, a .txt with the error and
    /// the driver's messages (until now they only lived in memory, in Help › Report a Problem).
    private func saveTranscript(failure: Error? = nil) async {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Cutline")
        let format = DateFormatter()
        format.dateFormat = "yyyyMMdd-HHmmss"
        let base = format.string(from: Date()) + (simulate ? "-simulado" : "") + (failure == nil ? "" : "-failed")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let failure {
            let connection = current.map { "\($0.name) · \($0.link == .usb ? "USB" : "Bluetooth")" } ?? "?"
            let text = ["Error: \(failure.localizedDescription) (\(String(describing: failure)))",
                        "Machine: \(connection)", "", "Driver messages:"] + logLines
            try? Data((text.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: base + ".txt"))
        } else if UserDefaults.standard.bool(forKey: Self.detailedLogsKey), !logLines.isEmpty {
            let connection = current.map { "\($0.name) · \($0.link == .usb ? "USB" : "Bluetooth")" } ?? "?"
            let text = ["Machine: \(connection)", "", "Driver messages:"] + logLines
            try? Data((text.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: base + ".txt"))
        }
        guard let cutter else { return }
        let payload = await cutter.transcript
        guard !payload.isEmpty else { return }
        try? payload.write(to: folder.appending(path: base + ".gpgl"))
    }
}

extension Job {
    var inProgress: Bool { if case .cutting = status { true } else { false } }
}
