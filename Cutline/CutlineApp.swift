// Cutline — editor and cutter for Silhouette machines (macOS, SwiftUI, Liquid Glass).
import SwiftUI

@main
struct CutlineApp: App {
    /// One connection to the cutter for the whole app.
    @State private var machine = Machine()
    /// The start screen instead of a blank document (StartScreen.swift).
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        // On launch, a new blank document (not the open-file panel).
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        // Documents in tabs, as in Illustrator and Silhouette Studio: the system setting
        // ("Prefer tabs when opening documents") applies to this app only.
        UserDefaults.standard.set("always", forKey: "AppleWindowTabbingMode")
        // Settings › Appearance: light, dark or as the system.
        AppAppearance.current.apply()
        // The arrows' old steps (1 mm, 10 mm) give way to Illustrator's (once).
        Preferences.migrateArrowSteps()
        // The Google Fonts added to Cutline, for this process only, before any document opens (GoogleFonts/).
        GoogleFonts.activateAdded()
        // Fonts activated while the app is open (Adobe Fonts) apply to text already drawn.
        Fonts.observeChanges()
        // Whether this launch comes after an update, read before Sparkle writes its first-launch key (ReleaseNotes.swift).
        ReleaseNotes.captureLaunch()
        // Sparkle checks for new versions from launch (never in debug builds).
        _ = Updates.controller
        #if DEBUG
        DebugHooks.hideWindows()
        DebugHooks.writeRotatePointers()
        #endif
    }

    var body: some Scene {
        // File › New, Open (also .studio3), Open Recent, Save, Duplicate, Revert… come from the system.
        DocumentGroup(newDocument: { Document() }) { file in
            MainWindow(doc: file.document)
                .environment(machine)
        }
        .defaultSize(width: 1400, height: 900)
        .windowToolbarStyle(.unified)
        .commands {
            EditorCommands(machine: machine)
            UpdatesCommand()
            HelpCommands()
        }

        // Start screen, as Illustrator's Home: at launch with no document and when the last one closes (Window menu too).
        Window("Welcome to Cutline", id: StartScreen.id) {
            StartView()
                .environment(machine)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(StartScreen.enabled ? .presented : .suppressed)

        // File › Open from Canva… (Canva/CanvaWindow.swift): one window, opened from the menu only.
        Window("Open from Canva", id: CanvaWindow.id) {
            CanvaWindow()
        }
        .defaultSize(width: 980, height: 700)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()

        // Cutline › Settings… (⌘,). It can grow (owner's request, 23/11/2026); never smaller than the open tab.
        Settings {
            SettingsView()
        }
        .defaultSize(width: 640, height: 460)
        .windowResizability(.contentMinSize)

        // Help › Report a Bug… (one window each; no items in the File menu). Request a Feature… opens the roadmap.
        WindowGroup(for: ReportRequest.self) { $request in
            ReportWindow(request: request ?? ReportRequest())
                .environment(machine)
        }
        .defaultSize(width: 600, height: 760)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .commandsRemoved()
    }
}
