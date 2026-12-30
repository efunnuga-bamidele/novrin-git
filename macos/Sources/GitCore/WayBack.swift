import Foundation

/// A safety point: what an action was about to change, kept so that it can be brought back.
public struct Point: Codable, Sendable, Equatable, Identifiable {
    public enum Stage: String, Codable, Sendable {
        /// Written before the action; still so afterwards means it was broken off.
        case begun
        /// A merge or the like waits for the user.
        case open
        case done
    }
    public struct Kept: Codable, Sendable, Equatable { public let path: Name; let number: Int; /// False when there was no file at this place.
        let isThere: Bool }
    /// What the next commit held for a file. An empty number means nothing.
    struct Held: Codable, Sendable, Equatable { let path: Name, mode: String, object: String }
    /// A branch, tag or put-aside work that was taken away. `message` is only for the latter.
    struct Gone: Codable, Sendable, Equatable { let ref: Name, object: String; var message: String? }
    public let id: String, title: String, command: String, date: Date
    let root: String
    public var stage = Stage.begun
    /// Where the folder stood: the branch (nil: none), its commit before and after, and where the action was going.
    public internal(set) var branch: Name?, before: String?, after: String?
    var target: String?, movesBranch = false, isSoft = false
    public internal(set) var kept: [Kept] = []
    var held: [Held] = [], gone: [Gone] = []
    /// A commit that would otherwise be nowhere, for example the old end of a branch on a server.
    var loose: String?

    public var isBroken: Bool { stage == .begun }
    /// Whether it belongs to what is under way now. A merge that was ended elsewhere had another start or another aim.
    public func isOf(_ o: Operation) -> Bool { stage == .open && before == o.before && (![.merge, .pick, .revert].contains(o.kind) || o.kind == .revert || target == o.other) }
    /// What bringing back would do, in words. Nil when only a branch can be made.
    public var promise: String? {
        if isBroken, isSoft { return "This action was broken off. Your files stay as they are; the app looks how far it came and puts this entry in order." }
        if isBroken, movesBranch { return "This action was broken off. The files that Git knows go back to how they were before it." }
        var s: [String] = []
        for g in gone { s.append(g.message != nil ? "What was put aside is there again." : "“\(Name(g.ref.bytes.split(separator: 47, maxSplits: 2).last ?? []).text)” is there again.") }
        if !kept.isEmpty { s.append(kept.count == 1 ? "“\(kept[0].path.text)” is as it was." : "\(kept.count.formatted()) files are as they were.") }
        if !held.isEmpty { s.append("The next commit holds again what it held for \(held.count == 1 ? "“\(held[0].path.text)”" : "\(held.count.formatted()) files").") }
        if movesBranch, after != nil { s.append("\(branch.map { "“\($0.text)”" } ?? "The folder") goes back to where it was before.") }
        return s.isEmpty ? nil : s.joined(separator: " ")
    }
    /// The commit at which a branch can be made.
    public var commit: String? { loose ?? before }
}

/// The safety points of one repository, in its git folder.
public struct WayBack: Sendable {
    let repo: Repo
    var folder: String { repo.commonDir + "/novrin-way-back" }
    public init(_ r: Repo) { repo = r }
    func path(_ id: String) -> String { folder + "/" + id }
    func file(_ p: Point, _ n: Int) -> Name { Name(path(p.id) + "/f/\(n)") }

    /// Newest first. `unread` counts those that cannot be understood; they are left alone.
    public func points() -> (all: [Point], unread: Int) {
        guard isReal, let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return ([], 0) }
        var out: [Point] = [], bad = 0
        for n in names where n != "putting-back" && !n.hasPrefix(".") {
            if let d = Disk.small(path(n) + "/about.json", most: 256 << 20), let p = try? Self.decoder.decode(Point.self, from: d), p.id == n, Self.isID(n) { if p.root == repo.folder { out.append(p) } } else { bad += 1 }
        }
        return (out.sorted { ($0.date, $0.id) > ($1.date, $1.id) }, bad)
    }
    public func size() -> Int64 { isReal ? Disk.size(folder) : 0 }
    private var isReal: Bool { Disk.facts(Name(folder)).map(Disk.isFolder) ?? false }
    private static func isID(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }
    static let decoder = JSONDecoder()

    func new(_ title: String, _ command: String) -> Point {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return Point(id: f.string(from: .now) + "-" + UUID().uuidString.prefix(8).lowercased(), title: title, command: Plain.masked(command), date: Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 * 1000).rounded() / 1000), root: repo.folder)
    }
    func save(_ p: Point) throws {
        if Disk.facts(Name(folder)) != nil, !isReal { throw Trouble("The place for safety points is not a folder. Nothing was done.") }
        do {
            try FileManager.default.createDirectory(atPath: path(p.id) + "/f", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let new = path(p.id) + "/.about.json"
            try JSONEncoder().encode(p).write(to: URL(fileURLWithPath: new))
            guard rename(new, path(p.id) + "/about.json") == 0 else { throw Disk.failure(Name(new)) }
        } catch { throw Trouble("The safety point could not be kept, so nothing was done.", details: error.localizedDescription) }
    }
    private func ref(_ p: Point, _ n: Int) -> String { "refs/novrin/way-back/\(p.id)/\(n)" }
    /// Writes the point and holds its commits, before anything happens.
    func keep(_ p: Point) throws {
        try save(p)
        let all = Set([p.before, p.after, p.loose].compactMap(\.self) + p.held.map(\.object) + p.gone.map(\.object)).filter { !$0.isEmpty && !$0.allSatisfy { $0 == "0" } }
        var d = Data()
        for (n, o) in all.sorted().enumerated() { d.append(contentsOf: Array("create \(ref(p, n))".utf8) + [0] + Array(o.utf8) + [0]) }
        if !d.isEmpty { try repo.write(["update-ref", "--stdin", "-z"], input: d, or: "The safety point could not be kept, so nothing was done.") }
    }
    /// After the action: `after` is held too.
    func finish(_ p: inout Point, _ stage: Point.Stage, after: String? = nil) throws {
        p.stage = stage
        p.after = after ?? p.after
        try save(p)
    }
    public func forget(_ p: Point) throws {
        guard Self.isID(p.id) else { return }
        let refs = try repo.ask(["for-each-ref", "--format=%(refname)", Name("refs/novrin/way-back/\(p.id)/")]).split(separator: 10)
        if !refs.isEmpty { try repo.write(["update-ref", "--stdin", "-z"], input: Data(refs.flatMap { Array("delete ".utf8) + $0 + [0, 0] }), or: "The safety point could not be removed.") }
        try FileManager.default.removeItem(atPath: path(p.id))
    }
}

extension Repo {
    /// Bookkeeping of the app: may write into the git folder, but starts nothing of the repository, as with `look`.
    @discardableResult func write(_ args: [Name], input: Data? = nil, good: Set<Int32> = [0], or text: String) throws -> Data {
        var r = self
        r.isWriting = true
        let x = try r.look(args, input: input, limit: nil)
        guard good.contains(x.status) else { throw Repo.problem(x, text) }
        return x.out
    }
}
