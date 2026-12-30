import GitCore
import NovrinUI
import SwiftUI

/// The frame of a sheet: paper in light, dark glass in dark.
struct SheetFrame<Content: View>: View {
    let title: String
    var width = 540.0
    @ViewBuilder let content: Content
    @Environment(\.skin) private var skin
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: title).font(.system(size: 18, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            content
        }
        .padding(24).frame(width: width, alignment: .leading).foregroundStyle(skin.ink).background(skin.isLight ? Tone.paper : Color(hex: 0x141833))
        .environment(\.colorScheme, skin.isLight ? .light : .dark)
    }
}
struct SheetView: View {
    let model: GitModel, sheet: Sheet
    var body: some View {
        Group {
            switch sheet {
            case .ask(let a): AskSheet(model: model, ask: a)
            case .form(let f): FormSheet(model: model, form: f)
            case .trust(let p, let again, let go): TrustSheet(model: model, programs: p, isAgain: again, go: go)
            case .send(let s): SendSheet(model: model, sending: s)
            case .clone: CloneSheet(model: model)
            case .typed(let w, let n): TypedSheet(model: model, work: w, block: n)
            case .details(let t, let d): SheetFrame(title: t, width: 640) { ScrollView { Text(verbatim: d).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 260); HStack { Button("Copy") { model.copy(d) }.modifier(PaneButton()); Spacer(); Button("Close") { model.sheet = nil }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction) } }
            }
        }
        .environment(\.showsGit, model.memory.showsGit)
    }
}
/// A few commits in a sheet.
struct CommitList: View {
    let commits: [Commit]
    var whole: Int?
    @Environment(\.skin) private var skin
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(commits) { c in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: c.title.isEmpty ? "(no words)" : c.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text(verbatim: "\(c.person)  ·  \(when(c.date))  ·  \(c.id.prefix(8))").font(.system(size: 11.5)).foregroundStyle(skin.soft).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let whole, whole > commits.count { Text(verbatim: "and \((whole - commits.count).formatted()) more").font(.system(size: 12)).foregroundStyle(skin.soft) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .frame(height: min(180, Double(commits.count) * 38 + 20)).background(skin.faint.opacity(0.5), in: .rect(cornerRadius: 9))
    }
}
private struct Buttons: View {
    let model: GitModel, all: [Ask.Choice]
    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("Cancel") { model.sheet = nil }.modifier(PaneButton()).keyboardShortcut(.cancelAction)
            ForEach(Array(all.enumerated()), id: \.offset) { _, b in
                let go = { model.sheet = nil; b.go() }
                // Return never does something that takes work away
                switch b.kind {
                case .main: Button(b.title, action: go).buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
                case .red: Button(b.title, action: go).buttonStyle(RedButton())
                case .plain: Button(b.title, action: go).modifier(PaneButton())
                }
            }
        }
    }
}
private struct AskSheet: View {
    let model: GitModel, ask: Ask
    @Environment(\.skin) private var skin
    var body: some View {
        SheetFrame(title: ask.title) {
            if !ask.text.isEmpty { Text(verbatim: ask.text).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true) }
            if !ask.warning.isEmpty { Hint(text: ask.warning, isBad: ask.buttons.contains { $0.kind == .red }) }
            if !ask.commits.isEmpty { if !ask.heading.isEmpty { Note(ask.heading) }; CommitList(commits: ask.commits) }
            if ask.names.count > 1 { ScrollView { VStack(alignment: .leading, spacing: 3) { ForEach(Array(ask.names.enumerated()), id: \.offset) { _, n in Text(verbatim: n).font(.system(size: 12)).lineLimit(1).truncationMode(.middle) } }.frame(maxWidth: .infinity, alignment: .leading).padding(10) }.frame(height: min(140, Double(ask.names.count) * 19 + 20)).background(skin.faint.opacity(0.5), in: .rect(cornerRadius: 9)) }
            CommandLine2(ask.command)
            Buttons(model: model, all: ask.buttons)
        }
    }
}
private struct FormSheet: View {
    let model: GitModel, form: Form
    @SwiftUI.State private var texts: [String] = []
    @SwiftUI.State private var isTicked = false
    @FocusState private var focus: Int?
    var body: some View {
        SheetFrame(title: form.title) {
            Text(verbatim: form.text).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
            if texts.count == form.lines.count {
                ForEach(form.lines.indices, id: \.self) { n in
                    let l = form.lines[n], b = Binding { texts[n] } set: { texts[n] = $0 }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: l.name).font(.system(size: 12.5, weight: .medium)).accessibilityHidden(true)
                        if l.isLong { Editor(name: l.name, text: b).frame(height: 70) } else { Field(name: l.name, text: b, hint: l.hint).focused($focus, equals: n) }
                    }
                }
                if let t = form.tick { Toggle(t, isOn: $isTicked).toggleStyle(.checkbox).font(.system(size: 13)) }
                let wrong = form.check(texts)
                if let wrong, !wrong.isEmpty { Hint(text: wrong) }
                CommandLine2(form.command(texts))
                HStack { Spacer(); Button("Cancel") { model.sheet = nil }.modifier(PaneButton()).keyboardShortcut(.cancelAction); Button(form.button) { let t = texts, k = isTicked; model.sheet = nil; form.go(t, k) }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction).disabled(wrong != nil) }
            }
        }
        .onAppear { texts = form.lines.map(\.text); isTicked = form.isTicked; focus = 0 }
    }
}
private struct TrustSheet: View {
    let model: GitModel, programs: Programs, isAgain: Bool, go: @MainActor () -> Void
    @Environment(\.skin) private var skin
    var body: some View {
        SheetFrame(title: isAgain ? "The programs in this repository have changed" : "Do you trust this folder?", width: 600) {
            Text(verbatim: "This repository brings programs of its own. Git starts them during the action you have just chosen, or during later ones. They can do everything that you can do on this Mac. So far none of them has been started.").font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(programs.items, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 1) { Text(verbatim: i.what).font(.system(size: 13, weight: .medium)); Text(verbatim: i.detail).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(skin.soft).textSelection(.enabled).lineLimit(4) }.accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(height: min(220, Double(programs.items.count) * 50 + 20)).background(skin.faint.opacity(0.5), in: .rect(cornerRadius: 9))
            Hint(text: "Say yes only if you know where this folder comes from. Looking at it is safe either way.")
            Buttons(model: model, all: [.init("Trust This Folder", .red, go)])
        }
    }
}
private struct SendSheet: View {
    let model: GitModel, sending: Sending
    @SwiftUI.State private var replaces = false
    @Environment(\.skin) private var skin
    var body: some View {
        let s = sending
        SheetFrame(title: "Send “\(s.branch.text)” to “\(s.remote.name)”?", width: 580) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(s.remote.sendsTo, id: \.self) { Text(verbatim: "To: " + $0).font(.system(size: 13, weight: .medium)).textSelection(.enabled) }
                Note("Branch there: “\(s.there.text)”\(s.old == nil ? ", new" : ""). Everybody who can read that server can see it then.")
            }
            if s.isElsewhere { Hint(text: "The two have different names: your branch is “\(s.branch.text)”, and its commits go into “\(s.there.text)” on the server. If you do not want that, cancel.") }
            if s.lostCount > 0 {
                Hint(text: "The server has \(count(s.lostCount, "commit", "commits")) that you do not have. Get and take them in first; then you can send.")
                CommitList(commits: s.lost, whole: s.lostCount)
                Toggle("Replace what is on the server instead", isOn: $replaces).toggleStyle(.checkbox).font(.system(size: 13))
                if replaces { Hint(text: "The commits above disappear from the server for everybody. This only happens if the server still has exactly these; “Way Back” keeps them on this Mac.") }
            }
            if s.newCount > 0 { Note("\(count(s.newCount, "commit", "commits")) to send"); CommitList(commits: s.new, whole: s.newCount) } else if s.old == nil { Note("The server already has all its commits. Only the name of the branch is new there.") }
            CommandLine2(replaces ? s.forceCommand : s.command)
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { model.sheet = nil }.modifier(PaneButton()).keyboardShortcut(.cancelAction)
                if s.lostCount > 0 {
                    Button("Get and Take In") { model.sheet = nil; model.getAndTakeIn() }.buttonStyle(MainButton())
                    if replaces { Button("Replace on the Server") { model.sheet = nil; model.send(s, force: true) }.buttonStyle(RedButton()) }
                } else { Button(s.isElsewhere ? "Send into “\(s.there.text)”" : "Send Now") { model.sheet = nil; model.send(s, force: false) }.buttonStyle(MainButton()).keyboardShortcut(s.isElsewhere ? nil : .defaultAction) }
            }
        }
    }
}
private struct CloneSheet: View {
    let model: GitModel
    @SwiftUI.State private var address = ""
    @SwiftUI.State private var folder = ""
    @SwiftUI.State private var name = ""
    @SwiftUI.State private var isOwnName = false
    var body: some View {
        SheetFrame(title: "Get a repository from a server", width: 580) {
            Text(verbatim: "Gets a repository from a server, with its whole history, into a new folder on this Mac. Git signs in the way it does in a terminal; this app never asks for a password.").font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) { Text("Address").font(.system(size: 12.5, weight: .medium)).accessibilityHidden(true); Field(name: "Address", text: $address, hint: "https://example.org/garden.git") }
            VStack(alignment: .leading, spacing: 4) {
                Text("Into the folder").font(.system(size: 12.5, weight: .medium)).accessibilityHidden(true)
                HStack { Text(verbatim: folder.isEmpty ? "not chosen yet" : (folder as NSString).abbreviatingWithTildeInPath).font(.system(size: 13)).lineLimit(1).truncationMode(.middle); Spacer(); Button("Choose…") { let p = NSOpenPanel(); (p.canChooseDirectories, p.canChooseFiles, p.canCreateDirectories, p.prompt) = (true, false, true, "Choose"); if p.runModal() == .OK, let u = p.url { folder = u.path } }.modifier(PaneButton()) }
            }
            VStack(alignment: .leading, spacing: 4) { Text("Name of the new folder").font(.system(size: 12.5, weight: .medium)).accessibilityHidden(true); Field(name: "Name of the new folder", text: Binding { name } set: { name = $0; isOwnName = true }) }
            CommandLine2("git clone \(Plain.masked(address))")
            HStack { Spacer(); Button("Cancel") { model.sheet = nil }.modifier(PaneButton()).keyboardShortcut(.cancelAction); Button("Get It") { let a = address.trimmingCharacters(in: .whitespacesAndNewlines), f = folder + "/" + name; model.sheet = nil; model.clone(a, f) }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction).disabled(address.isEmpty || folder.isEmpty || name.isEmpty || name.contains("/") || name.hasPrefix(".")) }
        }
        .onChange(of: address) { if !isOwnName { name = address.isEmpty ? "" : Network.name(address) } }
    }
}
/// One block of a conflict, or the whole file, written by hand.
private struct TypedSheet: View {
    let model: GitModel, work: ConflictWork, block: Int?
    @SwiftUI.State private var text = ""
    var body: some View {
        SheetFrame(title: block == nil ? "Write the whole file by hand" : "Write this place by hand", width: 700) {
            Note(block == nil ? "It is written into the file when you save. The file as it is now is kept in “Way Back”." : "This text takes the place of the block. Both sides are in it to begin with.")
            Editor(name: "Text", text: $text, isMono: true).frame(height: block == nil ? 380 : 220)
            HStack { Spacer(); Button("Cancel") { model.sheet = nil }.modifier(PaneButton()).keyboardShortcut(.cancelAction)
                Button(block == nil ? "Save the File" : "Use This Text") { let t = text; model.sheet = nil; if let block { work.answer(block, .typed(t)) } else { model.save(work, Data(isWindows ? t.replacingOccurrences(of: "\n", with: "\r\n").utf8 : t.utf8), solves: false) } }.buttonStyle(MainButton()) }
        }
        .onAppear {
            func plain(_ d: Data) -> String { String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n") }
            guard let block else { text = plain(work.result ?? work.conflict.disk ?? Data()); return }
            if work.answers.indices.contains(block), case .typed(let s)? = work.answers[block] { text = s; return }
            let b = work.conflict.pieces.compactMap { p -> (Data, Data)? in if case .block(let h, _, let t) = p { (h, t) } else { nil } }
            if b.indices.contains(block) { text = plain(b[block].0) + plain(b[block].1) }
        }
    }
    private var isWindows: Bool { work.conflict.disk.map { d in let s = d.count { $0 == 10 }; return s > 0 && zip(d, d.dropFirst()).count { $0 == 13 && $1 == 10 } == s } ?? false }
}
