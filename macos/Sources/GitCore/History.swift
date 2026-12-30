import Foundation

public struct Commit: Sendable, Identifiable, Equatable {
    public let id: String, parents: [String], person: String, mail: String, date: Date, title: String
    /// The name the file had then, in the history of one file.
    public var file: Name?
}
public struct Detail: Sendable, Equatable {
    public let commit: Commit
    public let message: String, author: String, authorDate: Date, committer: String
    public let files: [Changed]
    public var isMerge: Bool { commit.parents.count > 1 }
}
/// A file that is different between two states.
public struct Changed: Sendable, Equatable, Identifiable {
    public let path: Name, from: Name?, kind: Entry.Kind, isModule: Bool
    public var id: Name { path }
}
public struct Search: Sendable, Equatable {
    public var text = "", person = "", file = "", since: Date?, until: Date?
    /// Only the history of exactly this file, through its earlier names.
    public var only: Name?
    /// Only what is in this commit or branch; otherwise all branches and tags.
    public var tip: String?
    public init() {}
    /// Whether commits are left out, so that lines between them would be wrong.
    public var isFiltering: Bool { !text.isEmpty || !person.isEmpty || !file.isEmpty || since != nil || until != nil || only != nil }
}

/// Finds a part of a path, whether written in capitals or not.
struct Like: Sendable {
    private let part: [UInt8], text: String?
    init(_ s: String) { part = Array(s.lowercased().utf8); text = part.allSatisfy { $0 < 128 } ? nil : s.lowercased() }
    func fits(_ n: UnsafeBufferPointer<UInt8>) -> Bool {
        if let text { return String(decoding: n, as: UTF8.self).lowercased().contains(text) }
        guard let first = part.first else { return true }
        guard n.count >= part.count else { return false }
        func low(_ b: UInt8) -> UInt8 { b >= 65 && b <= 90 ? b | 32 : b }
        next: for i in 0...(n.count - part.count) where low(n[i]) == first {
            for k in 1..<max(part.count, 1) where low(n[i + k]) != part[k] { continue next }
            return true
        }
        return false
    }
}

/// The lines beside the history. For each commit: its lane, and which lanes come in from above, pass, and go out below.
public struct Graph: Sendable {
    public struct Row: Sendable, Equatable { public var lane: UInt16, up: [UInt16], pass: [UInt16], down: [UInt16] }
    private var lanes: [String?] = []
    public init() {}
    public mutating func next(_ c: Commit) -> Row {
        let mine = lanes.indices.filter { lanes[$0] == c.id }
        var row = Row(lane: 0, up: mine.map(UInt16.init), pass: [], down: [])
        let lane: Int
        if let m = mine.first { lane = m } else if let f = lanes.firstIndex(where: { $0 == nil }) { lane = f } else { lane = lanes.count; lanes.append(nil) }
        row.lane = UInt16(lane)
        for m in mine { lanes[m] = nil }
        row.pass = lanes.indices.filter { lanes[$0] != nil }.map(UInt16.init)
        for (n, p) in c.parents.enumerated() {
            if let l = lanes.firstIndex(of: p) { row.down.append(UInt16(l)); continue }
            let l: Int
            if n == 0 || lanes[lane] == nil { l = lane } else if let f = lanes.firstIndex(where: { $0 == nil }) { l = f } else { l = lanes.count; lanes.append(nil) }
            lanes[l] = p
            row.down.append(UInt16(l))
        }
        while let l = lanes.last, l == nil { lanes.removeLast() }
        return row
    }
}

extension Repo {
    private static let form: Name = "%H%x00%P%x00%an%x00%ae%x00%ct%x00%s"
    /// Hands over the commits piece by piece, newest first. Ends early when `use` says false.
    public func history(_ s: Search = Search(), most: Int = Limits.commits, stop: Stop? = nil, use: @escaping ([Commit]) -> Bool) throws {
        if s.tip == nil, try !look(["for-each-ref", "--count=1", "--format=x", "refs/heads", "refs/remotes", "refs/tags"], stop: stop).out.isEmpty == false, try commit("HEAD", stop: stop) == nil { return }
        var a: [Name] = ["log", "-z", "--topo-order", "--encoding=UTF-8", "--no-color", "--no-show-signature", "--no-ext-diff", "--no-textconv", "--no-notes", "--no-mailmap"]
        // Git can match names itself, but looks through every folder for it; its plain list of names is many times quicker
        let namesAsked = s.only == nil && !s.file.isEmpty
        if s.person.isEmpty, !namesAsked { a.append(Name("--max-count=\(most)")) }
        a.append("--format=" + (namesAsked ? "%x00" : "") + Repo.form + (s.only != nil ? "%x00" : ""))
        if namesAsked { a += ["--name-only", "--no-renames"] }
        if !s.text.isEmpty { a += ["--regexp-ignore-case", "--fixed-strings", "--grep=" + Name(s.text)] }
        if let d = s.since { a.append(Name("--since-as-filter=@\(Int(d.timeIntervalSince1970))")) }
        if let d = s.until { a.append(Name("--until=@\(Int(d.timeIntervalSince1970))")) }
        if s.only != nil { a += ["--follow", "--name-only"] }
        if let t = s.tip { a += ["--end-of-options", Name(t)] } else {
            a += ["--branches", "--remotes", "--tags"]
            if try commit("HEAD", stop: stop) != nil { a.append("HEAD") }
        }
        a.append("--")
        if let o = s.only { a.append(o) }
        var reader = Reader(hasFile: s.only != nil, like: namesAsked ? Like(s.file) : nil), names: [String: String] = [:], count = 0, isEnough = false
        let person = s.person.lowercased(), inner = Stop()
        func hand(_ all: [Commit]) {
            var c = person.isEmpty ? all : all.filter { $0.person.lowercased().contains(person) || $0.mail.lowercased().contains(person) }
            if count + c.count > most { c = Array(c.prefix(most - count)) }
            count += c.count
            if !c.isEmpty, !isEnough, !use(c) || count >= most { isEnough = true; inner.now() }
        }
        struct Enough: Error {}
        do {
            let r = try look(a, stop: stop, limit: nil, onOut: { b in
                if isEnough { throw Enough() }
                reader.take(b, &names)
                if reader.done.count >= 2_000 || count == 0 { hand(reader.done); reader.done = [] }
            })
            guard r.isGood else { throw Repo.problem(r, "The history cannot be read.") }
        } catch is Enough { return }
        try reader.finish(&names)
        hand(reader.done)
    }
    /// Takes the stream of `log -z` apart: six fields for a commit, and one or two more with a file name.
    private struct Reader {
        let hasFile: Bool, like: Like?
        /// With `like`: the fields of the commit at hand, and whether one of its files fits.
        var open: [[UInt8]] = [], isFound = false
        var rest: [UInt8] = [], fields: [ArraySlice<UInt8>] = [], done: [Commit] = []
        init(hasFile: Bool, like: Like?) { self.hasFile = hasFile; self.like = like }
        mutating func take(_ b: UnsafeRawBufferPointer, _ names: inout [String: String]) {
            rest.append(contentsOf: b)
            read(&names)
        }
        mutating func finish(_ names: inout [String: String]) throws {
            if !rest.isEmpty { rest.append(0); read(&names) }
            if like != nil { close(&names) }
            guard rest.isEmpty, open.isEmpty else { throw Trouble("Git answered in a way this app does not understand.") }
        }
        /// Every commit begins with an empty piece, then come its six fields, then the names of its files, which are never empty.
        private mutating func readNames(_ names: inout [String: String], _ like: Like) {
            var at = 0
            rest.withUnsafeBufferPointer { p in
                while at < p.count, let z = memchr(p.baseAddress! + at, 0, p.count - at) {
                    let end = p.baseAddress!.distance(to: z.assumingMemoryBound(to: UInt8.self))
                    let piece = UnsafeBufferPointer(rebasing: p[at..<end])
                    at = end + 1
                    if open.count == 7 {
                        if piece.isEmpty { close(&names); open = [[]] } else if !isFound { isFound = like.fits(piece.first == 10 ? UnsafeBufferPointer(rebasing: piece.dropFirst()) : piece) }
                    } else { open.append(Array(piece)) }
                }
            }
            rest.removeFirst(at)
        }
        private mutating func close(_ names: inout [String: String]) {
            guard open.count == 7 else { return }
            if isFound { done.append(Reader.commit(open[1...].map { String(decoding: $0, as: UTF8.self) }, &names)) }
            open = []
            isFound = false
        }
        private static func commit(_ f: [String], _ names: inout [String: String]) -> Commit {
            func shared(_ s: String) -> String { let x = Plain.text(s); if let y = names[x] { return y }; names[x] = x; return x }
            return Commit(id: f[0], parents: f[1].isEmpty ? [] : f[1].split(separator: " ").map(String.init), person: shared(f[2]), mail: shared(f[3]), date: Date(timeIntervalSince1970: Double(f[4]) ?? 0), title: Plain.text(f[5]))
        }
        private mutating func read(_ names: inout [String: String]) {
            if let like { return readNames(&names, like) }
            let need = hasFile ? 8 : 6
            var from = 0, at = 0, f: [Range<Int>] = []
            f.reserveCapacity(need)
            rest.withUnsafeBufferPointer { p in
                while at < p.count, let z = memchr(p.baseAddress! + at, 0, p.count - at) {
                    let end = p.baseAddress!.distance(to: z.assumingMemoryBound(to: UInt8.self))
                    f.append(at..<end)
                    at = end + 1
                    guard f.count == need else { continue }
                    var c = Reader.commit(f[..<6].map { String(decoding: UnsafeBufferPointer(rebasing: p[$0]), as: UTF8.self) }, &names)
                    if hasFile { let n = p[f[7]]; c.file = Name(n.first == 10 ? n.dropFirst() : n) }
                    done.append(c)
                    f.removeAll(keepingCapacity: true)
                    from = at
                }
            }
            rest.removeFirst(from)
        }
    }

    public func detail(_ id: String, stop: Stop? = nil) throws -> Detail {
        let p = try ask(["log", "-1", "--encoding=UTF-8", "--no-show-signature", "--no-notes", "--no-mailmap", "--format=" + Repo.form + "%x00%an <%ae>%x00%at%x00%cn <%ce>%x00%B", "--end-of-options", Name(id), "--"], stop: stop, or: "This commit cannot be read.").pieces
        guard p.count >= 10 else { throw Trouble("This commit cannot be read.") }
        func s(_ n: Int) -> String { String(decoding: p[n].bytes, as: UTF8.self) }
        let c = Commit(id: s(0), parents: s(1).split(separator: " ").map(String.init), person: Plain.text(s(2)), mail: Plain.text(s(3)), date: Date(timeIntervalSince1970: Double(s(4)) ?? 0), title: Plain.text(s(5)))
        return Detail(commit: c, message: Plain.lines(s(9)).trimmingCharacters(in: .whitespacesAndNewlines), author: Plain.text(s(6)), authorDate: Date(timeIntervalSince1970: Double(s(7)) ?? 0), committer: Plain.text(s(8)), files: try changed(c.parents.first ?? emptyTree, c.id, stop: stop))
    }
    /// The files that are different. `b` nil means the files as they are now.
    public func changed(_ a: String, _ b: String?, stop: Stop? = nil) throws -> [Changed] {
        let p = try ask(["diff", "--raw", "-z", "-M", "--no-abbrev", "--no-color", "--no-ext-diff", "--ignore-submodules=dirty", "-O/dev/null", Name(a)] + [b.map { Name($0) }].compactMap(\.self) + ["--"], stop: stop, or: "The two states cannot be compared.").pieces
        var out: [Changed] = [], i = 0
        while i + 1 < p.count {
            let w = p[i].text.split(separator: " ")
            guard w.count == 5, let k = w[4].first.flatMap(Entry.Kind.init) else { throw Trouble("Git answered in a way this app does not understand.", details: p[i].text) }
            let two = k == .renamed || k == .copied
            guard i + (two ? 2 : 1) < p.count else { break }
            out.append(Changed(path: p[i + (two ? 2 : 1)], from: two ? p[i + 1] : nil, kind: k, isModule: w[0].hasSuffix("160000") || w[1] == "160000"))
            i += two ? 3 : 2
        }
        return out
    }

    public struct Written: Sendable { public let line: String, commit: Int }
    public struct Blame: Sendable { public var commits: [Commit] = [], lines: [Written] = [] }
    /// Who wrote which line. Work that is not in a commit has the number 000….
    public func blame(_ p: Name, at tip: String? = nil, stop: Stop? = nil) throws -> Blame {
        let d = try ask(["blame", "--porcelain", "--no-textconv", "--encoding=UTF-8"] + [tip.map { Name($0) }].compactMap(\.self) + ["--", p], stop: stop, limit: 300, most: 64 << 20, or: "Git cannot say who wrote the lines of this file.")
        var out = Blame(), known: [String: Int] = [:], facts: [String: (String, String, Date, String)] = [:], order: [String] = [], now = "", person = "", mail = "", date = Date.distantPast, title = ""
        for l in d.split(separator: 10, omittingEmptySubsequences: false) {
            if l.first == 9 {
                if facts[now] == nil { facts[now] = (person, mail, date, title); known[now] = order.count; order.append(now) }
                var t = l.dropFirst(); if t.last == 13 { t = t.dropLast() }
                let s = String(data: t.prefix(Limits.shown * 4), encoding: .utf8) ?? String(data: t.prefix(Limits.shown * 4), encoding: .isoLatin1) ?? ""
                out.lines.append(Written(line: s.replacingOccurrences(of: "\t", with: "    ").prefix(Limits.shown).split(separator: "\r", omittingEmptySubsequences: false).map { Plain.text(String($0)) }.joined(separator: "‹D›"), commit: known[now]!))
                if out.lines.count > Limits.lines { throw Trouble("This file has too many lines for this.", .tooLarge) }
                continue
            }
            let s = String(decoding: l, as: UTF8.self)
            if s.hasPrefix("author ") { person = String(s.dropFirst(7)) } else if s.hasPrefix("author-mail ") { mail = String(s.dropFirst(12)).trimmingCharacters(in: ["<", ">"]) } else if s.hasPrefix("author-time ") { date = Date(timeIntervalSince1970: Double(s.dropFirst(12)) ?? 0) } else if s.hasPrefix("summary ") { title = String(s.dropFirst(8)) } else if let w = s.split(separator: " ").first, w.count >= 40, w.allSatisfy(\.isHexDigit) { now = String(w) }
        }
        out.commits = order.map { let f = facts[$0]!; let isOwn = $0.allSatisfy { $0 == "0" }; return Commit(id: $0, parents: [], person: isOwn ? "Not in a commit yet" : Plain.text(f.0), mail: isOwn ? "" : Plain.text(f.1), date: f.2, title: isOwn ? "" : Plain.text(f.3)) }
        return out
    }
}
