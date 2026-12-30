import Foundation

/// A file in conflict: the three versions, and the file on the disk cut into pieces.
public struct Conflict: Sendable, Equatable {
    public enum Piece: Sendable, Equatable {
        case text(Data)
        /// `base` is nil when the marks in the file do not tell it.
        case block(here: Data, base: Data?, there: Data)
    }
    public enum Choice: Sendable, Equatable { case here, there, hereThere, thereHere, base, typed(String) }
    public let path: Name, clash: Entry.Clash
    /// Nil: the file does not exist on that side.
    public let base: Data?, here: Data?, there: Data?
    /// The file on the disk as it was read. Nil when there is none.
    public let disk: Data?
    public let pieces: [Piece]
    /// Why it cannot be shown by blocks.
    public enum Whole: Sendable, Equatable { case binary, link, module, tooLarge, gone, odd }
    public let whole: Whole?
    /// The file on the disk is no longer as git left it.
    public let isTouched: Bool
    public var blocks: Int { pieces.count { if case .block = $0 { true } else { false } } }

    /// The whole file with these answers, block by block. Nil as long as one is missing.
    public func result(_ c: [Choice?]) -> Data? {
        var out = Data(), n = 0
        for p in pieces {
            switch p {
            case .text(let d): out.append(d)
            case .block(let h, let b, let t):
                guard n < c.count, let x = c[n] else { return nil }
                n += 1
                switch x {
                case .here: out.append(h)
                case .there: out.append(t)
                case .hereThere: out.append(Conflict.join(h, t))
                case .thereHere: out.append(Conflict.join(t, h))
                case .base: guard let b else { return nil }; out.append(b)
                case .typed(let s):
                    // Typed text gets the line end of its surroundings
                    var s = s.replacingOccurrences(of: "\r\n", with: "\n")
                    if !s.isEmpty, !s.hasSuffix("\n") { s += "\n" }
                    if h.contains(13) || t.contains(13) { s = s.replacingOccurrences(of: "\n", with: "\r\n") }
                    out.append(Data(s.utf8))
                }
            }
        }
        return out
    }
    /// One after the other. If the first has no line end, it gets one of the same kind.
    public static func join(_ a: Data, _ b: Data) -> Data { a.isEmpty || b.isEmpty || a.last == 10 ? a + b : a + (a.contains(13) || b.contains(13) ? [13, 10] : [10]) + b }
    /// The places (line numbers from 1) where a file still has marks of a conflict.
    public static func marks(_ d: Data) -> [Int] {
        var out: [Int] = []
        for (n, l) in d.split(separator: 10, omittingEmptySubsequences: false).enumerated() { if [60, 62, 124].contains(l.first), mark(l, 7) != nil { out.append(n + 1) } }
        return out
    }
    /// The sign of a mark line: `size` times the sign, then nothing or a space.
    static func mark(_ l: Data, _ size: Int) -> UInt8? {
        guard let c = l.first, [60, 61, 62, 124].contains(c), l.count >= size, l.prefix(size).allSatisfy({ $0 == c }) else { return nil }
        let rest = l.dropFirst(size)
        return rest.isEmpty || rest.first == 32 || (rest.first == 13 && rest.count == 1) ? c : nil
    }
    /// Cuts a file with marks into pieces. Nil when the marks do not fit together.
    static func cut(_ d: Data, size: Int) -> [Piece]? {
        var out: [Piece] = [], text = Data(), here = Data(), base: Data?, there = Data(), part = 0, at = d.startIndex
        while at < d.endIndex {
            let end = d[at...].firstIndex(of: 10).map { $0 + 1 } ?? d.endIndex, l = d[at..<end]
            at = end
            switch (part, mark(l.last == 10 ? l.dropLast() : l, size)) {
            case (0, 60): if !text.isEmpty { out.append(.text(text)); text = Data() }; (here, base, there, part) = (Data(), nil, Data(), 1)
            case (0, 62), (0, 124): return nil
            case (0, _): text.append(l)
            case (1, 124): base = Data(); part = 2
            case (1, 61), (2, 61): part = 3
            case (3, 62): out.append(.block(here: here, base: base, there: there)); part = 0
            case (_, .some): return nil
            case (1, _): here.append(l)
            case (2, _): base!.append(l)
            default: there.append(l)
            }
        }
        guard part == 0 else { return nil }
        if !text.isEmpty { out.append(.text(text)) }
        return out
    }
    /// The same file with the names behind the marks taken out.
    static func bare(_ d: Data) -> Data { var out = Data(); for l in d.split(separator: 10, omittingEmptySubsequences: false) { if mark(l, 7) != nil, l.first != 61 { out.append(l.prefix(7)) } else { out.append(l) }; out.append(10) }; return out }
}

extension Repo {
    public func conflict(_ e: Entry, stop: Stop? = nil) throws -> Conflict {
        guard let clash = e.clash, let root else { throw Trouble("“\(e.path.text)” is not in conflict.") }
        var ids: [Int: (mode: String, id: String)] = [:]
        for l in try ask(["ls-files", "-u", "-z", "--", e.path], stop: stop).pieces {
            let c = l.bytes.split(separator: 9, maxSplits: 1), w = c.first.map { Name($0).text.split(separator: " ").map(String.init) } ?? []
            if c.count == 2, w.count == 3, Name(c[1]) == e.path, let n = Int(w[2]) { ids[n] = (w[0], w[1]) }
        }
        guard !ids.isEmpty else { throw Trouble("“\(e.path.text)” is no longer in conflict.", .changed) }
        let place = try? Disk.place(root, e.path), facts = place.flatMap(Disk.facts)
        func whole(_ w: Conflict.Whole, _ v: [Int: Data] = [:], disk: Data? = nil) -> Conflict { Conflict(path: e.path, clash: clash, base: v[1], here: v[2], there: v[3], disk: disk, pieces: [], whole: w, isTouched: false) }
        if ids.values.contains(where: { $0.mode == "160000" }) { return whole(.module) }
        if ids.values.contains(where: { $0.mode == "120000" }) { return whole(.link) }
        var v: [Int: Data] = [:]
        for (n, x) in ids {
            guard let size = Int(try ask(["cat-file", "-s", Name(x.id)], stop: stop).line), size <= Limits.file else { return whole(.tooLarge) }
            v[n] = try ask(["cat-file", "blob", Name(x.id)], stop: stop)
        }
        if let f = facts, f.st_size > Limits.file { return whole(.tooLarge) }
        let disk = try facts.map { _ in try Disk.read(place!, most: Limits.file) }
        guard ids[2] != nil, ids[3] != nil, let disk else { return whole(.gone, v, disk: disk) }
        if v.values.contains(where: { $0.prefix(8_000).contains(0) }) || disk.prefix(8_000).contains(0) { return whole(.binary, v, disk: disk) }

        // The merge once more, with marks longer than anything in the three texts, so that lines like “=======” cannot be misread
        let t = FileManager.default.temporaryDirectory.path + "/novrin-git-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: t, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: t) }
        for n in 1...3 { try (v[n] ?? Data()).write(to: URL(fileURLWithPath: "\(t)/\(n)")) }
        var size = 7
        for d in v.values { for l in d.split(separator: 10) { if let c = l.first, [60, 61, 62, 124].contains(c) { size = max(size, l.prefix { $0 == c }.count + 1) } } }
        func again(_ style: Name?, _ size: Int) throws -> Data {
            let r = try look(["merge-file", "-p", "-q", Name("--marker-size=\(size)")] + [style].compactMap(\.self) + [Name("\(t)/2"), Name("\(t)/1"), Name("\(t)/3")], stop: stop)
            guard r.status >= 0, r.status < 128, !r.isLate, !r.wasStopped else { throw Repo.problem(r, "The two versions could not be put together.") }
            return r.out
        }
        /// Git ends every line before a mark. When the block is the end of the file and a side has no last line end, that one is not real.
        func ends(_ p: [Conflict.Piece]) -> [Conflict.Piece] {
            guard case .block(let h, let b, let t)? = p.last else { return p }
            func cut(_ d: Data, _ whole: Data?) -> Data { guard let whole, whole.last != 10, d.last == 10 else { return d }; let x = Data(d.dropLast()); return whole.suffix(x.count) == x ? x : whole.suffix(max(0, x.count - 1)) == x.dropLast() ? Data(x.dropLast()) : d }
            return p.dropLast() + [.block(here: cut(h, v[2]), base: b.map { cut($0, v[1]) }, there: cut(t, v[3]))]
        }
        let now = Conflict.bare(disk)
        for s in ["--diff3", nil, "--zdiff3"] as [Name?] where try Conflict.bare(again(s, 7)) == now {
            if let p = Conflict.cut(try again("--diff3", size), size: size) { return Conflict(path: e.path, clash: clash, base: v[1], here: v[2], there: v[3], disk: disk, pieces: ends(p), whole: nil, isTouched: false) }
        }
        guard let p = Conflict.cut(disk, size: 7) else { return Conflict(path: e.path, clash: clash, base: v[1], here: v[2], there: v[3], disk: disk, pieces: [], whole: .odd, isTouched: true) }
        return Conflict(path: e.path, clash: clash, base: v[1], here: v[2], there: v[3], disk: disk, pieces: ends(p), whole: nil, isTouched: true)
    }
    /// Whether the file on the disk still has marks of a conflict.
    public func marks(_ p: Name) -> [Int] { root.flatMap { try? Disk.read(Disk.place($0, p), most: 256 << 20) }.map(Conflict.marks) ?? [] }
}

extension Worker {
    private func inConflict(_ p: Name) throws -> Entry {
        guard let e = try repo.state(stop: stop).clashes.first(where: { $0.path == p }) else { throw Trouble("“\(p.text)” is no longer in conflict.", .changed) }
        return e
    }
    /// Writes the result into the file. It is not solved yet by that.
    public func write(_ d: Data, for c: Conflict) throws {
        try trusted()
        _ = try inConflict(c.path)
        guard let root = repo.root, let was = c.disk else { throw Trouble("The file is not there.") }
        let at = try Disk.place(root, c.path)
        if d == was { return }
        var p = back.new("Wrote a result into “\(c.path.text)”", "(file)")
        p.kept = [.init(path: c.path, number: 0, isThere: true)]
        try back.keep(p)
        do { try Disk.replace(at, with: d, was: was, keep: back.file(p, 0)) } catch { try? back.forget(p); throw error }
        try back.finish(&p, .done)
    }
    /// Tells git that the file is solved, as it lies on the disk. `anyway`: although lines like marks are in it.
    public func solve(_ p: Name, anyway: Bool = false) throws -> Outcome {
        _ = try inConflict(p)
        guard let root = repo.root, let f = Disk.facts(try Disk.place(root, p)), !Disk.isFolder(f) else { throw Trouble("The file is not there. Choose whether to keep or delete it.") }
        let m = repo.marks(p)
        guard anyway || m.isEmpty else { throw Trouble("There are still marks of the conflict in “\(p.text)”, in line \(m.prefix(5).map(String.init).joined(separator: ", ")).") }
        try act(["add", "--", p], or: "It could not be marked as solved.")
        return .done("“\(p.text)” is solved.")
    }
    /// Takes one whole side, also when that means that the file is gone.
    public func take(_ side: Conflict.Choice, _ c: Conflict) throws -> Outcome {
        try trusted()
        let e = try inConflict(c.path)
        guard let root = repo.root, side == .here || side == .there, c.whole != .module else { throw Trouble("This version cannot solve this kind of conflict.") }
        let isThere: Bool = switch e.clash! { case .bothGone: false; case .goneThere, .addedHere: side == .here; case .goneHere, .addedThere: side == .there; default: true }
        var p = back.new("Took one side of “\(c.path.text)”", isThere ? "git checkout --\(side == .here ? "ours" : "theirs")" : "git rm")
        let at = try? Disk.place(root, c.path), f = at.flatMap(Disk.facts)
        if let f, Disk.isFolder(f) { throw Trouble("There is a folder where “\(c.path.text)” should be. This version cannot solve that.") }
        if f != nil { p.kept = [.init(path: c.path, number: 0, isThere: true)] }
        try back.keep(p)
        if let at, f != nil { try Disk.move(at, back.file(p, 0)) }
        do {
            if isThere {
                try act(["checkout", side == .here ? "--ours" : "--theirs", "--", c.path], or: "This side could not be taken.")
                try act(["add", "--", c.path], or: "It could not be marked as solved.")
            } else { try act(["rm", "-q", "--cached", "--", c.path], or: "The file could not be taken out.") }
        } catch { if let at, f != nil { if Disk.facts(at) != nil { _ = Disk.with(at, unlink) }; try? Disk.move(back.file(p, 0), at) }; if Disk.facts(back.file(p, 0)) != nil { try? back.finish(&p, .done) } else { try? back.forget(p) }; throw error }
        try back.finish(&p, .done)
        return .done(isThere ? "“\(c.path.text)” is solved." : "“\(c.path.text)” is deleted.")
    }
}
