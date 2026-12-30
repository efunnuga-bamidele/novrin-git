import Darwin
import Foundation

/// How a program ended, and what it said.
public struct Ran: Sendable {
    public var status: Int32 = -1, out = Data(), err = Data()
    public var wasStopped = false, isLate = false, isCut = false, wasKilled = false
    public var isGood: Bool { status == 0 && !wasStopped && !isLate && !isCut }
    public var error: String { String(decoding: err.suffix(20_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Starts a program directly, without a shell, in a session of its own: it has no terminal, and everything it starts can be ended with it.
enum Runner {
    struct Order: Sendable {
        var program: String, args: [Name], env: [String: String], folder: String
        var input: Data?, stop: Stop?, limit: Double?, most = Limits.output
    }
    /// `onOut` gets the output piece by piece instead of `Ran.out`.
    static func run(_ o: Order, onOut: ((UnsafeRawBufferPointer) throws -> Void)? = nil, onErr: ((Data) -> Void)? = nil) throws -> Ran {
        var ends: [Int32] = []
        defer { ends.forEach { if $0 >= 0 { close($0) } } }
        func pipe() throws -> (Int, Int) {
            var p: [Int32] = [0, 0]
            guard Darwin.pipe(&p) == 0 else { throw Trouble("This Mac has no room for another connection between programs.", details: String(cString: strerror(errno))) }
            p.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
            ends += p
            return (ends.count - 2, ends.count - 1)
        }
        func shut(_ n: Int) { if ends[n] >= 0 { close(ends[n]); ends[n] = -1 } }
        let i = try pipe(), out = try pipe(), err = try pipe()
        for n in [i.1, out.0, err.0] { _ = fcntl(ends[n], F_SETFL, fcntl(ends[n], F_GETFL) | O_NONBLOCK) }
        _ = fcntl(ends[i.1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_adddup2(&actions, ends[i.0], 0)
        posix_spawn_file_actions_adddup2(&actions, ends[out.1], 1)
        posix_spawn_file_actions_adddup2(&actions, ends[err.1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, o.folder)
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        // A word with a zero byte would arrive shortened
        guard !o.args.contains(where: { $0.bytes.contains(0) }), !o.env.contains(where: { $0.key.utf8.contains(0) || $0.value.utf8.contains(0) }) else { throw Trouble("A name holds a sign that cannot be handed over.") }
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(o.program)] + o.args.map { a in (a.bytes + [0]).withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { strdup($0.baseAddress!) } } } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = o.env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, o.program, &actions, &attributes, &argv, &envp)
        guard code == 0 else { throw code == ENOENT && !FileManager.default.fileExists(atPath: o.folder) ? Trouble("The folder is no longer there.", .notRepository) : Trouble("Git could not be started.", details: String(cString: strerror(code))) }
        [i.0, out.1, err.1].forEach(shut)
        if o.input == nil { shut(i.1) }

        var r = Ran(), sent = 0, ended: Date?, asked: Date?, problem: (any Error)?
        let start = Date.now
        var buffer = [UInt8](repeating: 0, count: 1 << 17)
        var whole = 0
        func end(_ signal: Int32) { kill(-pid, signal); if ended == nil { kill(pid, signal) } }
        /// Reads what is there. False at the end of the pipe.
        func take(_ n: Int, _ use: (UnsafeRawBufferPointer) throws -> Void) rethrows -> Bool {
            while true {
                let k = read(ends[n], &buffer, buffer.count)
                if k > 0 { try buffer.withUnsafeBytes { try use(UnsafeRawBufferPointer(rebasing: $0[..<k])) }; if k < buffer.count { return true } } else if k == 0 { return false } else { return errno == EAGAIN || errno == EINTR }
            }
        }
        while true {
            var p: [pollfd] = [], which: [Int] = []
            for (n, e) in [(out.0, POLLIN), (err.0, POLLIN), (i.1, POLLOUT)] where ends[n] >= 0 { p.append(pollfd(fd: ends[n], events: Int16(e), revents: 0)); which.append(n) }
            if p.isEmpty, ended != nil { break }
            poll(&p, nfds_t(p.count), ended == nil ? (p.isEmpty ? 5 : 50) : 20)
            var heard = false
            for (k, n) in which.enumerated() where p[k].revents != 0 {
                if n == i.1 {
                    let left = o.input!.count - sent
                    let k = o.input!.withUnsafeBytes { write(ends[n], $0.baseAddress.map { $0 + sent }, min(left, 1 << 16)) }
                    if k > 0 { sent += k } else if k < 0, errno != EAGAIN, errno != EINTR { shut(n); continue }
                    if sent == o.input!.count { shut(n) }
                } else if n == out.0 {
                    heard = true
                    do {
                        if try !take(n, { b in
                            whole += b.count
                            if problem != nil { return }
                            if whole > o.most { r.isCut = true; return }
                            if let onOut { try onOut(b) } else { r.out.append(contentsOf: b) }
                        }) { shut(n) }
                    } catch { problem = error }
                } else {
                    heard = true
                    if !take(n, { b in if r.err.count < 1 << 20 { r.err.append(contentsOf: b) }; onErr?(Data(b)) }) { shut(n) }
                }
            }
            if ended == nil {
                var s: Int32 = 0
                let w = waitpid(pid, &s, WNOHANG)
                if w == pid || (w < 0 && errno == ECHILD) {
                    ended = .now
                    r.status = w == pid ? (s & 0x7F == 0 ? (s >> 8) & 0xFF : 128 + (s & 0x7F)) : -1
                    // Something a hook left behind may hold the pipes open and even go on talking. What git itself said is in them already, and one more round reads all of it
                    continue
                }
                if asked == nil {
                    if o.stop?.isSet == true { r.wasStopped = true } else if let l = o.limit, Date.now.timeIntervalSince(start) > l { r.isLate = true } else if !r.isCut, problem == nil { continue }
                    asked = .now
                    end(SIGTERM)
                } else if let a = asked, Date.now.timeIntervalSince(a) > 3, !r.wasKilled { r.wasKilled = true; end(SIGKILL) } else if let a = asked, Date.now.timeIntervalSince(a) > 6 { break }
            } else if !heard || Date.now.timeIntervalSince(ended!) > 0.5 { break }
        }
        if let problem { throw problem }
        return r
    }
}
