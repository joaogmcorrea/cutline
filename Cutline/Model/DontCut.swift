// Don't Cut (right click and Object menu): the selected objects stay in the drawing and in the print, but their cut
// line doesn't go to the machine. The line keeps its color (`CanvasObject.cutOff`): the canvas and the Send window's
// preview draw it light gray (solid: a dashed line is a way of cutting). Objects without a cut line (a stroke of None)
// are left out.
import SwiftUI

extension Document {
    /// How the menu item shows: nil = nothing to apply it to (no selected object has a cut line).
    enum DontCutState { case cutting, mixed, notCutting }

    /// The selected objects that have a cut line: the only ones Don't Cut applies to.
    private var selectedLines: [CanvasObject] { selectedObjects.filter(\.cutsLine) }

    var dontCutState: DontCutState? {
        let lines = selectedLines
        guard !lines.isEmpty else { return nil }
        let off = lines.filter(\.cutOff).count
        return off == 0 ? .cutting : off == lines.count ? .notCutting : .mixed
    }

    /// Every selected line stops cutting; if all of them were already off, they cut again. One undo step.
    func toggleDontCut() {
        guard let state = dontCutState else { return }
        let off = state != .notCutting
        registrar()
        for i in objects.indices where selection.contains(objects[i].id) && objects[i].cutsLine { objects[i].cutOff = off }
    }

    /// The visible objects on an artboard whose line is set to Don't Cut (the Send window shows them in gray).
    func dontCutObjects(on artboard: Artboard) -> [CanvasObject] {
        objectsInOrder.filter { object in
            object.cutsLine && object.cutOff && visible(object) && object.shapePath.boundingRect.intersects(artboard.rect)
        }
    }

    /// The Send window's Show: selects them on the canvas (to turn their cut back on).
    func selectDontCut(on artboard: Artboard) {
        selection = Set(dontCutObjects(on: artboard).filter { !untouchable($0) }.map(\.id))
    }

    /// The line of an object set to Don't Cut, on the canvas and in the Send window's preview.
    static let dontCutGray = Color(white: 0.78)
}
