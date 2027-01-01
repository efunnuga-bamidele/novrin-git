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
        let k = key.lowercased(), part = Key(key), end = part.last
        if single.contains(k) { return true }
        if k == "core.fsmonitor" { return !["true", "false", "yes", "no", "on", "off", "1", "0", ""].contains(value.lowercased()) }
        switch part.section {
        case "gpg": return end == "program"
        case "credential": return end == "helper"
        case "filter", "hook", "includeif": return true
        case "diff": return end == "command" || end == "textconv"
        case "merge": return end == "driver"
        case "remote": return ["uploadpack", "receivepack", "vcs", "proxy", "proxyauthmethod"].contains(end)
        // They can send the sign-in elsewhere, or have a server write into any file of the user
        case "http": return !harmless.contains(end)
        case "lfs": return k.begins("lfs.customtransfer.") || k.begins("lfs.extension.") || end == "standalonetransferagent"
        case "submodule": return end == "update" && value.begins("!")
        case "trailer": return end == "command" || end == "cmd"
        case "protocol": return end == "allow"
        default: return false
        }
    }
    /// Scope, key, value and the bytes of every setting. The app's own overrides are listed too, and left out here.
    private static func pairs(_ p: [Name]) -> [(scope: Name, key: String, value: String, raw: [UInt8])] {
        stride(from: 0, to: p.count - 1, by: 2).compactMap { i in
            if p[i] == "command" { return nil }
            let b = p[i + 1].bytes, cut = b.firstIndex(of: 10) ?? b.count
            return (p[i], String(decoding: b[..<cut], as: UTF8.self), String(decoding: b[cut...].dropFirst(), as: UTF8.self), b)
        }
    }
    private static func hooks(_ repo: Repo, _ p: [Name]) -> String {
        guard let h = pairs(p).last(where: { $0.key.lowercased() == "core.hookspath" })?.value else { return repo.commonDir + "/hooks" }
        return h.begins("~/") ? (repo.git.env["HOME"] ?? "") + h.without(1) : h.begins("/") ? h : repo.folder + "/" + h
    }
    /// Every place on the way to the hooks, links and what they lead to, also where nothing is yet; and the names of hooks in the settings.
    static func ways(_ repo: Repo) throws -> (places: [String], names: [String]) {
        let p = try repo.ask(["config", "--list", "-z", "--show-scope"], or: "The settings of this repository cannot be read.").pieces, folder = hooks(repo, p)
        let inside = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }
        return (Array(Set(([folder] + inside).flatMap(trail))), Set(pairs(p).map { Key($0.key) }.compactMap { k in k.section == "hook" ? k.middle.map { Name($0) } : nil }).compactMap(\.exact))
    }
    private static func trail(_ p: String) -> [String] {
        var at = "", rest = p.cut(at: 47), out: [String] = []
        while !rest.isEmpty {
            let c = rest.removeFirst()
            if c == "." { continue }
            if c == ".." { at = String(decoding: at.utf8[..<(at.utf8.lastIndex(of: 47) ?? at.utf8.startIndex)], as: UTF8.self); continue }
            if out.count < 40, let to = try? FileManager.default.destinationOfSymbolicLink(atPath: at + "/" + c) {
                out.append(at + "/" + c)
                if to.begins("/") { at = "" }
                rest = to.cut(at: 47) + rest
            } else { at += "/" + c }
        }
        return out + [at]
    }
    /// Repositories on this Mac that a remote leads to, also by way of a rule that rewrites addresses.
    private static func serverFolders(_ repo: Repo, _ p: [Name]) -> [String] {
        var urls: [String] = [], rules: [(String, String)] = [], names: Set<Name> = [], plain: [Name: Bool] = [:]
        for (_, key, value, _) in pairs(p) {
            let k = Key(key)
            guard let m = k.middle else { continue }
            if k.section == "remote" {
                let n = Name(m)
                names.insert(n)
                if k.last == "url" { plain[n] = !value.isEmpty && plain[n] != false }
                if k.last == "url" || k.last == "pushurl" { urls.append(value) }
            }
            if k.section == "url", k.last == "insteadof" || k.last == "pushinsteadof" { rules.append((value, m)) }
        }
        // Without an address git takes one from an old kind of file, or the name itself
        for n in names where plain[n] != true {
            urls.append(n.exact ?? "")
            for a in [[], ["--push"]] as [[Name]] { if let r = try? repo.look(["remote", "get-url", "--all"] + a + ["--", n]), r.isGood { urls += r.out.text.cut(at: 10) } }
        }
        urls += urls.flatMap { u in rules.filter { u.begins($0.0) }.map { $0.1 + u.without($0.0.utf8.count) } }
        var out: [String] = []
        for u in urls {
            var at: [String]
            if u.lowercased().begins("file://") {
                let s = String(decoding: u.utf8.dropFirst(7).drop { $0 != 47 }, as: UTF8.self)
                at = [s, s.removingPercentEncoding ?? s]
            } else {
                // A colon before the first slash is an address for ssh
                if u.isEmpty || u.holds("://") || u.utf8.prefix(while: { $0 != 47 }).contains(58) { continue }
                at = [u.begins("/") ? u : repo.folder + "/" + u]
                if u.begins("~/") { at.append((repo.git.env["HOME"] ?? "") + u.without(1)) } else if u.begins("~") { at.append((u as NSString).expandingTildeInPath) }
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
        filters = Set(Programs.pairs(p).filter { Key($0.key).section == "filter" }.map(\.raw))
        fingerprint = items.isEmpty ? "none" : print.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
