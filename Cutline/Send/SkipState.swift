// Skip: where each object of a job stands, and what the queue shows about it (the objects themselves are in
// Model/SkipObjects.swift, which the Quick Look extensions share; this part needs the app's release gate).
import CutlineKit
import Foundation

/// Where an object stands in a job, for the Skip window.
enum SkipState {
    /// The machine said it finished it.
    case cut
    /// The machine was on it when the cut paused or stopped (it may be cut, whole or in part).
    case cuttingNow
    case toCut
    case skipped
}

extension Job {
    /// Skip is offered on a job with something left to cut and at least 2 objects (as on Bambu's printers).
    var canSkip: Bool {
        Feature.skipObjects.isOn && !marksCheck && cutObjects.objects.count > 1
            && (inProgress || canContinue)
    }

    /// The paths of the skipped objects, for the machine.
    var skippedPaths: Set<PathKey> {
        guard !skipped.isEmpty else { return [] }
        var keys: Set<PathKey> = []
        for (layer, objects) in cutObjects.pathObjects.enumerated() {
            for (path, object) in objects.enumerated() where skipped.contains(object) {
                keys.insert(PathKey(layer: layer, path: path))
            }
        }
        return keys
    }

    /// The paths the machine is on: from where it said it finished to where it has received (at least the next one).
    var pathsCuttingNow: Set<PathKey> {
        guard let reached = reachedPoint?.normalized(for: layers) else { return [] }
        var end = reached.pathsDone + 1
        if let sent = sentPoint, sent.layer == reached.layer, sent.pass == reached.pass { end = max(end, sent.pathsDone) }
        let count = layers[reached.layer].paths.count
        return Set((reached.pathsDone..<min(end, count)).map { PathKey(layer: reached.layer, path: $0) })
    }

    /// Each object's state. Finished: every path of it is behind where the machine got (in its layer's last pass).
    func skipStates() -> [UUID: SkipState] {
        let now = inProgress || canContinue ? pathsCuttingNow : []
        var allDone: [UUID: Bool] = [:]
        var anyNow: Set<UUID> = []
        for (layer, objects) in cutObjects.pathObjects.enumerated() where layers.indices.contains(layer) {
            let lastPass = max(layers[layer].settings.passes, 1) - 1
            for (path, object) in objects.enumerated() {
                let done = reachedPoint.map { CutCheckpoint(layer: layer, pass: lastPass, pathsDone: path + 1) <= $0 } ?? false
                allDone[object] = (allDone[object] ?? true) && done
                if now.contains(PathKey(layer: layer, path: path)) { anyNow.insert(object) }
            }
        }
        var states: [UUID: SkipState] = [:]
        for object in cutObjects.objects {
            states[object.id] = skipped.contains(object.id) ? .skipped
                : allDone[object.id] == true ? .cut
                : anyNow.contains(object.id) ? .cuttingNow
                : .toCut
        }
        return states
    }

    /// "Skipped objects: 2." under Continue Cut's line.
    var skippedText: String? { skipped.isEmpty ? nil : String(localized: "Skipped objects: \(skipped.count).") }
}
