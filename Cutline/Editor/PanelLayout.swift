// The side panels' layout as in Illustrator (owner's request, 09/12/2026; Feature.panelDock): columns, each open (the
// panels in sight) or in icons; in each column, groups of panels in tabs, one group per row, a row minimized to its
// tabs; and groups floating over the canvas. The view is in PanelDock.swift. The layout is an app preference
// ("panelLayout", JSON); the first time it comes from the keys of the side panel before it (SidePanel.swift), which stay
// as they were so an older version still opens the same way.
import Foundation

extension Panel: Codable {}

/// Panels in tabs: a row of a column, a block of icons, or a group floating over the canvas.
struct PanelGroup: Codable, Equatable, Identifiable {
    var id = UUID()
    var tabs: [Panel]
    /// The tab in front.
    var active: Panel
    /// Only the tabs show (a row of an open column).
    var minimized = false
    /// Set by dragging the divider below the row; nil = its content's height (Layers, Artboards and Links: the rest of
    /// the column).
    var height: Double?

    init(_ tabs: [Panel], minimized: Bool = false) {
        self.tabs = tabs
        active = tabs.first ?? .page
        self.minimized = minimized
    }

    private enum CodingKeys: String, CodingKey { case id, tabs, active, minimized, height }

    /// A panel a later version added (unknown here) is left out.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        tabs = try c.decode([String].self, forKey: .tabs).compactMap(Panel.init(rawValue:))
        active = (try? c.decode(String.self, forKey: .active)).flatMap(Panel.init(rawValue:)) ?? tabs.first ?? .page
        minimized = try c.decodeIfPresent(Bool.self, forKey: .minimized) ?? false
        height = try c.decodeIfPresent(Double.self, forKey: .height)
    }

    /// The tabs of released features (ReleaseGate.swift).
    var shownTabs: [Panel] { tabs.filter(\.isAvailable) }

    /// The tab in front, among the shown ones.
    var shownActive: Panel? { active.isAvailable && tabs.contains(active) ? active : shownTabs.first }

    /// A group with Layers, Artboards or Links takes the rest of the column's height (whichever tab is in front).
    var fillsColumn: Bool { !minimized && height == nil && shownTabs.contains(where: Self.lists.contains) }

    static let lists: Set<Panel> = [.layers, .artboards, .links]
}

/// A column of the dock, on the right of the window.
struct PanelColumn: Codable, Equatable, Identifiable {
    var id = UUID()
    /// Icons only (each group opens beside them when clicked), or open with the panels in sight.
    var iconized: Bool
    var groups: [PanelGroup]
}

/// A group over the canvas.
struct FloatingGroup: Codable, Equatable, Identifiable {
    var group: PanelGroup
    /// Top-left corner, in points from the dock's top-left (kept inside the window when it shrinks).
    var x: Double
    var y: Double
    var id: UUID { group.id }
}

/// What is dragged: one panel (by its tab or icon) or a whole group (by the empty part of its tab bar or its grip).
enum DockPiece: Equatable {
    case tab(Panel)
    case group(UUID)
}

/// Where it is dropped.
enum DockDrop: Equatable {
    /// Into a group's tabs (or a block of icons), before the tab at `index`.
    case join(group: UUID, index: Int)
    /// A new row of `column`, before the row at `index`.
    case row(column: UUID, index: Int)
    /// A new open column, before the column at `index`.
    case column(index: Int)
    /// Floating over the canvas, its top-left corner there.
    case float(x: Double, y: Double)
}

struct PanelLayout: Codable, Equatable {
    var columns: [PanelColumn]
    var floating: [FloatingGroup] = []
    /// Unchecked in the Window menu.
    var hidden: [Panel] = []
    /// The group each hidden panel was in (raw value → group), to go back to it.
    var homes: [String: UUID] = [:]

    private enum CodingKeys: String, CodingKey { case columns, floating, hidden, homes }

    init(columns: [PanelColumn], floating: [FloatingGroup] = [], hidden: [Panel] = []) {
        self.columns = columns
        self.floating = floating
        self.hidden = hidden
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        columns = try c.decode([PanelColumn].self, forKey: .columns)
        floating = try c.decodeIfPresent([FloatingGroup].self, forKey: .floating) ?? []
        hidden = (try c.decodeIfPresent([String].self, forKey: .hidden) ?? []).compactMap(Panel.init(rawValue:))
        homes = try c.decodeIfPresent([String: UUID].self, forKey: .homes) ?? [:]
    }

    /// The arrangement without the ids that change on every drag (a workspace is "modified" when this differs,
    /// Editor/Workspaces.swift): columns, their groups' tabs, front tab, minimized and height, floating groups and where
    /// they are, the hidden panels.
    var arrangement: String {
        func group(_ g: PanelGroup) -> String {
            g.tabs.map(\.rawValue).joined(separator: "|") + ">" + g.active.rawValue + (g.minimized ? "-" : "")
                + (g.height.map { "@\(Int($0.rounded()))" } ?? "")
        }
        let open = columns.map { ($0.iconized ? "i[" : "o[") + $0.groups.map(group).joined(separator: ",") + "]" }
        let floats = floating.map { "f[\(group($0.group))@\(Int($0.x.rounded())),\(Int($0.y.rounded()))]" }
        return (open + floats + ["h[" + hidden.map(\.rawValue).sorted().joined(separator: ",") + "]"]).joined(separator: " ")
    }

    // MARK: The two starting layouts

    /// New installs and Window › Reset Panel Layout: Pathfinder | Offset, Links and Nest in icons; in the open column Page,
    /// Color | Gradient, Stroke, Character | Paragraph (minimized) and Layers | Artboards.
    static var standard: PanelLayout {
        PanelLayout(columns: [
            PanelColumn(iconized: true, groups: [PanelGroup([.pathfinder, .offset]), PanelGroup([.links]), PanelGroup([.nest])]),
            PanelColumn(iconized: false, groups: [PanelGroup([.page]), PanelGroup([.color, .gradient]), PanelGroup([.stroke]),
                                                  PanelGroup([.character, .paragraph], minimized: true),
                                                  PanelGroup([.layers, .artboards])]),
        ])
    }

    /// From the side panel's keys (SidePanel.swift): each panel a group of its own, in the saved order; the collapsed ones
    /// in the icon column, the pinned ones in the open one, the hidden ones still hidden. It looks as it did.
    static func migrated(order: String, collapsed: String, hidden: String) -> PanelLayout {
        let hiddenOnes = Panel.parsedSet(hidden)
        let collapsedOnes = Panel.collapsedSet(collapsed)
        let shown = Panel.ordered(order).filter { !hiddenOnes.contains($0) }
        let icons = shown.filter { collapsedOnes.contains($0) }, pinned = shown.filter { !collapsedOnes.contains($0) }
        var columns: [PanelColumn] = []
        if !icons.isEmpty { columns.append(PanelColumn(iconized: true, groups: icons.map { PanelGroup([$0]) })) }
        if !pinned.isEmpty { columns.append(PanelColumn(iconized: false, groups: pinned.map { PanelGroup([$0]) })) }
        var layout = PanelLayout(columns: columns, hidden: Panel.allCases.filter { hiddenOnes.contains($0) })
        layout.normalize()
        return layout
    }

    /// Every panel once, in a group or hidden; a panel the layout doesn't have yet (a newer one) goes as a new group at
    /// the end of the icon column (as Nest started as an icon).
    mutating func normalize() {
        var seen = Set<Panel>()
        func keepNew(_ tabs: [Panel]) -> [Panel] { tabs.filter { seen.insert($0).inserted } }
        for c in columns.indices {
            for g in columns[c].groups.indices { columns[c].groups[g].tabs = keepNew(columns[c].groups[g].tabs) }
        }
        for f in floating.indices { floating[f].group.tabs = keepNew(floating[f].group.tabs) }
        hidden = keepNew(hidden)
        for panel in Panel.allCases where !seen.contains(panel) {
            if let c = columns.firstIndex(where: \.iconized) ?? columns.indices.last {
                columns[c].groups.append(PanelGroup([panel]))
            } else {
                columns.append(PanelColumn(iconized: true, groups: [PanelGroup([panel])]))
            }
        }
        cleanUp()
    }

    /// Groups left without tabs and columns left without groups go away; each group's front tab is one of its own.
    mutating func cleanUp() {
        for c in columns.indices { columns[c].groups.removeAll { $0.tabs.isEmpty } }
        columns.removeAll { $0.groups.isEmpty }
        floating.removeAll { $0.group.tabs.isEmpty }
        modifyGroups { if !$0.tabs.contains($0.active), let first = $0.tabs.first { $0.active = first } }
    }

    // MARK: Finding

    var allGroups: [PanelGroup] { columns.flatMap(\.groups) + floating.map(\.group) }

    func group(_ id: UUID) -> PanelGroup? { allGroups.first { $0.id == id } }

    func group(containing panel: Panel) -> PanelGroup? { allGroups.first { $0.tabs.contains(panel) } }

    func column(of group: UUID) -> PanelColumn? { columns.first { $0.groups.contains { $0.id == group } } }

    func isFloating(_ group: UUID) -> Bool { floating.contains { $0.id == group } }

    /// The columns with something released to show.
    var shownColumns: [PanelColumn] { columns.filter { $0.groups.contains { !$0.shownTabs.isEmpty } } }

    /// Space the dock takes on the right of the window (its columns and margins), for the rulers and the free area.
    var busyWidth: Double {
        let shown = shownColumns
        guard !shown.isEmpty else { return 0 }
        let widths = shown.reduce(0) { $0 + ($1.iconized ? SidePanel.stripWidth : SidePanel.width) }
        return widths + 8 * Double(shown.count - 1) + 24
    }

    // MARK: Changing

    mutating func modifyGroup(_ id: UUID, _ change: (inout PanelGroup) -> Void) {
        for c in columns.indices {
            if let g = columns[c].groups.firstIndex(where: { $0.id == id }) { change(&columns[c].groups[g]); return }
        }
        if let f = floating.firstIndex(where: { $0.id == id }) { change(&floating[f].group) }
    }

    private mutating func modifyGroups(_ change: (inout PanelGroup) -> Void) {
        for c in columns.indices { for g in columns[c].groups.indices { change(&columns[c].groups[g]) } }
        for f in floating.indices { change(&floating[f].group) }
    }

    /// Takes the dragged piece out of where it is and returns a group with it. The place it leaves stays (empty) until
    /// `cleanUp`, so the indices of a drop still point where they did.
    private mutating func lift(_ piece: DockPiece) -> PanelGroup? {
        switch piece {
        case .tab(let panel):
            guard let source = group(containing: panel) else { return nil }
            modifyGroup(source.id) { $0.tabs.removeAll { $0 == panel } }
            return PanelGroup([panel])
        case .group(let id):
            guard let source = group(id) else { return nil }
            // The emptied place gets another id: the lifted group keeps its own (the icon opened beside it, the homes).
            modifyGroup(id) {
                $0.tabs = []
                $0.id = UUID()
            }
            return source
        }
    }

    private func sourceGroup(_ piece: DockPiece) -> PanelGroup? {
        switch piece {
        case .tab(let panel): group(containing: panel)
        case .group(let id): group(id)
        }
    }

    /// Drops a piece; false when nothing changes.
    @discardableResult
    mutating func move(_ piece: DockPiece, to drop: DockDrop) -> Bool {
        guard let source = sourceGroup(piece) else { return false }
        switch drop {
        case .join(let id, let index):
            guard let target = group(id) else { return false }
            if target.id == source.id {
                // Among its own tabs: another order.
                guard case .tab(let panel) = piece, let from = target.tabs.firstIndex(of: panel) else { return false }
                let to = index > from ? index - 1 : index
                guard to != from else { return false }
                modifyGroup(id) {
                    $0.tabs.remove(at: from)
                    $0.tabs.insert(panel, at: min(max(to, 0), $0.tabs.count))
                }
            } else {
                let moving: [Panel]
                if case .tab(let panel) = piece { moving = [panel] } else { moving = source.tabs }
                let opensRow = column(of: id).map { !$0.iconized } ?? false
                modifyGroup(source.id) { $0.tabs.removeAll { moving.contains($0) } }
                modifyGroup(id) {
                    $0.tabs.insert(contentsOf: moving, at: min(max(index, 0), $0.tabs.count))
                    $0.active = moving[0]
                    if opensRow { $0.minimized = false }
                }
            }
        case .row(let columnID, let index):
            guard let c = columns.firstIndex(where: { $0.id == columnID }) else { return false }
            // Dropped back where it is (a group alone in its row, above or below itself).
            if case .group(let id) = piece, let at = columns[c].groups.firstIndex(where: { $0.id == id }), index == at || index == at + 1 {
                return false
            }
            if case .tab = piece, source.tabs.count == 1, let at = columns[c].groups.firstIndex(where: { $0.id == source.id }),
               index == at || index == at + 1 {
                return false
            }
            guard let lifted = lift(piece) else { return false }
            columns[c].groups.insert(lifted, at: min(max(index, 0), columns[c].groups.count))
        case .column(let index):
            guard var lifted = lift(piece) else { return false }
            lifted.minimized = false
            columns.insert(PanelColumn(iconized: false, groups: [lifted]), at: min(max(index, 0), columns.count))
        case .float(let x, let y):
            if case .group(let id) = piece, let f = floating.firstIndex(where: { $0.id == id }) {
                floating[f].x = x
                floating[f].y = y
            } else {
                guard var lifted = lift(piece) else { return false }
                lifted.minimized = false
                lifted.height = nil
                floating.append(FloatingGroup(group: lifted, x: x, y: y))
            }
        }
        cleanUp()
        return true
    }

    /// Takes a group out of where it is (a column or floating), to put it somewhere else.
    private mutating func detach(_ id: UUID) -> PanelGroup? {
        guard let found = group(id) else { return nil }
        for c in columns.indices { columns[c].groups.removeAll { $0.id == id } }
        floating.removeAll { $0.id == id }
        return found
    }

    /// » / « at the top of a column.
    mutating func toggleIconized(_ column: UUID) {
        guard let c = columns.firstIndex(where: { $0.id == column }) else { return }
        columns[c].iconized.toggle()
    }

    mutating func toggleMinimized(_ group: UUID) { modifyGroup(group) { $0.minimized.toggle() } }

    /// ≡ › Collapse to Icons: to the end of the icon column (a new one on the left of the group's column if there's none).
    mutating func collapseToIcons(_ id: UUID) {
        let from = column(of: id).flatMap { c in columns.firstIndex { $0.id == c.id } }
        guard var moving = detach(id) else { return }
        moving.minimized = false
        if let c = columns.firstIndex(where: \.iconized) {
            columns[c].groups.append(moving)
        } else {
            columns.insert(PanelColumn(iconized: true, groups: [moving]), at: min(from ?? 0, columns.count))
        }
        cleanUp()
    }

    /// ≡ › Dock in Column: to the end of the first open column (a new one if there's none).
    mutating func dock(_ id: UUID) {
        guard var moving = detach(id) else { return }
        moving.minimized = false
        if let c = columns.firstIndex(where: { !$0.iconized }) {
            columns[c].groups.append(moving)
        } else {
            columns.append(PanelColumn(iconized: false, groups: [moving]))
        }
        cleanUp()
    }

    /// ≡ › Float: over the canvas, its top-left corner at (x, y).
    mutating func float(_ id: UUID, x: Double, y: Double) {
        guard var moving = detach(id) else { return }
        moving.minimized = false
        moving.height = nil
        floating.append(FloatingGroup(group: moving, x: x, y: y))
        cleanUp()
    }

    mutating func moveFloating(_ id: UUID, x: Double, y: Double) {
        guard let f = floating.firstIndex(where: { $0.id == id }) else { return }
        floating[f].x = x
        floating[f].y = y
    }

    mutating func setActive(_ panel: Panel) {
        guard let id = group(containing: panel)?.id else { return }
        modifyGroup(id) { $0.active = panel }
    }

    // MARK: Closing and showing (the Window menu)

    /// Closes tabs (≡ › Close, the Window menu, the × of a floating group): hidden, and the group they were in noted to
    /// go back to.
    mutating func close(_ panels: [Panel]) {
        for panel in panels {
            guard let id = group(containing: panel)?.id else { continue }
            homes[panel.rawValue] = id
            if !hidden.contains(panel) { hidden.append(panel) }
            modifyGroup(id) { $0.tabs.removeAll { $0 == panel } }
        }
        cleanUp()
    }

    /// Checked again in the Window menu: back to the group it was in (in front), or a new row at the end of the first
    /// open column.
    mutating func show(_ panel: Panel) {
        guard hidden.contains(panel) else { return }
        hidden.removeAll { $0 == panel }
        if let home = homes.removeValue(forKey: panel.rawValue), group(home) != nil {
            modifyGroup(home) {
                $0.tabs.append(panel)
                $0.active = panel
                $0.minimized = false
            }
        } else if let c = columns.firstIndex(where: { !$0.iconized }) {
            columns[c].groups.append(PanelGroup([panel]))
        } else {
            columns.append(PanelColumn(iconized: false, groups: [PanelGroup([panel])]))
        }
    }

    mutating func setShown(_ panel: Panel, _ shown: Bool) {
        if shown { show(panel) } else { close([panel]) }
    }

    // MARK: Text

    /// The layout in one line, for the test logs: [icons: pathfinder|offset, vinculos] [open: cor|degrade, …].
    var summary: String {
        func text(_ g: PanelGroup) -> String {
            g.tabs.map { $0 == g.active && g.tabs.count > 1 ? "*" + $0.rawValue : $0.rawValue }.joined(separator: "|")
                + (g.minimized ? "(min)" : "") + (g.height.map { "(h\(Int($0)))" } ?? "")
        }
        var parts = columns.map { "[\($0.iconized ? "icons" : "open"): \($0.groups.map(text).joined(separator: ", "))]" }
        parts += floating.map { "float(\(Int($0.x)),\(Int($0.y))): \(text($0.group))" }
        if !hidden.isEmpty { parts.append("hidden: " + hidden.map(\.rawValue).joined(separator: ",")) }
        return parts.joined(separator: " ")
    }
}

/// The layout every window shows (as in Illustrator), kept in the "panelLayout" preference.
@Observable
final class PanelDockStore {
    static let shared = PanelDockStore()
    static let key = "panelLayout"

    private(set) var layout: PanelLayout

    private init() {
        layout = Self.load()
        #if DEBUG
        for title in DebugHooks.closedSections {
            if let id = layout.allGroups.first(where: { $0.active.title == title })?.id { layout.modifyGroup(id) { $0.minimized = true } }
        }
        if let steps = DebugHooks.dockSteps {
            Self.run(steps, on: &layout)
            NSLog("CUTLINE_TEST dock layout: %@", layout.summary)
        }
        #endif
    }

    /// The saved layout; without one, the one from the side panel's keys (if they were ever changed) or the standard one.
    private static func load() -> PanelLayout {
        let defaults = UserDefaults.standard
        if let text = defaults.string(forKey: key), let data = text.data(using: .utf8),
           var layout = try? JSONDecoder().decode(PanelLayout.self, from: data) {
            layout.normalize()
            return layout
        }
        let oldKeys = ["ordemPaineis", "paineisRecolhidos", "paineisOcultos"]
        guard oldKeys.contains(where: { defaults.object(forKey: $0) != nil }) else { return .standard }
        return .migrated(order: defaults.string(forKey: "ordemPaineis") ?? "",
                         collapsed: defaults.string(forKey: "paineisRecolhidos") ?? Panel.defaultCollapsed,
                         hidden: defaults.string(forKey: "paineisOcultos") ?? "")
    }

    func change(_ edit: (inout PanelLayout) -> Void) {
        var new = layout
        edit(&new)
        guard new != layout else { return }
        layout = new
        save()
    }

    private func save() {
        #if DEBUG
        // A hidden test copy shares the owner's preferences (same bundle id): its changes stay in memory.
        if DebugHooks.hidden { return }
        #endif
        guard let data = try? JSONEncoder().encode(layout), let text = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(text, forKey: Self.key)
    }

    /// Window › Reset Panel Layout (the key itself is removed there): the standard layout.
    func reset() { layout = .standard }

    /// A workspace's layout (Editor/Workspaces.swift), saved as the one every window shows.
    func apply(_ new: PanelLayout) {
        var new = new
        new.normalize()
        guard new != layout else { return }
        layout = new
        save()
    }

    #if DEBUG
    /// CUTLINE_TEST_DOCK steps (DebugHooks.swift), one after the other.
    static func run(_ steps: [String], on layout: inout PanelLayout) {
        func panel(_ text: Substring) -> Panel? { Panel(rawValue: String(text)) }
        for step in steps {
            if step == "reset" {
                layout = .standard
                continue
            }
            let parts = step.split(separator: ":")
            guard let verb = parts.first, parts.count >= 2 else { NSLog("CUTLINE_TEST dock: unknown step %@", step); continue }
            let args = Array(parts.dropFirst())
            switch verb {
            case "tab", "group":
                // tab:traco>join:cor:1, group:cor>row:1:0, tab:offset>column:0, group:pathfinder>float:300,80
                let halves = step.dropFirst(verb.count + 1).split(separator: ">")
                guard halves.count == 2, let p = panel(halves[0]), let source = layout.group(containing: p) else { break }
                let piece: DockPiece = verb == "tab" ? .tab(p) : .group(source.id)
                let target = halves[1].split(separator: ":")
                var drop: DockDrop?
                switch target.first {
                case "join":
                    if target.count >= 2, let other = panel(target[1]), let g = layout.group(containing: other) {
                        drop = .join(group: g.id, index: target.count > 2 ? Int(target[2]) ?? g.tabs.count : g.tabs.count)
                    }
                case "row":
                    if target.count == 3, let c = Int(target[1]), let i = Int(target[2]), layout.columns.indices.contains(c) {
                        drop = .row(column: layout.columns[c].id, index: i)
                    }
                case "column":
                    if target.count == 2, let i = Int(target[1]) { drop = .column(index: i) }
                case "float":
                    let xy = target.count == 2 ? target[1].split(separator: ",").compactMap { Double($0) } : []
                    if xy.count == 2 { drop = .float(x: xy[0], y: xy[1]) }
                default: break
                }
                if let drop { layout.move(piece, to: drop) } else { NSLog("CUTLINE_TEST dock: bad drop in %@", step) }
            default:
                guard let p = panel(args[0]) else { NSLog("CUTLINE_TEST dock: unknown panel in %@", step); continue }
                let id = layout.group(containing: p)?.id
                switch verb {
                case "min": if let id { layout.toggleMinimized(id) }
                case "icons": if let id { layout.collapseToIcons(id) }
                case "dock": if let id { layout.dock(id) }
                case "front": layout.setActive(p)
                case "hide": layout.close([p])
                case "show": layout.show(p)
                case "fold": if let id, let c = layout.column(of: id) { layout.toggleIconized(c.id) }
                case "height": if let id, args.count == 2, let h = Double(args[1]) { layout.modifyGroup(id) { $0.height = h } }
                default: NSLog("CUTLINE_TEST dock: unknown step %@", step)
                }
            }
        }
    }
    #endif
}
