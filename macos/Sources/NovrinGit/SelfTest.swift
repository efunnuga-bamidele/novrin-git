#if DEBUG
import AppKit
import GitCore
import NovrinKit
import SwiftUI

/// `NOVRIN_SELFTEST=<empty folder>` drives the real window through its own buttons, menus and keys with invented repositories, and quits. Exit code 0 when everything was right. `NOVRIN_PARTS=changes,history,...` runs only some parts; each part starts with a repository of its own.
/// The windows are transparent, and nothing outside the folder is read or touched.
@MainActor enum SelfTest {
    nonisolated static let folder = ProcessInfo.processInfo.environment["NOVRIN_SELFTEST"].flatMap { $0.isEmpty ? nil : Repo.real($0) }
    private static var bad = 0, checks = 0, started = Date.now, mayEnd = false, m: GitModel!, w: NSWindow!

    static func runIfAsked(_ app: AppDelegate) -> Bool {
        guard folder != nil else { return false }
        started = .now
        // Its window is invisible, and macOS would put the app to sleep between two checks
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Self-test")
        // Not on the main thread: it also ends an app that hangs
        DispatchQueue.global().asyncAfter(deadline: .now() + 240 * patience) { print("BAD  done within 240 s"); fflush(stdout); _exit(1) }
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { n in
                let w = n.object as? NSWindow
                MainActor.assumeIsolated { if let w, w.alphaValue > 0 { w.alphaValue = 0; w.ignoresMouseEvents = true } }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in MainActor.assumeIsolated { say("the app quits when asked", mayEnd); sum() } }
        (m, w) = (app.model, app.window)
        Task { await run(); say("the app ends by itself", false); sum() }
        return true
    }
    private static func sum() -> Never {
        print(bad == 0 ? "ok   all \(checks) checks" : "BAD  \(bad) of \(checks) wrong", String(format: "in %.1f s", Date.now.timeIntervalSince(started)))
        fflush(stdout)
        exit(bad == 0 ? 0 : 1)
    }
    private static func say(_ what: String, _ ok: Bool) {
        checks += 1
        if !ok { bad += 1 }
        print(ok ? "ok  " : "BAD ", what, String(format: "(%.1f)", Date.now.timeIntervalSince(started)), ok ? "" : "— \(m.section.rawValue), messages \(m.messages.map { $0.text + " " + $0.details }), running \(m.running?.title ?? "no"), trouble \(m.trouble?.text ?? "no"), sheet \(w.attachedSheet.map { strings(in: $0).joined(separator: "|") } ?? "none")")
        fflush(stdout)
    }
    private static var awake: (any NSObjectProtocol)?
    /// `NOVRIN_PATIENCE=4`: every limit is four times as long, for a Mac that is busy with other work. What is checked stays the same.
    private static let patience = max(1, ProcessInfo.processInfo.environment["NOVRIN_PATIENCE"].flatMap(Double.init) ?? 1)
    @discardableResult private static func wait(_ s: Double = 10, _ check: () -> Bool) async -> Bool {
        // After a first failure the rest is only told, not waited for
        let end = Date.now + (bad > 0 ? min(s, 0.8) : s) * patience
        while Date.now < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return check()
    }
    private static func expect(_ what: String, _ check: () -> Bool) async { say(what, await wait(15, check)) }

    // MARK: The window, as VoiceOver reads it

    private static func children(_ e: AnyObject) -> [AnyObject] { (e.accessibilityChildren?() ?? []).map { $0 as AnyObject } }
    private static func strings(_ e: AnyObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { n in
            let s = NSSelectorFromString(n)
            return e.responds(to: s) ? e.perform(s)?.takeUnretainedValue() as? String : nil
        }
    }
    private static func all(_ e: AnyObject) -> [AnyObject] { [e] + children(e).flatMap(all) }
    private static func strings(in w: NSWindow) -> [String] { w.contentView.map { all($0).flatMap(strings) } ?? [] }
    private static var top: NSWindow { w.attachedSheet ?? w }
    private static func shows(_ s: String) -> Bool { strings(in: top).contains { $0.contains(s) } }
    private static func control(_ name: String) -> AnyObject? {
        top.contentView.flatMap { all($0).first { let r = $0.accessibilityRole?() ?? nil; return (r == .button || r == .checkBox || r == .radioButton) && strings($0).contains(name) } }
    }
    private static func press(_ name: String) async {
        guard await wait(8, { control(name)?.isAccessibilityEnabled?() == true }) else { return say("there is “\(name)” to press", false) }
        // From the run loop, as a click comes
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { _ = control(name)?.accessibilityPerformPress?() } }
        try? await Task.sleep(for: .milliseconds(120))
    }
    private static func isOn(_ name: String) -> Bool { control(name)?.isAccessibilityEnabled?() == true }
    private static func views<T: NSView>(_ v: NSView?, _ type: T.Type) -> [T] { v.map { [($0 as? T)].compactMap(\.self) + $0.subviews.flatMap { views($0, type) } } ?? [] }
    /// The sheet with this title answers with this button.
    private static func answer(_ title: String, _ button: String, seeing: String...) async {
        guard await wait(12, { w.attachedSheet != nil && shows(title) }) else { return say("a question “\(title)”", false) }
        for s in seeing { await expect("“\(title)” tells: \(s)") { shows(s) } }
        await press(button)
        await wait(5) { w.attachedSheet == nil }
    }

    // MARK: Lists, keys and menus

    private static func list(_ name: String) -> ListView.List? { views(w.contentView, ListView.List.self).first { $0.accessibilityLabel() == name } }
    private static func rows(_ name: String) -> [String] {
        guard let t = list(name), let h = t.delegate as? ListView.Helper else { return [] }
        return (0..<h.view.count).map(h.view.label)
    }
    private static func row(_ name: String, _ text: String) async -> Int? {
        await wait(8) { rows(name).contains { $0.contains(text) } }
        let n = rows(name).firstIndex { $0.contains(text) }
        if n == nil { say("the list “\(name)” has “\(text)”", false) }
        return n
    }
    /// Chooses rows as a click does.
    private static func pick(_ name: String, _ texts: String...) async {
        var s = IndexSet()
        for t in texts { if let n = await row(name, t) { s.insert(n) } }
        list(name)?.selectRowIndexes(s, byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(60))
    }
    /// What VoiceOver offers for a row; the same as a click on its sign.
    private static func rowAction(_ name: String, _ text: String, _ action: String) async {
        guard let n = await row(name, text), let t = list(name) else { return }
        t.scrollRowToVisible(n)
        guard let c = t.view(atColumn: 0, row: n, makeIfNecessary: true) as? ListView.Cell, let a = c.accessibilityCustomActions()?.first(where: { $0.name == action }) else { return say("the row “\(text)” has “\(action)”", false) }
        _ = a.handler?()
        try? await Task.sleep(for: .milliseconds(60))
    }
    private static func rowMenu(_ name: String, _ item: String) async {
        guard let u = list(name)?.menu else { return say("“\(name)” has a menu", false) }
        u.delegate?.menuNeedsUpdate?(u)
        guard let n = u.items.firstIndex(where: { $0.title.hasPrefix(item) }) else { return say("the menu of “\(name)” has “\(item)”: \(u.items.map(\.title))", false) }
        u.performActionForItem(at: n)
        try? await Task.sleep(for: .milliseconds(120))
    }
    /// A menu of the window, by its name for VoiceOver.
    private static func choose(_ item: String, of name: String) async {
        var got: NSMenu?
        MenuButton.asked = { got = $0 }
        await press(name)
        await wait(3) { got != nil }
        MenuButton.asked = { _ in say("no menu opens unasked", false) }
        guard let u = got, let n = u.items.firstIndex(where: { $0.title.hasPrefix(item) }) else { return say("the menu “\(name)” has “\(item)”: \(got?.items.map(\.title) ?? [])", false) }
        say("“\(item)” can be chosen in “\(name)”", u.items[n].isEnabled)
        u.performActionForItem(at: n)
        try? await Task.sleep(for: .milliseconds(120))
    }
    private static func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        // Built as the keyboard's own; it is not sent to the system
        let c = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        c.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        return NSEvent(cgEvent: c)!
    }
    private static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) async {
        if NSApp.mainMenu?.performKeyEquivalent(with: event(code, flags)) != true { say("the menu has the key \(code)", false) }
        try? await Task.sleep(for: .milliseconds(100))
    }
    /// The name stands at an element for VoiceOver; the control is what lies in the same place.
    private static func lies(_ v: NSView, _ name: String) -> Bool {
        let f = v.window!.convertToScreen(v.convert(v.bounds, to: nil))
        return all(top.contentView!).contains { e in strings(e).contains(name) && (e.accessibilityFrame?()).map { $0.intersects(f) && $0.height < f.height * 3 && $0.width < f.width * 3 } == true }
    }
    private static func type(_ text: String, into label: String) async {
        func field() -> NSTextField? { views(top.contentView, NSTextField.self).first { $0.isEditable && lies($0, label) } }
        func area() -> NSTextView? { views(top.contentView, NSTextView.self).first { $0.isEditable && !$0.isFieldEditor } }
        guard await wait(5, { field() != nil || area() != nil }) else { return say("there is a field “\(label)”", false) }
        var e: NSTextView?
        if let f = field() { top.makeFirstResponder(f); e = f.currentEditor() as? NSTextView } else if let a = area() { top.makeFirstResponder(a); e = a }
        e?.selectAll(nil)
        if text.isEmpty { e?.delete(nil) } else { e?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        try? await Task.sleep(for: .milliseconds(150))
    }

    // MARK: Repositories

    private static var here = ""
    /// A copy of an invented repository, opened by the row of the list.
    private static func fresh(_ from: String, _ name: String) async {
        here = name
        try! FileManager.default.copyItem(atPath: Demo.root + "/" + from, toPath: Demo.root + "/" + name)
        if from == "Garden" {
            let s = Demo.base! + "/server/\(name).git"
            try! FileManager.default.copyItem(atPath: Demo.base! + "/server/garden.git", toPath: s)
            git("remote", "set-url", "origin", s)
        }
        let k = m.reads
        m.add([Demo.root + "/" + name])
        await expect("“\(name)” opens") { m.reads > k && m.seen?.repo.name == name && !m.isReading && m.section == .changes }
    }
    @discardableResult private static func git(_ a: String..., fails: Bool = false) -> String { Demo.git(list: a, in: Demo.root + "/" + here, fails: fails) }
    private static func server(_ a: String...) -> String { Demo.git(list: a, in: Demo.base! + "/server/\(here).git") }
    private static func file(_ p: String) -> String? { Demo.read(here + "/" + p) }
    private static func idle() async { await wait(15) { !m.isWorking && !m.isReading } }

    private static func run() async {
        say("nothing real is touched", Demo.root.hasPrefix(folder!) && m.git?.env["HOME"]?.hasPrefix(folder!) == true && m.git?.env["SSH_AUTH_SOCK"] == nil && m.memory.known.isEmpty)
        w.setFrameAutosaveName("")
        // SwiftUI fills its tree for VoiceOver only when asked; this is for this app alone
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.setContentSize(NSSize(width: 1_240, height: 800))
        w.makeKeyAndOrderFront(nil)
        // A transparent window counts as hidden, and a hidden one waits with reading
        m.isVisible = true
        Demo.make()
        m.start()
        let parts: [(String, () async -> Void)] = [("start", start), ("changes", changes), ("commit", commit), ("trust", trust), ("history", history), ("branches", branches), ("conflict", conflict), ("server", servers), ("rebase", rebase), ("settings", settings), ("rest", rest)]
        let want = ProcessInfo.processInfo.environment["NOVRIN_PARTS"]?.split(separator: ",").map(String.init)
        for (n, go) in parts where want?.contains(n) != false {
            print("--   \(n)")
            m.isVisible = true
            await go()
            await idle()
            if m.sheet != nil { say("no question is left after \(n)", false); m.sheet = nil }
            m.dismissAll()
        }
        mayEnd = true
        NSApp.terminate(nil)
        try? await Task.sleep(for: .seconds(5))
    }

    private static func start() async {
        await expect("the first page explains the app") { shows("Keeps every version of your files") && control("Add a Folder…") != nil }
        for n in ["Garden", "Recipes", "Empty"] { m.add([Demo.root + "/" + n]); await wait { m.seen?.repo.name == n } }
        await key(18)
        await expect("the list shows each repository and its state") { m.section == .repositories && shows("Open Garden, main, 4 files with unsaved work, 1 to send") && shows("Open Empty, main, no unsaved work") }
        let plain = Demo.root + "/No repository"
        try! FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
        m.add([plain])
        await wait { m.sheet != nil || !m.messages.isEmpty }
        say("a folder without git is not made one unasked", !FileManager.default.fileExists(atPath: plain + "/.git"))
        if m.sheet != nil { await press("Cancel"); await wait { w.attachedSheet == nil } }
        m.dismissAll()
        await press("Take Empty off the list")
        await answer("Take “Empty” off the list?", "Take It Off")
        await expect("it is off the list and still on the disk") { !m.memory.known.contains { $0.path.hasSuffix("/Empty") } && FileManager.default.fileExists(atPath: Demo.root + "/Empty/.git") }
        await press("Open Garden, main, 4 files with unsaved work, 1 to send")
        await expect("a click opens one") { m.section == .changes && m.seen?.repo.name == "Garden" }
    }

    private static func changes() async {
        await fresh("Garden", "Changes")
        let guide = file("Guide.md")!
        await pick("Changed files", "Guide.md")
        await expect("the lines are shown") { rows("Lines").contains { $0 == "removed, line 7: The garden is open from nine to six." } }
        await rowAction("Lines", "new, line 7", "Put the block in")
        await expect("one block goes in, the rest stays out") { git("diff", "--cached", "--numstat", "--", "Guide.md").hasPrefix("1\t1\t") && git("diff", "--numstat", "--", "Guide.md").hasPrefix("2\t2\t") }
        await idle()
        await wait { !rows("Lines").contains { $0.hasPrefix("removed, line 7") } }
        await rowAction("Lines", "removed, line 13", "Put this line in")
        await expect("one line goes in") { git("diff", "--cached", "--numstat", "--", "Guide.md").hasPrefix("1\t2\t") }
        say("the file itself is as it was", file("Guide.md") == guide)
        await idle()
        await press("Side by side")
        await expect("two columns show the same") { m.changes.diff.isInOne == false && rows("Lines").contains { $0.contains("removed, line 18") || $0.contains("beside the pond") } }
        await press("In one column")
        await pick("Changed files", "Songs.md")
        await rowAction("Changed files", "Songs.md", "Put in")
        await expect("a new file goes in") { git("status", "--porcelain", "--", "Songs.md") == "A  Songs.md" }
        await rowAction("Changed files", "Songs.md, new, In", "Take out")
        await expect("and out") { git("status", "--porcelain", "--", "Songs.md") == "?? Songs.md" }
        await idle()
        await pick("Changed files", "Songs.md")
        await press("Throw Away…")
        await answer("Songs.md", "Cancel")
        say("Cancel throws nothing away", file("Songs.md") != nil)
        await press("Throw Away…")
        await answer("Songs.md", "Throw Away")
        await expect("a new file is thrown away") { file("Songs.md") == nil }
        await idle()
        await wait { rows("Changed files").contains { $0.contains("Guide.md, changed, Not in it") } }
        await pick("Changed files", "Guide.md, changed, Not in it", "Children.md")
        await press("Throw Away…")
        await answer("2 files", "Throw Away")
        await expect("two files go back to what the next commit holds") { file("Children.md") != nil && file("Guide.md")?.contains("beside the pond") == false && file("Guide.md")?.contains("nine to seven") == true }
        await idle()
        await key(23)
        await expect("Way Back has both") { m.section == .wayBack && m.seen?.points.count { $0.title.hasPrefix("Threw away") } == 2 }
        await press("Bring back: \(m.seen?.points.first?.title ?? "")")
        await answer("Bring this back?", "Bring It Back")
        await expect("the files are as they were") { file("Guide.md") == guide && file("Children.md") == nil }
        await idle()
        await press("Bring back: \(m.seen?.points.first { $0.title.contains("Songs") }?.title ?? "")")
        await answer("Bring this back?", "Bring It Back")
        await expect("the new file is back") { file("Songs.md")?.contains("harbour") == true }
        await idle()
        // Something changed from outside is noticed by itself
        await key(19)
        Demo.write(here + "/Later.txt", "new\n")
        await expect("a change from outside appears by itself") { rows("Changed files").contains { $0.hasPrefix("Later.txt") } }
        // An old picture of the file is not used
        await pick("Changed files", "Guide.md, changed, Not in it")
        m.isVisible = false
        // A reading that was already on its way would show the new file, and rightly so
        try? await Task.sleep(for: .milliseconds(2500))
        await idle()
        await wait { !m.changes.diff.isLoading && rows("Lines").contains { $0.contains("The summer party") } }
        Demo.write(here + "/Guide.md", "all new\n")
        try? await Task.sleep(for: .milliseconds(200))
        let index = git("ls-files", "-s", "--", "Guide.md")
        await rowAction("Lines", "The summer party", "Put this line in")
        await expect("lines of a file that has changed meanwhile are not put in") { !m.isWorking && m.messages.contains(where: \.isBad) }
        say("the next commit is as it was", git("ls-files", "-s", "--", "Guide.md") == index)
        m.isVisible = true
    }

    private static func commit() async {
        await fresh("Garden", "Commit")
        let old = git("rev-parse", "HEAD")
        await type("Fresh colours\n\nFor the links.", into: "Message of the commit")
        await press("Commit")
        await expect("a commit is made with only what was chosen") { git("log", "-1", "--format=%B", "--name-only") .hasPrefix("Fresh colours\n\nFor the links.") && git("diff", "--name-only", "HEAD~1", "HEAD") == "site/style.css" && git("rev-parse", "HEAD~1") == old }
        await expect("the message field is empty again") { (m.drafts[m.path ?? ""] ?? "").isEmpty && !m.isReading }
        await idle()
        say("nothing to commit, no button", !isOn("Commit"))
        await press("Correct the last commit")
        await expect("the old message comes back for correcting") { m.drafts[m.path ?? ""]?.hasPrefix("Fresh colours") == true }
        await type("Fresher colours", into: "Message of the commit")
        await press("Correct")
        await expect("the last commit is corrected") { git("log", "-1", "--format=%s") == "Fresher colours" && git("rev-parse", "HEAD~1") == old }
        await idle()
        say("Way Back has the old one", m.seen?.points.count == 1)
        git("push", "-q", "origin", "main")
        await key(15)
        await wait { m.state?.ahead == 0 }
        await press("Correct the last commit")
        await wait { m.path.map { m.drafts[$0] == "Fresher colours" } == true && !m.isWorking }
        await type("Freshest colours", into: "Message of the commit")
        await press("Correct")
        await expect("a warning when it was already sent") { w.attachedSheet != nil && shows("already") }
        await press("Cancel")
        await wait { w.attachedSheet == nil }
        say("a sent commit is not changed without a yes", git("log", "-1", "--format=%s") == "Fresher colours")
        m.amends = false
    }

    private static func trust() async {
        await fresh("Letters", "Trust")
        let ran = Demo.root + "/Trust/.git/hooks/ran"
        await pick("Changed files", "To Ben.txt")
        await wait { rows("Lines").count == 2 }
        await key(20); await idle(); await key(21); await idle(); await key(19)
        say("looking runs nothing", !FileManager.default.fileExists(atPath: ran))
        await rowAction("Changed files", "To Ben.txt", "Put in")
        await answer("Do you trust this folder?", "Cancel", seeing: "pre-commit")
        say("without trust nothing happens", git("status", "--porcelain").hasPrefix("??") && !FileManager.default.fileExists(atPath: ran))
        await rowAction("Changed files", "To Ben.txt", "Put in")
        await answer("Do you trust this folder?", "Trust This Folder")
        await expect("with trust it goes in") { git("status", "--porcelain") == "A  \"To Ben.txt\"" }
        await idle()
        await type("Another letter", into: "Message of the commit")
        await press("Commit")
        await expect("and the hook runs as git would run it") { git("log", "-1", "--format=%s") == "Another letter" && FileManager.default.fileExists(atPath: ran) }
        await idle()
        Demo.write("Trust/.git/hooks/pre-commit", "#!/bin/sh\nexit 0\n")
        Demo.write("Trust/To Cem.txt", "Dear Cem\n")
        await rowAction("Changed files", "To Cem.txt", "Put in")
        await answer("have changed", "Cancel")
        say("a changed program needs a new yes", git("status", "--porcelain").hasPrefix("??"))
        await key(43)
        await press("Take the Trust Back")
        await expect("trust can be taken back") { m.memory.known.first { $0.path == m.path }?.trusted == nil }
    }

    private static func history() async {
        await fresh("Garden", "History")
        await key(3)
        await expect("the history is there, with its branches") { m.section == .history && rows("Commits").count == 21 && rows("Commits").first?.contains("branch main") == true }
        await pick("Commits", "A better colour for links")
        await expect("a commit shows its files") { rows("Files of the commit") == ["site/style.css, changed"] && rows("Lines").contains { $0.contains("max-width: 37em") } }
        await type("page", into: "Words in the message")
        await expect("search by words") { rows("Commits").count == 4 }
        await type("ben", into: "Person")
        await expect("and person") { rows("Commits").count == 4 && !m.history.isLoading && rows("Commits").allSatisfy { $0.contains("Ben Holt") } }
        await press("Show All")
        await expect("all are back") { rows("Commits").count == 21 }
        await type("plants", into: "File or folder")
        await expect("search by file") { !m.history.isLoading && (2...3).contains(rows("Commits").count) }
        await press("Show All")
        await expect("all are back again") { rows("Commits").count == 21 }
        await pick("Commits", "Larger headings", "Begin a list of plants")
        await expect("two chosen ones are compared") { shows("From “Begin a list of plants” to “Larger headings”") && rows("Files of the commit").contains { $0.contains("site/index.html") } }
        await press("Done")
        await pick("Commits", "Write something about visitors")
        await wait { rows("Files of the commit") == ["Guide.md, changed"] }
        await press("History of the File")
        await expect("the history of one file") { rows("Commits").count == 4 && shows("History of “Guide.md”") }
        await press("Who Wrote Which Line")
        await expect("who wrote which line") { rows("Lines and who wrote them").contains { $0.contains("old apple tree") && $0.contains("Cem Aras") } }
        await press("Back to the History")
        await press("Show All")
        await pick("Commits", "Larger headings")
        await rowMenu("Commits", "Compare with My Files")
        await expect("a commit against the files as they are") { shows("to your files as they are now") && rows("Files of the commit").contains { $0.contains("Guide.md") } }
        await press("Done")
        await pick("Commits", "Say when the party starts")
        let old = git("rev-parse", "HEAD")
        await rowMenu("Commits", "Undo by a New Commit…")
        await answer("Undo this commit by a new one?", "Undo It")
        await wait(4) { git("rev-parse", "HEAD") != old || !m.messages.isEmpty }
        say("undoing beside unsaved work of other files makes a new commit, or says why not", git("rev-parse", "HEAD~1") == old || m.messages.contains(where: \.isBad))
        say("unsaved work is untouched", file("Songs.md") != nil && file("Guide.md")?.contains("beside the pond") == true)
    }

    private static func branches() async {
        await fresh("Garden", "Branches")
        await key(21)
        await press("New Branch…")
        await type("bad name", into: "Name")
        say("a name git does not take cannot be used", !isOn("Make the Branch"))
        await type("winter", into: "Name")
        await press("Make the Branch")
        await expect("a branch is made and switched to, unsaved work comes along") { git("branch", "--show-current") == "winter" && file("Songs.md") != nil }
        await idle()
        await press("Put Work Aside…")
        await type("For later", into: "A few words about it")
        await press("Put Aside")
        await expect("work is put aside, new files too") { git("status", "--porcelain").isEmpty && file("Songs.md") == nil }
        await idle()
        await press("Switch to bees")
        await expect("switching") { git("branch", "--show-current") == "bees" && file("Bees.md") != nil }
        await idle()
        await press("Bring back On winter: For later")
        await expect("work comes back on another branch") { file("Songs.md") != nil && git("stash", "list").components(separatedBy: "\n").count == 1 }
        await idle()
        await choose("Rename…", of: "More for winter")
        await answer("Rename “winter”", "Cancel")
        await choose("Rename…", of: "More for winter")
        await type("spring", into: "New name")
        await press("Rename")
        await expect("renaming") { git("branch", "--list", "spring", "--format=%(refname:short)") == "spring" }
        await idle()
        let tip = git("rev-parse", "opening-hours")
        await choose("Delete…", of: "More for opening-hours")
        await answer("Delete the branch “opening-hours”?", "Delete")
        await expect("deleting") { git("branch", "--list", "opening-hours").isEmpty }
        await idle()
        await key(23)
        await press("Bring back: \(m.seen?.points.first?.title ?? "")")
        await answer("Bring this back?", "Bring It Back")
        await expect("a deleted branch comes back") { git("rev-parse", "opening-hours") == tip }
        await idle()
        await key(20)
        await pick("Commits", "Less space at the top")
        await rowMenu("Commits", "New Tag Here…")
        await type("v1.0.5", into: "Name")
        await press("Make the Tag")
        await expect("a tag") { git("log", "-1", "--format=%s", "v1.0.5") == "Less space at the top" }
    }

    private static func conflict() async {
        await fresh("Recipes", "Conflict")
        let old = git("rev-parse", "HEAD")
        await key(21)
        await choose("Merge into Mine…", of: "More for less-salt")
        await answer("Merge “less-salt” into “main”?", "Merge", seeing: "Cook without salt")
        await expect("two files are in conflict") { m.state?.clashes.count == 2 }
        await idle()
        await key(19)
        await press("Break Off…")
        await answer("Break it off?", "Break Off")
        await expect("breaking off leaves all as before") { git("rev-parse", "HEAD") == old && git("status", "--porcelain").isEmpty && m.state?.operation == nil && (m.drafts[m.path!] ?? "").isEmpty }
        await idle()
        await key(21)
        await choose("Merge into Mine…", of: "More for less-salt")
        await answer("Merge “less-salt” into “main”?", "Merge")
        await wait { m.state?.clashes.count == 2 }
        await idle()
        await key(19)
        say("a merge with conflicts cannot be finished", !isOn("Commit"))
        await pick("Changed files", "Soup.txt")
        await expect("the blocks and both sides are shown") { shows("Place 1") && shows("Herbs, no salt") && shows("Salt and pepper") }
        say("not solved while a place is undecided", !isOn("Save as Solved"))
        await press("Both, place 1")
        await press("Other Side, place 2")
        await press("Save as Solved")
        await expect("the file holds the chosen parts and no mark") { file("Soup.txt") == "Tomato soup\n\n1 kg tomatoes\n2 onions\nSalt and pepper\nHerbs, no salt\n\nCook for 25 minutes.\nServe it hot.\n" && git("ls-files", "-u", "--", "Soup.txt").isEmpty }
        await idle()
        await pick("Changed files", "Cake.txt")
        await press("Keep the File")
        await expect("the deleted file is kept") { file("Cake.txt")?.contains("5 apples") == true && git("ls-files", "-u").isEmpty }
        await idle()
        await expect("git's own words for the merge are ready") { m.drafts[m.path!] == "Merge branch 'less-salt'" }
        await press("Commit")
        await expect("the merge is finished") { git("rev-parse", "HEAD^1") == old && git("log", "-1", "--format=%s", "HEAD^2") == "Cook without salt" && git("status", "--porcelain").isEmpty }
    }

    private static func servers() async {
        await fresh("Garden", "Server")
        let mine = git("rev-parse", "HEAD"), theirs = server("rev-parse", "main")
        await press("Send…")
        await answer("Send “main” to “origin”?", "Cancel", seeing: "Say when the party starts", "1 commit to send")
        say("Cancel sends nothing", server("rev-parse", "main") == theirs)
        await press("Send…")
        await answer("Send “main” to “origin”?", "Send Now")
        await expect("one branch is sent, and only that") { server("rev-parse", "main") == mine && server("for-each-ref", "--format=%(refname)").components(separatedBy: "\n").count == 5 }
        await idle()
        // Somebody else sends a commit
        let other = Demo.root + "/Other"
        try? FileManager.default.removeItem(atPath: other)
        Demo.git("clone", "-q", Demo.base! + "/server/Server.git", other, in: Demo.root)
        Demo.write("Other/News.md", "News\n")
        Demo.git("add", "-A", in: other); Demo.git("commit", "-qm", "Some news", in: other); Demo.git("push", "-q", in: other)
        say("nothing is got unasked", m.state?.behind == 0)
        await press("Get")
        await expect("getting shows what is new and changes no file") { m.state?.behind == 1 && file("News.md") == nil }
        await idle()
        await press("Get and Take In")
        await expect("taking in") { file("News.md") != nil && m.state?.behind == 0 && file("Songs.md") != nil }
        await idle()
        // Both sides have something new, and the last sent commit was changed here
        git("commit", "-q", "--amend", "-m", "Some better news")
        await key(15)
        await wait { m.state?.ahead == 1 && m.state?.behind == 1 }
        let before = server("rev-parse", "main")
        await press("Send…")
        await expect("sending over another state warns") { w.attachedSheet != nil && shows("Some news") }
        await press("Cancel")
        await wait { w.attachedSheet == nil }
        say("and sends nothing by itself", server("rev-parse", "main") == before)
        await press("Send…")
        await wait { w.attachedSheet != nil }
        await press("Replace what is on the server instead")
        // Somebody is faster: with lease, nothing of theirs is lost
        Demo.write("Other/More.md", "More\n")
        Demo.git("add", "-A", in: other); Demo.git("commit", "-qm", "More news", in: other); Demo.git("push", "-q", in: other)
        let latest = server("rev-parse", "main")
        await press("Replace on the Server")
        await expect("replacing is refused when the server has something newer") { !m.isWorking && m.messages.contains(where: \.isBad) }
        say("the work of the others is still there", server("rev-parse", "main") == latest)
        // A server that is not there
        git("remote", "set-url", "origin", Demo.base! + "/server/gone.git")
        await idle()
        m.dismissAll()
        await key(15); await idle()
        await press("Get")
        await expect("a missing server is said") { m.messages.contains(where: \.isBad) }
        // Clone, through its sheet
        await key(18)
        await press("Get One from a Server…")
        await wait { w.attachedSheet != nil }
        await type(Demo.base! + "/server/garden.git", into: "Address")
        say("without a folder it cannot start", !isOn("Get It"))
        await press("Cancel")
        m.sheet = nil
        m.clone(Demo.base! + "/server/garden.git", Demo.root + "/Clone")
        await expect("a clone arrives and opens") { m.seen?.repo.name == "Clone" && FileManager.default.fileExists(atPath: Demo.root + "/Clone/Guide.md") }
    }

    private static func rebase() async {
        await fresh("Garden", "Rebase")
        git("stash", "drop", "-q"); git("reset", "-q", "--hard"); git("clean", "-qfd"); git("switch", "-q", "opening-hours")
        await key(15)
        await wait { m.state?.branch == "opening-hours" }
        let old = git("rev-parse", "HEAD")
        await key(21)
        await choose("Move Mine on Top…", of: "More for main")
        await answer("Move your commits on top of “main”?", "Move Them Anyway", seeing: "Open longer in summer")
        await expect("a simple rebase") { git("rev-parse", "HEAD~1") == git("rev-parse", "main") && git("log", "-1", "--format=%s") == "Open longer in summer" }
        await idle()
        await key(23)
        await press("Bring back: \(m.seen?.points.first?.title ?? "")")
        await answer("Bring this back?", "Bring It Back")
        await expect("and back") { git("rev-parse", "HEAD") == old && git("branch", "--show-current") == "opening-hours" }
        await idle()
        await key(21)
        await press("Switch to bees")
        await wait { m.state?.branch == "bees" }
        await idle()
        await key(20)
        await pick("Commits", "Add the summer party")
        await rowMenu("Commits", "Take Over This Commit…")
        await answer("Take over this commit?", "Take It Over")
        await expect("taking over one commit") { git("log", "-1", "--format=%s") == "Add the summer party" && git("branch", "--show-current") == "bees" && file("Party.md") != nil }
        await idle()
        await press("Repositories")
        await expect("the buttons at the side work") { m.section == .repositories }
    }

    /// Nothing to do, nothing done: reading a repository must not make the app read it again.
    private static func rest() async {
        await fresh("Garden", "Rest")
        for (n, k) in [("Changes", UInt16(19)), ("History", 20)] {
            await key(k)
            try? await Task.sleep(for: .seconds(2.5))
            func used() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
            let r = m.reads, a = used(), t = Date.now
            try? await Task.sleep(for: .seconds(6))
            let part = (used() - a) / Date.now.timeIntervalSince(t) * 100
            print("     " + n, String(format: "at rest: %.2f %% of one core,", part), m.reads - r, "reads")
            say("\(n) at rest does nothing", m.reads == r && part < 2)
        }
    }
    private static func settings() async {
        await fresh("Recipes", "Settings")
        await key(43)
        await expect("settings show the git in use and the name") { shows("Version 2") && shows("Ada Berg") }
        await press("Show Git's own words and commands")
        await expect("git's words can be switched off") { !m.memory.showsGit }
        await key(19)
        await expect("then the names stand alone") { isOn("Commit") == false && control("Get") != nil }
        await key(43)
        await press("Show Git's own words and commands")
        await press("Change…")
        await type("Berta Berg", into: "Name")
        await type("berta@example.invalid", into: "Email address")
        await press("Save the Name")
        await expect("the name is stored where the sheet says") { git("config", "user.name") == "Berta Berg" }
        let kept = GitMemory.read(Demo.folder!)
        say("the list is stored", kept?.known.contains { $0.path.hasSuffix("/Settings") } == true)
        let mask = (try? FileManager.default.attributesOfItem(atPath: Demo.base! + "/data")[.posixPermissions] as? Int) ?? 0
        say("nobody else can read the app's folder", mask & 0o077 == 0)
    }
}
/// What the app has stored.
@MainActor enum GitMemory { static func read(_ f: AppFolder) -> Memory? { guard case .value(let m)? = try? Memory.store(f).load() else { return nil }; return m } }
#endif
