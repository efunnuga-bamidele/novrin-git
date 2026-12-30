import Foundation

/// One file with unsaved work.
public struct Entry: Sendable, Equatable, Identifiable {
    public enum Kind: Character, Sendable { case changed = "M", type = "T", added = "A", gone = "D", renamed = "R", copied = "C", new = "?"
        public var word: String { switch self { case .changed: "changed"; case .type: "other kind"; case .added: "new"; case .gone: "deleted"; case .renamed: "renamed"; case .copied: "copied"; case .new: "new" } }
    }
    public enum Clash: String, Sendable { case both = "UU", bothAdded = "AA", bothGone = "DD", goneThere = "UD", goneHere = "DU", addedHere = "AU", addedThere = "UA" }
    public let path: Name
    /// The name in the last commit, for a renamed one.
    public var from: Name?
    /// What the next commit does with it, and what is not in the next commit.
    public var staged: Kind?, unstaged: Kind?, clash: Clash?
    public var isModule = false
    /// The contents in the last commit and in the next one, as git numbers them.
    public var headID = "", indexID = "", indexMode = ""
    public var id: Name { path }
    /// The next commit holds a version of it that is nowhere else.
    var isOnlyInIndex: Bool { staged != nil && staged != .gone && unstaged != nil }
    /// A folder that is a repository of its own.
    public var isForeign: Bool { path.bytes.last == 47 }
}

/// Something begun and not finished.
public struct Operation: Sendable, Equatable {
    public enum Kind: String, Sendable, Codable { case merge, rebase, pick, revert, putBack, mail, bisect
        public var word: String { switch self { case .merge: "Merge"; case .rebase: "Moving commits"; case .pick: "Taking over a commit"; case .revert: "Undoing a commit"; case .putBack: "Bringing back what was put aside"; case .mail: "Taking in patches"; case .bisect: "Searching for a bad commit" } }
        public var git: String { switch self { case .merge: "merge"; case .rebase: "rebase"; case .pick: "cherry-pick"; case .revert: "revert"; case .putBack: "stash apply"; case .mail: "am"; case .bisect: "bisect" } }
    }
    public let kind: Kind
    /// The names of the two sides in a conflict.
    public var here: String, there: String
    /// The commit from which it began, when git knows it.
    public var before: String?, other: String?
    public var step = 0, steps = 0, message = ""
}

public struct State: Sendable, Equatable {
    /// Nil when no branch is chosen (detached).
    public var branch: Name?
    /// Nil before the first commit.
    public var head: String?
    public var upstream: Name?, isUpstreamGone = false, ahead = 0, behind = 0, aside = 0
    public var entries: [Entry] = []
    public var operation: Operation?
    public var lock: Date?
    /// The repository uses filters, and they are off because it is not trusted.
    public var filtersAreOff = false
    public var staged: [Entry] { entries.filter { $0.staged != nil && $0.clash == nil } }
    public var unstaged: [Entry] { entries.filter { $0.unstaged != nil && $0.clash == nil } }
    public var clashes: [Entry] { entries.filter { $0.clash != nil } }
    /// No changed files that git knows. New files may be there.
    public var isClean: Bool { !entries.contains { $0.unstaged != .new } }
    /// What the next commit would be made of.
    public var chosen: [String] { [branch?.text ?? "", head ?? ""] + staged.map { "\($0.path.bytes) \($0.from?.bytes ?? []) \($0.staged!.rawValue) \($0.indexID) \($0.indexMode)" } }
}

extension Repo {
    public func state(stop: Stop? = nil) throws -> State {
        var s = State()
        guard root != nil else {
            let b = try look(["symbolic-ref", "-q", "HEAD"], stop: stop)
            s.branch = b.isGood ? Name(b.out.dropLast().dropFirst(11)) : nil
            s.head = try commit("HEAD", stop: stop)
            return s
        }
        let d = try ask(["status", "--porcelain=v2", "-z", "--branch", "--show-stash", "--ahead-behind", "--untracked-files=all", "--ignore-submodules=dirty", "--renames"], stop: stop, limit: 120, or: "The state of this repository cannot be read.")
        try s.read(d)
        if s.branch == "(detached)", try !look(["symbolic-ref", "-q", "HEAD"], stop: stop).isGood { s.branch = nil }
        s.operation = operation(s)
        if let f = Disk.facts(Name(gitDir + "/index.lock")) { s.lock = Date(timeIntervalSince1970: Double(f.st_mtimespec.tv_sec)) }
        if !usesFilters { s.filtersAreOff = try look(["config", "--get-regexp", "--name-only", #"^filter\..*\.(clean|process)$"#], stop: stop).status == 0 && attributesNameFilters() }
        return s
    }
    private func attributesNameFilters() -> Bool {
        for p in [root! + "/.gitattributes", commonDir + "/info/attributes"] { if let d = Disk.small(p), d.text.contains("filter=") { return true } }
        return false
    }
    private func small(_ n: String) -> String? { Disk.small(gitDir + "/" + n).map { Plain.lines($0.text).trimmingCharacters(in: .whitespacesAndNewlines) } }
    private func has(_ n: String) -> Bool { Disk.facts(Name(gitDir + "/" + n)) != nil }
    /// A commit in words: the branch it is the end of, or its first line.
    func title(_ id: String) -> String {
        if let r = try? look(["for-each-ref", "--count=1", "--format=%(refname:short)", "--points-at", Name(id), "refs/heads", "refs/remotes", "refs/tags"]), r.isGood, !r.out.isEmpty { return "“\(Plain.text(r.out.line))”" }
        if let r = try? look(["log", "-1", "--format=%h %s", "--encoding=UTF-8", "--end-of-options", Name(id)]), r.isGood { return "commit " + Plain.text(r.out.line) }
        return "commit " + id.prefix(8)
    }
    func operation(_ s: State) -> Operation? {
        let mine = s.branch.map { "“\($0.text)”" } ?? "the present commit"
        func message() -> String { small("MERGE_MSG") ?? "" }
        if has("rebase-merge") || has("rebase-apply") {
            let f = has("rebase-merge") ? "rebase-merge" : "rebase-apply"
            if has("rebase-apply/applying") { return Operation(kind: .mail, here: mine, there: "the patch", before: small("rebase-apply/abort-safety")) }
            let name = small(f + "/head-name").map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : "the present commit" } ?? "your branch", at = small("REBASE_HEAD")
            var o = Operation(kind: .rebase, here: small(f + "/onto").map(title) ?? "the other branch", there: at.map { "your " + title($0) } ?? "your commit", before: small(f + "/orig-head"), other: at)
            o.step = Int(small(f + (f == "rebase-merge" ? "/msgnum" : "/next")) ?? "") ?? 0
            o.steps = Int(small(f + (f == "rebase-merge" ? "/end" : "/last")) ?? "") ?? 0
            o.message = name
            return o
        }
        if let m = small("MERGE_HEAD") { let n = m.split(separator: "\n").map(String.init); return Operation(kind: .merge, here: mine, there: n.map(title).joined(separator: ", "), before: s.head, other: n.first, message: message()) }
        if let c = small("CHERRY_PICK_HEAD") { return Operation(kind: .pick, here: mine, there: title(c), before: s.head, other: c, message: message()) }
        if let c = small("REVERT_HEAD") { return Operation(kind: .revert, here: mine, there: "without " + title(c), before: s.head, other: c, message: message()) }
        if let a = Aside.begun(self, at: s.head), !s.isClean { return Operation(kind: .putBack, here: mine, there: "what was put aside", before: s.head, other: a) }
        if has("BISECT_LOG") { return Operation(kind: .bisect, here: mine, there: "") }
        return nil
    }
}

extension State {
    mutating func read(_ d: Data) throws {
        let p = d.pieces
        var i = 0
        func odd() -> Trouble { Trouble("Git answered in a way this app does not understand.", details: i < p.count ? p[i].text : "") }
        while i < p.count {
            let b = p[i].bytes
            guard let c = b.first else { throw odd() }
            /// The first `n` words, and what is after them.
            func words(_ n: Int) throws -> ([String], Name) {
                let w = b.split(separator: 32, maxSplits: n, omittingEmptySubsequences: false)
                guard w.count == n + 1 else { throw odd() }
                return (w.dropLast().map { String(decoding: $0, as: UTF8.self) }, Name(w[n]))
            }
            func kinds(_ xy: String) -> (Entry.Kind?, Entry.Kind?) { (xy.first.flatMap(Entry.Kind.init), xy.last.flatMap(Entry.Kind.init)) }
            switch c {
            case 35:
                let s = Name(b.dropFirst(2)), w = s.bytes.split(separator: 32, maxSplits: 1).map { Name($0) }
                guard w.count == 2 else { break }
                switch w[0] {
                case "branch.oid": head = w[1] == "(initial)" ? nil : w[1].text
                case "branch.head": branch = w[1]
                case "branch.upstream": upstream = w[1]; isUpstreamGone = true
                case "branch.ab":
                    let n = w[1].text.split(separator: " ").compactMap { Int($0) }
                    if n.count == 2 { (ahead, behind, isUpstreamGone) = (n[0], -n[1], false) }
                case "stash": aside = Int(w[1].text) ?? 0
                default: break
                }
            case 49, 50:
                let (w, path) = try words(c == 49 ? 8 : 9), k = kinds(w[1])
                var e = Entry(path: path, staged: k.0, unstaged: k.1, isModule: w[2].hasPrefix("S"), headID: w[6], indexID: w[7], indexMode: w[4])
                if c == 50 { i += 1; guard i < p.count else { throw odd() }; e.from = p[i] }
                entries.append(e)
            case 117:
                let (w, path) = try words(10)
                guard let k = Entry.Clash(rawValue: w[1]) else { throw odd() }
                entries.append(Entry(path: path, clash: k, isModule: w[2].hasPrefix("S") || w[3...5].contains("160000")))
            case 63: entries.append(Entry(path: Name(b.dropFirst(2)), unstaged: .new))
            default: throw odd()
            }
            i += 1
        }
        // An unborn branch has an upstream without numbers; that is not one that disappeared
        if head == nil { isUpstreamGone = false }
    }
}
