// Start screen, as Illustrator's Home: shows when Cutline opens with no document (instead of a blank one) and when the
// last document closes. New document, Open, the version's highlights and What's New (WhatsNew.swift), ways to start
// (blank sheet, Print & Cut, trace an image, a Silhouette Studio file), the recent files in a grid or a list with a
// preview drawn from the file itself, and the machine. Settings › General (or
// "Show at launch" here) turns it off: then Cutline opens a blank document, as before.
import AppKit
import CutlineKit
import SwiftUI
import UniformTypeIdentifiers

/// When the start screen shows, and what a new document from it starts with.
enum StartScreen {
    static let id = "start"
    static let key = "showStartScreen"

    /// On by default; off in the hidden tests (they expect a document at launch) unless CUTLINE_START=1.
    static var enabled: Bool {
        #if DEBUG
        if DebugHooks.hidden, ProcessInfo.processInfo.environment["CUTLINE_START"] == nil { return false }
        #endif
        return UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key)
    }

    /// How a document window opens the start screen (the app delegate has no SwiftUI environment); kept by the first
    /// window that shows.
    static var opener: OpenWindowAction?

    static func show() { opener?(id: id) }

    /// What the next new document starts with (picked on the start screen; `canva`: a page from Open from Canva…, the PDF
    /// and the design's title; `illustrator`: the PDF of Illustrator's "Send to Cutline" script, Illustrator/;
    /// `tryNest` and `typeOnPath`: the spotlight's Try buttons, a few shapes nesting or a circle with the Type on a Path
    /// tool, WhatsNew.swift).
    enum Setup { case printAndCut, importing(URL), canva(URL, title: String), illustrator(URL), tryNest, typeOnPath, tryTiling }
    /// In order: several new documents can be asked for before the first window shows (files opened together).
    private static var pending: [Setup?] = []

    static func newDocument(_ setup: Setup? = nil) {
        pending.append(setup)
        NSDocumentController.shared.newDocument(nil)
    }

    /// The new document's setup, once.
    static func takeSetup() -> Setup? {
        pending.isEmpty ? nil : pending.removeFirst()
    }

    /// .cutline and .studio3 open as documents; the PDF from Illustrator's script opens as a new document the size of its
    /// page; images and vector files go into a new document, as with Import….
    static func open(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            let kind = UTType(filenameExtension: url.pathExtension) ?? .data
            if kind.conforms(to: .cutlineDocument) || kind.conforms(to: .studio3) {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error = error as NSError?, !(error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError) {
                        NSApp.presentError(error)
                    }
                }
            } else if kind.conforms(to: .cutlineSettings) {
                // A settings backup (SettingsBackup.swift): asks what to restore.
                if Feature.settingsBackup.isOn { SettingsBackup.restore(from: url) }
            } else if kind.conforms(to: .illustratorSend) {
                newDocument(.illustrator(url))
            } else {
                newDocument(.importing(url))
            }
        }
    }
}

/// No blank document at launch nor on a Dock click with no windows when the start screen is on: the start screen
/// shows instead.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Files opened from the Finder, the Dock or another app (Illustrator's "Send to Cutline" script, Illustrator/):
    /// documents open as before; the rest goes as from the start screen. With this method AppKit no longer opens the
    /// files by itself, so every kind goes through `StartScreen.open`.
    func application(_ application: NSApplication, open urls: [URL]) {
        StartScreen.open(urls)
    }

    /// File › Import from iPhone or iPad, after Import… and Merge…: in the menu before launching ends, for AppKit to take
    /// it as the Continuity Camera item (Editor/DeviceImport.swift).
    func applicationWillFinishLaunching(_ notification: Notification) {
        DeviceImport.installMenuItem()
        // The cut outside printed strokes (Model/PrintedStrokeCut.swift) waits for its release.
        CanvasObject.printedStrokeCutReleased = { Feature.printedStrokeCut.isOn }
        // So does cutting overlapping lines once (Model/OverlapCut.swift).
        CanvasObject.overlapCutReleased = { Feature.overlapCutOnce.isOn }
    }

    /// The recent files come back after an update (RecentFiles.swift), and the first launch in a new version shows
    /// the Release Notes window (ReleaseNotes.swift).
    func applicationDidFinishLaunching(_ notification: Notification) {
        RecentFiles.start()
        ReleaseNotes.showIfUpdated()
        #if DEBUG
        DebugHooks.workspacesForTest()
        #endif
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { !StartScreen.enabled }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, StartScreen.enabled, StartScreen.opener != nil else { return true }
        StartScreen.show()
        return false
    }
}

struct StartView: View {
    @Environment(Machine.self) private var machine
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage(StartScreen.key) private var showAtLaunch = true
    /// The recent files as cards (`grid`) or rows (`list`).
    @AppStorage("startRecentLayout") private var recentLayout = "grid"
    @State private var recent: [URL] = []
    @State private var dropping = false
    @State private var whatsNewOpen = false
    private let whatsNew = WhatsNew.current

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            main
        }
        .frame(minWidth: 940, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .dropDestination(for: URL.self) { urls, _ in
            StartScreen.open(urls)
            return !urls.isEmpty
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 3).padding(6).allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $whatsNewOpen) {
            if let whatsNew { WhatsNewSheet(entry: whatsNew) }
        }
        .onAppear {
            StartScreen.opener = openWindow
            RecentFiles.restoreIfNeeded()
            recent = NSDocumentController.shared.recentDocumentURLs
            #if DEBUG
            if let files = DebugHooks.recentForTest { recent = files }
            if DebugHooks.removeRecent { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if let first = recent.first { removeFromRecents(first) } } }
            if DebugHooks.whatsNewSheet { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { whatsNewOpen = true } }
            switch DebugHooks.startAction {
            case "blank": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { StartScreen.newDocument() }
            case "printAndCut": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { StartScreen.newDocument(.printAndCut) }
            case "tryNest": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { StartScreen.newDocument(.tryNest) }
            case "typeOnPath": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { StartScreen.newDocument(.typeOnPath) }
            case "tryTiling": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { StartScreen.newDocument(.tryTiling) }
            default: break
            }
            #endif
            // Documents brought back by macOS when Cutline opens: they take the place of the start screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if !NSDocumentController.shared.documents.isEmpty { dismissWindow(id: StartScreen.id) }
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 34, height: 34)
                Text(verbatim: "Cutline").font(.title3.weight(.semibold))
            }
            .padding(.bottom, 24)
            Button { StartScreen.newDocument() } label: {
                Text("New Document").padding(.horizontal, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            Button("Open…") { NSDocumentController.shared.openDocument(nil) }
                .buttonStyle(.borderless)
                .padding(.top, 12)
                .padding(.leading, 6)
            Divider().padding(.vertical, 18)
            Text("MACHINE").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 8)
            machineStatus
            Spacer()
            if whatsNew != nil {
                Button { whatsNewOpen = true } label: { Label("What’s New", image: .whatsNew) }
                    .buttonStyle(.borderless)
                    .padding(.bottom, 8)
            }
            Button { openWindow(value: ReportRequest()) } label: { Label("Report a Bug…", image: .info) }
                .buttonStyle(.borderless)
                .padding(.bottom, 8)
            SettingsLink { Label("Settings…", image: .settingsTabGeneral) }
                .buttonStyle(.borderless)
        }
        .foregroundStyle(.primary)
        .padding(22)
        .padding(.top, 18)
        .frame(width: 240, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.quaternary.opacity(0.35))
    }

    private var machineStatus: some View {
        let connected: Bool = switch machine.state {
        case .connected, .sent, .sending: true
        default: false
        }
        let connecting: Bool = if case .connecting = machine.state { true } else { false }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(connected ? Color.green : Color.secondary).frame(width: 7, height: 7)
                if let current = machine.current, connected {
                    Text(verbatim: "\(machine.modelName) · \(current.link == .usb ? "USB" : "Bluetooth")")
                } else {
                    Text(connecting ? "Connecting…" as LocalizedStringKey : "No machine connected")
                }
            }
            .font(.callout)
            if !connected, !connecting {
                Button("Connect") { Task { await machine.connect() } }
                    .controlSize(.small)
                    .disabled(machine.studioOpen)
            }
        }
    }

    // MARK: Main

    private var main: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Text("Welcome to Cutline").font(.system(size: 26))
                    Toggle("Show at launch", isOn: $showAtLaunch)
                        .toggleStyle(.checkbox)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.top, 30)
                if let whatsNew {
                    StartSpotlight(entry: whatsNew) { whatsNewOpen = true }.padding(.top, 24)
                }
                heading("START WITH").padding(.top, 30)
                HStack(spacing: 14) {
                    StartCard(icon: .newDocument, title: "Blank sheet", detail: "A4, ready to draw or import") { StartScreen.newDocument() }
                    StartCard(icon: .registrationMarks, title: "Print & Cut", detail: "A4 with the registration marks") {
                        StartScreen.newDocument(.printAndCut)
                    }
                    StartCard(icon: .toolTrace, title: "Trace an image", detail: "PNG, JPEG or PSD → cut line") { pick([.image]) }
                    StartCard(icon: .openDocument, title: "Silhouette Studio file", detail: "Opens a .studio3") { pick([.studio3]) }
                }
                HStack(alignment: .firstTextBaseline) {
                    heading("RECENT")
                    Spacer()
                    if !recent.isEmpty {
                        Picker("Show recent files as", selection: $recentLayout) {
                            Image(.viewGrid).accessibilityLabel("Grid").tag("grid")
                            Image(.viewList).accessibilityLabel("List").tag("list")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .help("Show recent files as")
                    }
                }
                .padding(.top, 32)
                if recent.isEmpty {
                    Text("The files you open show up here.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 30)
                } else if shownLayout == "list" {
                    VStack(spacing: 0) {
                        ForEach(recent, id: \.self) { url in
                            RecentRow(url: url).contextMenu { recentMenu(url) }
                            Divider()
                        }
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 14)], alignment: .leading, spacing: 14) {
                        ForEach(recent, id: \.self) { url in RecentCard(url: url).contextMenu { recentMenu(url) } }
                    }
                }
                Text("Drop a file anywhere on this window to open it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
            }
            .padding(.horizontal, 36)
        }
    }

    /// A recent file's right-click menu, as Illustrator's and Final Cut's.
    @ViewBuilder private func recentMenu(_ url: URL) -> some View {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Remove from Recents") { removeFromRecents(url) }
    }

    /// Out of this list and of File › Open Recent (AppKit can only clear the whole list: the others go back in, in the same
    /// order). A hidden test's list (CUTLINE_TEST_RECENT) only leaves the screen: the owner's stays as it is.
    private func removeFromRecents(_ url: URL) {
        recent.removeAll { $0 == url }
        #if DEBUG
        if DebugHooks.recentForTest != nil { return }
        #endif
        let controller = NSDocumentController.shared
        let kept = controller.recentDocumentURLs.filter { $0.standardizedFileURL != url.standardizedFileURL }
        controller.clearRecentDocuments(nil)
        for other in kept.reversed() { controller.noteNewRecentDocumentURL(other) }
        RecentFiles.set(kept)
    }

    /// The layout picked, or the hidden test's (CUTLINE_TEST_RECENT_LAYOUT, not saved: a test copy shares the owner's
    /// preferences).
    private var shownLayout: String {
        #if DEBUG
        if let test = DebugHooks.recentLayout { return test }
        #endif
        return recentLayout
    }

    private func heading(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 10)
    }

    /// Image to trace (a new document asks what to do with it) or a .studio3 to open.
    private func pick(_ kinds: [UTType]) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = kinds
        panel.begin { answer in
            if answer == .OK, let url = panel.url { StartScreen.open([url]) }
        }
    }
}

/// One of the ways to start.
private struct StartCard: View {
    let icon: ImageResource
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(icon).resizable().frame(width: 24, height: 24)
                    .frame(width: 46, height: 46)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(.quaternary.opacity(over ? 0.9 : 0.5), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
    }
}

/// A recent file: its page drawn small, the name, the kind and when it changed.
private struct RecentCard: View {
    let url: URL
    @State private var preview: CGImage?
    @State private var over = false

    var body: some View {
        Button {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Rectangle().fill(.black.opacity(0.18))
                    if let preview {
                        Image(decorative: preview, scale: 2).resizable().aspectRatio(contentMode: .fit)
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                            .padding(10)
                    } else {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 64, height: 64)
                    }
                }
                .frame(height: 170)
                VStack(alignment: .leading, spacing: 3) {
                    Text(url.deletingPathExtension().lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(kind).font(.caption).foregroundStyle(.secondary)
                    if let date { Text(date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary) }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(.quaternary.opacity(over ? 0.9 : 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(url.path)
        // 2 px per point of a 150 pt wide page.
        .task { preview = PagePreview.image(of: url, width: 300) }
    }

    private var kind: LocalizedStringKey { Self.kind(of: url) }

    private var date: Date? { Self.date(of: url) }

    static func kind(of url: URL) -> LocalizedStringKey {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .studio3) == true ? "Silhouette Studio" : "Cutline"
    }

    static func date(of url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
}

/// A recent file as a row of the list: its page drawn small, the name, the kind and when it changed.
private struct RecentRow: View {
    let url: URL
    @State private var preview: CGImage?
    @State private var over = false

    var body: some View {
        Button {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    if let preview {
                        Image(decorative: preview, scale: 2).resizable().aspectRatio(contentMode: .fit)
                            .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    } else {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 32, height: 32)
                    }
                }
                .frame(width: 54, height: 42)
                Text(url.deletingPathExtension().lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(RecentCard.kind(of: url)).font(.callout).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                Group {
                    if let date = RecentCard.date(of: url) { Text(date, format: .relative(presentation: .named)) } else { Text(verbatim: "") }
                }
                .font(.callout).foregroundStyle(.secondary).frame(width: 130, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(over ? 0.7 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(url.path)
        // 2 px per point of a 40 pt wide page.
        .task { preview = PagePreview.image(of: url, width: 80) }
    }
}
