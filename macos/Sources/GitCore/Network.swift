import Foundation

/// What a click on “Send” would do, shown before it happens.
public struct Sending: Sendable, Equatable {
    public let remote: Remote, branch: Name, commit: String
    /// What the branch is called there, and its commit there as last got. Nil: not there yet, as far as known.
    public let there: Name, old: String?
    /// The commits the server does not have yet, and those that would disappear from it.
    public let new: [Commit], newCount: Int, lost: [Commit], lostCount: Int
    /// Whether the branch does not belong to a place yet.
    public let isFirst: Bool
    /// The branch there has another name than the one here.
    public var isElsewhere: Bool { there != branch }
    private var names: String { isElsewhere ? "\(branch.text):\(there.text)" : branch.text }
    public var command: String { "git push \(remote.name) \(names)" }
    public var forceCommand: String { "git push --force-with-lease=\(there.text):\((old ?? "").prefix(10)) \(remote.name) \(names)" }
}

extension Repo {
    /// All addresses with a name and password in them come out masked.
    public func sending(_ b: Branch, to r: Remote) throws -> Sending {
        var there = b.name
        if let u = b.upstream, u.bytes.starts(with: (r.name + "/").utf8) { there = Name(u.bytes.dropFirst(r.name.utf8.count + 1)) }
        let copy = Name("refs/remotes/\(r.name)/") + there, old = try commit(copy)
        let known: [Name] = [Name("--remotes=\(r.name)")]
        let new = [Name(b.commit), "--not"] + (old.map { [Name($0)] } ?? known), lost = old.map { [Name($0), "--not", Name(b.commit)] }
        return Sending(remote: r, branch: b.name, commit: b.commit, there: there, old: old, new: try list(new, most: 200), newCount: try count(new), lost: try lost.map { try list($0, most: 200) } ?? [], lostCount: try lost.map { try count($0) } ?? 0, isFirst: b.upstream == nil || b.isUpstreamGone)
    }
    func settings(_ key: String) throws -> [String] {
        let r = try look(["config", "--get-all", "-z", Name(key)])
        guard r.status <= 1 else { throw Repo.problem(r, "The settings of this repository cannot be read.") }
        return r.out.pieces.map(\.text)
    }
    /// The branch copies of a server.
    fileprivate func copies(_ r: String) throws -> [String: String] {
        Dictionary(try ask(["for-each-ref", "--format=%(refname) %(objectname)", Name("refs/remotes/\(r)/")]).text.split(separator: "\n").compactMap { let w = $0.split(separator: " "); return w.count == 2 ? (String(w[0]), String(w[1])) : nil }) { a, _ in a }
    }
}

extension Worker {
    /// The place is still the one that was shown, and its name means only this one: for “fetch” it can also be the name of a group of others.
    private func same(_ r: Remote) throws {
        guard !r.name.begins("-") else { throw Trouble("This place has a name that Git misreads.") }
        guard try repo.settings("remotes.\(r.name)").isEmpty else { throw Trouble("“\(r.name)” is also the name of a group of servers in the settings. Git would use those instead. This version does not do that.") }
        guard try repo.remote(r.name) == r else { throw Trouble("The address of “\(r.name)” was changed meanwhile. Look at it again.", .changed) }
    }
    /// Gets what is new. Only the copies of the server's branches change.
    public func get(_ r: Remote) throws -> Outcome {
        try same(r)
        for f in try repo.settings("remote.\(r.name).fetch") where !f.begins("^") {
            guard let to = f.utf8.firstIndex(of: 58).map({ String(decoding: f.utf8[$0...].dropFirst(), as: UTF8.self) }) else { continue }
            guard to.begins("refs/remotes/") else { throw Trouble("The settings of “\(r.name)” would write straight into your own branches or tags (\(to)). This version does not do that.") }
        }
        let before = try repo.copies(r.name)
        let ran: Ran
        do { ran = try act(["fetch", "--progress", "--no-recurse-submodules", "--no-prune-tags", "--no-auto-maintenance", "--", Name(r.name)], good: Set(0...127), network: true) } catch { try? keepReplaced(r, before); throw error }
        try keepReplaced(r, before)
        guard ran.isGood else { throw Worker.server(ran, "Getting did not work.") }
        let now = try repo.copies(r.name)
        return .done(now == before ? "Nothing new on “\(r.name)”." : "What is new on “\(r.name)” is here now. Your own branches and files are as before.")
    }
    /// If somebody replaced commits on the server, the old ones would be nowhere any more.
    private func keepReplaced(_ r: Remote, _ before: [String: String]) throws {
        let now = try repo.copies(r.name)
        for (ref, old) in before.sorted(by: { $0.key < $1.key }) where now[ref] != old {
            if let n = now[ref], try repo.isInside(old, n) { continue }
            if now[ref] == nil, try !repo.ask(["for-each-ref", "--count=1", "--format=x", "--contains", Name(old), "refs/heads", "refs/remotes", "refs/tags"]).isEmpty { continue }
            var p = back.new("“\(ref.dropFirst(13))” was \(now[ref] == nil ? "deleted" : "replaced") on the server", "git fetch \(r.name)")
            p.loose = old
            try back.keep(p)
            try back.finish(&p, .done)
        }
    }
    public enum How: Sendable { case merge, rebase }
    /// The second half of “pull”: takes in what was got.
    public func takeIn(_ how: How, _ seen: State) throws -> Outcome {
        guard let u = seen.upstream else { throw Trouble("This branch does not belong to a place on a server yet.") }
        guard let b = try repo.refs(stop: stop).servers.first(where: { $0.name == u }) ?? repo.refs(stop: stop).here.first(where: { $0.name == u }) else { throw Trouble("“\(u.text)” is not there.") }
        if let h = seen.head, try repo.isInside(b.commit, h) { return .done("You already have everything.") }
        if seen.head.map({ (try? repo.isInside($0, b.commit)) == true }) ?? false {
            // Nothing of one's own to combine: git only moves forward, and spares unsaved work by itself
            let s = try check(seen)
            return try moving("Took in what is new on “\(b.name.text)”", ["merge", "--ff-only", "--no-autostash", "--no-overwrite-ignore", b.ref], s, from: s.head, to: b.commit, done: "Your branch is up to date.", isForward: true)
        }
        return try how == .merge ? merge(b, seen) : rebase(onto: b, seen)
    }
    /// Sends exactly one commit to exactly one place.
    public func send(_ s: Sending, force: Bool = false, remember: Bool) throws -> Outcome {
        guard try repo.commit("refs/heads/" + s.branch) == s.commit else { throw Trouble("“\(s.branch.text)” has moved meanwhile. Look at the list again.", .changed) }
        try same(s.remote)
        guard try repo.settings("remote.\(s.remote.name).mirror").last != "true" else { throw Trouble("“\(s.remote.name)” is set up as a mirror: sending would replace everything there. This version does not do that.") }
        let copy = Name("refs/remotes/\(s.remote.name)/") + s.there
        guard try repo.commit(copy) == s.old else { throw Trouble("The state of the server that is known here has changed. Look at the list again.", .changed) }
        var args: [Name] = ["push", "--porcelain", "--progress", "--no-follow-tags", "--no-recurse-submodules"], p: Point?
        if force {
            guard let old = s.old else { throw Trouble("There is nothing on the server that could be replaced.") }
            args.append("--force-with-lease=refs/heads/" + s.there + Name(":\(old)"))
            p = back.new("Replaced “\(s.there.text)” on “\(s.remote.name)”", s.forceCommand)
            p!.loose = old
            try back.keep(p!)
        }
        let r: Ran
        do { r = try act(args + ["--", Name(s.remote.name), Name("\(s.commit):refs/heads/") + s.there], good: Set(0...127), network: true) } catch { if p != nil { try? back.finish(&p!, .done) }; throw error }
        guard r.isGood else {
            // With several addresses one can have taken it before another refused
            if r.out.text.split(separator: "\n").contains(where: { ["+\t", " \t", "*\t"].contains($0.prefix(2)) }) {
                if p != nil { try back.finish(&p!, .done) }
                throw Trouble("“\(s.remote.name)” has several addresses. At least one took it, and another did not.", details: r.out.text + r.error)
            }
            if let p { try? back.forget(p) }
            let all = r.out.text + r.error
            if all.contains("stale info") { throw Trouble("Somebody has sent something new to the server since you last got it. Nothing was replaced. Get first, and look again.", .serverIsNewer, details: all) }
            if all.contains("(fetch first)") || all.contains("non-fast-forward") { throw Trouble("The server has commits that you do not have yet. Nothing was sent. Get and take in first.", .serverIsNewer, details: all) }
            if all.contains("[remote rejected]") { throw Trouble("The server did not accept it. Nothing was sent.", details: all) }
            throw Worker.server(r, "Sending did not work.")
        }
        if p != nil { try back.finish(&p!, .done) }
        if remember, s.isFirst { try act(["branch", "--set-upstream-to=" + Name("\(s.remote.name)/") + s.there, "--", s.branch], or: "It is sent, but the place could not be noted for this branch.") }
        return .done(force ? "“\(s.there.text)” on “\(s.remote.name)” is replaced. “Way Back” has the old commits." : "Sent to “\(s.remote.name)”.")
    }
    public func sendTag(_ t: Branch, to r: Remote) throws -> Outcome {
        try same(r)
        guard try repo.settings("remote.\(r.name).mirror").last != "true" else { throw Trouble("This version does not send tags to this place.") }
        let x = try act(["push", "--porcelain", "--no-follow-tags", "--no-recurse-submodules", "--", Name(r.name), Name("\(t.object):") + t.ref], good: Set(0...127), network: true)
        guard x.isGood else { throw (x.out.text + x.error).contains("already exists") ? Trouble("The server already has another tag with this name. Nothing was sent.") : Worker.server(x, "Sending did not work.") }
        return .done("The tag “\(t.name.text)” is sent to “\(r.name)”.")
    }
    public func addRemote(_ name: String, _ address: String) throws -> Outcome {
        let a = try Network.address(address)
        guard name.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_.\-]*/) != nil else { throw Trouble("Use letters, digits, “-” and “_” for the name.") }
        guard try !repo.refs().remotes.contains(where: { $0.name == name }) else { throw Trouble("There is already a place with this name.") }
        try act(["remote", "add", "--", Name(name), Name(a)], or: "The place could not be added.")
        return .done("“\(name)” is added. Nothing was sent yet.")
    }

    static func server(_ r: Ran, _ text: String) -> Trouble {
        let e = r.error, l = e.lowercased()
        func t(_ s: String) -> Trouble { Trouble(s, .signIn, details: e) }
        if r.wasStopped { return Trouble("Stopped.", .stopped, details: e) }
        if l.contains("terminal prompts disabled") || l.contains("could not read username") || l.contains("could not read password") { return t("The server wants a sign-in, and Git has none stored for it. This app never asks for passwords. Sign in once in Terminal (for GitHub, for example, with “gh auth login”), then try again.") }
        if l.contains("authentication failed") || l.contains("invalid username") || l.contains("http basic: access denied") || l.contains("error: 403") || l.contains("error: 401") { return t("The server did not accept the sign-in that Git has stored. Renew it in Terminal, then try again.") }
        if l.contains("host key verification failed") { return t(l.contains("has changed") ? "The key of this server is another one than before. That can be a danger. Ask whoever runs the server before you go on." : "Your Mac does not know this server yet. Connect to it once in Terminal with ssh, compare its key, and say yes there. Then try again.") }
        if l.contains("permission denied") && (l.contains("publickey") || l.contains("password")) { return t("The server did not accept a key of yours. Add your public key there, or load your key in Terminal with “ssh-add”.") }
        if l.contains("could not resolve host") || l.contains("could not resolve hostname") || l.contains("couldn't connect") || l.contains("failed to connect") || l.contains("network is unreachable") || l.contains("operation timed out") || l.contains("connection refused") { return Trouble("The server cannot be reached. Check your connection and the address.", details: e) }
        if l.contains("repository not found") || l.contains("does not appear to be a git repository") || l.contains("not found") || l.contains("does not exist") { return Trouble("There is no such repository at this address, or you may not see it.", details: e) }
        return explain(r, text)
    }
}

public enum Network {
    /// An address git may be given: no options, no helper programs.
    static func address(_ s: String) throws -> String {
        let a = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !a.begins("-"), !a.holds("::"), !a.unicodeScalars.contains(where: Plain.isHidden) else { throw Trouble("This is not an address the app can use.") }
        if a.holds("://") { guard ["https", "http", "ssh", "git", "file"].contains(a.components(separatedBy: "://")[0].lowercased()) else { throw Trouble("The app can use https, http, ssh and git addresses, and folders on this Mac.") } }
        if let u = URLComponents(string: a), u.password != nil { throw Trouble("There is a password in this address. It would be stored readable in the settings of the repository. Take it out; Git asks its own sign-in for it.") }
        if let u = URLComponents(string: a), ["https", "http"].contains(u.scheme?.lowercased()), let n = u.user, n.count >= 32 || ["ghp_", "gho_", "github_pat_", "glpat-", "hf_"].contains(where: n.hasPrefix) { throw Trouble("The name in this address looks like a key. It would be stored readable in the settings of the repository. Take it out; Git asks its own sign-in for it.") }
        return a
    }
    /// The name a clone would get.
    public static func name(_ address: String) -> String {
        let last = address.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }
    public static func clone(_ address: String, to folder: String, git: Git, stop: Stop, progress: @escaping @Sendable (String) -> Void) throws -> String {
        let a = try self.address(address)
        guard Disk.facts(Name(folder)) == nil else { throw Trouble("There is already something with this name in that folder. Choose another name.") }
        let up = (folder as NSString).deletingLastPathComponent
        guard Repo.real(up) != nil else { throw Trouble("The folder for it is not there.") }
        var g = git
        g.env["GIT_ALLOW_PROTOCOL"] = "https:http:ssh:git:file"
        let r = try g.plain(["clone", "--progress", "--no-recurse-submodules", "--", Name(a), Name(folder)], in: up, settings: [("core.symlinks", "true")], stop: stop, limit: nil) { d in if let s = d.text.split(whereSeparator: { $0.isNewline || $0 == "\r" }).last { progress(Plain.masked(Plain.text(String(s)))) } }
        guard r.isGood else {
            if r.error.contains("Clone succeeded, but checkout failed") { throw Trouble("The repository is here, but not all of its files could be written. Open the folder and look at the changes.", details: r.error) }
            throw Worker.server(r, "It could not be cloned.")
        }
        return folder
    }
    public static func make(_ folder: String, git: Git) throws -> String {
        guard let f = Repo.real(folder) else { throw Trouble("The folder is not there.") }
        guard Disk.facts(Name(f + "/.git")) == nil else { throw Trouble("This folder already is a Git repository.") }
        let own = try git.plain(["config", "--get", "init.defaultBranch"], in: f)
        let r = try git.plain(["init", "-q"] + (own.isGood ? [] : ["-b", "main"]) + ["--", Name(f)], in: f)
        guard r.isGood else { throw Trouble("The repository could not be made.", details: r.error) }
        return f
    }
}
