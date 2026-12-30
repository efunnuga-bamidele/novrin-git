import Foundation
import Testing
@testable import GitCore

@Suite struct PatchTests {
    /// Every kind of end, and characters that are no UTF-8.
    static let pairs: [(String, Data, Data)] = [
        ("simple", Data("a\nb\nc\n".utf8), Data("a\nB\nc\nd\n".utf8)), ("no end", Data("a\nb".utf8), Data("a\nb\nc".utf8)), ("end taken", Data("a\nb\n".utf8), Data("a\nb".utf8)), ("end given", Data("a\nb".utf8), Data("a\nb\n".utf8)),
        ("windows", Data("a\r\nb\r\nc\r\n".utf8), Data("a\r\nx\r\nc\r\ny".utf8)), ("mixed", Data("a\r\nb\nc\r\n".utf8), Data("a\nb\r\nc\n".utf8)), ("latin", Data([0x61, 0xE9, 10, 0xFC, 10]), Data([0x61, 0xE9, 10, 0xE4, 10, 0xFF])),
        ("old mac", Data("a\rb\rc".utf8), Data("a\rx\rc".utf8)), ("empty lines", Data("\n\na\n\n".utf8), Data("\na\n\n\n".utf8)), ("signs", Data("-a\n+b\n\\ No newline at end of file\n@@ -1 +1 @@\n".utf8), Data("+b\n--- a\n\\ No newline at end of file\ndiff --git a/x b/x\n".utf8)), ("to empty", Data("a\nb".utf8), Data()),
    ]
    @Test(arguments: 0..<pairs.count) func anyChoiceOfLines(_ n: Int) throws {
        let (name, old, new) = Self.pairs[n], b = try Bench(), r = try b.make()
        try r.write("f", old); try r.commit("one"); try r.write("f", new)
        let p = try r.repo.patch(.unstaged("f"))
        #expect(p.whole == nil && p.side(.gone) == old && p.side(.new) == new, "\(name)")
        let own = p.lines.indices.filter { p.lines[$0].kind != .same }
        #expect(own.count <= 10)
        for bits in 0..<(1 << own.count) {
            let c = Set(own.indices.filter { bits >> $0 & 1 == 1 }.map { own[$0] }), t = p.compose { c.contains($0) }
            if c.isEmpty { #expect(t == old) }
            if c.count == own.count { #expect(t == new) }
            // Nothing but lines of the two sides, whole
            let ends: Set<UInt8> = [10, 13], all = Set((old.split(whereSeparator: { ends.contains($0) }) + new.split(whereSeparator: { ends.contains($0) })).map { Data($0) })
            #expect(t.split(whereSeparator: { ends.contains($0) }).allSatisfy { all.contains(Data($0)) }, "\(name) \(bits)")
        }
    }
    @Test(arguments: 0..<pairs.count) func linesInAndOut(_ n: Int) throws {
        let (_, old, new) = Self.pairs[n], b = try Bench(), r = try b.make()
        try r.write("f", old); try r.commit("one"); try r.write("f", new)
        // Line by line in, until the next commit holds exactly the new file
        for _ in 0..<20 {
            guard let e = try? r.entry("f"), e.unstaged != nil else { break }
            let p = try r.repo.patch(.unstaged("f")), one = try #require(p.lines.indices.first { p.lines[$0].kind != .same })
            let index = try r.repo.ask(["cat-file", "blob", ":f"])
            try r.worker.lines(.unstaged("f"), p, [one], of: e)
            let want = p.compose { $0 == one }
            #expect(p.side(.gone) == index)
            #expect(try r.repo.ask(["cat-file", "blob", ":f"]) == want)
            #expect(FileManager.default.contents(atPath: r.path + "/f") == new)
        }
        #expect(try r.repo.ask(["cat-file", "blob", ":f"]) == new)
        // And out again
        for _ in 0..<20 {
            guard let e = try? r.entry("f"), e.staged != nil else { break }
            let s = Source.staged("f", from: nil), p = try r.repo.patch(s), one = try #require(p.lines.indices.last { p.lines[$0].kind != .same })
            try r.worker.lines(s, p, [one], of: e)
        }
        #expect(try r.repo.ask(["cat-file", "blob", ":f"]) == old)
        #expect(FileManager.default.contents(atPath: r.path + "/f") == new)
    }
    @Test func linesOfNewAndDeletedFiles() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["gone": "a\nb\nc\n"])
        try r.write("- new", "1\n2\n3\n"); chmod(r.path + "/- new", 0o755)
        var p = try r.repo.patch(.new("- new"))
        #expect(p.lines.count == 3)
        try r.worker.lines(.new("- new"), p, [0, 2], of: r.entry("- new"))
        #expect(try r.git("show", ":- new") == "1\n3\n")
        #expect(try r.git("ls-files", "-s", "--", "- new").hasPrefix("100755"))
        try r.remove("gone")
        p = try r.repo.patch(.unstaged("gone"))
        try r.worker.lines(.unstaged("gone"), p, [1], of: r.entry("gone"))
        #expect(try r.git("show", ":gone") == "a\nc\n")
        // Changed while the page showed something else
        try r.write("- new", "1\n2\n3\n4\n")
        let old = try r.repo.patch(.unstaged("- new")), e = try r.entry("- new")
        try r.write("- new", "1\n2\n5\n")
        trouble(.changed) { try r.worker.lines(.unstaged("- new"), old, [1], of: e) }
        trouble(.changed) { _ = try r.worker.throwAway(old, [1], of: e) }
        #expect(r.read("- new") == "1\n2\n5\n")
    }
    @Test func lineEndsThatGitTurns() throws {
        let b = try Bench(), r = try b.make()
        try r.write(".gitattributes", "*.txt text eol=crlf\n"); try r.write("f.txt", "a\r\nb\r\nc\r\n"); try r.commit("one")
        try r.write("f.txt", "a\r\nX\r\nc\r\nd\r\n")
        let p = try r.repo.patch(.unstaged("f.txt")), n = try #require(p.lines.lastIndex { $0.kind == .new })
        try r.worker.lines(.unstaged("f.txt"), p, [n], of: r.entry("f.txt"))
        #expect(try r.git("show", ":f.txt") == "a\nb\nc\nd\n")
        // Single lines cannot be thrown away here, the whole file can
        let q = try r.repo.patch(.unstaged("f.txt"))
        trouble { _ = try r.worker.throwAway(q, [1], of: r.entry("f.txt")) }
        #expect(r.read("f.txt") == "a\r\nX\r\nc\r\nd\r\n")
        _ = try r.worker.throwAway([r.entry("f.txt")])
        #expect(r.read("f.txt") == "a\r\nb\r\nc\r\nd\r\n")
    }
    @Test func wholeOnly() throws {
        let b = try Bench(), r = try b.make()
        try r.write("bin", Data([0, 1, 2])); symlink("bin", r.path + "/link"); try r.write("mode", "x\n"); try r.write("type", "x\n"); try r.write("empty", ""); try r.commit("one")
        try r.write("bin", Data([0, 1, 3])); try r.remove("link"); symlink("mode", r.path + "/link"); chmod(r.path + "/mode", 0o755); try r.remove("type"); symlink("mode", r.path + "/type"); try r.write("new", ""); try r.remove("empty")
        #expect(try r.repo.patch(.unstaged("bin")).whole == .binary)
        #expect(try r.repo.patch(.unstaged("link")).whole == .link)
        #expect(try r.repo.patch(.unstaged("mode")).isModeOnly)
        #expect(try r.repo.patch(.unstaged("type")).whole != nil)
        #expect(try r.repo.patch(.new("new")).whole == .empty)
        #expect(try r.repo.patch(.unstaged("empty")).whole == .empty)
        let all = try r.state.entries
        try r.worker.putIn(all)
        #expect(try r.state.unstaged.isEmpty)
        try r.worker.takeOut(r.state.staged)
        #expect(try r.state.entries == all)
        let was = try r.print
        _ = try r.worker.throwAway(all)
        #expect(try r.state.entries.isEmpty)
        #expect(try r.git("diff", "HEAD").isEmpty)
        _ = try r.worker.bringBack(#require(try r.points.first), r.state)
        #expect(try r.print == was)
    }
    @Test func rowsAndWords() throws {
        let b = try Bench(), r = try b.make(), t = (1...40).map { "line \($0)\n" }.joined()
        try r.commit("one", ["f": t]); try r.write("f", t.replacingOccurrences(of: "line 20\n", with: "line twenty\nmore\n"))
        let p = try r.repo.patch(.unstaged("f")), one = Rows.make(p, isInOne: true), two = Rows.make(p, isInOne: false)
        #expect(one.count == 1 + 3 + 3 + 3 + 1 && two.count == 1 + 3 + 2 + 3 + 1)
        #expect(one.filter { if case .fold = $0.kind { true } else { false } }.count == 2)
        let last = Rows.make(p, isInOne: true, open: [0, 25]).last { $0.kind == .same }
        #expect(last?.oldNumber == 40 && last?.newNumber == 41)
        let m = Words.marks("let a = one + two", "let a = one + three")
        #expect(m.old == [14..<17] && m.new == [14..<19])
        #expect(Words.marks("abc def", "xyz 123").old.isEmpty)
    }
}
