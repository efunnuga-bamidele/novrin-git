import Foundation
import Testing
@testable import GitCore

@Suite struct ConflictTests {
    /// A merge that stops at `f`, with these three versions.
    static func stopped(_ b: Bench, _ base: String?, _ here: String?, _ there: String?, config: [(Name, Name)] = [], outside: Bool = false) throws -> (Box, Entry) {
        let r = try b.make("r\(UUID().uuidString.prefix(4))")
        for (k, v) in config { try r.git("config", k, v) }
        func set(_ s: String?, _ m: String) throws { if let s { try r.write("f", s) } else if r.has("f") { try r.remove("f") }; try r.commit(m, [m: m]) }
        try set(base, "base"); try r.git("switch", "-q", "-c", "side"); try set(there, "there"); try r.git("switch", "-q", "main"); try set(here, "here")
        if outside { try r.git("merge", "-q", "side", good: false) } else { guard case .conflicts = try r.worker.merge(r.branch("side"), r.state) else { throw Trouble("no conflict") } }
        return (r, try #require(try r.state.clashes.first))
    }
    @Test func blocks() throws {
        let b = try Bench(), t = (1...30).map { "l\($0)\n" }
        func with(_ x: [Int: String]) -> String { t.enumerated().map { x[$0.offset + 1] ?? $0.element }.joined() }
        let (r, e) = try Self.stopped(b, t.joined(), with([3: "here\n", 20: "H\n", 28: "only here\n"]), with([3: "there\n", 20: "T1\nT2\n", 10: "only there\n"]))
        let c = try r.repo.conflict(e)
        #expect(c.blocks == 2 && !c.isTouched && c.whole == nil)
        #expect(c.pieces.contains(.block(here: Data("here\n".utf8), base: Data("l3\n".utf8), there: Data("there\n".utf8))))
        #expect(c.result([.here, nil]) == nil)
        let common = [10: "only there\n", 28: "only here\n"]
        func text(_ x: [Conflict.Choice?]) -> String? { c.result(x).map { String(decoding: $0, as: UTF8.self) } }
        #expect(text([.here, .there]) == with(common.merging([3: "here\n", 20: "T1\nT2\n"]) { $1 }))
        #expect(text([.hereThere, .thereHere]) == with(common.merging([3: "here\nthere\n", 20: "T1\nT2\nH\n"]) { $1 }))
        #expect(text([.base, .typed("mine")]) == with(common.merging([20: "mine\n"]) { $1 }))
        #expect(text([.typed(""), .base]) == with(common.merging([3: ""]) { $1 }))
        // Not solved as long as there are marks
        trouble { _ = try r.worker.solve("f") }
        trouble { _ = try r.worker.commit("x", r.state) }
        try r.worker.write(c.result([.here, .there])!, for: c)
        #expect(try r.state.clashes.count == 1)
        trouble(.changed) { try r.worker.write(Data(), for: c) }
        _ = try r.worker.solve("f")
        #expect(try r.state.clashes.isEmpty && r.state.operation?.kind == .merge)
        _ = try r.worker.commit(r.state.operation!.message, r.state)
        #expect(try r.git("log", "-1", "--format=%P").split(separator: " ").count == 2)
        #expect(try r.points.first { $0.movesBranch }?.stage == .done)
    }
    /// Lines that look like marks, in the texts themselves.
    @Test func falseMarks() throws {
        let b = try Bench()
        let (r, e) = try Self.stopped(b, "Title\n=======\na\n", "Title\n=======\nhere\n=======\nx\n", "Title\n=======\nthere\n<<<<<<< no\n")
        let c = try r.repo.conflict(e)
        #expect(!c.isTouched && c.blocks == 1)
        #expect(c.result([.here]) == Data("Title\n=======\nhere\n=======\nx\n".utf8))
        #expect(c.result([.there]) == Data("Title\n=======\nthere\n<<<<<<< no\n".utf8))
        try r.worker.write(c.result([.there])!, for: c)
        trouble { _ = try r.worker.solve("f") }
        _ = try r.worker.solve("f", anyway: true)
        #expect(try r.state.clashes.isEmpty)
    }
    @Test(arguments: ["merge", "diff3", "zdiff3"]) func begunElsewhere(_ style: String) throws {
        let b = try Bench(), (r, e) = try Self.stopped(b, "a\nb\nc\nd\n", "a\nh\nsame\nd\n", "a\nt\nsame\nd\n", config: [("merge.conflictStyle", Name(style))], outside: true)
        var c = try r.repo.conflict(e)
        #expect(!c.isTouched && c.blocks == 1)
        // Partly edited: the blocks come from the file
        try r.write("f", "edited\n" + r.read("f")!)
        c = try r.repo.conflict(e)
        #expect(c.isTouched && c.blocks == 1 && String(decoding: c.result([.here])!, as: UTF8.self).hasPrefix("edited\na\nh\n"))
        try r.write("f", "<<<<<<< x\nbroken\n")
        #expect(try r.repo.conflict(e).whole == .odd)
        try r.write("f", "all done\n")
        c = try r.repo.conflict(e)
        #expect(c.blocks == 0 && c.result([]) == Data("all done\n".utf8))
        _ = try r.worker.solve("f")
    }
    @Test func windowsLines() throws {
        let b = try Bench(), (r, e) = try Self.stopped(b, "a\r\nb\r\nc", "a\r\nh\r\nc", "a\r\nt", config: [])
        let c = try r.repo.conflict(e)
        #expect(c.result([.here]) == Data("a\r\nh\r\nc".utf8) && c.result([.there]) == Data("a\r\nt".utf8))
        #expect(c.result([.thereHere]) == Data("a\r\nt\r\nh\r\nc".utf8))
        #expect(String(decoding: c.result([.typed("x\ny")])!, as: UTF8.self).hasSuffix("x\r\ny\r\n"))
        // Turned by git on the way to the disk
        let (q, f) = try Self.stopped(b, "a\nb\nc\n", "a\nh\nc\n", "a\nt\nc\n", config: [("core.autocrlf", "true")])
        let d = try q.repo.conflict(f)
        #expect(d.blocks == 1 && d.result([.there]) == Data("a\r\nt\r\nc\r\n".utf8))
    }
    @Test func deletedOnOneSide() throws {
        let b = try Bench()
        for (here, there) in [("changed\n", nil), (nil, "changed\n")] as [(String?, String?)] {
            for side in [Conflict.Choice.here, .there] {
                let (r, e) = try Self.stopped(b, "a\nb\n", here, there), c = try r.repo.conflict(e)
                #expect(c.whole == .gone)
                _ = try r.worker.take(side, c)
                let want = side == .here ? here : there
                #expect(try r.read("f") == want && r.state.clashes.isEmpty)
                _ = try r.worker.commit("done", r.state)
                #expect(try r.git("ls-files", "f").isEmpty == (want == nil))
            }
        }
        let (r, e) = try Self.stopped(b, nil, "h\0\n", "t\0\n"), c = try r.repo.conflict(e)
        #expect(c.whole == .binary && c.base == nil && c.clash == .bothAdded)
        try r.write("f", "mine\0")
        _ = try r.worker.take(.there, c)
        #expect(r.read("f") == "t\0\n")
        // What lay there before is kept
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(r.read("f") == "mine\0")
    }
}
