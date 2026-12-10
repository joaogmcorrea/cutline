// Artboards panel (like Illustrator's): the document's artboards in order — click one to make it active, double-click
// its name to rename it — with New, Delete and Move Up/Down. The size controls (preset, orientation, W × H) are
// shared by the Page panel and the Artboard tool's control bar (`ArtboardBar`, whose name is a field, as Illustrator's).
// A double click on an artboard's name on the canvas opens `RenameArtboardWindow`. The editing is in
// Model/ArtboardEditing.swift.
import SwiftUI

struct ArtboardsSection: View {
    @Bindable var doc: Document
    @AppStorage(LengthUnit.key) private var unit = LengthUnit.mm
    /// The artboard whose name is being typed.
    @State private var renaming: UUID?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 2) {
                ForEach(Array(doc.artboards.enumerated()), id: \.element.id) { i, artboard in
                    row(i, artboard)
                }
            }
            HStack(spacing: 2) {
                button("New Artboard", .add) { doc.newArtboard() }
                button("Delete Artboard (its artwork stays on the canvas)", .trash) { doc.deleteArtboard(doc.activeArtboardID) }
                    .disabled(doc.artboards.count < 2)
                Spacer(minLength: 0)
                button("Move Up", .arrowUp) { doc.moveArtboard(doc.activeArtboardID, by: -1) }
                    .disabled(doc.activeIndex == 0)
                button("Move Down", .arrowDown) { doc.moveArtboard(doc.activeArtboardID, by: 1) }
                    .disabled(doc.activeIndex == doc.artboards.count - 1)
            }
            Text("The order is the order of the pages when printing; the 1st one is the one the Finder shows. ⇧O moves and resizes them on the canvas.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ i: Int, _ artboard: Artboard) -> some View {
        let active = artboard.id == doc.activeArtboardID
        return HStack(spacing: 8) {
            Text(verbatim: "\(i + 1)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .trailing)
            if renaming == artboard.id {
                TextField("Name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .focused($nameFocused)
                    .onSubmit { finishRenaming() }
                    .onChange(of: nameFocused) { _, focused in if !focused { finishRenaming() } }
            } else {
                Text(artboard.title(i))
                    .fontWeight(active ? .semibold : .regular)
                    .lineLimit(1)
                    .onTapGesture(count: 2) {
                        newName = artboard.title(i)
                        renaming = artboard.id
                        nameFocused = true
                    }
            }
            Spacer(minLength: 4)
            Text(verbatim: unit.text(artboard.size))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Image(artboard.isLandscape ? .pageLandscape : .pagePortrait)
                .resizable()
                .frame(width: 13, height: 13)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onTapGesture { doc.activate(artboard.id) }
        .help("Click to make it the active artboard; double-click the name to rename it")
    }

    private func finishRenaming() {
        guard let id = renaming else { return }
        renaming = nil
        doc.renameArtboard(id, newName)
    }

    private func button(_ tip: LocalizedStringKey, _ icon: ImageResource, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(icon).resizable().frame(width: 15, height: 15).frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(tip)
    }
}

/// The page size presets (paper, then the cutting mats) and Custom, for an artboard.
struct PresetMenu: View {
    @Bindable var doc: Document
    let artboard: Artboard

    var body: some View {
        Menu {
            ForEach(PagePreset.allCases.filter { !$0.isMat }) { preset in
                Button(preset.name) { doc.setArtboardPreset(artboard.id, preset) }
            }
            Divider()
            ForEach(PagePreset.allCases.filter(\.isMat)) { preset in
                Button(preset.name) { doc.setArtboardPreset(artboard.id, preset) }
            }
        } label: {
            Text(artboard.preset?.name ?? String(localized: "Custom")).lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Page size")
    }
}

/// Portrait and landscape, as two buttons (a square artboard has neither lit).
struct OrientationButtons: View {
    @Bindable var doc: Document
    let artboard: Artboard

    var body: some View {
        HStack(spacing: 2) {
            option("Portrait", .pagePortrait, on: !artboard.isLandscape && artboard.rect.width != artboard.rect.height) {
                doc.setArtboardLandscape(artboard.id, false)
            }
            option("Landscape", .pageLandscape, on: artboard.isLandscape) { doc.setArtboardLandscape(artboard.id, true) }
        }
    }

    private func option(_ tip: LocalizedStringKey, _ icon: ImageResource, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(icon)
                .resizable()
                .frame(width: 16, height: 16)
                .foregroundStyle(on ? Color.accentColor : .secondary)
                .frame(width: 26, height: 24)
                .background(on ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }
}

/// W and H of an artboard, in the Settings unit (the top-left corner stays).
struct ArtboardSizeFields: View {
    @Bindable var doc: Document
    let artboard: Artboard
    @AppStorage(LengthUnit.key) private var unit = LengthUnit.mm

    var body: some View {
        HStack(spacing: 6) {
            field("W", artboard.size.width) { doc.setArtboardSize(artboard.id, CGSize(width: $0, height: artboard.size.height)) }
            field("H", artboard.size.height) { doc.setArtboardSize(artboard.id, CGSize(width: artboard.size.width, height: $0)) }
            Text(verbatim: unit.symbol).foregroundStyle(.secondary).fixedSize()
        }
    }

    private func field(_ label: LocalizedStringKey, _ value: Double, apply: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            // The field confirms the value again on losing focus: it only applies (and registers the undo) if it changed.
            let shown = Binding(get: { unit.show(value) }, set: { (updated: Double) in
                let v = Artboard.limited(unit.mm(updated))
                if abs(v - value) > 1e-6 { apply(v) }
            })
            TextField(label, value: shown, format: .number.precision(.fractionLength(0...unit.fractionDigits)))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 50)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .stepperArrows(shown, step: unit == .mm ? 1 : 0.1)
        }
    }
}

/// The control bar with the Artboard tool (⇧O): the active artboard's name, size and orientation, New (+) and Delete,
/// and whether its artwork moves with it.
struct ArtboardBar: View {
    @Bindable var doc: Document
    @AppStorage(Preferences.moveArtworkWithArtboard) private var moveArtwork = true

    var body: some View {
        let artboard = doc.activeArtboard
        HStack(spacing: 8) {
            ArtboardNameField(doc: doc)
            PresetMenu(doc: doc, artboard: artboard)
            OrientationButtons(doc: doc, artboard: artboard)
            ArtboardSizeFields(doc: doc, artboard: artboard)
            Divider().frame(height: 16)
            Toggle("Move Artwork", isOn: $moveArtwork)
                .toggleStyle(.checkbox)
                .fixedSize()
                .help("Moving an artboard moves the artwork on it too")
            Button { doc.newArtboard() } label: {
                Image(.add)
                    .resizable()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("New Artboard"))
            .help("New Artboard, the size of this one, to the right of the others")
            Button("Delete") { doc.deleteArtboard(artboard.id) }
                .controlSize(.small)
                .disabled(doc.artboards.count < 2)
                .help("Deletes the active artboard (⌫); its artwork stays on the canvas")
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The active artboard's name in the Artboard tool's control bar, as Illustrator's Name field: Return or leaving the field
/// renames it (one undo step), Esc leaves it as it was, and an empty name goes back to "Artboard N".
struct ArtboardNameField: View {
    @Bindable var doc: Document
    @State private var name = ""
    /// The artboard being renamed (the active one when the field took the keyboard): a click on another artboard ends the
    /// typing first, and the name goes to the one it was typed for.
    @State private var editing: UUID?
    @FocusState private var focused: Bool

    var body: some View {
        let index = doc.activeIndex, title = doc.activeArtboard.title(index)
        HStack(spacing: 4) {
            Text(verbatim: "\(index + 1)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            TextField("Name", text: $name, prompt: Text(verbatim: Artboard.defaultName(index)))
                .textFieldStyle(.plain)
                .lineLimit(1)
                .frame(width: 130)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .focused($focused)
                .onSubmit {
                    commit()
                    focused = false
                }
                .onExitCommand { revert() }
                .help("Artboard name (Return renames it, Esc leaves it as it was)")
        }
        .onAppear {
            name = title
            #if DEBUG
            driveForTest()
            #endif
        }
        // Another artboard became the active one, or the name changed elsewhere (the panel, the canvas, undo).
        .onChange(of: title) { _, newOne in if editing == nil { name = newOne } }
        .onChange(of: focused) { _, now in
            if now { editing = doc.activeArtboardID } else { commit() }
        }
    }

    private func commit() {
        guard let id = editing else { return }
        editing = nil
        doc.renameArtboard(id, name)
        name = doc.activeArtboard.title(doc.activeIndex)
    }

    /// Esc: the name as it was, and the keyboard back to the canvas.
    private func revert() {
        editing = nil
        name = doc.activeArtboard.title(doc.activeIndex)
        focused = false
    }

    #if DEBUG
    /// CUTLINE_TEST_ARTBOARD_FIELD=type:Back;return (or esc, or blur: leaving the field), one step every 0.4 s after 1.5 s.
    /// A hidden window doesn't take the keyboard, so "type:" stands for clicking the field and typing.
    private func driveForTest() {
        let steps = (ProcessInfo.processInfo.environment["CUTLINE_TEST_ARTBOARD_FIELD"] ?? "").split(separator: ";").map(String.init)
        guard !steps.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            for step in steps {
                try? await Task.sleep(for: .milliseconds(400))
                let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                switch parts[0] {
                case "type":
                    if editing == nil { editing = doc.activeArtboardID }
                    name = parts.count > 1 ? parts[1] : ""
                case "return", "blur": commit()
                case "esc": revert()
                case "sleep": if parts.count > 1, let v = Double(parts[1]) { try? await Task.sleep(for: .seconds(v)) }
                default: break
                }
            }
        }
    }
    #endif
}

/// A double click on an artboard's name on the canvas (Editor/CanvasView.swift): which artboard.
struct ArtboardRenameRequest: Identifiable {
    let id: UUID
}

/// The sheet a double click on an artboard's name on the canvas opens, with any tool: its name, Rename (Return, one undo
/// step) and Cancel (Esc); an empty name goes back to "Artboard N".
struct RenameArtboardWindow: View {
    @Bindable var doc: Document
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let index = doc.artboards.firstIndex { $0.id == id }
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Artboard").font(.headline)
            HStack(spacing: 10) {
                Text("Name:")
                TextField("Name", text: $name, prompt: Text(verbatim: index.map { Artboard.defaultName($0) } ?? ""))
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") { rename() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear {
            if let index { name = doc.artboards[index].title(index) }
            focused = true
            #if DEBUG
            Self.driveForTest(name: $name, rename: rename, cancel: { dismiss() })
            #endif
        }
    }

    private func rename() {
        doc.renameArtboard(id, name)
        dismiss()
    }

    #if DEBUG
    /// CUTLINE_TEST_RENAME_ARTBOARD=name:Front;sleep:2;rename|cancel, one step every 0.4 s, in this sheet (DebugHooks.swift).
    private static func driveForTest(name: Binding<String>, rename: @escaping () -> Void, cancel: @escaping () -> Void) {
        let steps = (ProcessInfo.processInfo.environment["CUTLINE_TEST_RENAME_ARTBOARD"] ?? "").split(separator: ";").map(String.init)
        guard !steps.isEmpty else { return }
        Task { @MainActor in
            for step in steps {
                try? await Task.sleep(for: .milliseconds(400))
                let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                switch parts[0] {
                case "name": name.wrappedValue = parts.count > 1 ? parts[1] : ""
                case "sleep": if parts.count > 1, let v = Double(parts[1]) { try? await Task.sleep(for: .seconds(v)) }
                case "rename": rename()
                case "cancel": cancel()
                default: break
                }
            }
        }
    }
    #endif
}
