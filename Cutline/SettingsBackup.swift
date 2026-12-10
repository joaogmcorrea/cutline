// Settings › General › Back Up Settings… and Restore… (owner's request, 10/12/2026; Feature.settingsBackup): a
// .cutlinesettings file (JSON) with the user's workspaces (Editor/Workspaces.swift), My materials, the cut settings and
// the preferences, to bring them to a Mac after formatting (kept in iCloud Drive or on a drive: the app has no iCloud
// container, it is signed without a paid Apple team). What belongs to this Mac stays out: recent files, the machines
// and their Bluetooth ids, the beta and update keys. Restoring asks which parts; only the keys listed here are written,
// each with the kind of value it already has, so a file can't put anything else in the preferences. Manage Workspaces
// exports one workspace in the same kind of file.
import AppKit
import UniformTypeIdentifiers

extension UTType {
    static let cutlineSettings = UTType(exportedAs: "io.github.joaogmcorrea.cutline.settings")
}

/// A preference's value in the file: a plain one, never an array or a dictionary.
enum SettingValue: Codable, Equatable {
    case bool(Bool), int(Int), double(Double), string(String), data(Data)

    init?(_ object: Any) {
        switch object {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.intValue)
            }
        case let text as String: self = .string(text)
        case let data as Data: self = .data(data)
        default: return nil
        }
    }

    var object: Any {
        switch self {
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .data(let value): value
        }
    }

    /// The same kind (a whole number and a decimal one count as one).
    func sameKind(as other: SettingValue) -> Bool {
        switch (self, other) {
        case (.bool, .bool), (.string, .string), (.data, .data): true
        case (.int, .int), (.int, .double), (.double, .int), (.double, .double): true
        default: false
        }
    }

    // In the file as {"bool": true}, {"int": 3}, {"double": 2.5}, {"string": "mm"} or {"data": "<base64>"}.
    private enum CodingKeys: String, CodingKey { case bool, int, double, string, data }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try c.decodeIfPresent(Bool.self, forKey: .bool) { self = .bool(value) }
        else if let value = try c.decodeIfPresent(Int.self, forKey: .int) { self = .int(value) }
        else if let value = try c.decodeIfPresent(Double.self, forKey: .double) { self = .double(value) }
        else if let value = try c.decodeIfPresent(String.self, forKey: .string) { self = .string(value) }
        else if let value = try c.decodeIfPresent(Data.self, forKey: .data) { self = .data(value) }
        else { throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "No value")) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let value): try c.encode(value, forKey: .bool)
        case .int(let value): try c.encode(value, forKey: .int)
        case .double(let value): try c.encode(value, forKey: .double)
        case .string(let value): try c.encode(value, forKey: .string)
        case .data(let value): try c.encode(value, forKey: .data)
        }
    }
}

struct SettingsFile: Codable {
    static let currentFormat = 1

    var format = SettingsFile.currentFormat
    var appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    var created = Date()
    var workspaces: [Workspace]?
    var activeWorkspace: String?
    var materials: [Material]?
    var cutSettings: [String: SettingValue]?
    var preferences: [String: SettingValue]?
}

enum SettingsBackup {
    /// The parts a restore can bring, each with its checkbox.
    enum Part: CaseIterable {
        case workspaces, materials, cutSettings, preferences
    }

    /// Cut settings: the ones learned for each line color, the test cut, the mat, how lines are cut and the connection.
    static let cutSettingKeys = ["ajustesPorCor", "testCutSize", "comBase", "baseDeCorte", "cutOutsidePrintedStrokes",
                                 "cutOverlapsOnce", "preferredConnection"]

    /// Preferences: Settings' tabs, the canvas aids, the last choices of Export, Offset, Nest, Trace and the Eraser.
    /// (The language is the Mac's: System Settings keeps it.)
    static let preferenceKeys = ["unit", "appearance", "showStartScreen", "showGoogleFonts", "startRecentLayout",
                                 "guideColor", "guidesVisible", "guidesLocked", "gridColor", "gridSpacing", "gridSubdivisions",
                                 "gridVisible", "gridSnap", "reguas", "snap", "arrowStep", "arrowStepShift", "arrowStepOption",
                                 "moveArtworkWithArtboard", "referenciaX", "referenciaY", "travaProporcao", "alignTo", "modoCor",
                                 "vincularImagens", "cmykProfile", "rgbProfile", "traceMargin", "traceNodes", "traceSmoothing",
                                 "diametroBorracha", "nestSettings", "offsetDistance", "offsetInside", "offsetCorner",
                                 "exportFormat", "exportCutLines", "exportResolution", "exportTransparent"]

    enum Failure: LocalizedError {
        case notSettings, newer(String)

        var errorDescription: String? {
            switch self {
            case .notSettings: String(localized: "This file isn’t a Cutline settings backup.")
            case .newer(let version):
                String(localized: "This file was made by a newer version of Cutline (\(version)). Update Cutline and try again.")
            }
        }
    }

    // MARK: The file

    /// Everything, or (Manage Workspaces › Export…) just these workspaces.
    static func file(workspaces only: [Workspace]? = nil) -> SettingsFile {
        var file = SettingsFile()
        if let only {
            file.workspaces = only
            return file
        }
        if Workspaces.enabled {
            let store = WorkspaceStore.shared
            file.workspaces = store.state.user
            file.activeWorkspace = store.state.active
        }
        let materials = GlobalSettings.shared.materials
        file.materials = materials.isEmpty ? nil : materials
        file.cutSettings = values(cutSettingKeys)
        file.preferences = values(preferenceKeys)
        return file
    }

    private static func values(_ keys: [String]) -> [String: SettingValue]? {
        var found: [String: SettingValue] = [:]
        for key in keys {
            if let object = UserDefaults.standard.object(forKey: key), let value = SettingValue(object) { found[key] = value }
        }
        return found.isEmpty ? nil : found
    }

    static func write(_ file: SettingsFile, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(file).write(to: url, options: .atomic)
    }

    static func read(_ url: URL) throws -> SettingsFile {
        let data = try Data(contentsOf: url)
        // The format first: a newer one may not decode here at all.
        struct Header: Decodable { var format: Int?; var appVersion: String? }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), let format = header.format else {
            throw Failure.notSettings
        }
        guard format <= SettingsFile.currentFormat else { throw Failure.newer(header.appVersion ?? "?") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(SettingsFile.self, from: data) else { throw Failure.notSettings }
        return file
    }

    /// How many items each part of the file has (0: none).
    static func count(_ part: Part, in file: SettingsFile) -> Int {
        switch part {
        case .workspaces: Workspaces.enabled ? file.workspaces?.count ?? 0 : 0
        case .materials: file.materials?.count ?? 0
        case .cutSettings: accepted(file.cutSettings, cutSettingKeys).count
        case .preferences: accepted(file.preferences, preferenceKeys).count
        }
    }

    /// The file's values this app takes: listed keys, each of the kind it already has here.
    private static func accepted(_ values: [String: SettingValue]?, _ keys: [String]) -> [(String, SettingValue)] {
        guard let values else { return [] }
        return keys.compactMap { key in
            guard let value = values[key] else { return nil }
            if let object = UserDefaults.standard.object(forKey: key), let here = SettingValue(object), !here.sameKind(as: value) {
                return nil
            }
            return (key, value)
        }
    }

    // MARK: Restoring

    /// Back Up Settings…: everything to a file the user picks.
    static func backUp() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.cutlineSettings]
        panel.nameFieldStringValue = String(localized: "Cutline Settings")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try write(file(), to: url) } catch { NSAlert(error: error).runModal() }
    }

    /// Restore…: a file the user picks.
    static func chooseAndRestore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.cutlineSettings]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        restore(from: url)
    }

    /// From Restore… or a .cutlinesettings opened in the Finder: asks which parts, then restores them.
    static func restore(from url: URL) {
        do {
            let file = try read(url)
            let alert = restoreAlert(file, name: url.deletingPathExtension().lastPathComponent)
            guard alert.alert.runModal() == .alertFirstButtonReturn else { return }
            let parts = Set(alert.boxes.filter { $0.value.state == .on }.map(\.key))
            let log = apply(file, parts: parts, replace: alert.replace.indexOfSelectedItem == 1)
            NSLog("Settings restored: %@", log.joined(separator: "; "))
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// The question: a checkbox for each part the file has, and what to do with names already in use.
    static func restoreAlert(_ file: SettingsFile, name: String) -> (alert: NSAlert, boxes: [Part: NSButton], replace: NSPopUpButton) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Restore settings from “\(name)”?")
        let date = file.created.formatted(date: .abbreviated, time: .shortened)
        alert.informativeText = String(localized: "Made with Cutline \(file.appVersion) on \(date). The preferences you check replace this Mac’s; workspaces and materials join the ones here.")
        var boxes: [Part: NSButton] = [:]
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for part in Part.allCases {
            let n = count(part, in: file)
            guard n > 0 else { continue }
            let title: String = switch part {
            case .workspaces: String(localized: "Workspaces (\(n))")
            case .materials: String(localized: "My Materials (\(n))")
            case .cutSettings: String(localized: "Cut Settings")
            case .preferences: String(localized: "Preferences (\(n))")
            }
            let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            box.state = .on
            boxes[part] = box
            stack.addArrangedSubview(box)
        }
        let replace = NSPopUpButton(frame: .zero, pullsDown: false)
        replace.addItems(withTitles: [String(localized: "Keep Both"), String(localized: "Replace")])
        if boxes[.workspaces] != nil || boxes[.materials] != nil {
            let label = NSTextField(labelWithString: String(localized: "When a name is already in use:"))
            let row = NSStackView(views: [label, replace])
            row.spacing = 6
            stack.setCustomSpacing(12, after: stack.arrangedSubviews.last ?? stack)
            stack.addArrangedSubview(row)
        }
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        alert.accessoryView = stack
        alert.addButton(withTitle: String(localized: "Restore"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if boxes.isEmpty { alert.buttons.first?.isEnabled = false }
        return (alert, boxes, replace)
    }

    /// Restores those parts; `replace`: a workspace or material whose name is in use changes the one here (otherwise
    /// it comes in with a number). Returns what changed, for the log. A hidden test copy only says what would change.
    @discardableResult
    static func apply(_ file: SettingsFile, parts: Set<Part>, replace: Bool) -> [String] {
        var log: [String] = []
        var dryRun = false
        #if DEBUG
        dryRun = DebugHooks.hidden
        #endif
        let defaults = UserDefaults.standard
        if parts.contains(.workspaces), Workspaces.enabled, let list = file.workspaces, !list.isEmpty {
            if dryRun {
                log.append("workspaces: " + list.map(\.name).joined(separator: ","))
            } else {
                let store = WorkspaceStore.shared
                let result = store.add(list, replace: replace)
                log += result.log
                // The one that was active there, active here.
                if let active = file.activeWorkspace, let id = BuiltInWorkspace(rawValue: active)?.rawValue ?? result.ids[active] {
                    store.switchTo(id)
                }
            }
        }
        if parts.contains(.materials), let list = file.materials {
            let settings = GlobalSettings.shared
            for material in list {
                let name = material.name.trimmingCharacters(in: .whitespaces)
                let here = settings.material(name)
                if here?.settings == material.settings {
                    log.append("material \(name): same")
                    continue
                }
                var target = name
                if here != nil && !(replace && settings.isUserMaterial(name)) {
                    var n = 2
                    while settings.material("\(name) \(n)") != nil { n += 1 }
                    target = "\(name) \(n)"
                }
                log.append(target == name ? "material \(name)" : "material \(name) as \(target)")
                if !dryRun { settings.saveMaterial(target, settings: material.settings) }
            }
        }
        for (part, values, keys) in [(Part.cutSettings, file.cutSettings, cutSettingKeys), (.preferences, file.preferences, preferenceKeys)]
            where parts.contains(part) {
            for (key, value) in accepted(values, keys) {
                log.append(key)
                if !dryRun { defaults.set(value.object, forKey: key) }
            }
        }
        if !dryRun {
            if parts.contains(.cutSettings) { GlobalSettings.shared.reload() }
            if parts.contains(.preferences) { (AppAppearance(rawValue: defaults.string(forKey: AppAppearance.key) ?? "") ?? .automatic).apply() }
        }
        return log
    }
}
