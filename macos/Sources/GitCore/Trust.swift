import CryptoKit
import Foundation

/// The programs a repository would start: its hooks, and what its own settings name.
public struct Programs: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Hashable { public let what: String, detail: String }
    public let items: [Item]
    /// The same as long as none of them changes.
    public let fingerprint: String
    /// A server that is a folder on this Mac brings some of them.
    public private(set) var hasServer = false
    /// All settings of filters, also those of the user.
    let filters: Set<[UInt8]>

    private static let single: Set<String> = ["core.hookspath", "core.sshcommand", "core.gitproxy", "core.askpass", "core.editor", "core.pager", "core.alternaterefscommand", "sequence.editor", "gpg.ssh.defaultkeycommand", "diff.external", "include.path", "fetch.bundleuri", "lfs.standalonetransferagent"]
    /// Settings of the connection that lead nowhere else and write nothing.
    private static let harmless: Set<String> = ["postbuffer", "lowspeedlimit", "lowspeedtime", "version", "maxrequests", "minsessions", "useragent"]
    private static func names(_ key: String, _ value: String) -> Bool {
        let k = key.lowercased(), end = k.split(separator: ".").last ?? ""
        if single.contains(k) { return true }
        if k == "core.fsmonitor" { return !["true", "false", "yes", "no", "on", "off", "1", "0", ""].contains(value.lowercased()) }
        switch k.split(separator: ".").first {
        case "gpg": return end == "program"
        case "credential": return end == "helper"
        case "filter", "hook", "includeif": return true
        case "diff": return end == "command" || end == "textconv"
        case "merge": return end == "driver"
        case "remote": return ["uploadpack", "receivepack", "vcs", "proxy", "proxyauthmethod"].contains(end)
        // They can send the sign-in elsewhere, or have a server write into any file of the user
        case "http": return !harmless.contains(String(end))
        case "lfs": return k.hasPrefix("lfs.customtransfer.") || k.hasPrefix("lfs.extension.") || end == "standalonetransferagent"
        case "submodule": return end == "update" && value.hasPrefix("!")
        case "trailer": return end == "command" || end == "cmd"
        case "protocol": return end == "allow"
        default: return false
        }
    }
    /// Scope, key, value and the bytes of every setting. The app's own overrides are listed too, and left out here.
    private static func pairs(_ p: [Name]) -> [(scope: Name, key: String, value: String, raw: [UInt8])] {
        stride(from: 0, to: p.count - 1, by: 2).compactMap { i in
            if p[i] == "command" { return nil }
            let s = String(decoding: p[i + 1].bytes, as: UTF8.self), cut = s.firstIndex(of: "\n")
            return (p[i], String(s[..<(cut ?? s.endIndex)]), cut.map { String(s[s.index(after: $0)...]) } ?? "", Array(p[i + 1].bytes))
        }
    }
    private static func hooks(_ repo: Repo, _ p: [Name]) -> String {
        guard let h = pairs(p).last(where: { $0.key.lowercased() == "core.hookspath" })?.value else { return repo.commonDir + "/hooks" }
        return h.hasPrefix("~/") ? (repo.git.env["HOME"] ?? "") + h.dropFirst() : h.hasPrefix("/") ? h : repo.folder + "/" + h
    }
    /// Every place on the way to the hooks, links and what they lead to, also where nothing is yet; and the names of hooks in the settings.
    static func ways(_ repo: Repo) throws -> (places: [String], names: [String]) {
        let p = try repo.ask(["config", "--list", "-z", "--show-scope"], or: "The settings of this repository cannot be read.").pieces, folder = hooks(repo, p)
        let inside = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }
        return (Array(Set(([folder] + inside).flatMap(trail))), Array(Set(pairs(p).map(\.key).filter { $0.lowercased().hasPrefix("hook.") && $0.split(separator: ".").count > 2 }.map { String($0.dropFirst(5)[..<$0.dropFirst(5).lastIndex(of: ".")!]) })))
    }
    private static func trail(_ p: String) -> [String] {
        var at = "", rest = p.split(separator: "/").map(String.init), out: [String] = []
        while !rest.isEmpty {
            let c = rest.removeFirst()
            if c == "." { continue }
            if c == ".." { at = at.isEmpty ? "" : String(at[..<at.lastIndex(of: "/")!]); continue }
            if out.count < 40, let to = try? FileManager.default.destinationOfSymbolicLink(atPath: at + "/" + c) {
                out.append(at + "/" + c)
                if to.hasPrefix("/") { at = "" }
                rest = to.split(separator: "/").map(String.init) + rest
            } else { at += "/" + c }
        }
        return out + [at]
    }
    /// Repositories on this Mac that a remote leads to, also by way of a rule that rewrites addresses.
    private static func serverFolders(_ repo: Repo, _ p: [Name]) -> [String] {
        var urls: [String] = [], rules: [(String, String)] = [], names: Set<String> = [], plain: [String: Bool] = [:]
        for (_, key, value, _) in pairs(p) {
            let k = key.lowercased()
            if k.hasPrefix("remote."), k.split(separator: ".").count > 2 {
                let n = String(key.dropFirst(7)[..<key.dropFirst(7).lastIndex(of: ".")!])
                names.insert(n)
                if k.hasSuffix(".url") { plain[n] = !value.isEmpty && plain[n] != false }
            }
            if k.hasPrefix("remote."), k.hasSuffix(".url") || k.hasSuffix(".pushurl") { urls.append(value) }
            for end in [".insteadof", ".pushinsteadof"] where k.hasPrefix("url.") && k.hasSuffix(end) { rules.append((value, String(key.dropFirst(4).dropLast(end.count)))) }
        }
        // Without an address git takes one from an old kind of file, or the name itself
        for n in names where plain[n] != true {
            urls.append(n)
            for a in [[], ["--push"]] as [[Name]] { if let r = try? repo.look(["remote", "get-url", "--all"] + a + ["--", Name(n)]), r.isGood { urls += r.out.text.split(separator: "\n").map(String.init) } }
        }
        urls += urls.flatMap { u in rules.filter { u.hasPrefix($0.0) }.map { $0.1 + u.dropFirst($0.0.count) } }
        var out: [String] = []
        for u in urls {
            var at: [String]
            if u.lowercased().hasPrefix("file://") {
                let s = String(u.dropFirst(7).drop { $0 != "/" })
                at = [s, s.removingPercentEncoding ?? s]
            } else {
                // A colon before the first slash is an address for ssh
                if u.isEmpty || u.contains("://") || u.prefix(while: { $0 != "/" }).contains(":") { continue }
                at = [u.hasPrefix("/") ? u : repo.folder + "/" + u]
                if u.hasPrefix("~/") { at.append((repo.git.env["HOME"] ?? "") + u.dropFirst()) } else if u.hasPrefix("~") { at.append((u as NSString).expandingTildeInPath) }
            }
            for a in at { for end in ["/.git", "", ".git", ".git/.git"] { if let r = Repo.real(a + end), !out.contains(r) { out.append(r) } } }
        }
        return out
    }
    public init(_ repo: Repo) throws {
        let p = try repo.ask(["config", "--list", "-z", "--show-scope"], or: "The settings of this repository cannot be read.").pieces
        var items: [Item] = [], print = SHA256()
        func add(_ d: some DataProtocol) { withUnsafeBytes(of: UInt64(d.count)) { print.update(bufferPointer: $0) }; print.update(data: d) }
        func settings(_ p: [Name], _ what: String) {
            for (scope, key, value, raw) in Programs.pairs(p) where (scope == "local" || scope == "worktree") && Programs.names(key, value) {
                items.append(Item(what: what + "etting \(Plain.text(key))", detail: key.lowercased().hasSuffix("extraheader") ? "…" : Plain.masked(Plain.text(value))))
                add(raw)
            }
        }
        func hooks(_ folder: String, _ what: String) {
            for n in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() where !n.hasSuffix(".sample") && !n.hasPrefix(".") {
                let f = folder + "/" + n
                var s = stat()
                guard stat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_mode & 0o111 != 0 else { continue }
                items.append(Item(what: what + "ook \(Plain.text(n))", detail: Plain.text(f)))
                add(Array(n.utf8))
                add(Repo.real(f).flatMap { Disk.small($0, most: 4 << 20) } ?? Data("\(s.st_size) \(s.st_ctimespec.tv_sec) \(s.st_ctimespec.tv_nsec) \(s.st_ino)".utf8))
            }
        }
        settings(p, "S")
        hooks(Programs.hooks(repo, p), "H")
        // Sending into a folder on this Mac runs the hooks of that folder, as the user
        for at in Programs.serverFolders(repo, p) {
            let here = Disk.facts(Name(at)).map(Disk.isFolder) == true ? at : (at as NSString).deletingLastPathComponent, dir = Name("--git-dir=" + at)
            guard let c = try? repo.git.plain([dir, "config", "--list", "-z", "--show-scope"], in: here), c.isGood, let h = try? repo.git.plain([dir, "rev-parse", "--path-format=absolute", "--git-path", "hooks"], in: here), h.isGood, let folder = Name(h.out.dropLast()).exact else { continue }
            let had = items.count
            settings(c.out.pieces, "Server in a folder: s")
            hooks(folder, "Server in a folder: h")
            if items.count > had { hasServer = true }
        }
        self.items = items
        filters = Set(Programs.pairs(p).filter { $0.key.hasPrefix("filter.") }.map(\.raw))
        fingerprint = items.isEmpty ? "none" : print.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
