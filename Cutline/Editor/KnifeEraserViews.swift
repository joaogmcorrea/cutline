// The Eraser's pieces of interface (Model/KnifeEraser.swift): the ring that follows the pointer, as big as the eraser,
// and the control bar's size field. Only with `Feature.knifeEraser` (ReleaseGate.swift).
import SwiftUI

/// The circle under the pointer with the Eraser tool: how much a click erases.
struct EraserRing: View {
    let viewState: ViewState
    let pointer: Pointer
    let diameter: Double

    var body: some View {
        if let p = pointer.canvas {
            let side = max(diameter * viewState.scale, 4)
            ZStack {
                Circle().stroke(Color.white.opacity(0.9), lineWidth: 2.5)
                Circle().stroke(Color.black.opacity(0.75), lineWidth: 1)
            }
            .frame(width: side, height: side)
            .position(p)
            .allowsHitTesting(false)
        }
    }
}

/// The control bar with the Eraser: its size (`[` and `]` also change it) and what it erases.
struct EraserBar: View {
    @Bindable var doc: Document
    @AppStorage(EraserSize.key) private var diameter = EraserSize.defaultValue
    @AppStorage(LengthUnit.key) private var unit = LengthUnit.mm

    var body: some View {
        HStack(spacing: 8) {
            Text("Eraser").fontWeight(.semibold).fixedSize()
            Text("Diameter").foregroundStyle(.secondary).fixedSize()
            // The field confirms the value again on losing focus: it only changes when the number is different.
            let shown = Binding(get: { unit.show(diameter) }, set: { (typed: Double) in
                let v = min(max(unit.mm(typed), EraserSize.range.lowerBound), EraserSize.range.upperBound)
                if abs(v - diameter) > 1e-6 { diameter = v }
            })
            TextField("Diameter", value: shown, format: .number.precision(.fractionLength(0...unit.fractionDigits)))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 50)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .stepperArrows(shown, step: unit == .mm ? 1 : 0.1)
                .help("The eraser’s diameter ([ and ] change it)")
            Text(verbatim: unit.symbol).foregroundStyle(.secondary).fixedSize()
            Divider().frame(height: 16)
            Text(doc.selection.isEmpty ? "Erases any shape it touches" : "Erases only the selection")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
