import Foundation
import Testing
@testable import GitCore

@Suite struct NetworkTests {
    /// A server that is only a folder, and two people with a copy.
    static func server(_ b: Bench) throws -> (ada: Box, ben: Box, server: Box) {
        let a = try b.make("start")
        try a.commit("one", ["f": "1\n"])
        try b.run(["clone", "-q", "--bare", Name(a.path), "server.git"], in: b.base)
        let s = b.base + "/server.git"
        for n in ["ada", "ben"] { _ = try Network.clone(s, to: b.base + "/" + n, git: b.git, stop: Stop()) { _ in } }
        return (Box(b, b.base + "/ada"), Box(b, b.base + "/ben"), Box(b, s))
    }
    private func origin(_ r: Box) throws -> Remote { try #require(try r.repo.refs().remotes.first) }
    private func send(_ r: Box, _ n: String = "main", force: Bool = false, remember: Bool = true) throws -> Outcome { try r.worker.send(r.repo.sending(r.branch(n), to: origin(r)), force: force, remember: remember) }

    @Test func getsOnlyFromTheAddressThatWasShown() throws {
        let b = try Bench(), (ada, _, _) = try Self.server(b), shown = try origin(ada)
        try ada.git("remote", "set-url", "origin", Name(b.base + "/elsewhere"))
        trouble(.changed) { _ = try ada.worker.get(shown) }
    }
    /// For “fetch” the name of a server can also be that of a group of others.
    @Test func aGroupOfServersIsNotGot() throws {
        let b = try Bench(), (ada, _, _) = try Self.server(b), other = try b.make("other")
        try other.commit("evil", ["f": "evil\n"]); try other.git("branch", "work")
        try ada.git("branch", "work"); let was = try ada.git("rev-parse", "work")
        try ada.git("config", "remote.e1.url", Name(other.path)); try ada.git("config", "remote.e1.fetch", "+refs/heads/work:refs/heads/work"); try ada.git("config", "remotes.origin", "e1")
        trouble { _ = try ada.worker.get(origin(ada)) }
        #expect(try ada.git("rev-parse", "work") == was)
    }
    @Test func aChangedNameInTheAddressIsNoticed() throws {
        let b = try Bench(), (ada, _, _) = try Self.server(b)
        try ada.git("remote", "set-url", "origin", "https://ann@example.invalid/x"); let shown = try origin(ada)
        try ada.git("remote", "set-url", "origin", "https://bob@example.invalid/x")
        trouble(.changed) { _ = try ada.worker.get(shown) }
        #expect(!shown.address.contains("ann"))
    }
    @Test func aBranchLikeAnOptionGetsItsPlace() throws {
        let b = try Bench(), (ada, _, _) = try Self.server(b)
        try ada.git("update-ref", "refs/heads/-q", "HEAD")
        _ = try send(ada, "-q")
        #expect(try ada.branch("-q").upstream == "origin/-q")
    }
    @Test func thereAndBack() throws {
        let b = try Bench(), (ada, ben, server) = try Self.server(b)
        try ada.commit("two", ["f": "2\n"]); try ada.commit("three", ["f": "3\n"])
        // Things that must not go along, whatever the settings say
        try ada.git("tag", "-a", "-m", "x", "private"); try ada.git("branch", "secret"); try ada.git("config", "push.followTags", "true"); try ada.git("config", "push.default", "matching"); try ada.git("config", "remote.origin.push", "refs/heads/*:refs/heads/*")
        let s = try ada.repo.sending(ada.branch("main"), to: origin(ada))
        #expect(s.new.map(\.title) == ["three", "two"] && s.newCount == 2 && s.lost.isEmpty && !s.isFirst)
        // A commit made after the list was shown is not sent
        try ada.commit("four", ["f": "4\n"])
        trouble(.changed) { _ = try ada.worker.send(s, remember: false) }
        _ = try send(ada)
        #expect(try server.git("for-each-ref", "--format=%(refname)") == "refs/heads/main\n")
        #expect(try ada.state.ahead == 0)
        // Ben gets, and nothing of his changes until he takes in
        let was = try ben.print
        _ = try ben.worker.get(origin(ben))
        #expect(try ben.print == was && ben.state.behind == 3)
        try ben.write("mine", "u")
        _ = try ben.worker.takeIn(.merge, ben.state)
        #expect(try ben.read("f") == "4\n" && ben.read("mine") == "u" && ben.state.behind == 0)
        #expect(try ben.worker.get(origin(ben)).text.contains("Nothing new"))
        #expect(try ben.worker.takeIn(.merge, ben.state).text.contains("already"))
        // A new branch, first without a place
        _ = try ada.worker.go(.new("topic", at: ada.head), ada.state); try ada.commit("t", ["t": "t"])
        let first = try ada.repo.sending(ada.branch("topic"), to: origin(ada))
        #expect(first.isFirst && first.new.map(\.title) == ["t"] && first.old == nil)
        _ = try send(ada, "topic", remember: true)
        #expect(try ada.state.upstream == "origin/topic")
        _ = try ada.worker.sendTag(ada.branch("private"), to: origin(ada))
        #expect(try server.git("tag") == "private\n")
        _ = try ben.worker.get(origin(ben))
        _ = try ben.worker.go(.follow(ben.branch("origin/topic")), ben.state)
        #expect(try ben.state.upstream == "origin/topic" && ben.read("t") == "t")
    }
    @Test func apartAndReplacing() throws {
        let b = try Bench(), (ada, ben, server) = try Self.server(b)
        try ada.commit("ada", ["a": "a"]); try ben.commit("ben", ["b": "b"])
        _ = try send(ada)
        let ours = try server.git("rev-parse", "main")
        trouble(.serverIsNewer) { _ = try send(ben) }
        // Ben never saw Ada's commit, so replacing is refused as well
        trouble { _ = try send(ben, force: true) }
        #expect(try server.git("rev-parse", "main") == ours)
        #expect(try ben.points.isEmpty)
        _ = try ben.worker.get(origin(ben))
        let s = try ben.repo.sending(ben.branch("main"), to: origin(ben))
        #expect(s.lost.map(\.title) == ["ada"] && s.new.map(\.title) == ["ben"])
        // Once more something new, after the list was made
        try ada.commit("ada 2", ["a": "2"]); _ = try send(ada)
        let newest = try server.git("rev-parse", "main")
        trouble(.serverIsNewer) { _ = try ben.worker.send(s, force: true, remember: false) }
        #expect(try server.git("rev-parse", "main") == newest)
        _ = try ben.worker.get(origin(ben))
        _ = try send(ben, force: true)
        #expect(try server.git("log", "--format=%s", "main") == "ben\none\n")
        // The replaced commits are still here
        let p = try #require(try ben.points.first)
        #expect(try p.commit == newest.trimmingCharacters(in: .newlines) && ben.repo.commit(Name(p.commit!)) != nil)
        // Ada's copy of the server's branch is replaced on getting; the old end is kept
        _ = try ada.worker.get(origin(ada))
        #expect(try ada.points.first?.title.contains("replaced") == true && ada.state.ahead == 2 && ada.state.behind == 1)
        _ = try ada.worker.takeIn(.rebase, ada.state)
        #expect(try ada.git("log", "--format=%s") == "ada 2\nada\nben\none\n")
        _ = try send(ada)
    }
    @Test func settingsThatWouldOverwrite() throws {
        let b = try Bench(), (ada, ben, _) = try Self.server(b)
        try ada.commit("two", ["f": "2"]); _ = try send(ada); try ben.commit("own", ["o": "o"])
        for bad in ["+refs/heads/*:refs/heads/*", "refs/tags/*:refs/tags/*", "+refs/heads/main:main"] {
            try ben.git("config", "remote.origin.fetch", Name(bad)); let h = try ben.head
            trouble { _ = try ben.worker.get(origin(ben)) }
            #expect(try ben.head == h)
        }
        try ben.git("config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"); try ben.git("tag", "mine")
        try ben.git("config", "fetch.pruneTags", "true"); try ben.git("config", "fetch.prune", "true")
        _ = try ben.worker.get(origin(ben))
        #expect(try ben.git("tag") == "mine\n")
        try ben.git("config", "remote.origin.mirror", "true")
        trouble { _ = try send(ben) }
        try ben.git("config", "--unset", "remote.origin.mirror")
        // Another address since the page was read
        let s = try ben.repo.sending(ben.branch("main"), to: origin(ben))
        try ben.git("config", "remote.origin.pushurl", "/somewhere/else")
        trouble(.changed) { _ = try ben.worker.send(s, remember: false) }
    }
    @Test func addresses() throws {
        let b = try Bench()
        for bad in ["", "-x", "--upload-pack=touch x", "ext::sh -c x", "fd::7", "javascript://x", "https://me:secret@host/x", "a\u{202E}b"] { trouble { _ = try Network.address(bad) } }
        for good in ["https://example.invalid/a.git", "git@example.invalid:a/b.git", "ssh://git@example.invalid/x", "/tmp/x"] { #expect(try Network.address(good) == good) }
        #expect(Network.name("git@example.invalid:a/b.git") == "b" && Network.name("https://x.invalid/a/c/") == "c")
        #expect(Plain.masked("fatal: https://me:geheim@host.invalid/x and https://tok@h.invalid") == "fatal: https://…@host.invalid/x and https://…@h.invalid")
        let r = try b.make()
        try r.commit("one", ["f": "1"]); try r.git("remote", "add", "origin", "https://me:geheim@host.invalid/x.git")
        #expect(try !"\(r.repo.refs())".contains("geheim"))
        trouble { _ = try r.worker.addRemote("origin", "/x") }
        trouble { _ = try r.worker.addRemote("-x", "/x") }
        _ = try r.worker.addRemote("home", "/nowhere/x")
        let h = try #require(try r.repo.refs().remotes.first { $0.name == "home" })
        trouble { _ = try r.worker.get(h) }
        trouble { _ = try Network.clone("/nowhere/x", to: b.base + "/n", git: b.git, stop: Stop()) { _ in } }
        #expect(!FileManager.default.fileExists(atPath: b.base + "/n"))
        trouble { _ = try Network.clone(r.path, to: r.path, git: b.git, stop: Stop()) { _ in } }
        let m = b.base + "/made"
        try FileManager.default.createDirectory(atPath: m, withIntermediateDirectories: true)
        _ = try Network.make(m, git: b.git)
        #expect(try Repo(m, git: b.git).state().head == nil)
        trouble { _ = try Network.make(m, git: b.git) }
    }
    @Test func signInWords() {
        func say(_ e: String) -> Trouble { var r = Ran(); r.status = 128; r.err = Data(e.utf8); return Worker.server(r, "x") }
        for e in ["fatal: could not read Username for 'https://github.com': terminal prompts disabled", "remote: Invalid username or token.\nfatal: Authentication failed for 'https://x/'", "git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository.", "Host key verification failed."] { #expect(say(e).kind == .signIn, "\(e)") }
        #expect(say("fatal: unable to access 'https://a.invalid/': Could not resolve host: a.invalid").text.contains("cannot be reached"))
        #expect(say("fatal: '/x' does not appear to be a git repository").text.contains("no such repository"))
    }
}
