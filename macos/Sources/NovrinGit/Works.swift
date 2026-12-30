import AppKit
import GitCore
import Observation
import SwiftUI

/// The difference of one file, laid out in rows.
@MainActor @Observable final class DiffModel {
    private(set) var source: Source?
    private(set) var patch: Patch?
    private(set) var rows: [Row] = []
    private(set) var trouble: Trouble?
    private(set) var isLoading = false
    private(set) var version = 0
    private(set) var blocks: [Range<Int>] = []
    var chosen: Set<Int> = []
    var isInOne = true { didSet { if isInOne != oldValue { chosen = []; lay() } } }
    private var open: Set<Int> = []
    private var turn = 0
    @ObservationIgnored private var cache: [Int: (NSAttributedString?, NSAttributedString?)] = [:]
    @ObservationIgnored private var isLight = false

    /// The same file again keeps its old rows until the new ones are there; every action compares them with the disk anyway.
    func show(_ s: Source?, _ repo: Repo?) {
        turn += 1
        let t = turn
        if s != source { (source, patch, rows, trouble, open, chosen, blocks) = (s, nil, [], nil, [], [], []); version += 1 }
        guard let s, let repo else { isLoading = false; return }
        isLoading = true
        Task {
            do { let p = try await apart { try repo.patch(s) }; if t == turn { isLoading = false; trouble = nil; if p != patch { patch = p; chosen = []; lay() } } } catch { if t == turn { (isLoading, trouble, patch, rows) = (false, GitModel.trouble(error), nil, []); version += 1 } }
        }
    }
    private func lay() {
        guard let p = patch else { return }
        blocks = p.blocks
        rows = Rows.make(p, isInOne: isInOne, open: open)
        cache = [:]
        version += 1
    }
    func unfold(_ row: Int) { guard rows.indices.contains(row), case .fold(let r) = rows[row].kind else { return }; open.insert(r.lowerBound); chosen = []; lay() }
    /// The places of these rows in the difference that can be put in or taken out.
    func lines(_ r: Set<Int>) -> Set<Int> { guard let p = patch else { return [] }; return Set(r.filter { rows.indices.contains($0) }.flatMap { [rows[$0].old, rows[$0].new].compactMap(\.self) }.filter { p.lines[$0].kind != .same }) }
    var counts: (gone: Int, new: Int) { guard let p = patch else { return (0, 0) }; return blocks.reduce(into: (0, 0)) { o, b in for n in b { if p.lines[n].kind == .gone { o.0 += 1 } else { o.1 += 1 } } } }
    /// The words that are different in a line, compared with the line that stands in its place on the other side.
    private func partner(_ n: Int) -> Int? {
        guard let p = patch, let b = blocks.first(where: { $0.contains(n) }) else { return nil }
        let k = p.lines[n].kind, mine = b.filter { p.lines[$0].kind == k }, other = b.filter { p.lines[$0].kind != k }, at = mine.firstIndex(of: n)!
        return at < other.count ? other[at] : nil
    }
    func texts(_ r: Int, _ tint: Tint) -> (old: NSAttributedString?, new: NSAttributedString?) {
        if tint.isLight != isLight { isLight = tint.isLight; cache = [:] }
        if let c = cache[r] { return c }
        guard let p = patch else { return (nil, nil) }
        if cache.count > 600 { cache = [:] }
        func make(_ n: Int?) -> NSAttributedString? {
            guard let n else { return nil }
            let l = p.lines[n], s = p.text(l), a = NSMutableAttributedString(string: s, attributes: [.font: Pen.mono, .foregroundColor: tint.ink])
            var isEnd = false
            if l.kind != .same, let o = partner(n) {
                let t = p.text(p.lines[o]), m = l.kind == .gone ? Words.marks(s, t).old : Words.marks(t, s).new
                for x in m where x.upperBound <= a.length { a.addAttribute(.backgroundColor, value: l.kind == .gone ? tint.leftStrong : tint.rightStrong, range: NSRange(location: x.lowerBound, length: x.count)) }
                isEnd = p.endsWithReturn(l) != p.endsWithReturn(p.lines[o])
            }
            var end = ""
            if isEnd { end = p.endsWithReturn(l) ? "  ⏎ Windows line end" : "  ⏎ Mac line end" }
            if !l.hasEnd { end += "  no line end" }
            if !end.isEmpty { a.append(NSAttributedString(string: end, attributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: tint.soft])) }
            return a
        }
        let c = (make(rows[r].old), rows[r].old == rows[r].new ? nil : make(rows[r].new))
        cache[r] = c
        return c
    }
}

/// The files with unsaved work, and which of them are looked at.
@MainActor @Observable final class ChangesModel {
    enum Group: Int, Hashable { case clash, staged, unstaged }
    struct Key: Hashable { let group: Group, path: Name }
    enum Line { case head(Group, Int), file(Group, Entry) }
    weak var model: GitModel?
    private(set) var lines: [Line] = []
    private(set) var version = 0
    var chosen: Set<Int> = [] { didSet { if chosen != oldValue, !isSetting { keys = Set(chosen.compactMap(key)); look() } } }
    private var keys: Set<Key> = []
    private var isSetting = false
    let diff = DiffModel()
    private(set) var conflict: ConflictWork?
    private(set) var conflictTrouble: Trouble?
    /// Answers that were given and not written yet, by repository and file.
    private(set) var works: [String: ConflictWork] = [:]

    func clear() { (keys, conflict, conflictTrouble) = ([], nil, nil); lines = []; isSetting = true; chosen = []; isSetting = false; diff.show(nil, nil); version += 1 }
    private func key(_ n: Int) -> Key? { if lines.indices.contains(n), case .file(let g, let e) = lines[n] { Key(group: g, path: e.path) } else { nil } }
    /// After each reading: the same files stay chosen. One that has gone to the other list is followed there.
    func update() {
        guard let s = model?.seen?.state else { return clear() }
        let was = keys, first = chosen.min()
        lines = []
        for (g, e) in [(Group.clash, s.clashes), (.staged, s.staged), (.unstaged, s.unstaged)] where !e.isEmpty { lines.append(.head(g, e.count)); lines += e.map { .file(g, $0) } }
        var now = Set(lines.indices.filter { key($0).map(was.contains) ?? false })
        if now.isEmpty, !was.isEmpty { let p = Set(was.map(\.path)); now = Set(lines.indices.filter { key($0).map { p.contains($0.path) } ?? false }) }
        if now.isEmpty, !lines.isEmpty { var n = min(first ?? 1, lines.count - 1); while n < lines.count, key(n) == nil { n += 1 }; if key(n) == nil { n = 1 }; now = [n] }
        isSetting = true
        chosen = now
        isSetting = false
        keys = Set(now.compactMap(key))
        version += 1
        look()
    }
    var entries: [(Group, Entry)] { chosen.sorted().compactMap { if lines.indices.contains($0), case .file(let g, let e) = lines[$0] { (g, e) } else { nil } } }
    var single: (group: Group, entry: Entry)? { let e = entries; return e.count == 1 ? (e[0].0, e[0].1) : nil }
    func choose(_ p: Name) { if let n = lines.firstIndex(where: { if case .file(_, let e) = $0 { e.path == p } else { false } }) { chosen = [n] } }
    private func look() {
        guard let m = model, let r = m.seen?.repo, let (g, e) = single.map({ ($0.group, $0.entry) }) else { diff.show(nil, nil); conflict = nil; conflictTrouble = nil; return }
        diff.isInOne = m.memory.isInOne
        guard g == .clash else { conflict = nil; conflictTrouble = nil; diff.show(g == .staged ? .staged(e.path, from: e.from) : e.unstaged == .new ? .new(e.path) : .unstaged(e.path), r); return }
        diff.show(nil, nil)
        let k = r.folder + "\0" + e.path.bytes.map(String.init).joined(separator: ","), p = e.path
        if conflict?.conflict.path != p { conflict = works[k]; conflictTrouble = nil }
        Task {
            do {
                let c = try await apart { try r.conflict(e) }
                guard single?.group == .clash, single?.entry.path == p else { return }
                conflictTrouble = nil
                if let w = works[k] { w.take(c); conflict = w } else { let w = ConflictWork(c); works[k] = w; conflict = w }
            } catch { if single?.entry.path == p { conflict = nil; conflictTrouble = GitModel.trouble(error) } }
        }
    }
    var hasOpenAnswers: Bool { works.values.contains(where: \.isOpen) }
    func over(_ p: Name) { for (k, w) in works where w.conflict.path == p { works[k] = nil }; if conflict?.conflict.path == p { conflict = nil } }

    // MARK: Clicks

    /// Puts files in or takes them out, whichever is possible for these.
    func toggle(_ n: Set<Int>) {
        let e = n.sorted().compactMap { lines.indices.contains($0) ? lines[$0] : nil }.compactMap { l -> (Group, Entry)? in if case .file(let g, let e) = l { (g, e) } else { nil } }
        let new = e.filter { $0.0 == .unstaged }.map(\.1), out = e.filter { $0.0 == .staged }.map(\.1)
        if !new.isEmpty { model?.act("Putting files in") { w, _ in try w.putIn(new); return nil } } else if !out.isEmpty { model?.act("Taking files out") { w, _ in try w.takeOut(out); return nil } } else { NSSound.beep() }
    }
    func toggleAll(_ g: Group) { toggle(Set(lines.indices.filter { key($0)?.group == g })) }
    func lines(_ l: Set<Int>) {
        guard let p = diff.patch, let s = diff.source, let e = single?.entry, !l.isEmpty else { return NSSound.beep() }
        model?.act("Choosing lines") { w, _ in try w.lines(s, p, l, of: e); return nil }
    }
    func askThrowAway() {
        let e = entries.filter { $0.0 == .unstaged }.map(\.1)
        guard !e.isEmpty else { return NSSound.beep() }
        let new = e.allSatisfy { $0.unstaged == .new }, one = e.count == 1
        model?.sheet = .ask(Ask(title: one ? "Throw away your changes in “\(e[0].path.last.text)”?" : "Throw away your changes in \(e.count.formatted()) files?", text: new ? (one ? "This file is new: no commit has it. It is taken out of the folder." : "These files are new: no commit has them. They are taken out of the folder.") : "The files go back to what the next commit or the last commit holds." + (e.contains { $0.unstaged == .new } ? " New files are taken out of the folder." : ""), warning: "“Way Back” keeps a copy, so you can bring them back.", command: new ? "git clean" : "git restore", names: e.prefix(100).map(\.path.text), buttons: [.init("Throw Away", .red) { [weak model] in model?.act("Throwing away") { w, _ in try w.throwAway(e) } }]))
    }
    func askThrowAway(_ l: Set<Int>) {
        guard let p = diff.patch, let e = single?.entry, !l.isEmpty else { return NSSound.beep() }
        model?.sheet = .ask(Ask(title: l.count == 1 ? "Throw away this changed line?" : "Throw away these \(l.count) changed lines?", text: "“\(e.path.text)” is written anew without them. The rest of your changes stays.", warning: "“Way Back” keeps the file as it is now.", command: "git restore -p", buttons: [.init("Throw Away", .red) { [weak model] in model?.act("Throwing away") { w, _ in try w.throwAway(p, l, of: e) } }]))
    }
    func commit() {
        guard let m = model, let p = m.path, let s = m.seen?.state, m.sheet == nil else { return }
        let text = m.drafts[p] ?? "", amend = m.amends
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return m.say(Trouble("Write a few words about the commit first.")) }
        guard amend || !s.staged.isEmpty || s.operation != nil else { return m.say(Trouble("Nothing is chosen yet. Tick the files that belong into this commit.")) }
        if amend, m.amending != s.head {
            m.amends = false
            return m.say(Trouble("There is a newer last commit than the one you wanted to correct. Nothing was done; look at it and tick “Correct the last commit” again."))
        }
        let go: @MainActor () -> Void = { m.act(amend ? "Correcting the last commit" : "Committing", on: s, { w, s in try w.commit(text, s, amend: amend) }) { _ in if amend { m.amends = false } else { m.drafts[p] = "" } } }
        guard amend, let h = s.head else { return go() }
        // Asked anew at the click: it can have been sent since the box was ticked
        m.look("Looking whether it was sent", { r, _ in try r.isOnServer(h) }) { isSent in if isSent { self.askAmendSent(m, go) } else { go() } }
    }
    private func askAmendSent(_ m: GitModel, _ go: @escaping @MainActor () -> Void) {
        m.sheet = .ask(Ask(title: "This commit was already sent", text: "A server already has the last commit, so others may have it too. Correcting it makes a second version of it. You would then have to replace the one on the server, and others get into trouble with theirs.", warning: "A new commit with the correction is the better way in most cases.", command: "git commit --amend", buttons: [.init("Correct It Anyway", .red, go)]))
    }
}

/// One file in conflict, and the answers given so far.
@MainActor @Observable final class ConflictWork {
    private(set) var conflict: Conflict
    private(set) var answers: [Conflict.Choice?]
    private(set) var newer: Conflict?
    init(_ c: Conflict) { conflict = c; answers = Array(repeating: nil, count: c.blocks) }
    var isOpen: Bool { answers.contains { $0 != nil } }
    var isComplete: Bool { !answers.contains { $0 == nil } && !answers.isEmpty }
    var result: Data? { conflict.result(answers) }
    func answer(_ n: Int, _ c: Conflict.Choice?) { if answers.indices.contains(n) { answers[n] = c } }
    /// The file was read again. Answers are not thrown away without a click.
    func take(_ c: Conflict) { if c == conflict { newer = nil } else if isOpen { newer = c } else { start(c) } }
    func start(_ c: Conflict? = nil) { conflict = c ?? newer ?? conflict; answers = Array(repeating: nil, count: conflict.blocks); newer = nil }
}

/// The history, a commit in it, or two of them side by side.
@MainActor @Observable final class HistoryModel {
    weak var model: GitModel?
    var search = Search() { didSet { if search != oldValue { searchChanged() } } }
    private(set) var commits: [Commit] = []
    private(set) var graph: [Graph.Row] = []
    private(set) var version = 0
    private(set) var isLoading = false
    private(set) var trouble: Trouble?
    private(set) var jump = (count: 0, row: 0)
    var chosen: Set<Int> = [] { didSet { if chosen != oldValue, !isSetting { ids = chosen.sorted().prefix(2).compactMap { commits.indices.contains($0) ? commits[$0].id : nil }; pair = nil; look() } } }
    private var ids: [String] = []
    private var isSetting = false
    private var stop: Stop?
    private var turn = 0
    private var lookTurn = 0
    private var signature = ""
    private var delay: Task<Void, Never>?
    private(set) var detail: Detail?
    private(set) var files: [Changed] = []
    private(set) var detailTrouble: Trouble?
    private(set) var listVersion = 0
    /// What is compared, older first. `new` nil: the files as they are now.
    struct Pair: Equatable { var old: String, new: String?, words: String }
    private(set) var pair: Pair?
    var file: Set<Int> = [] { didSet { if file != oldValue { lookFile() } } }
    let diff = DiffModel()
    /// Who wrote which line, in place of the list.
    private(set) var written: (path: Name, all: Repo.Blame)?
    private(set) var labels: [String: [Branch]] = [:]

    func clear() {
        stop?.now(); turn += 1; lookTurn += 1; delay?.cancel()
        (commits, graph, signature, ids, detail, files, pair, trouble, detailTrouble, written, isLoading, labels) = ([], [], "", [], nil, [], nil, nil, nil, nil, false, [:])
        isSetting = true; chosen = []; file = []; search = Search(); isSetting = false
        diff.show(nil, nil)
        version += 1; listVersion += 1
    }
    /// After each reading. The list is only read anew when a branch or a tag has moved.
    func update() {
        guard let s = model?.seen else { return clear() }
        let now = ([s.state.head ?? ""] + (s.refs.here + s.refs.servers + s.refs.tags).map { $0.ref.text + $0.commit }).joined(separator: " ")
        labels = s.refs.labels
        if now != signature { signature = now; load() } else { version += 1; if pair != nil, pair?.new == nil { look() } }
    }
    private func searchChanged() {
        guard !isSetting else { return }
        delay?.cancel()
        delay = Task { try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { load() } }
    }
    private func load() {
        stop?.now()
        guard let r = model?.seen?.repo else { return }
        turn += 1
        let t = turn, s = Stop(), q = search
        (stop, isLoading, trouble) = (s, true, nil)
        /// Lines between commits only make sense when none is left out.
        final class Lanes: @unchecked Sendable { var graph = Graph(), isFirst = true }
        let lanes = Lanes(), draws = !q.isFiltering
        Task {
            var bad: Trouble?
            do {
                try await apart {
                    try r.history(q, stop: s) { c in
                        let g = draws ? c.map { lanes.graph.next($0) } : [], isFirst = lanes.isFirst
                        lanes.isFirst = false
                        DispatchQueue.main.async { MainActor.assumeIsolated { if t == self.turn { self.add(c, g, isFirst) } } }
                        return !s.isSet
                    }
                }
            } catch { bad = GitModel.trouble(error) }
            // After the pieces that are still on their way
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard t == self.turn else { return }
                self.isLoading = false
                if let bad, bad.kind != .stopped { self.trouble = bad; self.set([], []) } else if lanes.isFirst { self.set([], []) }
                self.found()
            } }
        }
    }
    private func set(_ c: [Commit], _ g: [Graph.Row]) { (commits, graph) = (c, g); version += 1; isSetting = true; chosen = []; isSetting = false }
    private func add(_ c: [Commit], _ g: [Graph.Row], _ isFirst: Bool) { if isFirst { set(c, g); found() } else { commits += c; graph += g } }
    /// The same commits stay chosen, wherever they are now.
    private func found() {
        let n = Set(ids.compactMap { i in commits.firstIndex { $0.id == i } })
        isSetting = true
        if !n.isEmpty { chosen = n } else if pair == nil, !commits.isEmpty { if ids.isEmpty || !isLoading { chosen = [0]; ids = [commits[0].id] } }
        isSetting = false
        look()
    }
    func go(to id: String) {
        section()
        written = nil
        if search != Search() { isSetting = true; search = Search(); isSetting = false; ids = [id]; pair = nil; load(); return }
        (ids, pair) = ([id], nil)
        found()
        if let n = chosen.first { jump = (jump.count + 1, n) }
    }
    private func section() { model?.section = .history }

    private func look() {
        lookTurn += 1
        let t = lookTurn
        guard let r = model?.seen?.repo else { return }
        if pair == nil, chosen.count >= 2 {
            let c = chosen.sorted().prefix(2).map { commits[$0] }
            pair = Pair(old: c[1].id, new: c[0].id, words: "From “\(c[1].title)” to “\(c[0].title)”")
        }
        if let p = pair {
            detail = nil
            Task { do { let f = try await apart { try r.changed(p.old, p.new) }; if t == lookTurn { take(f) } } catch { if t == lookTurn { failed(error) } } }
        } else if let n = chosen.first, commits.indices.contains(n) {
            let id = commits[n].id
            if detail?.commit.id == id { return }
            detail = nil
            Task { do { let d = try await apart { try r.detail(id) }; if t == lookTurn { detail = d; take(d.files) } } catch { if t == lookTurn { failed(error) } } }
        } else { detail = nil; take([]) }
    }
    private func failed(_ e: any Error) { detail = nil; take([]); detailTrouble = GitModel.trouble(e) }
    private func take(_ f: [Changed]) {
        let was = file.first.flatMap { files.indices.contains($0) ? files[$0].path : nil } ?? search.only
        (files, detailTrouble) = (f, nil)
        listVersion += 1
        let n = f.firstIndex { $0.path == was } ?? 0
        if file == (f.isEmpty ? [] : [n]) { lookFile() } else { file = f.isEmpty ? [] : [n] }
    }
    private func lookFile() {
        diff.isInOne = model?.memory.isInOne ?? true
        guard let r = model?.seen?.repo, let n = file.first, files.indices.contains(n) else { return diff.show(nil, nil) }
        let f = files[n]
        if let p = pair { diff.show(.between(p.old, p.new, f.path, from: f.from), r) } else if let d = detail { diff.show(.between(d.commit.parents.first ?? r.emptyTree, d.commit.id, f.path, from: f.from), r) }
    }
    var commit: Commit? { pair == nil ? chosen.first.flatMap { commits.indices.contains($0) ? commits[$0] : nil } : nil }
    func compareWithNow(_ id: String, _ name: String) { section(); written = nil; pair = Pair(old: id, new: nil, words: "From “\(name)” to your files as they are now"); look() }
    func compare(_ a: String, _ an: String, _ b: String, _ bn: String) { section(); written = nil; pair = Pair(old: a, new: b, words: "From “\(an)” to “\(bn)”"); look() }
    func endPair() { pair = nil; if chosen.count > 1, let n = chosen.min() { chosen = [n] } else { look() } }
    func only(_ p: Name) { section(); (written, pair) = (nil, nil); var s = Search(); s.only = p; ids = []; search = s }
    func whoWrote(_ p: Name, at c: String?) {
        model?.look("Looking who wrote it", { r, _ in try r.blame(p, at: c) }) { [weak self] b in guard let self else { return }; section(); (written, pair) = ((p, b), nil); listVersion += 1; look() }
    }
    func endWritten() { written = nil }
    func show(_ id: String) { if let n = commits.firstIndex(where: { $0.id == id }) { chosen = [n] } }
}
