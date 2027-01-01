import Foundation

/// A command the app has run, for whoever wants to see it.
public struct Command: Sendable, Identifiable, Equatable {
    public let id = UUID(), date = Date.now
    public let text: String, folder: String, isGood: Bool
    init(text: String, folder: String, isGood: Bool) { (self.text, self.folder, self.isGood) = (Plain.masked(text), folder, isGood) }
    public static func words(_ a: [Name]) -> String {
        Plain.masked((["git"] + a.map { n in let t = n.text; return !t.isEmpty && t.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_=./:@^~+,%".contains($0)) } ? t : "'" + t.replacingOccurrences(of: "'", with: "'\\''") + "'" }).joined(separator: " "))
    }
}
/// How an action ended when it did not fail.
public enum Outcome: Sendable, Equatable {
    case done(String), conflicts(String)
    public var text: String { switch self { case .done(let s), .conflicts(let s): s } }
}

/// Everything that changes a repository. It exists only for a repository the user trusts, and looks again before every action whether its programs are still the same.
public struct Worker: Sendable {
    public let repo: Repo
    let fingerprint: String
    public var stop: Stop?
    public var log: (@Sendable (Command) -> Void)?
    /// What git says while it works on the network.
    public var progress: (@Sendable (String) -> Void)?
    /// From how many files on git's own bulk command is used.
    var many = 1_000
    /// For an action that brings other versions of the hooks than those the user agreed to.
    private var isWithoutHooks = false, hookNames: [String] = []
    var back: WayBack { WayBack(repo) }

    public init(_ r: Repo, trusted fingerprint: String, stop: Stop? = nil) {
        var r = r
        r.use((try? Programs(r)).flatMap { $0.fingerprint == fingerprint ? $0 : nil })
        (repo, self.fingerprint, self.stop) = (r, fingerprint, stop)
    }
    private static let settings: [(String, String)] = [
        ("gc.auto", "0"), ("maintenance.auto", "false"), ("core.fsmonitor", "false"), ("submodule.recurse", "false"), ("fetch.recurseSubmodules", "false"), ("push.recurseSubmodules", "no"), ("push.followTags", "false"),
        ("merge.autoStash", "false"), ("rebase.autoStash", "false"), ("rebase.autoSquash", "false"), ("rebase.updateRefs", "false"), ("rebase.forkPoint", "false"), ("rebase.rebaseMerges", "false"), ("rebase.instructionFormat", ""), ("merge.directoryRenames", "false"), ("user.useConfigOnly", "true"),
        ("checkout.workers", "1"), ("merge.conflictStyle", "diff3"), ("core.quotePath", "false"), ("color.ui", "false"), ("log.showSignature", "false"), ("advice.detachedHead", "false"),
    ]
    func trusted() throws { guard try Programs(repo).fingerprint == fingerprint else { throw Trouble("The programs that this repository brings have changed since you said yes.", .untrusted) } }
    /// The state as a terminal shows it. Git runs the filters for it, so they are compared first.
    func state() throws -> State { try trusted(); return try repo.state(stop: stop) }
    /// Runs git as a terminal would: with the hooks, filters and settings of the repository.
    @discardableResult func act(_ args: [Name], input: Data? = nil, good: Set<Int32> = [0], network: Bool = false, or text: String = "This did not work.") throws -> Ran {
        try trusted()
        if stop?.isSet == true { throw Trouble("Stopped.", .stopped) }
        var e = repo.git.env
        // Not for all: with it, `stash push -u` leaves the new files where they are
        if ["add", "reset", "checkout", "rm"].contains(args[0]) { e["GIT_LITERAL_PATHSPECS"] = "1" }
        if !network { e["GIT_NO_LAZY_FETCH"] = "1" }
        Repo.fence(repo.folder, &e)
        Git.settings(Worker.settings + (isWithoutHooks ? [("core.hooksPath", "/dev/null")] + hookNames.map { ("hook.\($0).enabled", "false") } : []), &e)
        let lock = repo.gitDir + "/index.lock", wasLocked = Disk.facts(Name(lock)) != nil
        let r = try Runner.run(.init(program: repo.git.path, args: args, env: e, folder: repo.folder, input: input, stop: stop, limit: nil), onErr: progress.map { p in { d in if let s = d.text.split(whereSeparator: { $0.isNewline || $0 == "\r" }).last { p(Plain.masked(Plain.text(String(s)))) } } })
        // Ended by force, git leaves its lock behind. It is ours: there was none before, and that git is gone
        if r.wasKilled, r.status != -1, !wasLocked { unlink(lock) }
        log?(Command(text: Command.words(args), folder: repo.folder, isGood: r.isGood))
        guard good.contains(r.status), !r.wasStopped else { throw Worker.explain(r, text) }
        return r
    }
    static func explain(_ r: Ran, _ text: String) -> Trouble {
        let e = r.error
        if e.contains("Please tell me who you are") || e.contains("no email was given") || e.contains("no name was given") || e.contains("auto-detection is disabled") { return Trouble("Git does not know yet which name to write on your commits.", .noName, details: e) }
        if e.contains("gpg failed to sign") || e.contains("failed to sign") || e.contains("signing failed") { return Trouble("This repository wants signed commits, and signing did not work. Nothing was committed.", details: e) }
        if e.contains("would be overwritten by") { return Trouble("Unsaved work is in the way. Commit it or put it aside first.", .needsClean, details: e) }
        return Repo.problem(r, text)
    }
    /// Reads the state again and holds it against what the page showed.
    func check(_ seen: State, clean: Bool = false, idle: Bool = true) throws -> State {
        let now = try state()
        guard now.branch == seen.branch, now.head == seen.head, now.operation?.kind == seen.operation?.kind else { throw Trouble("The repository was changed from outside meanwhile. Nothing was done; the page shows the new state.", .changed) }
        if idle, let o = now.operation, o.kind != .bisect { throw Trouble("“\(o.kind.word)” is not finished yet. Finish it or break it off first.") }
        if clean, !now.isClean { throw Trouble("There is unsaved work in files that Git knows. Commit it or put it aside first; then everything can be taken back.", .needsClean) }
        return now
    }

    // MARK: The next commit

    /// Files whose version in the next commit exists nowhere else are kept first.
    private func keepIndex(_ e: [Entry], _ title: String, _ command: String) throws -> Point? {
        let only = e.filter(\.isOnlyInIndex)
        guard !only.isEmpty else { return nil }
        var p = back.new(title, command)
        p.held = only.map { .init(path: $0.path, mode: $0.indexMode, object: $0.indexID) }
        try back.keep(p)
        return p
    }
    private func same(_ e: [Entry]) throws {
        let now = Dictionary(try state().entries.map { ($0.path, $0) }) { a, _ in a }
        for x in e { guard now[x.path] == x else { throw Trouble("“\(x.path.text)” was changed meanwhile. Nothing was done; the page shows the new state.", .changed) } }
    }
    public func putIn(_ e: [Entry]) throws {
        try same(e)
        if let f = e.first(where: { $0.isForeign }) { throw Trouble("“\(f.path.text)” is a Git repository of its own inside this one. This version cannot put it in.") }
        let filters = try repo.filter(e.map(\.path)), set = filters.isEmpty ? [] : Set(try repo.ask(["config", "--list", "-z", "--name-only"]).pieces)
        for (p, f) in filters where !set.contains(Name("filter.\(f).clean")) && !set.contains(Name("filter.\(f).process")) {
            throw Trouble(f == "lfs" ? "“\(p.text)” belongs to Git LFS (large files), and that program is not set up on this Mac. Without it the file would go into the repository the wrong way. Install Git LFS first." : "“\(p.text)” needs the program “\(f)”, which is not set up on this Mac.")
        }
        var p = try keepIndex(e, "Put a newer version into the next commit", "git add")
        // "git add" holds every chosen file against every known one: with 20,000 files that takes a quarter of a minute, this two seconds
        // A folder may stand where a deleted file was. "git add" would take in what is in it
        let isHidden = e.contains { x in x.unstaged == .gone && repo.root.flatMap { Disk.facts(Name($0) + "/" + x.path) }.map(Disk.isFolder) == true }
        try act(e.count >= many || isHidden ? ["update-index", "--add", "--remove", "--replace", "-z", "--stdin"] : ["add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul"], input: e.map(\.path).piped, or: "The files could not be put into the commit.")
        if p != nil { try back.finish(&p!, .done) }
    }
    public func takeOut(_ e: [Entry]) throws {
        try same(e)
        var p = try keepIndex(e, "Taken out of the next commit", "git reset -- …")
        let all = e.flatMap { [$0.path] + [$0.from].compactMap(\.self) }
        if e.count >= many {
            var gone = Set(all), there = Data()
            if let head = try repo.commit("HEAD", stop: stop) {
                for x in try repo.ask(["ls-tree", "-r", "-z", "--full-tree", Name(head)], stop: stop).pieces {
                    guard let tab = x.bytes.firstIndex(of: 9), gone.remove(Name(Array(x.bytes[(tab + 1)...]))) != nil else { continue }
                    there += x.bytes + [0]
                }
            }
            let none = String(repeating: "0", count: repo.emptyTree.count)
            try act(["update-index", "--add", "--replace", "-z", "--index-info"], input: gone.reduce(into: Data()) { $0 += Array("0 \(none)\t".utf8) + $1.bytes + [0] } + there, or: "The files could not be taken out of the commit.")
        } else { try act(["reset", "-q", "--pathspec-from-file=-", "--pathspec-file-nul"], input: all.piped, or: "The files could not be taken out of the commit.") }
        if p != nil { try back.finish(&p!, .done) }
    }
    /// Puts single lines into the next commit or takes them out. `patch` is what the page showed, `chosen` are places in its lines.
    public func lines(_ s: Source, _ patch: Patch, _ chosen: Set<Int>, of e: Entry) throws {
        guard patch.whole == nil, !chosen.isEmpty else { throw Trouble("Single lines cannot be chosen in this file.") }
        try trusted()
        try same([e])
        guard try repo.patch(s, stop: stop) == patch else { throw Trouble("“\(e.path.text)” was changed meanwhile. Look at it again.", .changed) }
        var isOut = false
        if case .staged = s { isOut = true }
        let all = Set(patch.lines.indices.filter { patch.lines[$0].kind != .same })
        if all.isSubset(of: chosen) { return isOut ? try takeOut([e]) : try putIn([e]) }
        let text = patch.compose { chosen.contains($0) != isOut }
        let id = String(try repo.write(["hash-object", "-w", "--stdin"], input: text, or: "The lines could not be stored.").line)
        var mode = e.indexMode
        if mode.isEmpty || mode.allSatisfy({ $0 == "0" }) { mode = (patch.newMode ?? patch.oldMode) == "100755" ? "100755" : "100644" }
        var p: Point?
        if e.staged != nil, e.staged != .gone { p = back.new(isOut ? "Lines taken out of the next commit" : "Lines put into the next commit", "git update-index"); p!.held = [.init(path: e.path, mode: e.indexMode, object: e.indexID)]; try back.keep(p!) }
        try repo.write(["update-index", "--add", "-z", "--index-info"], input: Data("\(mode) \(id)\t".utf8) + Data(e.path.bytes) + [0], or: "The lines could not be put into the commit.")
        log?(Command(text: "git update-index --add --cacheinfo \(mode),\(id.prefix(10)),…", folder: repo.folder, isGood: true))
        if p != nil { try back.finish(&p!, .done) }
    }
    /// `seen` is what the page showed: the same branch, the same last commit and exactly the same chosen contents.
    public func commit(_ message: String, _ seen: State, amend: Bool = false) throws -> Outcome {
        let now = try check(seen, idle: false)
        guard now.chosen == seen.chosen, now.clashes.isEmpty else { throw Trouble("What is chosen for the commit was changed meanwhile. Look at it again; nothing was committed.", .changed) }
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Trouble("Write a few words about the commit first.") }
        if let o = now.operation, ![.merge, .pick, .revert, .putBack, .bisect].contains(o.kind) || (amend && o.kind != .bisect) { throw Trouble("“\(o.kind.word)” is not finished yet. Finish it or break it off first.") }
        var p: Point?
        if amend {
            guard let h = now.head else { throw Trouble("There is no commit yet that could be corrected.") }
            p = back.new("Corrected the last commit", "git commit --amend")
            (p!.branch, p!.before, p!.movesBranch, p!.isSoft) = (now.branch, h, true, true)
            try back.keep(p!)
        }
        do { try act(["commit", "-F", "-", "--cleanup=whitespace"] + (amend ? ["--amend", "--allow-empty"] : []), input: Data(message.utf8), or: "Nothing was committed.") } catch {
            // A hook can fail after the commit was made
            let h = try repo.commit("HEAD")
            if let q = p { if h == q.before { try? back.forget(q) } else { try back.finish(&p!, .done, after: h) } }
            if h != now.head { throw Trouble("The commit was made, but something after it failed.", details: (error as? Trouble)?.details ?? "") }
            throw error
        }
        let h = try repo.commit("HEAD")
        if p != nil { try back.finish(&p!, .done, after: h) }
        if let o = now.operation { try settle(o, h) }
        return .done(amend ? "The last commit is corrected." : now.operation?.kind == .merge ? "The merge is finished." : "Committed.")
    }
    /// A merge or the like that waited is over: from now on its safety point can set the branch back.
    func settle(_ o: Operation, _ after: String?) throws {
        if o.kind == .putBack { unlink(repo.gitDir + Aside.note) }
        guard var p = open(o), let after else { return }
        // Work that was brought back is in the folder now, and also still put aside
        if o.kind == .putBack { try back.forget(p) } else { try back.finish(&p, .done, after: after) }
    }
    /// The safety point of what is under way. One that was finished elsewhere began at another commit.
    private func open(_ o: Operation) -> Point? { back.points().all.first { $0.isOf(o) } }

    // MARK: Throwing away

    public func throwAway(_ e: [Entry]) throws -> Outcome {
        try trusted()
        try same(e)
        guard let root = repo.root, !e.isEmpty else { return .done("Nothing to do.") }
        if let m = e.first(where: { $0.isModule || $0.isForeign || $0.clash != nil }) { throw Trouble(m.clash != nil ? "“\(m.path.text)” is in conflict." : "“\(m.path.text)” is a repository of its own. This version does not change it.") }
        var p = back.new(e.count == 1 ? "Threw away changes in “\(e[0].path.text)”" : "Threw away changes in \(e.count) files", e.allSatisfy { $0.unstaged == .new } ? "git clean" : "git restore")
        for x in e {
            let at = try? Disk.place(root, x.path), s = at.flatMap(Disk.facts)
            if let s, Disk.isFolder(s) { throw Trouble("There is a folder now where “\(x.path.text)” was. Move it away first.") }
            // Git would remove a file that stands where a folder has to be
            if at == nil, x.unstaged == .gone { try free(root, x.path) }
            p.kept.append(.init(path: x.path, number: p.kept.count, isThere: s != nil))
        }
        try back.keep(p)
        func undo() {
            for k in p.kept where k.isThere { let f = back.file(p, k.number); if Disk.facts(f) != nil, let at = try? Disk.place(root, k.path, make: true) { if Disk.facts(at) != nil { _ = Disk.with(at, unlink) }; try? Disk.move(f, at) } }
            // What could not go back has its only copy here
            p.kept = p.kept.filter { $0.isThere && Disk.facts(back.file(p, $0.number)) != nil }
            if p.kept.isEmpty { try? back.forget(p) } else { try? back.finish(&p, .done) }
        }
        do {
            for k in p.kept where k.isThere { try Disk.move(Disk.place(root, k.path), back.file(p, k.number)) }
            let known = e.filter { $0.unstaged != .new }.map(\.path)
            if !known.isEmpty { try act(["checkout-index", "-f", "-u", "-z", "--stdin"], input: known.piped, or: "The files could not be set back.") }
        } catch { undo(); throw error }
        try back.finish(&p, .done)
        return .done(e.count == 1 ? "Thrown away. “Way Back” still has it." : "\(e.count) files thrown away. “Way Back” still has them.")
    }
    private func free(_ root: String, _ p: Name) throws {
        var at = Name(root)
        for d in p.bytes.split(separator: 47).dropLast() { at = at + "/" + Name(d); guard let s = Disk.facts(at) else { return }; if !Disk.isFolder(s) { throw Trouble("“\(at.last.text)” stands where the folder of “\(p.text)” has to be. Move it away first.") } }
    }
    /// Takes single lines out of the file itself.
    public func throwAway(_ patch: Patch, _ chosen: Set<Int>, of e: Entry) throws -> Outcome {
        guard patch.whole == nil, !chosen.isEmpty, let root = repo.root, e.unstaged != .new else { throw Trouble("Single lines cannot be thrown away in this file.") }
        try trusted()
        try same([e])
        guard try repo.patch(.unstaged(e.path), stop: stop) == patch else { throw Trouble("“\(e.path.text)” was changed meanwhile. Look at it again.", .changed) }
        let all = Set(patch.lines.indices.filter { patch.lines[$0].kind != .same })
        if all.isSubset(of: chosen) || e.unstaged == .gone { return try throwAway([e]) }
        let at = try Disk.place(root, e.path), was = try Disk.read(at, most: Limits.file)
        guard was == patch.side(.new) else { throw Trouble("Git stores this file with other line ends than it has on the disk. Only the whole file can be thrown away.") }
        var p = back.new("Threw away lines in “\(e.path.text)”", "git restore -p")
        p.kept = [.init(path: e.path, number: 0, isThere: true)]
        try back.keep(p)
        do { try Disk.replace(at, with: patch.compose { !chosen.contains($0) }, was: was, keep: back.file(p, 0)) } catch { try? back.forget(p); throw error }
        try back.finish(&p, .done)
        return .done("Thrown away. “Way Back” still has it.")
    }

    // MARK: Moving the folder to another state

    /// The files an action can write: those that differ, and those that each commit it writes anew touches on the way.
    /// `onto` is the state that the difference is brought to, when that is not where it starts.
    private func touched(_ from: String?, _ to: String, replays: [Name] = [], onto: String? = nil) throws -> [Name] {
        func differ(_ a: String, _ b: String, _ kind: Name) throws -> [Name] { try repo.ask(["diff", "--name-only", "-z", "--no-renames", "--diff-filter=" + kind, "--no-ext-diff", "--ignore-submodules=all", Name(a), Name(b), "--"], stop: stop).pieces.filter { !$0.bytes.isEmpty } }
        let start = from ?? repo.emptyTree
        var p = try differ(start, to, "d")
        // What was renamed here gets the change under its new name
        if let onto, onto != start, try !Set(differ(start, onto, "D")).isDisjoint(with: p) { p += try differ(start, onto, "A") }
        if !replays.isEmpty { p += try repo.ask(["log", "--format=", "--name-only", "-z", "--no-renames", "--diff-filter=d", "--no-ext-diff", "--ignore-submodules=all", "--no-show-signature", "--root"] + replays + ["--"], stop: stop).pieces.filter { !$0.bytes.isEmpty } }
        return p
    }
    private static func low(_ n: Name) -> String { String(decoding: n.bytes, as: UTF8.self).precomposedStringWithCanonicalMapping.lowercased() }
    /// The first of these files that is one of these places, lies in one, or is on the way to one.
    private func first(_ p: [Name], at places: [String]) -> Name? {
        guard let root = repo.root else { return nil }
        let top = Worker.low(Name(root)) + "/", at = Set(places.map { Name(Worker.low(Name($0)) + "/") }).compactMap(\.exact).filter { $0.begins(top) }.map { $0.without(top.utf8.count) }
        return at.isEmpty ? nil : p.first { let f = Worker.low($0) + "/"; return at.contains { f.begins($0) || $0.begins(f) } }
    }
    /// The same, but without hooks when one of these files is a hook: nobody has agreed to the new version yet.
    private func hooksAside(_ p: [Name]) throws -> Worker {
        var w = self
        guard !p.isEmpty else { return w }
        let ways = try Programs.ways(repo)
        w.isWithoutHooks = first(p, at: ways.places) != nil
        w.hookNames = ways.names
        return w
    }
    /// Settings can include a file of the project. Git starts further gits on the way, and those would read a new version of it, with new programs, before anybody is asked.
    private func settingsStay(_ p: [Name]) throws {
        guard !p.isEmpty, let f = try first(p, at: Programs.sources(repo)) else { return }
        throw Trouble("This would change “\(f.text)”, and Git takes settings from there, which can start programs. Nothing was done. Look at the new version first; then do this step in a terminal, and the app asks you again.", .untrusted)
    }
    private var hooksText: String { isWithoutHooks ? " The hooks of this repository did not run, because the other state brings other versions of them." : "" }
    /// Files that Git would write but that are already there and not its own. New ones Git spares by itself; ignored ones it would overwrite without a word.
    func inTheWay(_ p: [Name]) throws -> [Name] {
        guard let root = repo.root else { return [] }
        let low = Worker.low
        var known: Set<String>?, folders: [Name: Bool] = [:], out: [Name] = []
        func isKnown(_ n: Name) throws -> Bool { if known == nil { known = Set(try repo.ask(["ls-files", "-z"], stop: stop).pieces.map(low)) }; return known!.contains(low(n)) }
        for n in p {
            var at = Name(root), part = Name([]), isBlocked = false, isMissing = false
            for d in n.folder.bytes.split(separator: 47) {
                at = at + "/" + Name(d)
                part = part.bytes.isEmpty ? Name(d) : part + "/" + Name(d)
                if let b = folders[part] { if !b { isMissing = true; break }; continue }
                guard let s = Disk.facts(at) else { folders[part] = false; isMissing = true; break }
                if Disk.isFolder(s) { folders[part] = true; continue }
                isMissing = true
                if try !isKnown(part) { isBlocked = true }
                break
            }
            if !isMissing, let s = Disk.facts(Name(root + "/") + n) {
                if Disk.isFolder(s) {
                    // A folder gives way to a file only when nothing but known files is in it
                    let e = FileManager.default.enumerator(atPath: root + "/" + (n.exact ?? ""))
                    while let x = e?.nextObject() as? String { if e?.fileAttributes?[.type] as? FileAttributeType != .typeDirectory, try !isKnown(n + "/" + Name(x)) { isBlocked = true; break } }
                } else if try !isKnown(n) { isBlocked = true }
            }
            if isBlocked { out.append(n) }
        }
        return out
    }
    private func clear(_ p: [Name]) throws {
        let w = try inTheWay(p)
        guard w.isEmpty else { throw Trouble("\(w.count == 1 ? "A file is" : "\(w.count) files are") in the way and would be overwritten: \(w.prefix(5).map { "“\($0.text)”" }.joined(separator: ", "))\(w.count > 5 ? " …" : ""). Move \(w.count == 1 ? "it" : "them") away first.", .inTheWay) }
    }
    /// An action that starts on a clean folder and may move the branch. `from` and `to` say which files it can bring.
    func moving(_ title: String, _ args: [Name], _ s: State, from: String?, to: String, replays: [Name] = [], done: String, isForward: Bool = false) throws -> Outcome {
        let files = try touched(from, to, replays: replays, onto: replays.isEmpty ? s.head : nil)
        try settingsStay(files)
        let w = try hooksAside(files)
        try clear(files)
        var p = back.new(title, Command.words(args))
        (p.branch, p.before, p.target, p.movesBranch) = (s.branch, s.head, to, true)
        if isForward { try keepWork(s, &p); try save(&p, copies: s) } else { try back.keep(p) }
        let r: Ran
        do { r = try w.act(args, good: Set(0...127), or: "“\(title)” did not work.") } catch {
            // Stopped or ended by force: whatever is there now, the point stays and says so
            if let now = try? repo.state(), now.entries == s.entries, now.head == s.head, now.branch == s.branch, now.operation == nil { try? back.forget(p) } else if let t = error as? Trouble { throw Trouble(t.text + " The folder may be half changed; “Way Back” sets it right.", t.kind, details: t.details) }
            throw error
        }
        let now = try repo.state(), h = now.head
        if r.status == 0, now.operation == nil || now.operation?.kind == .bisect {
            if h == s.head { try back.forget(p); return .done("There was nothing to do.") }
            // Unsaved work was only kept for the case that it is broken off
            (p.kept, p.held) = ([], [])
            try back.finish(&p, .done, after: h)
            return .done(done + w.hooksText)
        }
        if let o = now.operation, o.kind != .bisect {
            if o.kind == .pick || o.kind == .revert, now.isClean {
                // Everything in it is already there
                try act([Name(o.kind.git), "--skip"])
                try back.forget(p)
                return .done("There was nothing to do: everything in it is already here.")
            }
            try back.finish(&p, .open)
            return .conflicts(now.clashes.isEmpty ? "“\(o.kind.word)” stopped before its end. Git says: \(Plain.lines(r.error + "\n" + r.out.text).trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))" : "\(now.clashes.count == 1 ? "One file needs" : "\(now.clashes.count) files need") your decision.\(w.hooksText)")
        }
        if h == s.head, now.entries == s.entries { try back.forget(p); throw Worker.explain(r, "“\(title)” did not work. Everything is as before.") }
        if h != s.head { try back.finish(&p, .done, after: h) }
        throw Worker.explain(r, "“\(title)” did not work to the end. “Way Back” sets it right.")
    }
    private func need(_ n: Name) throws -> String { guard let c = try repo.commit(n) else { throw Trouble("“\(n.text)” is no longer there.", .changed) }; return c }

    public func merge(_ b: Branch, _ seen: State) throws -> Outcome {
        let s = try check(seen, clean: true)
        guard try need(b.ref) == b.commit else { throw Trouble("“\(b.name.text)” has moved meanwhile. Look at it again.", .changed) }
        guard let h = s.head else { throw Trouble("There is no commit here yet. Switch to the branch instead.") }
        let base = try repo.look(["merge-base", Name(h), Name(b.commit)])
        guard base.status == 0 else { throw Trouble("The two have no common start. This version does not merge them.") }
        // The full name goes to git, so that a tag of the same name is not taken; the message has the short one, as git would write it
        let words = "Merge \(b.kind == .tag ? "tag" : b.kind == .server ? "remote-tracking branch" : "branch") '\(b.name.text)'" + (s.branch.map { ["main", "master"].contains($0.text) ? "" : " into \($0.text)" } ?? "")
        return try moving("Merged “\(b.name.text)”", ["merge", "--no-edit", "--no-autostash", "--no-overwrite-ignore", "-m", Name(words.utf8.map { $0 }), b.ref], s, from: base.out.line, to: b.commit, done: "“\(b.name.text)” is merged in.")
    }
    public func takeOver(_ c: Commit, _ seen: State) throws -> Outcome {
        let s = try check(seen, clean: true)
        guard c.parents.count < 2 else { throw Trouble("This commit is a merge. This version can take over only single commits.") }
        return try moving("Took over “\(c.title)”", ["cherry-pick", Name(c.id)], s, from: c.parents.first, to: c.id, done: "“\(c.title)” is taken over.")
    }
    public func undo(_ c: Commit, _ seen: State) throws -> Outcome {
        let s = try check(seen, clean: true)
        guard c.parents.count < 2 else { throw Trouble("This commit is a merge. This version can undo only single commits.") }
        return try moving("Undid “\(c.title)”", ["revert", "--no-edit", Name(c.id)], s, from: c.id, to: c.parents.first ?? repo.emptyTree, done: "A new commit undoes “\(c.title)”.")
    }
    /// My commits that a rebase would write anew, and whether that is possible in the simple form.
    public func moves(onto b: Branch) throws -> (mine: [Commit], hasMerges: Bool, isSent: Bool) {
        let mine = try repo.missing("HEAD", in: b.commit), oldest = mine.last
        return (mine, try repo.count(["HEAD", "--not", Name(b.commit)], extra: ["--merges"]) > 0, try oldest.map { try repo.isOnServer($0.id) } ?? false)
    }
    public func rebase(onto b: Branch, _ seen: State) throws -> Outcome {
        let s = try check(seen, clean: true)
        guard try need(b.ref) == b.commit else { throw Trouble("“\(b.name.text)” has moved meanwhile. Look at it again.", .changed) }
        guard s.branch != nil, s.head != nil else { throw Trouble("Switch to one of your branches first.") }
        guard try !moves(onto: b).hasMerges else { throw Trouble("There are merges among your commits. Moving them would take the merges apart, so this version does not do it. Use “Merge” instead.") }
        return try moving("Moved my commits on top of “\(b.name.text)”", ["rebase", "--no-autostash", "--no-fork-point", b.ref], s, from: "HEAD", to: b.commit, replays: ["HEAD", "--not", Name(b.commit)], done: "Your commits are now on top of “\(b.name.text)”.")
    }

    // MARK: Branches and tags

    public enum Place: Sendable, Equatable { case branch(Branch), new(String, at: String), follow(Branch), commit(String) }
    public func go(_ to: Place, _ seen: State) throws -> Outcome {
        if case .branch(let b) = to, b.name.bytes.first == 45 { throw Trouble("Git misreads the name “\(b.name.text)”. Change to it in a terminal.") }
        let s = try check(seen)
        var args: [Name], target: String, text: String, branch: Name?
        switch to {
        case .branch(let b): args = ["switch", "--no-guess", b.name]; branch = b.name; target = try need(b.ref); text = "You are on “\(b.name.text)” now."
        case .new(let n, let c): args = ["switch", "--no-track", "-c", Name(n), Name(c)]; branch = Name(n); target = c; text = "“\(n)” is made, and you are on it now."
        case .follow(let b):
            let n = Name(b.name.bytes.drop { $0 != 47 }.dropFirst())
            args = ["switch", "--track", "-c", n, b.ref]; branch = n; target = try need(b.ref); text = "You are on “\(n.text)” now."
        case .commit(let c): args = ["switch", "--detach", Name(c)]; target = c; text = "The folder shows this old state now. To work from here, make a branch."
        }
        args.insert("--no-overwrite-ignore", at: 1)
        let files = target == s.head ? [] : try touched(s.head, target)
        try settingsStay(files)
        let w = try hooksAside(files)
        try clear(files)
        // Broken off in the middle, a switch could leave a mixture. Until it has worked, everything unsaved is kept
        var p = back.new("Switched to another state", Command.words(args))
        (p.branch, p.before, p.target, p.movesBranch) = (s.branch, s.head, target, true)
        if target != s.head { try keepWork(s, &p) }
        // Commits made on no branch would be lost out of sight
        var isLoose = false
        if s.branch == nil, let h = s.head, try !repo.onlyIn("HEAD", most: 1).isEmpty { isLoose = true; p.loose = h }
        try save(&p, copies: s)
        var late: Trouble?
        do { try w.act(args, or: "Switching did not work.") } catch {
            guard let t = error as? Trouble, let now = try? repo.state() else { throw error }
            if now.head == s.head, now.branch == s.branch, now.entries == s.entries { try? back.forget(p); throw t.kind == .other ? Trouble(t.text + " Everything is as before.", details: t.details) : t }
            // A hook can fail after git has switched
            guard t.kind != .stopped, now.head == target, now.branch == branch, now.operation?.kind == s.operation?.kind else { throw Trouble(t.text + " The folder may be half changed; “Way Back” sets it right.", t.kind, details: t.details) }
            late = Trouble(text + " But something that runs after switching failed.", details: t.details)
        }
        if isLoose { (p.kept, p.held, p.movesBranch) = ([], [], false); try back.finish(&p, .done); text += " The commits you made on no branch are in “Way Back”." } else { try back.forget(p) }
        if let late { throw late }
        return .done(text + w.hooksText)
    }
    /// Notes all unsaved work in files that Git knows.
    private func keepWork(_ s: State, _ p: inout Point) throws {
        guard let root = repo.root else { return }
        for e in s.entries where e.unstaged != .new && !e.isModule {
            let at = try? Disk.place(root, e.path), f = at.flatMap(Disk.facts)
            p.kept.append(.init(path: e.path, number: p.kept.count, isThere: f != nil && !Disk.isFolder(f!)))
            if e.staged != nil { p.held.append(.init(path: e.path, mode: e.staged == .gone ? "0" : e.indexMode, object: e.staged == .gone ? "" : e.indexID)) }
            if let o = e.from, e.staged == .renamed { p.held.append(.init(path: o, mode: "0", object: "")) }
        }
    }
    private func save(_ p: inout Point, copies s: State) throws {
        try back.keep(p)
        guard let root = repo.root else { return }
        do { for k in p.kept where k.isThere { try Disk.copy(Disk.place(root, k.path), back.file(p, k.number)) } } catch { try? back.forget(p); throw Trouble("The unsaved work could not be kept, so nothing was done.", details: (error as? Trouble)?.details ?? "") }
    }
    public func newBranch(_ n: String, at c: String) throws -> Outcome {
        if let no = try repo.isNameFree(n, tag: false) { throw Trouble(no) }
        try act(["branch", "--no-track", Name(n), Name(c)], or: "The branch could not be made.")
        return .done("“\(n)” is made.")
    }
    public func rename(_ b: Branch, _ n: String) throws -> Outcome {
        // On a Mac disk “side” and “Side” are the same file; only the list of all branches tells them apart
        let isSame = n != b.name.text && n.lowercased() == b.name.text.lowercased()
        if isSame ? try repo.refs(stop: stop).here.contains(where: { $0.name == Name(n) }) : false { throw Trouble("There is already a branch with this name.") }
        if !isSame, let no = try repo.isNameFree(n, tag: false) { throw Trouble(no) }
        guard try need(b.ref) == b.commit else { throw Trouble("“\(b.name.text)” has moved meanwhile.", .changed) }
        try act(["branch", isSame ? "-M" : "-m", "--", b.name, Name(n)], or: "The branch could not be renamed.")
        return .done("“\(b.name.text)” is called “\(n)” now.")
    }
    public func delete(_ b: Branch) throws -> Outcome {
        guard b.kind != .server else { throw Trouble("This version does not delete branches on a server.") }
        let now = try repo.ask(["rev-parse", "--verify", "--end-of-options", b.ref], or: "“\(b.name.text)” is no longer there.").line
        guard now == b.object else { throw Trouble("“\(b.name.text)” has moved meanwhile. Look at it again.", .changed) }
        let args: [Name] = b.kind == .here ? ["branch", "-D", "--", b.name] : ["tag", "-d", "--", b.name]
        var p = back.new("Deleted \(b.kind == .here ? "the branch" : "the tag") “\(b.name.text)”", Command.words(args))
        p.gone = [.init(ref: b.ref, object: now)]
        p.loose = b.commit
        try back.keep(p)
        do { try act(args, or: "“\(b.name.text)” could not be deleted.") } catch { if try repo.look(["show-ref", "--verify", "--quiet", b.ref]).status == 0 { try? back.forget(p) }; throw error }
        try back.finish(&p, .done)
        return .done("“\(b.name.text)” is deleted. “Way Back” still has it.")
    }
    public func newTag(_ n: String, at c: String, message: String) throws -> Outcome {
        if let no = try repo.isNameFree(n, tag: true) { throw Trouble(no) }
        let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
        try act(["tag"] + (m.isEmpty ? [] : ["-a", "-F", "-"]) + ["--", Name(n), Name(c)], input: m.isEmpty ? nil : Data(m.utf8), or: "The tag could not be made.")
        return .done("The tag “\(n)” is made.")
    }

    // MARK: Putting aside

    public func putAside(_ title: String, _ seen: State) throws -> Outcome {
        let s = try check(seen)
        guard s.head != nil else { throw Trouble("Make a first commit before you put something aside.") }
        guard !s.entries.isEmpty else { return .done("There is nothing to put aside.") }
        let before = try repo.asides().first?.id, files = s.entries.flatMap { [$0.path] + [$0.from].compactMap(\.self) }
        try settingsStay(files)
        try hooksAside(files).act(["stash", "push", "--include-untracked", "-m", Name(title.isEmpty ? "Put aside" : title)], or: "It could not be put aside.")
        return try repo.asides().first?.id == before ? .done("There was nothing to put aside.") : .done("Your work is put aside. Bring it back on the Branches page.")
    }
    public func bringBack(_ a: Aside, _ seen: State) throws -> Outcome {
        let s = try check(seen, clean: true)
        // Quiet, or git starts a “status” of its own at the end, with the filters that have just come
        let args: [Name] = ["stash", "apply", "-q", "--index", Name(a.id)]
        // Its third parent holds the new files. Git stops halfway when one of them is already there
        let new = try repo.commit(Name(a.id + "^3"))
        if let new, let w = Optional(try inTheWay(touched(nil, new))), !w.isEmpty { throw Trouble("New files with these names are already there: \(w.prefix(5).map { "“\($0.text)”" }.joined(separator: ", ")). Move them away first.", .inTheWay) }
        let files = try touched(a.id + "^1", a.id, onto: s.head)
        try clear(files)
        let all = try files + (new.map { try touched(nil, $0) } ?? [])
        try settingsStay(all)
        let w = try hooksAside(all)
        var p = back.new("Brought back “\(a.title)”", Command.words(args))
        (p.branch, p.before, p.target, p.movesBranch) = (s.branch, s.head, new ?? a.id, true)
        try back.keep(p)
        let note = repo.gitDir + "/novrin-way-back"
        try? FileManager.default.createDirectory(atPath: note, withIntermediateDirectories: true)
        try Data("\(a.id) \(s.head ?? "")\n".utf8).write(to: URL(fileURLWithPath: repo.gitDir + Aside.note), options: .atomic)
        func over() { unlink(repo.gitDir + Aside.note) }
        var r = try w.act(args, good: Set(0...127), or: "It could not be brought back.")
        var now = try repo.state()
        var isWhole = true
        if r.status != 0, now.isClean { isWhole = try tree(a.id + "^2") == tree(a.id + "^1"); r = try w.act(["stash", "apply", "-q", Name(a.id)], good: Set(0...127), or: "It could not be brought back."); now = try repo.state() }
        if !now.clashes.isEmpty { try back.finish(&p, .open); return .conflicts("\(now.clashes.count == 1 ? "One file needs" : "\(now.clashes.count) files need") your decision. What was put aside also stays there.") }
        over()
        guard r.status == 0 else { if now.isClean { try? back.forget(p) }; throw Worker.explain(r, "It could not be brought back. It is still put aside.") }
        try back.forget(p)
        // What was chosen for the next commit did not fit any more: the only copy is the one put aside
        guard isWhole else { return .done("Your work is back, but not what was chosen for the next commit. All of it also stays put aside.") }
        try drop(a)
        return .done("Your work is back.")
    }
    private func tree(_ c: String) throws -> Data { try repo.ask(["rev-parse", "--verify", "--end-of-options", Name(c + "^{tree}")], or: "What was put aside cannot be read.") }
    /// Takes it off the list. The number in the list can shift, so the commit is looked up again.
    private func drop(_ a: Aside) throws {
        guard let n = try repo.asides().first(where: { $0.id == a.id })?.number else { return }
        try repo.write(["stash", "drop", "-q", Name("stash@{\(n)}")], or: "It could not be taken off the list.")
        log?(Command(text: "git stash drop stash@{\(n)}", folder: repo.folder, isGood: true))
    }
    public func delete(_ a: Aside) throws -> Outcome {
        try trusted()
        guard try repo.asides().contains(where: { $0.id == a.id }) else { throw Trouble("This is no longer there.", .changed) }
        var p = back.new("Deleted what was put aside: “\(a.title)”", "git stash drop")
        p.gone = [.init(ref: "refs/stash", object: a.id, message: a.title)]
        try back.keep(p)
        try drop(a)
        try back.finish(&p, .done)
        return .done("Deleted. “Way Back” still has it.")
    }

    // MARK: Going on and breaking off

    public func goOn(_ seen: State) throws -> Outcome {
        let s = try check(seen, idle: false)
        guard let o = s.operation else { throw Trouble("There is nothing to finish.") }
        guard s.clashes.isEmpty else { throw Trouble("Some files are still in conflict.") }
        if o.kind == .putBack { try settle(o, s.head); return .done("Your work is back. It also stays put aside; delete it there when you no longer need it.") }
        guard [.rebase, .pick, .revert].contains(o.kind) else { throw Trouble("Finish this with a commit.") }
        // The commits still to come can bring other hooks too
        let files = o.kind == .rebase && o.before != nil ? try touched(s.head, o.before!, replays: [Name(o.before!), "--not", "HEAD"]) : []
        try settingsStay(files)
        let w = try hooksAside(files)
        let r = try w.act([Name(o.kind.git), "--continue"], good: Set(0...127), or: "It could not go on.")
        let now = try repo.state()
        if now.operation == nil { try settle(o, now.head); return .done("“\(o.kind.word)” is finished.\(w.hooksText)") }
        if !now.clashes.isEmpty { return .conflicts("The next commit has a conflict too.") }
        if now.isClean, r.status != 0 {
            try w.act([Name(o.kind.git), "--skip"], good: Set(0...127))
            let end = try repo.state()
            if end.operation == nil { try settle(o, end.head); return .done("“\(o.kind.word)” is finished. A commit that had nothing left in it was passed over.\(w.hooksText)") }
            return .conflicts("The next commit has a conflict too.")
        }
        throw Worker.explain(r, "It could not go on.")
    }
    /// Back to the state before. What the files in conflict look like now is kept.
    public func breakOff(_ seen: State) throws -> Outcome {
        let s = try check(seen, idle: false)
        guard let o = s.operation, ![.mail, .bisect].contains(o.kind) else { throw Trouble("This was not begun here. Finish it in Terminal.") }
        let old = open(o)
        let args: [Name] = o.kind == .putBack ? ["reset", "--hard", "HEAD"] : [Name(o.kind.git), "--abort"]
        var p = back.new("Broke off: \(o.kind.word)", Command.words(args))
        try keepWork(s, &p)
        p.held = []
        try save(&p, copies: s)
        if o.kind == .putBack {
            // The new files it brought are still put aside; as long as they are unchanged they can go
            if let root = repo.root, let new = try repo.commit(Name((o.other ?? "") + "^3")) {
                for n in try repo.ask(["ls-tree", "-r", "-z", "--name-only", Name(new)]).pieces {
                    guard let at = try? Disk.place(root, n), let f = Disk.facts(at), !Disk.isFolder(f), s.entries.contains(where: { $0.path == n && $0.unstaged == .new }) else { continue }
                    p.kept.append(.init(path: n, number: p.kept.count, isThere: true))
                    try back.save(p)
                    try Disk.move(at, back.file(p, p.kept.count - 1))
                }
            }
        }
        try (o.before.map { try hooksAside(touched(s.head, $0)) } ?? self).act(args, or: "It could not be broken off.")
        unlink(repo.gitDir + Aside.note)
        try back.finish(&p, .done)
        if p.kept.isEmpty { try? back.forget(p) }
        let now = try repo.state()
        if let old { if now.head == old.before, now.isClean, now.operation == nil { try? back.forget(old) } else { var q = old; try back.finish(&q, .done, after: now.head) } }
        guard now.operation == nil, now.head == o.before || o.before == nil, now.isClean else { throw Trouble("It is broken off, but not everything is as it was before. Look at the changes; “Way Back” has what was there.") }
        return .done("Broken off. Everything is as it was before.")
    }

    // MARK: Way back

    public func bringBack(_ q: Point, _ seen: State) throws -> Outcome {
        try trusted()
        guard back.points().all.contains(q) else { throw Trouble("This safety point is no longer there.", .changed) }
        let s = try check(seen, idle: false)
        if q.isBroken, q.movesBranch { return try repair(q, s) }
        var text: [String] = []
        for g in q.gone {
            guard g.message != nil || g.ref.bytes.starts(with: "refs/heads/".utf8) || g.ref.bytes.starts(with: "refs/tags/".utf8), try repo.look(["check-ref-format", g.ref]).isGood else { throw Trouble("This safety point is damaged.") }
            if let m = g.message { try repo.write(["stash", "store", "-m", Name(m), Name(g.object)], or: "It could not be brought back."); text.append("It is put aside again, on the Branches page.") } else {
                if try repo.look(["show-ref", "--verify", "--quiet", g.ref]).status == 0 { throw Trouble("There is something with this name again. Rename that first.") }
                try repo.write(["update-ref", "--stdin", "-z"], input: Data("create ".utf8) + Data(g.ref.bytes) + [0] + Data(g.object.utf8) + [0], or: "It could not be brought back.")
                text.append("It is there again.")
            }
        }
        if !q.kept.isEmpty || !q.held.isEmpty { try files(q, s); text.append(q.kept.isEmpty ? "The next commit holds it again." : "The files are as they were.") }
        if q.movesBranch, let to = q.before, let after = q.after {
            if let o = s.operation, o.kind != .bisect { throw Trouble("“\(o.kind.word)” is not finished yet. Finish it or break it off first.") }
            guard s.branch == q.branch, s.head == after else { throw Trouble(s.branch == q.branch ? "There are newer commits. Make a branch at the old state instead." : "Switch to \(q.branch.map { "“\($0.text)”" } ?? "that state") first.") }
            if q.isSoft {
                var p = back.new("Brought back: \(q.title)", "git reset --soft")
                (p.branch, p.before, p.movesBranch, p.isSoft) = (s.branch, s.head, true, true)
                try back.keep(p)
                try act(["reset", "--soft", Name(to), "--"], or: "The branch could not be set back.")
                try back.finish(&p, .done, after: to)
            } else {
                guard s.isClean else { throw Trouble("There is unsaved work in files that Git knows. Commit it or put it aside first.", .needsClean) }
                _ = try moving("Brought back: \(q.title)", ["reset", "--keep", Name(to), "--"], s, from: after, to: to, done: "")
            }
            text.append("The branch is where it was.")
        }
        guard !text.isEmpty else { throw Trouble("Make a branch at the old state instead.") }
        return .done(text.joined(separator: " "))
    }
    private func files(_ q: Point, _ s: State) throws {
        guard let root = repo.root else { return }
        var q = q
        // Broken off before it came to this file: it is still where it was
        if q.isBroken { q.kept = q.kept.filter { k in !(k.isThere && Disk.facts(back.file(q, k.number)) == nil && (try? Disk.place(root, k.path)).flatMap(Disk.facts) != nil) } }
        for k in q.kept where k.isThere { guard Disk.facts(back.file(q, k.number)) != nil else { throw Trouble("The kept copy of “\(k.path.text)” is missing. Nothing was done.") } }
        var p = back.new("Before bringing back: \(q.title)", "(files)")
        for k in q.kept {
            let f = (try? Disk.place(root, k.path)).flatMap(Disk.facts)
            if let f, Disk.isFolder(f) { throw Trouble("There is a folder now where “\(k.path.text)” was. Move it away first.") }
            if f == nil { try free(root, k.path) }
            p.kept.append(.init(path: k.path, number: p.kept.count, isThere: f != nil))
        }
        if !q.held.isEmpty {
            var now: [Name: Point.Held] = [:]
            // mode, number, stage, name
            for l in try repo.ask(["ls-files", "-s", "-z"], or: "Git could not read the next commit.").pieces { let c = l.bytes.split(separator: 9, maxSplits: 1); let w = Name(c[0]).text.split(separator: " "); if w.count == 3, c.count == 2 { now[Name(c[1])] = .init(path: Name(c[1]), mode: String(w[0]), object: String(w[1])) } }
            p.held = q.held.map { now[$0.path] ?? .init(path: $0.path, mode: "0", object: "") }
        }
        try back.keep(p)
        for (k, n) in zip(q.kept, p.kept) {
            let at = try Disk.place(root, k.path, make: k.isThere || n.isThere)
            if n.isThere { try Disk.move(at, back.file(p, n.number)) }
            if k.isThere { try Disk.copy(back.file(q, k.number), at) }
        }
        try hold(q.held)
        try back.finish(&p, .done)
    }
    private func hold(_ h: [Point.Held]) throws {
        guard !h.isEmpty else { return }
        let none = String(repeating: "0", count: repo.emptyTree.count)
        var d = Data()
        for x in h { d.append(contentsOf: "\(x.object.isEmpty ? "0" : x.mode) \(x.object.isEmpty ? none : x.object)\t".utf8); d.append(contentsOf: x.path.bytes); d.append(0) }
        try repo.write(["update-index", "--add", "-z", "--index-info"], input: d, or: "The next commit could not be set back.")
    }
    /// After an action that was broken off in the middle: the known files go back to the commit before, and what the action had just created is moved into a new point.
    private func repair(_ q: Point, _ now: State) throws -> Outcome {
        if q.isSoft {
            // Such an action never touches files, so neither does this
            guard let b = q.before, let h = now.head, now.branch == q.branch else { throw Trouble("The folder is on another branch now. Switch back first.") }
            if h == b { try back.forget(q); return .done("The action had not happened. Everything is as it was.") }
            guard try repo.detail(h).commit.parents == repo.detail(b).commit.parents else { throw Trouble("There are newer commits. Make a branch at the old state instead.") }
            var p = q
            try back.finish(&p, .done, after: h)
            return .done("The action had worked. “Way Back” can undo it now.")
        }
        var s = now
        if s.lock != nil { throw Trouble("Another Git program is working in this repository, or was broken off in the middle.", .locked) }
        if let o = s.operation, ![.bisect, .mail, .putBack].contains(o.kind) { try act([Name(o.kind.git), "--abort"], or: "It could not be broken off."); s = try repo.state() }
        guard let before = q.before else { throw Trouble("Nothing was there before.") }
        guard s.head == before || s.head == q.target else { throw Trouble("There are newer commits, or the folder is on another branch now. Make a branch at the old state instead.") }
        if let b = q.branch, try repo.commit("refs/heads/" + b) != before, !(s.branch == b && s.head == q.target) { throw Trouble("“\(b.text)” has newer commits by now. Nothing was done. Make a branch at the old state instead.") }
        guard let root = repo.root else { return .done("") }
        for k in q.kept {
            if let f = (try? Disk.place(root, k.path)).flatMap(Disk.facts), Disk.isFolder(f) { throw Trouble("There is a folder now where “\(k.path.text)” was. Move it away first.") }
            if k.isThere, Disk.facts(back.file(q, k.number)) == nil { throw Trouble("The kept copy of “\(k.path.text)” is missing. Nothing was done.") }
        }
        let quiet = try hooksAside(touched(s.head, before))
        var p = back.new("Before setting right: \(q.title)", "git reset --hard")
        (p.branch, p.before) = (s.branch, s.head)
        try keepWork(s, &p)
        try save(&p, copies: s)
        if let t = q.target {
            let new = Set(try repo.ask(["diff", "--name-only", "-z", "--no-renames", "--diff-filter=A", "--no-ext-diff", Name(before), Name(t), "--"]).pieces)
            for e in s.entries where e.unstaged == .new && new.contains(e.path) {
                p.kept.append(.init(path: e.path, number: p.kept.count, isThere: true))
                try back.save(p)
                try Disk.move(Disk.place(root, e.path), back.file(p, p.kept.count - 1))
            }
        }
        // What stands in the place of a kept file and is in no commit
        for k in q.kept where !p.kept.contains(where: { $0.path == k.path }) {
            guard let at = try? Disk.place(root, k.path), Disk.facts(at) != nil else { continue }
            p.kept.append(.init(path: k.path, number: p.kept.count, isThere: true))
            try back.save(p)
            try Disk.move(at, back.file(p, p.kept.count - 1))
        }
        // On no branch before: then none may be moved now
        if s.branch != q.branch { try quiet.act(q.branch.map { ["symbolic-ref", "HEAD", "refs/heads/" + $0] } ?? ["update-ref", "--no-deref", "HEAD", Name(before)]) }
        try quiet.act(["reset", "--hard", Name(before), "--"], or: "The files could not be set back.")
        unlink(repo.gitDir + Aside.note)
        // Unsaved work that was there before a switch
        for k in q.kept {
            let at = try Disk.place(root, k.path, make: true)
            if Disk.facts(at) != nil { _ = Disk.with(at, unlink) }
            if k.isThere { try Disk.copy(back.file(q, k.number), at) }
        }
        try hold(q.held)
        try back.finish(&p, .done)
        var done = q
        try back.finish(&done, .done, after: before)
        return .done("Everything is as it was before the action that was broken off.")
    }
    public func forget(_ p: [Point]) throws { try trusted(); for x in p { try back.forget(x) } }
    /// Takes away a lock that a broken-off git left behind. Only after a question.
    public func unlock(_ seen: Date) throws {
        let f = repo.gitDir + "/index.lock"
        guard let s = Disk.facts(Name(f)) else { return }
        guard Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec)) == seen, Date.now.timeIntervalSince(seen) > 30 else { throw Trouble("The lock is new. Another Git program is working right now; wait for it.", .locked) }
        guard unlink(f) == 0 else { throw Disk.failure(Name(f)) }
    }

    // MARK: The name on commits

    public func setName(_ name: String, _ mail: String, everywhere: Bool) throws {
        for (k, v) in [("user.name", name), ("user.email", mail)] { try act(["config", everywhere ? "--global" : "--local", Name(k), Name(v)], or: "The name could not be stored.") }
    }
}
extension Repo {
    public func identity() throws -> (name: String, mail: String) {
        func get(_ k: Name) throws -> String { let r = try look(["config", "--get", k]); return r.isGood ? Plain.text(r.out.line) : "" }
        return (try get("user.name"), try get("user.email"))
    }
}
