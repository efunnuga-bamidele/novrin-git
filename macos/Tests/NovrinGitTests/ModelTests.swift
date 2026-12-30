import Foundation
@testable import GitCore
import NovrinKit
import Testing
@testable import NovrinGit

/// The model with a folder, a home and repositories of its own.
@MainActor private final class Bench {
    let base: String, model: GitModel, env: [String: String]
    init(memory: Data? = nil) throws {
        base = Repo.real(FileManager.default.temporaryDirectory.path)! + "/novrin-git-model-\(UUID().uuidString)"
        for d in ["home", "data", "r"] { try FileManager.default.createDirectory(atPath: base + "/" + d, withIntermediateDirectories: true) }
        try Data("[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n".utf8).write(to: URL(fileURLWithPath: base + "/home/.gitconfig"))
        var e = Git.outside(["HOME": base + "/home", "TMPDIR": base, "PATH": "/usr/bin:/bin"])
        e["GIT_CONFIG_NOSYSTEM"] = "1"
        env = e
        if let memory { try memory.write(to: URL(fileURLWithPath: base + "/data/repositories.json")) }
        model = GitModel(folder: AppFolder(url: URL(fileURLWithPath: base + "/data", isDirectory: true)), env: e)
    }
    deinit { if base.contains("/novrin-git-model-") { try? FileManager.default.removeItem(atPath: base) } }
    func write(_ p: String, _ s: String) throws { try Data(s.utf8).write(to: URL(fileURLWithPath: base + "/r/" + p)) }
    func git(_ a: String...) throws {
        let git = try Git.find(env: env), at = try #require(Repo.real(base + "/r"))
        try #require(at == base + "/r")
        var e = env
        e["GIT_CEILING_DIRECTORIES"] = base
        _ = try Runner.run(.init(program: git.path, args: a.map { Name($0) }, env: e, folder: at, limit: 60))
    }
    func wait(_ what: String, _ ok: () -> Bool) async throws {
        let end = Date.now + 60
        while !ok() { if Date.now > end { Issue.record("waited in vain: \(what)"); throw CancellationError() }; try await Task.sleep(for: .milliseconds(10)) }
    }
    func open() async throws { let k = model.reads; model.open(base + "/r"); try await wait("reading") { model.reads > k && !model.isReading } }
}

@MainActor @Suite struct ModelTests {
    @Test func aDamagedListIsKeptAndSaid() throws {
        let b = try Bench(memory: Data("{ this is no list".utf8))
        #expect(b.model.memory.known.isEmpty && b.model.messages.count == 1)
        b.model.remember { $0.showsGit = false }
        let all = try FileManager.default.contentsOfDirectory(atPath: b.base + "/data")
        let isKept = all.contains { $0 != "repositories.json" && FileManager.default.contents(atPath: b.base + "/data/" + $0) == Data("{ this is no list".utf8) }
        #expect(isKept, "the damaged one is still there: \(all)")
    }
    @Test func aListThatCannotBeReadIsNotReplaced() throws {
        let old = try Bench()
        old.model.remember { $0.known = [.init(path: "/somewhere")] }
        let f = old.base + "/data/repositories.json", was = FileManager.default.contents(atPath: f)
        #expect(was != nil && chmod(f, 0) == 0)
        let m = GitModel(folder: AppFolder(url: URL(fileURLWithPath: old.base + "/data", isDirectory: true)), env: old.env)
        let isSaid = m.messages.contains(where: \.isBad)
        #expect(isSaid)
        m.remember { $0.known = [.init(path: "/other")] }
        #expect(chmod(f, 0o600) == 0)
        #expect(FileManager.default.contents(atPath: f) == was)
    }
    @Test func theWordsForAMergeAreOfferedButNeverReplaceMine() async throws {
        let b = try Bench()
        try b.git("init", "-q")
        try b.write("a", "1\n"); try b.git("add", "-A"); try b.git("commit", "-qm", "one")
        try b.git("switch", "-qc", "side"); try b.write("a", "2\n"); try b.git("commit", "-qam", "two")
        try b.git("switch", "-q", "main"); try b.write("a", "3\n"); try b.git("commit", "-qam", "three")
        try await b.open()
        let p = try #require(b.model.path)
        try b.git("merge", "side")
        try await b.open()
        #expect(b.model.drafts[p] == "Merge branch 'side'")
        b.model.drafts[p] = "My own words"
        try b.git("merge", "--abort")
        try await b.open()
        #expect(b.model.drafts[p] == "My own words", "what somebody wrote stays")
        b.model.drafts[p] = ""
        try b.git("merge", "side")
        try await b.open()
        #expect(b.model.drafts[p] == "Merge branch 'side'")
        try b.git("merge", "--abort")
        try await b.open()
        #expect(b.model.drafts[p]?.isEmpty != false, "words nobody touched go with the merge")
    }
    @Test func aFolderThatIsGoneShowsNoOldState() async throws {
        let b = try Bench()
        try b.git("init", "-q")
        try b.write("a", "1\n")
        try await b.open()
        #expect(b.model.seen?.state.entries.count == 1)
        try FileManager.default.moveItem(atPath: b.base + "/r", toPath: b.base + "/gone")
        let k = b.model.reads
        b.model.read()
        try await b.wait("reading") { b.model.reads > k && !b.model.isReading }
        #expect(b.model.seen == nil && b.model.trouble != nil && b.model.changes.lines.isEmpty)
    }
    @Test func oneActionAtATime() async throws {
        let b = try Bench()
        try b.git("init", "-q")
        try b.write("a", "1\n"); try b.git("add", "-A"); try b.git("commit", "-qm", "one")
        try await b.open()
        let many = Counter()
        for _ in 0..<3 { b.model.act("Counting") { _, _ in many.add(); usleep(100_000); return nil } }
        try await b.wait("the action") { !b.model.isWorking }
        #expect(many.count == 1)
    }
    /// Two branches, and `main` is open.
    private func two() async throws -> Bench {
        let b = try Bench()
        try b.git("init", "-q")
        try b.write("a", "1\n"); try b.git("add", "-A"); try b.git("commit", "-qm", "one")
        try b.git("branch", "release"); try b.git("switch", "-qc", "side"); try b.write("s", "s\n"); try b.git("add", "-A"); try b.git("commit", "-qm", "side"); try b.git("switch", "-q", "main")
        try await b.open()
        return b
    }
    @Test func aQuestionCountsOnlyForWhatItNamed() async throws {
        let b = try await two(), side = try #require(b.model.seen?.refs.here.first { $0.name == "side" })
        b.model.askMerge(side)
        try await b.wait("the question") { b.model.sheet != nil }
        guard case .ask(let a) = b.model.sheet else { Issue.record("no question"); return }
        #expect(a.title.contains("main"))
        try b.git("switch", "-q", "release")
        try await b.open()
        #expect(b.model.state?.branch == "release")
        a.buttons[0].go()
        try await b.wait("the action") { !b.model.isWorking }
        #expect(b.model.messages.contains { $0.isBad && $0.text.contains("changed from outside") })
        #expect(!FileManager.default.fileExists(atPath: b.base + "/r/s"))
    }
    @Test func onlyTheTickedCommitIsCorrected() async throws {
        let b = try await two(), p = try #require(b.model.path)
        b.model.amends = true
        try await b.wait("the old message") { b.model.drafts[p] == "one" }
        try b.git("commit", "-q", "--allow-empty", "-m", "newer")
        try await b.open()
        b.model.changes.commit()
        try await b.wait("the action") { !b.model.isWorking }
        #expect(!b.model.amends && b.model.messages.contains(where: \.isBad))
        try await b.open()
        let r = try #require(b.model.seen?.repo), h = try #require(try r.commit("HEAD"))
        #expect(try r.detail(h).message.hasPrefix("newer"))
        // Sent after the box was ticked: the question comes all the same
        b.model.amends = true
        try await b.wait("the old message") { b.model.drafts[p] == "newer" && !b.model.isWorking }
        try b.git("update-ref", "refs/remotes/origin/main", "HEAD")
        b.model.changes.commit()
        try await b.wait("the question") { b.model.sheet != nil }
    }
    @Test func aHalfWrittenMessageSurvivesAnotherRepository() async throws {
        let b = try await two(), p = try #require(b.model.path)
        b.model.drafts[p] = "Half a mess"
        b.model.amends = true
        try await b.wait("the old message") { b.model.drafts[p] == "one" && !b.model.isWorking }
        b.model.close()
        #expect(b.model.drafts[p] == "Half a mess" && !b.model.amends)
    }
    @Test func aChangeDuringALookIsReadAfterIt() async throws {
        let b = try await two(), k = b.model.reads
        b.model.look("Looking", { _, _ in Thread.sleep(forTimeInterval: 2.5) }) { _ in }
        b.model.touched()
        try await b.wait("reading") { b.model.reads > k }
        #expect(!b.model.isWorking)
    }
}
private final class Counter: @unchecked Sendable { private let l = NSLock(); private var n = 0; var count: Int { l.withLock { n } }; func add() { l.withLock { n += 1 } } }
