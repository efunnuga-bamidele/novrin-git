import Foundation
import Testing
@testable import GitCore

/// Repositories of the tests, in a temporary folder with a home of their own. Nothing of the user's git is used.
final class Bench: @unchecked Sendable {
    let base: String, git: Git
    init(_ config: String = "[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n") throws {
        base = Repo.real(FileManager.default.temporaryDirectory.path)! + "/novrin-git-test-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: base + "/home", withIntermediateDirectories: true)
        try Data(config.utf8).write(to: URL(fileURLWithPath: base + "/home/.gitconfig"))
        var e = Git.outside(["HOME": base + "/home", "TMPDIR": base, "PATH": "/usr/bin:/bin"])
        e["GIT_CONFIG_NOSYSTEM"] = "1"
        #expect(!e.keys.contains("SSH_AUTH_SOCK"))
        git = try Git.find(env: e)
    }
    deinit { if base.contains("/novrin-git-test-") { try? FileManager.default.removeItem(atPath: base) } }
    @discardableResult func run(_ args: [Name], in f: String, input: Data? = nil, good: Bool = true) throws -> String {
        let at = try #require(Repo.real(f))
        try #require(at == base || at.utf8.starts(with: (base + "/").utf8), "only inside the test folder")
        var e = git.env
        e["GIT_CEILING_DIRECTORIES"] = base
        let r = try Runner.run(.init(program: git.path, args: args, env: e, folder: at, input: input, limit: 60))
        if good, r.status != 0 { throw Trouble("git \(args.map(\.text)): \(r.error) \(r.out.text)") }
        return r.out.text
    }
    func make(_ n: String = "r") throws -> Box { let p = base + "/" + n; try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true); try run(["init", "-q"], in: p); return Box(self, p) }
}
/// One repository of a test.
struct Box {
    let bench: Bench, path: String
    init(_ b: Bench, _ p: String) { (bench, path) = (b, p) }
    @discardableResult func git(_ a: Name..., good: Bool = true) throws -> String { try bench.run(a, in: path, good: good) }
    func write(_ n: String, _ s: String) throws { try write(n, Data(s.utf8)) }
    func write(_ n: String, _ d: Data) throws { let p = path + "/" + n; try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true); try d.write(to: URL(fileURLWithPath: p)) }
    func read(_ n: String) -> String? { FileManager.default.contents(atPath: path + "/" + n).map { String(decoding: $0, as: UTF8.self) } }
    func remove(_ n: String) throws { try FileManager.default.removeItem(atPath: path + "/" + n) }
    func has(_ n: String) -> Bool { Disk.facts(Name(path + "/" + n)) != nil }
    @discardableResult func commit(_ m: String, _ files: [String: String] = [:]) throws -> String { for (n, s) in files { try write(n, s) }; try git("add", "-A"); try git("commit", "-q", "--allow-empty", "-m", Name(m)); return try git("rev-parse", "HEAD").trimmingCharacters(in: .newlines) }
    func hook(_ n: String, _ s: String) throws { try write(".git/hooks/" + n, "#!/bin/sh\n" + s + "\n"); chmod(path + "/.git/hooks/" + n, 0o755) }
    var repo: Repo { get throws { try Repo(path, git: bench.git) } }
    var state: State { get throws { var r = try repo; r.use(try Programs(r)); return try r.state() } }
    var worker: Worker { get throws { let r = try repo; return Worker(r, trusted: try Programs(r).fingerprint) } }
    func entry(_ n: String) throws -> Entry { try #require(try state.entries.first { $0.path == Name(n) }) }
    func branch(_ n: String) throws -> Branch { let r = try repo.refs(); return try #require((r.here + r.servers + r.tags).first { $0.name == Name(n) }) }
    var head: String { get throws { try git("rev-parse", "HEAD").trimmingCharacters(in: .newlines) } }
    var points: [Point] { get throws { WayBack(try repo).points().all } }
    /// Everything: files, index, commits of the branches.
    var print: [String] { get throws {
        let e = FileManager.default.enumerator(atPath: path)!
        var out: [String] = []
        while let x = e.nextObject() as? String { if x == ".git" { e.skipDescendants(); continue }; if e.fileAttributes?[.type] as? FileAttributeType != .typeDirectory { out.append("\(x) \(FileManager.default.contents(atPath: path + "/" + x)?.base64EncodedString() ?? "-") \(Disk.facts(Name(path + "/" + x))!.st_mode)") } }
        return try out.sorted() + [git("ls-files", "-s"), git("symbolic-ref", "-q", "HEAD", good: false), git("rev-parse", "HEAD", good: false), git("for-each-ref", "refs/heads", "refs/tags")]
    } }
    var isWhole: Bool { get throws { try !git("fsck", "--no-dangling", "--no-progress").contains("missing") } }
}
func trouble(_ k: Trouble.Kind? = nil, _ go: () throws -> Void, _ at: SourceLocation = #_sourceLocation) {
    do { try go(); Issue.record("this should have been refused", sourceLocation: at) } catch let t as Trouble { if let k { #expect(t.kind == k, "\(t.text) \(t.details)", sourceLocation: at) } } catch { Issue.record(error, sourceLocation: at) }
}
