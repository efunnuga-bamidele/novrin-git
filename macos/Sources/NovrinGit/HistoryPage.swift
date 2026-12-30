import AppKit
import GitCore
import NovrinUI
import SwiftUI

struct HistoryPage: View {
    @Bindable var model: GitModel
    @FocusState.Binding var isSearching: Bool
    var body: some View {
        RepoPage(model: model) {
            if model.state?.head == nil, model.history.commits.isEmpty, !model.history.isLoading { PageHead("No history yet", note: "It begins with the first commit.").frame(maxHeight: .infinity) } else {
                VStack(spacing: 10) {
                    SearchBar(model: model, history: model.history, isSearching: $isSearching)
                    if model.seen?.repo.isShallow == true { Hint(text: "Only a part of the history is on this Mac (shallow clone).", isBad: false).foregroundStyle(.white) }
                    GeometryReader { g in
                        VStack(spacing: 12) {
                            Group { if let w = model.history.written { WrittenList(model: model, path: w.path, all: w.all) } else { CommitTable(model: model, history: model.history) } }.modifier(PaneBack()).frame(height: g.size.height * 0.45)
                            DetailPane(model: model, history: model.history).modifier(PaneBack())
                        }
                    }
                }
            }
        }
    }
}
private struct SearchBar: View {
    let model: GitModel
    @Bindable var history: HistoryModel
    @FocusState.Binding var isSearching: Bool
    var body: some View {
        HStack(spacing: 8) {
            if let o = history.search.only {
                Text(verbatim: "History of “\(o.text)”").font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Button("Who Wrote Which Line") { history.whoWrote(o, at: nil) }.buttonStyle(.chip)
                Spacer(minLength: 0)
            } else {
                field("Words in the message", $history.search.text).focused($isSearching).frame(minWidth: 120)
                field("Person", $history.search.person).frame(maxWidth: 150)
                field("File or folder", $history.search.file).frame(maxWidth: 190)
                ChipMenu(title: span) {
                    Button("Any time") { (history.search.since, history.search.until) = (nil, nil) }
                    ForEach([(7, "The last 7 days"), (30, "The last 30 days"), (365, "The last year")], id: \.0) { d, t in Button(t) { (history.search.since, history.search.until) = (Calendar.current.startOfDay(for: .now.addingTimeInterval(-86_400 * Double(d))), nil) } }
                    Button("From … to …") { model.sheet = .form(dates) }
                }
                .accessibilityLabel("Time")
            }
            if history.isLoading { ProgressView().controlSize(.small).accessibilityLabel("Reading the history") }
            Text(verbatim: "\(history.commits.count.formatted())\(history.commits.count >= Limits.commits ? " or more" : "")").font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.8)).accessibilityLabel("\(history.commits.count) commits")
            if history.search.isFiltering { Button("Show All") { history.search = Search() }.buttonStyle(.chip) }
        }
    }
    private func field(_ n: String, _ b: Binding<String>) -> some View {
        TextField(n, text: b, prompt: Text(n).foregroundStyle(.white.opacity(0.65))).textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 10).frame(height: 30).background(.white.opacity(0.14), in: .rect(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.18))).accessibilityLabel(n)
    }
    private var span: String {
        let s = history.search
        func d(_ x: Date) -> String { x.formatted(date: .abbreviated, time: .omitted) }
        return switch (s.since, s.until) { case (nil, nil): "Any time"; case (let a?, nil): "Since \(d(a))"; case (nil, let b?): "Until \(d(b))"; case (let a?, let b?): "\(d(a)) – \(d(b))" }
    }
    private static let format: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false; return f }()
    private var dates: Form {
        let f = Self.format
        return Form(title: "Commits from a certain time", text: "Write a date as year-month-day. You can leave one of them empty.", lines: [.init(name: "From", text: history.search.since.map(f.string) ?? "", hint: "2026-01-31"), .init(name: "To", text: history.search.until.map(f.string) ?? "", hint: "2026-12-31")], button: "Show Them", check: { t in t.contains { !$0.isEmpty && f.date(from: $0) == nil } ? "This is not a date like 2026-01-31." : nil }) { t, _ in
            (history.search.since, history.search.until) = (f.date(from: t[0]), f.date(from: t[1]).flatMap { Calendar.current.date(byAdding: DateComponents(day: 1, second: -1), to: $0) })
        }
    }
}
@MainActor private func commitItems(_ m: GitModel, _ c: Commit) -> [NSMenuItem] {
    let bare = m.seen?.repo.isBare == true
    var out: [NSMenuItem] = []
    if !bare { out.append(ActionItem("New Branch Here…  (git switch -c)") { m.askNewBranch(at: c.id, c.title) }) }
    out.append(ActionItem("New Tag Here…  (git tag)") { m.askNewTag(at: c.id, c.title) })
    if !bare {
        out += [.separator(), ActionItem("Take Over This Commit…  (git cherry-pick)") { m.askTakeOver(c) }, ActionItem("Undo by a New Commit…  (git revert)") { m.askUndo(c) }, .separator(), ActionItem("Show the Files as They Were…  (git switch --detach)") { m.askGo(toCommit: c.id, c.title) }, ActionItem("Compare with My Files  (git diff)") { m.history.compareWithNow(c.id, c.title) }]
    }
    out += [.separator(), ActionItem("Copy the Number") { m.copy(c.id) }]
    return out
}
private struct CommitTable: View {
    let model: GitModel
    @Bindable var history: HistoryModel
    var body: some View {
        let h = history
        if let t = h.trouble { Empty2(symbol: "exclamationmark.triangle", title: t.text, note: t.details) } else if h.commits.isEmpty { if h.isLoading { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) } else { Empty2(symbol: "magnifyingglass", title: "No commit fits") } } else {
            ListView(name: "Commits", version: h.version, count: h.commits.count, focuses: true, jump: h.jump, chosen: $history.chosen, draw: draw, label: label, menu: { h.commit.map { commitItems(model, $0) } ?? [] })
                .padding(.vertical, 6)
        }
    }
    private func label(_ n: Int) -> String {
        guard history.commits.indices.contains(n) else { return "" }
        let c = history.commits[n], l = history.labels[c.id] ?? []
        return "\(c.title), \(c.person), \(when(c.date))" + (l.isEmpty ? "" : ", " + l.map { ($0.kind == .tag ? "tag " : "branch ") + $0.name.text }.joined(separator: ", ")) + (c.parents.count > 1 ? ", merge" : "")
    }
    private func draw(_ n: Int, _ b: NSRect, _ l: Look) {
        guard history.commits.indices.contains(n) else { return }
        let c = history.commits[n], t = l.tint, h = b.height
        Pen.ground(b, l)
        var x = 16.0
        if history.graph.indices.contains(n) { x = lanes(history.graph[n], c, h, t) }
        let narrow = b.width < 620, date = when(c.date), right = b.width - 14
        Pen.say(date, NSRect(x: right - 150, y: 0, width: 150, height: h), t.soft, Pen.small, right: true)
        if !narrow { Pen.say(c.person, NSRect(x: right - 290, y: 0, width: 130, height: h), t.soft, Pen.small) }
        let end = narrow ? right - 160 : right - 300, isHere = c.id == model.state?.head
        var names = history.labels[c.id] ?? []
        if isHere, let i = names.firstIndex(where: { $0.kind == .here && $0.name == model.state?.branch }) { names.insert(names.remove(at: i), at: 0) }
        if isHere, model.state?.branch == nil { x += Pen.chip("you are here", NSPoint(x: x, y: 0), h, t.lane(3), t.ink, most: 120, filled: true) + 5 }
        for (k, r) in names.prefix(6).enumerated() where end - x > 160 { x += Pen.chip((r.kind == .tag ? "⌑ " : "") + r.name.text, NSPoint(x: x, y: 0), h, r.kind == .tag ? t.lane(6) : r.kind == .server ? t.soft : t.lane(2), t.ink, most: 170, filled: k == 0 && isHere && r.kind == .here) + 5 }
        if names.count > 6 { x += Pen.say("+\(names.count - 6)", NSRect(x: x, y: 0, width: 40, height: h), t.soft, Pen.small) + 5 }
        Pen.say(c.title.isEmpty ? "(no words)" : c.title, NSRect(x: x, y: 0, width: end - x, height: h), t.ink, isHere ? Pen.bold : Pen.text)
    }
    /// The lines of the branches. Returns where the words begin.
    private func lanes(_ r: Graph.Row, _ c: Commit, _ h: Double, _ t: Tint) -> Double {
        let step = 13.0, most = 14, mid = h / 2
        func at(_ l: UInt16) -> Double { 18 + Double(min(Int(l), most)) * step }
        func line(_ a: NSPoint, _ b: NSPoint, _ l: UInt16) {
            let p = NSBezierPath()
            p.lineWidth = 2
            p.move(to: a)
            if a.x == b.x { p.line(to: b) } else { p.curve(to: b, controlPoint1: NSPoint(x: a.x, y: (a.y + b.y) / 2), controlPoint2: NSPoint(x: b.x, y: (a.y + b.y) / 2)) }
            t.lane(Int(l)).setStroke()
            p.stroke()
        }
        let x = at(r.lane)
        for l in r.pass { line(NSPoint(x: at(l), y: 0), NSPoint(x: at(l), y: h), l) }
        for l in r.up { line(NSPoint(x: at(l), y: 0), NSPoint(x: x, y: mid), l) }
        for l in r.down { line(NSPoint(x: x, y: mid), NSPoint(x: at(l), y: h), l) }
        let dot = NSBezierPath(ovalIn: NSRect(x: x - 4.5, y: mid - 4.5, width: 9, height: 9))
        t.lane(Int(r.lane)).setFill(); dot.fill()
        if c.parents.count > 1 { (t.isLight ? NSColor.white : NSColor(white: 0.12, alpha: 1)).setFill(); NSBezierPath(ovalIn: NSRect(x: x - 2, y: mid - 2, width: 4, height: 4)).fill() }
        let widest = max(Int(r.lane), Int((r.pass + r.up + r.down).max() ?? 0))
        return at(UInt16(min(widest, most))) + 14
    }
}
/// Who wrote which line.
private struct WrittenList: View {
    let model: GitModel, path: Name, all: Repo.Blame
    @SwiftUI.State private var chosen: Set<Int> = []
    @Environment(\.skin) private var skin
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text(verbatim: "Who wrote “\(path.text)”").font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle); Spacer(); Button("Back to the History") { model.history.endWritten() }.modifier(PaneButton()) }.padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            ListView(name: "Lines and who wrote them", version: model.history.listVersion, count: all.lines.count, rowHeight: 19, many: false, shifts: true, focuses: true, chosen: $chosen, draw: draw, label: { n in guard all.lines.indices.contains(n) else { return "" }; let c = all.commits[all.lines[n].commit]; return "\(n + 1): \(all.lines[n].line), \(c.person), \(c.title)" })
        }
        .onChange(of: chosen) { if let n = chosen.first, all.lines.indices.contains(n) { model.history.show(all.commits[all.lines[n].commit].id) } }
    }
    private func draw(_ n: Int, _ b: NSRect, _ l: Look) {
        guard all.lines.indices.contains(n) else { return }
        let w = all.lines[n], c = all.commits[w.commit], t = l.tint, h = b.height, starts = n == 0 || all.lines[n - 1].commit != w.commit
        if w.commit % 2 == 1 { t.quiet.setFill(); b.fill() }
        Pen.ground(b, l)
        if starts {
            t.line.setFill(); NSRect(x: 0, y: 0, width: b.width, height: 1).fill()
            let p = Pen.say(c.person, NSRect(x: 12, y: 0, width: 110, height: h), t.ink, .systemFont(ofSize: 11.5, weight: .semibold))
            Pen.say(c.title.isEmpty ? "" : c.date.formatted(date: .numeric, time: .omitted) + "  " + c.title, NSRect(x: 12 + p + 8, y: 0, width: 250 - p - 8, height: h), t.soft, Pen.small)
        }
        Pen.say(String(n + 1), NSRect(x: 268, y: 0, width: 40, height: h), t.soft, Pen.digits, right: true)
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        g.saveGState(); g.clip(to: NSRect(x: 318, y: 0, width: max(0, b.width - 318), height: h))
        NSAttributedString(string: w.line, attributes: [.font: Pen.mono, .foregroundColor: t.ink]).draw(at: NSPoint(x: 318 - l.shift, y: 2))
        g.restoreGState()
    }
}
private struct DetailPane: View {
    let model: GitModel
    @Bindable var history: HistoryModel
    @Environment(\.skin) private var skin
    var body: some View {
        let h = history
        if let t = h.detailTrouble { Empty2(symbol: "exclamationmark.triangle", title: t.text, note: t.details) } else if h.pair == nil, h.detail == nil { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) } else {
            GeometryReader { g in
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        head.padding(12)
                        Divider()
                        if h.files.isEmpty { Empty2(symbol: "equal", title: h.detail?.isMerge == true ? "This merge brought nothing beyond its two sides" : "No file is different") } else {
                            ListView(name: "Files of the commit", version: h.listVersion, count: h.files.count, rowHeight: 23, many: false, chosen: $history.file, draw: draw, label: { h.files.indices.contains($0) ? "\(h.files[$0].path.text), \(h.files[$0].kind.word)" : "" }, menu: menu).padding(.vertical, 4)
                        }
                    }
                    .frame(width: max(270, min(420, g.size.width * 0.36)))
                    Divider()
                    VStack(spacing: 0) {
                        if let f = h.file.first, h.files.indices.contains(f) {
                            HStack(spacing: 8) {
                                Text(verbatim: h.files[f].path.text).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                                Button("History of the File") { h.only(h.files[f].path) }.modifier(PaneButton())
                                ColumnSwitch(model: model, diff: h.diff)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            Divider()
                        }
                        DiffView(diff: h.diff)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
    @ViewBuilder private var head: some View {
        if let p = history.pair {
            VStack(alignment: .leading, spacing: 8) { Text(verbatim: p.words).font(.system(size: 13.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true).lineLimit(5); HStack { Note(count(history.files.count, "file is different", "files are different")); Spacer(); Button("Done") { history.endPair() }.modifier(PaneButton()) } }
        } else if let d = history.detail {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView { Text(verbatim: d.message.trimmingCharacters(in: .whitespacesAndNewlines)).font(.system(size: 13.5, weight: .medium)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: min(76, 19 * Double(max(1, min(4, d.message.split(separator: "\n").count + d.message.count / 45)))))
                Text(verbatim: "\(d.author)\n\(when(d.authorDate))  ·  \(d.commit.id.prefix(10))\(d.isMerge ? "  ·  merge" : "")" + (d.committer != d.author ? "\nentered by \(d.committer)" : "")).font(.system(size: 11.5)).foregroundStyle(skin.soft).textSelection(.enabled).lineLimit(3)
                CommitMenu(model: model, commit: d.commit)
            }
        }
    }
    private func draw(_ n: Int, _ b: NSRect, _ l: Look) {
        guard history.files.indices.contains(n) else { return }
        let f = history.files[n], t = l.tint, h = b.height
        Pen.ground(b, l)
        let used = Pen.say(f.kind.word, NSRect(x: 14, y: 0, width: b.width - 28, height: h), f.kind == .gone ? t.leftWord : f.kind == .added ? t.rightWord : t.soft, Pen.small, right: true), room = b.width - 28 - used - 8
        let x = Pen.say(f.path.last.text, NSRect(x: 14, y: 0, width: room, height: h), t.ink)
        Pen.say(f.path.folder.text, NSRect(x: 14 + x + 7, y: 0, width: room - x - 7, height: h), t.soft, Pen.small)
    }
    private func menu() -> [NSMenuItem] {
        guard let n = history.file.first, history.files.indices.contains(n) else { return [] }
        let f = history.files[n], at = history.pair == nil ? history.detail?.commit.id : history.pair?.new, m = model
        var out: [NSMenuItem] = [ActionItem("History of This File  (git log)") { m.history.only(f.path) }]
        if f.kind != .gone, !f.isModule { out.append(ActionItem("Who Wrote Which Line  (git blame)") { m.history.whoWrote(f.path, at: at) }) }
        out.append(ActionItem("Copy the Path") { m.copy(f.path.text) })
        return out
    }
}
/// What can be done with a commit, also without a right click.
private struct CommitMenu: View {
    let model: GitModel, commit: Commit
    var body: some View {
        HStack(spacing: 8) {
            Menu("What to do with it") {
                ForEach(Array(commitItems(model, commit).enumerated()), id: \.offset) { _, i in if i.isSeparatorItem { Divider() } else { Button(i.title) { if let a = i.action { _ = i.target?.perform(a) } } } }
            }
            .menuStyle(.borderlessButton).fixedSize().font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
        }
    }
}
