// The toolbar's Send button, which turns into the queue while the machine works (option A of the mockups, 07/12/2026):
// a ring with the progress and the color being cut; a click opens the queue with Pause and Stop. Also the card of the
// job being cut (in every queue list) and the question before stopping.
import AppKit
import CutlineKit
import SwiftUI

/// Send when the machine is free; the queue while it works.
struct QueueButton: View {
    @Environment(Machine.self) private var machine
    /// The document has something to send (Send is off without it).
    let canSend: Bool
    let openSend: () -> Void
    @State private var isOpen = false
    /// The last job just finished: "Done" in green for a few seconds.
    @State private var showsDone = false

    private enum Mode { case send, done, working, paused, stopped }

    private var mode: Mode {
        if machine.stopped != nil { return .stopped }
        if machine.paused { return .paused }
        if machine.pending > 0 { return .working }
        return showsDone ? .done : .send
    }

    var body: some View {
        Group {
            switch mode {
            case .send:
                // Icon: the machine's blade holder (needle) cutting the paper — the owner's drawing in the sketch.
                Button(action: openSend) { Label { Text("Send") } icon: { icon(.needle, size: 18) } }
                    .disabled(!canSend)
                    .help("Send to the cutter (⌘E)")
            case .done:
                Button(action: openSend) { Label { Text("Done") } icon: { icon(.checkCircle) } }
                    .tint(.green)
                    .help("The machine finished cutting. Click to send again.")
            default:
                Button { isOpen.toggle() } label: { workingLabel }
                    .tint(mode == .stopped ? .orange : mode == .paused ? .yellow : nil)
                    .help(mode == .stopped ? "The queue stopped: open it to try again or remove the job" as LocalizedStringKey
                          : "Job queue: progress, Pause and Stop")
                    .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                        QueuePopover { isOpen = false; openSend() }
                    }
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.glassProminent)
        .onChange(of: machine.pending) { before, now in
            // The last job finished well: "Done" for 4 s, then Send again.
            guard before > 0, now == 0, machine.queue.last?.status == .done else { return }
            showsDone = true
            Task {
                try? await Task.sleep(for: .seconds(4))
                showsDone = false
            }
        }
    }

    @ViewBuilder
    private var workingLabel: some View {
        let waiting = machine.queue.filter { $0.status == .waiting }.count
        HStack(spacing: 6) {
            switch mode {
            case .stopped:
                icon(.warning)
                Text("Queue Stopped")
            case .paused:
                icon(.jobPause)
                Text("Paused")
            default:
                if let job = machine.cuttingJob, let clock = job.clock {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        ProgressRing(fraction: clock.fraction(at: context.date))
                    }
                    Text("Cutting \(clock.layer)/\(job.layers.count)")
                        .monospacedDigit()
                } else {
                    ProgressView().controlSize(.mini)
                    Text("Starting")
                }
            }
            if waiting > 0 {
                Text(verbatim: "+\(waiting)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 5)
                    .background(.white.opacity(0.25), in: Capsule())
                    .help("Jobs waiting in the queue")
            }
        }
        .padding(.horizontal, 2)
    }

    /// Toolbar icon at the size of the system ones (the SVGs are 16 pt).
    private func icon(_ resource: ImageResource, size: Double = 16) -> some View {
        Image(resource).resizable().frame(width: size, height: size)
    }
}

/// A small ring that fills with the progress.
private struct ProgressRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.3), lineWidth: 2.4)
            Circle().trim(from: 0, to: max(fraction, 0.02))
                .stroke(.white, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 15, height: 15)
        .accessibilityLabel(Text("\(Int(fraction * 100))% cut"))
    }
}

/// The queue button's popover: the machine, the job being cut with Pause and Stop, the ones waiting, and Send for this
/// document.
private struct QueuePopover: View {
    @Environment(Machine.self) private var machine
    let addAnother: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioNotice()
            HStack(spacing: 7) {
                Circle().fill(machine.paused ? Color.yellow : machine.stopped != nil ? .orange : .green).frame(width: 7, height: 7)
                Text(verbatim: machine.modelName)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            QueueList()
            Divider()
            HStack {
                Button("Add Another Job…", image: .plus, action: addAnother)
                    .buttonStyle(.borderless)
                    .help("Opens the Send window for this document: the job goes into the queue")
                Spacer()
                Text(verbatim: "⌘E").foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}

/// The job being cut: name, what the machine is doing, the progress by the time estimate, Pause/Resume and Stop.
struct CurrentJobCard: View {
    @Environment(Machine.self) private var machine
    let job: Job

    private var tint: Color { machine.paused ? .yellow : machine.stopping ? .orange : .accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(machine.paused ? .jobPause : .needle)
                Text(job.name).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 6)
                // Holder 2, or a tool other than the blade: not tried on a machine yet.
                if job.layers.contains(where: { $0.holder != 1 || $0.tool != .blade }) { ExperimentalBadge() }
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let clock = job.clock {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 3) {
                        ProgressView(value: clock.fraction(at: context.date))
                            .tint(tint)
                        Text(verbatim: "≈ " + Self.timeLeft(clock.secondsLeft(at: context.date)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            if machine.paused {
                Text("Straighten the sheet if you need to, but leave the mat in the machine: unloading it loses the position.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if machine.canPause {
                    if machine.paused {
                        Button("Resume", image: .jobResume) { machine.resume() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("Pause", image: .jobPause) { machine.pause() }
                            .disabled(!machine.canPauseNow)
                            .help(machine.canPauseNow ? "Raises the blade and stops where it is, until Resume" as LocalizedStringKey
                                  : "Pause works once the machine starts cutting")
                    }
                }
                // Skip (Model/SkipObjects.swift): with the count of the ones already skipped, as Bambu's button.
                if job.canSkip {
                    Button(job.skipped.isEmpty ? String(localized: "Skip") : String(localized: "Skip (\(job.skipped.count))"),
                           image: .jobSkip) { SkipObjectsSheet.open(machine, job: job.id) }
                        .disabled(machine.stopping)
                        .help("Choose objects not to cut in this job")
                }
                Button("Stop…", image: .jobStop) { StopCut.ask(machine) }
                    .tint(.red)
                    .disabled(machine.stopping)
                    .help("Stops this job (⌘.)")
                if machine.stopping {
                    ProgressView().controlSize(.small)
                    Text("Stopping…").font(.caption).foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .padding(12)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
    }

    private var detail: String {
        if machine.paused { return String(localized: "Paused · blade up") }
        if case .cutting(let text) = job.status { return text }
        return ""
    }

    /// "1 min 20 s left", "40 s left".
    static func timeLeft(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        let text = s < 60 ? "\(max(1, s)) s" : "\(s / 60) min \(s % 60) s"
        return String(localized: "\(text) left")
    }
}

/// The question before stopping (the card's Stop… and File › Stop Cutting, ⌘.).
@MainActor
enum StopCut {
    static func ask(_ machine: Machine) {
        guard let job = machine.cuttingJob, !machine.stopping else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Stop cutting “\(job.name)”?")
        alert.informativeText = machine.canPause
            ? String(localized: "The machine raises the blade and stops. What’s cut stays cut. The jobs waiting in the queue don’t start until you continue.")
            : String(localized: "The machine finishes the stretch it already received (a few seconds) and stops. What’s cut stays cut. The jobs waiting in the queue don’t start until you continue.")
        let stop = alert.addButton(withTitle: String(localized: "Stop"))
        stop.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Keep Cutting"))
        #if DEBUG
        // CUTLINE_TEST_STOP=1: answers Stop without showing the question.
        if DebugHooks.stopWithoutAsking { machine.stop(); return }
        #endif
        let answer: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { machine.stop() }
        }
        if let window = NSApp.mainWindow {
            alert.beginSheetModal(for: window.attachedSheet ?? window, completionHandler: answer)
        } else {
            answer(alert.runModal())
        }
    }
}
