import Foundation

/// The difference of one file, with the whole file around it: both sides are known byte for byte.
public struct Patch: Sendable, Equatable {
    public enum Kind: UInt8, Sendable { case same = 32, gone = 45, new = 43 }
    public struct Line: Sendable, Equatable {
        public let kind: Kind
        /// Without the line end, but with a carriage return if there is one.
        let from: Int32, to: Int32
        public var hasEnd = true
    }
    /// Why single lines cannot be chosen.
    public enum Whole: Sendable, Equatable { case binary, tooLarge, link, module, type, filter, empty }
    let bytes: Data
    public private(set) var lines: [Line] = []
    public var whole: Whole?
    public private(set) var oldMode: String?, newMode: String?
    public var isModeOnly: Bool { oldMode != nil && newMode != nil && oldMode != newMode && !lines.contains { $0.kind != .same } }
    /// The text is not UTF-8 and shown as Latin.
    public private(set) var isGuessed = false

    public static func none(_ w: Whole) -> Patch { var p = Patch(bytes: Data()); p.whole = w; return p }
    private init(bytes: Data) { self.bytes = bytes }

    init(_ d: Data) throws {
        bytes = Data(d)
        try bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var i = 0, isBody = false, files = 0
            while i < b.count {
                let end = memchr(b.baseAddress! + i, 10, b.count - i).map { b.baseAddress!.distance(to: UnsafeRawPointer($0)) } ?? b.count
                let first = b[i]
                if isBody, first == 32 || first == 45 || first == 43 {
                    lines.append(Line(kind: Kind(rawValue: first)!, from: Int32(i + 1), to: Int32(end)))
                } else if isBody, first == 92 { if !lines.isEmpty { lines[lines.count - 1].hasEnd = false } } else {
                    let s = String(decoding: b[i..<min(end, i + 200)], as: UTF8.self)
                    if s.hasPrefix("@@ ") { if isBody { throw Trouble("The difference came in pieces.") }; isBody = true } else if s.hasPrefix("diff --git ") { files += 1; isBody = false } else if s.hasPrefix("old mode ") { oldMode = String(s.dropFirst(9)) } else if s.hasPrefix("new mode ") { newMode = String(s.dropFirst(9)) } else if s.hasPrefix("new file mode ") { newMode = String(s.dropFirst(14)) } else if s.hasPrefix("deleted file mode ") { oldMode = String(s.dropFirst(18)) } else if s.hasPrefix("index "), let m = s.split(separator: " ").last, m.count == 6, oldMode == nil, newMode == nil { (oldMode, newMode) = (String(m), String(m)) } else if s.hasPrefix("Binary files ") { whole = .binary }
                }
                i = end + 1
            }
            if files > 1 { whole = .type }
        }
        if [oldMode, newMode].contains("160000") { whole = .module } else if [oldMode, newMode].contains("120000") { whole = whole ?? .link }
        if lines.isEmpty, whole == nil { whole = .empty }
        if lines.count > Limits.lines { whole = .tooLarge }
        isGuessed = utf8(bytes) == nil && lines.contains { utf8(content($0)) == nil }
    }
    public func content(_ l: Line) -> Data { bytes[Int(l.from)..<Int(l.to)] }
    /// For the screen, at most `Limits.shown` characters.
    public func text(_ l: Line) -> String {
        var d = content(l)
        if d.last == 13 { d = d.dropLast() }
        let cut = d.count > Limits.shown * 4
        if cut { d = d.prefix(Limits.shown * 4) }
        var s = isGuessed ? String(data: d, encoding: .isoLatin1) ?? "" : String(decoding: d, as: UTF8.self)
        if cut || s.count > Limits.shown { s = String(s.prefix(Limits.shown)) + "…" }
        return s.contains("\t") ? s.split(separator: "\t", omittingEmptySubsequences: false).map { Plain.text(String($0)) }.joined(separator: "    ") : Plain.text(s)
    }
    public func endsWithReturn(_ l: Line) -> Bool { content(l).last == 13 }

    /// Blocks: neighbouring lines that are not the same on both sides.
    public var blocks: [Range<Int>] {
        var out: [Range<Int>] = [], from: Int?
        for (n, l) in lines.enumerated() { if l.kind != .same { from = from ?? n } else if let f = from { out.append(f..<n); from = nil } }
        if let f = from { out.append(f..<lines.count) }
        return out
    }
    /// One whole side.
    public func side(_ k: Kind) -> Data { compose { _ in k == .new } }
    /// The old text with the chosen changes in it. None gives exactly the old side, all exactly the new one.
    public func compose(_ takes: (Int) -> Bool) -> Data {
        var kept: [Int] = []
        for (n, l) in lines.enumerated() where l.kind == .same || (l.kind == .new) == takes(n) { kept.append(n) }
        var out = Data(capacity: bytes.count), before = false
        for (k, n) in kept.enumerated() {
            let c = content(lines[n])
            out.append(c)
            if lines[n].hasEnd { out.append(10) } else if k < kept.count - 1 {
                // It was the last line and no longer is
                if before, c.last != 13 { out.append(13) }
                out.append(10)
            }
            before = c.last == 13
        }
        return out
    }
}

/// What is compared with what.
public enum Source: Sendable, Equatable, Hashable {
    /// Work that is not in the next commit; what is in the next commit; a new file.
    case unstaged(Name), staged(Name, from: Name?), new(Name)
    /// Two commits; `new` nil means the files as they are now.
    case between(String, String?, Name, from: Name?)
    public var path: Name { switch self { case .unstaged(let p), .staged(let p, _), .new(let p), .between(_, _, let p, _): p } }
}

extension Repo {
    private static let plain: [Name] = ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--full-index", "--submodule=short", "--ignore-submodules=dirty", "--src-prefix=a/", "--dst-prefix=b/", "--ws-error-highlight=none", "--no-color-moved", "-O/dev/null", "--diff-algorithm=histogram"]
    func raw(_ s: Source, context: Int = 1_000_000_000, stop: Stop? = nil) throws -> Data {
        var a = Repo.plain + [Name("-U\(context)")], good: Set<Int32> = [0]
        switch s {
        case .unstaged(let p): a += ["--no-renames", "--", p]
        case .staged(let p, let f): a += ["--cached", "-M"] + ["--"] + [f, p].compactMap(\.self)
        case .new(let p): a += ["--no-index", "--", "/dev/null", "./" + p]; good = [0, 1]
        case .between(let x, let y, let p, let f): a += ["-M"] + [Name(x)] + [y.map { Name($0) }].compactMap(\.self) + ["--"] + [f, p].compactMap(\.self)
        }
        return try ask(a, stop: stop, most: Limits.patch, good: good, or: "The difference of “\(s.path.text)” cannot be read.")
    }
    public func patch(_ s: Source, stop: Stop? = nil) throws -> Patch {
        if s.path.bytes.last == 47 { return .none(.module) }
        let size: (Name) -> Int64 = { p in root.flatMap { Disk.facts(Name($0 + "/") + p) }.map(\.st_size) ?? 0 }
        switch s { case .unstaged, .new: if size(s.path) > Limits.file { return .none(.tooLarge) }; default: break }
        var p: Patch
        do { p = try Patch(raw(s, stop: stop)) } catch let t as Trouble where t.kind == .tooLarge { return .none(.tooLarge) }
        if p.whole == nil { switch s { case .unstaged, .staged, .new: if try filter([s.path])[s.path] != nil { p.whole = .filter }; default: break } }
        return p
    }
    /// The filters that `.gitattributes` names for these files.
    func filter(_ p: [Name]) throws -> [Name: String] {
        let d = try ask(["check-attr", "-z", "--stdin", "filter"], input: p.piped).pieces
        var out: [Name: String] = [:]
        for i in stride(from: 0, to: d.count - 2, by: 3) where !["unspecified", "unset", "set"].contains(d[i + 2]) { out[d[i]] = d[i + 2].text }
        return out
    }
}

/// Which words of two similar lines are different.
public enum Words {
    public static func marks(_ a: String, _ b: String) -> (old: [Range<Int>], new: [Range<Int>]) {
        let x = split(a), y = split(b)
        guard x.count <= 400, y.count <= 400, !x.isEmpty, !y.isEmpty else { return ([], []) }
        let m = y.count + 1
        var t = [UInt16](repeating: 0, count: (x.count + 1) * m)
        for i in stride(from: x.count - 1, through: 0, by: -1) { for j in stride(from: y.count - 1, through: 0, by: -1) { t[i * m + j] = x[i] == y[j] ? t[(i + 1) * m + j + 1] + 1 : max(t[(i + 1) * m + j], t[i * m + j + 1]) } }
        var i = 0, j = 0, p = 0, q = 0, old: [Range<Int>] = [], new: [Range<Int>] = [], same = 0
        func add(_ r: Range<Int>, _ to: inout [Range<Int>]) { if let l = to.last, l.upperBound == r.lowerBound { to[to.count - 1] = l.lowerBound..<r.upperBound } else { to.append(r) } }
        while i < x.count || j < y.count {
            if i < x.count, j < y.count, x[i] == y[j] { if x[i].contains(where: { $0.isLetter || $0.isNumber }) { same += x[i].count }; p += x[i].utf16.count; q += y[j].utf16.count; i += 1; j += 1 } else if j == y.count || (i < x.count && t[(i + 1) * m + j] >= t[i * m + j + 1]) { let n = x[i].utf16.count; add(p..<p + n, &old); p += n; i += 1 } else { let n = y[j].utf16.count; add(q..<q + n, &new); q += n; j += 1 }
        }
        // Two lines with next to nothing in common are not the same line changed
        return same * 4 < min(a.count, b.count) ? ([], []) : (old, new)
    }
    private static func split(_ s: String) -> [Substring] {
        var out: [Substring] = [], from = s.startIndex, was = 0
        for i in s.indices { let c = s[i], k = c.isLetter || c.isNumber || c == "_" ? 1 : c.isWhitespace ? 2 : 3; if i > from, k != was || k == 3 { out.append(s[from..<i]); from = i }; was = k }
        if from < s.endIndex { out.append(s[from...]) }
        return out
    }
}

/// One row on the screen: a line of each side, or a fold.
public struct Row: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case same, change, fold(Range<Int>) }
    public var kind: Kind
    /// Places in `Patch.lines`, and the numbers of the lines in the two files.
    public var old: Int?, new: Int?, oldNumber = 0, newNumber = 0
    public var block: Int?
}
public enum Rows {
    /// `open` holds the folds (by their first line) that are unfolded.
    public static func make(_ p: Patch, isInOne: Bool, open: Set<Int> = [], around: Int = 3) -> [Row] {
        var out: [Row] = [], a = 0, b = 0, at = 0
        let blocks = p.blocks
        func same(_ r: Range<Int>, isFirst: Bool, isLast: Bool) {
            let head = isFirst ? 0 : around, tail = isLast ? 0 : around
            var n = r.lowerBound
            while n < r.upperBound {
                let hidden = r.lowerBound + head..<max(r.lowerBound + head, r.upperBound - tail)
                if n == hidden.lowerBound, hidden.count > 3, !open.contains(n) { out.append(Row(kind: .fold(hidden))); a += hidden.count; b += hidden.count; n = hidden.upperBound; continue }
                a += 1; b += 1
                out.append(Row(kind: .same, old: n, new: n, oldNumber: a, newNumber: b))
                n += 1
            }
        }
        for (k, r) in blocks.enumerated() {
            same(at..<r.lowerBound, isFirst: k == 0, isLast: false)
            let gone = r.filter { p.lines[$0].kind == .gone }, new = r.filter { p.lines[$0].kind == .new }
            if isInOne {
                for n in gone { a += 1; out.append(Row(kind: .change, old: n, oldNumber: a, block: k)) }
                for n in new { b += 1; out.append(Row(kind: .change, new: n, newNumber: b, block: k)) }
            } else {
                for n in 0..<max(gone.count, new.count) {
                    var w = Row(kind: .change, block: k)
                    if n < gone.count { a += 1; w.old = gone[n]; w.oldNumber = a }
                    if n < new.count { b += 1; w.new = new[n]; w.newNumber = b }
                    out.append(w)
                }
            }
            at = r.upperBound
        }
        same(at..<p.lines.count, isFirst: blocks.isEmpty, isLast: true)
        return out
    }
}
