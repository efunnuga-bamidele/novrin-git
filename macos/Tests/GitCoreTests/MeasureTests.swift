import Foundation
import Testing
@testable import GitCore

/// 100,000 commits and 50,000 files. Only with `NOVRIN_MEASURE=1`; prints the times.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NOVRIN_MEASURE"] != nil), .serialized) struct MeasureTests {
    @Test func large() throws {
        let b = try Bench(), r = try b.make()
        func time<T>(_ n: String, _ go: () throws -> T) rethrows -> T { let t = Date.now; let x = try go(); Swift.print(String(format: "time  %-46@ %.2f s", n as NSString, Date.now.timeIntervalSince(t))); return x }
        var d = Data()
        func add(_ s: String) { d.append(contentsOf: s.utf8) }
        add("blob\nmark :1\ndata 4\none\n\n")
        // Every tenth commit starts a branch that is merged five later
        var at = 1_500_000_000
        for n in 1...100_000 {
            at += 600
            let msg = "Change number \(n) of the garden", who = ["Ada", "Ben", "Cem", "Eva"][n % 4]
            add("commit refs/heads/main\nmark :\(n + 1)\nauthor \(who) <\(who)@example.invalid> \(at) +0000\ncommitter \(who) <\(who)@example.invalid> \(at) +0000\ndata \(msg.utf8.count)\n\(msg)\n")
            if n > 1 { add("from :\(n % 10 == 0 ? n - 4 : n)\n") }
            if n > 20, n % 10 == 0 { add("merge :\(n)\n") }
            if n == 1 { for f in 0..<50_000 { add("M 100644 :1 folder\(f / 500)/file \(f).txt\n") } } else { for k in n % 10 == 0 ? max(2, n - 4)...n : n...n { add("M 100644 inline folder\(k % 100)/log.txt\ndata \(String(k).utf8.count + 1)\n\(k)\n\n") } }
        }
        try time("making it") { try b.run(["fast-import", "--quiet"], in: r.path, input: d) }
        try time("writing 50,000 files") { try b.run(["reset", "-q", "--hard", "main"], in: r.path) }
        let repo = try time("opening") { try r.repo }
        for k in 1...2 { _ = try time("state \(k)") { try repo.state() } }
        var first: Date?, all: [Commit] = [], g = Graph(), rows = 0, wide = 0
        let t = Date.now
        try time("history, whole") { try repo.history { first = first ?? .now; all += $0; return true } }
        Swift.print(String(format: "time  first commits on the page %30.2f s", first!.timeIntervalSince(t)))
        time("graph") { for c in all { let x = g.next(c); rows += 1; wide = max(wide, x.pass.count) } }
        #expect(all.count >= 90_000 && rows == all.count)
        Swift.print("commits \(all.count), widest \(wide)")
        var q = Search(), n = 0
        q.text = "number 777"; try time("search text") { try repo.history(q) { n += $0.count; return true } }
        q = Search(); q.person = "ada"; try time("search person") { try repo.history(q) { _ in true } }
        q = Search(); q.file = "folder7/log"; try time("search file") { try repo.history(q) { _ in true } }
        q = Search(); q.only = "folder7/log.txt"; n = 0; try time("history of one file") { try repo.history(q) { n += $0.count; return true } }
        #expect(n > 500)
        _ = try time("blame") { try repo.blame("folder7/log.txt") }
        _ = try time("detail of a commit") { try repo.detail(all[5].id) }
        _ = try time("branches") { try repo.refs() }
        for f in stride(from: 0, to: 50_000, by: 5) { try r.write("folder\(f / 500)/file \(f).txt", "two\n") }
        for f in 0..<10_000 { try r.write("new\(f / 500)/\(f).txt", "n\n") }
        let s = try time("state with 20,000 changes") { try repo.state() }
        #expect(s.entries.count == 20_000)
        _ = try time("one difference") { try repo.patch(.unstaged(s.entries[0].path)) }
        try time("putting in 20,000") { try r.worker.putIn(s.entries) }
        try time("taking out 20,000") { try r.worker.takeOut(r.state.entries) }
        _ = try time("throwing away 20,000") { try r.worker.throwAway(r.state.entries) }
        #expect(try r.state.entries.isEmpty)
        _ = try time("bringing back 20,000") { try r.worker.bringBack(#require(try r.points.first), r.state) }
        #expect(try r.state.entries.count == 20_000)
        try r.write("long.txt", (0..<150_000).map { "line \($0)\n" }.joined()); try r.git("add", "long.txt"); try r.write("long.txt", (0..<150_000).map { $0 % 100 == 0 ? "changed \($0)\n" : "line \($0)\n" }.joined())
        let p = try time("difference, 150,000 lines") { try repo.patch(.unstaged("long.txt")) }
        _ = time("rows of it") { Rows.make(p, isInOne: false) }
    }
}
