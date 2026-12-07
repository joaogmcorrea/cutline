// The connection each machine uses when it's on the cable and on Bluetooth at the same time (Settings › Machine), and the
// machines this Mac has connected to, so they can be listed there. A machine without its own choice follows "Try first".
import CutlineKit
import SwiftUI

nonisolated enum MachineLinks {
    /// The keys stored on disk keep the names of the 1.0 format (Portuguese): [machine key: "usb" | "bluetooth"].
    static let choicesKey = "conexaoPorMaquina"
    /// [machine key: name as found ("Portrait 4-0000001")].
    static let knownKey = "maquinasConhecidas"

    /// The machine's own choice; nil = follows "Try first".
    static func choice(for cutter: DiscoveredCutter) -> PreferredConnection? {
        guard let key = cutter.machineKey else { return nil }
        return choice(forKey: key)
    }

    static func choice(forKey key: String) -> PreferredConnection? {
        (UserDefaults.standard.dictionary(forKey: choicesKey)?[key] as? String).flatMap(PreferredConnection.init(rawValue:))
    }

    static func setChoice(_ choice: PreferredConnection?, forKey key: String) {
        var all = UserDefaults.standard.dictionary(forKey: choicesKey) ?? [:]
        all[key] = choice?.rawValue
        UserDefaults.standard.set(all, forKey: choicesKey)
    }

    /// The link this machine uses when it's on both.
    static func preferred(_ cutter: DiscoveredCutter) -> DiscoveredCutter.Link {
        (choice(for: cutter) ?? PreferredConnection.current) == .bluetooth ? .bluetooth : .usb
    }

    /// Some machine (found now or saved) is set to Bluetooth.
    static var anyPrefersBluetooth: Bool {
        PreferredConnection.current == .bluetooth
            || (UserDefaults.standard.dictionary(forKey: choicesKey)?.values.contains { $0 as? String == "bluetooth" } ?? false)
    }

    /// Remembers a machine that connected (for the list in Settings).
    static func remember(_ cutter: DiscoveredCutter) {
        guard let key = cutter.machineKey else { return }
        var all = UserDefaults.standard.dictionary(forKey: knownKey) ?? [:]
        guard all[key] as? String != cutter.name else { return }
        all[key] = cutter.name
        UserDefaults.standard.set(all, forKey: knownKey)
    }

    /// The machines this Mac has connected to, by name.
    static var known: [(key: String, cutter: DiscoveredCutter)] {
        let all = UserDefaults.standard.dictionary(forKey: knownKey) as? [String: String] ?? [:]
        return all.map { (key: $0.key, cutter: DiscoveredCutter(id: UUID(), name: $0.value)) }
            .sorted { $0.cutter.name.localizedStandardCompare($1.cutter.name) == .orderedAscending }
    }

    /// "Cameo 5 · S/N 0000001".
    static func label(_ cutter: DiscoveredCutter) -> String {
        [Hardware.match(bluetoothName: cutter.name)?.modelName ?? cutter.model, cutter.serial.map { String(localized: "S/N \($0)") }]
            .compactMap(\.self).joined(separator: " · ")
    }
}

/// Settings › Machine: one row per machine this Mac has connected to, with its connection.
struct MachineLinksRow: View {
    @AppStorage(PreferredConnection.key) private var connection = PreferredConnection.usb
    @State private var known = MachineLinks.known
    /// The choices made in this window (they live in one dictionary in UserDefaults, which SwiftUI doesn't watch).
    @State private var choices: [String: PreferredConnection?] = [:]

    var body: some View {
        SettingsRow("Each machine:") {
            VStack(alignment: .leading, spacing: 8) {
                if known.isEmpty {
                    SettingsNote("The machines this Mac connects to appear here, each with its own connection.")
                } else {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                        ForEach(known, id: \.key) { machine in
                            GridRow {
                                Text(verbatim: MachineLinks.label(machine.cutter))
                                Picker(MachineLinks.label(machine.cutter), selection: binding(machine.key)) {
                                    Text("Like Try First (\(connection.name))").tag(PreferredConnection?.none)
                                    ForEach(PreferredConnection.allCases) { Text($0.name).tag(PreferredConnection?.some($0)) }
                                }
                                .labelsHidden()
                                .fixedSize()
                            }
                        }
                    }
                    SettingsNote("With two machines, one on the cable and one on Bluetooth, Cutline finds both and you switch in the Send window.")
                }
            }
        }
        .onAppear { known = MachineLinks.known }
    }

    private func binding(_ key: String) -> Binding<PreferredConnection?> {
        Binding(get: { choices[key] ?? MachineLinks.choice(forKey: key) },
                set: { choices[key] = .some($0); MachineLinks.setChoice($0, forKey: key) })
    }
}
