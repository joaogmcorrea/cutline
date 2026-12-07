// The cut that didn't finish (a dropped connection, an error, Stop, or Cutline closing in the middle) is kept on disk
// with how far the machine got, so Continue Cut picks it up from there, even after Cutline opens again.
import CoreGraphics
import CutlineKit
import Foundation

nonisolated enum UnfinishedCut {
    /// What goes to the machine again: the job as it was sent.
    struct Saved: Codable {
        var name: String
        var layers: [CutLayer]
        var registration: Cutter.Registration?
        var withMat: Bool
        var base: CuttingMat?
        var trackEnhancing: Bool
        var media: CGSize
        var date: Date
        /// Skip: the objects of the paths (nil in a cut kept by a version before Skip).
        var cutObjects: JobObjects?
    }

    /// ~/Library/Application Support/Cutline/Unfinished Cut (the simulated machine keeps its own, so a test never
    /// touches a real one).
    static func folder(simulated: Bool) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Cutline/" + (simulated ? "Unfinished Cut (Simulated)" : "Unfinished Cut"))
    }

    private static func jobFile(_ simulated: Bool) -> URL { folder(simulated: simulated).appending(path: "job.json") }
    private static func pointFile(_ simulated: Bool) -> URL { folder(simulated: simulated).appending(path: "progress.json") }
    private static func skippedFile(_ simulated: Bool) -> URL { folder(simulated: simulated).appending(path: "skipped.json") }

    /// A new cut starts: it replaces the one kept before (the queue only moves on once that one is dealt with).
    static func start(_ saved: Saved, simulated: Bool) {
        try? FileManager.default.createDirectory(at: folder(simulated: simulated), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: pointFile(simulated))
        try? FileManager.default.removeItem(at: skippedFile(simulated))
        try? JSONEncoder().encode(saved).write(to: jobFile(simulated), options: .atomic)
    }

    /// How far the machine got (after each block it finishes).
    static func reached(_ point: CutCheckpoint, simulated: Bool) {
        try? JSONEncoder().encode(point).write(to: pointFile(simulated), options: .atomic)
    }

    /// The objects left out (Skip).
    static func skip(_ objects: Set<UUID>, simulated: Bool) {
        try? JSONEncoder().encode(objects).write(to: skippedFile(simulated), options: .atomic)
    }

    static func loadSkipped(simulated: Bool) -> Set<UUID> {
        (try? Data(contentsOf: skippedFile(simulated))).flatMap { try? JSONDecoder().decode(Set<UUID>.self, from: $0) } ?? []
    }

    /// The cut finished, or the person removed it from the queue.
    static func clear(simulated: Bool) {
        try? FileManager.default.removeItem(at: folder(simulated: simulated))
    }

    static func load(simulated: Bool) -> (Saved, CutCheckpoint?)? {
        guard let data = try? Data(contentsOf: jobFile(simulated)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        let point = (try? Data(contentsOf: pointFile(simulated))).flatMap { try? JSONDecoder().decode(CutCheckpoint.self, from: $0) }
        return (saved, point)
    }
}
