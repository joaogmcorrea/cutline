// The beta program (07/12/2026): anyone can turn on "Try beta features" in Settings › Updates, at their own risk. Beta
// features stay hidden until then, and each one can be turned off on its own. Only for beta features, Cutline keeps a
// detailed log of each use and, unless the person turns it off, sends it to the developer's own server
// (cutline.joaocorrea.design/beta/, `_site/beta/`). Nothing outside the beta features goes into these logs, and never
// the artwork or file names.
//
// Unlike `Feature` (ReleaseGate.swift), which waits for a release, a beta feature ships in the release and the person
// chooses to try it. Every beta feature shows a "Beta" label (`BetaBadge`) wherever it appears.
import AppKit
import SwiftUI

/// The features in the beta. A new one gets a case here, a title and a line in Settings, and `BetaBadge` beside it.
nonisolated enum BetaFeature: String, CaseIterable, Identifiable, Sendable {
    /// 4 registration marks of the CAMEO 5 Alpha (Model/RegistrationMarks.swift; the driver sends TB124).
    case quadMarks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quadMarks: String(localized: "Four registration marks")
        }
    }

    var detail: String {
        switch self {
        case .quadMarks: String(localized: "For the CAMEO 5 Alpha. Print & Cut reads an L-shaped mark in each corner and corrects a sheet printed slightly crooked. Choose it in the Page panel, under Marks.")
        }
    }

    /// The beta is on and this feature wasn't turned off.
    var isOn: Bool { Beta.enabled && !Beta.turnedOff.contains(rawValue) }
}

extension MarksConfig {
    /// The 4 registration marks follow the beta feature (Model/RegistrationMarks.swift).
    nonisolated static var fourMarksAvailable: Bool { BetaFeature.quadMarks.isOn }
}

/// The beta settings, all in UserDefaults (so views follow them with `@AppStorage` and the model reads them from any
/// thread).
nonisolated enum Beta {
    static let enabledKey = "betaEnabled"
    /// The features turned off, comma-separated (empty = all on).
    static let offKey = "betaFeaturesOff"
    static let keepLogsKey = "betaKeepLogs"
    static let sendLogsKey = "betaSendLogs"
    static let idKey = "betaID"
    /// The join alert was shown once.
    static let askedKey = "betaAsked"

    static var enabled: Bool {
        #if DEBUG
        // CUTLINE_BETA=1: the beta on in a test copy, without touching the settings.
        if ProcessInfo.processInfo.environment["CUTLINE_BETA"] == "1" { return true }
        #endif
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    static var turnedOff: Set<String> {
        Set((UserDefaults.standard.string(forKey: offKey) ?? "").split(separator: ",").map(String.init))
    }

    /// Detailed logs of beta features: on by default, while the beta is on.
    static var keepLogs: Bool { enabled && (UserDefaults.standard.object(forKey: keepLogsKey) as? Bool ?? true) }
    /// Sends them by itself: on by default, only with the logs on.
    static var sendLogs: Bool { keepLogs && (UserDefaults.standard.object(forKey: sendLogsKey) as? Bool ?? true) }

    /// A random code made on this Mac the first time the beta is turned on, with no name or email: it ties a person's
    /// logs together when they write about a problem.
    static var id: String {
        if let id = UserDefaults.standard.string(forKey: idKey), id.wholeMatch(of: /[A-Z0-9]{4}-[A-Z0-9]{4}/) != nil { return id }
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let code = String((0..<8).map { _ in letters.randomElement()! })
        let id = String(code.prefix(4)) + "-" + String(code.suffix(4))
        UserDefaults.standard.set(id, forKey: idKey)
        return id
    }

    /// Turns the beta on with every feature on.
    static func turnOn() {
        UserDefaults.standard.set("", forKey: offKey)
        _ = id
        UserDefaults.standard.set(true, forKey: enabledKey)
    }

    static func set(_ feature: BetaFeature, on: Bool) {
        var off = turnedOff
        if on { off.remove(feature.rawValue) } else { off.insert(feature.rawValue) }
        UserDefaults.standard.set(off.sorted().joined(separator: ","), forKey: offKey)
    }

    /// ~/Library/Logs/Cutline/Beta: one .txt per use of a beta feature.
    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Cutline/Beta") }
    /// The logs waiting to be sent (JSON, as the server takes them).
    static var outbox: URL { folder.appending(path: "Outbox") }
}

/// The "Beta" label beside every beta feature, wherever it shows.
struct BetaBadge: View {
    var body: some View {
        Text("Beta")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.16), in: Capsule())
            .fixedSize()
            .help("A beta feature: still being tested. Turn it off in Settings › Updates.")
    }
}

// MARK: - Logs

/// The log of one use of a beta feature: lines with the time, what was sent to the machine (→), what it answered (←)
/// and errors (✕). Never the artwork, images, text or file names. Made only while the beta logs are on.
@MainActor
final class BetaLog {
    let feature: BetaFeature
    private var lines: [String] = []
    private let clock: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm:ss.SSS"
        return format
    }()

    /// nil when the feature or the beta logs are off.
    init?(_ feature: BetaFeature, header: [String]) {
        guard feature.isOn, Beta.keepLogs else { return nil }
        self.feature = feature
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let system = ProcessInfo.processInfo.operatingSystemVersion
        lines = ["Cutline \(version) · beta ID \(Beta.id) · \(feature.rawValue)",
                 "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"] + header + [""]
    }

    func add(_ text: String) { lines.append(clock.string(from: Date()) + "  " + text) }

    /// Saves the log and, with sending on, puts it in the outbox and tries to send it.
    func finish(failed: Bool) {
        add(failed ? "✕ ended with an error" : "✓ ended")
        let text = lines.joined(separator: "\n") + "\n"
        let created = Date()
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let name = stamp.string(from: created) + "-\(feature.rawValue)" + (failed ? "-failed" : "")
        try? FileManager.default.createDirectory(at: Beta.folder, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: Beta.folder.appending(path: name + ".txt"))
        guard Beta.sendLogs else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let payload: [String: Any] = ["betaID": Beta.id, "app": version, "feature": feature.rawValue, "failed": failed,
                                      "created": ISO8601DateFormatter().string(from: created),
                                      "log": String(decoding: Data(text.utf8.prefix(BetaUploader.maxLog)), as: UTF8.self)]
        guard let json = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? FileManager.default.createDirectory(at: Beta.outbox, withIntermediateDirectories: true)
        try? json.write(to: Beta.outbox.appending(path: name + ".json"))
        BetaUploader.flush()
    }

    /// The latest log, for "What's Logged?".
    static var latest: String? {
        let files = (try? FileManager.default.contentsOfDirectory(at: Beta.folder, includingPropertiesForKeys: nil)) ?? []
        guard let last = files.filter({ $0.pathExtension == "txt" }).max(by: { $0.lastPathComponent < $1.lastPathComponent }) else { return nil }
        return try? String(contentsOf: last, encoding: .utf8)
    }
}

/// Sends the logs in the outbox to the developer's server, by HTTPS, one at a time. What doesn't go (offline, the
/// server down) stays for the next try: after each log and when Cutline opens.
nonisolated enum BetaUploader {
    /// The server takes up to 200 KB of log in a body of 256 KB (`_site/beta/`); escaped in JSON, a log grows, so it goes
    /// cut at 150 KB.
    static let maxLog = 150_000
    /// At most this many logs wait in the outbox (the oldest go first).
    static let maxWaiting = 50
    /// Local logs are kept this long.
    static let keepDays = 30.0

    /// Where the logs go. In a debug build, nowhere unless CUTLINE_BETA_LOG_URL says (a local test server): a test copy
    /// never sends to the real server.
    static var endpoint: URL? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["CUTLINE_BETA_LOG_URL"].flatMap(URL.init(string:))
        #else
        return URL(string: "https://cutline.joaocorrea.design/beta/logs/")
        #endif
    }

    /// One round of sending at a time.
    @MainActor private static var running = false

    @MainActor static func flush() {
        guard !running else { return }
        running = true
        Task {
            await Task.detached(priority: .utility) { await send() }.value
            running = false
        }
    }

    private static func send() async {
        cleanUp()
        guard Beta.sendLogs, let endpoint else { return }
        let files = ((try? FileManager.default.contentsOfDirectory(at: Beta.outbox, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            guard let body = try? Data(contentsOf: file) else { continue }
            var request = URLRequest(url: endpoint, timeoutInterval: 30)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "X-Cutline-Beta")
            request.httpBody = body
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  let status = (response as? HTTPURLResponse)?.statusCode else { return }   // offline: later
            switch status {
            case 200..<300, 400, 413: try? FileManager.default.removeItem(at: file)   // sent, or never will be
            default: return   // too many (429) or the server down: later
            }
        }
    }

    /// Old local logs go, and the outbox keeps only the newest ones.
    private static func cleanUp() {
        let manager = FileManager.default
        let limit = Date().addingTimeInterval(-keepDays * 86_400)
        for file in (try? manager.contentsOfDirectory(at: Beta.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where file.pathExtension == "txt" {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < limit {
                try? manager.removeItem(at: file)
            }
        }
        let waiting = ((try? manager.contentsOfDirectory(at: Beta.outbox, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in waiting.dropLast(maxWaiting) { try? manager.removeItem(at: file) }
    }
}

// MARK: - Settings › Updates

/// The Beta rows of Settings › Updates: the switch with its warning and, once on, the features, the logs and the beta ID.
struct BetaSettings: View {
    @AppStorage(Beta.enabledKey) private var enabled = false
    @AppStorage(Beta.offKey) private var off = ""
    @AppStorage(Beta.keepLogsKey) private var keepLogs = true
    @AppStorage(Beta.sendLogsKey) private var sendLogs = true
    @AppStorage(Beta.askedKey) private var asked = false
    @State private var asking = false
    @State private var showingLog = false

    var body: some View {
        Group {
            SettingsRow("Beta:") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Try beta features", isOn: Binding(get: { enabled }, set: { on in
                        if !on { enabled = false } else if asked { Beta.turnOn() } else { asking = true }
                    }))
                    BetaWarning()
                }
            }
            if enabled {
                SettingsRow("Features:") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(BetaFeature.allCases) { feature in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Toggle(feature.title, isOn: Binding(get: { !off.split(separator: ",").contains(Substring(feature.rawValue)) },
                                                                        set: { Beta.set(feature, on: $0) }))
                                    BetaBadge()
                                }
                                SettingsNote(LocalizedStringKey(feature.detail))
                                    .padding(.leading, 20)
                            }
                        }
                    }
                }
                SettingsRow("Logs:") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Keep detailed logs of beta features", isOn: $keepLogs)
                        SettingsNote("Only what happens inside the features above: the commands sent to the machine, its answers, the times and any errors. Never your artwork or file names.")
                            .padding(.leading, 20)
                        Toggle("Send them to the developer automatically", isOn: $sendLogs)
                            .disabled(!keepLogs)
                        SettingsNote("After each use of a beta feature, and right away when something fails. If the Mac is offline, they go later.")
                            .padding(.leading, 20)
                        HStack(spacing: 8) {
                            Button("What’s Logged?") { showingLog = true }
                            Button("Show in Finder") {
                                try? FileManager.default.createDirectory(at: Beta.folder, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(Beta.folder)
                            }
                        }
                    }
                }
                SettingsRow("Beta ID:") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(verbatim: Beta.id)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(Beta.id, forType: .string)
                            }
                        }
                        SettingsNote("If you write to the developer about a problem, include this ID so your logs can be found. It doesn’t identify you or this Mac.")
                    }
                }
            }
        }
        .alert("Try beta features?", isPresented: $asking) {
            Button("Turn On Beta") {
                asked = true
                Beta.turnOn()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Some of them may not work as expected yet. To help fix them, Cutline keeps logs of what happens inside beta features and sends them to the developer. You can turn the logs off below.")
        }
        .sheet(isPresented: $showingLog) { BetaLogSheet() }
        .onChange(of: sendLogs) { _, on in if on { BetaUploader.flush() } }
    }
}

/// The warning that is always beside the beta switch.
private struct BetaWarning: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text("Beta features are still being tested and may not be fully stable. Use them with care, and keep a copy of important work.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(width: 330, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.orange.opacity(0.35)))
    }
}

/// "What's Logged?": what the beta log keeps, and the latest one.
private struct BetaLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let latest = BetaLog.latest

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What the beta log keeps")
                .font(.headline)
            Text("Each use of a beta feature: the commands sent to the machine (→), its answers (←), the times, the machine’s model and connection, and any error. Logs are sent to cutline.joaocorrea.design and kept there for 90 days; on this Mac, for 30 days.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Not kept: your artwork, images, text and file names, or anything outside the beta features.")
                .fixedSize(horizontal: false, vertical: true)
            if let latest {
                Text("The latest log:")
                    .font(.callout.weight(.semibold))
                ScrollView {
                    Text(verbatim: latest)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 220)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Text("No logs yet: one is made the next time you use a beta feature.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Show in Finder") {
                    try? FileManager.default.createDirectory(at: Beta.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(Beta.folder)
                }
                Spacer()
                Button("OK") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .font(.callout)
        .padding(20)
        .frame(width: 520)
    }
}
