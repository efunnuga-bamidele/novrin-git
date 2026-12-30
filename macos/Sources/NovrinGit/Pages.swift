import AppKit
import GitCore
import NovrinUI
import SwiftUI

struct RepositoriesPage: View {
    let model: GitModel
    @Environment(\.skin) private var skin
    var body: some View {
        if let t = model.noGit { NoGit(model: model, trouble: t) } else if model.memory.known.isEmpty {
            IntroPage(.app, title: "Git", tagline: "Keeps every version of your files, and shows what changed, when, and by whom.", features: ["See every change before you keep it", "Go back to any state", "A way back from every mistake"]) { buttons }
        } else {
            SteadyScroll(most: 940) { _ in
                VStack(spacing: 14) {
                    PageHead("Repositories", note: "Folders that Git looks after.").padding(.bottom, 2)
                    buttons
                    Pane { LazyVStack(spacing: 4) { ForEach(model.memory.known) { k in row(k.path) } } }
                }
            }
        }
    }
    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Add a Folder…") { model.pickFolder() }.buttonStyle(MainButton())
            Button { model.sheet = .clone } label: { GitLabel("Get One from a Server…", "clone") }.buttonStyle(.chip)
        }
    }
    private func row(_ p: String) -> some View {
        let c = model.cards[p], s = c?.seen
        return HStack(spacing: 12) {
            Button { model.open(p) } label: {
                HStack(spacing: 12) {
                    Image(systemName: c?.trouble != nil ? "exclamationmark.triangle" : "folder").font(.system(size: 17)).foregroundStyle(c?.trouble != nil ? skin.alarm : skin.soft).frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: Plain.text((p as NSString).lastPathComponent)).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                        Text(verbatim: Plain.text((p as NSString).abbreviatingWithTildeInPath)).font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if let t = c?.trouble { Text(verbatim: t.text).font(.system(size: 12.5)).foregroundStyle(skin.alarm).lineLimit(2).multilineTextAlignment(.trailing).frame(maxWidth: 320, alignment: .trailing) } else if let s {
                        VStack(alignment: .trailing, spacing: 1) { Text(verbatim: s.branch?.text ?? (s.head == nil ? "no commit yet" : "no branch")).font(.system(size: 13, weight: .medium)).lineLimit(1); Text(verbatim: words(s)).font(.system(size: 12)).foregroundStyle(s.operation != nil || !s.clashes.isEmpty ? skin.alarm : skin.soft).lineLimit(1) }
                    } else { ProgressView().controlSize(.small) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("Open \(Plain.text((p as NSString).lastPathComponent)), \(c?.trouble?.text ?? s.map { ($0.branch?.text ?? "") + ", " + words($0) } ?? "being read")")
            Button { model.sheet = .ask(Ask(title: "Take “\(Plain.text((p as NSString).lastPathComponent))” off the list?", text: "The folder and its history stay on the disk as they are.", buttons: [.init("Take It Off", .main) { model.forgetRepository(p) }])) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(skin.soft).frame(width: 26, height: 26).contentShape(.rect) }.buttonStyle(.plain).help("Take it off the list").accessibilityLabel("Take \(Plain.text((p as NSString).lastPathComponent)) off the list")
        }
        .frame(minHeight: 46)
    }
    private func words(_ s: State) -> String {
        var w: [String] = []
        if let o = s.operation { w.append("\(o.kind.word.lowercased()) not finished") }
        if !s.clashes.isEmpty { w.append(count(s.clashes.count, "conflict", "conflicts")) }
        let n = s.entries.count - s.clashes.count
        if n > 0 { w.append(count(n, "file with unsaved work", "files with unsaved work")) }
        if s.ahead > 0 { w.append("\(s.ahead.formatted()) to send") }
        if s.behind > 0 { w.append("\(s.behind.formatted()) to take in") }
        return w.isEmpty ? "no unsaved work" : w.joined(separator: ", ")
    }
}
private struct NoGit: View {
    let model: GitModel, trouble: Trouble
    var body: some View {
        VStack(spacing: 16) {
            PageHead("Git is not on this Mac yet", note: "This app shows and drives Git, but does not bring it along. Apple gives it away with its command line tools.")
            Pane {
                Text("Open the app “Terminal”, type this line and press Return. A window of macOS then asks whether to install the tools.").font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
                HStack { Text(verbatim: Git.install).font(.system(size: 14, design: .monospaced)).textSelection(.enabled); Spacer(); Button("Copy") { model.copy(Git.install) }.modifier(PaneButton()) }
                if !trouble.details.isEmpty { Note(trouble.details) }
            }
            .frame(maxWidth: 560)
            Button("Look Again") { model.findGit(); model.start() }.buttonStyle(MainButton())
        }
        .padding(24).frame(maxHeight: .infinity)
    }
}

struct BranchesPage: View {
    let model: GitModel
    @SwiftUI.State private var filter = ""
    @Environment(\.skin) private var skin
    var body: some View {
        RepoPage(model: model) {
            if let s = model.seen {
                SteadyScroll(most: 900, side: 0) { _ in
                    LazyVStack(spacing: 14) {
                        HStack(spacing: 10) {
                            Button { model.askNewBranch() } label: { GitLabel("New Branch…", "switch -c") }.buttonStyle(MainButton()).disabled(s.repo.isBare)
                            Button { model.askPutAside() } label: { GitLabel("Put Work Aside…", "stash") }.buttonStyle(.chip).disabled(s.repo.isBare)
                            Button { model.askAddRemote() } label: { GitLabel("Add a Server…", "remote add") }.buttonStyle(.chip)
                            Spacer(minLength: 0)
                            TextField("Find", text: $filter, prompt: Text("Find").foregroundStyle(.white.opacity(0.65))).textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 10).frame(width: 150, height: 30).background(.white.opacity(0.14), in: .rect(cornerRadius: 9)).accessibilityLabel("Find a branch or tag")
                        }
                        if !s.refs.aside.isEmpty { Pane(title: "Put aside (stash)") { ForEach(s.refs.aside) { a in aside(a) } } }
                        group("Branches on this Mac", s.refs.here, s)
                        ForEach(s.refs.remotes) { r in server(r, s) }
                        if !s.refs.tags.isEmpty { group("Tags", s.refs.tags, s) }
                        if !s.refs.folders.isEmpty { Pane(title: "Other folders of this repository (worktrees)") { ForEach(s.refs.folders, id: \.self) { Text(verbatim: Plain.text(($0 as NSString).abbreviatingWithTildeInPath)).font(.system(size: 13)).lineLimit(1).truncationMode(.middle) } } }
                    }
                }
            }
        }
    }
    private func fits(_ b: [Branch]) -> [Branch] { filter.isEmpty ? b : b.filter { $0.name.text.localizedCaseInsensitiveContains(filter) } }
    private func group(_ title: String, _ all: [Branch], _ s: GitModel.Seen) -> some View {
        let f = fits(all)
        return Pane(title: "\(title)  \(all.count.formatted())") {
            if f.isEmpty { Note(all.isEmpty ? "None yet." : "None fits.") }
            ForEach(f.prefix(300)) { b in row(b, s) }
            if f.count > 300 { Note("\((f.count - 300).formatted()) more. Use “Find” to see them.") }
        }
    }
    private func server(_ r: Remote, _ s: GitModel.Seen) -> some View {
        let all = s.refs.servers.filter { $0.name.text.hasPrefix(r.name + "/") }, f = fits(all)
        return Pane {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) { Text(verbatim: "On the server “\(r.name)”  \(all.count.formatted())").font(.system(size: 13, weight: .medium)).foregroundStyle(skin.soft).accessibilityAddTraits(.isHeader); Text(verbatim: r.address).font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                Spacer(minLength: 0)
                Button { model.get(r) } label: { GitLabel("Get", "fetch") }.modifier(PaneButton()).accessibilityLabel("Get from \(r.name)")
            }
            if all.isEmpty { Note("Nothing got yet.") } else { Note("As they were when you last got them.") }
            ForEach(f.prefix(300)) { b in row(b, s) }
            if f.count > 300 { Note("\((f.count - 300).formatted()) more. Use “Find” to see them.") }
        }
    }
    private func row(_ b: Branch, _ s: GitModel.Seen) -> some View {
        let isHere = b.kind == .here && b.name == s.state.branch, m = model
        return HStack(spacing: 10) {
            Image(systemName: isHere ? "checkmark.circle.fill" : b.kind == .tag ? "tag" : b.kind == .server ? "cloud" : "arrow.triangle.branch").foregroundStyle(isHere ? skin.good : skin.soft).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: b.name.text).font(.system(size: 13.5, weight: isHere ? .semibold : .medium)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: ([isHere ? "you are here" : nil, !isHere && b.usedIn != nil ? "in use in another folder" : nil, b.title, when(b.date)] as [String?]).compactMap(\.self).joined(separator: "  ·  ")).font(.system(size: 11.5)).foregroundStyle(skin.soft).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if b.kind == .here, let u = b.upstream { Text(verbatim: b.isUpstreamGone ? "“\(u.text)” is gone" : b.ahead == 0 && b.behind == 0 ? "same as “\(u.text)”" : [b.ahead > 0 ? "\(b.ahead) to send" : nil, b.behind > 0 ? "\(b.behind) to take in" : nil].compactMap(\.self).joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1) }
            if !isHere, !s.repo.isBare { if b.kind == .here { Button { m.go(.branch(b)) } label: { GitLabel("Switch", "switch") }.modifier(PaneButton()).disabled(b.usedIn != nil).accessibilityLabel("Switch to \(b.name.text)") } else if b.kind == .server { Button { m.go(.follow(b)) } label: { GitLabel("Work on It", "switch --track") }.modifier(PaneButton()).accessibilityLabel("Work on \(b.name.text)") } }
            Menu("More") {
                Button("Show in the History") { m.history.go(to: b.commit) }
                Button("Compare with My Files  (git diff)") { m.history.compareWithNow(b.commit, b.name.text) }
                if let h = s.state.head, !isHere { Button("Compare with Where I Am  (git diff)") { m.history.compare(b.commit, b.name.text, h, s.state.branch?.text ?? "here") } }
                if !isHere, !s.repo.isBare { Divider(); Button("Merge into Mine…  (git merge)") { m.askMerge(b) }; if b.kind != .tag { Button("Move Mine on Top…  (git rebase)") { m.askRebase(b) } } }
                Divider()
                if b.kind != .here, !s.repo.isBare { Button("New Branch Here…  (git switch -c)") { m.askNewBranch(at: b.commit, b.name.text) } }
                if b.kind == .here { ForEach(s.refs.remotes) { r in Button("Send to “\(r.name)”…  (git push)") { m.askSend(b, to: r) } }; Button("Rename…  (git branch -m)") { m.askRename(b) } }
                if b.kind == .tag, !s.refs.remotes.isEmpty { Button("Send This Tag…  (git push)") { m.askSendTag(b) } }
                if b.kind != .server { Button("Delete…  (git \(b.kind == .tag ? "tag -d" : "branch -D"))") { m.askDelete(b) }.disabled(isHere || b.usedIn != nil) }
            }
            .menuStyle(.borderlessButton).fixedSize().font(.system(size: 13, weight: .semibold)).accessibilityLabel("More for \(b.name.text)")
        }
        .frame(minHeight: 36)
    }
    private func aside(_ a: Aside) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.full").foregroundStyle(skin.soft).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) { Text(verbatim: a.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1); Text(verbatim: when(a.date)).font(.system(size: 11.5)).foregroundStyle(skin.soft) }.accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button { model.bringBack(a) } label: { GitLabel("Bring Back", "stash pop") }.modifier(PaneButton()).accessibilityLabel("Bring back \(a.title)")
            Button("Delete…") { model.askDelete(a) }.modifier(PaneButton()).accessibilityLabel("Delete \(a.title)")
        }
        .frame(minHeight: 36)
    }
}

struct WayBackPage: View {
    let model: GitModel
    @SwiftUI.State private var size: Int64?
    @Environment(\.skin) private var skin
    var body: some View {
        RepoPage(model: model) {
            if let s = model.seen {
                SteadyScroll(most: 900, side: 0) { _ in
                    VStack(spacing: 14) {
                        PageHead("Way Back", note: "Before an action that could lose something, the app keeps what was there. From here you bring it back.")
                        if s.unread > 0 { Hint(text: "\(count(s.unread, "entry", "entries")) cannot be read. They are left as they are.") }
                        if s.points.isEmpty { Pane { Note("Nothing yet. When you throw something away, delete a branch or merge, it is kept here.") } } else {
                            Pane {
                                HStack { Note("\(count(s.points.count, "entry", "entries"))\(size.map { ", " + bytes($0) + " of kept files" } ?? "")"); Spacer(); Button("Remove All…") { model.askForget(s.points) }.modifier(PaneButton()) }
                                LazyVStack(spacing: 4) { ForEach(s.points) { p in row(p) } }
                            }
                        }
                    }
                }
                .task(id: s.points.count) { let r = s.repo; size = try? await apart { WayBack(r).size() } }
            }
        }
    }
    private func row(_ p: Point) -> some View {
        HStack(spacing: 10) {
            Image(systemName: p.isBroken ? "exclamationmark.triangle" : "arrow.uturn.backward").foregroundStyle(p.isBroken ? skin.alarm : skin.soft).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: p.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: when(p.date) + (p.stage == .open ? "  ·  not finished yet" : p.isBroken ? "  ·  broken off in the middle" : "") + (model.memory.showsGit ? "  ·  " + p.command : "")).font(.system(size: 11.5)).foregroundStyle(skin.soft).lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if p.promise != nil, p.stage != .open { Button("Bring Back…") { model.askBringBack(p) }.modifier(PaneButton()).accessibilityLabel("Bring back: \(p.title)") }
            Menu("More") {
                if let c = p.commit { Button("Make a Branch There…  (git switch -c)") { model.askNewBranch(at: c, p.title) }; Button("Compare with My Files  (git diff)") { model.history.compareWithNow(c, p.title) } }
                Button("Remove…") { model.askForget([p]) }.disabled(p.stage == .open)
            }
            .menuStyle(.borderlessButton).fixedSize().font(.system(size: 13, weight: .semibold)).accessibilityLabel("More for \(p.title)")
        }
        .frame(minHeight: 40)
    }
}

struct SettingsPage: View {
    let model: GitModel
    @SwiftUI.State private var identity: (name: String, mail: String)?
    @Environment(\.skin) private var skin
    var body: some View {
        Scroll(title: "Settings") {
            Pane(title: "Words") {
                SettingLine(title: "Show Git's own words and commands", note: "Small letters beside the plain names. Handy when you want to learn Git.") { Toggle("Show Git's own words and commands", isOn: Binding { model.memory.showsGit } set: { v in model.remember { $0.showsGit = v } }).labelsHidden().toggleStyle(.switch) }
            }
            if model.seen != nil {
                Pane(title: "Your name on commits") {
                    SettingLine(title: identity.map { $0.name.isEmpty ? "No name yet" : $0.name } ?? "…", note: identity.map { $0.mail.isEmpty ? "Git needs a name and an email address before the first commit." : $0.mail }) { Button("Change…") { var f = model.nameForm(); f.lines[0].text = identity?.name ?? ""; f.lines[1].text = identity?.mail ?? ""; model.sheet = .form(f) }.modifier(PaneButton()) }
                }
                Pane(title: "Trust") {
                    let s = model.seen!, isGiven = model.memory.known.first { $0.path == model.path }?.trusted != nil
                    SettingLine(title: s.programs.items.isEmpty ? "“\(s.repo.name)” brings no programs of its own" : isGiven && s.isTrusted ? "You trust “\(s.repo.name)”" : "“\(s.repo.name)” brings programs you have not agreed to", note: s.programs.items.isEmpty ? "There is nothing to agree to." : s.programs.items.prefix(6).map(\.what).joined(separator: ", ")) { if isGiven { Button("Take the Trust Back") { model.endTrust() }.modifier(PaneButton()) } }
                }
            }
            Pane(title: "Git") {
                SettingLine(title: model.git.map { "Version " + $0.version } ?? "Not found", note: model.git?.path) { EmptyView() }
                Note("The app uses the Git that is on this Mac, with your own settings and your own sign-in. It never asks for a password or a key, and uses the network only when you click “Get”, “Send” or “Get One from a Server”.")
            }
            Pane(title: "What the app has run since it was started") {
                if model.log.isEmpty { Note("Nothing that changes a repository so far.") }
                ForEach(model.log.suffix(60).reversed()) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 8) { Image(systemName: c.isGood ? "checkmark" : "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(c.isGood ? skin.good : skin.alarm).accessibilityLabel(c.isGood ? "worked" : "failed"); Text(verbatim: c.text).font(.system(size: 12, design: .monospaced)).lineLimit(2).textSelection(.enabled); Spacer(minLength: 8); Text(verbatim: Plain.text((c.folder as NSString).lastPathComponent) + "  " + c.date.formatted(date: .omitted, time: .standard)).font(.system(size: 11.5)).foregroundStyle(skin.soft).lineLimit(1) }
                }
            }
        }
        .task(id: model.version) { if let r = model.seen?.repo { identity = try? await apart { try r.identity() } } else { identity = nil } }
    }
}
