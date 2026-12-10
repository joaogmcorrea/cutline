// Workspaces as in Illustrator (owner's request, 10/12/2026; Feature.workspaces, on only with Feature.panelDock): a
// workspace is a panel layout (PanelLayout.swift) plus whether Tools and the Control Bar show. Window › Workspace and
// the switcher in the toolbar list the built-in ones (they can't be renamed or deleted, and a later version can improve
// them) and the user's. Moving the panels changes the active workspace at once: it shows as modified until Reset (back
// to the saved one) or Save Changes (the user's only). Switching away keeps the change, and coming back brings it.
// Saved in the "workspaces" preference (JSON); "panelLayout" stays the live layout, so an older version opens as before.
// Back Up Settings… carries the user's workspaces to another Mac (SettingsBackup.swift).
import AppKit
import SwiftUI

enum Workspaces {
    static var enabled: Bool { Feature.workspaces.isOn && Feature.panelDock.isOn }
}

struct Workspace: Codable, Equatable, Identifiable {
    /// A built-in's raw value, or a UUID for the user's.
    var id: String
    var name: String
    var layout: PanelLayout
    var toolsVisible = true
    var controlBarVisible = true

    private enum CodingKeys: String, CodingKey { case id, name, layout, toolsVisible, controlBarVisible }

    init(id: String, name: String, layout: PanelLayout, toolsVisible: Bool = true, controlBarVisible: Bool = true) {
        self.id = id
        self.name = name
        self.layout = layout
        self.toolsVisible = toolsVisible
        self.controlBarVisible = controlBarVisible
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        layout = try c.decode(PanelLayout.self, forKey: .layout)
        layout.normalize()
        toolsVisible = try c.decodeIfPresent(Bool.self, forKey: .toolsVisible) ?? true
        controlBarVisible = try c.decodeIfPresent(Bool.self, forKey: .controlBarVisible) ?? true
    }

    var isBuiltIn: Bool { BuiltInWorkspace(rawValue: id) != nil }

    /// Same panels, in the same places, and the same bars (the ids that change on every drag aside).
    func sameArrangement(as other: Workspace) -> Bool {
        var mine = layout, theirs = other.layout
        mine.normalize()
        theirs.normalize()
        return mine.arrangement == theirs.arrangement && toolsVisible == other.toolsVisible
            && controlBarVisible == other.controlBarVisible
    }
}

/// The ones that come with the app, from the panels there are (SidePanel.swift).
enum BuiltInWorkspace: String, CaseIterable {
    case essentials, cutting, drawing, compact

    var name: String {
        switch self {
        case .essentials: String(localized: "Essentials")
        // Its own key: "Cutting" is the machine's state (Cortando).
        case .cutting: String(localized: "Cutting (workspace)", defaultValue: "Cutting")
        case .drawing: String(localized: "Drawing")
        case .compact: String(localized: "Compact")
        }
    }

    var workspace: Workspace { Workspace(id: rawValue, name: name, layout: layout) }

    private var layout: PanelLayout {
        switch self {
        case .essentials:
            return .standard
        case .cutting:
            // Page, Nest, Offset and Layers in sight; the drawing panels in icons.
            return PanelLayout(columns: [
                PanelColumn(iconized: true, groups: [PanelGroup([.color, .gradient]), PanelGroup([.stroke]), PanelGroup([.pathfinder]),
                                                     PanelGroup([.character, .paragraph]), PanelGroup([.links])]),
                PanelColumn(iconized: false, groups: [PanelGroup([.page]), PanelGroup([.nest]), PanelGroup([.offset]),
                                                      PanelGroup([.layers, .artboards])]),
            ])
        case .drawing:
            // Color, Stroke, Pathfinder, type and Layers in sight; Page, Links and Nest in icons.
            return PanelLayout(columns: [
                PanelColumn(iconized: true, groups: [PanelGroup([.page]), PanelGroup([.links]), PanelGroup([.nest])]),
                PanelColumn(iconized: false, groups: [PanelGroup([.color, .gradient]), PanelGroup([.stroke]),
                                                      PanelGroup([.pathfinder, .offset]), PanelGroup([.character, .paragraph]),
                                                      PanelGroup([.layers, .artboards])]),
            ])
        case .compact:
            // Every panel in icons, for small screens.
            return PanelLayout(columns: [
                PanelColumn(iconized: true, groups: [PanelGroup([.page]), PanelGroup([.color, .gradient]), PanelGroup([.stroke]),
                                                     PanelGroup([.character, .paragraph]), PanelGroup([.layers, .artboards]),
                                                     PanelGroup([.pathfinder, .offset]), PanelGroup([.links]), PanelGroup([.nest])]),
            ])
        }
    }
}

struct WorkspaceState: Codable, Equatable {
    var version = 1
    /// The user's, in the order they were made.
    var user: [Workspace] = []
    var active = BuiltInWorkspace.essentials.rawValue
    /// The change kept for each workspace switched away from while modified.
    var modified: [String: Workspace] = [:]

    private enum CodingKeys: String, CodingKey { case version, user, active, modified }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        user = try c.decodeIfPresent([Workspace].self, forKey: .user) ?? []
        active = try c.decodeIfPresent(String.self, forKey: .active) ?? BuiltInWorkspace.essentials.rawValue
        modified = try c.decodeIfPresent([String: Workspace].self, forKey: .modified) ?? [:]
    }
}

/// Window › Tools and Window › Control Bar (MainWindow.swift), which a workspace also keeps.
private enum WindowBars {
    static let toolsKey = "ferramentasVisiveis", controlBarKey = "barraControleVisivel"
    #if DEBUG
    /// A hidden test copy shares the owner's preferences: its bars stay here.
    static var memory: (tools: Bool, controlBar: Bool)?
    #endif

    static var tools: Bool {
        #if DEBUG
        if let memory { return memory.tools }
        #endif
        return UserDefaults.standard.object(forKey: toolsKey) as? Bool ?? true
    }

    static var controlBar: Bool {
        #if DEBUG
        if let memory { return memory.controlBar }
        #endif
        return UserDefaults.standard.object(forKey: controlBarKey) as? Bool ?? true
    }

    static func set(tools: Bool, controlBar: Bool) {
        #if DEBUG
        if DebugHooks.hidden { return memory = (tools, controlBar) }
        #endif
        UserDefaults.standard.set(tools, forKey: toolsKey)
        UserDefaults.standard.set(controlBar, forKey: controlBarKey)
    }
}

@Observable
final class WorkspaceStore {
    static let shared = WorkspaceStore()
    static let key = "workspaces"

    private(set) var state: WorkspaceState
    /// Read again by the views when the bars change (they aren't observed: they're preferences).
    private var barsVersion = 0

    private init() {
        let saved = Self.load()
        state = saved ?? Self.firstState()
        if saved == nil { save() }
    }

    private static func load() -> WorkspaceState? {
        guard let text = UserDefaults.standard.string(forKey: key), let data = text.data(using: .utf8),
              var state = try? JSONDecoder().decode(WorkspaceState.self, from: data) else { return nil }
        if BuiltInWorkspace(rawValue: state.active) == nil, !state.user.contains(where: { $0.id == state.active }) {
            state.active = BuiltInWorkspace.essentials.rawValue
        }
        return state
    }

    /// The first time: panels the user already arranged become "My Workspace", the active one; otherwise Essentials.
    private static func firstState() -> WorkspaceState {
        var state = WorkspaceState()
        let live = Workspace(id: UUID().uuidString, name: String(localized: "My Workspace"), layout: PanelDockStore.shared.layout,
                             toolsVisible: WindowBars.tools, controlBarVisible: WindowBars.controlBar)
        if !live.sameArrangement(as: BuiltInWorkspace.essentials.workspace) {
            state.user = [live]
            state.active = live.id
        }
        return state
    }

    private func save() {
        #if DEBUG
        // A hidden test copy shares the owner's preferences (same bundle id): its changes stay in memory.
        if DebugHooks.hidden { return }
        #endif
        guard let data = try? JSONEncoder().encode(state), let text = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(text, forKey: Self.key)
    }

    // MARK: Reading

    var all: [Workspace] { BuiltInWorkspace.allCases.map(\.workspace) + state.user }

    func saved(_ id: String) -> Workspace? {
        BuiltInWorkspace(rawValue: id)?.workspace ?? state.user.first { $0.id == id }
    }

    /// The active one as saved.
    var active: Workspace { saved(state.active) ?? BuiltInWorkspace.essentials.workspace }

    /// What the windows show now.
    var current: Workspace {
        _ = barsVersion
        var now = active
        now.layout = PanelDockStore.shared.layout
        now.toolsVisible = WindowBars.tools
        now.controlBarVisible = WindowBars.controlBar
        return now
    }

    var isModified: Bool { !current.sameArrangement(as: active) }

    /// Another workspace already has the name (case aside).
    func isTaken(_ name: String, except id: String? = nil) -> Bool {
        all.contains { $0.id != id && $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    func builtInNamed(_ name: String) -> Bool {
        BuiltInWorkspace.allCases.contains { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    /// The name, or "Name 2", "Name 3"… when it's taken.
    func uniqueName(_ base: String) -> String {
        guard isTaken(base) else { return base }
        var n = 2
        while isTaken("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: Changing

    /// The bars were switched in the Window menu.
    func barsChanged() { barsVersion += 1 }

    func switchTo(_ id: String) {
        guard id != state.active, let target = saved(id) else { return }
        state.modified[state.active] = isModified ? current : nil
        state.active = id
        show(state.modified[id] ?? target)
        save()
    }

    /// Back to the saved arrangement.
    func reset() {
        state.modified[state.active] = nil
        show(active)
        save()
    }

    /// The user's workspace takes the arrangement it has now.
    func saveChanges() {
        guard let i = state.user.firstIndex(where: { $0.id == state.active }) else { return }
        let now = current
        state.user[i].layout = now.layout
        state.user[i].toolsVisible = now.toolsVisible
        state.user[i].controlBarVisible = now.controlBarVisible
        state.modified[state.active] = nil
        save()
    }

    /// New Workspace…: the arrangement as it is now, under that name, made the active one. A name of the user's is
    /// replaced (asked before); the change it came from goes into it, and the workspace it came from goes back to saved.
    func create(_ name: String) {
        let now = current
        let id: String
        if let i = state.user.firstIndex(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            id = state.user[i].id
            state.user[i] = Workspace(id: id, name: name, layout: now.layout, toolsVisible: now.toolsVisible,
                                      controlBarVisible: now.controlBarVisible)
        } else {
            id = UUID().uuidString
            state.user.append(Workspace(id: id, name: name, layout: now.layout, toolsVisible: now.toolsVisible,
                                        controlBarVisible: now.controlBarVisible))
        }
        state.modified[state.active] = nil
        state.modified[id] = nil
        state.active = id
        save()
    }

    /// False when the name is empty or another workspace has it (built-ins keep theirs).
    @discardableResult
    func rename(_ id: String, to name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !isTaken(name, except: id), let i = state.user.firstIndex(where: { $0.id == id }) else { return false }
        state.user[i].name = name
        save()
        return true
    }

    /// A copy of the saved one, "Name Copy", right after the user's ones.
    @discardableResult
    func duplicate(_ id: String) -> String? {
        guard var copy = saved(id) else { return nil }
        copy.id = UUID().uuidString
        copy.name = uniqueName(String(localized: "\(copy.name) Copy"))
        state.user.append(copy)
        save()
        return copy.id
    }

    /// The user's only; deleting the active one goes back to Essentials.
    func delete(_ id: String) {
        guard state.user.contains(where: { $0.id == id }) else { return }
        state.user.removeAll { $0.id == id }
        state.modified[id] = nil
        if state.active == id {
            state.active = BuiltInWorkspace.essentials.rawValue
            show(state.modified[state.active] ?? active)
        }
        save()
    }

    /// Workspaces from a file (SettingsBackup.swift): each a new one of the user's. With a name already in use, `replace`
    /// changes the user's workspace with that name (a built-in's name is never replaced); otherwise it comes in as
    /// "Name 2". Returns the file's id → the id here, and what happened to each, for the log.
    @discardableResult
    func add(_ list: [Workspace], replace: Bool) -> (ids: [String: String], log: [String]) {
        var ids: [String: String] = [:], log: [String] = []
        for var incoming in list {
            let name = incoming.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            if replace, let i = state.user.firstIndex(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
                incoming.id = state.user[i].id
                incoming.name = state.user[i].name
                state.user[i] = incoming
                state.modified[incoming.id] = nil
                if state.active == incoming.id { show(incoming) }
                ids[incoming.id] = incoming.id
                log.append("replaced \(incoming.name)")
                continue
            }
            let fileID = incoming.id
            incoming.id = UUID().uuidString
            incoming.name = uniqueName(name)
            state.user.append(incoming)
            ids[fileID] = incoming.id
            log.append(incoming.name == name ? "added \(name)" : "added \(name) as \(incoming.name)")
        }
        save()
        return (ids, log)
    }

    private func show(_ workspace: Workspace) {
        PanelDockStore.shared.apply(workspace.layout)
        WindowBars.set(tools: workspace.toolsVisible, controlBar: workspace.controlBarVisible)
        barsVersion += 1
    }

    #if DEBUG
    /// CUTLINE_TEST_WORKSPACES's tools:0 and controlBar:1 (DebugHooks.swift).
    func setBarsForTest(tools: Bool? = nil, controlBar: Bool? = nil) {
        WindowBars.set(tools: tools ?? WindowBars.tools, controlBar: controlBar ?? WindowBars.controlBar)
        barsVersion += 1
    }

    /// One line for the tests' logs.
    var summary: String {
        let users = state.user.map(\.name).joined(separator: ",")
        let kept = state.modified.keys.compactMap { saved($0)?.name }.sorted().joined(separator: ",")
        return "active=\(active.name) modified=\(isModified ? "yes" : "no") user=[\(users)] kept=[\(kept)] "
            + "tools=\(current.toolsVisible ? 1 : 0) controlBar=\(current.controlBarVisible ? 1 : 0) | "
            + PanelDockStore.shared.layout.summary
    }
    #endif
}

// MARK: - Menus

/// Window › Workspace and the toolbar's switcher: the workspaces (a check on the active one), then New, Save Changes,
/// Reset and Manage.
struct WorkspaceMenuItems: View {
    private let store = WorkspaceStore.shared

    var body: some View {
        let active = store.state.active
        let modified = store.isModified
        ForEach(BuiltInWorkspace.allCases.map(\.workspace)) { item(for: $0, active: active, modified: modified) }
        if !store.state.user.isEmpty {
            Divider()
            ForEach(store.state.user) { item(for: $0, active: active, modified: modified) }
        }
        Divider()
        Button("New Workspace…") { WorkspaceActions.newWorkspace() }
        if !store.active.isBuiltIn {
            Button("Save Changes to “\(store.active.name)”") { store.saveChanges() }
                .disabled(!modified)
        }
        Button("Reset “\(store.active.name)”") { store.reset() }
            .disabled(!modified)
        Button("Manage Workspaces…") { WorkspaceActions.manage() }
    }

    private func item(for workspace: Workspace, active: String, modified: Bool) -> some View {
        let isActive = workspace.id == active
        return Toggle(isOn: Binding(get: { isActive }, set: { if $0 { store.switchTo(workspace.id) } })) {
            if isActive && modified {
                Text("\(workspace.name) (Modified)")
            } else {
                Text(verbatim: workspace.name)
            }
        }
    }
}

/// In the toolbar, left of the machine: the active workspace's name, the menu above when clicked.
struct WorkspaceSwitcher: View {
    private let store = WorkspaceStore.shared
    @AppStorage("ferramentasVisiveis") private var toolsVisible = true
    @AppStorage("barraControleVisivel") private var controlBarVisible = true

    var body: some View {
        Menu {
            WorkspaceMenuItems()
        } label: {
            Text(verbatim: store.active.name)
        }
        .fixedSize()
        .help("Workspace: the arrangement of the panels, Tools and the Control Bar")
        .onChange(of: toolsVisible) { store.barsChanged() }
        .onChange(of: controlBarVisible) { store.barsChanged() }
    }
}

// MARK: - Dialogs

enum WorkspaceActions {
    /// New Workspace…: asks the name; a built-in's name is refused, a name of the user's is replaced after asking.
    static func newWorkspace() {
        let store = WorkspaceStore.shared
        let alert = NSAlert()
        alert.messageText = String(localized: "New Workspace")
        alert.informativeText = String(localized: "Saves the panels as they are now, with Tools and the Control Bar, under this name.")
        let field = NSTextField(string: store.active.isBuiltIn ? "" : store.active.name)
        field.placeholderString = String(localized: "Name")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Create"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return NSSound.beep() }
        if store.builtInNamed(name) {
            let refused = NSAlert()
            refused.messageText = String(localized: "“\(name)” is the name of a built-in workspace. Choose another name.")
            refused.runModal()
            return
        }
        if store.isTaken(name) {
            let ask = NSAlert()
            ask.messageText = String(localized: "A workspace named “\(name)” already exists. Replace it?")
            ask.addButton(withTitle: String(localized: "Replace"))
            ask.addButton(withTitle: String(localized: "Cancel"))
            guard ask.runModal() == .alertFirstButtonReturn else { return }
        }
        store.create(name)
    }

    /// Manage Workspaces…: a sheet on the front window (a window of its own when there is none).
    static func manage() {
        let host = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.windowController?.document != nil }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.contentViewController = NSHostingController(rootView: ManageWorkspacesView {
            if let parent = sheet.sheetParent { parent.endSheet(sheet) } else { sheet.close() }
        })
        if let host, host.attachedSheet == nil {
            host.beginSheet(sheet)
        } else {
            sheet.title = String(localized: "Manage Workspaces")
            sheet.center()
            sheet.makeKeyAndOrderFront(nil)
        }
    }

    /// Workspaces from a .cutlinesettings file (the workspaces only); names already in use ask Keep Both or Replace.
    static func importWorkspaces() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.cutlineSettings]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try SettingsBackup.read(url)
            guard let list = file.workspaces, !list.isEmpty else {
                let none = NSAlert()
                none.messageText = String(localized: "This file has no workspaces.")
                none.runModal()
                return
            }
            let store = WorkspaceStore.shared
            var replace = false
            if list.contains(where: { store.isTaken($0.name) && !store.builtInNamed($0.name) }) {
                guard let choice = askKeepOrReplace() else { return }
                replace = choice
            }
            store.add(list, replace: replace)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Keep Both (false), Replace (true) or Cancel (nil).
    static func askKeepOrReplace() -> Bool? {
        let ask = NSAlert()
        ask.messageText = String(localized: "Some workspaces have names already in use.")
        ask.informativeText = String(localized: "Keep Both brings them in with a number after the name; Replace changes yours.")
        ask.addButton(withTitle: String(localized: "Keep Both"))
        ask.addButton(withTitle: String(localized: "Replace"))
        ask.addButton(withTitle: String(localized: "Cancel"))
        switch ask.runModal() {
        case .alertFirstButtonReturn: return false
        case .alertSecondButtonReturn: return true
        default: return nil
        }
    }

    /// One workspace to a .cutlinesettings file, to pass to someone else.
    static func export(_ workspace: Workspace) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.cutlineSettings]
        panel.nameFieldStringValue = workspace.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsBackup.write(SettingsBackup.file(workspaces: [workspace]), to: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

/// The list of workspaces: rename the user's in place, duplicate, delete, import and export them. The built-in ones show
/// a lock.
struct ManageWorkspacesView: View {
    let done: () -> Void
    private let store = WorkspaceStore.shared
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Manage Workspaces")
                .font(.headline)
            List(selection: $selection) {
                ForEach(store.all) { workspace in
                    row(workspace).tag(workspace.id)
                }
            }
            .frame(width: 380, height: 260)
            HStack {
                Button("Duplicate") { if let selection, let id = store.duplicate(selection) { self.selection = id } }
                    .disabled(selection == nil)
                Button("Delete") { if let selection { store.delete(selection); self.selection = nil } }
                    .disabled(selection.flatMap(store.saved)?.isBuiltIn ?? true)
                Spacer()
                Button("Import…") { WorkspaceActions.importWorkspaces() }
                Button("Export…") { if let workspace = selection.flatMap(store.saved) { WorkspaceActions.export(workspace) } }
                    .disabled(selection.flatMap(store.saved)?.isBuiltIn ?? true)
            }
            HStack {
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    @ViewBuilder
    private func row(_ workspace: Workspace) -> some View {
        HStack(spacing: 6) {
            if workspace.isBuiltIn {
                Text(verbatim: workspace.name)
                Spacer()
                Image(systemName: "lock")
                    .foregroundStyle(.secondary)
                    .help("Built-in workspaces can't be renamed or deleted.")
            } else {
                WorkspaceNameField(workspace: workspace)
                Spacer()
            }
            if workspace.id == store.state.active {
                Image(systemName: "checkmark")
                    .foregroundStyle(.secondary)
                    .help("The active workspace")
            }
        }
    }
}

/// A user's workspace's name, edited in place; a name that's empty or taken goes back to the old one.
private struct WorkspaceNameField: View {
    let workspace: Workspace
    @State private var draft = ""

    var body: some View {
        TextField("Name", text: $draft)
            .textFieldStyle(.plain)
            .labelsHidden()
            .onAppear { draft = workspace.name }
            .onChange(of: workspace.name) { _, name in draft = name }
            .onSubmit(commit)
            .onDisappear(perform: commit)
    }

    private func commit() {
        guard draft != workspace.name else { return }
        if !WorkspaceStore.shared.rename(workspace.id, to: draft) {
            NSSound.beep()
            draft = workspace.name
        }
    }
}
