import Foundation

/// The git of this Mac and the surroundings it is started in.
public struct Git: Sendable {
    public let path: String, version: String
    /// Everything a git gets to know of the outside. No `GIT_*` of whoever started the app is in it.
    public var env: [String: String]

    /// The real programs. `/usr/bin/git` is only a pointer that opens an installation window when nothing is behind it.
    public static let places = ["/var/db/xcode_select_link/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git"]
    public static let install = "xcode-select --install"

    public init(path: String, env: [String: String]) throws {
        self.path = path
        self.env = env
        let r = try Runner.run(.init(program: path, args: ["--version"], env: env, folder: "/", limit: 20))
        guard r.isGood else { throw Trouble("Git does not start.", .noGit, details: r.error) }
        version = r.out.line.replacingOccurrences(of: "git version ", with: "")
        let n = version.split(separator: ".").prefix(2).map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        guard n.count == 2, (n[0], n[1]) >= (2, 42) else { throw Trouble("The Git on this Mac is too old (\(version)). Version 2.42 or newer is needed.", .noGit) }
    }
    public static func find(in places: [String] = places, env: [String: String] = outside()) throws -> Git {
        guard let p = places.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw Trouble("There is no Git on this Mac yet. Apple gives it away with its command line tools. Open Terminal, type “\(install)” and follow the window that opens.", .noGit)
        }
        return try Git(path: p, env: env)
    }
    /// What the user's git needs for its sign-in: the home folder with its settings, and the way to the key agent.
    public static func outside(_ now: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var e: [String: String] = [:]
        for k in ["HOME", "USER", "LOGNAME", "TMPDIR", "SSH_AUTH_SOCK", "XDG_CONFIG_HOME", "GNUPGHOME", "__CF_USER_TEXT_ENCODING"] { e[k] = now[k] }
        e["HOME"] = e["HOME"] ?? NSHomeDirectory()
        var way = (now["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        for p in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] where !way.contains(p) { way.append(p) }
        e["PATH"] = way.joined(separator: ":")
        e["LANG"] = "en_US.UTF-8"
        e["LC_ALL"] = "en_US.UTF-8"
        e["GIT_TERMINAL_PROMPT"] = "0"
        e["GIT_EDITOR"] = ":"
        e["GIT_SEQUENCE_EDITOR"] = ":"
        e["GIT_PAGER"] = "cat"
        e["GIT_MERGE_AUTOEDIT"] = "no"
        return e
    }
    /// Settings for one call. Not as `-c name=value`: a name with “=” in it would be read wrongly there.
    static func settings(_ s: [(String, String)], _ env: inout [String: String]) {
        for (n, x) in s.enumerated() { env["GIT_CONFIG_KEY_\(n)"] = x.0; env["GIT_CONFIG_VALUE_\(n)"] = x.1 }
        env["GIT_CONFIG_COUNT"] = "\(s.count)"
    }
    /// A call outside of any repository.
    func plain(_ args: [Name], in folder: String, settings: [(String, String)] = [], stop: Stop? = nil, limit: Double? = 60, input: Data? = nil, onErr: ((Data) -> Void)? = nil) throws -> Ran {
        var e = env
        Git.settings([("gc.auto", "0"), ("maintenance.auto", "false"), ("submodule.recurse", "false"), ("core.fsmonitor", "false")] + settings, &e)
        return try Runner.run(.init(program: path, args: args, env: e, folder: folder, input: input, stop: stop, limit: limit), onErr: onErr)
    }
}

/// A repository that was opened. Holding one means nothing about trust: `look` never starts anything of the repository, and only `Worker` can act.
public struct Repo: Sendable, Equatable {
    public static func == (a: Repo, b: Repo) -> Bool { a.gitDir == b.gitDir && a.root == b.root }
    public let git: Git
    /// The folder with the files. A bare repository has none.
    public let root: String?
    public let gitDir: String, commonDir: String
    public let isShallow: Bool, isSparse: Bool, isPartial: Bool
    public let emptyTree: String
    /// The settings of the filters that may be used when looking, each as it stands in the settings. Only for a repository the user trusts.
    /// Whatever stands there later and is not among them stays off, so an old page cannot start a new program.
    var filters: Set<[UInt8]>?
    public var usesFilters: Bool { filters != nil }
    /// `p` are the programs that the user has just been found to trust. nil: none.
    public mutating func use(_ p: Programs?) { filters = p?.filters }
    var isWriting = false
    public var isBare: Bool { root == nil }
    /// Where git is started.
    public var folder: String { root ?? gitDir }
    public var name: String { let u = URL(fileURLWithPath: isBare && gitDir.hasSuffix("/.git") ? (gitDir as NSString).deletingLastPathComponent : folder); return Plain.text(u.lastPathComponent) }

    public static func real(_ p: String) -> String? { realpath(p, nil).map { defer { free($0) }; return String(cString: $0) } }

    public init(_ folder: String, git: Git, stop: Stop? = nil) throws {
        guard var here = Repo.real(folder) else { throw Trouble("The folder is not there.", .notRepository) }
        if here.hasSuffix("/.git") { here = (here as NSString).deletingLastPathComponent }
        self.git = git
        func ask(_ a: Name...) throws -> Ran { try Repo.look(git, here, top: nil, args: ["rev-parse"] + a, stop: stop, limit: 30, filters: nil) }
        let bare = try ask("--is-bare-repository")
        guard bare.isGood else {
            if bare.isLate { throw Trouble("The folder does not answer. Is its disk or server still there?", .late) }
            if bare.error.contains("dubious ownership") { throw Trouble("This folder belongs to another user of this Mac. Git does not open it, because its settings could start programs in your name.", .foreignOwner, details: bare.error) }
            if bare.error.contains("not a git repository") { throw Trouble("This folder is not a Git repository.", .notRepository, details: bare.error) }
            throw Trouble("Git cannot open this folder.", .notRepository, details: bare.error)
        }
        func path(_ a: Name) throws -> String {
            let r = try ask(a)
            guard r.isGood, let s = utf8(r.out.dropLast()), !s.isEmpty else { throw Trouble("Git cannot say where this repository is.", .notRepository, details: r.error) }
            return s
        }
        gitDir = try Repo.real(path("--absolute-git-dir")) ?? path("--absolute-git-dir")
        let c = try path("--git-common-dir")
        commonDir = c.hasPrefix("/") ? c : Repo.real(here + "/" + c) ?? gitDir
        if bare.out.line == "true" { root = nil } else {
            let top = try path("--show-toplevel")
            // A repository can claim that its files are somewhere else, for example the home folder
            guard here == top || here.hasPrefix(top == "/" ? "/" : top + "/"), Repo.isOwn(top, gitDir) else { throw Trouble("The settings of this repository point to another folder for its files (\(Plain.text(top))). This version does not open such repositories.", .notRepository) }
            root = top
        }
        isShallow = try ask("--is-shallow-repository").out.line == "true"
        emptyTree = try ask("--show-object-format").out.line == "sha256" ? "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321" : "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
        let s = try Repo.look(git, here, top: nil, args: ["config", "--list", "-z"], stop: stop, limit: 30, filters: nil).out.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        isSparse = s.last { $0.hasPrefix("core.sparsecheckout\n") }.map { $0.hasSuffix("\ntrue") } ?? false
        isPartial = s.contains { $0.hasPrefix("extensions.partialclone\n") || ($0.hasPrefix("remote.") && $0.hasSuffix(".promisor\ntrue")) }
    }
    /// The folder of the files holds the way to the git folder: as `.git` itself, or as a file that names it.
    private static func isOwn(_ top: String, _ gitDir: String) -> Bool {
        let p = top + "/.git"
        var s = stat()
        guard lstat(p, &s) == 0 else { return false }
        if s.st_mode & S_IFMT == S_IFREG {
            guard let d = Disk.small(p, most: 8_192), let t = utf8(d), t.hasPrefix("gitdir: ") else { return false }
            let way = t.dropFirst(8).trimmingCharacters(in: .newlines)
            return real(way.hasPrefix("/") ? way : top + "/" + way) == gitDir
        }
        return real(p) == gitDir
    }

    // MARK: Looking

    private static let calm: [(String, String)] = [
        ("core.hooksPath", "/dev/null"), ("core.fsmonitor", "false"), ("log.showSignature", "false"), ("core.sshCommand", "false"), ("core.askPass", ""), ("core.gitProxy", ""), ("credential.helper", ""),
        ("core.alternateRefsCommand", "true"), ("diff.external", ""), ("submodule.recurse", "false"), ("diff.submodule", "short"), ("diff.suppressBlankEmpty", "false"), ("diff.interHunkContext", "0"), ("diff.relative", "false"),
        ("core.quotePath", "false"), ("color.ui", "false"), ("gc.auto", "0"), ("maintenance.auto", "false"), ("protocol.allow", "never"), ("blame.ignoreRevsFile", ""), ("log.follow", "false"), ("core.pager", "cat"),
    ]
    /// Runs git so that nothing of the repository is started, nothing is written and no network is used.
    func look(_ args: [Name], input: Data? = nil, stop: Stop? = nil, limit: Double? = 60, most: Int = Limits.output, literal: Bool = true, onOut: ((UnsafeRawBufferPointer) throws -> Void)? = nil) throws -> Ran {
        try Repo.look(git, folder, top: folder, args: args, input: input, stop: stop, limit: limit, most: most, literal: literal, filters: filters, writes: isWriting, onOut: onOut)
    }
    private static func look(_ git: Git, _ folder: String, top: String?, args: [Name], input: Data? = nil, stop: Stop?, limit: Double?, most: Int = Limits.output, literal: Bool = true, filters: Set<[UInt8]>?, writes: Bool = false, onOut: ((UnsafeRawBufferPointer) throws -> Void)? = nil) throws -> Ran {
        var e = git.env
        if !writes { e["GIT_OPTIONAL_LOCKS"] = "0" }
        e["GIT_NO_LAZY_FETCH"] = "1"
        e["GIT_ALLOW_PROTOCOL"] = "none"
        if literal { e["GIT_LITERAL_PATHSPECS"] = "1" }
        fence(top, &e)
        // The names of filters and of hooks in the settings have to be known to switch them off. Listing the settings starts nothing.
        var s = calm
        if args.first != "rev-parse", args.first != "config" {
            var first = e
            Git.settings(calm, &first)
            let r = try Runner.run(.init(program: git.path, args: ["config", "--list", "-z"], env: first, folder: folder, stop: stop, limit: 30, most: 16 << 20))
            guard r.isGood else { throw problem(r, "The settings of this repository cannot be read.") }
            let all = try Set(r.out.split(separator: 0)).map { p in
                guard let k = utf8(p.prefix { $0 != 10 }) else { throw Trouble("The settings of this repository hold a name that is no text. The app does not open it.", .notRepository) }
                return (k, Key(k), Array(p))
            }
            // A filter of which anything is new is off as a whole: with only “required” left of it, git would refuse every file
            let off = Set(all.filter { $0.1.section == "filter" && filters?.contains($0.2) != true }.map { Name($0.1.middle ?? "") })
            for (k, part, _) in all {
                switch part.section {
                case "filter": if off.contains(Name(part.middle ?? "")) { s.append((k, part.last == "required" ? "false" : "")) }
                case "hook": if let m = part.middle { s.append(("hook.\(m).enabled", "false")) }
                case "credential": if part.last == "helper" { s.append((k, "")) }
                default: break
                }
            }
        }
        Git.settings(s, &e)
        return try Runner.run(.init(program: git.path, args: args, env: e, folder: folder, input: input, stop: stop, limit: limit, most: most), onOut: onOut)
    }
    /// If the repository disappears meanwhile, git must not climb up and take the next one around it.
    static func fence(_ top: String?, _ e: inout [String: String]) { if let top, !top.contains(":") { e["GIT_CEILING_DIRECTORIES"] = (top as NSString).deletingLastPathComponent } }

    /// A look that has to work.
    @discardableResult func ask(_ args: [Name], input: Data? = nil, stop: Stop? = nil, limit: Double? = 60, most: Int = Limits.output, good: Set<Int32> = [0], or text: String = "Git could not read this.") throws -> Data {
        let r = try look(args, input: input, stop: stop, limit: limit, most: most)
        guard good.contains(r.status), !r.wasStopped, !r.isLate, !r.isCut else { throw Repo.problem(r, text) }
        return r.out
    }
    static func problem(_ r: Ran, _ text: String) -> Trouble {
        let e = r.error
        if r.wasStopped { return Trouble("Stopped.", .stopped, details: e) }
        if r.isLate { return Trouble("Git did not answer in time. Is the disk or server still there?", .late, details: e) }
        if r.isCut { return Trouble("This is too large to show.", .tooLarge) }
        if e.contains(".lock") && (e.contains("File exists") || e.contains("Another git process")) { return Trouble("Another Git program is working in this repository, or was broken off in the middle.", .locked, details: e) }
        if e.contains("dubious ownership") { return Trouble("This folder belongs to another user of this Mac.", .foreignOwner, details: e) }
        if e.contains("not a git repository") { return Trouble("The repository is no longer there.", .notRepository, details: e) }
        if e.contains("lazy fetching disabled") { return Trouble("This repository holds only a part of its contents, and what is needed here is missing. Fetch it with Git in Terminal.", details: e) }
        return Trouble(text, details: e)
    }

    /// The commit something stands for, or nil.
    public func commit(_ s: Name, stop: Stop? = nil) throws -> String? {
        guard s.bytes.first != 45 else { return nil }
        let r = try look(["rev-parse", "--verify", "--quiet", "--end-of-options", s + "^{commit}"], stop: stop)
        if r.status == 1 || r.status == 128, !r.isLate, !r.wasStopped { return nil }
        guard r.isGood else { throw Repo.problem(r, "Git could not read this.") }
        return r.out.line
    }
    /// Whether everything in `a` is also in `b`.
    func isInside(_ a: String, _ b: String) throws -> Bool {
        let r = try look(["merge-base", "--is-ancestor", Name(a), Name(b)])
        guard r.status == 0 || r.status == 1, !r.isLate else { throw Repo.problem(r, "Git could not compare two commits.") }
        return r.status == 0
    }
}
func + (a: Name, b: Name) -> Name { Name(a.bytes + b.bytes) }

extension Sequence<Name> {
    /// Names for a pipe, a zero byte after each.
    var piped: Data { var d = Data(); for n in self { d.append(contentsOf: n.bytes); d.append(0) }; return d }
}
extension Data {
    /// Pieces between zero bytes.
    var pieces: [Name] {
        var out: [Name] = [], from = startIndex
        while let z = self[from...].firstIndex(of: 0) { out.append(Name(self[from..<z])); from = z + 1 }
        if from < endIndex { out.append(Name(self[from...])) }
        return out
    }
}
