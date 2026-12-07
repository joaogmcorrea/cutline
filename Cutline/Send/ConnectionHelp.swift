// What the ⓘ next to Try Again shows when the connection failed (Machine.connectionTrouble). On 07/12/2026 the owner's
// Portrait 4 locked up over Bluetooth three times: its Bluetooth adapter (a CSR8510 A10 USB dongle inside the machine)
// stopped answering and advertising. Turning the machine off and on didn't bring it back, nor unplugging the power
// supply for a moment: the board keeps power for a while. Unplugged a little longer, it came back without opening the
// machine. Over Bluetooth the tip says so first; Silhouette's page comes after.
import AppKit
import SwiftUI

struct ConnectionHelpTip: View {
    /// The machine was on Bluetooth (on the cable there's only Silhouette's page).
    let bluetooth: Bool
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if bluetooth {
                Text("The machine stopped answering?").font(.headline)
                Text("Its Bluetooth adapter sometimes locks up, and the machine disappears until it loses power. Turn it off, unplug the power supply and wait 30 seconds before plugging it in again. Turning it off alone isn’t enough.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Then load the mat again: Continue Cut goes on from where the cut stopped.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            Button("Silhouette’s connection troubleshooting") { NSWorkspace.shared.open(url) }
                .buttonStyle(.link)
        }
        .font(.callout)
        .padding(14)
        .frame(width: 320, alignment: .leading)
    }
}
