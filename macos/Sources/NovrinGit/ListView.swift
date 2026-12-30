import AppKit
import GitCore
import NovrinUI
import SwiftUI

/// What a row needs to know to draw itself.
struct Look { let tint: Tint, isChosen: Bool, isActive: Bool, shift: Double }

/// A long list. Only what is visible has views, and each row draws itself, so that 200,000 rows are no more work than 20.
struct ListView: NSViewRepresentable {
    let name: String, version: Int, count: Int
    var rowHeight = 26.0, many = true, shifts = false, focuses = false
    /// A new number brings this row into view.
    var jump = (count: 0, row: 0)
    @Binding var chosen: Set<Int>
    let draw: (Int, NSRect, Look) -> Void
    let label: (Int) -> String
    var isHead: (Int) -> Bool = { _ in false }
    /// A click at a place in a row. True when that was all it should do.
    var hit: ((Int, NSPoint, Double) -> Bool)?
    /// Space, and Return or a double click.
    var tick: (() -> Void)?, open: ((Int) -> Void)?
    var menu: (() -> [NSMenuItem])?
    var actions: ((Int) -> [(String, @MainActor () -> Void)])?
    @Environment(\.skin) private var skin

    final class List: NSTableView {
        var onReturn: (() -> Void)?, onTick: (() -> Void)?, onHit: ((Int, NSPoint, Double) -> Bool)?
        var shifts = false, shift = 0.0
        override func keyDown(with e: NSEvent) {
            if e.charactersIgnoringModifiers == " ", let onTick { onTick(); return }
            switch e.specialKey {
            case .carriageReturn?, .enter?: onReturn?()
            case .rightArrow? where shifts: move(40)
            case .leftArrow? where shifts: move(-40)
            default: super.keyDown(with: e)
            }
        }
        override func mouseDown(with e: NSEvent) {
            let p = convert(e.locationInWindow, from: nil), r = row(at: p)
            if r >= 0 { let b = rect(ofRow: r); if onHit?(r, NSPoint(x: p.x - b.minX, y: p.y - b.minY), b.width) == true { return } }
            super.mouseDown(with: e)
        }
        override func scrollWheel(with e: NSEvent) {
            if shifts, abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) { move(-e.scrollingDeltaX) } else { super.scrollWheel(with: e) }
        }
        private func move(_ d: Double) { let n = max(0, min(14_000, shift + d)); if n != shift { shift = n; redraw() } }
        func redraw() { enumerateAvailableRowViews { r, _ in for v in r.subviews { v.needsDisplay = true } } }
        override func menu(for e: NSEvent) -> NSMenu? {
            let r = row(at: convert(e.locationInWindow, from: nil))
            if r >= 0, !selectedRowIndexes.contains(r) { selectRowIndexes([r], byExtendingSelection: false) }
            return super.menu(for: e)
        }
        override func becomeFirstResponder() -> Bool { defer { DispatchQueue.main.async { self.redraw() } }; return super.becomeFirstResponder() }
        override func resignFirstResponder() -> Bool { defer { DispatchQueue.main.async { self.redraw() } }; return super.resignFirstResponder() }
    }
    final class Cell: NSView {
        weak var helper: Helper?
        var row = 0
        override var isFlipped: Bool { true }
        override func draw(_ dirty: NSRect) { helper?.draw(row, bounds) }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
        override func accessibilityLabel() -> String? { helper.flatMap { row < $0.view.count ? $0.view.label(row) : nil } }
        override func accessibilityValue() -> Any? { accessibilityLabel() }
        override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
            guard let h = helper, row < h.view.count else { return nil }
            return h.view.actions?(row).map { a in NSAccessibilityCustomAction(name: a.0) { a.1(); return true } }
        }
    }
    @MainActor final class Helper: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var view: ListView, version = Int.min, count = 0, jump = 0, isLight = false, isSetting = false
        weak var table: List?
        init(_ v: ListView) { view = v }
        func draw(_ row: Int, _ box: NSRect) {
            guard row < view.count, let t = table else { return }
            view.draw(row, box, Look(tint: Tint(isLight: isLight), isChosen: t.selectedRowIndexes.contains(row), isActive: t.window?.firstResponder === t, shift: t.shift))
        }
        func numberOfRows(in t: NSTableView) -> Int { count }
        func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
            let v = t.makeView(withIdentifier: .init("cell"), owner: nil) as? Cell ?? { let v = Cell(); v.identifier = .init("cell"); return v }()
            (v.helper, v.row, v.needsDisplay) = (self, row, true)
            return v
        }
        func tableView(_ t: NSTableView, selectionIndexesForProposedSelection s: IndexSet) -> IndexSet { IndexSet(s.filter { $0 < view.count && !view.isHead($0) }) }
        func tableViewSelectionDidChange(_ n: Notification) {
            guard let t = n.object as? List else { return }
            t.redraw()
            guard !isSetting else { return }
            let s = Set(t.selectedRowIndexes)
            if s != view.chosen { view.chosen = s }
        }
        @objc func double(_ t: NSTableView) { if t.clickedRow >= 0, !view.isHead(t.clickedRow) { view.open?(t.clickedRow) } }
        func menuNeedsUpdate(_ m: NSMenu) { m.removeAllItems(); view.menu?().forEach(m.addItem) }
    }
    func makeCoordinator() -> Helper { Helper(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let t = List(), s = NSScrollView(), h = context.coordinator, c = NSTableColumn(identifier: .init("only"))
        h.table = t
        t.style = .plain
        t.headerView = nil
        t.rowHeight = rowHeight
        t.intercellSpacing = .zero
        t.backgroundColor = .clear
        t.selectionHighlightStyle = .none
        t.allowsMultipleSelection = many
        t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        c.resizingMask = .autoresizingMask
        t.addTableColumn(c)
        t.dataSource = h
        t.delegate = h
        t.target = h
        t.doubleAction = #selector(Helper.double)
        t.setAccessibilityLabel(name)
        t.shifts = shifts
        t.onReturn = { [weak h, weak t] in if let r = t?.selectedRow, r >= 0 { h?.view.open?(r) } }
        t.onHit = { [weak h] r, p, w in h?.view.hit?(r, p, w) ?? false }
        if tick != nil { t.onTick = { [weak h] in h?.view.tick?() } }
        if menu != nil { let m = NSMenu(); m.delegate = h; t.menu = m }
        s.documentView = t
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.autohidesScrollers = true
        s.horizontalScrollElasticity = .none
        if focuses { DispatchQueue.main.async { if t.window?.attachedSheet == nil { t.window?.makeFirstResponder(t) } } }
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) {
        guard let t = s.documentView as? List else { return }
        let h = context.coordinator
        h.view = self
        h.isSetting = true
        defer { h.isSetting = false }
        if h.isLight != skin.isLight { h.isLight = skin.isLight; s.appearance = NSAppearance(named: skin.isLight ? .aqua : .darkAqua); t.redraw() }
        if h.version != version || count < h.count { (h.version, h.count) = (version, count); t.reloadData() } else if count > h.count { h.count = count; t.noteNumberOfRowsChanged() }
        let want = IndexSet(chosen.filter { $0 < count })
        if t.selectedRowIndexes != want { t.selectRowIndexes(want, byExtendingSelection: false) }
        if jump.count != h.jump { h.jump = jump.count; if jump.row < count { let r = jump.row; DispatchQueue.main.async { [weak t] in if let t, r < t.numberOfRows { t.scrollRowToVisible(r) } } } }
        t.redraw()
    }
}

/// Drawing words in a row.
@MainActor enum Pen {
    static let text = NSFont.systemFont(ofSize: 13), bold = NSFont.systemFont(ofSize: 13, weight: .semibold), small = NSFont.systemFont(ofSize: 11.5), mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), digits = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let cut: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail; return p }()
    @discardableResult static func say(_ s: String, _ box: NSRect, _ c: NSColor, _ f: NSFont = text, right: Bool = false) -> Double {
        guard box.width > 4, !s.isEmpty else { return 0 }
        let a = NSAttributedString(string: s.count > 400 ? String(s.prefix(400)) : s, attributes: [.font: f, .foregroundColor: c, .paragraphStyle: cut]), z = a.size(), w = min(ceil(z.width), box.width)
        a.draw(with: NSRect(x: right ? box.maxX - w : box.minX, y: box.minY + (box.height - z.height) / 2, width: w, height: z.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return w
    }
    static func symbol(_ n: String, _ box: NSRect, _ c: NSColor, _ size: Double = 13) {
        let c = c.usingColorSpace(.sRGB) ?? c
        guard let i = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium).applying(.init(paletteColors: n.hasSuffix(".fill") ? [c.brightnessComponent < 0.75 ? .white : .black, c] : [c]))) else { return }
        i.draw(in: NSRect(x: box.midX - i.size.width / 2, y: box.midY - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    /// The ground of a chosen row.
    static func ground(_ box: NSRect, _ l: Look) {
        guard l.isChosen else { return }
        l.tint.chosen.withAlphaComponent(l.isActive ? 0.24 : 0.13).setFill()
        NSBezierPath(roundedRect: box.insetBy(dx: 4, dy: 0.5), xRadius: 6, yRadius: 6).fill()
        if l.isActive { l.tint.chosen.withAlphaComponent(0.7).setFill(); NSRect(x: box.minX + 4, y: box.minY + 5, width: 2.5, height: box.height - 10).fill() }
    }
    @discardableResult static func chip(_ s: String, _ at: NSPoint, _ height: Double, _ c: NSColor, _ ink: NSColor, most: Double, filled: Bool) -> Double {
        let f = NSFont.systemFont(ofSize: 10.5, weight: .semibold), w = min(most, ceil((s as NSString).size(withAttributes: [.font: f]).width) + 12)
        guard w > 20 else { return 0 }
        let r = NSRect(x: at.x, y: at.y + (height - 17) / 2, width: w, height: 17), p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        c.withAlphaComponent(filled ? 0.3 : 0.12).setFill(); p.fill()
        c.withAlphaComponent(0.8).setStroke(); p.stroke()
        say(s, r.insetBy(dx: 6, dy: 0), ink, f)
        return w
    }
}
