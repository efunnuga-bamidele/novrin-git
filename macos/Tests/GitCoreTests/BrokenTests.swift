import Foundation
import Testing
@testable import GitCore

/// Git is ended by force in the middle of an action, at many moments. Afterwards the way back leads to exactly the state before.
@Suite struct BrokenTests {
    /// A git that is killed after so many files, by a filter that counts.
    @Test(arguments: ["merge", "switch", "rebase", "pick", "forward"], [1, 7, 30, 59]) func killed(_ what: String, _ at: Int) throws {
        let b = try Bench(), r = try b.make()
        // The filter runs for each file that git writes; the one with the number kills git and leaves everything as it is
        let count = b.base + "/count", go = b.base + "/armed"
        try Data("#!/bin/sh\nif [ -e '\(go)' ]; then echo x >> '\(count)'; if [ $(wc -l < '\(count)') -eq \(at) ]; then rm '\(go)'; kill -9 $PPID; sleep 0.1; fi; fi\nexec cat\n".utf8).write(to: URL(fileURLWithPath: b.base + "/filter.sh"))
        chmod(b.base + "/filter.sh", 0o755)
        try r.git("config", "filter.slow.smudge", Name("exec '\(b.base)/filter.sh'")); try r.git("config", "filter.slow.clean", "cat")
        var files = [".gitattributes": "*.t filter=slow\n", ".gitignore": "ignored\n"]
        for n in 0..<40 { files["d\(n % 5)/\(n).t"] = "old \(n)\n" }
        try r.commit("start", files)
        try r.git("switch", "-q", "-c", "side")
        var new: [String: String] = [:]
        for n in 0..<40 { new["d\(n % 5)/\(n).t"] = "side \(n)\n"; new["new\(n % 3)/\(n).t"] = "brought \(n)\n" }
        try r.commit("side", new)
        try r.git("switch", "-q", "main")
        if what == "merge" || what == "rebase" || what == "pick" { try r.commit("main", ["m.t": "m\n"]) }
        try r.write("mine", "untracked"); try r.write("ignored", "ignored")
        if what == "switch" || what == "forward" { try r.write("work.t", "x\n"); try r.git("add", "work.t"); try r.write("work.t", "unsaved\n"); try r.write(".gitignore", "ignored\n# unsaved\n") }
        let was = try r.print, side = try r.branch("side"), w = try r.worker, s = try r.state
        try Data().write(to: URL(fileURLWithPath: go))
        var failed = false
        do {
            switch what {
            case "merge": _ = try w.merge(side, s)
            case "switch": _ = try w.go(.branch(side), s)
            case "rebase": _ = try w.rebase(onto: side, s)
            case "pick": _ = try w.takeOver(r.repo.detail(side.commit).commit, s)
            default: try r.git("branch", "-q", "--set-upstream-to=side"); _ = try w.takeIn(.merge, r.state)
            }
        } catch { failed = true }
        try #require(failed, "\(what) was to be killed")
        // The lock of a git that was ended from outside stays, and is not taken away unasked
        if r.has(".git/index.lock") { trouble(.locked) { _ = try r.worker.bringBack(#require(try r.points.first), r.state) }; try r.remove(".git/index.lock") }
        if what == "forward" { try r.git("branch", "-q", "--unset-upstream") }
        if let p = try r.points.first(where: \.isBroken) { _ = try r.worker.bringBack(p, r.state) } else if let o = try r.state.operation { _ = o; _ = try r.worker.breakOff(r.state) }
        #expect(try r.print == was, "\(what) \(at)")
        #expect(try r.isWhole)
    }
    @Test func aPointThatCannotBeKeptStopsEverything() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["a": "1\n"]); try r.write("a", "2\n"); try r.write(".git/novrin-way-back", "in the way")
        let was = try r.print
        trouble { _ = try r.worker.throwAway(r.state.entries) }
        try r.git("branch", "x")
        trouble { _ = try r.worker.delete(r.branch("x")) }
        #expect(try r.git("branch").contains("x"))
        try r.git("branch", "-D", "x")
        #expect(try r.print == was)
    }
    @Test func locks() throws {
        let b = try Bench(), r = try b.make()
        try r.commit("one", ["a": "1\n"]); try r.write("a", "2\n"); try r.write(".git/index.lock", "")
        #expect(try r.state.lock != nil)
        trouble(.locked) { try r.worker.putIn([r.entry("a")]) }
        trouble(.locked) { try r.worker.unlock(#require(try r.state.lock)) }
        try FileManager.default.setAttributes([.modificationDate: Date.now - 100], ofItemAtPath: r.path + "/.git/index.lock")
        trouble(.locked) { try r.worker.unlock(.now) }
        try r.worker.unlock(#require(try r.state.lock))
        try r.worker.putIn([r.entry("a")])
    }
}
