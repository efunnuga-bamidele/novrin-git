import Foundation
import Testing
@testable import GitCore

@Suite struct LookTests {
    /// Everything a stranger can put into a repository to have it started. Each leaves a trace if it is.
    @Test func lookingStartsNothing() throws {
        let b = try Bench(), r = try b.make(), trace = b.base + "/trace"
        try FileManager.default.createDirectory(atPath: trace, withIntermediateDirectories: true)
        try r.write("a.txt", "one\ntwo\n"); try r.write("b.bin", "x"); try r.commit("first")
        try r.write("a.txt", "one\n2\n"); try r.commit("second")
        try r.git("branch", "side")
        func evil(_ n: String) -> Name { Name("touch '\(trace)/\(n)'; cat") }
        let set: [(String, Name)] = [
            ("core.fsmonitor", evil("fsmonitor")), ("core.sshCommand", evil("ssh")), ("core.pager", evil("pager")), ("core.editor", evil("editor")), ("core.askPass", evil("askpass")), ("diff.external", evil("external")),
            ("diff.evil.textconv", evil("textconv")), ("diff.evil.command", evil("command")), ("filter.evil.clean", evil("clean")), ("filter.evil.smudge", evil("smudge")), ("filter.evil.required", "true"),
            ("filter.a=b.clean", evil("clean-equal")), ("filter.Big.Dot.process", evil("process")), ("log.showSignature", "true"), ("gpg.program", evil("gpg")), ("credential.helper", "!" + evil("credential")),
            ("hook.one.event", "post-index-change"), ("hook.one.command", evil("hook-index")), ("hook.a=b.event", "post-index-change"), ("hook.a=b.command", evil("hook-equal")), ("hook.two.event", "reference-transaction"), ("hook.two.command", evil("hook-ref")),
            ("pager.log", evil("pager-log")), ("pager.status", evil("pager-status")), ("alias.status", "!" + evil("alias")), ("uploadpack.packObjectsHook", evil("pack")), ("core.alternateRefsCommand", evil("alternate")), ("remote.origin.url", "ext::sh -c 'touch \(trace)/ext'"), ("remote.origin.promisor", "true"),
        ]
        for (k, v) in set { try r.git("config", Name(k), v) }
        try r.write(".gitattributes", "*.txt filter=evil diff=evil\n*.bin filter=a=b diff=evil\n*.dot filter=Big.Dot\n")
        for h in ["post-index-change", "reference-transaction", "pre-commit", "post-checkout"] { try r.hook(h, "touch '\(trace)/file-hook-\(h)'") }
        for f in try FileManager.default.contentsOfDirectory(atPath: trace) { try FileManager.default.removeItem(atPath: trace + "/" + f) }
        try r.write("a.txt", "one\n2\nthree\n"); try r.write("b.bin", "y"); try r.write("c.txt", "new\n"); try r.write("d.dot", "new\n")
        let files = try r.repo.gitDir, before = try b.run(["hash-object", "--no-filters", Name(files + "/index")], in: r.path)

        let repo = try r.repo, s = try repo.state()
        #expect(s.filtersAreOff)
        #expect(Set(s.entries.map(\.path.text)) == [".gitattributes", "a.txt", "b.bin", "c.txt", "d.dot"])
        for e in s.entries { _ = try repo.patch(e.unstaged == .new ? .new(e.path) : .unstaged(e.path)); _ = try? repo.patch(.staged(e.path, from: nil)) }
        var n = 0
        try repo.history { n += $0.count; return true }
        #expect(n == 2)
        var q = Search(); q.text = "first"; q.file = "a"; try repo.history(q) { _ in true }
        q = Search(); q.only = "a.txt"; try repo.history(q) { _ in true }
        let h = try #require(s.head)
        _ = try repo.detail(h); _ = try repo.changed(h, nil); _ = try repo.patch(.between(h, nil, "a.txt", from: nil)); _ = try repo.blame("a.txt"); _ = try repo.refs(); _ = try Programs(repo); _ = try repo.onlyIn("refs/heads/side"); _ = try repo.identity()
        #expect(try FileManager.default.contentsOfDirectory(atPath: trace) == [])
        #expect(try b.run(["hash-object", "--no-filters", Name(files + "/index")], in: r.path) == before)
        #expect(!r.has(".git/novrin-way-back"))
        // The programs are named to the user
        let p = try Programs(repo)
        for w in ["core.fsmonitor", "filter.evil.clean", "hook.one.command", "Hook pre-commit", "gpg.program", "credential.helper"] { #expect(p.items.contains { $0.what.contains(w) }, "\(w)") }
        // The app's own bookkeeping starts nothing either
        _ = try repo.write(["update-ref", "refs/novrin/test", Name(h)], or: "")
        #expect(try FileManager.default.contentsOfDirectory(atPath: trace) == [])
    }
    @Test func missingObjectsAreNotFetched() throws {
        let b = try Bench(), a = try b.make("a")
        try a.commit("one", ["f.txt": "1\n"]); try a.commit("two", ["f.txt": "2\n"])
        try a.git("config", "uploadpack.allowFilter", "true")
        try b.run(["clone", "-q", "--filter=blob:none", "--no-checkout", Name("file://" + a.path), "part"], in: b.base)
        let r = Box(b, b.base + "/part"), repo = try r.repo
        #expect(repo.isPartial)
        let c = try repo.detail(r.head)
        trouble { _ = try repo.patch(.between(c.commit.parents[0], c.commit.id, "f.txt", from: nil)) }
        #expect(try r.git("rev-list", "--objects", "--missing=print", "--all").contains("?"))
    }
    @Test func foldersThatAreNoRepository() throws {
        let b = try Bench(), p = b.base + "/plain"
        try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        trouble(.notRepository) { _ = try Repo(p, git: b.git) }
        trouble(.notRepository) { _ = try Repo(p + "/none", git: b.git) }
        // The files are said to be somewhere else
        let r = try b.make()
        try r.commit("one", ["f": "1"])
        try r.git("config", "core.worktree", Name(b.base))
        trouble(.notRepository) { _ = try Repo(r.path, git: b.git) }
        // The git folder is gone, but there is another repository around it
        let o = try b.make("outer")
        try o.commit("outer", ["x": "1"])
        let i = try b.make("outer/inner")
        try i.commit("inner", ["y": "1"])
        let repo = try i.repo, w = try i.worker
        try FileManager.default.moveItem(atPath: i.path + "/.git", toPath: b.base + "/away")
        trouble { _ = try repo.state() }
        trouble { _ = try w.newBranch("x", at: "HEAD") }
        #expect(try !o.git("branch").contains("x"))
    }
    @Test func noGit() throws {
        trouble(.noGit) { _ = try Git.find(in: ["/nowhere/git"]) }
        trouble { _ = try Git(path: "/usr/bin/false", env: [:]) }
    }
    @Test func environment() {
        let e = Git.outside(["HOME": "/h", "GIT_DIR": "/evil", "GIT_SSH_COMMAND": "x", "GIT_ASKPASS": "x", "SSH_ASKPASS": "x", "PATH": "rel:/bin"])
        #expect(e["GIT_DIR"] == nil && e["GIT_SSH_COMMAND"] == nil && e["GIT_ASKPASS"] == nil && e["SSH_ASKPASS"] == nil && e["GIT_TERMINAL_PROMPT"] == "0" && !e["PATH"]!.contains("rel"))
    }
    @Test func states() throws {
        let b = try Bench(), r = try b.make()
        var s = try r.state
        #expect(s.head == nil && s.branch == "main" && s.entries.isEmpty)
        var n = 0
        try r.repo.history { n += $0.count; return true }
        #expect(n == 0)
        #expect(try r.repo.refs().here.isEmpty)
        try r.write("a b.txt", "1\n"); try r.write("ü/ß \"q\".txt", "1\n"); try r.write("-dash", "1\n"); try r.write("line\nbreak\ttab", "1\n"); try r.write("[x]*", "1\n"); try r.write(" lead", "1\n")
        s = try r.state
        #expect(Set(s.entries.map(\.path)) == ["a b.txt", "ü/ß \"q\".txt", "-dash", "line\nbreak\ttab", "[x]*", " lead"])
        #expect(s.entries.first { $0.path == "line\nbreak\ttab" }?.path.text == "line‹A›break‹9›tab")
        try r.worker.putIn(s.entries)
        s = try r.state
        #expect(s.staged.count == 6 && s.unstaged.isEmpty)
        try r.worker.takeOut([r.entry("[x]*"), r.entry("-dash")])
        s = try r.state
        #expect(s.staged.count == 4 && s.unstaged.count == 2)
        #expect(try r.worker.commit("first\n\n# not a remark", s).text == "Committed.")
        #expect(try r.git("log", "-1", "--format=%B").contains("# not a remark"))
        #expect(try r.git("show", "--stat", "--format=").contains("4 files"))
        try r.git("switch", "-q", "--detach")
        s = try r.state
        #expect(s.branch == nil && s.head != nil)
        // A branch that is really called so
        try r.git("switch", "-q", "-c", "(detached)")
        #expect(try r.state.branch == "(detached)")
    }
    @Test func specialRepositories() throws {
        let b = try Bench(), a = try b.make("a")
        for n in 1...5 { try a.commit("c\(n)", ["f": "\(n)"]) }
        try b.run(["clone", "-q", "--bare", Name(a.path), "bare.git"], in: b.base)
        let bare = try Repo(b.base + "/bare.git", git: b.git), s = try bare.state()
        #expect(bare.isBare && s.branch == "main" && s.head != nil && s.entries.isEmpty)
        try b.run(["clone", "-q", "--depth=2", Name("file://" + a.path), "shallow"], in: b.base)
        let sh = try Repo(b.base + "/shallow", git: b.git)
        var n = 0
        try sh.history { n += $0.count; return true }
        #expect(sh.isShallow && n == 2)
        try a.git("worktree", "add", "-q", "-b", "other", "../linked")
        let l = Box(b, b.base + "/linked")
        #expect(try l.repo.commonDir == a.repo.gitDir && l.repo.gitDir != a.repo.gitDir)
        #expect(try a.branch("other").usedIn == b.base + "/linked")
        try l.write("f", "linked"); try l.worker.putIn([l.entry("f")]); _ = try l.worker.commit("in linked", l.state)
        #expect(try a.git("log", "-1", "--format=%s", "other") == "in linked\n")
        // SHA-256
        let p = b.base + "/sha"
        try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        try b.run(["init", "-q", "--object-format=sha256"], in: p)
        let x = Box(b, p), c = try x.commit("one", ["f": "1\n"])
        #expect(c.count == 64)
        #expect(try x.repo.detail(c).files.map(\.path) == ["f"])
        try x.write("f", "1\n2\n"); try x.worker.putIn([x.entry("f")]); try x.write("f", "3\n"); try x.worker.takeOut([x.entry("f")])
        #expect(try x.points.count == 1)
        try x.commit("two"); #expect(try x.repo.blame("f").lines.count == 1)
    }
    @Test func modulesAreLeftAlone() throws {
        let b = try Bench(), a = try b.make("a"), r = try b.make("r")
        try a.commit("a", ["x": "1"])
        try r.commit("r", ["y": "1"])
        try r.git("-c", "protocol.file.allow=always", "submodule", "add", "-q", Name(a.path), "sub")
        try r.git("commit", "-qm", "sub")
        let sub = Box(b, r.path + "/sub"), trace = b.base + "/trace"
        try sub.git("config", "core.fsmonitor", Name("touch \(trace); false"))
        try sub.write("x", "2")
        #expect(try r.state.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: trace))
        try sub.git("-c", "core.fsmonitor=false", "commit", "-qam", "newer")
        let e = try r.entry("sub")
        #expect(e.isModule && e.unstaged == .changed)
        #expect(try r.repo.patch(.unstaged("sub")).whole == .module)
        trouble { _ = try r.worker.throwAway([e]) }
        try r.worker.putIn([e])
        #expect(try r.state.staged.count == 1)
        // A repository that is not a submodule
        try r.write("own/f", "1"); try b.run(["init", "-q"], in: r.path + "/own"); try b.run(["add", "."], in: r.path + "/own"); try b.run(["commit", "-qm", "x"], in: r.path + "/own")
        let o = try #require(try r.state.entries.first { $0.isForeign })
        trouble { try r.worker.putIn([o]) }
        trouble { _ = try r.worker.throwAway([o]) }
        #expect(r.has("own/f"))
    }
    @Test func runner() throws {
        let e = ["PATH": "/usr/bin:/bin"]
        func sh(_ s: String, input: Data? = nil, stop: Stop? = nil, limit: Double? = 30, most: Int = 1 << 30) throws -> Ran { try Runner.run(.init(program: "/bin/sh", args: ["-c", Name(s)], env: e, folder: "/", input: input, stop: stop, limit: limit, most: most)) }
        let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        #expect(try sh("cat", input: big).out == big)
        #expect(try sh("exit 3").status == 3)
        #expect(try sh("true", input: big).status == 0)
        // Something left behind holds the pipes
        let t = Date.now
        #expect(try sh("echo hi; sleep 20 & exit 0").out == Data("hi\n".utf8))
        #expect(Date.now.timeIntervalSince(t) < 10)
        #expect(try sh("sleep 20", limit: 0.2).isLate)
        #expect(try sh("yes", most: 1 << 20).isCut)
        let s = Stop()
        // Only when the trap is set: on a busy Mac the shell can start late
        let r = try Runner.run(.init(program: "/bin/sh", args: ["-c", "trap '' TERM; echo ready; while true; do sleep 0.1; done"], env: e, folder: "/", stop: s, limit: 30)) { _ in s.now() }
        #expect(r.wasStopped && r.wasKilled)
        #expect(try sh("tty; ps -o tty= -p $$").out.text.contains("not a tty"))
        trouble { _ = try Runner.run(.init(program: "/bin/sh", args: ["a\0b"], env: e, folder: "/", limit: 5)) }
    }
}
