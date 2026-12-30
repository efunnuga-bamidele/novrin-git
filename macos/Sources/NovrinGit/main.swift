import AppKit
import GitCore
import NovrinKit
import NovrinUI
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model: GitModel
    private var appearance: NSKeyValueObservation?
    private(set) lazy var window: NSWindow = {
        let w = AppWindow.make(title: "Novrin Git", content: RootView(model: model))
        // The Mac does not keep a picture of the window
        w.isRestorable = false
        w.delegate = self
        return w
    }()

    override init() {
        var folder = AppFolder(app: "Novrin Git"), env = Git.outside()
        #if DEBUG
        // A debug build never uses the real folder of the app, nor the user's own git settings
        if let own = Demo.folder { (folder, env) = (own, Demo.env) } else if let d = ProcessInfo.processInfo.environment["NOVRIN_DATA"], !d.isEmpty { folder = AppFolder(url: URL(fileURLWithPath: d + "/data", isDirectory: true)); env = Demo.home(d + "/home") } else { print("A debug build needs NOVRIN_DATA, NOVRIN_DEMO, NOVRIN_SNAPSHOT or NOVRIN_SELFTEST."); exit(2) }
        #endif
        model = GitModel(folder: folder, env: env)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = menu()
        #if DEBUG
        if let look = ProcessInfo.processInfo.environment["NOVRIN_LOOK"] { NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
        #endif
        appearance = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [model] app, _ in
            MainActor.assumeIsolated { model.isLight = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }
        }
        #if DEBUG
        if Snapshot.runIfAsked(self) || SelfTest.runIfAsked(self) { return }
        Demo.fill(model)
        #endif
        model.start()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func windowDidChangeOcclusionState(_ n: Notification) { model.isVisible = window.occlusionState.contains(.visible) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    /// Closing the window ends the app, so it asks what quitting asks.
    func windowShouldClose(_ sender: NSWindow) -> Bool { NSApp.terminate(nil); return false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.changes.hasOpenAnswers {
            let a = NSAlert()
            (a.messageText, a.informativeText) = ("You have answers to a conflict that are not saved yet.", "They are lost when you quit. The files stay as they are on the disk.")
            a.addButton(withTitle: "Stay"); a.addButton(withTitle: "Quit Anyway")
            if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        guard model.isWorking else { return .terminateNow }
        model.stopRunning()
        Task { while model.isWorking { try? await Task.sleep(for: .milliseconds(50)) }; NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        #if DEBUG
        Demo.cleanUp()
        #endif
    }

    private func menu() -> NSMenu {
        func holder(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let h = NSMenuItem(), m = NSMenu(title: title)
            items.forEach(m.addItem)
            h.submenu = m
            return h
        }
        let m = model
        func free(_ go: @escaping @MainActor () -> Void) -> @MainActor () -> Void { { [weak self] in if self?.window.attachedSheet == nil, !m.isWorking { go() } else { NSSound.beep() } } }
        let file = holder("File", [
            ActionItem("Add a Folder…", key: "o", run: free { m.pickFolder() }), ActionItem("Get One from a Server…", run: free { m.sheet = .clone }), .separator(),
            ActionItem("Read Again", key: "r", run: free { m.read(); m.readCards() }), ActionItem("Stop", key: ".") { m.stopRunning() },
        ])
        let repo = holder("Repository", [
            ActionItem("Commit", key: "\r", run: free { if m.section == .changes { m.changes.commit() } else { m.section = .changes } }), .separator(),
            ActionItem("Get", key: "g", [.command, .shift], run: free { m.get() }), ActionItem("Get and Take In", key: "l", [.command, .shift], run: free { m.getAndTakeIn() }), ActionItem("Send…", key: "p", [.command, .shift], run: free { m.askSend() }), .separator(),
            ActionItem("New Branch…", key: "b", [.command, .shift], run: free { m.askNewBranch() }), ActionItem("Put Work Aside…", run: free { m.askPutAside() }), .separator(),
            ActionItem("Search the History", key: "f", run: free { m.section = .history; m.history.endWritten(); DispatchQueue.main.async { m.wantsSearch += 1 } }),
        ])
        let view = holder("View", Section.allCases.enumerated().map { n, s in ActionItem(s.title, key: s == .settings ? "," : "\(n + 1)", run: free { m.section = s }) })
        return MainMenu.make(app: "Novrin Git", extra: [file, repo, view])
    }
}

IconExport.runIfAsked(emblem: .app, palette: .pink)
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
