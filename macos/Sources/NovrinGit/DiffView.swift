import AppKit
import GitCore
import NovrinUI
import SwiftUI

/// The difference of one file. With `takes`, single lines and blocks can be put in or taken out.
struct DiffView: View {
    let diff: DiffModel
    /// True: these lines are in the next commit already and can be taken out.
    var isStaged = false
    var takes: ((Set<Int>) -> Void)?
    var throwAway: ((Set<Int>) -> Void)?
    @Environment(\.skin) private var skin

    var body: some View {
        if let t = diff.trouble { Empty2(symbol: "exclamationmark.triangle", title: t.text, note: t.details) } else if let p = diff.patch {
            VStack(spacing: 0) {
                if let w = p.whole { Hint(text: words(w, p), isBad: false).padding(12).frame(maxWidth: .infinity, alignment: .leading) } else if p.isModeOnly { Hint(text: mode(p), isBad: false).padding(12).frame(maxWidth: .infinity, alignment: .leading) }
                if p.whole == .empty || p.lines.isEmpty || p.whole == .tooLarge { Spacer(minLength: 0) } else { list(p) }
            }
        } else if diff.isLoading { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) } else { Color.clear }
    }
    private func words(_ w: Patch.Whole, _ p: Patch) -> String {
        switch w {
        case .binary: "This is not a text, so only the whole file can be chosen."
        case .tooLarge: "This file is too large to be shown here. It can be chosen as a whole."
        case .link: "This is a link to another place. Only the whole can be chosen."
        case .module: "This is a linked repository (submodule). Only its commit number is stored here."
        case .type: "The file has become another kind of thing. Only the whole can be chosen."
        case .filter: "A program of yours translates this file for Git, so only the whole file can be chosen."
        case .empty: p.newMode != nil && p.oldMode != nil && p.newMode != p.oldMode ? mode(p) : "Nothing in it is different, or the file is empty."
        }
    }
    private func mode(_ p: Patch) -> String { p.newMode == "100755" ? "The file can be started as a program now. The text is the same." : "The file can no longer be started as a program. The text is the same." }
    private var canTake: Bool { takes != nil && diff.patch?.whole == nil }
    private func lines(of row: Int) -> Set<Int> { diff.lines([row]) }
    private func block(_ row: Int) -> Set<Int> { guard let b = diff.rows[row].block, diff.blocks.indices.contains(b) else { return [] }; return Set(diff.blocks[b]) }
    private func startsBlock(_ row: Int) -> Bool { guard let b = diff.rows[row].block else { return false }; return row == 0 || diff.rows[row - 1].block != b }
    private var chosenLines: Set<Int> { diff.lines(diff.chosen) }

    private func list(_ p: Patch) -> some View {
        @Bindable var diff = diff
        let digits = Double(max(3, String(max(diff.rows.last?.oldNumber ?? 0, diff.rows.last?.newNumber ?? 0, p.lines.count)).count)) * 7 + 10
        return ListView(name: "Lines", version: diff.version, count: diff.rows.count, rowHeight: 19, shifts: true, chosen: $diff.chosen, draw: { n, box, look in draw(n, box, look, digits) }, label: label, hit: { n, at, _ in
            if case .fold = diff.rows[n].kind { diff.unfold(n); return true }
            guard canTake, diff.rows[n].kind == .change, at.x < 46 else { return false }
            takes?(at.x < 23 ? (startsBlock(n) ? block(n) : lines(of: n)) : lines(of: n))
            return true
        }, tick: canTake ? { takes?(chosenLines) } : nil, open: { diff.unfold($0) }, menu: { menu(p) }, actions: { n in
            if case .fold = diff.rows[n].kind { return [("Show these lines", { diff.unfold(n) })] }
            guard canTake, diff.rows[n].kind == .change else { return [] }
            return [(isStaged ? "Take this line out" : "Put this line in", { takes?(lines(of: n)) }), (isStaged ? "Take the block out" : "Put the block in", { takes?(block(n)) })]
        })
    }
    private func menu(_ p: Patch) -> [NSMenuItem] {
        let l = chosenLines
        var out: [NSMenuItem] = []
        if canTake, !l.isEmpty, let takes { out.append(ActionItem(isStaged ? "Take These Lines Out" : "Put These Lines In") { takes(l) }) }
        if canTake, !l.isEmpty, let throwAway { out.append(ActionItem("Throw These Lines Away…") { throwAway(l) }) }
        if !out.isEmpty { out.append(.separator()) }
        out.append(ActionItem("Copy") { let t = diff.chosen.sorted().compactMap { diff.rows.indices.contains($0) ? diff.rows[$0].new ?? diff.rows[$0].old : nil }.map { p.text(p.lines[$0]) }.joined(separator: "\n"); NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string) })
        return out
    }
    private func label(_ n: Int) -> String {
        guard let p = diff.patch, diff.rows.indices.contains(n) else { return "" }
        let r = diff.rows[n]
        if case .fold(let f) = r.kind { return "\(f.count) lines that are the same" }
        if r.kind == .same { return "\(r.newNumber): \(p.text(p.lines[r.new!]))" }
        return [r.old.map { "removed, line \(r.oldNumber): \(p.text(p.lines[$0]))" }, r.new.map { "new, line \(r.newNumber): \(p.text(p.lines[$0]))" }].compactMap(\.self).joined(separator: "; ")
    }
    private func draw(_ n: Int, _ box: NSRect, _ l: Look, _ digits: Double) {
        guard diff.rows.indices.contains(n) else { return }
        let r = diff.rows[n], t = l.tint, h = box.height
        if case .fold(let f) = r.kind {
            t.quiet.setFill(); box.fill()
            Pen.say("⋯  \(f.count.formatted()) lines that are the same", NSRect(x: 60, y: 0, width: 400, height: h), t.soft, .systemFont(ofSize: 11.5, weight: .medium))
            return
        }
        let gutter = canTake ? 48.0 : 6.0, texts = diff.texts(n, t)
        func side(_ x: Double, _ w: Double, _ isOld: Bool, _ line: Int?, _ text: NSAttributedString?, numbers: [Int?]) {
            let isChange = r.kind == .change
            if isChange { (line == nil ? t.gap : isOld ? t.left : t.right).setFill(); NSRect(x: x, y: 0, width: w, height: h).fill() }
            guard line != nil else { return }
            var at = x
            for k in numbers { if let k { Pen.say(String(k), NSRect(x: at, y: 0, width: digits - 6, height: h), t.soft, Pen.digits, right: true) }; at += digits }
            if isChange { Pen.say(isOld ? "−" : "+", NSRect(x: at, y: 0, width: 12, height: h), isOld ? t.leftWord : t.rightWord, .systemFont(ofSize: 13, weight: .bold)) }
            at += 14
            guard let text, let c = NSGraphicsContext.current?.cgContext else { return }
            c.saveGState()
            c.clip(to: NSRect(x: at, y: 0, width: max(0, x + w - at), height: h))
            text.draw(at: NSPoint(x: at - l.shift, y: 2))
            c.restoreGState()
        }
        if diff.isInOne {
            let isOld = r.new == nil
            side(gutter, box.width - gutter, isOld, r.old ?? r.new, isOld ? texts.old : texts.new ?? texts.old, numbers: [r.old == nil ? nil : r.oldNumber, r.new == nil ? nil : r.newNumber])
        } else {
            let w = (box.width - gutter) / 2
            side(gutter, w, true, r.old, texts.old, numbers: [r.oldNumber])
            side(gutter + w, w, false, r.new, r.old == r.new ? texts.old : texts.new, numbers: [r.newNumber])
            t.line.setFill(); NSRect(x: gutter + w, y: 0, width: 1, height: h).fill()
        }
        if l.isChosen { t.chosen.withAlphaComponent(l.isActive ? 0.2 : 0.1).setFill(); NSRect(x: gutter, y: 0, width: box.width - gutter, height: h).fill() }
        if canTake, r.kind == .change {
            let s = isStaged ? "minus" : "plus"
            if startsBlock(n) { Pen.symbol(s + ".square.fill", NSRect(x: 3, y: 0, width: 20, height: h), t.ink, 13) } else { t.soft.withAlphaComponent(0.5).setFill(); NSRect(x: 12.5, y: 0, width: 1.5, height: h).fill() }
            Pen.symbol(s + ".circle", NSRect(x: 25, y: 0, width: 20, height: h), t.soft, 11)
        }
    }
}
/// Nothing here, or nothing yet.
struct Empty2: View {
    let symbol: String, title: String
    var note = ""
    @Environment(\.skin) private var skin
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(skin.soft).accessibilityHidden(true)
            Text(verbatim: title).font(.system(size: 14, weight: .medium)).multilineTextAlignment(.center)
            if !note.isEmpty { Text(verbatim: String(note.prefix(600))).font(.system(size: 12)).foregroundStyle(skin.soft).multilineTextAlignment(.center).textSelection(.enabled) }
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
/// One column or two.
struct ColumnSwitch: View {
    let model: GitModel, diff: DiffModel
    @Environment(\.skin) private var skin
    var body: some View {
        Button { let v = !diff.isInOne; diff.isInOne = v; model.remember { $0.isInOne = v } } label: { Image(systemName: diff.isInOne ? "rectangle.split.2x1" : "rectangle").frame(width: 18) }
            .modifier(PaneButton()).help(diff.isInOne ? "Show the two versions side by side" : "Show both versions in one column").accessibilityLabel(diff.isInOne ? "Side by side" : "In one column")
    }
}
