// The blade the machine says is in a holder, with Silhouette Studio's values for it: how deep it goes, the offset it is
// cut with and whether it is set by hand. Only the AutoBlade is set by the machine (`TF`); Studio sends `TF` for no
// other blade and, for the others, shows a step asking to turn the blade by hand to the depth.
import Foundation

public enum CutterBlade: Sendable, Hashable, CaseIterable {
    case autoBlade, ratchet, deepCut, kraft2mm, kraft3mm

    /// From the code the machine gives for one holder (`Cutter.toolSetup()`, "2,4": holder 1 has 2, holder 2 has 4).
    /// Code 4 is the 2 mm Kraft Blade in holder 1 and the 3 mm one in holder 2. nil: not a blade, or one Studio
    /// doesn't give a depth (rotary, fine-cut…).
    public init?(code: Int, holder: Int) {
        switch code {
        case 1: self = .ratchet
        case 2: self = .autoBlade
        case 3: self = .deepCut
        case 4: self = holder == 2 ? .kraft3mm : .kraft2mm
        default: return nil
        }
    }

    /// The blade in `holder` (1 or 2) from the machine's answer ("2,4"); nil if it doesn't say or isn't one of these.
    public static func inHolder(_ holder: Int, answer: String?) -> CutterBlade? {
        guard let answer else { return nil }
        let codes = answer.split(separator: ",", omittingEmptySubsequences: false)
        guard holder >= 1, holder <= codes.count,
              let code = Int(codes[holder - 1].trimmingCharacters(in: .whitespaces)) else { return nil }
        return CutterBlade(code: code, holder: holder)
    }

    /// The deepest setting (Studio: 10 for the AutoBlade and the Ratchet, 20 for the Deep-Cut and the 2 mm Kraft,
    /// 30 for the 3 mm Kraft). Each step is 0.1 mm.
    public var maxDepth: Int {
        switch self {
        case .autoBlade, .ratchet: 10
        case .deepCut, .kraft2mm: 20
        case .kraft3mm: 30
        }
    }

    public var depthRange: ClosedRange<Int> { 1...maxDepth }

    /// Turned by hand: the machine doesn't set it, so the depth isn't sent.
    public var isManual: Bool { self != .autoBlade }

    /// Studio's offset for the blade, in plotter units (the `FC` value): 18 (0.9 mm) for all but the Kraft Blades.
    public var offset: Int {
        switch self {
        case .autoBlade, .ratchet, .deepCut: 18
        case .kraft2mm: 88
        case .kraft3mm: 68
        }
    }

    /// `offset` in mm.
    public var offsetMM: Double { Double(offset) / 20.0 }

    /// The English name, for the transcript.
    public var logName: String {
        switch self {
        case .autoBlade: "AutoBlade"
        case .ratchet: "Ratchet Blade"
        case .deepCut: "Deep-Cut Blade"
        case .kraft2mm: "Kraft Blade, 2 mm"
        case .kraft3mm: "Kraft Blade, 3 mm"
        }
    }
}
