// Silhouette cutter: status, configuration (setup) and sending the paths (plot).
// Port of the SilhouetteCameo class from Graphtec.py (inkscape-silhouette, GPLv2). The order and content
// of the commands are the same as the Python driver's — the tests compare the transcripts byte by byte.
import CoreGraphics
import Foundation

public actor Cutter {
    public enum Status: Sendable, Equatable, CustomStringConvertible {
        case ready, moving, unloaded
        /// The machine didn't answer the status request.
        case noResponse
        case other(String)

        public var description: String {
            switch self {
            case .ready: "ready"
            case .moving: "moving"
            case .unloaded: "unloaded"
            case .noResponse: "no response"
            case .other(let raw): raw
            }
        }
    }

    /// Where the media stops at the end: below the drawing or back at the origin.
    public enum EndPosition: Sendable { case below, start }

    /// Registration marks (Print & Cut), in mm. `origin` = the square's outer corner;
    /// `width`/`length` = distance to the corner marks' outer corner.
    public struct Registration: Sendable, Equatable, Codable {
        public var originX: Double
        public var originY: Double
        public var width: Double
        public var length: Double
        /// Automatic search by the sensor (TB123, or TB124 with 4 marks); false = manual positioning (TB23).
        public var search: Bool
        /// 4 marks: a 4th corner mark, bottom right (only machines with `quadRegmarks`: CAMEO 5 Alpha, Pro MK II).
        public var quad: Bool
        /// Length of the corner marks and width of the printed marks (TB51/TB53).
        public var markLength: Double
        public var markThickness: Double

        public init(originX: Double = 15, originY: Double = 20, width: Double = 180, length: Double = 230,
                    search: Bool = true, quad: Bool = false, markLength: Double = 20, markThickness: Double = 0.5) {
            self.originX = originX
            self.originY = originY
            self.width = width
            self.length = length
            self.search = search
            self.quad = quad
            self.markLength = markLength
            self.markThickness = markThickness
        }
    }

    public struct SetupOptions: Sendable {
        /// Media code of the old protocol (300 = "Custom": uses only the values below).
        public var media: Int? = 300
        public var speed: Int?
        public var pressure: Int?
        public var toolholder = 1
        public var pen = false
        public var cuttingMat: CuttingMat?
        public var sharpenCorners = false
        public var sharpenCornersStart = 0.1
        public var sharpenCornersEnd = 0.1
        public var autoblade = false
        public var depth: Int?
        public var swClipping = true
        public var clipFuzz = 0.05
        public var trackEnhancing: Bool? = false
        public var bladeDiameter = 0.9
        public var landscape: Bool? = false
        public var leftAligned: Bool?
        public var mediaWidth = 210.0
        public var mediaHeight = 297.0
        /// From the 2nd configuration of the same job on: only resends speed/force/blade.
        public var skipInit = false
        /// False: only the init and the mat, without the tool (the Studio order sends it after reading the marks).
        public var toolSettings = true

        public init() {}
    }

    public struct PlotOptions: Sendable {
        public var mediaWidth = 210.0
        public var mediaHeight = 297.0
        public var marginTop: Double?
        public var marginLeft: Double?
        public var offset = CGPoint.zero
        public var endPaperOffset = 0.0
        public var endPosition = EndPosition.below
        public var registration: Registration?
        public var skipInit = false
        /// Don't go back to the origin at the end (extra passes and Print & Cut).
        public var skipReset = false
        /// Print & Cut as Silhouette Studio sends it (seen in the commands a `.studio3` keeps, 08/11/2026): after the marks are
        /// found, `TB99` and the work area set to the area between the marks (`\0,0`, `Z<length>,<width>`); at the end,
        /// `TB0` before going back to the origin.
        public var studioRegistration = false

        public init() {}
    }

    /// Box of the points sent (mm, before clipping to the media area).
    public struct BoundingBox: Sendable, Equatable {
        public var minX: Double?
        public var minY: Double?
        public var maxX: Double?
        public var maxY: Double?
        public var count = 0

        mutating func extend(_ x: Double, _ y: Double) {
            if minX.map({ x < $0 }) ?? true { minX = x }
            if maxX.map({ x > $0 }) ?? true { maxX = x }
            if maxY.map({ y > $0 }) ?? true { maxY = y }
            if minY.map({ y < $0 }) ?? true { minY = y }
        }
    }

    struct Clip {
        let minX, minY, maxX, maxY: Double
    }

    static let toolEmpty = 0
    static let toolAutoblade = 2

    public private(set) var hardware: Hardware
    public let transport: any CutterTransport
    public let isSimulated: Bool
    private var leftAligned: Bool
    private var swClipping = true
    private var clipFuzz = 0.05
    private var recording: Data?
    /// While a marks check runs: every write and read, timed (MarksCheck.swift).
    var timeline: MarksTimeline?
    /// Pause, resume or stop asked during a job. The loop that sends the job sends it, between two writes, so only one
    /// thing writes to the link at a time (`serviceHold`).
    private var hold: Hold?
    private enum Hold { case pause, resume, stop }
    /// Stop was asked: nothing else is sent until the next job (`clearHold`).
    private var stopping = false
    /// The machine is paused (it got `GPGL.pause`): the blade is up and it waits.
    public private(set) var isPaused = false
    /// The paths of the job being cut to leave out (Skip): they can change during the cut, block by block.
    var skippedPaths: Set<PathKey> = []

    /// The paths to leave out of the job being cut, or of the next one (Skip).
    public func setSkippedPaths(_ paths: Set<PathKey>) { skippedPaths = paths }

    /// On 07/12/2026 the owner's Portrait 4 (firmware 1.05) stopped answering over Bluetooth three times, after
    /// 266,878, 266,820 and 219,896 bytes of commands on the connection (status requests left out, jobs of 10 to 25
    /// minutes), and then stopped advertising until its power supply was unplugged long enough to drain. The limit
    /// isn't fixed, so over Bluetooth the job takes a planned break well before the lowest one: between two paths,
    /// with the machine idle and the tool back at the origin (`returnToOrigin`), `cut` throws
    /// `CutterError.plannedBreak` and the app connects again and goes on from that point (Machine.swift).
    public static let bluetoothBreakBytes = 100_000
    /// Bytes sent on this connection, status requests left out (a new connection is a new `Cutter`).
    public private(set) var bytesSent = 0
    /// The planned break: nil = none (the cable and the simulation, unless a test sets it).
    public private(set) var breakAfterBytes: Int?
    public func setBreakAfterBytes(_ bytes: Int?) { breakAfterBytes = bytes }
    /// The planned break is due: the next block ends at a path's end, and the job stops after it.
    private var breakDue: Bool { breakAfterBytes.map { bytesSent >= $0 } ?? false }
    /// Thrown between two blocks when the planned break is due; `cut` turns it into `CutterError.plannedBreak`.
    struct PlannedBreak: Error {}
    let log: @Sendable (String) -> Void

    /// Everything that was sent (commands and queries), like the Python driver's `cmdfile`.
    public var transcript: Data { recording ?? Data() }

    /// Restarts the transcript (one file per job).
    public func clearTranscript() {
        if recording != nil { recording = Data() }
    }

    public init(transport: any CutterTransport, hardware: Hardware, recordTranscript: Bool = true,
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        let simulated = transport is SimulatedTransport
        self.transport = transport
        self.hardware = hardware
        self.isSimulated = simulated
        self.leftAligned = simulated || hardware.widthMM != nil
        self.recording = recordTranscript ? Data() : nil
        self.breakAfterBytes = transport is BLETransport ? Self.bluetoothBreakBytes : nil
        self.log = log
    }

    /// No machine: records the commands that would be sent. `tools`: what it says is in the holders ("2,4").
    public static func simulated(_ hardware: Hardware, tools: String? = nil,
                                 log: @escaping @Sendable (String) -> Void = { _ in }) -> Cutter {
        Cutter(transport: SimulatedTransport(tools: tools), hardware: hardware, log: log)
    }

    /// Looks for cutters in range, without connecting (for the user to choose when there's more than one).
    public static func findBluetooth(timeout: TimeInterval = 15,
                                     log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [DiscoveredCutter] {
        try await BLETransport.discover(timeout: timeout, log: log)
    }

    /// Looks for the cutter by its advertised name (or one already found, by `identifier`), connects
    /// and identifies the model by the firmware (FG).
    public static func connectBluetooth(name: String? = nil, identifier: UUID? = nil, timeout: TimeInterval = 20,
                                        attempts: Int = 2, recordTranscript: Bool = true,
                                        log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Cutter {
        var attempt = 1
        while true {
            do {
                let transport = try await BLETransport.connect(name: name, identifier: identifier,
                                                               timeout: timeout, log: log)
                let cutter = Cutter(transport: transport, hardware: .unknown("Unknown Bluetooth LE Graphtec device"),
                                    recordTranscript: recordTranscript, log: log)
                await cutter.identify()
                return cutter
            } catch {
                // The connection sometimes drops during the handshake; another attempt fixes it.
                guard attempt < attempts, (error as? CutterError).map(Self.isRetryable) ?? true else { throw error }
                log("Bluetooth failed (\(error.localizedDescription)); trying again…")
                attempt += 1
                try await Task.sleep(for: .seconds(2))
            }
        }
    }

    private static func isRetryable(_ error: CutterError) -> Bool {
        switch error {
        case .bluetoothUnavailable, .ambiguous: false
        default: true
        }
    }

    /// Cutters on the USB cable now (the search is immediate and needs no permission).
    public static func findUSB(log: @escaping @Sendable (String) -> Void = { _ in }) -> [DiscoveredCutter] {
        USBTransport.discover(log: log)
    }

    /// Connects over the USB cable (the one chosen in a search, by `identifier`, or the only one plugged in). The model comes from
    /// the USB product id, as in the Python driver.
    public static func connectUSB(identifier: UUID? = nil, recordTranscript: Bool = true,
                                  log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Cutter {
        let transport = try await USBTransport.connect(identifier: identifier, log: log)
        let cutter = Cutter(transport: transport, hardware: transport.hardware, recordTranscript: recordTranscript, log: log)
        await cutter.identify(known: transport.hardware)
        return cutter
    }

    /// Reads the firmware (FG) and, without `known`, deduces the model from it.
    private func identify(known: Hardware? = nil) async {
        var model: String?
        do { model = try await firmwareVersion() } catch { log("Couldn’t read the firmware: \(error.localizedDescription)") }
        if let found = known ?? Hardware.match(firmware: model) {
            hardware = found
            leftAligned = found.widthMM != nil
            log("\(found.name) (firmware '\(model ?? "")') connected at \(transport.location)")
        } else {
            let detail = model.map { " (\($0.trimmingCharacters(in: .whitespaces)))" } ?? ""
            hardware = .unknown("Unknown Bluetooth LE Graphtec device" + detail)
            log("Unrecognized device (firmware '\(model ?? "None")') at \(transport.location)")
        }
    }

    public func close() async {
        await transport.close()
    }

    // MARK: Input and output

    func write(_ data: Data, isQuery: Bool = false, timeout: TimeInterval = 10) async throws {
        recording?.append(data)
        if !isSimulated, let stale = try? await transport.read(maxLength: 64, timeout: 0.01), !stale.isEmpty {
            log("response before sending \(Self.printable(data)): \(Self.printable(stale))")
            timeline?.add("← " + Self.printable(stale) + " (arrived before the next command)")
        }
        timeline?.add("→ " + Self.printable(data))
        if data != Data([GPGL.esc, GPGL.enq]) { bytesSent += data.count }
        do {
            try await transport.write(data, timeout: timeout)
        } catch let error as CutterError {
            throw error
        } catch {
            throw CutterError.writeFailed("\(data.count) bytes: \(error.localizedDescription)")
        }
    }

    func send(_ commands: [String], isQuery: Bool = false, timeout: TimeInterval = 10) async throws {
        try await write(GPGL.delimit(commands), isQuery: isQuery, timeout: timeout)
    }

    func send(_ command: String, isQuery: Bool = false, timeout: TimeInterval = 10) async throws {
        try await send([command], isQuery: isQuery, timeout: timeout)
    }

    func sendEscape(_ code: UInt8, isQuery: Bool = false, timeout: TimeInterval = 10) async throws {
        try await write(Data([GPGL.esc, code]), isQuery: isQuery, timeout: timeout)
    }

    // Over Bluetooth, the cut used to ask the machine for its status every 0.05 s (the rhythm of the Python driver, made
    // for USB): about 22 writes a second for the whole job. On 07/12/2026 a Portrait 4 stopped confirming one of them
    // twice in the middle of a cut, and the 10 s limit dropped the job. Over Bluetooth the status is asked less often,
    // and a write during the job (a block or a status request) waits longer before giving up: a machine that takes a
    // while to confirm doesn't lose the job.
    private var overBluetooth: Bool { transport is BLETransport }
    /// How often the status is asked while the machine cuts a block.
    var blockPollInterval: TimeInterval { overBluetooth ? 0.2 : 0.05 }
    /// How long a write during the job waits for the machine to confirm it.
    var jobWriteTimeout: TimeInterval { overBluetooth ? 60 : 10 }

    func read(maxLength: Int = 64, timeout: TimeInterval = 5) async throws -> Data {
        guard timeline != nil else { return try await transport.read(maxLength: maxLength, timeout: timeout) }
        do {
            let data = try await transport.read(maxLength: maxLength, timeout: timeout)
            timeline?.add("← " + Self.printable(data))
            return data
        } catch {
            timeline?.add("← nothing (\(error.localizedDescription))")
            throw error
        }
    }

    /// Sends a query and returns the response without the ETX (nil if nothing comes).
    func query(_ command: String, txTimeout: TimeInterval = 10, rxTimeout: TimeInterval = 1) async throws -> String? {
        try await send(command, isQuery: true, timeout: txTimeout)
        guard let response = try? await read(timeout: rxTimeout), response.count > 1 else { return nil }
        return String(decoding: response.dropLast(), as: UTF8.self)
    }

    /// Long commands go in blocks of up to 1 KB (like Silhouette Studio), cut at the last ETX,
    /// waiting for the machine to be ready after each block. `onBlock` gets how many commands the machine finished:
    /// those of every block it said it is ready after.
    func safeWrite(_ data: Data, onBlock: ((Int) -> Void)? = nil) async throws {
        let bytes = [UInt8](data)
        var start = 0
        var finished = 0
        try await sendBlocks(hasMore: { start < bytes.count }, next: {
            let end = min(start + 1024, bytes.count)
            guard let lastETX = bytes[start..<end].lastIndex(of: GPGL.etx) else {
                throw CutterError.writeFailed("command larger than 1 KB")
            }
            defer { start = lastETX + 1 }
            return Data(bytes[start...lastETX])
        }, finished: { block in
            finished += block.count { $0 == GPGL.etx }
            onBlock?(finished)
        })
    }

    /// The paths' commands (`plotCommandsAndEnds`) in blocks like `safeWrite`, path by path: each block leaves out the
    /// paths `isSkipped` says to skip, asked right before it is put together (Skip during a cut). A path already started
    /// is always finished. `onPathsSent`: how many paths, from the first, the machine has received (the last one maybe in
    /// part); `onPathsDone`: how many it finished (a skipped one counts as finished).
    func safeSendPaths(_ commands: [String], ends: [Int], isSkipped: (Int) -> Bool,
                       onPathsSent: ((Int) -> Void)? = nil, onPathsDone: ((Int) -> Void)? = nil) async throws {
        let encoded = commands.map { Data($0.utf8) + [GPGL.etx] }
        // The path each command belongs to.
        let owner: [Int] = {
            var owner = [Int](repeating: max(ends.count - 1, 0), count: encoded.count)
            var first = 0
            for (p, end) in ends.enumerated() {
                for c in first..<max(first, end) { owner[c] = p }
                first = max(first, end)
            }
            return owner
        }()
        var cursor = 0
        var started = -1
        var lastEnd = 0
        try await sendBlocks(hasMore: { cursor < encoded.count }, next: {
            var block = Data()
            while cursor < encoded.count {
                // Past the paths to skip that haven't started.
                if owner[cursor] > started, isSkipped(owner[cursor]) {
                    cursor = ends[owner[cursor]]
                    continue
                }
                let command = encoded[cursor]
                if command.count > 1024 { throw CutterError.writeFailed("command larger than 1 KB") }
                if !block.isEmpty, block.count + command.count > 1024 { break }
                // The planned break is due: the block ends where a path ends, so it can stop after it.
                if !block.isEmpty, breakDue, owner[cursor] > started { break }
                block += command
                started = max(started, owner[cursor])
                cursor += 1
                lastEnd = cursor
            }
            guard !block.isEmpty else { return nil }
            onPathsSent?(started + 1)
            return block
        }, finished: { _ in
            // The machine cuts the blocks in order: ready after this one, it finished every command sent so far, and
            // the paths to skip right after them count as finished too.
            var through = lastEnd
            while through < encoded.count, owner[through] > started, isSkipped(owner[through]) {
                through = ends[owner[through]]
            }
            onPathsDone?(ends.firstIndex { $0 > through } ?? ends.count)
            // The planned break, only between two paths (a path cut again from its start would cut over itself).
            if breakDue, through < encoded.count, owner[through] > started {
                log("Planned Bluetooth break after \(bytesSent) bytes on this connection")
                throw PlannedBreak()
            }
        })
    }

    /// Sends the blocks `next` makes, one at a time, waiting for the machine to be ready after each (`finished` gets the
    /// ones it says it is ready after). Pause, resume and stop are dealt with before each block.
    private func sendBlocks(hasMore: () -> Bool, next: () throws -> Data?, finished: (Data) throws -> Void) async throws {
        while hasMore() {
            try await serviceHold()
            #if DEBUG
            // CUTLINE_SIMULATE_SLOW=0.5: the simulated machine takes that long per block (to see Pause and Stop).
            if isSimulated, let seconds = ProcessInfo.processInfo.environment["CUTLINE_SIMULATE_SLOW"].flatMap(Double.init) {
                try await nap(seconds)
                try await serviceHold()
            }
            #endif
            guard let block = try next() else { return }
            try await write(block, timeout: jobWriteTimeout)
            let state = try await waitForReady(timeout: 120, pollInterval: blockPollInterval)
            #if DEBUG
            // CUTLINE_SIMULATE_DROP=3: the simulated machine drops the connection after its third block, once per
            // launch (to see Resume).
            if isSimulated, let limit = ProcessInfo.processInfo.environment["CUTLINE_SIMULATE_DROP"].flatMap(Int.init),
               !Self.simulatedDropDone {
                Self.simulatedBlocks += 1
                if Self.simulatedBlocks >= limit {
                    Self.simulatedDropDone = true
                    log("simulated: the connection dropped after block \(Self.simulatedBlocks)")
                    throw CutterError.timeout
                }
            }
            #endif
            // A block counts as cut only once the machine says it is ready (it cuts the blocks in order).
            if state == .ready { try finished(block) }
        }
    }

    #if DEBUG
    nonisolated(unsafe) static var simulatedBlocks = 0
    nonisolated(unsafe) static var simulatedDropDone = false
    #endif

    func safeSend(_ commands: [String], onBlock: ((Int) -> Void)? = nil) async throws {
        let data = GPGL.delimit(commands)
        guard !data.isEmpty else { return }
        try await safeWrite(data, onBlock: onBlock)
    }

    public static func printable(_ data: Data) -> String {
        data.map { byte in
            switch byte {
            case GPGL.etx: "␃"
            case GPGL.esc: "␛"
            case 0x20..<0x7F: String(UnicodeScalar(byte))
            default: String(format: "\\x%02x", byte)
            }
        }.joined()
    }

    // MARK: Consultas

    public func status() async throws -> Status {
        try await sendEscape(GPGL.enq, isQuery: true, timeout: jobWriteTimeout)
        let response: Data
        do {
            response = try await read(timeout: 5)
        } catch CutterError.timeout {
            log("no response to the status request")
            return .noResponse
        }
        guard response.last == GPGL.etx else { throw CutterError.badResponse(Self.printable(response)) }
        let body = String(decoding: response.dropLast(), as: UTF8.self)
        switch body {
        case "0": return .ready
        case "1": return .moving
        case "2": return .unloaded
        default: return .other(body)
        }
    }

    public func firmwareVersion() async throws -> String? {
        try await query("FG", rxTimeout: 10)
    }

    /// Installed tools (Cameo 4 onward only), e.g. "2,0".
    public func toolSetup() async throws -> String? {
        guard hardware.isCameo4Line else { return nil }
        try await sendEscape(GPGL.nak, isQuery: true)
        guard let response = try? await read(timeout: 1), response.count > 1 else { return nil }
        return String(decoding: response.dropLast(), as: UTF8.self)
    }

    /// Waits for the machine to be ready. A pause (from Cutline or the machine's own button: status 3) doesn't count
    /// towards the timeout, and a pause or stop asked meanwhile is sent here (`serviceHold`).
    @discardableResult
    public func waitForReady(timeout: TimeInterval = 30, pollInterval: TimeInterval = 2) async throws -> Status {
        try await serviceHold()
        var state = try await status()
        if isSimulated { return state }
        let polls = Int(timeout / pollInterval)
        var poll = 1
        while poll < polls, state != .ready {
            if state == .unloaded, poll == 1 { log("load the mat…") }
            try await nap(pollInterval)
            try await serviceHold()
            state = try await status()
            if state != Self.pausedStatus { poll += 1 }
        }
        return state
    }

    // MARK: Pause and stop

    /// What the machine answers to the status request while paused (Silhouette Studio's spec).
    static let pausedStatus = Status.other("3")
    /// What it answers right after a cancel, while it stops.
    static let cancellingStatus = Status.other("4")

    /// Pauses the job in progress (only where `Hardware.canPause`): the machine raises the blade and waits.
    public func pause() {
        guard hardware.canPause, !stopping else { return }
        hold = .pause
    }

    public func resume() {
        guard !stopping else { return }
        hold = .resume
    }

    /// Stops the job in progress: the machine cancels it (where it can) and nothing else is sent; `cut` throws
    /// `CutterError.stopped`.
    public func stop() {
        stopping = true
        hold = .stop
    }

    /// A new job: forgets a pause or stop left from the previous one.
    public func clearHold() {
        hold = nil
        stopping = false
        isPaused = false
    }

    /// Sends the pause, resume or cancel that was asked; while paused, waits here without sending anything else.
    func serviceHold() async throws {
        while true {
            if let asked = hold {
                hold = nil
                switch asked {
                case .pause where !isPaused:
                    try await sendEscape(GPGL.pause)
                    isPaused = true
                    log("Paused")
                case .resume where isPaused:
                    try await sendEscape(GPGL.resume)
                    isPaused = false
                    log("Resumed")
                case .stop:
                    if hardware.canPause {
                        try await sendEscape(GPGL.cancel)
                        // The machine answers 4 (cancelling) for a moment: the next job waits for it to finish.
                        if !isSimulated {
                            var polls = 0
                            while polls < 50, try await status() == Self.cancellingStatus {
                                try await Task.sleep(for: .milliseconds(200))
                                polls += 1
                            }
                        }
                    }
                    isPaused = false
                    log("Stopped")
                    throw CutterError.stopped
                default:
                    break
                }
            }
            if stopping { throw CutterError.stopped }
            guard isPaused else { return }
            try await nap(0.1)
        }
    }

    /// Sleeps, waking up early when a pause, resume or stop is asked.
    private func nap(_ seconds: TimeInterval) async throws {
        var left = seconds
        while left > 0, hold == nil {
            let step = min(left, 0.1)
            try await Task.sleep(for: .seconds(step))
            left -= step
        }
    }

    // MARK: Configuration

    func initialize() async throws {
        try await sendEscape(GPGL.eot)
        let version = try await firmwareVersion()
        log("Firmware version: '\(version ?? "None")'")
        if hardware.isCameo3On {
            // Calibration of the marks sensor and the rollers (Studio asks too).
            if let response = try await query("TB71") { log("TB71: '\(response)'") }
            if let response = try await query("FA") { log("FA: '\(response)'") }
        }
        if hardware.isCameo3, let response = try await query("TC") { log("TC: '\(response)'") }
    }

    func setBoundary(top: Int, left: Int, bottom: Int, right: Int) async throws {
        try await send(["\\\(top),\(left)", "Z\(bottom),\(right)"])
    }

    /// Cutting mat (Cameo 3 onward only).
    func setCuttingMat(_ mat: CuttingMat?, mediaWidth: Double, mediaHeight: Double) async throws {
        guard hardware.isCameo3On else { return }
        let mat = (mat ?? CuttingMat.none).resolved(for: hardware)
        try await send("TG" + mat.code)
        // FN0 = reset; TB50,0 = modo retrato
        try await send(["FN0", "TB50,0"])
        if let size = mat.sizeInches {
            try await setBoundary(top: 0, left: 0, bottom: GPGL.su(inch: size.length), right: GPGL.su(inch: size.width))
        } else {
            try await setBoundary(top: 0, left: 0, bottom: GPGL.su(mm: hardware.lengthMM ?? mediaHeight),
                                  right: GPGL.su(mm: hardware.widthMM ?? mediaWidth))
        }
    }

    public func setup(_ options: SetupOptions) async throws {
        let o = options
        if let leftAligned = o.leftAligned { self.leftAligned = leftAligned }

        if !o.skipInit {
            try await initialize()
            try await setCuttingMat(o.cuttingMat, mediaWidth: o.mediaWidth, mediaHeight: o.mediaHeight)
        }
        if let media = o.media, !hardware.isCameo3On, !o.skipInit {
            try await send("FW\(media < 100 || media > 300 ? 300 : media)")
        }

        // Force, speed, corners and the AutoBlade depth. With the Studio order (Print & Cut) they go after the marks are
        // read, in a second setup (`toolSettings`).
        if o.toolSettings { try await sendToolSettings(o) }

        swClipping = o.swClipping
        clipFuzz = o.clipFuzz

        // Track enhancing: rollers 3× forward and back (needs force ≥ 19).
        if let trackEnhancing = o.trackEnhancing, !o.skipInit {
            if trackEnhancing {
                try await send("FY0")
            } else if !hardware.isCameo3On {
                try await send("FY1")
            }
        }

        if !o.skipInit, !hardware.isCameo3On {
            if let landscape = o.landscape { try await send(["FN0", landscape ? "TB50,1" : "TB50,0"]) }
            // Don't lift the tool between paths.
            try await send("FE0,0")
        }
    }

    /// The tool part of the setup: holder, force, speed, corners, blade offset and the AutoBlade depth.
    private func sendToolSettings(_ o: SetupOptions) async throws {
        let tool = Tool(holder: o.toolholder)
        let currentTool: Int? = try await toolSetup().flatMap { setup in
            let parts = setup.split(separator: ",", omittingEmptySubsequences: false)
            guard o.toolholder - 1 < parts.count else { return nil }
            return Int(parts[o.toolholder - 1].trimmingCharacters(in: .whitespaces))
        }
        if hardware.hasTwoTools { try await send(tool.select) }
        log("tool holder: \(o.toolholder)")
        // The blade the machine says it has: a Kraft Blade is cut with its own offset, as in Studio.
        let blade = o.pen ? nil : currentTool.flatMap { CutterBlade(code: $0, holder: o.toolholder) }
        let bladeDiameter = blade?.offsetMM ?? o.bladeDiameter
        if let blade { log("blade in the holder: \(blade.logName)") }

        // Sharp corners: start and end go in tenths of a millimeter, not in SU.
        let sharpen = o.pen
            ? tool.sharpenCorners(start: 0, end: 0)
            : tool.sharpenCorners(start: Int((o.sharpenCornersStart + 0.05) * 10.0),
                                  end: Int((o.sharpenCornersEnd + 0.05) * 10.0))

        if hardware.isCameo4Line {
            // The Cameo 4 receives force, acceleration and offset twice (reproducing Studio).
            if let pressure = o.pressure {
                let value = min(pressure, hardware.maxPressure ?? 33)
                try await send(tool.pressure(value))
                log("force: \(value)")
                try await send(GPGL.acceleration(0))
            }
            if let speed = o.speed {
                let value = max(1, min(30, speed))
                try await send(tool.speed(value))
                log("speed: \(value)")
            }
            try await send(tool.cutterOffset(xmm: 0, ymm: 0.05))
            try await send(tool.lift(o.sharpenCorners))
            try await send(sharpen)
            if let pressure = o.pressure {
                let value = max(1, min(33, pressure))
                try await send(tool.pressure(value))
                try await send(GPGL.acceleration(3))
            }
            try await send(tool.cutterOffset(xmm: o.pen ? 0 : bladeDiameter, ymm: 0.05))
        } else {
            if let speed = o.speed {
                let value = max(1, min(10, speed))
                try await send(hardware.isCameo3 ? tool.speed(value) : "!\(value)")
                log("speed: \(value)")
            }
            if let pressure = o.pressure {
                let value = max(1, min(33, pressure))
                try await send(hardware.isCameo3 ? tool.pressure(value) : "FX\(value)")
                log("force: \(value)")
            }
            if hardware.isCameo3, o.pen { try await send(tool.cutterOffset(xmm: 0, ymm: 0.05)) }
            log(leftAligned ? "Media aligned to the left." : "Media aligned to the right.")
            if hardware.isCameo3 {
                try await send(tool.lift(o.sharpenCorners))
                try await send(sharpen)
                if !o.pen {
                    try await send([tool.cutterOffset(xmm: 0, ymm: 0.05),
                                    tool.cutterOffset(xmm: bladeDiameter, ymm: 0.05)])
                }
            } else {
                // Diameter of the circle that reorients the blade at corners (0 for a pen).
                try await send(o.pen ? "FC0" : "FC\(GPGL.su(mm: bladeDiameter))")
            }
        }

        if hardware.isCameo3On, o.autoblade, let depth = o.depth {
            if let blade, blade.isManual {
                // Studio sends the depth only to the AutoBlade; the others are turned by hand.
                log("Manual blade (\(blade.logName)): set it by hand to \(depth). Blade not set.")
            } else if let current = currentTool, current != Self.toolAutoblade, current != Self.toolEmpty {
                log("Expected an AutoBlade, found tool \(current). Blade not set.")
            } else if o.toolholder != 1, !hardware.hasTwoTools {
                // On the Cameo 3/4/5 Studio sends `TF<depth>,2` for an AutoBlade in holder 2 (seen with REA, 05/11/2026).
                log("The AutoBlade only adjusts in tool holder 1, not in \(o.toolholder).")
            } else {
                let value = max(0, min(10, depth))
                try await send(tool.depth(value))
                log("blade: \(value)")
            }
        }
    }

    // MARK: Cut

    /// Sends the paths (mm). Each path is cut in one go; between paths the tool goes up. `onPathsDone` gets how many
    /// of the paths, from the first, the machine already finished (to resume a cut that stopped); `onPathsSent`, how many
    /// it received. `isSkipped` leaves a path out, asked block by block (Skip, `safeSendPaths`).
    @discardableResult
    public func plot(_ paths: [[CGPoint]], _ options: PlotOptions = PlotOptions(), isSkipped: (Int) -> Bool = { _ in false },
                     onPathsSent: ((Int) -> Void)? = nil, onPathsDone: ((Int) -> Void)? = nil) async throws -> BoundingBox {
        let o = options
        let top = o.marginTop ?? hardware.marginTopMM ?? 0
        let left = o.marginLeft ?? hardware.marginLeftMM ?? 0
        var mediaWidth = o.mediaWidth
        if leftAligned, let width = hardware.widthMM { mediaWidth = width }
        log("area: (\(left), \(top)) – (\(mediaWidth), \(o.mediaHeight)) mm")

        var width = max(mediaWidth, left)
        var height = max(o.mediaHeight, top)
        var offsetX = Double(o.offset.x)
        var offsetY = Double(o.offset.y)

        if let reg = o.registration {
            // After registration, (0, 0) is the mark's corner: compensates for its position on the page
            // and limits the area to the space between the marks.
            offsetX -= reg.originX
            offsetY -= reg.originY
            height = reg.length
            width = reg.width

            if !o.skipInit {
                let quad = hardware.quadRegmarks && reg.quad
                try await send("TB50,0")
                try await send("TB99")
                // Mark type: 2 = Cameo/Portrait (3 marks); 0 with 4 marks, as Studio sent to a CAMEO 5 Alpha (a .studio3
                // from a beta tester, 07/12/2026).
                try await send(quad ? "TB52,0" : "TB52,2")
                try await send("TB51,\(GPGL.su(mm: reg.markLength))")      // marks length (20 mm = 400)
                try await send("TB53,\(GPGL.su(mm: reg.markThickness))")   // marks width (0.5 mm = 10)
                try await send("TB55,1")
                if reg.search, quad {
                    try await send(GPGL.quadRegmarkTest(height: reg.length, width: reg.width))
                } else if reg.search {
                    // automatic search, with 10 mm of slack
                    try await send(GPGL.automaticRegmarkTest(height: reg.length, width: reg.width,
                                                             top: max(reg.originY - 10, 0),
                                                             left: max(reg.originX - 10, 0)))
                } else {
                    try await send(GPGL.manualRegmark(height: reg.length, width: reg.width))
                }
                // How long the reading took and what the machine answered (the beta log of the 4 marks keeps them).
                let reading = Date()
                let response = try? await read(timeout: 40)
                log("marks (\(quad ? 4 : 3)): answer \(response.map(Self.printable) ?? "none") after "
                    + String(format: "%.1f s", Date().timeIntervalSince(reading)))
                guard response == Data("    0".utf8) + [GPGL.etx] else {
                    throw CutterError.registrationMarksNotFound(response.map(Self.printable) ?? localized("no response"))
                }
                if o.studioRegistration {
                    try await send(["TB99", GPGL.upperLeft(y: 0, x: 0), GPGL.lowerRight(y: reg.length, x: reg.width)])
                }
            }
        }

        if !hardware.isCameo3On, !o.skipInit {
            try await send([GPGL.upperLeft(y: 0, x: 0), GPGL.lowerRight(y: height, x: width), "L0", "FE0,0", "FF0,0,0"])
        }

        let clip = Clip(minX: left, minY: top, maxX: width, maxY: height)
        let (commands, bbox, ends) = plotCommandsAndEnds(paths, clip: clip, offsetX: offsetX, offsetY: offsetY)
        try await safeSendPaths(commands, ends: ends, isSkipped: isSkipped, onPathsSent: onPathsSent, onPathsDone: onPathsDone)

        let home: [String] = switch o.endPosition {
        case .start:
            originCommands
        case .below:
            [GPGL.move(y: (bbox.maxY ?? 0) + o.endPaperOffset, x: 0), "SO0"]
        }
        if !o.skipReset { try await send((o.studioRegistration && o.registration != nil ? ["TB0"] : []) + home) }
        return bbox
    }

    /// What takes the tool back to the origin at the end of a layer.
    var originCommands: [String] {
        hardware.isCameo3On
            ? ["L0", GPGL.upperLeft(y: 0, x: 0), GPGL.move(y: 0, x: 0), "J0", "FN0", "TB50,0"]
            : ["H"]
    }

    // The machine's origin and a job that goes on in another connection (15/12/2026). The connection that goes on sends
    // the job's start again, `FN0` included, and to a Portrait 4 (firmware 1.05) an `FN` that finds the tool away from
    // the origin makes that point the new origin: after a planned break the rest of the job came out displaced by
    // where the tool had stopped, and what fell past the mat's end wasn't cut at all. So the tool is at the origin
    // before a job's start is sent again: `returnToOrigin` before a planned break, `moveToOrigin` when a cut resumes.

    /// Ends this connection's part of the job as a layer ends, with the tool back at the origin, and waits for the
    /// machine to get there. `endRegistration`: a Print & Cut in Studio's order ends the marks' area first, as at the
    /// end of the job (the marks are read again when the job goes on).
    func returnToOrigin(endRegistration: Bool) async throws {
        try await send((endRegistration ? ["TB0"] : []) + originCommands)
        try await waitForOrigin()
    }

    /// The tool back at the origin before a resumed job's start is sent: a cut that stopped by itself may have left it
    /// anywhere, with the mat still loaded.
    func moveToOrigin() async throws {
        try await send(GPGL.move(y: 0, x: 0))
        try await waitForOrigin()
    }

    /// Waits for the machine to finish the move to the origin that was just sent. It gets a moment to take the commands
    /// in first: going by the firmware, a status asked right after a write can still say ready, and what the machine
    /// hasn't run when a connection drops is lost.
    private func waitForOrigin() async throws {
        if !isSimulated { try await nap(blockPollInterval) }
        let state = try await waitForReady(timeout: 60, pollInterval: blockPollInterval)
        if state != .ready { log("! The machine wasn't ready after the move to the origin (\(state))") }
    }

    func plotCommands(_ paths: [[CGPoint]], clip: Clip, offsetX: Double, offsetY: Double) -> ([String], BoundingBox) {
        let (commands, bbox, _) = plotCommandsAndEnds(paths, clip: clip, offsetX: offsetX, offsetY: offsetY)
        return (commands, bbox)
    }

    /// The commands, plus where each path ends: how many commands go up to the end of path i (a path with fewer than
    /// two points sends nothing).
    func plotCommandsAndEnds(_ paths: [[CGPoint]], clip: Clip, offsetX: Double,
                             offsetY: Double) -> ([String], BoundingBox, [Int]) {
        let xOffset = offsetX + clip.minX
        let yOffset = offsetY + clip.minY
        var bbox = BoundingBox()
        var commands: [String] = []
        var ends: [Int] = []
        var lastInside = true
        for path in paths {
            defer { ends.append(commands.count) }
            guard path.count >= 2 else { continue }
            let x0 = Double(path[0].x) + xOffset
            let y0 = Double(path[0].y) + yOffset
            bbox.extend(x0, y0)
            bbox.count += 1
            let first = clipPoint(x0, y0, clip)
            lastInside = first.inside
            commands.append(GPGL.move(y: first.y, x: first.x))

            for point in path.dropFirst() {
                let x = Double(point.x) + xOffset
                let y = Double(point.y) + yOffset
                bbox.extend(x, y)
                bbox.count += 1
                let p = clipPoint(x, y, clip)
                // Outside the area it only moves, without cutting.
                commands.append(!swClipping || (p.inside && lastInside) ? GPGL.draw(y: p.y, x: p.x) : GPGL.move(y: p.y, x: p.x))
                lastInside = p.inside
            }
        }
        return (commands, bbox, ends)
    }

    func clipPoint(_ x: Double, _ y: Double, _ clip: Clip) -> (x: Double, y: Double, inside: Bool) {
        var x = x, y = y, inside = true
        if clip.minX - x > clipFuzz { x = clip.minX; inside = false }
        if x - clip.maxX > clipFuzz { x = clip.maxX; inside = false }
        if clip.minY - y > clipFuzz { y = clip.minY; inside = false }
        if y - clip.maxY > clipFuzz { y = clip.maxY; inside = false }
        return (x, y, inside)
    }
}
