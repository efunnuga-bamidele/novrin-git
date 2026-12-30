#if DEBUG
import AppKit
import GitCore
import NovrinKit

/// `NOVRIN_DEMO=1`, a picture or the self-test: invented repositories in a folder of their own, with a home folder of their own. Nothing of the user's is read.
@MainActor enum Demo {
    private static let e = ProcessInfo.processInfo.environment
    static let base: String? = {
        if let own = SelfTest.folder { return own }
        guard e["NOVRIN_DEMO"] != nil || e["NOVRIN_SNAPSHOT"] != nil else { return nil }
        return Repo.real(FileManager.default.temporaryDirectory.path)! + "/novrin-git-demo-\(getpid())"
    }()
    static let folder: AppFolder? = base.map { AppFolder(url: URL(fileURLWithPath: $0 + "/data", isDirectory: true)) }
    static var root: String { base! + "/Projects" }
    static var env: [String: String] { home(base! + "/home") }
    /// The surroundings of a git that sees nothing of the user's settings, keys or key agent.
    static func home(_ h: String) -> [String: String] {
        try? FileManager.default.createDirectory(atPath: h, withIntermediateDirectories: true)
        let c = h + "/.gitconfig"
        if !FileManager.default.fileExists(atPath: c) { try? Data("[user]\n\tname = Ada Berg\n\temail = ada@example.invalid\n[init]\n\tdefaultBranch = main\n[commit]\n\tgpgSign = false\n".utf8).write(to: URL(fileURLWithPath: c)) }
        var x = Git.outside(["HOME": h, "PATH": "/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory()])
        x["GIT_CONFIG_NOSYSTEM"] = "1"
        return x
    }
    /// Only ever the folder made above.
    static func cleanUp() { if SelfTest.folder == nil, let b = base, (b as NSString).lastPathComponent.hasPrefix("novrin-git-demo-") { try? FileManager.default.removeItem(atPath: b) } }

    @discardableResult static func git(_ a: String..., in f: String, input: String? = nil, fails: Bool = false) -> String { git(list: a, in: f, input: input, fails: fails) }
    @discardableResult static func git(list a: [String], in f: String, input: String? = nil, fails: Bool = false) -> String {
        precondition(f.hasPrefix(base! + "/"), "only inside the demo folder")
        let p = Process(), out = Pipe(), i = Pipe()
        p.executableURL = URL(fileURLWithPath: Git.places.first { FileManager.default.isExecutableFile(atPath: $0) }!)
        p.arguments = a
        p.currentDirectoryURL = URL(fileURLWithPath: f)
        p.environment = env.merging(["GIT_CEILING_DIRECTORIES": base!, "GIT_EDITOR": ":", "GIT_OPTIONAL_LOCKS": "0"]) { $1 }
        (p.standardOutput, p.standardError, p.standardInput) = (out, out, i)
        try! p.run()
        if let input { i.fileHandleForWriting.write(Data(input.utf8)) }
        try? i.fileHandleForWriting.close()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(decoding: d, as: UTF8.self)
        if p.terminationStatus != 0, !fails { print("demo: git \(a) said \(s)") }
        return s.trimmingCharacters(in: .newlines)
    }
    static func write(_ p: String, _ s: String) { write(p, Data(s.utf8)) }
    static func write(_ p: String, _ d: Data) {
        let f = root + "/" + p
        try! FileManager.default.createDirectory(atPath: (f as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! d.write(to: URL(fileURLWithPath: f))
    }
    static func read(_ p: String) -> String? { FileManager.default.contents(atPath: root + "/" + p).map { String(decoding: $0, as: UTF8.self) } }

    static let guide = "# The Harbour Garden\n\nA small guide for everybody who helps.\n\n## Opening hours\n\nThe garden is open from nine to six.\nOn Mondays it stays closed.\n\n## Watering\n\nThe roses need water every evening.\nThe herbs need water every second day.\nPlease use the rain water first.\n\n## Tools\n\nAll tools are in the green shed.\nThe key hangs behind the door.\nClean the tools before you put them back.\n\n## Visitors\n\nShow them the old apple tree.\nTell them about the bees, and keep some distance.\nChildren may pick two strawberries each.\n\nThank you for your help!\n"
    static let style = "body {\n    margin: 2em auto;\n    max-width: 40em;\n    color: #222;\n}\nh1 { font-size: 2em; }\nh2 { font-size: 1.4em; }\na { color: #06c; }\n"

    /// A history with branches that come and go, as git's own import text.
    private static func history() -> String {
        let people = ["Ada Berg", "Ben Holt", "Cem Aras", "Dora Lind"]
        var out = "", mark = 0, at = 1_772_000_000, tips: [String: Int] = [:]
        func commit(_ branch: String, _ who: Int, _ title: String, _ files: [(String, String)], from: String? = nil, merge: String? = nil) {
            mark += 1; at += 37_000 + mark * 911 % 50_000
            let p = people[who], m = "\(p.split(separator: " ")[0].lowercased())@example.invalid"
            out += "commit refs/heads/\(branch)\nmark :\(mark)\nauthor \(p) <\(m)> \(at) +0200\ncommitter \(p) <\(m)> \(at) +0200\ndata \(title.utf8.count)\n\(title)\n"
            if tips[branch] == nil, let from { out += "from :\(tips[from]!)\n" }
            if let merge { out += "merge :\(tips[merge]!)\n" }
            for (n, t) in files { out += "M 100644 inline \(n)\ndata \(t.utf8.count)\n\(t)\n" }
            out += "\n"
            tips[branch] = mark
        }
        func tag(_ n: String, _ b: String) { out += "reset refs/tags/\(n)\nfrom :\(tips[b]!)\n\n" }
        let short = guide.components(separatedBy: "## Tools")[0]
        commit("main", 0, "Start the guide", [("Guide.md", short), ("LICENSE", "Free for everybody.\n")])
        commit("main", 0, "Say where the tools are", [("Guide.md", guide.components(separatedBy: "## Visitors")[0])])
        commit("main", 1, "Add a style for the web page", [("site/style.css", style)])
        commit("site", 1, "Try a first web page", [("site/index.html", "<h1>The Harbour Garden</h1>\n")], from: "main")
        commit("main", 2, "Write something about visitors", [("Guide.md", guide)])
        commit("site", 1, "Put the opening hours on the page", [("site/index.html", "<h1>The Harbour Garden</h1>\n<p>Open from nine to six.</p>\n")])
        commit("plants", 3, "Begin a list of plants", [("Plants.csv", "Plant,Water\nRoses,every evening\nHerbs,every second day\n")], from: "main")
        commit("site", 0, "Link the guide", [("site/index.html", "<h1>The Harbour Garden</h1>\n<p>Open from nine to six.</p>\n<a href=\"../Guide.md\">Guide</a>\n")])
        commit("plants", 3, "Add the apple trees", [("Plants.csv", "Plant,Water\nRoses,every evening\nHerbs,every second day\nApple trees,once a week\n")])
        commit("main", 1, "Bring in the web page", [("site/index.html", "<h1>The Harbour Garden</h1>\n<p>Open from nine to six.</p>\n<a href=\"../Guide.md\">Guide</a>\n")], merge: "site")
        tag("v1.0", "main")
        commit("bees", 2, "Notes about the bees", [("Bees.md", "Two hives stand beside the pond.\n")], from: "main")
        commit("main", 0, "Take in the list of plants\n\nDora looked after all of them for a year and wrote down\nhow often each one needs water.", [("Plants.csv", "Plant,Water\nRoses,every evening\nHerbs,every second day\nApple trees,once a week\n")], merge: "plants")
        for (n, t) in ["Shorter lines on small screens", "A better colour for links", "Larger headings", "Less space at the top"].enumerated() { commit("main", (n + 1) % 4, t, [("site/style.css", style.replacingOccurrences(of: "40em", with: "\(38 - n)em"))]) }
        commit("bees", 2, "When the honey is ready", [("Bees.md", "Two hives stand beside the pond.\nThe honey is ready in July.\n")])
        commit("main", 3, "Ask the children to pick only two strawberries", [("Children.md", "Two strawberries each, please.\n")])
        commit("opening-hours", 1, "Open longer in summer", [("Guide.md", guide.replacingOccurrences(of: "nine to six", with: "nine to eight"))], from: "main")
        tag("v1.1", "main")
        commit("main", 0, "Add the summer party", [("Party.md", "12 July, in the garden.\nEverybody brings something to eat.\n")])
        return out
    }
    static func make() {
        for n in ["Garden", "Recipes", "Letters", "Empty"] { try! FileManager.default.createDirectory(atPath: root + "/" + n, withIntermediateDirectories: true); git("init", "-q", in: root + "/" + n) }
        let g = root + "/Garden"
        git("fast-import", "--quiet", in: g, input: history())
        git("reset", "-q", "--hard", "main", in: g)
        git("branch", "-D", "site", "plants", in: g)
        // A “server” in a folder: a little behind on one side, a little ahead on the other
        try! FileManager.default.createDirectory(atPath: base! + "/server", withIntermediateDirectories: true)
        git("clone", "-q", "--bare", g, base! + "/server/garden.git", in: g)
        git("remote", "add", "origin", base! + "/server/garden.git", in: g)
        git("fetch", "-q", "origin", in: g)
        git("branch", "-q", "-u", "origin/main", "main", in: g)
        git("branch", "-q", "-u", "origin/bees", "bees", in: g)
        write("Garden/Party.md", "12 July, in the garden, from four in the afternoon.\nEverybody brings something to eat.\n"); git("commit", "-qam", "Say when the party starts", in: g)
        write("Garden/Ideas.md", "A bench under the apple tree?\n"); git("stash", "push", "-q", "-u", "-m", "Half a page of ideas", in: g)
        write("Garden/Guide.md", guide.replacingOccurrences(of: "nine to six", with: "nine to seven").replacingOccurrences(of: "The herbs need water every second day.\n", with: "").replacingOccurrences(of: "green shed.", with: "new green shed beside the pond.").replacingOccurrences(of: "Thank you for your help!", with: "Thank you for your help!\nThe summer party is on 12 July."))
        write("Garden/site/style.css", style.replacingOccurrences(of: "40em", with: "35em").replacingOccurrences(of: "#06c", with: "#0a5"))
        git("add", "site/style.css", in: g)
        write("Garden/Songs.md", "For the party:\n1. Down by the harbour\n2. The old apple tree\n")
        try! FileManager.default.removeItem(atPath: g + "/Children.md")

        let r = root + "/Recipes", soup = "Tomato soup\n\n1 kg tomatoes\n2 onions\nSalt\n\nCook for 20 minutes.\nServe it hot.\n"
        write("Recipes/Soup.txt", soup); write("Recipes/Cake.txt", "Apple cake\n\n4 apples\n200 g flour\n"); git("add", "-A", in: r); git("commit", "-qm", "Two recipes", in: r)
        git("switch", "-qc", "less-salt", in: r)
        write("Recipes/Soup.txt", soup.replacingOccurrences(of: "Salt", with: "Herbs, no salt").replacingOccurrences(of: "20 minutes", with: "25 minutes")); try! FileManager.default.removeItem(atPath: r + "/Cake.txt"); git("commit", "-qam", "Cook without salt", in: r)
        git("switch", "-q", "main", in: r)
        write("Recipes/Soup.txt", soup.replacingOccurrences(of: "Salt", with: "Salt and pepper").replacingOccurrences(of: "Serve it hot.", with: "Serve it hot, with bread.").replacingOccurrences(of: "20 minutes", with: "30 minutes")); write("Recipes/Cake.txt", "Apple cake\n\n5 apples\n200 g flour\n"); git("commit", "-qam", "More pepper, more apples", in: r)

        let l = root + "/Letters"
        write("Letters/To Ada.txt", "Dear Ada,\nthe roses are in bloom.\n"); git("add", "-A", in: l); git("commit", "-qm", "A letter", in: l)
        write("Letters/.git/hooks/pre-commit", "#!/bin/sh\ntouch \"$(dirname \"$0\")/ran\"\n"); chmod(l + "/.git/hooks/pre-commit", 0o755)
        write("Letters/To Ben.txt", "Dear Ben,\nthank you for the seeds.\n")
    }
    static func conflict() { git("merge", "less-salt", in: root + "/Recipes", fails: true) }
    static func fill(_ m: GitModel) {
        guard base != nil else { return }
        make()
        conflict()
        m.remember { $0.known = ["Garden", "Recipes", "Letters", "Empty"].map { .init(path: root + "/" + $0) } + [.init(path: base! + "/Old disk/Photos")]; $0.last = root + "/Garden" }
    }
}

/// `NOVRIN_SNAPSHOT=folder` writes pictures of the app's own window, one for each scene, and quits. `NOVRIN_SCENES=changes,history,...`, `NOVRIN_SIZE=1200x760`, `NOVRIN_LOOK=light|dark`.
@MainActor enum Snapshot {
    static func runIfAsked(_ app: AppDelegate) -> Bool {
        let e = ProcessInfo.processInfo.environment
        guard let path = e["NOVRIN_SNAPSHOT"] else { return false }
        Task {
            let m = app.model, w = app.window, look = e["NOVRIN_LOOK"] ?? "dark", r = Demo.root
            let size = (e["NOVRIN_SIZE"] ?? "1240x780").split(separator: "x").compactMap { Double($0) }, whole = NSSize(width: size[0], height: size[1])
            w.setFrameAutosaveName("")
            w.setContentSize(whole)
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            w.orderFrontRegardless()
            @MainActor func wait(_ s: Double = 8, _ check: @MainActor () -> Bool) async { let end = Date.now + s; while Date.now < end, !check() { try? await Task.sleep(for: .milliseconds(30)) } }
            @MainActor func open(_ n: String) async { let k = m.reads; m.open(r + "/" + n); await wait { m.reads > k && !m.isReading } }
            @MainActor func pick(_ n: String) async { m.changes.choose(Name(n)); await wait { !m.changes.diff.isLoading && (m.changes.diff.patch != nil || m.changes.conflict != nil) } }
            @MainActor func branch(_ n: String) -> Branch { m.seen!.refs.here.first { $0.name == Name(n) }! }
            Demo.fill(m)
            m.start()
            await wait { m.reads > 0 && m.cards.count == 5 }
            for scene in (e["NOVRIN_SCENES"] ?? "repositories,changes,side,lines,many,throw,history,merge,search,compare,file,written,branches,conflict,gone,typed,trust,form,ask,send,wayback,wayempty,settings,clone,empty,missing,running,message,nogit,intro,small,smallhistory").split(separator: ",").map(String.init) {
                m.sheet = nil
                m.remember { $0.isInOne = scene != "side" }
                w.setContentSize(whole)
                await wait(2) { w.attachedSheet == nil }
                switch scene {
                case "repositories": m.section = .repositories
                case "changes", "small", "side": await open("Garden"); await pick("Guide.md")
                case "lines": await open("Garden"); await pick("Guide.md"); m.changes.diff.chosen = Set(m.changes.diff.rows.indices.filter { m.changes.diff.rows[$0].block == 1 })
                case "many": m.changes.chosen = [3, 4]
                case "throw": await pick("Guide.md"); m.changes.askThrowAway()
                case "history", "smallhistory": await open("Garden"); m.section = .history; m.history.search = Search(); await wait { m.history.commits.count > 20 }; m.history.chosen = [4]
                case "merge": if let n = m.history.commits.firstIndex(where: { $0.title.hasPrefix("Take in the list") }) { m.history.chosen = [n] }
                case "search": m.history.search.text = "page"; await wait { m.history.commits.count < 9 }
                case "compare": m.history.search = Search(); await wait { m.history.commits.count > 20 }; m.history.chosen = [2, 9]
                case "file": m.history.only("Guide.md"); await wait { m.history.commits.count < 9 }
                case "written": m.history.whoWrote("Guide.md", at: "main"); await wait { m.history.written != nil }
                case "branches": m.section = .branches
                case "conflict": await open("Recipes"); await pick("Soup.txt"); await wait { m.changes.conflict != nil }; m.changes.conflict?.answer(0, .here)
                case "gone": await pick("Cake.txt")
                case "typed": await pick("Soup.txt"); await wait { m.changes.conflict != nil }; if let c = m.changes.conflict { m.sheet = .typed(c, block: 0) }
                case "trust": await open("Letters"); m.changes.toggleAll(.unstaged); await wait { m.sheet != nil }
                case "form": await open("Garden"); m.askNewBranch()
                case "ask": m.askDelete(branch("opening-hours")); await wait { m.sheet != nil }
                case "send": m.askSend(); await wait { m.sheet != nil }
                case "wayback": let k = m.reads; m.act("Deleting") { w, _ in try w.delete(w.repo.refs().here.first { $0.name == "opening-hours" }!) }; await wait { m.reads > k }; m.section = .wayBack
                case "wayempty": await open("Letters"); m.section = .wayBack
                case "settings": await open("Garden"); m.section = .settings
                case "clone": m.section = .repositories; m.sheet = .clone
                case "empty": await open("Empty")
                case "missing": m.open(Demo.base! + "/Old disk/Photos"); await wait { m.trouble != nil }
                case "running": await open("Garden"); m.act("Getting from “origin”") { w, _ in w.progress?("Receiving objects:  42% (420/1000)"); while w.stop?.isSet != true { usleep(20_000) }; return nil }; await wait { m.running?.isShown == true }
                case "message": m.say(Trouble("“Songs.md” is already there and would be overwritten. Move it away first.", details: "error: The following untracked working tree files would be overwritten"))
                case "nogit": m.dismissAll(); m.section = .repositories; m.findGit(["/nowhere/git"])
                case "intro": m.findGit(); m.remember { $0.known = [] }
                default: print("no scene \(scene)")
                }
                if scene == "small" || scene == "smallhistory" { w.setContentSize(w.contentMinSize) }
                try? await Task.sleep(for: .seconds(0.9))
                write(w.attachedSheet ?? w, to: "\(path)/\(scene)-\(look).png")
                if scene == "running" { m.stopRunning(); await wait { !m.isWorking } }
                if scene == "intro" { m.remember { $0.known = [.init(path: r + "/Garden")] } }
            }
            Demo.cleanUp()
            exit(0)
        }
        return true
    }
    static func write(_ window: NSWindow, to path: String) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
