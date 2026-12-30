import AppKit
import GitCore
import SwiftUI

/// What the menus and buttons of the pages start: the questions before, then the action.
extension GitModel {
    var state: State? { seen?.state }
    var branchNow: Branch? { state?.branch.flatMap { b in seen?.refs.here.first { $0.name == b } } }

    // MARK: Forms

    func nameForm(because: String = "") -> Form {
        Form(title: "Your name on commits", text: (because.isEmpty ? "" : because + " ") + "Git writes a name and an email address on every commit. Everybody who gets the commits can read both. They are written into Git's own settings.", lines: [.init(name: "Name", hint: "Ada Berg"), .init(name: "Email address", hint: "ada@example.org")], button: "Save the Name", command: { "git config user.name “\($0[0])”, user.email “\($0[1])”" }, tick: "For all repositories on this Mac, not only this one") { [weak self] t, all in
            self?.act("Saving the name") { w, _ in try w.setName(t[0].trimmingCharacters(in: .whitespaces), t[1].trimmingCharacters(in: .whitespaces), everywhere: all); return .done("Saved.") }
        }
    }
    private func checkName(_ all: [String]) -> String? { let n = all[0]; return n.isEmpty ? "" : n.contains(" ") ? "No spaces, please. Use “-” instead." : nil }
    func askNewBranch(at c: String? = nil, _ words: String = "") {
        guard let h = c ?? state?.head else { return say(Trouble("Make a first commit before you make a branch.")) }
        let now = state
        sheet = .form(Form(title: "New branch", text: "A branch is a line of work of its own. It starts \(words.isEmpty ? "where you are now" : "at “\(words)”").", lines: [.init(name: "Name", hint: "new-garden")], button: "Make the Branch", command: { "git switch -c \($0[0])" }, tick: "Switch to it right away", isTicked: true, check: { [weak self] in self?.checkName($0) }) { [weak self] t, goes in
            let n = t[0]
            self?.act("Making a branch", on: now) { w, s in
                if !goes { return try w.newBranch(n, at: h) }
                if let no = try w.repo.isNameFree(n, tag: false) { throw Trouble(no) }
                return try w.go(.new(n, at: h), s)
            }
        })
    }
    func askNewTag(at c: String, _ words: String) {
        sheet = .form(Form(title: "New tag", text: "A tag is a name that stays at one commit, for example for a version. This one goes to “\(words)”.", lines: [.init(name: "Name", hint: "v1.0"), .init(name: "Message (if you like)", isLong: true)], button: "Make the Tag", command: { "git tag \($0[1].isEmpty ? "" : "-a ")\($0[0])" }, check: { [weak self] in self?.checkName($0) }) { [weak self] t, _ in self?.act("Making a tag") { w, _ in try w.newTag(t[0], at: c, message: t[1]) } })
    }
    func askRename(_ b: Branch) {
        sheet = .form(Form(title: "Rename “\(b.name.text)”", text: "Only the name here changes. A branch on a server keeps its name.", lines: [.init(name: "New name", text: b.name.text)], button: "Rename", command: { "git branch -m \(b.name.text) \($0[0])" }, check: { [weak self] in $0[0] == b.name.text ? "" : self?.checkName($0) }) { [weak self] t, _ in self?.act("Renaming") { w, _ in try w.rename(b, t[0]) } })
    }
    func askPutAside() {
        guard state?.entries.isEmpty == false else { return say("There is nothing to put aside.") }
        sheet = .form(Form(title: "Put your work aside", text: "All unsaved work, new files too, is stored and taken out of the folder. The folder is then as in the last commit. You bring it back on the Branches page.", lines: [.init(name: "A few words about it", hint: "Half a new page")], button: "Put Aside", command: { "git stash push --include-untracked -m “\($0[0])”" }, check: { _ in nil }) { [weak self] t, _ in self?.act("Putting aside") { w, s in try w.putAside(t[0], s) } })
    }
    func askAddRemote() {
        sheet = .form(Form(title: "Add a server", text: "A server is a place that keeps a copy of the repository, for example at GitHub. Nothing is sent by this. Do not put a password into the address.", lines: [.init(name: "Short name", text: seen?.refs.remotes.isEmpty == true ? "origin" : ""), .init(name: "Address", hint: "https://example.org/garden.git")], button: "Add It", command: { "git remote add \($0[0]) \(Plain.masked($0[1]))" }) { [weak self] t, _ in self?.act("Adding a server") { w, _ in try w.addRemote(t[0], t[1].trimmingCharacters(in: .whitespaces)) } })
    }

    // MARK: Branches

    func go(_ p: Worker.Place, on s: State? = nil) { act("Switching", on: s) { w, s in try w.go(p, s) } }
    func askGo(toCommit c: String, _ words: String) {
        let now = state
        sheet = .ask(Ask(title: "Show the files as they were?", text: "The folder is set to the state of “\(words)”. You are then on no branch. Look around, and switch back to a branch afterwards. Commits you make there are on no branch.", command: "git switch --detach \(c.prefix(10))", buttons: [.init("Go There", .main) { [weak self] in self?.go(.commit(c), on: now) }]))
    }
    func askMerge(_ b: Branch) {
        guard let s = seen, let h = s.state.head else { return }
        look("Looking what comes in", { r, _ in try r.missing(b.commit, in: h) }) { [weak self] c in
            guard let self else { return }
            if c.isEmpty { return self.say("“\(b.name.text)” has nothing that is not here already.") }
            self.sheet = .ask(Ask(title: "Merge “\(b.name.text)” into \(s.state.branch.map { "“\($0.text)”" } ?? "this state")?", text: "The work of “\(b.name.text)” comes in here. If both sides changed the same place, you decide; you can also break it off, and all is as before.", command: "git merge \(b.name.text)", heading: "What comes in", commits: c, buttons: [.init("Merge", .main) { [weak self] in self?.act("Merging", on: s.state) { w, s in try w.merge(b, s) } }]))
        }
    }
    func askRebase(_ b: Branch) {
        guard let r = seen?.repo, let now = state, now.branch != nil else { return say(Trouble("Switch to one of your branches first.")) }
        look("Looking at your commits", { _, _ in try Worker(r, trusted: "").moves(onto: b) }) { [weak self] m in
            guard let self else { return }
            if m.hasMerges { return self.say(Trouble("There are merges among your commits. Moving them would take the merges apart, so this version does not do it. Use “Merge” instead.")) }
            if m.mine.isEmpty { return self.say("You have no commits that are not in “\(b.name.text)” already.") }
            self.sheet = .ask(Ask(title: "Move your commits on top of “\(b.name.text)”?", text: "Your commits are written anew, as if you had started from “\(b.name.text)” today. They get new numbers.", warning: m.isSent ? "A server already has some of these commits. Others who have them would get into trouble. “Merge” is the better way here." : "", command: "git rebase \(b.name.text)", heading: "Your commits", commits: m.mine, buttons: [.init(m.isSent ? "Move Them Anyway" : "Move Them", m.isSent ? .red : .main) { [weak self] in self?.act("Moving commits", on: now) { w, s in try w.rebase(onto: b, s) } }]))
        }
    }
    func askDelete(_ b: Branch) {
        look("Looking what only it has", { r, _ in try r.onlyIn(b.ref) }) { [weak self] c in
            let what = b.kind == .tag ? "tag" : "branch"
            self?.sheet = .ask(Ask(title: "Delete the \(what) “\(b.name.text)”?", text: c.isEmpty ? "All its commits are also somewhere else, so nothing is lost." : "\(c.count == 1 ? "One commit is" : "\(c.count >= 200 ? "200 or more" : "\(c.count)") commits are") only here.", warning: c.isEmpty ? "" : "“Way Back” keeps them, so you can bring the \(what) back.", command: b.kind == .tag ? "git tag -d \(b.name.text)" : "git branch -D \(b.name.text)", heading: c.isEmpty ? "" : "Only here", commits: c, buttons: [.init("Delete", .red) { [weak self] in self?.act("Deleting") { w, _ in try w.delete(b) } }]))
        }
    }
    func bringBack(_ a: Aside) { act("Bringing back") { w, s in try w.bringBack(a, s) } }
    func askDelete(_ a: Aside) {
        sheet = .ask(Ask(title: "Delete “\(a.title)”?", text: "This is work you put aside on \(when(a.date)).", warning: "“Way Back” keeps it, so you can bring it back.", command: "git stash drop", buttons: [.init("Delete", .red) { [weak self] in self?.act("Deleting") { w, _ in try w.delete(a) } }]))
    }

    // MARK: Commits

    func askTakeOver(_ c: Commit) {
        let now = state
        sheet = .ask(Ask(title: "Take over this commit?", text: "What it changed is done here as well, as a new commit on \(state?.branch.map { "“\($0.text)”" } ?? "this state").", command: "git cherry-pick \(c.id.prefix(10))", commits: [c], buttons: [.init("Take It Over", .main) { [weak self] in self?.act("Taking over a commit", on: now) { w, s in try w.takeOver(c, s) } }]))
    }
    func askUndo(_ c: Commit) {
        let now = state
        sheet = .ask(Ask(title: "Undo this commit by a new one?", text: "A new commit does the opposite. The old one stays in the history, so this is safe even when others already have it.", command: "git revert \(c.id.prefix(10))", commits: [c], buttons: [.init("Undo It", .main) { [weak self] in self?.act("Undoing a commit", on: now) { w, s in try w.undo(c, s) } }]))
    }

    // MARK: Going on and breaking off

    func goOn() { act("Going on") { w, s in try w.goOn(s) } }
    func askBreakOff() {
        guard let now = state, let o = now.operation else { return NSSound.beep() }
        let isOurs = seen?.points.contains { $0.isOf(o) } == true
        sheet = .ask(Ask(title: "Break it off?", text: "“\(o.kind.word)” ends, and everything is as it was before it began. What you decided in the conflicts is not used.", warning: isOurs ? "“Way Back” keeps the files as they look now." : "This was not begun in this app. If there was unsaved work before it, that can be mixed up now. “Way Back” keeps the files as they look now.", command: o.kind == .putBack ? "git reset --hard" : "git \(o.kind.git) --abort", buttons: [.init("Break Off", .red) { [weak self] in self?.act("Breaking off", on: now) { w, s in try w.breakOff(s) } }]))
    }

    // MARK: Way Back

    func askBringBack(_ p: Point) {
        let now = state
        sheet = .ask(Ask(title: "Bring this back?", text: p.promise ?? "", warning: "What is there now is kept as another entry first, so this can be undone too.", names: p.kept.prefix(100).map(\.path.text), buttons: [.init("Bring It Back", .main) { [weak self] in self?.act("Bringing back", on: now) { w, s in try w.bringBack(p, s) } }]))
    }
    func askForget(_ p: [Point]) {
        sheet = .ask(Ask(title: p.count == 1 ? "Remove this entry?" : "Remove all \(p.count) entries?", text: "What \(p.count == 1 ? "it keeps" : "they keep") cannot be brought back after that.", warning: "This cannot be undone.", names: p.prefix(100).map { "\($0.title), \(when($0.date))" }, buttons: [.init(p.count == 1 ? "Remove" : "Remove All", .red) { [weak self] in self?.act("Removing") { w, _ in try w.forget(p); return .done("Removed.") } }]))
    }

    // MARK: Servers

    /// The server a branch belongs to, or the only sensible one.
    var remote: Remote? {
        guard let r = seen?.refs.remotes else { return nil }
        if let u = state?.upstream?.text, let x = r.filter({ u.hasPrefix($0.name + "/") }).max(by: { $0.name.count < $1.name.count }) { return x }
        return r.first { $0.name == "origin" } ?? r.first
    }
    func get(_ from: Remote? = nil) {
        guard let r = from ?? remote else { return askAddRemote() }
        act("Getting from “\(r.name)”") { w, _ in try w.get(r) }
    }
    func getAndTakeIn() {
        guard let r = remote else { return askAddRemote() }
        guard let s = state, s.upstream != nil else { return say(Trouble("This branch does not belong to one on a server yet. Send it first, or merge a server's branch on the Branches page.")) }
        act("Getting from “\(r.name)”", { w, _ in try w.get(r) }) { [weak self] _ in self?.afterRead { self?.takeIn() } }
    }
    /// Waits for the page to be read after an action, so that the next step starts from the new state.
    private func afterRead(_ go: @escaping @MainActor () -> Void) { let n = begun, p = path; Task { let end = Date.now + 60; while ended <= n, Date.now < end { try? await Task.sleep(for: .milliseconds(20)) }; if ended > n, path == p, running == nil { go() } } }
    private func takeIn() {
        guard let s = state else { return }
        if s.isUpstreamGone { return say(Trouble("“\(s.upstream?.text ?? "")” is no longer on the server.")) }
        if s.behind == 0 { return say("There is nothing new to take in.") }
        if s.ahead == 0 { return act("Taking in") { w, s in try w.takeIn(.merge, s) } }
        sheet = .ask(Ask(title: "Both sides have new commits", text: "\(count(s.behind, "commit is", "commits are")) new on the server, and \(count(s.ahead, "commit is", "commits are")) only here. Merge them, or write yours anew on top of the others. Merging is the safe choice; both can be taken back.", command: "git pull --no-rebase   or   git pull --rebase", buttons: [
            .init("Put Mine on Top", .plain) { [weak self] in self?.act("Moving commits", on: s) { w, s in try w.takeIn(.rebase, s) } },
            .init("Merge", .main) { [weak self] in self?.act("Merging", on: s) { w, s in try w.takeIn(.merge, s) } },
        ]))
    }
    func askSend(_ branch: Branch? = nil, to: Remote? = nil) {
        guard let b = branch ?? branchNow else { return say(Trouble(state?.head == nil ? "There is no commit yet that could be sent." : "Switch to one of your branches first.")) }
        guard let r = to ?? remote else { return askAddRemote() }
        look("Looking what would be sent", { x, _ in try x.sending(b, to: r) }) { [weak self] s in
            if s.newCount == 0, s.lostCount == 0, s.old != nil { self?.say("The server already has everything of “\(b.name.text)”, as far as is known here.") } else { self?.sheet = .send(s) }
        }
    }
    func send(_ s: Sending, force: Bool) { act(force ? "Replacing on the server" : "Sending") { w, _ in try w.send(s, force: force, remember: s.isFirst) } }
    func askSendTag(_ t: Branch) {
        guard let r = remote else { return askAddRemote() }
        sheet = .ask(Ask(title: "Send the tag “\(t.name.text)” to “\(r.name)”?", text: "It goes to \(r.sendsTo.joined(separator: " and ")), with the commits it needs. Others can see it then.", command: "git push \(r.name) tag \(t.name.text)", buttons: [.init("Send the Tag", .main) { [weak self] in self?.act("Sending the tag") { w, _ in try w.sendTag(t, to: r) } }]))
    }

    // MARK: Conflicts

    func save(_ w: ConflictWork, _ d: Data, solves: Bool) {
        let c = w.conflict
        act("Saving", { k, _ in
            try k.write(d, for: c)
            return solves ? try k.solve(c.path) : .done("Written. The file still counts as in conflict until you mark it as solved.")
        }) { [weak self] _ in self?.changes.over(c.path) }
    }
    func take(_ side: Conflict.Choice, _ c: Conflict) { act("Taking one side", { w, _ in try w.take(side, c) }) { [weak self] _ in self?.changes.over(c.path) } }
    func markSolved(_ p: Name) {
        look("Looking for marks", { r, _ in r.marks(p) }) { [weak self] m in
            let go: (Bool) -> Void = { anyway in self?.act("Marking as solved", { w, _ in try w.solve(p, anyway: anyway) }) { _ in self?.changes.over(p) } }
            if m.isEmpty { return go(false) }
            self?.sheet = .ask(Ask(title: "Are these lines meant to be there?", text: "“\(p.text)” still has lines that look like marks of the conflict, in line \(m.prefix(8).map(String.init).joined(separator: ", ")). Usually that means a block is not decided yet.", command: "git add", buttons: [.init("They Belong There", .red) { go(true) }]))
        }
    }
    func showInFinder(_ p: Name) { if let r = seen?.repo.root, let e = p.exact { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r + "/" + e)]) } else { NSSound.beep() } }
    func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string); say("Copied.") }
}
