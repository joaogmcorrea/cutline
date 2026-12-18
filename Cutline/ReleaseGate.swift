// Features that are finished in the code but reach people in a later release, on the owner's schedule (06/11/2026):
// a feature shows in the app once it's in `Feature.released`. Its code ships before that; only the ways in (menus,
// tools, panels, buttons) stay hidden. To see everything on a Mac before the release:
//   defaults write io.github.joaogmcorrea.cutline previewFeatures -bool YES
// or, in a debug build, CUTLINE_ALL_FEATURES=1.
import Foundation

enum Feature: String, CaseIterable {
    // 1.6.0 (13/11/2026)
    case colorProfiles, colorPicker, gradients, layerBlending, trackEnhancing
    // 1.7.0 (20/11/2026)
    case typeOnPath, linkedImages, googleFonts, grid
    // 1.8.0 (27/11/2026)
    case nesting
    // Planned for 1.10.0 (11/12/2026), moved to the next week's release (10/12/2026, the owner's choice)
    case knifeEraser
    // Done on 07/12/2026, out of the 1.9.1 fix: Pause and Stop with the Send button turned into the queue (File menu,
    // toolbar, queue card, the Send window closing when the cut starts), released in 1.10.0; and space + ⌘ to zoom,
    // still in the queue.
    case cutQueue, spaceZoom
    // 1.9.1 (07/12/2026): the beta program (Beta.swift): Settings › Updates in a tab of its own with "Try beta features",
    // its logs and the 4 registration marks, and the detailed logs of Settings › Machine. Hidden, Updates stays in General.
    case betaProgram
    // Done on 07/12/2026, in the queue for a later release: Don't Cut on the right click and in the Object menu
    // (Model/DontCut.swift). A file that already has objects set to Don't Cut still leaves them out of the cut.
    case dontCut
    // Done on 07/12/2026, in the queue for a later release: Skip, objects left out of a cut while it runs or after it
    // stops (Model/SkipObjects.swift, Send/SkipObjectsWindow.swift).
    case skipObjects
    // Done on 07/12/2026, in the queue for a later release: Simplify Paths (CutlineKit/PathSimplifier.swift), points
    // left out before sending, 0.025 mm always and more by choice in the Send window, with a loupe over its preview.
    // Hidden, nothing is simplified, as before.
    case simplifyPaths
    // Done on 09/12/2026, in the queue for a later release: a printed stroke is cut along its outer edge
    // (Model/PrintedStrokeCut.swift) and its switch in Settings › Machine. Hidden, the cut goes down the path, as before.
    case printedStrokeCut
    // Done on 09/12/2026, in the queue for a later release: the stroke (cut) color in the control bar, beside the line
    // style, as in Studio's bar (Editor/ControlBar.swift, `StrokeColorButton`).
    case strokeColorBar
    // Done on 09/12/2026, in the queue for a later release: sticker borders in the Nest panel (Model/StickerBorder.swift),
    // a through cut around each sticker, a border away from its kiss cut. Hidden, the Nest works as before.
    case stickerBorders
    // Done on 09/12/2026, in the queue for a later release: lines on top of each other in one cut color are cut once
    // (Model/OverlapCut.swift), with its switch in Settings › Machine. Hidden, every object's lines are cut, as before.
    case overlapCutOnce
    // Done on 09/12/2026, in the queue for a later release: the side panels as in Illustrator (Editor/PanelDock.swift,
    // Editor/PanelLayout.swift): panels in tabs, rows that minimize, columns open or in icons, groups floating over the
    // canvas, dragged between them. Hidden, the side panel is the one before (Editor/SidePanel.swift).
    case panelDock
    // Done on 10/12/2026, in the queue: workspaces as in Illustrator (Editor/Workspaces.swift): Window › Workspace and a
    // switcher in the toolbar, built-in ones and the user's, Reset, Save Changes, Manage Workspaces…. On only with
    // panelDock (`Workspaces.enabled`). Hidden, the panels have one layout, as before.
    case workspaces
    // Done on 10/12/2026, in the queue: Settings › General › Back Up Settings… and Restore… (SettingsBackup.swift), a
    // .cutlinesettings file with the workspaces, My materials, the cut settings and the preferences, for a new Mac.
    case settingsBackup
    // Done on 15/12/2026, in the queue: the Nest's search (Model/NestSearch.swift). After the first preview, whole
    // sheets are laid out and compared, and the preview changes once when that fits more or ends higher. Hidden, the
    // Nest works as before: one piece at a time, the turn whose bottom edge ends highest.
    case nestSearch

    /// The released ones: each release adds its features here.
    static let released: Set<Feature> = [.colorProfiles, .colorPicker, .gradients, .layerBlending, .trackEnhancing,
                                          .typeOnPath, .linkedImages, .googleFonts, .grid, .nesting, .betaProgram,
                                          // 1.10.0 (10/12/2026)
                                          .cutQueue, .skipObjects, .simplifyPaths, .stickerBorders,
                                          // 1.11.0
                                          .knifeEraser, .spaceZoom, .dontCut, .printedStrokeCut, .strokeColorBar,
                                          .overlapCutOnce, .panelDock, .workspaces, .settingsBackup,
                                          // 1.11.1
                                          .nestSearch]

    /// Shown in the app: released, or every feature on a Mac that asked to preview them.
    var isOn: Bool { Self.released.contains(self) || Self.previewAll }

    static let previewAll: Bool = {
        if UserDefaults.standard.bool(forKey: "previewFeatures") { return true }
        #if DEBUG
        if ProcessInfo.processInfo.environment["CUTLINE_ALL_FEATURES"] == "1" { return true }
        #endif
        return false
    }()
}
