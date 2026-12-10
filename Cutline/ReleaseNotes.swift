// The Release Notes window (owner's request, 08/12/2026, modeled on the one Vorssaint shows after an update): the
// first time Cutline opens in a new version, it shows what changed since the version the person had. On the left,
// the version, the big new features and the parts of the app that changed; on the right, a summary with the counts,
// a feature's page with its Try It button, or the changes of one part. Help › Release Notes opens it again.
//
// The text is the same Markdown as the notes in Sparkle's update window (ReleaseNotes/<version>.<lang>.md, turned
// into HTML for the appcast by _dev/tools/update_notes.py), shipped inside the app: nothing comes from the network.
// Each change says which part of the app it belongs to ("- [cut] …"), and "## Highlights" lists the big features.
// The start screen's spotlight and What's New sheet (WhatsNew.swift) stay, for the biggest features.
import AppKit
import SwiftUI

// MARK: What the notes say

/// The part of the app a change belongs to, as the notes tag it ("- [cut] Pause a cut…").
enum ReleaseArea: String, CaseIterable, Identifiable {
    case cut, drawing, view, text, files, settings, interface, other

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .cut: "Cutting and Queue"
        case .drawing: "Drawing"
        case .view: "View and Zoom"
        case .text: "Text"
        case .files: "Import and Export"
        case .settings: "Settings"
        case .interface: "Interface"
        case .other: "Other"
        }
    }

    var subtitle: LocalizedStringResource {
        switch self {
        case .cut: "The Send window and the cutter’s queue of jobs."
        case .drawing: "The tools and the shapes on the canvas."
        case .view: "How you move around the design."
        case .text: "Type and fonts."
        case .files: "Opening and saving files, and files from other apps."
        case .settings: "Cutline › Settings."
        case .interface: "The look of the app and its menus."
        case .other: "Changes that don’t belong to one part of the app."
        }
    }

    var icon: ImageResource {
        switch self {
        case .cut: .blade
        case .drawing: .toolPen
        case .view: .toolZoom
        case .text: .toolText
        case .files: .fileExport
        case .settings: .settingsTabGeneral
        case .interface: .designGrid
        case .other: .info
        }
    }
}

/// Added, Improved or Fixed: the sections of the notes, each with its round icon.
enum ReleaseChangeKind: CaseIterable {
    case added, improved, fixed

    /// Under the counts and as the title of a part's section.
    var title: LocalizedStringResource {
        switch self {
        case .added: "Added"
        case .improved: "Improved"
        case .fixed: "Fixed"
        }
    }

    var color: Color {
        switch self {
        case .added: .blue
        case .improved: .purple
        case .fixed: .green
        }
    }
}

struct ReleaseChange: Identifiable {
    let id = UUID()
    let version: String
    let kind: ReleaseChangeKind
    let area: ReleaseArea
    let text: AttributedString
    let experimental: Bool
}

/// A big feature, with a page of its own ("- [tiling] **Tiling**: Split a design…").
struct ReleaseHighlight: Identifiable {
    var id: String { version + "/" + key }
    let version: String
    let key: String
    let title: String
    let text: AttributedString

    var icon: ImageResource {
        switch key {
        case "nest": .panelNest
        case "typeOnPath": .toolTypeOnPath
        case "tiling": .panelArtboards
        case "knifeEraser": .toolKnife
        case "dontCut": .noCut
        case "skipObjects": .jobSkip
        case "pauseStop": .jobPause
        case "export": .fileExport
        default: .whatsNew
        }
    }

    /// The tip's drawing (Editor/FeatureTips.swift), for the features that have one.
    var art: TipPreview? {
        switch key {
        case "nest": .nest
        case "typeOnPath": .typeOnPath
        case "tiling": .tiling
        default: nil
        }
    }

    /// Try It: a new document set up to try the feature, as on the start screen's spotlight.
    var trial: StartScreen.Setup? {
        switch key {
        case "nest": .tryNest
        case "typeOnPath": .typeOnPath
        case "tiling": .tryTiling
        default: nil
        }
    }
}

/// One version's notes, read from its Markdown file.
struct ReleaseNote {
    let version: String
    var summary: [AttributedString] = []
    var footer: [AttributedString] = []
    var highlights: [ReleaseHighlight] = []
    var changes: [ReleaseChange] = []

    /// The section words in the three languages (the same as update_notes.py).
    private static let headings: [(String, [String])] = [
        ("highlights", ["highlights", "destaques", "destacados"]),
        ("added", ["added", "new", "adicionado", "adicionados", "novo", "novos", "novidades", "añadido", "añadidos", "nuevo", "nuevos", "novedades"]),
        ("improved", ["improved", "changed", "melhorado", "melhorados", "melhorias", "mudanças", "mejorado", "mejorados", "mejoras", "cambios"]),
        ("fixed", ["fixed", "corrigido", "corrigidos", "correções", "corregido", "corregidos", "correcciones"]),
    ]

    init(version: String, markdown: String) {
        self.version = version
        var section: String?
        var paragraph: [String] = []
        var afterLists: [String] = []
        var seenSection = false

        func flush() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.joined(separator: " ")
            paragraph = []
            if seenSection { afterLists.append(text) } else { summary.append(Self.inline(text)) }
        }

        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush()
                let title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces).lowercased()
                let first = title.split(separator: " ").first.map(String.init) ?? ""
                section = Self.headings.first(where: { $0.1.contains(first) })?.0 ?? "other"
                seenSection = true
                afterLists = []  // a paragraph between sections isn't the footer
            } else if let section, let item = Self.listItem(line) {
                add(item, in: section)
            } else {
                section = nil
                paragraph.append(line)
            }
        }
        flush()
        // The window has its own "Full Notes on GitHub": the footer's links are for Sparkle's window.
        footer = afterLists.map(Self.inline).map(Self.withoutLinks).filter { !$0.characters.isEmpty }
    }

    private static func withoutLinks(_ text: AttributedString) -> AttributedString {
        var text = text
        for run in text.runs.reversed() where run.link != nil { text.removeSubrange(run.range) }
        let trimmed = String(text.characters).trimmingCharacters(in: .whitespaces)
        guard let range = text.range(of: trimmed) else { return text }
        return AttributedString(text[range])
    }

    private mutating func add(_ item: String, in section: String) {
        var text = Substring(item)
        var tags: [String] = []
        while text.hasPrefix("["), let end = text.firstIndex(of: "]"), !text[text.index(after: end)...].hasPrefix("(") {
            tags.append(String(text[text.index(after: text.startIndex)..<end]))
            text = text[text.index(after: end)...].drop(while: { $0 == " " })
        }
        if section == "highlights" {
            // "**Title**: text" (or "Title: text").
            let line = String(text)
            let parts = line.split(separator: ":", maxSplits: 1)
            let title = parts.first.map { $0.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces) } ?? line
            let body = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            highlights.append(ReleaseHighlight(version: version, key: tags.first ?? title, title: title, text: Self.inline(body)))
            return
        }
        let kind: ReleaseChangeKind = switch section {
        case "improved": .improved
        case "fixed": .fixed
        default: .added
        }
        let area = tags.lazy.compactMap(ReleaseArea.init(rawValue:)).first ?? .other
        let experimental = tags.contains { $0.lowercased().hasPrefix("experiment") }
        changes.append(ReleaseChange(version: version, kind: kind, area: area, text: Self.inline(String(text)), experimental: experimental))
    }

    private static func listItem(_ line: String) -> String? {
        for bullet in ["- ", "* ", "• "] where line.hasPrefix(bullet) {
            return String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

// MARK: Which notes, and when

enum ReleaseNotes {
    /// The version that last ran (release builds only), to know that this launch comes after an update.
    static let lastVersionKey = "lastLaunchedVersion"
    /// The version the last update came from, for Help › Release Notes.
    static let updatedFromKey = "releaseNotesUpdatedFrom"

    static var appVersion: String {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["CUTLINE_TEST_APP_VERSION"] { return test }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Read at launch before Sparkle starts: Sparkle writes `SUHasLaunchedBefore` on the first launch, so its absence
    /// means a fresh install (no window), and its presence without our key means an update from before 1.10.
    private static var launch: (last: String?, usedBefore: Bool)?

    static func captureLaunch() {
        let defaults = UserDefaults.standard
        launch = (defaults.string(forKey: lastVersionKey), defaults.object(forKey: "SUHasLaunchedBefore") != nil)
    }

    /// After launching: the window, if this launch is the first in a newer version with notes.
    @MainActor static func showIfUpdated() {
        #if DEBUG
        // Debug builds never write the key (the owner's own copy reads it) and show the window only when a test asks:
        // CUTLINE_TEST_RELEASE_NOTES=1.9.0 as if updated from that version (=new: without knowing which one).
        if let from = ProcessInfo.processInfo.environment["CUTLINE_TEST_RELEASE_NOTES"] {
            let previous = from == "new" ? nil : from
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { ReleaseNotesWindow.show(from: previous) }
        }
        #else
        let current = appVersion
        let defaults = UserDefaults.standard
        defaults.set(current, forKey: lastVersionKey)
        guard let launch, launch.last != current else { return }
        if let last = launch.last {
            guard compare(last, current) == .orderedAscending else { return }  // a downgrade
        } else if !launch.usedBefore {
            return  // a fresh install
        }
        if let last = launch.last { defaults.set(last, forKey: updatedFromKey) } else { defaults.removeObject(forKey: updatedFromKey) }
        guard !notes(after: launch.last).isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { ReleaseNotesWindow.show(from: launch.last) }
        #endif
    }

    /// Help › Release Notes: since the version of the last update (or just this version's).
    @MainActor static func showFromMenu() {
        #if DEBUG
        let from = ProcessInfo.processInfo.environment["CUTLINE_TEST_RELEASE_NOTES"].flatMap { $0 == "new" ? nil : $0 }
        #else
        let from = UserDefaults.standard.string(forKey: updatedFromKey)
        #endif
        ReleaseNotesWindow.show(from: from)
    }

    static var hasNotes: Bool { !notes(after: nil).isEmpty }

    /// The notes of the versions after `previous` up to this one, newest first; only this version's when `previous`
    /// is unknown.
    static func notes(after previous: String?) -> [ReleaseNote] {
        let current = appVersion
        return files()
            .filter { version, _ in
                compare(version, current) != .orderedDescending
                    && (previous.map { compare($0, version) == .orderedAscending } ?? (version == current))
            }
            .sorted { compare($0.key, $1.key) == .orderedDescending }
            .compactMap { version, url in
                (try? String(contentsOf: url, encoding: .utf8)).map { ReleaseNote(version: version, markdown: $0) }
            }
    }

    /// "1.10.0" → its file in the app's language (or English).
    private static func files() -> [String: URL] {
        var urls = Bundle.main.urls(forResourcesWithExtension: "md", subdirectory: nil) ?? []
        urls += Bundle.main.urls(forResourcesWithExtension: "md", subdirectory: "ReleaseNotes") ?? []
        #if DEBUG
        // CUTLINE_TEST_RELEASE_NOTES_DIR=/folder reads the notes from there instead.
        if let folder = ProcessInfo.processInfo.environment["CUTLINE_TEST_RELEASE_NOTES_DIR"] {
            urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil))?
                .filter { $0.pathExtension == "md" } ?? []
        }
        #endif
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let wanted = language.hasPrefix("pt") ? "pt-BR" : language.hasPrefix("es") ? "es" : "en"
        var found: [String: (URL, Bool)] = [:]
        for url in urls {
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: ".")
            guard parts.count >= 4, parts.prefix(3).allSatisfy({ Int($0) != nil }) else { continue }
            let version = parts.prefix(3).joined(separator: ".")
            let lang = parts.dropFirst(3).joined(separator: ".")
            if lang == wanted { found[version] = (url, true) }
            else if lang == "en", found[version]?.1 != true { found[version] = (url, false) }
        }
        return found.mapValues(\.0)
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        a.compare(b, options: .numeric)
    }
}

// MARK: The window

/// One window, made by hand (not a scene) so it can open by itself after launching, over whatever is open.
@MainActor enum ReleaseNotesWindow {
    private static var window: NSWindow?
    private static var closeObserver: NSObjectProtocol?

    static func show(from previous: String?) {
        let notes = ReleaseNotes.notes(after: previous)
        guard !notes.isEmpty else { return }
        window?.close()
        let view = ReleaseNotesView(notes: notes, version: ReleaseNotes.appVersion, previous: previous) { window?.close() }
        let newWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        newWindow.title = String(localized: "Release Notes")
        newWindow.titleVisibility = .hidden
        newWindow.titlebarAppearsTransparent = true
        newWindow.isReleasedWhenClosed = false
        newWindow.contentMinSize = NSSize(width: 720, height: 460)
        newWindow.contentViewController = NSHostingController(rootView: view)
        newWindow.setContentSize(NSSize(width: 860, height: 580))
        newWindow.center()
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: newWindow, queue: .main) { _ in
            MainActor.assumeIsolated { window = nil }
        }
        window = newWindow
        #if DEBUG
        if ProcessInfo.processInfo.environment["CUTLINE_HIDDEN"] != nil {
            // Never on screen, not even for a frame (DebugHooks.hideWindows moves it too).
            newWindow.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            newWindow.setFrameOrigin(NSPoint(x: -30000, y: 0))
            newWindow.orderBack(nil)
            return
        }
        #endif
        newWindow.makeKeyAndOrderFront(nil)
    }
}

/// What the sidebar picks.
private enum ReleasePage: Hashable {
    case overview
    case highlight(String)
    case area(ReleaseArea)
}

struct ReleaseNotesView: View {
    let notes: [ReleaseNote]
    let version: String
    let previous: String?
    let close: () -> Void

    @State private var page: ReleasePage? = .overview
    @State private var visited: Set<ReleaseArea> = []

    private var highlights: [ReleaseHighlight] { notes.flatMap(\.highlights) }
    private var changes: [ReleaseChange] { notes.flatMap(\.changes) }
    private var areas: [ReleaseArea] { ReleaseArea.allCases.filter { area in changes.contains { $0.area == area } } }
    /// More than one version: each change says which.
    private var severalVersions: Bool { notes.count > 1 }

    var body: some View {
        NavigationSplitView {
            sidebar
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 320)
        } detail: {
            detail
        }
        .onChange(of: page) { _, new in
            if case .area(let area) = new { visited.insert(area) }
        }
        #if DEBUG
        .onAppear {
            // CUTLINE_TEST_RELEASE_NOTES_PAGE=overview|highlight:tiling|area:cut
            guard let test = ProcessInfo.processInfo.environment["CUTLINE_TEST_RELEASE_NOTES_PAGE"] else { return }
            let parts = test.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.first == "highlight", parts.count == 2, let h = highlights.first(where: { $0.key == parts[1] }) {
                page = .highlight(h.id)
            } else if parts.first == "area", parts.count == 2, let area = ReleaseArea(rawValue: parts[1]) {
                page = .area(area)
            }
        }
        #endif
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $page) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "Cutline \(version)").font(.headline)
                    if let previous {
                        Text("Updated from version \(previous)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
            .tag(ReleasePage.overview)

            if !highlights.isEmpty {
                Section("New Features") {
                    ForEach(highlights) { highlight in
                        Label { Text(highlight.title) } icon: { icon(highlight.icon) }
                            .tag(ReleasePage.highlight(highlight.id))
                    }
                }
            }
            if !areas.isEmpty {
                Section("What Changed") {
                    ForEach(areas) { area in
                        HStack {
                            Label { Text(area.title) } icon: { icon(area.icon) }
                            Spacer()
                            if !visited.contains(area) {
                                Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                                    .accessibilityLabel(Text("Not seen yet"))
                            }
                        }
                        .tag(ReleasePage.area(area))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func icon(_ resource: ImageResource) -> some View {
        Image(resource).resizable().frame(width: 18, height: 18).foregroundStyle(Color.accentColor)
    }

    // MARK: Detail

    private var detail: some View {
        ScrollView {
            Group {
                switch page ?? .overview {
                case .overview: overview
                case .highlight(let id):
                    if let highlight = highlights.first(where: { $0.id == id }) { highlightPage(highlight) }
                case .area(let area): areaPage(area)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footerBar }
    }

    private var footerBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Link("Full Notes on GitHub", destination: URL(string: "https://github.com/joaogmcorrea/cutline/releases/tag/v\(version)")!)
                    .font(.callout)
                Spacer()
                Button { close() } label: { Text("Done").padding(.horizontal, 8) }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(.bar)
    }

    private var overview: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text(verbatim: "Cutline \(version)").font(.system(size: 30, weight: .bold))
            if let previous {
                Text("Updated from version \(previous)").foregroundStyle(.secondary)
            }
            HStack(spacing: 48) {
                ForEach(ReleaseChangeKind.allCases, id: \.self) { kind in
                    let count = changes.filter { $0.kind == kind }.count
                    if count > 0 {
                        VStack(spacing: 2) {
                            Text(count, format: .number).font(.system(size: 38)).monospacedDigit()
                            Text(kind.title).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.vertical, 18)
            ForEach(Array((notes.first?.summary ?? []).enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph).font(.system(size: 14.5)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 520)
            ForEach(Array((notes.first?.footer ?? []).enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 520)
            .padding(.top, 6)
            if !areas.isEmpty {
                Text("Choose a part of Cutline to see what changed in it.")
                    .foregroundStyle(.tertiary)
                    .padding(.top, 18)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
    }

    private func highlightPage(_ highlight: ReleaseHighlight) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            card {
                HStack(alignment: .top, spacing: 16) {
                    Image(highlight.icon).resizable().frame(width: 36, height: 36).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(highlight.title).font(.title2.weight(.semibold))
                        Text(highlight.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if severalVersions { versionLabel(highlight.version) }
                    }
                    Spacer(minLength: 8)
                    if let trial = highlight.trial {
                        Button { StartScreen.newDocument(trial) } label: { Text("Try It").padding(.horizontal, 4) }
                            .buttonStyle(.glassProminent)
                    }
                }
            }
            if let art = highlight.art {
                card {
                    TipAnimation(preview: art)
                        .frame(width: 250, height: 130)
                        .scaleEffect(1.32)
                        .frame(width: 330, height: 172)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func areaPage(_ area: ReleaseArea) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            card {
                HStack(alignment: .top, spacing: 16) {
                    Image(area.icon).resizable().frame(width: 36, height: 36).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(area.title).font(.title2.weight(.semibold))
                        Text(area.subtitle).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
            ForEach(ReleaseChangeKind.allCases, id: \.self) { kind in
                let list = changes.filter { $0.area == area && $0.kind == kind }
                if !list.isEmpty {
                    Text(kind.title).font(.headline).padding(.top, 12).padding(.leading, 4)
                    card(padding: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, change in
                                if index > 0 { Divider().padding(.leading, 44) }
                                changeRow(change)
                            }
                        }
                    }
                }
            }
        }
    }

    private func changeRow(_ change: ReleaseChange) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            KindIcon(kind: change.kind).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 4) {
                if change.experimental { ExperimentalBadge() }
                Text(change.text).fixedSize(horizontal: false, vertical: true)
                if severalVersions { versionLabel(change.version) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func versionLabel(_ version: String) -> some View {
        Text("Version \(version)").font(.caption).foregroundStyle(.tertiary)
    }

    private func card<Content: View>(padding: CGFloat = 18, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// The round icon of Added (+), Improved (↑) and Fixed (✓), the same as in Sparkle's window.
private struct KindIcon: View {
    let kind: ReleaseChangeKind

    var body: some View {
        Circle()
            .fill(kind.color)
            .frame(width: 16, height: 16)
            .overlay {
                Path { path in
                    switch kind {
                    case .added:
                        path.move(to: CGPoint(x: 8, y: 4.5)); path.addLine(to: CGPoint(x: 8, y: 11.5))
                        path.move(to: CGPoint(x: 4.5, y: 8)); path.addLine(to: CGPoint(x: 11.5, y: 8))
                    case .improved:
                        path.move(to: CGPoint(x: 8, y: 11.5)); path.addLine(to: CGPoint(x: 8, y: 4.5))
                        path.move(to: CGPoint(x: 5, y: 7.2)); path.addLine(to: CGPoint(x: 8, y: 4.3)); path.addLine(to: CGPoint(x: 11, y: 7.2))
                    case .fixed:
                        path.move(to: CGPoint(x: 4.8, y: 8.2)); path.addLine(to: CGPoint(x: 7, y: 10.4)); path.addLine(to: CGPoint(x: 11.2, y: 5.8))
                    }
                }
                .stroke(.white, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                .frame(width: 16, height: 16)
            }
            .accessibilityLabel(Text(kind.title))
    }
}
