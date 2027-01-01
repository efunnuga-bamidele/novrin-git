import Foundation
import Testing
@testable import GitCore

@Suite struct WorkTests {
    /// Two branches that went apart: `main` and `side`, both changed `f`; each has a file of its own.
    static func apart(_ b: Bench, clash: Bool, _ name: String = "r") throws -> Box {
        let r = try b.make(name), t = (1...20).map { "line \($0)\n" }.joined()
        try r.commit("start", ["f": t, "both": "x\n"])
        try r.git("switch", "-q", "-c", "side"); try r.commit("side 1", ["f": t.replacingOccurrences(of: "line 3\n", with: "side 3\n"), "s": "s\n"]); try r.commit("side 2", ["s": "s2\n"])
        try r.git("switch", "-q", "main"); try r.commit("main 1", ["f": t.replacingOccurrences(of: clash ? "line 3\n" : "line 15\n", with: "main\n"), "m": "m\n"])
        return r
    }
    /// Git runs filters already for looking. Whatever changed since the yes, no look may start them.
    /// A folder that may be entered but not listed looks empty, and git still runs what is in it.
    @Test(arguments: [false, true]) func hooksInAFolderThatCannotBeListedAreAskedFor(isOwnPlace: Bool) throws {
        let r = try Bench().make(); try r.commit("one", ["f.txt": "1\n"])
        let trace = r.path + "/.git/trace", folder = isOwnPlace ? r.path + "/.git/own" : r.path + "/.git/hooks"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        #expect(try Programs(r.repo).fingerprint == "none")
        if isOwnPlace { try r.git("config", "core.hooksPath", Name(folder)) }
        try Data("#!/bin/sh\ntouch '\(trace)'\n".utf8).write(to: URL(fileURLWithPath: folder + "/pre-commit")); chmod(folder + "/pre-commit", 0o755)
        chmod(folder, 0o311); defer { chmod(folder, 0o755) }
        let seen = try Programs(r.repo)
        #expect(seen.fingerprint != "none" && seen.items.count == (isOwnPlace ? 3 : 2), "\(seen.items)")
        // Without a yes nothing is done, and the hook does not run
        try r.write("f.txt", "2\n"); try r.git("add", "f.txt")
        let w = Worker(try r.repo, trusted: "none"), now = try r.state
        #expect(throws: Trouble.self) { _ = try w.commit("x", now) }
        #expect(!FileManager.default.fileExists(atPath: trace))
        // What is changed in it later needs a new yes
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: URL(fileURLWithPath: folder + "/pre-commit"))
        #expect(try Programs(r.repo).fingerprint != seen.fingerprint)
        #expect(!FileManager.default.fileExists(atPath: trace))
    }

    @Test(arguments: ["put in", "take out", "commit", "throw away", "switch", "merge"]) func noLookRunsANewFilter(_ what: String) throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["f.txt": "1", "g.txt": "1", ".gitattributes": "*.txt filter=x\n"])
        try r.git("switch", "-q", "-c", "side"); try r.commit("side", ["g.txt": "2"]); try r.git("switch", "-q", "main"); try r.commit("more", ["h": "1"])
        if what != "merge" { try r.write("f.txt", "2") }
        if what == "take out" || what == "commit" { try r.git("add", "f.txt") }
        let w = try r.worker, seen = try r.state, e = seen.entries, side = try r.branch("side")
        try r.git("config", "filter.x.clean", "touch '\(b.base)/RAN'; cat")
        if what != "merge" { try r.write("f.txt", "3") }
        #expect(throws: Trouble.self) {
            switch what {
            case "put in": try w.putIn(e)
            case "take out": try w.takeOut(e)
            case "commit": _ = try w.commit("x", seen)
            case "throw away": _ = try w.throwAway(e)
            case "switch": _ = try w.go(.branch(side), seen)
            default: _ = try w.merge(side, seen)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: b.base + "/RAN"))
    }
    @Test func aFolderInThePlaceOfADeletedFile() throws {
        let r = try Bench().make()
        try r.commit("one", ["config": "1"]); try r.remove("config"); try r.write("config/secret", "s")
        try r.worker.putIn([try #require(try r.state.entries.first { $0.path == Name("config") })])
        #expect(try r.git("diff", "--cached", "--name-status") == "D\tconfig\n")
    }
    @Test func namesThatGitMisreads() throws {
        let r = try Bench().make()
        try r.commit("one", ["f": "1"]); try r.git("update-ref", "refs/heads/-d", "HEAD")
        let b = try r.branch("-d")
        #expect(throws: Trouble.self) { _ = try r.worker.go(.branch(b), r.state) }
        #expect(try r.git("symbolic-ref", "HEAD") == "refs/heads/main\n")
    }
    @Test func trustIsAskedAgain() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["f": "1"])
        #expect(try Programs(r.repo).items.isEmpty)
        let w = try r.worker
        try r.hook("pre-commit", "touch ../RAN")
        try r.write("f", "2")
        trouble(.untrusted) { try w.putIn([r.entry("f")]) }
        trouble(.untrusted) { _ = try w.throwAway([r.entry("f")]) }
        trouble(.untrusted) { _ = try w.newBranch("x", at: r.head) }
        #expect(r.read("f") == "2" && !FileManager.default.fileExists(atPath: b.base + "/RAN"))
        try r.worker.putIn([r.entry("f")]); _ = try r.worker.commit("two", r.state)
        #expect(FileManager.default.fileExists(atPath: b.base + "/RAN"))
        // Hooks in a folder of the repository
        let f1 = try Programs(r.repo).fingerprint
        try r.git("config", "core.hooksPath", "tools"); try r.write("tools/pre-push", "x"); chmod(r.path + "/tools/pre-push", 0o755)
        let f2 = try Programs(r.repo).fingerprint
        try r.write("tools/pre-push", "y"); chmod(r.path + "/tools/pre-push", 0o755)
        let f3 = try Programs(r.repo).fingerprint
        #expect(Set([f1, f2, f3]).count == 3)
    }
    @Test func commitsOnlyWhatWasShown() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["a": "1\n", "b": "1\n"])
        try r.write("a", "2\n"); try r.write("b", "2\n")
        try r.worker.putIn([r.entry("a")])
        let seen = try r.state, h = try r.head
        try r.git("add", "b")
        trouble(.changed) { _ = try r.worker.commit("two", seen) }
        try r.git("reset", "-q", "b"); try r.write("a", "3\n"); try r.git("add", "a")
        trouble(.changed) { _ = try r.worker.commit("two", seen) }
        try r.write("a", "2\n"); try r.git("add", "a"); try r.git("switch", "-q", "-c", "elsewhere")
        trouble(.changed) { _ = try r.worker.commit("two", seen) }
        try r.git("switch", "-q", "main")
        #expect(try r.head == h)
        trouble { _ = try r.worker.commit("  \n", r.state) }
        _ = try r.worker.commit("two", seen)
        #expect(try r.git("show", "--format=%s", "--name-only") == "two\n\na\n")
        // Correcting it, and back
        let two = try r.head
        try r.worker.putIn([r.entry("b")])
        _ = try r.worker.commit("two, better", r.state, amend: true)
        #expect(try r.git("log", "--format=%s") == "two, better\none\n")
        let p = try #require(try r.points.first)
        #expect(p.stage == .done && p.before == two)
        _ = try r.worker.bringBack(p, r.state)
        #expect(try r.head == two && r.state.staged.map(\.path) == ["b"] && r.read("b") == "2\n")
    }
    @Test func hooksThatRefuse() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["a": "1\n"]); try r.write("a", "2\n")
        try r.hook("pre-commit", "echo 'not today' >&2; exit 1")
        try r.worker.putIn([r.entry("a")])
        let was = try r.print
        do { _ = try r.worker.commit("two", r.state); Issue.record("refused") } catch let t as Trouble { #expect(t.details.contains("not today")) }
        do { _ = try r.worker.commit("two", r.state, amend: true); Issue.record("refused") } catch {}
        #expect(try r.print == was && r.points.isEmpty)
        // One that leaves a program behind does not hang the app
        try r.hook("pre-commit", "sleep 30 &\nexit 0")
        let t = Date.now
        _ = try r.worker.commit("two", r.state)
        #expect(Date.now.timeIntervalSince(t) < 20)
        // One that hangs can be stopped
        try r.hook("pre-commit", "sleep 60"); try r.write("a", "3\n"); try r.worker.putIn([r.entry("a")])
        var w = try r.worker
        let s = Stop(), h = try r.head
        w.stop = s
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { s.now() }
        let seen = try r.state
        trouble(.stopped) { _ = try w.commit("three", seen) }
        #expect(try r.head == h && !r.has(".git/index.lock"))
    }
    @Test func namelessCommitsAreNotMade() throws {
        let b = try Bench("[init]\n\tdefaultBranch = main\n"), r = try b.make()
        try r.write("a", "1"); try r.worker.putIn([r.entry("a")])
        trouble(.noName) { _ = try r.worker.commit("one", r.state) }
        try r.worker.setName("Ada", "ada@example.invalid", everywhere: false)
        _ = try r.worker.commit("one", r.state)
        #expect(try r.git("log", "--format=%an %ae") == "Ada ada@example.invalid\n")
        #expect(try String(contentsOfFile: b.base + "/home/.gitconfig", encoding: .utf8).contains("Ada") == false)
    }
    @Test func signing() throws {
        let b = try Bench(), r = try b.make()
        try r.git("config", "commit.gpgSign", "true"); try r.git("config", "gpg.program", "/usr/bin/false")
        try r.write("a", "1"); try r.worker.putIn([r.entry("a")])
        do { _ = try r.worker.commit("one", r.state); Issue.record("refused") } catch let t as Trouble { #expect(t.text.contains("signed")) }
        #expect(try r.state.head == nil)
    }
    @Test func versionsOnlyInTheIndex() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["a": "1\n"])
        try r.write("a", "staged\n"); try r.worker.putIn([r.entry("a")]); try r.write("a", "later\n")
        try r.worker.takeOut([r.entry("a")])
        #expect(try r.state.staged.isEmpty)
        let p = try #require(try r.points.first)
        try r.git("gc", "-q", "--prune=now")
        _ = try r.worker.bringBack(p, r.state)
        #expect(try r.git("show", ":a") == "staged\n" && r.read("a") == "later\n")
        try r.worker.putIn([r.entry("a")])
        #expect(try r.points.count == 3)
        // Forgetting really removes
        try r.worker.forget(r.points)
        #expect(try r.points.isEmpty && r.git("for-each-ref", "refs/novrin").isEmpty)
    }
    @Test func throwingAwayAndBack() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["a": "1\n", "d/b": "1\n", "gone": "1\n", "x": "1\n"])
        try r.write("a", "2\n"); try r.write("d/b", "2\n"); try r.remove("gone"); try r.write("new\n1", "n"); try r.write("deep/er/n", "n"); chmod(r.path + "/x", 0o755)
        try r.write("a", "staged\n"); try r.worker.putIn([r.entry("a")]); try r.write("a", "2\n")
        let was = try r.print
        _ = try r.worker.throwAway(r.state.unstaged)
        #expect(try r.state.unstaged.isEmpty && r.read("a") == "staged\n" && r.read("gone") == "1\n" && !r.has("new\n1") && r.read("d/b") == "1\n")
        let p = try #require(try r.points.first)
        #expect(p.kept.count == 6)
        // Something new at the same place is kept too
        try r.write("d/b", "newer\n")
        _ = try r.worker.bringBack(p, r.state)
        #expect(try r.print == was)
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(r.read("d/b") == "newer\n" && r.read("gone") == "1\n" && !r.has("new\n1"))
        // Changed after the page was read
        try r.write("a", "z\n"); let e = try r.entry("a"); try r.git("add", "a"); try r.write("a", "y\n")
        trouble(.changed) { _ = try r.worker.throwAway([e]) }
        #expect(r.read("a") == "y\n")
        // Lines
        try r.git("commit", "-qam", "x"); try r.write("a", "0\ny\nlast\n")
        let q = try r.repo.patch(.unstaged("a")), n = try #require(q.lines.firstIndex { $0.kind == .new })
        chmod(r.path + "/a", 0o600)
        _ = try r.worker.throwAway(q, [n], of: r.entry("a"))
        #expect(r.read("a")?.split(separator: "\n").count == q.lines.count - 1 && Disk.facts(Name(r.path + "/a"))!.st_mode & 0o777 == 0o600)
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(r.read("a") == "0\ny\nlast\n")
    }
    @Test func placesOutsideAreNeverWritten() throws {
        let b = try Bench(), r = try b.make(), out = b.base + "/outside"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: URL(fileURLWithPath: out + "/f"))
        try r.commit("one", ["d/f": "1\n"])
        try r.remove("d"); symlink(out, r.path + "/d")
        // d/f is gone, and d is a link to somewhere else
        let e = try #require(try r.state.entries.first { $0.path == "d/f" })
        trouble { _ = try r.worker.throwAway([e]) }
        #expect(try String(contentsOfFile: out + "/f", encoding: .utf8) == "mine")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: r.path + "/d")) == out)
        for bad in ["../f", "/f", "a/../../f", ".git/config", "d/f", "", "a//b", ".GIT/x"] { trouble { _ = try Disk.place(r.path, Name(bad), make: true) } }
        // A safety point made by a stranger
        var p = WayBack(try r.repo).new("evil", "x")
        p.kept = [.init(path: "../outside/f", number: 0, isThere: true)]
        try WayBack(try r.repo).save(p)
        try Data("evil".utf8).write(to: URL(fileURLWithPath: r.path + "/.git/novrin-way-back/\(p.id)/f/0"))
        trouble { _ = try r.worker.bringBack(p, r.state) }
        #expect(try String(contentsOfFile: out + "/f", encoding: .utf8) == "mine")
    }
    @Test func ignoredFilesAreNotOverwritten() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", [".gitignore": "secret\nbuild/\n"])
        try r.git("switch", "-q", "-c", "side"); try r.write("secret", "theirs"); try r.write("build", "a file\n"); try r.git("add", "-f", "."); try r.git("commit", "-qm", "adds them")
        try r.git("switch", "-q", "main"); try r.write("secret", "mine")
        let side = try r.branch("side"), c = Commit(id: side.commit, parents: [try r.head], person: "", mail: "", date: .now, title: "adds")
        for go in [{ _ = try r.worker.go(.branch(side), r.state) }, { _ = try r.worker.merge(side, r.state) }, { _ = try r.worker.rebase(onto: side, r.state) }, { _ = try r.worker.takeOver(c, r.state) }] as [() throws -> Void] { trouble(.inTheWay, go) }
        #expect(r.read("secret") == "mine")
        try r.remove("secret"); try r.write("build/out/x", "mine")
        trouble(.inTheWay) { _ = try r.worker.go(.branch(side), r.state) }
        #expect(r.read("build/out/x") == "mine")
        try r.remove("build")
        _ = try r.worker.go(.branch(side), r.state)
        #expect(r.read("secret") == "theirs")
        // Capital letters only: that is the same file
        try r.git("mv", "-f", "secret", "Secret"); try r.git("commit", "-qm", "caps")
        _ = try r.worker.go(.commit(side.commit), r.state)
    }
    @Test func switching() throws {
        let b = try Bench(), r = try Self.apart(b, clash: true)
        try r.write("f", "unsaved\n"); try r.write("m", "m2\n"); try r.worker.putIn([r.entry("m")])
        let was = try r.print
        trouble { _ = try r.worker.go(.branch(r.branch("side")), r.state) }
        #expect(try r.print == was && r.points.isEmpty)
        try r.git("checkout", "-q", "f")
        // Unsaved work that is not in the way comes along
        try r.write("both", "unsaved\n")
        _ = try r.worker.putAside("mine", r.state)
        #expect(try r.state.entries.isEmpty)
        try r.write("both", "unsaved\n")
        _ = try r.worker.go(.new("topic", at: r.head), r.state)
        _ = try r.worker.go(.branch(r.branch("side")), r.state)
        #expect(try r.read("both") == "unsaved\n" && r.state.branch == "side" && r.points.isEmpty)
        try r.git("checkout", "-q", "both")
        // Commits on no branch are kept when leaving
        _ = try r.worker.go(.commit(r.head), r.state)
        let loose = try r.commit("loose", ["l": "l"])
        #expect(try r.worker.go(.branch(r.branch("main")), r.state).text.contains("Way Back"))
        #expect(try r.points.first?.commit == loose && r.points.first?.promise == nil)
        try r.git("reflog", "expire", "--expire=now", "--all"); try r.git("gc", "-q", "--prune=now")
        _ = try r.worker.newBranch("saved", at: loose)
        trouble { _ = try r.worker.newBranch("saved", at: loose) }
        trouble { _ = try r.worker.newBranch("a b", at: loose) }
        trouble { _ = try r.worker.newBranch("-x", at: loose) }
        // Deleting names what only it has
        #expect(try r.repo.onlyIn("refs/heads/side").isEmpty)
        #expect(try r.repo.onlyIn("refs/heads/saved").map(\.title) == ["loose"])
        let side = try r.branch("saved")
        _ = try r.worker.delete(side)
        try r.git("reflog", "expire", "--expire=now", "--all"); try r.git("gc", "-q", "--prune=now")
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.branch("saved").commit == loose)
        _ = try r.worker.rename(r.branch("side"), "Side")
        #expect(try r.repo.refs().here.contains { $0.name == "Side" })
        trouble { _ = try r.worker.rename(r.branch("saved"), "main") }
        trouble { _ = try r.worker.delete(r.branch("main")) }
        #expect(try r.git("branch").contains("* main"))
        _ = try r.worker.newTag("v1", at: r.head, message: "the first\none"); _ = try r.worker.newTag("light", at: r.head, message: "")
        let t = try r.branch("v1")
        #expect(t.object != t.commit)
        _ = try r.worker.delete(t); _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.branch("v1").object == t.object)
        #expect(try r.isWhole)
    }
    @Test func mergeAndBack() throws {
        let b = try Bench(), r = try Self.apart(b, clash: false), was = try r.print
        try r.write("f", "dirty"); trouble(.needsClean) { _ = try r.worker.merge(r.branch("side"), r.state) }; try r.git("checkout", "-q", "f")
        _ = try r.worker.merge(r.branch("side"), r.state)
        #expect(r.has("s") && r.read("f")!.contains("side 3") && r.read("f")!.contains("main"))
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.print == was)
        // And that can be undone as well
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(r.has("s"))
        #expect(try r.worker.merge(r.branch("side"), r.state).text.contains("nothing to do"))
        // With newer commits only a branch can be made
        let p = try #require(try r.points.last)
        try r.commit("newer", ["n": "n"])
        trouble { _ = try r.worker.bringBack(p, r.state) }
        // Two histories with nothing in common
        try r.git("switch", "-q", "--orphan", "alone"); try r.commit("alone", ["z": "z"])
        trouble { _ = try r.worker.merge(r.branch("main"), r.state) }
    }
    @Test(arguments: ["merge", "rebase", "pick", "revert", "aside"]) func breakingOffIsExact(_ what: String) throws {
        let b = try Bench(), r = try Self.apart(b, clash: true)
        try r.write("untracked", "u")
        if what == "aside" { try r.git("stash", "list"); try r.write("f", "aside\n"); try r.write("brought", "new\n"); _ = try r.worker.putAside("x", r.state); try r.commit("other", ["f": "other\n"]) }
        let was = try r.print, stashes = try r.git("stash", "list")
        let side = try r.branch("side")
        let o: Outcome = switch what {
        case "merge": try r.worker.merge(side, r.state)
        case "rebase": try r.worker.rebase(onto: side, r.state)
        case "pick": try r.worker.takeOver(r.repo.detail(r.git("rev-parse", "side~1").trimmingCharacters(in: .newlines)).commit, r.state)
        case "revert": try { let one = try r.commit("change", ["f": "a\n"]); try r.commit("again", ["f": "b\n"]); return try r.worker.undo(r.repo.detail(one).commit, r.state) }()
        default: try r.worker.bringBack(#require(try r.repo.refs().aside.first), r.state)
        }
        guard case .conflicts = o else { Issue.record("\(what): \(o)"); return }
        let s = try r.state
        #expect(s.clashes.map(\.path) == ["f"] && s.operation != nil, "\(what)")
        #expect(s.operation?.kind == [.merge, .rebase, .pick, .revert, .putBack][["merge", "rebase", "pick", "revert", "aside"].firstIndex(of: what)!])
        if what == "aside" { #expect(r.read("brought") == "new\n") }
        trouble { _ = try r.worker.go(.branch(side), s) }
        try r.write("f", "half solved\n")
        let before = what == "revert" ? nil : was
        _ = try r.worker.breakOff(r.state)
        if let before { #expect(try r.print == before, "\(what)") }
        #expect(try r.state.operation == nil && r.state.isClean && r.git("stash", "list") == stashes)
        // The half solved file is still there
        let p = try #require(try r.points.first)
        #expect(p.title.hasPrefix("Broke off"))
        _ = try r.worker.bringBack(p, r.state)
        #expect(r.read("f") == "half solved\n")
    }
    @Test func rebase() throws {
        let b = try Bench(), r = try Self.apart(b, clash: false), was = try r.print
        try r.commit("main 2", ["m": "m2\n"])
        let h = try r.head, seen = try r.state
        #expect(try r.worker.moves(onto: r.branch("side")).mine.count == 2)
        // Settings that would do more than was asked
        try r.git("branch", "stacked", "main~1"); let stacked = try r.branch("stacked").commit
        try r.git("config", "rebase.updateRefs", "true"); try r.git("config", "rebase.autoStash", "true")
        _ = try r.worker.rebase(onto: r.branch("side"), seen)
        #expect(try r.git("log", "--format=%s") == "main 2\nmain 1\nside 2\nside 1\nstart\n")
        #expect(try r.branch("stacked").commit == stacked)
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.head == h)
        try r.git("merge", "-q", "--no-edit", "side")
        try r.git("switch", "-q", "side"); try r.commit("side 3", ["s": "3"]); try r.git("switch", "-q", "main")
        trouble { _ = try r.worker.rebase(onto: r.branch("side"), r.state) }
        _ = was
    }
    @Test func rebaseThroughConflicts() throws {
        let b = try Bench(), r = try Self.apart(b, clash: true)
        try r.commit("main 2", ["f": r.read("f")!.replacingOccurrences(of: "main\n", with: "main two\n")])
        let h = try r.head
        guard case .conflicts = try r.worker.rebase(onto: r.branch("side"), r.state) else { Issue.record("conflict"); return }
        var o = try #require(try r.state.operation)
        #expect(o.here.contains("side") && o.there.contains("your") && o.steps == 2 && o.message == "main")
        trouble { _ = try r.worker.goOn(r.state) }
        let c = try r.repo.conflict(#require(try r.state.clashes.first))
        #expect(c.blocks == 1 && !c.isTouched)
        try r.worker.write(#require(c.result([.there])), for: c)
        _ = try r.worker.solve("f")
        _ = try r.worker.goOn(r.state)
        o = try r.state.operation ?? o
        if try r.state.operation != nil {
            let c = try r.repo.conflict(#require(try r.state.clashes.first))
            try r.worker.write(#require(c.result([.there])), for: c); _ = try r.worker.solve("f"); _ = try r.worker.goOn(r.state)
        }
        #expect(try r.state.operation == nil && r.git("log", "--format=%s", "-3") == "main 2\nmain 1\nside 2\n")
        let p = try #require(try r.points.first { $0.movesBranch })
        #expect(p.stage == .done && p.before == h)
        _ = try r.worker.bringBack(p, r.state)
        #expect(try r.head == h && r.state.isClean)
    }
    @Test func pickAndRevert() throws {
        let b = try Bench(), r = try Self.apart(b, clash: false)
        let c = try r.repo.detail(r.git("rev-parse", "side~1").trimmingCharacters(in: .newlines)).commit
        _ = try r.worker.takeOver(c, r.state)
        #expect(r.read("s") == "s\n")
        #expect(try r.worker.takeOver(c, r.state).text.contains("nothing to do"))
        #expect(try r.state.operation == nil)
        _ = try r.worker.undo(r.repo.detail(r.head).commit, r.state)
        #expect(!r.has("s"))
        #expect(try r.git("log", "-1", "--format=%s").hasPrefix("Revert"))
        // The very first commit
        let e = try b.make("e"), first = try e.commit("first", ["a": "1"])
        _ = try e.worker.undo(e.repo.detail(first).commit, e.state)
        #expect(!e.has("a"))
    }
    @Test func aside() throws {
        let b = try Bench(), r = try b.make()
        try r.write("a", "1"); trouble { _ = try r.worker.putAside("x", r.state) }
        try r.commit("one", ["a": "1\n", "b": "1\n"])
        try r.write("a", "2\n"); try r.worker.putIn([r.entry("a")]); try r.write("b", "2\n"); try r.write("n", "new\n")
        let was = try r.print
        _ = try r.worker.putAside("my work", r.state)
        #expect(try r.state.entries == [])
        #expect(try r.repo.refs().aside.map(\.title) == ["On main: my work"])
        // A new file with the same name
        try r.write("n", "other\n")
        trouble(.inTheWay) { _ = try r.worker.bringBack(#require(try r.repo.refs().aside.first), r.state) }
        #expect(try r.read("n") == "other\n" && r.state.entries.count == 1)
        try r.remove("n")
        _ = try r.worker.bringBack(#require(try r.repo.refs().aside.first), r.state)
        #expect(try r.print == was && r.repo.refs().aside.isEmpty)
        // Two of them, the older one deleted and brought back
        _ = try r.worker.putAside("first", r.state); try r.write("a", "9\n"); _ = try r.worker.putAside("second", r.state)
        let old = try #require(try r.repo.refs().aside.last)
        _ = try r.worker.delete(old)
        #expect(try r.repo.refs().aside.map(\.title).joined().contains("second") && r.repo.refs().aside.count == 1)
        try r.git("gc", "-q", "--prune=now")
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.repo.refs().aside.count == 2)
    }
    @Test func filesOfLFSWithoutTheProgram() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", [".gitattributes": "*.psd filter=lfs diff=lfs merge=lfs -text\n"])
        try r.write("big.psd", "x")
        trouble { try r.worker.putIn([r.entry("big.psd")]) }
        #expect(try r.state.staged.isEmpty)
        try r.git("config", "filter.up.clean", "tr a-z A-Z"); try r.git("config", "filter.up.smudge", "tr A-Z a-z"); try r.write(".gitattributes", "*.up filter=up\n"); try r.write("x.up", "abc")
        try r.worker.putIn([r.entry("x.up"), r.entry(".gitattributes")])
        #expect(try r.git("show", ":x.up") == "ABC")
        #expect(try r.repo.patch(.staged("x.up", from: nil)).whole == .filter)
        _ = try r.worker.commit("up", r.state)
        // Trusted: clean. Not trusted: said so
        #expect(try r.state.entries.filter { $0.path == "x.up" }.isEmpty)
        #expect(try r.repo.state().filtersAreOff)
    }

    @Test(arguments: [false, true]) func manyFilesGoTheSameWay(_ isUnborn: Bool) throws {
        var seen: [[String]] = []
        for many in [1_000, 1] {
            let b = try Bench(), r = try b.make()
            if !isUnborn { try r.commit("one", ["same": "s\n", "changed": "1\n", "gone": "g\n", "folder/in": "i\n", "file": "f\n", "moved": "a longer text\nto find again\n", "[a]*": "x\n", "ä\nb": "y\n"]) }
            for n in ["changed", "[a]*", "ä\nb", "new/one", "-n", ":(top)x", "a"] { try r.write(n, "now \(n)\n") }
            if !isUnborn {
                try r.remove("gone"); try r.remove("folder"); try r.write("folder", "a file now\n"); try r.remove("file"); try r.write("file/in", "a folder now\n"); try r.remove("moved"); try r.write("moved2", "a longer text\nto find again\n")
            }
            chmod(r.path + "/changed", 0o755)
            var w = try r.worker; w.many = many
            let before = try r.git("ls-files", "-s")
            try w.putIn(r.state.entries)
            let put = try r.git("ls-files", "-s")
            #expect(try r.state.unstaged.isEmpty && put != before)
            try w.takeOut(r.state.staged)
            #expect(try r.git("ls-files", "-s") == before && r.state.staged.isEmpty)
            try w.putIn(r.state.entries)
            #expect(try r.git("ls-files", "-s") == put && r.isWhole)
            seen.append(try r.print.filter { !$0.contains("refs/heads") && $0.count != 41 })
        }
        #expect(seen[0] == seen[1])
    }
    @Test func searchForAFile() throws {
        let b = try Bench(), r = try b.make()
        let one = try r.commit("one", ["src/Garden.txt": "1\n", "Ä b/c": "1\n"]), two = try r.commit("two", ["other": "1\n"]), three = try r.commit("three", ["src/garden.txt.bak": "1\n"])
        try r.git("commit", "-q", "--allow-empty", "-m", "nothing"); try r.remove("src/Garden.txt"); let five = try r.commit("five")
        func find(_ t: String, _ most: Int = 100) throws -> [String] { var q = Search(), o: [String] = []; q.file = t; try r.repo.history(q, most: most) { o += $0.map(\.id); return true }; return o }
        #expect(try find("GARDEN.t") == [five, three, one]); #expect(try find("src/g") == [five, three, one]); #expect(try find("ther") == [two])
        #expect(try find("ä B/") == [one]); #expect(try find("*") == []); #expect(try find("garden", 2) == [five, three]); #expect(try find("one") == [])
    }
}

/// What the window looks at between two readings uses only the filters that stood there when the user's yes was held against them.
@Suite struct FilterTests {
    private func bench(_ b: Bench) throws -> Box {
        let r = try b.make()
        try r.git("config", "filter.x.clean", "tr a-z A-Z")
        try r.commit("one", ["f.txt": "one\n", ".gitattributes": "*.txt filter=x\n"])
        try r.write("f.txt", "two\n")
        return r
    }
    private func agreed(_ r: Box) throws -> Repo { var x = try r.repo; x.use(try Programs(x)); return x }

    @Test func theAgreedFilterIsUsed() throws {
        let r = try bench(Bench()), repo = try agreed(r)
        #expect(try repo.raw(.unstaged("f.txt")).text.contains("+TWO"))
        #expect(try repo.state().filtersAreOff == false)
    }
    @Test(arguments: ["changed", "second", "process", "new"]) func noPageRunsAnother(_ what: String) throws {
        let b = try Bench(), r = try bench(b), repo = try agreed(r), bad = "touch '\(b.base)/RAN'; cat"
        switch what {
        case "changed": try r.git("config", "filter.x.clean", Name(bad))
        case "second": try r.git("config", "--add", "filter.x.clean", Name(bad))
        case "process": try r.git("config", "filter.x.process", Name(bad))
        default: try r.git("config", "filter.y.clean", Name(bad)); try r.write(".gitattributes", "*.txt filter=y\n")
        }
        _ = try? repo.raw(.unstaged("f.txt")); _ = try? repo.raw(.between(r.head, nil, "f.txt", from: nil)); _ = try? repo.blame("f.txt"); _ = try? repo.state()
        #expect(!FileManager.default.fileExists(atPath: b.base + "/RAN"))
    }
    @Test func solvingAConflictRunsNone() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["f.txt": "1\n", "g.txt": "1\n", ".gitattributes": "*.txt filter=x\n"])
        try r.git("switch", "-q", "-c", "side"); try r.commit("side", ["f.txt": "2\n"])
        try r.git("switch", "-q", "main"); try r.commit("main", ["f.txt": "3\n"])
        _ = try r.worker.merge(r.branch("side"), r.state)
        let w = try r.worker
        try r.git("config", "filter.x.clean", Name("touch '\(b.base)/RAN'; cat")); try r.write("f.txt", "4\n"); try r.write("g.txt", "4\n")
        #expect(throws: Trouble.self) { _ = try w.solve("f.txt") }
        #expect(!FileManager.default.fileExists(atPath: b.base + "/RAN"))
    }
}

/// Git compares bytes. To Swift a dot and an accent behind it are one character, and no dot any more.
@Suite struct HiddenNameTests {
    static let odd = "\u{301}x"
    private func ran(_ b: Bench) -> Bool { FileManager.default.fileExists(atPath: b.base + "/RAN") }

    @Test func aFilterIsSeen() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["f.txt": "1\n", ".gitattributes": "*.txt filter=\(Self.odd)\n"])
        try r.git("config", Name("filter.\(Self.odd).clean"), Name("touch '\(b.base)/RAN'; cat")); try r.write("f.txt", "2\n")
        #expect(try Programs(r.repo).fingerprint != "none")
        _ = try? r.repo.state(); _ = try? r.repo.raw(.unstaged("f.txt"))
        #expect(!ran(b))
    }
    @Test(arguments: ["hook.\(odd).command", "merge.\(odd).driver", "diff.\(odd).textconv", "remote.\(odd).vcs", "remote.\(odd).uploadpack", "credential.https://\(odd).helper", "lfs.customtransfer.\(odd).path", "includeIf.\(odd).path", "submodule.\(odd).update"]) func aProgramIsSeen(_ key: String) throws {
        let r = try Bench().make()
        try r.git("config", Name(key), key.hasSuffix("update") ? "!\u{301}ls" : "ls")
        #expect(try Programs(r.repo).fingerprint != "none")
    }
    /// Two names that look and compare the same in Swift are two hooks for git.
    @Test func bothHooksAreKnown() throws {
        let r = try Bench().make()
// Written by hand: on a Mac git itself joins such letters on its command line
        try r.write(".git/config", (r.read(".git/config") ?? "") + ["\u{E9}", "e\u{301}", Self.odd].map { "[hook \"\($0)\"]\n\tcommand = a\n" }.joined())
        #expect(try Programs.ways(r.repo).names.count == 3)
    }
    /// The folder of the hooks lies in the project, behind such a name, and another branch brings another hook.
    @Test func aHookOfAnotherBranchStaysOut() throws {
        let b = try Bench(), r = try b.make(), hook = "\(Self.odd)/post-checkout"
        try r.write(hook, "#!/bin/sh\ntrue\n"); chmod(r.path + "/" + hook, 0o755); try r.commit("one", ["f": "1"])
        try r.git("switch", "-q", "-c", "side"); try r.commit("side", [hook: "#!/bin/sh\ntouch '\(b.base)/RAN'\n"]); try r.git("switch", "-q", "main")
        try r.git("config", "core.hooksPath", Name(Self.odd))
        _ = try r.worker.go(.branch(r.branch("side")), r.state)
        #expect(!ran(b))
    }
    /// Git knows more ways to write a path than “~/”.
    @Test(arguments: ["~\(NSUserName())", "~", ":(optional)"]) func theFolderOfTheHooksAsGitReadsIt(_ how: String) throws {
        let b = try Bench(), r = try b.make(), home = NSHomeDirectoryForUser(NSUserName())!
        // Up from the home folder to the test
        let way = how == "~" ? "~/.." + r.path.dropFirst(b.base.count) : how.hasPrefix("~") ? how + "/" + home.split(separator: "/").map { _ in ".." }.joined(separator: "/") + r.path : how + r.path
        try r.write("hk/post-checkout", "#!/bin/sh\ntrue\n"); chmod(r.path + "/hk/post-checkout", 0o755); try r.commit("one", ["f": "1"])
        try r.git("switch", "-q", "-c", "side"); try r.commit("side", ["hk/post-checkout": "#!/bin/sh\ntouch '\(b.base)/RAN'\n"]); try r.git("switch", "-q", "main")
        try r.git("config", "core.hooksPath", Name(way + "/hk"))
        #expect(try Programs(r.repo).items.contains { $0.what == "Hook post-checkout" })
        _ = try r.worker.go(.branch(r.branch("side")), r.state)
        #expect(!ran(b))
    }
    /// “Not set up” has to mean the same bytes: otherwise the file goes in untranslated.
    @Test func aFilterWithAnotherSpellingIsNotSetUp() throws {
        let r = try Bench().make()
        try r.write(".git/config", (r.read(".git/config") ?? "") + "[filter \"\u{E9}\"]\n\tclean = cat\n")
        try r.commit("one", [".gitattributes": "*.txt filter=e\u{301}\n"]); try r.write("f.txt", "1\n")
        trouble { try r.worker.putIn([try r.entry("f.txt")]) }
    }
    @Test func aHookInAFolderOfAServerIsSeen() throws {
        let b = try Bench(), r = try b.make(), s = try b.make(Self.odd)
        try s.hook("pre-receive", "true"); try r.git("config", "remote.origin.url", Name("file://" + s.path))
        #expect(try Programs(r.repo).hasServer)
        try r.git("config", Name("url.\(b.base)/.insteadOf"), "srv:/"); try r.git("config", "remote.origin.url", Name("srv:/" + Self.odd))
        #expect(try Programs(r.repo).hasServer)
    }
}
@Suite struct AgreedFilterTests {
    private func ran(_ b: Bench) -> Bool { FileManager.default.fileExists(atPath: b.base + "/RAN") }
    /// The settings include a file of the project, and an action brings another version of it. Some actions start further gits on the way, and those read it at once.
    @Test(arguments: ["merge", "forward", "resolve", "options", "renamed", "rebase", "rebase apply", "aside", "aside new", "put aside", "take over", "undo"], [false, true]) func whatAnActionBringsDoesNotRun(_ what: String, _ isMissing: Bool) throws {
        let b = try Bench(), r = try b.make(), old = "[x]\n\ty = 1\n", bad = "touch '\(b.base)/RAN'; cat", evil = "[filter \"x\"]\n\tclean = \"\(bad)\"\n\tsmudge = \"\(bad)\"\n"
        func calm() { try? FileManager.default.removeItem(atPath: b.base + "/RAN") }
        let text = (0..<20).map { "line \($0)\n" }.joined(), mine = text.replacingOccurrences(of: "line 2\n", with: "mine\n"), theirs = text.replacingOccurrences(of: "line 17\n", with: "theirs\n")
        // A way with a detour, to a file that may not be there yet
        try r.write("conf/keep", "1"); try r.commit("one", ["f.txt": text, "h": "1", ".gitattributes": "# none\n"].merging(isMissing ? [:] : ["conf/own": old]) { $1 })
        try r.git("config", "include.path", "../h/../conf/./own")
        try r.git("config", "include.path", "../conf/own")
        let new = ["f.txt": theirs, ".gitattributes": "*.txt filter=x\n", "conf/own": evil]
        func side(_ isForward: Bool = false) throws -> Branch {
            try r.git("switch", "-q", "-c", "side"); try r.commit("s1", new); try r.git("switch", "-q", "main")
            if !isForward { try r.commit("mine", ["f.txt": mine]) }
            calm()
            return try r.branch("side")
        }
        func go() throws {
            switch what {
            case "merge": let x = try side(); _ = try r.worker.merge(x, r.state)
            case "forward": let x = try side(true); _ = try r.worker.merge(x, r.state)
            case "resolve": let x = try side(); try r.git("config", "pull.twohead", "resolve"); _ = try r.worker.merge(x, r.state)
            case "options": let x = try side(); try r.git("config", "branch.main.mergeOptions", "-s resolve"); _ = try r.worker.merge(x, r.state)
            case "renamed":
                // Renamed here, changed there: git writes the change under the new name
                try r.git("rm", "-q", "--ignore-unmatch", "conf/own"); try r.commit("was", ["conf/was": old])
                try r.git("switch", "-q", "-c", "side"); try r.commit("s1", ["conf/was": evil]); try r.git("switch", "-q", "main")
                try r.git("mv", "conf/was", "conf/own"); try r.git("commit", "-qm", "moved"); calm()
                let x = try r.branch("side"); _ = try r.worker.merge(x, r.state)
            case "rebase": let x = try side(); _ = try r.worker.rebase(onto: x, r.state)
            case "rebase apply": let x = try side(); try r.git("config", "rebase.backend", "apply"); _ = try r.worker.rebase(onto: x, r.state)
            case "take over": let x = try side(); _ = try r.worker.takeOver(r.repo.detail(x.commit).commit, r.state)
            case "undo": try r.commit("bad", new); try r.commit("good", ["conf/own": old, ".gitattributes": "# none\n", "f.txt": text]); calm(); _ = try r.worker.undo(r.repo.detail(r.head).commit, r.state)
            case "put aside": try r.commit("bad", new); try r.write("conf/own", old); try r.write("f.txt", mine); try r.write("n.txt", "n"); calm(); _ = try r.worker.putAside("x", r.state)
            default:
                for (n, t) in new { try r.write(n, t) }
                if what == "aside new" { try r.write("new.txt", "n\n") }
                try r.git("stash", "push", "-q", "-u"); calm()
                let a = try #require(try r.repo.asides().first)
                _ = try r.worker.bringBack(a, r.state)
            }
        }
        #expect(throws: Trouble.self) { try go() }
        #expect(!ran(b))
        // Refused before anything was begun
        #expect(try r.state.operation == nil)
        #expect(try what == "put aside" || r.state.isClean)
        #expect(try r.points.isEmpty)
    }
    /// Putting aside and bringing back start gits that run hooks too.
    @Test(arguments: [false, true]) func aHookThatAnAsideBringsDoesNotRun(_ isBack: Bool) throws {
        let b = try Bench(), r = try b.make(), good = "#!/bin/sh\ntrue\n", bad = "#!/bin/sh\ntouch '\(b.base)/RAN'\n"
        func hook(_ t: String) throws { try r.write("hk/post-index-change", t); chmod(r.path + "/hk/post-index-change", 0o755) }
        try hook(isBack ? good : bad); try r.commit("one", ["f.txt": "1\n"]); try r.git("config", "core.hooksPath", "hk")
        try hook(isBack ? bad : good); try r.write("f.txt", "2\n")
        if isBack { try r.git("stash", "push", "-q") }
        try? FileManager.default.removeItem(atPath: b.base + "/RAN")
        if isBack { _ = try r.worker.bringBack(#require(r.repo.asides().first), r.state) } else { _ = try r.worker.putAside("x", r.state) }
        #expect(!ran(b))
    }
    /// Nothing of this stands in the way of what has nothing to do with it.
    @Test func otherActionsGoOn() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["f.txt": "1\n", ".gitconfig": "[x]\n\ty = 1\n"]); try r.git("config", "include.path", "../.gitconfig")
        try r.git("switch", "-q", "-c", "side"); try r.commit("side", ["f.txt": "2\n"]); try r.git("switch", "-q", "main"); try r.commit("m", ["h": "1"])
        #expect(try r.worker.merge(r.branch("side"), r.state).text.contains("is merged in"))
    }
    /// The user's own filter, as Git LFS has one. What changed is another program of the repository.
    @Test func breakingOffKeepsTheUsersOwnFilter() throws {
        let b = try Bench("[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n[filter \"own\"]\n\tclean = tr a-z A-Z\n\tsmudge = tr A-Z a-z\n\trequired = true\n"), r = try b.make()
        try r.commit("one", ["f.txt": "one\n", "c": "1\n", ".gitconfig": "[x]\n\ty = 1\n", ".gitattributes": "*.txt filter=own\n"])
        try r.git("config", "include.path", "../.gitconfig")
        try r.git("switch", "-q", "-c", "side"); try r.commit("side", ["c": "2\n", ".gitconfig": "[diff \"z\"]\n\ttextconv = cat\n"])
        try r.git("switch", "-q", "main"); try r.commit("main", ["c": "3\n"])
        // So that git has to read the file again
        try r.write("f.txt", "one\n")
        // In a terminal: this app does not begin a merge that changes settings
        try r.git("merge", "side", good: false)
        let out = try r.worker.breakOff(r.state)
        #expect(out.text == "Broken off. Everything is as it was before.")
    }
    /// Half of a filter is worse than none: “required” makes every look fail.
    @Test func aChangedFilterIsOffAsAWhole() throws {
        let r = try Bench().make()
        try r.git("config", "filter.x.clean", "cat"); try r.git("config", "filter.x.required", "true")
        try r.commit("one", ["f.txt": "1\n", ".gitattributes": "*.txt filter=x\n"]); try r.write("f.txt", "2\n")
        var repo = try r.repo; repo.use(try Programs(repo))
        try r.git("config", "filter.x.clean", "false")
        #expect(try repo.raw(.unstaged("f.txt")).text.contains("+2"))
    }
    @Test func aBranchThatLooksLikeAnOption() throws {
        let r = try Bench().make()
        try r.commit("one", ["f": "1"]); try r.git("update-ref", "refs/heads/-f", "HEAD")
        _ = try r.worker.rename(r.branch("-f"), "new")
        #expect(try r.git("for-each-ref", "--format=%(refname)", "refs/heads") == "refs/heads/main\nrefs/heads/new\n")
    }
}
