import CryptoKit
import Foundation

public struct Branch: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable { case here, server, tag }
    public let kind: Kind
    /// Without `refs/heads/` and so on; the whole name is `ref`.
    public let name: Name, ref: Name
    /// The commit. For a tag with a message `object` is the tag itself.
    public let commit: String, object: String
    public var upstream: Name?, isUpstreamGone = false, ahead = 0, behind = 0
    public let date: Date, title: String
    /// The other folder in which it is in use.
    public var usedIn: String?
    public var id: Name { ref }
}
/// Work that was put aside (stash).
public struct Aside: Sendable, Equatable, Identifiable {
    public let id: String, title: String, date: Date, number: Int
    static let note = "/novrin-way-back/putting-back"
    /// What is being brought back. With a newer commit it was finished, here or elsewhere.
    static func begun(_ r: Repo, at head: String?) -> String? {
        let w = Disk.small(r.gitDir + note)?.line.split(separator: " ").map(String.init) ?? []
        return w.count == 2 && w[1] == head && w[0].count >= 40 && w[0].allSatisfy(\.isHexDigit) ? w[0] : nil
    }
}
public struct Remote: Sendable, Equatable, Identifiable {
    public let name: String
    /// Without names and passwords.
    public let address: String, sendsTo: [String]
    /// Tells two addresses apart that look the same: with the names and passwords, byte by byte.
    let mark: String
    public var id: String { name }
}
public struct Refs: Sendable, Equatable {
    public var here: [Branch] = [], servers: [Branch] = [], tags: [Branch] = [], aside: [Aside] = [], remotes: [Remote] = [], folders: [String] = []
    public init() {}
    /// Names to show beside a commit.
    public var labels: [String: [Branch]] { Dictionary(grouping: here + servers + tags, by: \.commit) }
}

extension Repo {
    public func refs(stop: Stop? = nil) throws -> Refs {
        var out = Refs(), used: [String: String] = [:], path = ""
        for w in try ask(["worktree", "list", "--porcelain", "-z"], stop: stop).pieces {
            let s = w.exact ?? w.text
            if s.hasPrefix("worktree ") { path = String(s.dropFirst(9)); out.folders.append(path) } else if s.hasPrefix("branch "), Repo.real(path) != root { used[String(s.dropFirst(7))] = path }
        }
        let f: Name = "--format=%(refname)%00%(objectname)%00%(*objectname)%00%(objecttype)%00%(upstream)%00%(upstream:track,nobracket)%00%(creatordate:unix)%00%(contents:subject)%00%(symref)%00"
        let p = try ask(["for-each-ref", "--sort=-creatordate", f, "refs/heads", "refs/remotes", "refs/tags"], stop: stop, limit: 120, or: "The branches cannot be read.").pieces
        for i in stride(from: 0, to: p.count - 8, by: 9) {
            var r = p[i].bytes[...]
            if r.first == 10 { r = r.dropFirst() }
            let ref = Name(r), kind: Branch.Kind = r.starts(with: "refs/heads/".utf8) ? .here : r.starts(with: "refs/remotes/".utf8) ? .server : .tag
            // origin/HEAD only points to another one
            if kind == .server, !p[i + 8].bytes.isEmpty { continue }
            let name = Name(r.dropFirst(kind == .here ? 11 : kind == .server ? 13 : 10)), track = p[i + 5].text
            var b = Branch(kind: kind, name: name, ref: ref, commit: p[i + 2].bytes.isEmpty ? p[i + 1].text : p[i + 2].text, object: p[i + 1].text, date: Date(timeIntervalSince1970: Double(p[i + 6].text) ?? 0), title: p[i + 7].text)
            if !p[i + 4].bytes.isEmpty { b.upstream = Name(p[i + 4].bytes.starts(with: "refs/remotes/".utf8) ? p[i + 4].bytes.dropFirst(13) : p[i + 4].bytes[...]) }
            b.isUpstreamGone = track == "gone"
            for w in track.split(separator: ",") { let n = Int(w.split(separator: " ").last ?? "") ?? 0; if w.contains("ahead") { b.ahead = n } else if w.contains("behind") { b.behind = n } }
            b.usedIn = ref.exact.flatMap { used[$0] }
            switch kind { case .here: out.here.append(b); case .server: out.servers.append(b); case .tag: out.tags.append(b) }
        }
        out.aside = try asides(stop: stop)
        for n in try ask(["remote"], stop: stop).text.split(separator: "\n") { out.remotes.append(try remote(String(n), stop: stop)) }
        return out
    }
    func asides(stop: Stop? = nil) throws -> [Aside] {
        guard try look(["rev-parse", "--verify", "--quiet", "refs/stash"], stop: stop).isGood else { return [] }
        let p = try ask(["log", "-g", "-z", "--first-parent", "--no-show-signature", "--encoding=UTF-8", "--format=%H%x00%ct%x00%gs", "refs/stash", "--"], stop: stop, or: "What was put aside cannot be read.").pieces
        return stride(from: 0, to: p.count - 2, by: 3).enumerated().map { n, i in Aside(id: p[i].text, title: p[i + 2].text, date: Date(timeIntervalSince1970: Double(p[i + 1].text) ?? 0), number: n) }
    }
    func remote(_ n: String, stop: Stop? = nil) throws -> Remote {
        var mark = SHA256()
        func url(_ a: Name...) throws -> [String] { let r = try look(["remote", "get-url", "--all"] + a + ["--", Name(n)], stop: stop); mark.update(data: Data(SHA256.hash(data: r.out))); return r.isGood ? r.out.text.split(separator: "\n").map { Plain.masked(Plain.text(String($0))) } : [] }
        let gets = try url().first ?? "", sends = try url("--push")
        return Remote(name: n, address: gets, sendsTo: sends, mark: mark.finalize().map { String(format: "%02x", $0) }.joined())
    }
    public func isNameFree(_ n: String, tag: Bool) throws -> String? {
        guard !n.isEmpty else { return "Type a name." }
        guard !n.begins("-"), n != "HEAD", try look(["check-ref-format", Name((tag ? "refs/tags/" : "refs/heads/") + n)]).isGood else { return "Git does not take this name. Use letters, digits, “-”, “_” and “/”, and no spaces." }
        if try look(["show-ref", "--verify", "--quiet", Name((tag ? "refs/tags/" : "refs/heads/") + n)]).status == 0 { return "There is already \(tag ? "a tag" : "a branch") with this name." }
        return nil
    }
    /// The commits that would no longer be on any branch, tag or server copy if `ref` were not there.
    public func onlyIn(_ ref: Name, most: Int = 200) throws -> [Commit] {
        guard let c = try commit(ref) else { return [] }
        let others = try ask(["for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags"]).split(separator: 10).map { Name($0) }.filter { $0 != ref }
        var a = [Name(c), "--not"] + others
        if ref != "HEAD", try commit("HEAD") != nil, try look(["symbolic-ref", "-q", "HEAD"]).out.split(separator: 10).first.map({ Name($0) }) != ref { a.append("HEAD") }
        return try list(a, most: most)
    }
    /// The commits in `a` that are not in `b`.
    public func missing(_ a: String, in b: String, most: Int = 200) throws -> [Commit] { try list([Name(a), "--not", Name(b)], most: most) }
    func list(_ what: [Name], most: Int, extra: [Name] = []) throws -> [Commit] {
        let d = try ask(["log", "-z", "--topo-order", "--no-show-signature", "--encoding=UTF-8", "--no-mailmap", Name("--max-count=\(most)"), "--format=%H%x00%P%x00%an%x00%ae%x00%ct%x00%s"] + extra + ["--stdin"], input: Data(what.flatMap { $0.bytes + [10] })).pieces
        return stride(from: 0, to: d.count - 5, by: 6).map { i in Commit(id: d[i].text, parents: d[i + 1].text.split(separator: " ").map(String.init), person: d[i + 2].text, mail: d[i + 3].text, date: Date(timeIntervalSince1970: Double(d[i + 4].text) ?? 0), title: d[i + 5].text) }
    }
    func count(_ what: [Name], extra: [Name] = []) throws -> Int { Int(try ask(["rev-list", "--count"] + extra + ["--stdin"], input: Data(what.flatMap { $0.bytes + [10] })).line) ?? 0 }
    /// Whether a server already has this commit, as far as is known here.
    public func isOnServer(_ c: String) throws -> Bool { try !ask(["for-each-ref", "--count=1", "--format=x", "--contains", Name(c), "refs/remotes"]).isEmpty }
}
