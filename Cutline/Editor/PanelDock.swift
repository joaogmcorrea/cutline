// The side panels as Illustrator's docks (owner's request, 09/12/2026; Feature.panelDock, until then SidePanel.swift):
// columns on the right, open or in icons (» / « at the top); in each, groups of panels in tabs, one group per row, a row
// minimized to its tabs (its arrow or a double click on a tab); groups floating over the canvas. A tab (or an icon) drags
// one panel, the empty part of a tab bar (or a group's grip) the whole group: into another group's tabs, between two
// rows, to the edge of a column (a new column) or over the canvas (floating). The layout is in PanelLayout.swift.
import SwiftUI

struct PanelDock: View {
    @Bindable var doc: Document
    private let store = PanelDockStore.shared
    @AppStorage("modoCor") private var colorMode = ColorMode.cmyk
    /// The group of an icon column opened beside it.
    @State private var flyout: UUID?
    @State private var drag: DockDrag?
    /// A row's height while its divider is dragged (saved when let go).
    @State private var resizing: Resize?
    @State private var size = CGSize.zero
    @State private var columnFrames: [UUID: CGRect] = [:]
    @State private var blockFrames: [UUID: CGRect] = [:]
    @State private var iconFrames: [Panel: CGRect] = [:]
    @State private var flyoutHeight = 0.0
    /// Where the tab bars, tabs, rows and cards are, read while dragging (keeping them doesn't redraw the dock).
    @State private var frames = DockFrames()
    /// The icon under the pointer and the one whose rich tip shows beside the column (Nest, Offset, Artboards).
    @State private var hoveredIcon: Panel?
    /// The group whose grip shows (the pointer over the gap above its icons, or over a floating group's tab bar).
    @State private var hoveredGrip: UUID?
    @State private var tip: Panel?
    @State private var tipTimer: Task<Void, Never>?
    /// The row a click just opened from minimized (the double click's second click doesn't minimize it again).
    @State private var openedByClick: UUID?

    nonisolated private static let space = "panelDock"
    private static let iconHeight = 52.0

    var body: some View {
        let layout = store.layout
        ZStack(alignment: .topLeading) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(layout.shownColumns) { column in
                    Group {
                        if column.iconized { iconColumn(column) } else { openColumn(column) }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { columnFrames[column.id] = $0 }
                }
            }
            .padding(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 12))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            ForEach(layout.floating) { item in
                if !item.group.shownTabs.isEmpty {
                    card(item.group, place: .floating)
                        .opacity(drag?.piece == .group(item.id) ? 0.45 : 1)
                        .offset(x: min(max(item.x, 8), max(size.width - SidePanel.width - 8, 8)),
                                y: min(max(item.y, 8), max(size.height - 60, 8)))
                }
            }
            flyoutCard(layout)
            tipCard
            dragMarks
        }
        .coordinateSpace(name: Self.space)
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .onChange(of: layout) { _, new in
            if let flyout, new.column(of: flyout)?.iconized != true { self.flyout = nil }
        }
        // Nest (Editor/NestMode.swift): opening its panel from the icon starts nesting, closing it cancels; nesting started
        // from the menu brings the Nest tab to the front (shown again if it was closed), and the panel beside the icons
        // closes when the nest ends.
        .onChange(of: flyoutPanel) { old, new in
            if new == .nest, doc.nest == nil, doc.canNest { doc.startNest() }
            if old == .nest, new == nil, let nest = doc.nest { nest.cancel() }
        }
        .onChange(of: doc.nest != nil) { _, nesting in
            if nesting {
                showNest()
            } else if flyoutPanel == .nest {
                withAnimation(.snappy(duration: 0.18)) { flyout = nil }
            }
        }
        #if DEBUG
        .task { await showForTest() }
        #endif
    }

    private func change(_ edit: (inout PanelLayout) -> Void) {
        withAnimation(.snappy(duration: 0.22)) { store.change(edit) }
    }

    /// The panel in front in the group opened beside the icons.
    private var flyoutPanel: Panel? {
        guard let flyout, store.layout.column(of: flyout)?.iconized == true else { return nil }
        return store.layout.group(flyout)?.shownActive
    }

    private func showNest() {
        if store.layout.hidden.contains(.nest) { change { $0.show(.nest) } }
        guard let group = store.layout.group(containing: .nest) else { return }
        change {
            $0.modifyGroup(group.id) { g in
                g.active = .nest
                g.minimized = false
            }
        }
        if store.layout.column(of: group.id)?.iconized == true {
            withAnimation(.snappy(duration: 0.18)) { flyout = group.id }
        }
    }

    // MARK: Open column

    private func openColumn(_ column: PanelColumn) -> some View {
        let groups = column.groups.filter { !$0.shownTabs.isEmpty }
        return VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Collapse to Icons", image: .collapseAll) { change { $0.toggleIconized(column.id) } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Collapse this column to icons")
            }
            .padding(EdgeInsets(top: 8, leading: 16, bottom: -6, trailing: 12))
            DockColumnLayout {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    row(group, first: index == 0, last: index == groups.count - 1)
                        .layoutValue(key: RowSizeKey.self, value: rowSize(group))
                }
            }
        }
        .padding(.bottom, 4)
        .frame(width: SidePanel.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
    }

    private func rowSize(_ group: PanelGroup) -> RowSize {
        if let resizing, resizing.group == group.id { return .fixed(resizing.height) }
        if group.minimized { return .content }
        if let height = group.height { return .fixed(height) }
        return group.fillsColumn ? .fill : .content
    }

    /// A group in an open column: its tab bar and, unless minimized, the panel in front (scrolling when it doesn't fit).
    private func row(_ group: PanelGroup, first: Bool, last: Bool) -> some View {
        let tabs = group.shownTabs, active = group.shownActive ?? tabs[0]
        return VStack(alignment: .leading, spacing: 0) {
            if !first { Divider() }
            tabBar(group, tabs: tabs, active: active, place: .column)
                .padding(EdgeInsets(top: 13, leading: 8, bottom: group.minimized ? 10 : 6, trailing: 12))
            if !group.minimized {
                ScrollView {
                    content(active)
                        .padding(EdgeInsets(top: 4, leading: 16, bottom: 14, trailing: 16))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: SidePanel.width)
            }
        }
        .frame(width: SidePanel.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .opacity(drag?.piece == .group(group.id) ? 0.45 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.rows[group.id] = $0 }
        // The divider below the row sets its height; a double click gives it back its content's (or the rest of the column).
        .overlay(alignment: .bottom) {
            if !last, !group.minimized {
                Color.clear
                    .frame(height: 7)
                    .contentShape(Rectangle())
                    .pointerStyle(.frameResize(position: .bottom))
                    .gesture(resize(group))
                    .onTapGesture(count: 2) { change { $0.modifyGroup(group.id) { $0.height = nil } } }
                    .help("Drag to change the height; double-click to fit")
            }
        }
    }

    private struct Resize: Equatable {
        let group: UUID
        let start: Double
        var height: Double
    }

    private func resize(_ group: PanelGroup) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = resizing?.start ?? frames.rows[group.id]?.height ?? 120
                resizing = Resize(group: group.id, start: start, height: max(70, (start + value.translation.height).rounded()))
            }
            .onEnded { _ in
                if let resizing { change { $0.modifyGroup(resizing.group) { $0.height = resizing.height } } }
                resizing = nil
            }
    }

    // MARK: Tab bar (rows, the group beside the icons, floating groups)

    private func tabBar(_ group: PanelGroup, tabs: [Panel], active: Panel, place: DockPlace) -> some View {
        HStack(spacing: 2) {
            if place == .column {
                Button {
                    change { $0.toggleMinimized(group.id) }
                } label: {
                    Image(.expandSection)
                        .resizable()
                        .frame(width: 10, height: 10)
                        .rotationEffect(.degrees(group.minimized ? 0 : 90))
                        .frame(width: 16, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(group.minimized ? "Expand Group" as LocalizedStringKey : "Minimize Group")
            }
            if place == .floating {
                Grip(vertical: true, hovered: gripShown(group.id), line: false)
                    .frame(width: 12, height: 20)
                    .contentShape(Rectangle())
                    .pointerStyle(.grabIdle)
                    .gesture(dragGesture(.group(group.id), group: group, place: place))
                    .help("Drag to move the group")
            }
            ForEach(tabs) { panel in
                tab(panel, group: group, active: active, many: tabs.count > 1, place: place)
            }
            // The empty part of the bar drags the whole group; a double click minimizes the row.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 20)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { if place == .column { change { $0.toggleMinimized(group.id) } } }
                .gesture(dragGesture(.group(group.id), group: group, place: place))
            if !(place == .column && group.minimized) { accessory(active) }
            menu(group, tabs: tabs, active: active, place: place)
            if place == .flyout {
                Button("Close", image: .close) { withAnimation(.snappy(duration: 0.18)) { flyout = nil } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            } else if place == .floating {
                Button("Close Tab Group", image: .close) { close(tabs) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Close Tab Group")
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
            frames.tabBars[DockKey(place: place, group: group.id)] = $0
        }
        .onHover { inside in if place == .floating { hoverGrip(group.id, inside) } }
    }

    private func gripShown(_ id: UUID) -> Bool {
        #if DEBUG
        if DebugHooks.dockGripHover { return true }
        #endif
        return hoveredGrip == id || drag?.piece == .group(id)
    }

    private func hoverGrip(_ id: UUID, _ inside: Bool) {
        if inside { hoveredGrip = id } else if hoveredGrip == id { hoveredGrip = nil }
    }

    private func tab(_ panel: Panel, group: PanelGroup, active: Panel, many: Bool, place: DockPlace) -> some View {
        let isActive = panel == active
        return Button {
            clickTab(panel, group: group, place: place)
        } label: {
            Text(panel.title)
                .fontWeight(isActive ? .semibold : .regular)
                .foregroundStyle(isActive ? HierarchicalShapeStyle.primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, many ? 6 : 4)
                .padding(.vertical, 3)
                .background(many && isActive ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .highPriorityGesture(dragGesture(.tab(panel), group: group, place: place))
        .opacity(drag?.piece == .tab(panel) ? 0.4 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
            frames.tabs[DockTabKey(place: place, panel: panel)] = $0
        }
    }

    /// A click brings the tab to the front (and opens a minimized row); a double click minimizes or opens the row.
    private func clickTab(_ panel: Panel, group: PanelGroup, place: DockPlace) {
        // Only a mouse event has a click count (reading it from another kind of event stops the app).
        let event = NSApp.currentEvent
        let double = event.map { [.leftMouseDown, .leftMouseUp].contains($0.type) && $0.clickCount == 2 } ?? false
        if place == .column, double {
            if openedByClick == group.id { openedByClick = nil } else { change { $0.toggleMinimized(group.id) } }
            return
        }
        openedByClick = place == .column && group.minimized ? group.id : nil
        change {
            $0.modifyGroup(group.id) { g in
                g.active = panel
                if place == .column { g.minimized = false }
            }
        }
    }

    private func menu(_ group: PanelGroup, tabs: [Panel], active: Panel, place: DockPlace) -> some View {
        Menu {
            switch place {
            case .column:
                Button(group.minimized ? "Expand Group" as LocalizedStringKey : "Minimize Group") {
                    change { $0.toggleMinimized(group.id) }
                }
                Button("Collapse to Icons") { change { $0.collapseToIcons(group.id) } }
                Button("Float") { floatOut(group.id) }
            case .flyout:
                Button("Dock in Column") {
                    flyout = nil
                    change { $0.dock(group.id) }
                }
                Button("Float") {
                    flyout = nil
                    floatOut(group.id)
                }
            case .floating, .icons:
                Button("Dock in Column") { change { $0.dock(group.id) } }
                Button("Collapse to Icons") { change { $0.collapseToIcons(group.id) } }
            }
            Divider()
            Button(String(localized: "Close \(active.title)")) { close([active]) }
            if tabs.count > 1 { Button("Close Tab Group") { close(tabs) } }
        } label: {
            Image(.panelMenu).resizable().frame(width: 13, height: 13)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("Panel Menu")
    }

    private func close(_ panels: [Panel]) {
        change { $0.close(panels) }
    }

    /// ≡ › Float: over the canvas, to the left of the columns, at the height the group was.
    private func floatOut(_ id: UUID) {
        let left = store.layout.shownColumns.compactMap { columnFrames[$0.id]?.minX }.min() ?? size.width
        let y = (frames.rows[id] ?? blockFrames[id] ?? frames.cards[id])?.minY ?? 60
        change { $0.float(id, x: max(left - SidePanel.width - 24, 8), y: min(max(y, 8), max(size.height - 200, 8))) }
    }

    // MARK: Icon column

    private func iconColumn(_ column: PanelColumn) -> some View {
        let groups = column.groups.filter { !$0.shownTabs.isEmpty }
        return VStack(spacing: 0) {
            Button("Expand Panels", image: .pinAll) {
                flyout = nil
                change { $0.toggleIconized(column.id) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .frame(height: 26)
            .help("Expand this column")
            // Many blocks scroll (the column stops at the bottom of the window).
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(groups) { group in iconBlock(group, first: group.id == groups.first?.id) }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: max(size.height - 60, 120))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 5)
        .frame(width: SidePanel.stripWidth)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
    }

    /// A group in an icon column: the gap above it, with a faint line between groups and the grip while the pointer is
    /// there (it drags the whole group), and its icons (each opens the group beside the column, that tab in front;
    /// dragging one moves that panel).
    private func iconBlock(_ group: PanelGroup, first: Bool) -> some View {
        VStack(spacing: 0) {
            Grip(vertical: false, hovered: gripShown(group.id), line: !first)
                .frame(width: SidePanel.stripWidth - 10, height: Self.iconGap)
                .contentShape(Rectangle())
                .onHover { hoverGrip(group.id, $0) }
                .pointerStyle(.grabIdle)
                .gesture(dragGesture(.group(group.id), group: group, place: .icons))
                .help("Drag to move the group")
            // The same gap between the icons of one group as between groups (the owner, 10/12/2026): the column reads
            // evenly, and the group shows in its card once an icon is clicked.
            VStack(spacing: Self.iconGap) {
                ForEach(group.shownTabs) { panel in icon(panel, group: group) }
            }
        }
        .opacity(drag?.piece == .group(group.id) ? 0.45 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { blockFrames[group.id] = $0 }
    }

    /// The space between two icons of the column (above a group's first icon, it drags the group).
    private static let iconGap = 10.0

    private func icon(_ panel: Panel, group: PanelGroup) -> some View {
        let lit = flyout == group.id && group.shownActive == panel
        let dragged = drag?.piece == .tab(panel)
        return Button {
            hideTip()
            if !lit, group.active != panel { change { $0.setActive(panel) } }
            withAnimation(.snappy(duration: 0.18)) { flyout = lit ? nil : group.id }
        } label: {
            VStack(spacing: 3) {
                Image(panel.icon).resizable().frame(width: 20, height: 20)
                Text(panel.title).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: SidePanel.stripWidth - 10, height: Self.iconHeight - 6)
            .foregroundStyle(lit ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 12).fill(lit ? Color.accentColor
                : hoveredIcon == panel && !dragged ? Color.primary.opacity(0.1) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .frame(height: Self.iconHeight)
        // The three with a rich tip don't take the plain one too (VoiceOver reads the sentence).
        .modifier(PlainTip(text: panel.tipPreview == nil ? panel.title : nil))
        .accessibilityHint(panel.tipPreview == nil ? "" : panel.tipSummary)
        .onHover { hoverIcon(panel, $0) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { iconFrames[panel] = $0 }
        .highPriorityGesture(dragGesture(.tab(panel), group: group, place: .icons))
        .opacity(dragged ? 0.4 : 1)
    }

    // MARK: Cards (beside the icons, floating)

    @ViewBuilder
    private func flyoutCard(_ layout: PanelLayout) -> some View {
        if let id = flyout, let column = layout.column(of: id), column.iconized, let group = layout.group(id),
           !group.shownTabs.isEmpty, let columnFrame = columnFrames[column.id] {
            // To the left of the icon column, at the block's height, kept inside the window.
            let top = blockFrames[id]?.minY ?? columnFrame.minY
            card(group, place: .flyout)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { flyoutHeight = $0 }
                .offset(x: columnFrame.minX - SidePanel.width - 8, y: min(max(top, 8), max(size.height - flyoutHeight - 12, 8)))
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
        }
    }

    private func card(_ group: PanelGroup, place: DockPlace) -> some View {
        let tabs = group.shownTabs, active = group.shownActive ?? tabs[0]
        return VStack(alignment: .leading, spacing: 0) {
            tabBar(group, tabs: tabs, active: active, place: place)
                .padding(EdgeInsets(top: 11, leading: place == .floating ? 6 : 12, bottom: 6, trailing: 12))
            ScrollView {
                content(active)
                    .padding(EdgeInsets(top: 4, leading: 16, bottom: 14, trailing: 16))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: min(560, max(size.height - 60, 160)))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: SidePanel.width)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.cards[group.id] = $0 }
    }

    // MARK: Dragging

    private func dragGesture(_ piece: DockPiece, group: PanelGroup, place: DockPlace) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { value in
                var current = drag ?? startDrag(piece, group: group, place: place, at: value.startLocation)
                current.location = value.location
                current.target = target(at: value.location, for: current)
                drag = current
            }
            .onEnded { _ in
                if let drag, let target = drag.target {
                    flyout = nil
                    change { $0.move(drag.piece, to: target.drop) }
                }
                drag = nil
            }
    }

    private func startDrag(_ piece: DockPiece, group: PanelGroup, place: DockPlace, at start: CGPoint) -> DockDrag {
        hideTip()
        // A floating group keeps the pointer where it took it; anything else floats with its tab bar under the pointer.
        let card = place == .floating || place == .flyout ? frames.cards[group.id] : nil
        let grab = card.map { CGSize(width: start.x - $0.minX, height: start.y - $0.minY) } ?? CGSize(width: 40, height: 14)
        return DockDrag(piece: piece, grab: grab, location: start)
    }

    /// Where a drop at `p` goes (as in the mockup, _dev/prototipos/illustrator-panels): the edge of a column (a new
    /// column), a tab bar or a block of icons (into that group), between two rows (a new row), over the canvas (floating).
    private func target(at p: CGPoint, for drag: DockDrag) -> DockTarget? {
        let layout = store.layout
        let shown = layout.shownColumns.compactMap { c in columnFrames[c.id].map { (c, $0) } }
        for (column, frame) in shown where p.y >= frame.minY && p.y <= frame.maxY && p.x >= frame.minX - 12 && p.x <= frame.minX + 5 {
            let index = layout.columns.firstIndex { $0.id == column.id } ?? 0
            return DockTarget(drop: .column(index: index), mark: CGRect(x: frame.minX - 6, y: frame.minY, width: 4, height: frame.height))
        }
        if let (_, frame) = shown.last, p.y >= frame.minY, p.y <= frame.maxY, p.x >= frame.maxX - 5, p.x <= frame.maxX + 12 {
            return DockTarget(drop: .column(index: layout.columns.count), mark: CGRect(x: frame.maxX + 2, y: frame.minY, width: 4, height: frame.height))
        }
        // A floating group dragged by itself just moves.
        if case .group(let id) = drag.piece, layout.isFloating(id), frames.cards[id]?.contains(p) == true {
            return floatTarget(p, for: drag)
        }
        // Into a group's tabs.
        for (place, group) in tabBarsShown(layout) {
            guard let bar = frames.tabBars[DockKey(place: place, group: group.id)], bar.contains(p) else { continue }
            if drag.piece == .group(group.id) { return nil }
            let tabs = group.shownTabs
            let rects = tabs.map { frames.tabs[DockTabKey(place: place, panel: $0)] ?? .zero }
            let before = rects.filter { $0.midX < p.x }.count
            let index = before < tabs.count ? group.tabs.firstIndex(of: tabs[before]) ?? group.tabs.count : group.tabs.count
            let x = before < tabs.count ? rects[before].minX - 2 : (rects.last?.maxX ?? bar.minX) + 1
            return DockTarget(drop: .join(group: group.id, index: index),
                              mark: CGRect(x: x - 1.5, y: bar.minY + 1, width: 3, height: bar.height - 2))
        }
        // Into a block of icons.
        for column in layout.shownColumns where column.iconized {
            for group in column.groups where !group.shownTabs.isEmpty {
                let icons = group.shownTabs
                let rects = icons.map { iconFrames[$0] ?? .zero }
                guard let block = blockFrames[group.id], block.contains(p), let first = rects.first, p.y >= first.minY else { continue }
                if drag.piece == .group(group.id) { return nil }
                let before = rects.filter { $0.midY < p.y }.count
                let index = before < icons.count ? group.tabs.firstIndex(of: icons[before]) ?? group.tabs.count : group.tabs.count
                let y = before < icons.count ? rects[before].minY : (rects.last?.maxY ?? block.maxY)
                return DockTarget(drop: .join(group: group.id, index: index),
                                  mark: CGRect(x: block.minX + 8, y: y - 1.5, width: block.width - 16, height: 3))
            }
        }
        // Over the group beside the icons or another floating group: nothing.
        if let flyout, frames.cards[flyout]?.contains(p) == true, layout.column(of: flyout)?.iconized == true { return nil }
        if layout.floating.contains(where: { frames.cards[$0.id]?.contains(p) == true }) { return nil }
        // A new row in a column.
        for (column, frame) in shown where frame.contains(p) {
            let groups = column.groups.filter { !$0.shownTabs.isEmpty }
            let rects = groups.map { (column.iconized ? blockFrames[$0.id] : frames.rows[$0.id]) ?? .zero }
            let before = rects.filter { $0.midY < p.y }.count
            let index = before < groups.count ? column.groups.firstIndex { $0.id == groups[before].id } ?? column.groups.count
                : column.groups.count
            let y = rects.isEmpty ? frame.minY + 34 : before == 0 ? rects[0].minY : rects[before - 1].maxY
            return DockTarget(drop: .row(column: column.id, index: index),
                              mark: CGRect(x: frame.minX + 10, y: y - 1.5, width: frame.width - 20, height: 3))
        }
        return floatTarget(p, for: drag)
    }

    /// The tab bars on screen: the open columns' rows, the group beside the icons and the floating ones.
    private func tabBarsShown(_ layout: PanelLayout) -> [(DockPlace, PanelGroup)] {
        var bars = layout.shownColumns.filter { !$0.iconized }.flatMap { $0.groups.map { (DockPlace.column, $0) } }
        if let flyout, layout.column(of: flyout)?.iconized == true, let group = layout.group(flyout) { bars.append((.flyout, group)) }
        bars += layout.floating.map { (.floating, $0.group) }
        return bars.filter { !$0.1.shownTabs.isEmpty }
    }

    private func floatTarget(_ p: CGPoint, for drag: DockDrag) -> DockTarget? {
        guard size.width > 0, p.x >= 0, p.y >= 0, p.x <= size.width, p.y <= size.height else { return nil }
        let x = min(max(p.x - drag.grab.width, 8), max(size.width - SidePanel.width - 8, 8)).rounded()
        let y = min(max(p.y - drag.grab.height, 8), max(size.height - 60, 8)).rounded()
        var height = 150.0
        if case .group(let id) = drag.piece, let card = frames.cards[id] { height = card.height }
        return DockTarget(drop: .float(x: x, y: y), mark: CGRect(x: x, y: y, width: SidePanel.width, height: height), isBox: true)
    }

    /// The line (or the outline of the floating group) where the drop goes, and the dragged panel under the pointer.
    @ViewBuilder
    private var dragMarks: some View {
        if let drag {
            if let target = drag.target {
                Group {
                    if target.isBox {
                        RoundedRectangle(cornerRadius: 24)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
                    } else {
                        Capsule().fill(Color.accentColor)
                    }
                }
                .frame(width: target.mark.width, height: target.mark.height)
                .offset(x: target.mark.minX, y: target.mark.minY)
                .allowsHitTesting(false)
            }
            ghost(drag)
                .offset(x: drag.location.x + 12, y: drag.location.y + 10)
                .allowsHitTesting(false)
        }
    }

    private func ghost(_ drag: DockDrag) -> some View {
        let panels: [Panel]
        switch drag.piece {
        case .tab(let panel): panels = [panel]
        case .group(let id): panels = store.layout.group(id)?.shownTabs ?? []
        }
        var front = panels.first
        if case .group(let id) = drag.piece { front = store.layout.group(id)?.shownActive }
        return HStack(spacing: 6) {
            if let front { Image(front.icon).resizable().frame(width: 14, height: 14) }
            Text(verbatim: panels.map(\.title).joined(separator: " | ")).font(.callout).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        .fixedSize()
    }

    // MARK: Tips

    /// The rich tip, to the left of the icon column at the icon's height (not over its own panel already open).
    @ViewBuilder
    private var tipCard: some View {
        if let tip, tip != flyoutPanel, let frame = iconFrames[tip], drag == nil {
            RichTipCard(title: tip.title, shortcut: tip.tipShortcut, summary: tip.tipSummary, preview: tip.tipPreview)
                .offset(x: frame.minX - 5 - RichTipCard.width - 10, y: frame.minY)
                .allowsHitTesting(false)
                .transition(.opacity)
                .animation(.easeOut(duration: 0.12), value: tip)
        }
    }

    /// The pointer went into an icon or out of it: the rich tip shows after a moment, and follows at once from one icon
    /// to the next (as the tools' tips).
    private func hoverIcon(_ panel: Panel, _ inside: Bool) {
        tipTimer?.cancel()
        guard drag == nil else { return }
        if inside {
            hoveredIcon = panel
            let rich = panel.tipPreview != nil
            if tip != nil || !rich {
                tip = rich ? panel : nil
            } else {
                tipTimer = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled, hoveredIcon == panel { tip = panel }
                }
            }
        } else if hoveredIcon == panel {
            hoveredIcon = nil
            tipTimer = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                if !Task.isCancelled, hoveredIcon == nil { tip = nil }
            }
        }
    }

    private func hideTip() {
        tipTimer?.cancel()
        tip = nil
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ panel: Panel) -> some View {
        switch panel {
        case .page: PageSection(doc: doc)
        case .artboards: ArtboardsSection(doc: doc)
        case .color: ColorSection(doc: doc, mode: colorMode)
        case .gradient: GradientSection(doc: doc)
        case .stroke: StrokeSection(doc: doc)
        case .character: CharacterSection(doc: doc)
        case .paragraph: ParagraphSection(doc: doc)
        case .pathfinder: PathfinderSection(doc: doc)
        case .offset: OffsetSection(doc: doc)
        case .layers: LayersSection(doc: doc)
        case .links: LinksSection(doc: doc)
        case .nest: NestSection(doc: doc)
        }
    }

    @ViewBuilder
    private func accessory(_ panel: Panel) -> some View {
        if panel == .color {
            Picker("Mode", selection: $colorMode) {
                ForEach(ColorMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()
            .help("Input mode (the document always stores CMYK)")
        }
    }

    // MARK: Tests

    #if DEBUG
    /// CUTLINE_OPEN_PANEL opens a panel of an icon column beside it; CUTLINE_TEST_PANEL_TIP shows an icon's tip;
    /// CUTLINE_TEST_DOCK_DRAG shows a drag stopped at a point and logs where it would drop (or drops it).
    private func showForTest() async {
        if let panel = DebugHooks.openPanel, let group = store.layout.group(containing: panel),
           store.layout.column(of: group.id)?.iconized == true {
            store.change { $0.setActive(panel) }
            flyout = group.id
        }
        if let panel = DebugHooks.panelTipForTest {
            hoveredIcon = panel
            tip = panel
        }
        guard let test = DebugHooks.dockDrag else { return }
        try? await Task.sleep(for: .milliseconds(800))
        guard let source = store.layout.group(containing: test.panel) else { return }
        let piece: DockPiece = test.wholeGroup ? .group(source.id) : .tab(test.panel)
        let point = CGPoint(x: test.x < 0 ? size.width + test.x : test.x, y: test.y)
        let place: DockPlace = store.layout.isFloating(source.id) ? .floating
            : store.layout.column(of: source.id)?.iconized == true ? .icons : .column
        var moving = startDrag(piece, group: source, place: place, at: point)
        moving.target = target(at: point, for: moving)
        NSLog("CUTLINE_TEST dock target: %@", moving.target.map { describe($0.drop) } ?? "none")
        if test.drop, let target = moving.target {
            store.change { $0.move(piece, to: target.drop) }
            NSLog("CUTLINE_TEST dock layout: %@", store.layout.summary)
        } else {
            drag = moving
        }
    }

    private func describe(_ drop: DockDrop) -> String {
        let layout = store.layout
        func name(_ id: UUID) -> String { layout.group(id)?.tabs.map(\.rawValue).joined(separator: "|") ?? "?" }
        switch drop {
        case .join(let group, let index): return "join \(name(group)) at \(index)"
        case .row(let column, let index): return "row in column \(layout.columns.firstIndex { $0.id == column } ?? -1) at \(index)"
        case .column(let index): return "new column at \(index)"
        case .float(let x, let y): return "float at \(Int(x)),\(Int(y))"
        }
    }
    #endif
}

/// Where a group is shown (its tab bar and menu change with it).
private enum DockPlace: Hashable {
    case column, icons, flyout, floating
}

private struct DockKey: Hashable {
    let place: DockPlace
    let group: UUID
}

private struct DockTabKey: Hashable {
    let place: DockPlace
    let panel: Panel
}

/// Frames kept outside SwiftUI's state: they change as things move, and only a drag reads them.
private final class DockFrames {
    var tabBars: [DockKey: CGRect] = [:]
    var tabs: [DockTabKey: CGRect] = [:]
    var rows: [UUID: CGRect] = [:]
    var cards: [UUID: CGRect] = [:]
}

private struct DockDrag: Equatable {
    let piece: DockPiece
    /// Where the pointer took it, from the top-left of the card (a floating group follows the pointer from there).
    let grab: CGSize
    var location: CGPoint
    var target: DockTarget?
}

private struct DockTarget: Equatable {
    let drop: DockDrop
    /// The line where it goes, or the outline of the floating group.
    let mark: CGRect
    var isBox = false
}

// MARK: - Column layout

nonisolated private enum RowSize: Equatable {
    case content, fill, fixed(Double)
}

nonisolated private struct RowSizeKey: LayoutValueKey {
    static let defaultValue = RowSize.content
}

/// The rows of an open column: each one its content's height (or the one set on its divider), the ones with a list
/// (Layers, Artboards, Links) sharing the rest; short of room, the rows give up height down to their tab bars and scroll.
private struct DockColumnLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 284
        if let height = proposal.height, height.isFinite { return CGSize(width: width, height: height) }
        return CGSize(width: width, height: heights(subviews, width: width, available: nil).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights(subviews, width: bounds.width, available: bounds.height)) {
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }

    private func heights(_ subviews: Subviews, width: Double, available: Double?) -> [Double] {
        let least = subviews.map { Double($0.sizeThatFits(ProposedViewSize(width: width, height: 0)).height) }
        var wanted = subviews.indices.map { i -> Double in
            switch subviews[i][RowSizeKey.self] {
            case .content: Double(subviews[i].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            case .fixed(let height): max(height, least[i])
            case .fill: max(least[i], 120)
            }
        }
        guard let available else { return wanted }
        let fills = subviews.indices.filter { subviews[$0][RowSizeKey.self] == .fill }
        let spare = available - wanted.reduce(0, +)
        if spare > 0, !fills.isEmpty {
            for i in fills { wanted[i] += spare / Double(fills.count) }
        } else if spare < 0 {
            let give = wanted.indices.map { wanted[$0] - least[$0] }
            let total = give.reduce(0, +)
            if total > 0 {
                let share = min(1, -spare / total)
                for i in wanted.indices { wanted[i] -= give[i] * share }
            }
        }
        return wanted
    }
}

/// A group's grip (the owner's choice, 10/12/2026: option A, faint). At rest, a faint line between two groups of icons
/// (none above the first, nothing beside a floating group's tabs); with the pointer there, two short hairlines, across
/// above the icons, upright on the left of the tabs.
private struct Grip: View {
    let vertical: Bool
    let hovered: Bool
    let line: Bool

    var body: some View {
        Canvas { context, size in
            if hovered {
                let length = vertical ? 10.0 : 16.0, gap = 3.0
                for i in 0..<2 {
                    let offset = Double(i) * gap - gap / 2
                    let mark = vertical
                        ? CGRect(x: size.width / 2 + offset - 0.25, y: (size.height - length) / 2, width: 0.5, height: length)
                        : CGRect(x: (size.width - length) / 2, y: size.height / 2 + offset - 0.25, width: length, height: 0.5)
                    context.fill(Path(mark), with: .color(.primary.opacity(0.35)))
                }
            } else if line {
                let length = 28.0
                let mark = CGRect(x: (size.width - length) / 2, y: size.height / 2 - 0.25, width: length, height: 0.5)
                context.fill(Path(mark), with: .color(.primary.opacity(0.14)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}
