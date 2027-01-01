import Foundation

/// Does something on a thread of its own. `Task.detached` has only as many threads as the Mac has cores: a disk that does not answer would hold up everything else.
public func apart<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, any Error>) in
        let t = Thread { c.resume(with: Result { try body() }) }
        t.stackSize = 8 << 20
        t.qualityOfService = .userInitiated
        t.start()
    }
}

/// Asked for from outside; looked at by whatever is working.
public final class Stop: @unchecked Sendable {
    private let lock = NSLock()
    private var isAsked = false
    public init() {}
    public func now() { lock.withLock { isAsked = true } }
    public var isSet: Bool { lock.withLock { isAsked } }
}

/// Something that did not work, in words for the user. `details` is what git said.
public struct Trouble: Error, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case noGit, notRepository, foreignOwner, changed, locked, needsClean, inTheWay, untrusted, signIn, tooLarge, stopped, late, noName, serverIsNewer, other
    }
    public let kind: Kind, text: String, details: String
    public init(_ text: String, _ kind: Kind = .other, details: String = "") { (self.text, self.kind, self.details) = (text, kind, Plain.lines(Plain.masked(details))) }
}
extension Trouble: LocalizedError { public var errorDescription: String? { text } }

/// Text from strangers, made fit for the screen.
public enum Plain {
    /// True for what has no picture of its own or changes the look of its neighbours.
    public static func isHidden(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0...0x1F, 0x7F...0x9F, 0xAD, 0x34F, 0x61C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180B...0x180F, 0x200B, 0x200E, 0x200F, 0x2028...0x202E, 0x2060...0x206F, 0x3164, 0xFEFF, 0xFFA0, 0xFFF0...0xFFFB, 0xE0000...0xE0FFF: true
        default: false
        }
    }
    public static func mark(_ s: Unicode.Scalar) -> String { "‹" + String(s.value, radix: 16, uppercase: true) + "›" }
    public static func text(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: isHidden) else { return s }
        var out = ""
        for u in s.unicodeScalars { if isHidden(u) { out += mark(u) } else { out.unicodeScalars.append(u) } }
        return out
    }
    /// The same for several lines: line ends and tabs stay.
    public static func lines(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map { text(String($0)) }.joined(separator: "    ") }.joined(separator: "\n")
    }
    /// Names and passwords inside addresses are never shown.
    public static func masked(_ s: String) -> String {
        guard s.contains("://") else { return s }
        return s.replacingOccurrences(of: #"://[^/\s]*@"#, with: "://…@", options: .regularExpression)
    }
}

/// A file name, a branch name or any other word handed to git: a row of bytes, as git has it. It need not be valid text.
public struct Name: Hashable, Sendable, Codable, Comparable, ExpressibleByStringInterpolation {
    public let bytes: [UInt8]
    public init(_ b: some Sequence<UInt8>) { bytes = Array(b) }
    public init(_ s: String) { bytes = Array(s.utf8) }
    public init(stringLiteral s: String) { self.init(s) }
    public static func < (a: Name, b: Name) -> Bool { a.bytes.lexicographicallyPrecedes(b.bytes) }
    /// Exactly these bytes as text, when they are text.
    public var exact: String? { utf8(bytes) }
    /// For the screen.
    public var text: String {
        if let s = exact { return Plain.text(s) }
        var out = "", rest = bytes[...]
        while let b = rest.first {
            let n = b < 0x80 ? 1 : b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC2 ? 2 : 0
            if n > 0, rest.count >= n, let s = utf8(rest.prefix(n)) { out += Plain.text(s); rest = rest.dropFirst(n) } else { out += "‹" + String(b, radix: 16, uppercase: true) + "›"; rest = rest.dropFirst() }
        }
        return out
    }
    public var last: Name { Name(bytes.split(separator: 47).last ?? []) }
    public var folder: Name { Name(bytes.lastIndex(of: 47).map { bytes[..<$0] } ?? []) }
    public init(from d: any Decoder) throws { bytes = [UInt8](try d.singleValueContainer().decode(Data.self)) }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode(Data(bytes)) }
}

/// Text, if these bytes are valid UTF-8. (The library's own way needs macOS 15.)
func utf8(_ b: some Collection<UInt8>) -> String? { let s = String(decoding: b, as: UTF8.self); return s.utf8.elementsEqual(b) ? s : nil }

/// Byte by byte, as git compares. To Swift a dot, a slash or a dash and an accent behind it are one character, and `hasPrefix` or `split` no longer find it:
/// whoever names a program that way would hide it. Everything about settings, programs and the way to them goes through these.
extension StringProtocol {
    func begins(_ s: String) -> Bool { utf8.starts(with: s.utf8) }
    func ends(_ s: String) -> Bool { utf8.reversed().starts(with: s.utf8.reversed()) }
    func holds(_ s: String) -> Bool { let a = Array(utf8), b = Array(s.utf8); return a.count >= b.count && (0...(a.count - b.count)).contains { a[$0..<($0 + b.count)].elementsEqual(b) } }
    /// Without so many bytes at the front.
    func without(_ n: Int) -> String { String(decoding: utf8.dropFirst(n), as: UTF8.self) }
    func cut(at b: UInt8) -> [String] { utf8.split(separator: b).map { String(decoding: $0, as: UTF8.self) } }
}
/// The name of a setting: `section.anything at all.last`.
struct Key {
    let section: String, middle: String?, last: String
    init(_ k: String) {
        let b = Array(k.utf8), from = b.firstIndex(of: 46) ?? b.count, to = b.lastIndex(of: 46) ?? 0
        func text(_ x: ArraySlice<UInt8>) -> String { String(decoding: x, as: UTF8.self) }
        section = text(b[..<from]).lowercased()
        middle = from < to ? text(b[(from + 1)..<to]) : nil
        last = from < b.count ? text(b[(to + 1)...]).lowercased() : ""
    }
}

extension Data {
    var text: String { String(decoding: self, as: UTF8.self) }
    /// The output of a command that prints one thing: without the last line end.
    var line: String { String(decoding: last == 10 ? dropLast() : self, as: UTF8.self) }
}

public enum Limits {
    public static let commits = 500_000, patch = 24 << 20, file = 8 << 20, lines = 200_000, shown = 2_000, output = 512 << 20
}
