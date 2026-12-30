import AppKit
import GitCore
import NovrinUI
import SwiftUI

/// Which repository this is, where it stands, and the ways to the server.
struct RepoBar: View {
    let model: GitModel
    var body: some View {
        let s = model.state
        HStack(spacing: 10) {
            MenuButton(model.seen?.repo.name ?? Plain.text(((model.path ?? "") as NSString).lastPathComponent), name: "Repository", isChip: true) {
                for k in model.memory.known { ActionItem(Plain.text((k.path as NSString).lastPathComponent)) { model.open(k.path, goes: false) } }
                NSMenuItem.separator()
                ActionItem("All Repositories") { model.section = .repositories }
            }
            if let s, let seen = model.seen {
                MenuButton(s.branch?.text ?? (s.head.map { "no branch, at \($0.prefix(8))" } ?? "no commit yet"), name: "Branch", isChip: true) {
                    for b in seen.refs.here.prefix(40) { ActionItem(b.name.text) { model.go(.branch(b)) }.off(b.name == s.branch) }
                    NSMenuItem.separator()
                    ActionItem("New Branch…") { model.askNewBranch() }
                    ActionItem("All Branches") { model.section = .branches }
                }
                Text(verbatim: standing(s, seen)).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.8)).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            if model.seen != nil {
                Button { model.get() } label: { GitLabel("Get", "fetch") }.buttonStyle(.chip).help("Look what is new on the server. Your files do not change.")
                Button { model.getAndTakeIn() } label: { GitLabel("Get and Take In", "pull") }.buttonStyle(.chip).help("Get what is new on the server and bring it into your branch")
                Button { model.askSend() } label: { GitLabel("Send…", "push") }.buttonStyle(.chip).help("Send your commits to the server. You see first what goes where.")
            }
        }
        .padding(.horizontal, 24)
    }
    private func standing(_ s: State, _ x: GitModel.Seen) -> String {
        if x.repo.isBare { return "no files, only the history" }
        guard let u = s.upstream else { return s.head == nil ? "" : x.refs.remotes.isEmpty ? "only on this Mac" : "not on a server yet" }
        if s.isUpstreamGone { return "“\(u.text)” is no longer there" }
        if s.ahead == 0, s.behind == 0 { return "same as “\(u.text)”, as last got" }
        return [s.ahead > 0 ? "\(s.ahead.formatted()) to send" : nil, s.behind > 0 ? "\(s.behind.formatted()) to take in" : nil].compactMap(\.self).joined(separator: ", ")
    }
}
/// What stands on top of a page when something is unfinished or special.
struct RepoNotes: View {
    let model: GitModel
    var body: some View {
        if let s = model.seen {
            if let l = s.state.lock, Date.now.timeIntervalSince(l) > 30 { bar("Git is locked here since \(when(l)): another program is working, or one was broken off.", "Take the Lock Away…") { model.askUnlock(l) } }
            if let p = s.points.first(where: \.isBroken) { bar("An action was broken off in the middle: “\(p.title)”.", "Bring It Back…") { model.askBringBack(p) } }
            if s.state.filtersAreOff { bar("This repository uses a program to translate files (a filter). It is not used before you trust the folder, so some files may look changed.", nil) {} }
            if s.repo.isSparse { bar("Only a part of the files is in this folder (sparse checkout).", nil) {} }
        }
    }
    private func bar(_ t: String, _ b: String?, _ go: @escaping () -> Void) -> some View {
        HStack(spacing: 12) { Image(systemName: "info.circle").foregroundStyle(Tone.warning).accessibilityHidden(true); Text(verbatim: t).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0); if let b { Button(b, action: go).buttonStyle(.chip) } }
            .padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.25), in: .rect(cornerRadius: 11)).padding(.horizontal, 24)
    }
}
/// The frame of every page about one repository. What cannot be read is said here, in place of the page.
struct RepoPage<Content: View>: View {
    let model: GitModel
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 10) {
            if model.path == nil {
                VStack(spacing: 14) { PageHead("No repository is open", note: "Choose one first."); Button("Show the Repositories") { model.section = .repositories }.buttonStyle(MainButton()) }.frame(maxHeight: .infinity)
            } else {
                RepoBar(model: model)
                if let t = model.trouble {
                    VStack(spacing: 14) { PageHead(t.text, note: t.details); Button("Try Again") { model.read() }.buttonStyle(MainButton()) }.padding(24).frame(maxHeight: .infinity)
                } else if model.seen == nil { ProgressView().controlSize(.small).frame(maxHeight: .infinity).accessibilityLabel("Reading") } else {
                    RepoNotes(model: model)
                    content.padding(.horizontal, 24).padding(.bottom, 20)
                }
            }
        }
    }
}

struct ChangesPage: View {
    @Bindable var model: GitModel
    var body: some View {
        RepoPage(model: model) {
            if model.seen?.repo.isBare == true { PageHead("There are no files here", note: "This repository holds only the history (bare).").frame(maxHeight: .infinity) } else {
                VStack(spacing: 10) {
                    if let o = model.state?.operation { OperationBar(model: model, operation: o) }
                    GeometryReader { g in
                        HStack(spacing: 12) {
                            VStack(spacing: 10) {
                                FileList(model: model, changes: model.changes).modifier(PaneBack())
                                CommitBox(model: model)
                            }
                            .frame(width: max(290, min(380, g.size.width * 0.34)))
                            right.frame(maxWidth: .infinity, maxHeight: .infinity).modifier(PaneBack())
                        }
                    }
                }
            }
        }
    }
    @ViewBuilder private var right: some View {
        let c = model.changes, e = c.entries
        if e.count > 1 {
            VStack(spacing: 14) {
                Text(verbatim: count(e.count, "file", "files") + " chosen").font(.system(size: 17, weight: .medium))
                HStack {
                    Button { c.toggle(c.chosen) } label: { if e.contains(where: { $0.0 == .unstaged }) { GitLabel("Put Them In", "add") } else { GitLabel("Take Them Out", "reset") } }.modifier(PaneButton()).disabled(e.allSatisfy { $0.0 == .clash })
                    if e.contains(where: { $0.0 == .unstaged }) { Button { c.askThrowAway() } label: { GitLabel("Throw Away…", "restore") }.modifier(PaneButton()) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let s = c.single {
            if s.group == .clash {
                if let w = c.conflict { ConflictView(model: model, work: w).id(ObjectIdentifier(w)) } else if let t = c.conflictTrouble { Empty2(symbol: "exclamationmark.triangle", title: t.text, note: t.details) } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else {
                VStack(spacing: 0) {
                    FileHead(model: model, entry: s.entry, isStaged: s.group == .staged)
                    Divider()
                    DiffView(diff: c.diff, isStaged: s.group == .staged, takes: { c.lines($0) }, throwAway: s.group == .unstaged && s.entry.unstaged != .new ? { c.askThrowAway($0) } : nil)
                }
            }
        } else if model.state?.head == nil { Empty2(symbol: "leaf", title: "A new repository", note: "Put files into the folder. They appear here, and you choose what goes into the first commit.") } else {
            Empty2(symbol: "checkmark.circle", title: "No unsaved work", note: "Everything in the folder is in the last commit. When you change a file, it appears here.")
        }
    }
}
private struct OperationBar: View {
    let model: GitModel, operation: GitCore.Operation
    var body: some View {
        let o = operation, open = model.state?.clashes.count ?? 0, known = ![.mail, .bisect].contains(o.kind)
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.merge").foregroundStyle(Tone.warning).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(o.kind.word) is not finished\(o.steps > 1 ? ", step \(o.step) of \(o.steps)" : "")").font(.system(size: 13.5, weight: .semibold))
                Text(verbatim: !known ? "It was begun in another program. Finish it there." : open > 0 ? "\(open == 1 ? "One file needs" : "\(open) files need") your decision. This side: \(o.here). Other side: \(o.there)." : o.kind == .merge ? "All conflicts are solved. A commit finishes it." : o.kind == .putBack ? "All conflicts are solved. “Finish” keeps the files as they are now." : "All conflicts are solved.").font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if known {
                Button { model.askBreakOff() } label: { GitLabel("Break Off…", o.kind == .putBack ? "reset" : "--abort") }.buttonStyle(.chip)
                if open == 0, [.rebase, .pick, .revert].contains(o.kind) { Button { model.goOn() } label: { GitLabel("Go On", "--continue") }.buttonStyle(MainButton()) }
                if open == 0, o.kind == .putBack { Button("Finish") { model.goOn() }.buttonStyle(MainButton()) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9).background(.black.opacity(0.28), in: .rect(cornerRadius: 12))
    }
}
private struct FileHead: View {
    let model: GitModel, entry: Entry, isStaged: Bool
    @Environment(\.skin) private var skin
    var body: some View {
        let c = model.changes, d = c.diff, picked = d.lines(d.chosen), n = d.counts, whole = d.patch?.whole != nil
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: entry.path.last.text).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: (entry.from.map { "was “\($0.text)”  ·  " } ?? "") + (isStaged ? "in the next commit" : "not in the next commit") + (whole || d.patch == nil ? "" : "  ·  −\(n.gone.formatted()) +\(n.new.formatted())")).font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !picked.isEmpty, !whole {
                Button { c.lines(picked) } label: { Text(isStaged ? "Take Out Lines" : "Put In Lines") }.modifier(PaneButton()).help("Only the lines chosen below")
                if !isStaged, entry.unstaged != .new { Button("Throw Lines Away…") { c.askThrowAway(picked) }.modifier(PaneButton()) }
            } else {
                Button { c.toggle(c.chosen) } label: { if isStaged { GitLabel("Take Out", "reset") } else { GitLabel("Put In", "add") } }.modifier(PaneButton())
                if !isStaged { Button { c.askThrowAway() } label: { GitLabel("Throw Away…", entry.unstaged == .new ? "clean" : "restore") }.modifier(PaneButton()) }
            }
            ColumnSwitch(model: model, diff: d)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }
}
private struct FileList: View {
    let model: GitModel
    @Bindable var changes: ChangesModel
    var body: some View {
        let c = changes
        if c.lines.isEmpty { Empty2(symbol: "tray", title: "No changed files") } else {
            ListView(name: "Changed files", version: c.version, count: c.lines.count, focuses: true, chosen: $changes.chosen, draw: draw, label: label, isHead: { if c.lines.indices.contains($0), case .head = c.lines[$0] { true } else { false } }, hit: { n, at, w in
                guard c.lines.indices.contains(n) else { return false }
                switch c.lines[n] {
                case .head(let g, _): if at.x < 32, g != .clash { c.toggleAll(g) }; return true
                case .file(let g, _): if at.x < 32, g != .clash { c.toggle([n]); return true }; return false
                }
            }, tick: { c.toggle(c.chosen) }, open: nil, menu: menu, actions: rowActions)
            .padding(.vertical, 6)
        }
    }
    private func rowActions(_ n: Int) -> [(String, @MainActor () -> Void)] {
        let c = changes
        guard c.lines.indices.contains(n) else { return [] }
        switch c.lines[n] {
        case .head(let g, _): if g != .clash { let go: @MainActor () -> Void = { c.toggleAll(g) }; return [(g == .staged ? "Take all out" : "Put all in", go)] }
        case .file(let g, _): if g != .clash { let go: @MainActor () -> Void = { c.toggle([n]) }; return [(g == .staged ? "Take out" : "Put in", go)] }
        }
        return []
    }
    private func word(_ g: ChangesModel.Group) -> String { switch g { case .clash: "In conflict"; case .staged: "In the next commit"; case .unstaged: "Not in it" } }
    private func label(_ n: Int) -> String {
        guard changes.lines.indices.contains(n) else { return "" }
        switch changes.lines[n] { case .head(let g, let k): return "\(word(g)), \(k)"; case .file(let g, let e): return "\(e.path.text), \(g == .clash ? "conflict" : (g == .staged ? e.staged : e.unstaged)?.word ?? ""), \(word(g))" }
    }
    private func draw(_ n: Int, _ b: NSRect, _ l: Look) {
        guard changes.lines.indices.contains(n) else { return }
        let t = l.tint, h = b.height
        switch changes.lines[n] {
        case .head(let g, let k):
            if n > 0 { t.line.setFill(); NSRect(x: 10, y: 1, width: b.width - 20, height: 1).fill() }
            if g == .clash { Pen.symbol("exclamationmark.triangle.fill", NSRect(x: 8, y: 0, width: 22, height: h), t.leftWord) } else { Pen.symbol(g == .staged ? "checkmark.square.fill" : "square", NSRect(x: 8, y: 0, width: 22, height: h), t.soft) }
            Pen.say("\(word(g))  \(k.formatted())", NSRect(x: 34, y: 0, width: b.width - 44, height: h), t.soft, .systemFont(ofSize: 12, weight: .semibold))
        case .file(let g, let e):
            Pen.ground(b, l)
            if g != .clash { Pen.symbol(g == .staged ? "checkmark.square.fill" : "square", NSRect(x: 8, y: 0, width: 22, height: h), g == .staged ? t.rightWord : t.soft) } else { Pen.symbol("arrow.triangle.merge", NSRect(x: 8, y: 0, width: 22, height: h), t.leftWord) }
            let k = g == .staged ? e.staged : e.unstaged, w = g == .clash ? "" : e.isForeign ? "own repository" : k?.word ?? ""
            let used = Pen.say(w, NSRect(x: 34, y: 0, width: b.width - 46, height: h), k == .gone ? t.leftWord : k == .new || k == .added ? t.rightWord : t.soft, Pen.small, right: true)
            let room = b.width - 46 - used - 8, name = e.path.last.text, x = Pen.say(name, NSRect(x: 34, y: 0, width: room, height: h), t.ink)
            Pen.say(e.path.folder.text, NSRect(x: 34 + x + 7, y: 0, width: room - x - 7, height: h), t.soft, Pen.small)
        }
    }
    private func menu() -> [NSMenuItem] {
        let c = changes, e = c.entries, m = model
        guard !e.isEmpty else { return [] }
        var out: [NSMenuItem] = []
        if e.contains(where: { $0.0 != .clash }) { out.append(ActionItem(e.contains { $0.0 == .unstaged } ? "Put In  (git add)" : "Take Out  (git reset)") { c.toggle(c.chosen) }) }
        if e.contains(where: { $0.0 == .unstaged }) { out.append(ActionItem("Throw Away…  (git restore)") { c.askThrowAway() }) }
        if let s = c.single {
            out.append(.separator())
            if s.entry.unstaged != .new, s.entry.staged != .added { out += [ActionItem("History of This File  (git log)") { m.history.only(s.entry.from ?? s.entry.path) }, ActionItem("Who Wrote Which Line  (git blame)") { m.history.whoWrote(s.entry.path, at: nil) }] }
            out += [ActionItem("Show in Finder") { m.showInFinder(s.entry.path) }, ActionItem("Copy the Path") { m.copy(s.entry.path.text) }]
        }
        return out
    }
}
private struct CommitBox: View {
    @Bindable var model: GitModel
    @Environment(\.skin) private var skin
    var body: some View {
        let p = model.path ?? "", s = model.state, n = s?.staged.count ?? 0, isMerge = s?.operation?.kind == .merge
        VStack(alignment: .leading, spacing: 8) {
            Editor(name: "Message of the commit", text: Binding { model.drafts[p] ?? "" } set: { model.drafts[p] = $0 }).frame(height: 78)
                .overlay(alignment: .topLeading) { if (model.drafts[p] ?? "").isEmpty { Text("What did you change, in a few words?").font(.system(size: 13)).foregroundStyle(skin.soft).padding(.leading, 10).padding(.top, 5).allowsHitTesting(false).accessibilityHidden(true) } }
            Toggle(isOn: $model.amends) { GitLabel("Correct the last commit", "--amend") }.toggleStyle(.checkbox).font(.system(size: 12.5)).disabled(s?.head == nil || s?.operation != nil)
            HStack {
                Text(verbatim: model.amends ? (n == 0 ? "Only the message changes" : "\(count(n, "file", "files")) added to it") : n == 0 ? (isMerge ? "Finishes the merge" : "Nothing chosen yet") : "\(count(n, "file", "files")) chosen").font(.system(size: 12)).foregroundStyle(skin.soft)
                Spacer(minLength: 0)
                Button { model.changes.commit() } label: { GitLabel(model.amends ? "Correct" : "Commit", model.amends ? "commit --amend" : "commit") }.buttonStyle(MainButton()).disabled(s?.clashes.isEmpty == false || (n == 0 && !model.amends && s?.operation == nil))
            }
        }
        .padding(12).modifier(PaneBack())
    }
}

// MARK: - Conflicts

struct ConflictView: View {
    let model: GitModel
    let work: ConflictWork
    @Environment(\.skin) private var skin
    var body: some View {
        let c = work.conflict, o = model.state?.operation, here = o?.here ?? "This side", there = o?.there ?? "The other side"
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: c.path.last.text).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: c.whole != nil ? "in conflict" : "\(count(c.blocks, "place", "places")) in conflict, \(work.answers.count { $0 == nil }) not decided").font(.system(size: 12)).foregroundStyle(skin.soft)
                }
                Spacer(minLength: 0)
                MenuButton("More", name: "More for \(c.path.last.text)") {
                    if ![.bothGone].contains(c.clash), c.whole != .module { ActionItem("Whole file: this side") { model.take(.here, c) }; ActionItem("Whole file: other side") { model.take(.there, c) } }
                    if c.disk != nil, c.whole == nil || c.whole == .odd { ActionItem("Write the whole file by hand…") { model.sheet = .typed(work, block: nil) } }
                    if c.disk != nil { ActionItem("The file on the disk is right: mark as solved") { model.markSolved(c.path) } }
                    if work.isOpen { ActionItem("Forget my answers") { work.start() } }
                    ActionItem("Show in Finder") { model.showInFinder(c.path) }
                }
                if c.whole == nil { Button { if let d = work.result { model.save(work, d, solves: true) } } label: { GitLabel("Save as Solved", "add") }.buttonStyle(MainButton()).disabled(!work.isComplete || work.newer != nil) }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            if work.newer != nil { HStack { Hint(text: "The file on the disk was changed meanwhile. Your answers belong to the old version."); Spacer(); Button("Read Anew") { work.start() }.modifier(PaneButton()) }.padding(12) }
            if c.isTouched, c.whole == nil { Hint(text: "Somebody already worked on this file. You see what is in it now.", isBad: false).padding(.horizontal, 14).padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading) }
            if let w = c.whole { whole(w, c, here, there) } else { blocks(c, here, there) }
        }
    }
    private func whole(_ w: Conflict.Whole, _ c: Conflict, _ here: String, _ there: String) -> some View {
        let text = switch (w, c.clash) {
        case (.module, _): "This is a linked repository (submodule). This version cannot solve it; use “git” in a terminal."
        case (_, .goneThere): "This side changed the file, the other side deleted it."
        case (_, .goneHere): "This side deleted the file, the other side changed it."
        case (_, .bothGone): "Both sides gave the file another name or deleted it."
        case (_, .addedHere): "Only this side has the file under this name."
        case (_, .addedThere): "Only the other side has the file under this name."
        case (.binary, _): "This is not a text, so it is one version or the other."
        case (.link, _): "This is a link to another place, so it is one version or the other."
        case (.tooLarge, _): "This file is too large to be shown here. Take one version, or solve it in another program."
        case (.odd, _): "The marks in the file do not fit together any more. Write the file by hand, or take one version."
        default: "Take one version."
        }
        func title(_ isHere: Bool) -> String {
            let gone = switch c.clash { case .bothGone: true; case .goneThere, .addedHere: !isHere; case .goneHere, .addedThere: isHere; default: false }
            return gone ? "Delete the File" : c.clash == .goneThere || c.clash == .goneHere || c.clash == .addedHere || c.clash == .addedThere ? "Keep the File" : isHere ? "Take This Side" : "Take the Other Side"
        }
        return VStack(spacing: 16) {
            Text(verbatim: text).font(.system(size: 14.5, weight: .medium)).multilineTextAlignment(.center)
            if w != .module {
                HStack(spacing: 24) { ForEach([true, false], id: \.self) { h in if !(c.clash == .bothGone && !h) { VStack(spacing: 8) { Text(verbatim: h ? here : there).font(.system(size: 12.5)).foregroundStyle(skin.soft).lineLimit(2).multilineTextAlignment(.center); Button(title(h)) { model.take(h ? .here : .there, c) }.modifier(PaneButton()) }.frame(maxWidth: 240) } } }
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func blocks(_ c: Conflict, _ here: String, _ there: String) -> some View {
        SteadyScroll(side: 14) { width in
            LazyVStack(alignment: .leading, spacing: 10) {
                let all = numbered(c)
                ForEach(all, id: \.0) { _, piece, n in
                    switch piece {
                    case .text(let d): Context(data: d)
                    case .block(let h, let b, let t): BlockView(model: model, work: work, number: n, here: h, base: b, there: t, names: (here, there), width: width)
                    }
                }
            }
            .padding(.top, 12)
        }
    }
    private func numbered(_ c: Conflict) -> [(Int, Conflict.Piece, Int)] { var k = -1; return c.pieces.enumerated().map { if case .block = $1 { k += 1 }; return ($0, $1, k) } }
}
private func shown(_ d: Data, _ most: Int = 400) -> String {
    if d.isEmpty { return "(nothing)" }
    var l = String(decoding: d.prefix(200_000), as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { String(Plain.text($0.replacingOccurrences(of: "\t", with: "    ")).prefix(Limits.shown)) }
    if l.last == "" { l.removeLast() }
    return l.count > most ? l.prefix(most).joined(separator: "\n") + "\n… \(l.count - most) more lines" : l.joined(separator: "\n")
}
/// Lines around the blocks: the last few before and the first few after.
private struct Context: View {
    let data: Data
    @SwiftUI.State private var isOpen = false
    @Environment(\.skin) private var skin
    var body: some View {
        let s = shown(data, 5_000).split(separator: "\n", omittingEmptySubsequences: false)
        VStack(alignment: .leading, spacing: 4) {
            if s.count > 7, !isOpen {
                Text(verbatim: s.prefix(3).joined(separator: "\n"))
                Button("\((s.count - 6).formatted()) more lines without a conflict") { isOpen = true }.buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(skin.soft)
                Text(verbatim: s.suffix(3).joined(separator: "\n"))
            } else { Text(verbatim: s.joined(separator: "\n")) }
        }
        .font(.system(size: 12, design: .monospaced)).foregroundStyle(skin.soft).frame(maxWidth: .infinity, alignment: .leading)
    }
}
private struct BlockView: View {
    let model: GitModel, work: ConflictWork, number: Int, here: Data, base: Data?, there: Data, names: (String, String), width: Double
    @SwiftUI.State private var showsBase = false
    @Environment(\.skin) private var skin
    var body: some View {
        let a = work.answers.indices.contains(number) ? work.answers[number] : nil, t = Tint(isLight: skin.isLight)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: a == nil ? "questionmark.circle.fill" : "checkmark.circle.fill").foregroundStyle(a == nil ? skin.alarm : skin.good).accessibilityHidden(true)
                Text(verbatim: "Place \(number + 1)").font(.system(size: 13, weight: .semibold))
                Text(verbatim: a == nil ? "not decided" : "decided").font(.system(size: 12)).foregroundStyle(skin.soft)
                Spacer(minLength: 0)
                if base != nil { Button(showsBase ? "Hide the Common Start" : "Show the Common Start") { showsBase.toggle() }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(skin.soft) }
            }
            HStack(alignment: .top, spacing: 8) { side("This side", names.0, here, t.left, a == .here); side("Other side", names.1, there, t.right, a == .there) }
            if showsBase, let base { side("Common start", "before both changed it", base, t.quiet, a == .base) }
            HStack(spacing: 6) {
                pick("This Side", .here, a); pick("Other Side", .there, a); pick("Both", .hereThere, a)
                MenuButton("More", name: "More for place \(number + 1)") {
                    ActionItem("Both, the other side first") { work.answer(number, .thereHere) }
                    if base != nil { ActionItem("The common start") { work.answer(number, .base) } }
                    ActionItem("Write by hand…") { model.sheet = .typed(work, block: number) }
                    if a != nil { ActionItem("Decide later") { work.answer(number, nil) } }
                }
            }
            if let a, let r = result(a) { side("Result", "", r, t.quiet, true) }
        }
        .padding(12).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(a == nil ? skin.alarm.opacity(0.7) : skin.faint, lineWidth: 1.5))
    }
    private func result(_ a: Conflict.Choice) -> Data? {
        switch a { case .here, .there, .base: nil; case .hereThere: Conflict.join(here, there); case .thereHere: Conflict.join(there, here); case .typed(let s): Data(s.utf8) }
    }
    private func pick(_ s: String, _ c: Conflict.Choice, _ now: Conflict.Choice?) -> some View {
        Button { work.answer(number, c) } label: { HStack(spacing: 5) { if now == c { Image(systemName: "checkmark").accessibilityHidden(true) }; Text(s) } }.modifier(PaneButton()).accessibilityLabel("\(s), place \(number + 1)").accessibilityAddTraits(now == c ? .isSelected : [])
    }
    private func side(_ title: String, _ name: String, _ d: Data, _ c: NSColor, _ isOn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: name.isEmpty ? title : "\(title): \(name)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(skin.soft).lineLimit(1).truncationMode(.tail)
            Text(verbatim: shown(d)).font(.system(size: 12, design: .monospaced)).foregroundStyle(d.isEmpty ? skin.soft : skin.ink).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .topLeading).background(Color(nsColor: c), in: .rect(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isOn ? Color(nsColor: Tint(isLight: skin.isLight).chosen) : .clear, lineWidth: 2)).accessibilityElement(children: .combine)
    }
}
