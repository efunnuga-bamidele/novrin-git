import CryptoKit
import Foundation

/// The programs a repository would start: its hooks, and what its own settings name.
public struct Programs: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Hashable { public let what: String, detail: String }
    public let items: [Item]
    /// The same as long as none of them changes.
    public let fingerprint: String

    private static let single: Set<String> = ["core.hookspath", "core.sshcommand", "core.gitproxy", "core.askpass", "core.editor", "core.pager", "core.alternaterefscommand", "sequence.editor", "gpg.ssh.defaultkeycommand", "diff.external", "include.path"]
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
        case "remote": return ["uploadpack", "receivepack", "vcs"].contains(end)
        case "submodule": return end == "update" && value.hasPrefix("!")
        case "trailer": return end == "command" || end == "cmd"
        case "protocol": return end == "allow"
        default: return false
        }
    }
    public init(_ repo: Repo) throws {
        let p = try repo.ask(["config", "--list", "-z", "--show-scope"], or: "The settings of this repository cannot be read.").pieces
        var items: [Item] = [], print = SHA256(), hooks = repo.commonDir + "/hooks"
        func add(_ d: some DataProtocol) { withUnsafeBytes(of: UInt64(d.count)) { print.update(bufferPointer: $0) }; print.update(data: d) }
        for i in stride(from: 0, to: p.count - 1, by: 2) {
            // The app's own overrides are listed too
            if p[i] == "command" { continue }
            let s = String(decoding: p[i + 1].bytes, as: UTF8.self), cut = s.firstIndex(of: "\n")
            let key = String(s[..<(cut ?? s.endIndex)]), value = cut.map { String(s[s.index(after: $0)...]) } ?? ""
            if key.lowercased() == "core.hookspath" { hooks = value }
            guard p[i] == "local" || p[i] == "worktree", Programs.names(key, value) else { continue }
            items.append(Item(what: "Setting \(Plain.text(key))", detail: Plain.masked(Plain.text(value))))
            add(p[i + 1].bytes)
        }
        if hooks.hasPrefix("~/") { hooks = (repo.git.env["HOME"] ?? "") + hooks.dropFirst() } else if !hooks.hasPrefix("/") { hooks = repo.folder + "/" + hooks }
        for n in ((try? FileManager.default.contentsOfDirectory(atPath: hooks)) ?? []).sorted() where !n.hasSuffix(".sample") && !n.hasPrefix(".") {
            let f = hooks + "/" + n
            var s = stat()
            guard stat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_mode & 0o111 != 0 else { continue }
            items.append(Item(what: "Hook \(Plain.text(n))", detail: Plain.text(f)))
            add(Array(n.utf8))
            add(Disk.small(f, most: 4 << 20) ?? Data("\(s.st_size) \(s.st_mtimespec.tv_sec) \(s.st_ino)".utf8))
        }
        self.items = items
        fingerprint = items.isEmpty ? "none" : print.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
