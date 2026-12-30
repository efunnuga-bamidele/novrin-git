import Darwin
import Foundation

/// The app's own work with files. Paths inside a repository are rows of bytes and are only followed through real folders.
enum Disk {
    static func small(_ p: String, most: Int = 1 << 20) -> Data? { try? read(Name(p), most: most) }
    /// Not for pipes and devices, which could hang.
    static func read(_ p: Name, most: Int) throws -> Data {
        let f = with(p) { open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
        guard f >= 0 else { throw failure(p) }
        defer { close(f) }
        var s = stat()
        guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw Trouble("“\(p.last.text)” is not a file.") }
        guard s.st_size <= most else { throw Trouble("“\(p.last.text)” is too large for this.", .tooLarge) }
        var d = Data(capacity: Int(s.st_size) + 1), b = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let n = Darwin.read(f, &b, b.count)
            if n < 0 { if errno == EINTR { continue }; throw failure(p) }
            if n == 0 { return d }
            d.append(contentsOf: b[..<n])
            if d.count > most { throw Trouble("“\(p.last.text)” is too large for this.", .tooLarge) }
        }
    }
    static func with<T>(_ p: Name, _ go: (UnsafePointer<CChar>) -> T) -> T { (p.bytes + [0]).withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { go($0.baseAddress!) } } }
    static func facts(_ p: Name) -> stat? { var s = stat(); return with(p) { lstat($0, &s) } == 0 ? s : nil }
    static func failure(_ p: Name, _ code: Int32 = errno) -> Trouble { Trouble("“\(p.last.text)” could not be read or written.", details: String(cString: strerror(code))) }
    static func isFolder(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFDIR }

    /// The full path of something in a repository, when every step on the way is a real folder (or, with `make`, was made).
    static func place(_ root: String, _ p: Name, make: Bool = false) throws -> Name {
        let parts = p.bytes.split(separator: 47, omittingEmptySubsequences: false)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == [46] || $0 == [46, 46] || String(decoding: $0, as: UTF8.self).lowercased() == ".git" }) else { throw Trouble("“\(p.text)” is not a place inside the repository.") }
        var at = Name(root)
        for d in parts.dropLast() {
            at = at + "/" + Name(d)
            if let s = facts(at) { guard isFolder(s) else { throw Trouble("“\(p.text)” cannot be reached: “\(at.last.text)” is not a folder.") } } else {
                guard make else { throw Trouble("“\(p.text)” is no longer there.", .changed) }
                guard with(at, { mkdir($0, 0o777) }) == 0 else { throw failure(at) }
            }
        }
        return at + "/" + Name(parts.last!)
    }
    /// Moves, also to another disk. The target must not exist.
    static func move(_ a: Name, _ b: Name) throws {
        if with(a, { a in with(b) { renamex_np(a, $0, UInt32(RENAME_EXCL)) } }) == 0 { return }
        guard errno == EXDEV || errno == ENOTSUP else { throw failure(a) }
        try copy(a, b)
        guard with(a, unlink) == 0 else { throw failure(a) }
    }
    /// A copy with rights and extras; on a Mac disk a clone, which takes no room. The target must not exist.
    static func copy(_ a: Name, _ b: Name) throws {
        guard with(a, { a in with(b) { copyfile(a, $0, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_NOFOLLOW | COPYFILE_EXCL)) } }) == 0 else { throw failure(a) }
    }
    /// Puts new contents in the place of a file, with its rights and extras. `keep` gets the old file.
    static func replace(_ p: Name, with d: Data, was: Data, keep: Name?) throws {
        let new = p + Name(".novrin-\(UUID().uuidString.prefix(8))")
        guard let s = facts(p), s.st_mode & S_IFMT == S_IFREG else { throw Trouble("“\(p.last.text)” is not a file any more.", .changed) }
        let f = with(new) { open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, s.st_mode & 0o777) }
        guard f >= 0 else { throw failure(new) }
        var isIn = false
        defer { if !isIn { _ = with(new, unlink) } }
        do {
            defer { close(f) }
            _ = with(p) { p in with(new) { copyfile(p, $0, nil, copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR | COPYFILE_NOFOLLOW)) } }
            var at = 0
            try d.withUnsafeBytes { b in while at < b.count { let n = write(f, b.baseAddress! + at, b.count - at); if n < 0 { if errno == EINTR { continue }; throw failure(p) }; at += n } }
            guard fsync(f) == 0 else { throw failure(p) }
        }
        guard try read(p, most: max(was.count, 1)) == was else { throw Trouble("“\(p.last.text)” was changed meanwhile. Nothing was written.", .changed) }
        if let keep { try copy(p, keep) }
        guard with(new, { a in with(p) { rename(a, $0) } }) == 0 else { throw failure(p) }
        isIn = true
    }
    static func size(_ folder: String) -> Int64 {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.totalFileSizeKey]) else { return 0 }
        return e.reduce(0) { $0 + Int64((try? ($1 as? URL)?.resourceValues(forKeys: [.totalFileSizeKey]).totalFileSize) ?? 0) }
    }
}
