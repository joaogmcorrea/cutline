// File › Open Recent and the start screen's recent files survive a new version of Cutline (07/12/2026).
// macOS keeps an app's recent documents tied to its code signature, and Cutline is signed ad hoc: the signature is the
// build's own hash, so every update (and every test copy of a debug build, which has the same bundle id) found the list
// empty and started it over. Cutline keeps its own copy of the list (UserDefaults `arquivosRecentes`) and puts the
// files back when the system's list comes back empty. File › Open Recent › Clear Menu clears the copy too.
import AppKit

enum RecentFiles {
    private static let key = "arquivosRecentes"
    nonisolated(unsafe) private static var observers: [NSObjectProtocol] = []

    /// Off in a hidden test copy: it shares the owner's preferences, and its files aren't the owner's (unless the test
    /// gives it its own store, CUTLINE_TEST_RECENT_STORE).
    private static var enabled: Bool {
        #if DEBUG
        return !DebugHooks.hidden || testStore != nil
        #else
        return true
        #endif
    }

    /// The copy: paths, most recent first.
    private static var stored: [String]? {
        get {
            #if DEBUG
            if let testStore { return NSArray(contentsOf: testStore) as? [String] }
            #endif
            return UserDefaults.standard.stringArray(forKey: key)
        }
        set {
            #if DEBUG
            if let testStore {
                if let newValue { (newValue as NSArray).write(to: testStore, atomically: true) } else { try? FileManager.default.removeItem(at: testStore) }
                return
            }
            #endif
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }

    /// At launch: puts the files back if needed and keeps the copy up to date from then on.
    @MainActor static func start() {
        guard enabled, observers.isEmpty else { return }
        restoreIfNeeded()
        let center = NotificationCenter.default
        // Another build may take the list while Cutline is open (a test copy): back when Cutline comes to the front.
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { restoreIfNeeded() }
        })
        for name in [NSApplication.didResignActiveNotification, NSApplication.willTerminateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { save() }
            })
        }
        // Clear Menu: the person emptied the list, so the copy empties too (an empty list otherwise means another build
        // took it).
        observers.append(center.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { note in
            guard let item = note.userInfo?["MenuItem"] as? NSMenuItem,
                  item.action == #selector(NSDocumentController.clearRecentDocuments(_:)) else { return }
            MainActor.assumeIsolated { stored = nil }
        })
        #if DEBUG
        runTestSteps()
        #endif
    }

    /// The system's list, when it has something, becomes the copy.
    @MainActor static func save() {
        guard enabled else { return }
        let urls = NSDocumentController.shared.recentDocumentURLs
        guard !urls.isEmpty else { return }
        stored = urls.map(\.path)
    }

    /// The start screen removed one file: the copy is what is left (also when nothing is).
    @MainActor static func set(_ urls: [URL]) {
        guard enabled else { return }
        stored = urls.map(\.path)
    }

    /// System's list empty and the copy not: the copy's files that still exist go back, in the same order.
    @MainActor static func restoreIfNeeded() {
        guard enabled else { return }
        let controller = NSDocumentController.shared
        guard controller.recentDocumentURLs.isEmpty else {
            save()
            return
        }
        let saved = (stored ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        for url in saved.reversed() { controller.noteNewRecentDocumentURL(url) }
    }

    #if DEBUG
    /// CUTLINE_TEST_RECENT_STORE=/x.plist: a hidden test keeps the copy in that file (never in the owner's preferences)
    /// and runs these steps, logging the system's list each time (NSLog "CUTLINE_TEST recent"): at 3 s saves the copy;
    /// at 4 s empties the system's list as another build leaves it, and puts the files back; at 5 s File › Open Recent ›
    /// Clear Menu through the menu; at 6 s tries to put them back (nothing must come back).
    private static var testStore: URL? {
        ProcessInfo.processInfo.environment["CUTLINE_TEST_RECENT_STORE"].map { URL(fileURLWithPath: $0) }
    }

    @MainActor private static func runTestSteps() {
        guard testStore != nil else { return }
        let controller = NSDocumentController.shared
        let log = { (step: String) in
            NSLog("CUTLINE_TEST recent %@: list=%@ copy=%@", step,
                  controller.recentDocumentURLs.map(\.lastPathComponent).joined(separator: ","),
                  (stored ?? []).map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ","))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { save(); log("saved") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            controller.clearRecentDocuments(nil)
            log("emptied")
            restoreIfNeeded()
            log("restored")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            let clear = NSApp.mainMenu.flatMap { menu in
                menu.items.compactMap(\.submenu).flatMap(\.items).compactMap(\.submenu)
                    .first { $0.items.contains { $0.action == #selector(NSDocumentController.clearRecentDocuments(_:)) } }
            }
            if let menu = clear, let index = menu.items.firstIndex(where: { $0.action == #selector(NSDocumentController.clearRecentDocuments(_:)) }) {
                menu.performActionForItem(at: index)
                log("clear menu")
            } else {
                log("no clear menu item")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            restoreIfNeeded()
            log("after clear")
        }
    }
    #endif
}
