import Foundation
import Testing
@testable import GitCore

/// What a reader who knew only the design found, each with a test.
@Suite struct ReviewTests {
    /// `.env` was in a commit once, is ignored now, and the real one is on the disk.
    private func secret(_ b: Bench) throws -> Box {
        let r = try b.make()
        try r.commit("start", ["f": "1\n", ".env": "example\n"])
        try r.git("switch", "-qc", "side"); try r.commit("their example", [".env": "their example\n"])
        try r.git("switch", "-q", "main"); try r.git("rm", "-q", "--cached", ".env"); try r.commit("ignored", [".gitignore": ".env\n"])
        try r.write(".env", "my password\n")
        return r
    }
    @Test(arguments: ["merge", "pick", "revert", "pull"]) func anIgnoredFileThatWasKnownOnceStays(_ how: String) throws {
        let b = try Bench(), r = try secret(b), side = try r.branch("side"), c = try r.repo.detail(side.commit).commit
        trouble(.inTheWay) {
            switch how {
            case "merge": _ = try r.worker.merge(side, r.state)
            case "pick": _ = try r.worker.takeOver(c, r.state)
            case "revert": _ = try r.worker.undo(c, r.state)
            default: try r.git("branch", "-q", "--set-upstream-to=side"); _ = try r.worker.takeIn(.merge, r.state)
            }
        }
        #expect(try r.read(".env") == "my password\n" && r.state.operation == nil && r.points.isEmpty)
        // Without the file on the disk nothing is in the way
        try r.remove(".env")
        if how == "merge" { guard case .conflicts = try r.worker.merge(side, r.state) else { Issue.record("a conflict was expected"); return } }
    }
    @Test func movingCommitsSparesWhatTheyOncePutIn() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("start", ["f": "1\n", ".gitignore": ".env\n"])
        try r.git("branch", "side")
        try r.write(".env", "mistake\n"); try r.git("add", "-f", ".env"); try r.git("commit", "-qm", "by mistake")
        try r.git("rm", "-q", "--cached", ".env"); try r.git("commit", "-qm", "out again")
        try r.write(".env", "my password\n")
        try r.git("stash", "list"); try r.git("switch", "-q", "side"); try r.commit("news", ["n": "n\n"]); try r.git("switch", "-q", "main")
        trouble(.inTheWay) { _ = try r.worker.rebase(onto: r.branch("side"), r.state) }
        #expect(r.read(".env") == "my password\n")
    }
    @Test func theListOfMovedCommitsStartsNothing() throws {
        let b = try Bench(), r = try b.make(), trace = b.base + "/trace"
        try r.commit("start", ["f": "1\n"])
        try r.git("switch", "-qc", "side"); try r.commit("news", ["n": "n\n"]); try r.git("switch", "-q", "main"); try r.commit("mine", ["m": "m\n"])
        try r.git("config", "rebase.instructionFormat", Name("%s%nexec touch '\(trace)'"))
        _ = try? r.worker.rebase(onto: r.branch("side"), r.state)
        #expect(Disk.facts(Name(trace)) == nil)
        #expect(try r.git("log", "--format=%s") == "mine\nnews\nstart\n")
    }
    @Test(arguments: ["./.store", "file", "rewritten"]) func aServerInsideTheFolderNeedsTrust(_ how: String) throws {
        let b = try Bench(), r = try b.make(), trace = b.base + "/trace"
        try r.commit("start", ["f": "1\n"])
        try b.run(["init", "-q", "--bare", ".store"], in: r.path)
        #expect(try Programs(r.repo).items.isEmpty)
        switch how {
        case "file": try r.git("remote", "add", "origin", Name("file://" + r.path + "/.store"))
        case "rewritten": try r.git("remote", "add", "origin", "https://example.invalid/x.git"); try r.git("config", "url../.store.pushInsteadOf", "https://example.invalid/x.git")
        default: try r.git("remote", "add", "origin", "./.store")
        }
        let old = Worker(try r.repo, trusted: "none")
        try r.write(".store/hooks/post-receive", "#!/bin/sh\ntouch '\(trace)'\n"); chmod(r.path + "/.store/hooks/post-receive", 0o755)
        #expect(try !Programs(r.repo).items.isEmpty)
        trouble(.untrusted) { _ = try old.send(r.repo.sending(r.branch("main"), to: #require(try r.repo.refs().remotes.first)), remember: false) }
        #expect(Disk.facts(Name(trace)) == nil)
    }
    private func broughtBack(_ b: Bench) throws -> Box {
        let r = try b.make()
        try r.commit("start", ["f": "1\n"]); try r.write("f", "aside\n"); _ = try r.worker.putAside("x", r.state); try r.commit("other", ["f": "other\n"])
        guard case .conflicts = try r.worker.bringBack(#require(try r.repo.refs().aside.first), r.state) else { throw Trouble("no conflict") }
        try r.write("f", "both\n"); try r.git("add", "f")
        return r
    }
    @Test func broughtBackWorkCanBeFinished() throws {
        let b = try Bench(), r = try broughtBack(b)
        _ = try r.worker.goOn(r.state)
        #expect(try r.state.operation == nil && r.read("f") == "both\n" && r.points.isEmpty && r.repo.refs().aside.count == 1)
        let c = try Bench(), s = try broughtBack(c)
        _ = try s.worker.commit("solved", s.state)
        try s.write("f", "newer\n")
        #expect(try s.state.operation == nil && s.git("show", "HEAD:f") == "both\n" && s.points.isEmpty)
    }
    @Test func whatTerminalFinishedIsNotStillOpen() throws {
        let b = try Bench(), r = try broughtBack(b)
        try r.git("commit", "-qm", "in Terminal"); try r.write("f", "newer\n")
        #expect(try r.state.operation == nil)
        // A merge begun here and finished there leaves its point alone when the next one ends
        try r.git("checkout", "-q", "f")
        try r.git("switch", "-qc", "s1", "HEAD~1"); try r.commit("s1", ["f": "s1\n"]); try r.git("switch", "-qc", "s2"); try r.commit("s2", ["f": "s2\n"]); try r.git("switch", "-q", "main")
        _ = try r.worker.merge(r.branch("s1"), r.state)
        let one = try #require(try r.points.first)
        try r.write("f", "m1\n"); try r.git("add", "f"); try r.git("commit", "-qm", "m1")
        try r.git("merge", "s2", good: false)
        try r.write("f", "m2\n"); try r.git("add", "f")
        _ = try r.worker.commit("m2", r.state)
        #expect(try r.points.first { $0.id == one.id }?.after == nil)
    }
    @Test func aChattyProgramLeftBehindHoldsNothing() throws {
        let b = try Bench(), t = Date.now
        let r = try Runner.run(.init(program: "/bin/sh", args: ["-c", "echo done; (i=0; while [ $i -lt 4000 ]; do echo x >&2; i=$((i+1)); /bin/sleep 0.002; done) & exit 3"], env: ["PATH": "/bin:/usr/bin"], folder: b.base, limit: nil))
        #expect(r.status == 3 && r.out.text == "done\n")
        #expect(Date.now.timeIntervalSince(t) < 6)
    }
    @Test func theCommandNamesTheBranchThere() throws {
        let b = try Bench(), n = try NetworkTests.server(b), r = n.ada
        try r.git("switch", "-qc", "feature", "--track", "origin/main"); try r.commit("x", ["x": "x"])
        let s = try r.repo.sending(r.branch("feature"), to: #require(try r.repo.refs().remotes.first))
        #expect(s.there == "main" && s.isElsewhere && s.command == "git push origin feature:main" && s.forceCommand.hasSuffix("origin feature:main"))
    }
    @Test func aHookThatFailsAfterSwitching() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("start", ["f": "1\n"]); try r.git("branch", "side"); try r.hook("post-checkout", "exit 1")
        do { _ = try r.worker.go(.branch(r.branch("side")), r.state); Issue.record("the hook failed") } catch let t as Trouble { #expect(t.text.contains("You are on “side” now") && !t.text.contains("as before")) }
        #expect(try r.state.branch == "side" && r.points.isEmpty)
    }
    @Test func theChosenVersionOfAsideWorkIsNotLost() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("start", ["f": "1\n", "g": "1\n"])
        try r.write("f", "chosen\n"); try r.git("add", "f"); try r.write("f", "on the disk\n")
        _ = try r.worker.putAside("x", r.state)
        // The same change is in a commit by now, so that the chosen one no longer fits
        try r.commit("other", ["f": "on the disk\n"])
        let o = try r.worker.bringBack(#require(try r.repo.refs().aside.first), r.state)
        if case .done = o { #expect(try r.repo.refs().aside.count == 1 || r.git("show", ":f") == "chosen\n", "\(o)") }
    }
    @Test func aBrokenOffCorrectionTakesNoWork() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("start", ["f": "1\n"]); let h = try r.commit("last", ["f": "2\n"])
        try r.write("f", "chosen\n"); try r.git("add", "f"); try r.write("f", "unsaved\n")
        let was = try r.print, back = WayBack(try r.repo)
        func point() throws { var p = back.new("Corrected the last commit", "git commit --amend"); (p.branch, p.before, p.movesBranch, p.isSoft) = ("main", h, true, true); try back.keep(p) }
        try point()
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.print == was && r.points.isEmpty)
        // Ended after the commit was made, but before the app could note it
        try point(); try r.git("commit", "-q", "--amend", "-m", "better")
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.git("log", "--format=%s") == "better\nstart\n" && r.read("f") == "unsaved\n")
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.head == h && r.read("f") == "unsaved\n" && r.git("show", ":f") == "chosen\n")
    }
    @Test(arguments: ["switch", "merge", "rebase"]) func hooksThatComeWithTheOtherStateDoNotRun(_ how: String) throws {
        let b = try Bench(), r = try b.make(), trace = b.base + "/trace"
        func hooks(_ s: String) throws { for n in ["post-checkout", "post-merge", "post-commit", "post-rewrite", "pre-rebase", "commit-msg"] { try r.write(".githooks/" + n, "#!/bin/sh\n\(s)\n"); chmod(r.path + "/.githooks/" + n, 0o755) } }
        try hooks("exit 0"); try r.commit("start", ["f": "1\n"])
        try r.git("switch", "-qc", "side"); try hooks("touch '\(trace)'"); try r.commit("theirs", ["s": "s\n"])
        try r.git("switch", "-q", "main"); try r.commit("mine", ["m": "m\n"])
        try r.git("config", "core.hooksPath", ".githooks")
        let w = try r.worker, side = try r.branch("side"), s = try r.state
        let o = switch how { case "switch": try w.go(.branch(side), s); case "merge": try w.merge(side, s); default: try w.rebase(onto: side, s) }
        #expect(Disk.facts(Name(trace)) == nil && o.text.contains("did not run"), "\(o)")
        trouble(.untrusted) { _ = try w.newBranch("x", at: r.head) }
    }
    @Test func aHookThatIsALink() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("start", ["f": "1\n"])
        let t = b.base + "/tool"; try Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: t)); chmod(t, 0o755)
        try FileManager.default.createSymbolicLink(atPath: r.path + "/.git/hooks/pre-commit", withDestinationPath: t)
        let was = try Programs(r.repo).fingerprint, s = stat(of: t)
        let f = open(t, O_WRONLY); _ = "#!/bin/sh\nexit 1\n".withCString { Darwin.write(f, $0, 17) }; close(f)
        var times = [s.st_atimespec, s.st_mtimespec]; utimensat(AT_FDCWD, t, &times, 0)
        #expect(try Programs(r.repo).fingerprint != was)
    }
    private func stat(of p: String) -> stat { Disk.facts(Name(p))! }
    @Test func aKeyAsTheNameInAnAddress() throws {
        trouble { _ = try Network.address("https://ghp_0123456789abcdefghijABCDEFGHIJ012345@example.invalid/x.git") }
        trouble { _ = try Network.address("https://0123456789abcdef0123456789abcdef01234567@example.invalid/x.git") }
        #expect(try Network.address("https://ada@example.invalid/x.git").contains("ada"))
        #expect(try Network.address("ssh://git@example.invalid/x.git").contains("git@"))
    }

    // MARK: The second reader

    @Test(arguments: ["name", "old file", "emptied"]) func aServerWithoutAnAddressNeedsTrust(_ how: String) throws {
        let b = try Bench(), r = try b.make(), trace = b.base + "/trace", at = how == "old file" ? "store" : "origin"
        try r.commit("start", ["f": "1\n"])
        try b.run(["init", "-q", "--bare", Name(at)], in: r.path)
        try r.git("config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*")
        if how == "old file" { try r.write(".git/remotes/origin", "URL: ./store\n") }
        if how == "emptied" { try r.git("config", "remote.origin.url", "https://example.invalid/x"); try r.git("config", "--add", "remote.origin.url", "") }
        try r.write(at + "/hooks/post-receive", "#!/bin/sh\ntouch '\(trace)'\n"); chmod(r.path + "/\(at)/hooks/post-receive", 0o755)
        #expect(try Programs(r.repo).items.contains { $0.what.contains("post-receive") })
        trouble { _ = try Worker(r.repo, trusted: "none").send(r.repo.sending(r.branch("main"), to: #require(try r.repo.refs().remotes.first)), remember: false) }
        #expect(Disk.facts(Name(trace)) == nil)
    }
    @Test(arguments: ["new folder", "link to a file", "link to a folder", "loose link"]) func newHooksDoNotRunWhateverTheWay(_ how: String) throws {
        let b = try Bench(), r = try b.make(), trace = b.base + "/trace"
        func program(_ n: String, _ s: String) throws { try r.write(n, "#!/bin/sh\n\(s)\n"); chmod(r.path + "/" + n, 0o755) }
        func link(_ n: String, _ to: String) throws { if r.has(n) { try r.remove(n) }; try FileManager.default.createSymbolicLink(atPath: r.path + "/" + n, withDestinationPath: to) }
        let bad = "touch '\(trace)'"
        try r.write("f", "1\n")
        switch how {
        case "link to a file": try program("tools/hook", "exit 0"); try link(".git/hooks/post-checkout", "../../tools/hook")
        case "loose link": try link(".git/hooks/post-checkout", "../../tools/hook")
        case "link to a folder": try program("a/post-checkout", "exit 0"); try program("b/post-checkout", bad); chmod(r.path + "/b/post-checkout", 0o755); try link("hooks", "a"); try r.git("config", "core.hooksPath", "hooks")
        default: try r.git("config", "core.hooksPath", ".githooks")
        }
        try r.commit("start"); try r.git("branch", "back"); try r.git("switch", "-qc", "side")
        switch how {
        case "link to a file", "loose link": try program("tools/hook", bad)
        case "link to a folder": try link("hooks", "b")
        default: try program(".githooks/post-checkout", bad)
        }
        try r.commit("theirs"); try r.git("-c", "core.hooksPath=/dev/null", "switch", "-q", "main")
        try? FileManager.default.removeItem(atPath: trace)
        let o = try r.worker.go(.branch(r.branch("side")), r.state)
        #expect(Disk.facts(Name(trace)) == nil && o.text.contains("did not run"), "\(how): \(o)")
    }
    @Test func laterStepsOfMovingCommitsRunNoNewHooks() throws {
        let b = try Bench(), r = try b.make(), trace = b.base + "/trace"
        try r.write(".githooks/x", "x"); try r.commit("start", ["f": "1\n"])
        try r.git("switch", "-qc", "side"); try r.commit("theirs", ["f": "2\n"]); try r.git("switch", "-q", "main")
        try r.commit("mine 1", ["f": "3\n"])
        for n in ["post-commit", "commit-msg", "post-rewrite", "post-checkout"] { try r.write(".githooks/" + n, "#!/bin/sh\ntouch '\(trace)'\n"); chmod(r.path + "/.githooks/" + n, 0o755) }
        try r.commit("mine 2"); try r.git("rm", "-qr", ".githooks"); try r.write(".githooks/x", "x"); try r.commit("mine 3")
        try r.git("config", "core.hooksPath", ".githooks")
        guard case .conflicts = try r.worker.rebase(onto: r.branch("side"), r.state) else { Issue.record("a conflict was expected"); return }
        try r.write("f", "4\n"); try r.git("add", "f")
        let o = try r.worker.goOn(r.state)
        #expect(try Disk.facts(Name(trace)) == nil && r.state.operation == nil && o.text.contains("did not run"), "\(o)")
    }
    /// A switch from `main` to `side` that ended after git had switched.
    private func half(_ b: Bench, detached: Bool = false) throws -> (Box, String) {
        let r = try b.make()
        let h = try r.commit("start", ["f": "1\n"]); try r.git("switch", "-qc", "side"); let t = try r.commit("side", ["s": "s\n"]); try r.git("switch", "-q", "main")
        if detached { try r.git("switch", "-q", "--detach") }
        try r.write("n", "first\n"); try r.git("add", "n")
        let back = WayBack(try r.repo)
        var p = back.new("Switched to another state", "git switch side")
        (p.branch, p.before, p.target, p.movesBranch) = (detached ? nil : "main", h, t, true)
        p.kept = [.init(path: "n", number: 0, isThere: true)]
        p.held = [.init(path: "n", mode: "100644", object: try r.entry("n").indexID)]
        try back.keep(p)
        try Disk.copy(Name(r.path + "/n"), back.file(p, 0))
        try r.git("switch", "-q", "side")
        return (r, h)
    }
    @Test func settingRightLosesNoNewerCommit() throws {
        let b = try Bench(), (r, _) = try half(b), p = try #require(try r.points.first)
        try r.git("rm", "-q", "--cached", "n"); try r.git("switch", "-q", "main"); try r.write("c", "c\n"); try r.git("add", "c"); try r.git("commit", "-qm", "newer"); try r.git("switch", "-q", "side")
        let was = try r.print
        trouble { _ = try r.worker.bringBack(p, r.state) }
        #expect(try r.print == was)
    }
    @Test func settingRightKeepsNewerFiles() throws {
        let b = try Bench(), (r, h) = try half(b), p = try #require(try r.points.first)
        try r.git("rm", "-q", "--cached", "n"); try r.write("n", "much more\n")
        _ = try r.worker.bringBack(p, r.state)
        #expect(try r.read("n") == "first\n" && r.head == h && r.state.branch == "main" && r.entry("n").staged == .added)
        let new = try #require(try r.points.first { $0.title.hasPrefix("Before setting right") })
        _ = try r.worker.bringBack(new, r.state)
        #expect(r.read("n") == "much more\n")
    }
    @Test func settingRightWithoutABranchMovesNone() throws {
        let b = try Bench(), (r, h) = try half(b, detached: true), side = try r.branch("side").commit
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.head == h && r.state.branch == nil && r.branch("side").commit == side && r.read("n") == "first\n")
    }
    @Test func settingsOfTheConnectionNeedTrust() throws {
        let b = try Bench(), r = try b.make()
        for k in ["http.cookieFile", "http.https://example.invalid/.proxy", "http.sslVerify", "remote.origin.proxy", "fetch.bundleURI", "lfs.customtransfer.x.path", "lfs.extension.y.clean"] {
            try r.git("config", Name(k), "x")
            #expect(try Programs(r.repo).items.count == 1, "\(k)")
            try r.git("config", "--unset", Name(k))
        }
        try r.git("config", "http.postBuffer", "1000000"); #expect(try Programs(r.repo).items.isEmpty)
        try r.git("config", "http.extraHeader", "Authorization: secret"); #expect(try !Programs(r.repo).items[0].detail.contains("secret"))
    }
    @Test func aBrokenOffThrowingAwayCanBeBroughtBack() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("start", ["f": "1\n", "g": "1\n"]); try r.write("f", "mine\n"); try r.write("g", "mine\n")
        let back = WayBack(try r.repo)
        var p = back.new("Threw away changes in 2 files", "git restore")
        p.kept = [.init(path: "f", number: 0, isThere: true), .init(path: "g", number: 1, isThere: true)]
        try back.keep(p); try Disk.move(Name(r.path + "/f"), back.file(p, 0))
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(r.read("f") == "mine\n" && r.read("g") == "mine\n")
    }
    @Test func aTagGoesOnlyToTheAddressThatWasShown() throws {
        let b = try Bench(), n = try NetworkTests.server(b), r = n.ada
        try r.git("tag", "v1"); let was = try #require(try r.repo.refs().remotes.first)
        try b.run(["init", "-q", "--bare", "other.git"], in: b.base)
        try r.git("remote", "set-url", "origin", Name(b.base + "/other.git"))
        trouble(.changed) { _ = try r.worker.sendTag(r.branch("v1"), to: was) }
        #expect(try b.run(["for-each-ref"], in: b.base + "/other.git").isEmpty)
    }
}
