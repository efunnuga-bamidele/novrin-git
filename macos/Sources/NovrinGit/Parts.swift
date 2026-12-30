import AppKit
import GitCore
import NovrinUI
import SwiftUI

/// The colours of the panes. The window around them keeps the family's colours; the panes are paper in light and dark glass in dark.
struct Skin: Equatable {
    let isLight: Bool
    static let light = Skin(isLight: true), dark = Skin(isLight: false)
    var ink: Color { isLight ? Tone.ink : .white }
    var soft: Color { isLight ? Tone.inkSecondary : .white.opacity(0.78) }
    var faint: Color { isLight ? Tone.ink.opacity(0.1) : .white.opacity(0.15) }
    var alarm: Color { isLight ? Color(hex: 0xA84300) : Tone.warning }
    var good: Color { isLight ? Color(hex: 0x23703A) : Color(hex: 0xB6FF9A) }
    func accent(_ p: Palette) -> Color { isLight ? p.main : p.bright }
}
private struct SkinKey: EnvironmentKey { static let defaultValue = Skin.dark }
extension EnvironmentValues { var skin: Skin { get { self[SkinKey.self] } set { self[SkinKey.self] = newValue } } }

struct PaneBack: ViewModifier {
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    func body(content: Self.Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content.foregroundStyle(skin.ink)
            .background { if skin.isLight { shape.fill(Tone.paper) } else { shape.fill(palette.dark.opacity(0.5)).overlay(shape.fill(.white.opacity(0.07))).overlay(shape.strokeBorder(Tone.edge)) } }
            .clipShape(shape)
            .environment(\.colorScheme, skin.isLight ? .light : .dark).tint(skin.accent(palette))
    }
}
struct Pane<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content
    @Environment(\.skin) private var skin
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(verbatim: title).font(.system(size: 13, weight: .medium)).foregroundStyle(skin.soft).accessibilityAddTraits(.isHeader) }
            content
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .topLeading).modifier(PaneBack())
    }
}
struct Note: View {
    let text: String
    @Environment(\.skin) private var skin
    init(_ text: String) { self.text = text }
    var body: some View { Text(verbatim: text).font(.system(size: 12.5)).foregroundStyle(skin.soft).fixedSize(horizontal: false, vertical: true) }
}
struct PaneButton: ViewModifier {
    @Environment(\.skin) private var skin
    func body(content: Self.Content) -> some View { if skin.isLight { content.buttonStyle(PaperButton()) } else { content.buttonStyle(.chip) } }
}
/// The one thing to do next.
struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.palette) private var palette
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).lineLimit(1).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 32)
            .background(configuration.isPressed ? palette.deep : palette.main, in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.35))).opacity(enabled ? 1 : 0.45)
    }
}
/// Something that lasts until it is put right, or is dismissed.
struct Banner: View {
    let text: String
    var dismiss: (() -> Void)?
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.warning).accessibilityHidden(true)
            Text(verbatim: text).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let dismiss { Button("Dismiss", action: dismiss).buttonStyle(.chip) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).background(palette.dark.opacity(0.65), in: .rect(cornerRadius: 12)).padding(.horizontal, 24)
    }
}
struct Hint: View {
    let text: String
    var isBad = true
    @Environment(\.skin) private var skin
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: isBad ? "exclamationmark.triangle.fill" : "info.circle").accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(isBad ? skin.alarm : skin.soft)
    }
}
/// Content whose height depends on its width gets the width told, so that a scroll bar that comes and goes cannot start a loop.
struct SteadyScroll<Content: View>: View {
    var most = Double.infinity, side = 24.0
    @ViewBuilder let content: (Double) -> Content
    var body: some View {
        GeometryReader { g in
            let width = min(most, max(100, g.size.width - 2 * side))
            ScrollView { content(width).frame(width: width).padding(.bottom, 24).frame(width: max(100, g.size.width)) }
        }
    }
}
/// A page's heading and its panes.
struct Scroll<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: Content
    var body: some View {
        SteadyScroll(most: 940) { _ in VStack(spacing: 14) { PageHead(title, note: note).padding(.bottom, 4); content } }
    }
}
struct SettingLine<Control: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let control: Control
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.system(size: 14, weight: .medium))
                if let note { Note(note) }
            }
            Spacer(minLength: 8)
            control
        }
        .frame(minHeight: 34)
    }
}
final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, key: String = "", _ flags: NSEvent.ModifierFlags = .command, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(go), keyEquivalent: key)
        keyEquivalentModifierMask = flags
        target = self
    }
    required init(coder: NSCoder) { fatalError("not from a file") }
    @MainActor func off(_ isOff: Bool) -> ActionItem { isEnabled = !isOff; return self }
    @objc @MainActor private func go() { run() }
}

func bytes(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }
func when(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .shortened) }
func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

/// A button with a picture on it and words for VoiceOver.
struct IconButton: View {
    let name: String, symbol: String
    var isOn = false
    let action: () -> Void
    init(_ name: String, _ symbol: String, isOn: Bool = false, action: @escaping () -> Void) { (self.name, self.symbol, self.isOn, self.action) = (name, symbol, isOn, action) }
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 20).foregroundStyle(isOn ? Tone.warning : .white) }
            .buttonStyle(.chip).help(name).accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
/// Orange is what was taken away, blue what is new. The two stay apart for nearly everybody, and there is always a sign as well.
struct Tint {
    let isLight: Bool
    private func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var ink: NSColor { isLight ? c(0.114, 0.098, 0.188, 1) : .white }
    var soft: NSColor { isLight ? c(0.427, 0.4, 0.502, 1) : c(1, 1, 1, 0.66) }
    var line: NSColor { isLight ? c(0.114, 0.098, 0.188, 0.1) : c(1, 1, 1, 0.13) }
    var left: NSColor { isLight ? c(0.96, 0.55, 0.05, 0.17) : c(1, 0.58, 0.14, 0.22) }
    var leftStrong: NSColor { isLight ? c(0.96, 0.55, 0.05, 0.42) : c(1, 0.58, 0.14, 0.5) }
    var right: NSColor { isLight ? c(0.12, 0.45, 0.95, 0.14) : c(0.35, 0.65, 1, 0.22) }
    var rightStrong: NSColor { isLight ? c(0.12, 0.45, 0.95, 0.32) : c(0.35, 0.65, 1, 0.5) }
    var quiet: NSColor { isLight ? c(0.4, 0.4, 0.45, 0.08) : c(1, 1, 1, 0.07) }
    var gap: NSColor { isLight ? c(0.4, 0.4, 0.45, 0.06) : c(0, 0, 0, 0.14) }
    var chosen: NSColor { isLight ? c(0.33, 0.33, 0.82, 0.95) : c(0.8, 0.85, 1, 0.95) }
    /// For words and signs.
    var leftWord: NSColor { isLight ? c(0.62, 0.29, 0, 1) : c(1, 0.78, 0.5, 1) }
    var rightWord: NSColor { isLight ? c(0.05, 0.3, 0.72, 1) : c(0.66, 0.84, 1, 1) }
    /// The lines of the graph.
    func lane(_ n: Int) -> NSColor { let h = [0.61, 0.08, 0.38, 0.83, 0.52, 0.95, 0.14, 0.72][n % 8]; return NSColor(hue: h, saturation: isLight ? 0.85 : 0.45, brightness: isLight ? 0.68 : 1, alpha: 1) }
}
struct Label2: View {
    let title: String, symbol: String
    var body: some View { HStack(spacing: 6) { Image(systemName: symbol).accessibilityHidden(true); Text(verbatim: title) } }
}
/// A choice between a few, drawn like the family's chips.
struct Switcher<T: Hashable>: View {
    let name: String, all: [(T, String)]
    @Binding var value: T
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 2) {
            ForEach(all, id: \.0) { v, t in
                Button { value = v } label: {
                    Text(verbatim: t).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize().foregroundStyle(.white).padding(.horizontal, 12).frame(height: 26)
                        .background(.white.opacity(v == value ? 0.26 : 0), in: .rect(cornerRadius: 7)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(v == value ? .isSelected : [])
            }
        }
        .padding(2).background(.white.opacity(0.1), in: .rect(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.16)))
        .accessibilityElement(children: .contain).accessibilityLabel(name)
    }
}
/// On or off, drawn like a chip.
struct TickChip: View {
    let title: String
    @Binding var isOn: Bool
    init(_ title: String, isOn: Binding<Bool>) { (self.title, self._isOn) = (title, isOn) }
    var body: some View {
        Button { isOn.toggle() } label: { Label2(title: title, symbol: isOn ? "checkmark.circle.fill" : "circle") }.buttonStyle(.chip).accessibilityLabel(title).accessibilityValue(isOn ? "on" : "off").accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
/// A menu that looks like a chip.
/// A button that opens a menu. Unlike SwiftUI's own it has a full name for VoiceOver, so that ten times "More" can be told apart.
struct MenuButton: View {
    let title: String, name: String
    var isChip = false
    let items: @MainActor () -> [NSMenuItem]
    @SwiftUI.State private var anchor = Anchor.Holder()
    @Environment(\.palette) private var palette
    @Environment(\.skin) private var skin
    init(_ title: String, name: String, isChip: Bool = false, @MenuItems items: @escaping @MainActor () -> [NSMenuItem]) { (self.title, self.name, self.isChip, self.items) = (title, name, isChip, items) }
    #if DEBUG
    /// The self-test answers in place of the open menu, which would hold the app until a click.
    static var asked: ((NSMenu) -> Void)?
    #endif
    var body: some View {
        if isChip { button.buttonStyle(.chip) } else { button.buttonStyle(.plain).foregroundStyle(skin.ink) }
    }
    private var button: some View {
        Button(action: open) { HStack(spacing: 4) { Text(verbatim: title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 260).fixedSize(); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.75) }.font(.system(size: 13, weight: .semibold)).frame(minHeight: isChip ? 0 : 24).contentShape(.rect) }
            .background(Anchor(holder: anchor)).accessibilityLabel(title == name || title == "More" ? name : "\(name), \(title)").accessibilityHint("Opens a menu")
    }
    private func open() {
        let m = NSMenu()
        m.autoenablesItems = false
        items().forEach(m.addItem)
        #if DEBUG
        if let asked = Self.asked { return asked(m) }
        #endif
        guard let v = anchor.view else { return }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: v.isFlipped ? v.bounds.maxY + 5 : -5), in: v)
    }
    private struct Anchor: NSViewRepresentable {
        final class Holder { weak var view: NSView? }
        let holder: Holder
        func makeNSView(context: Context) -> NSView { let v = NSView(); holder.view = v; return v }
        func updateNSView(_ v: NSView, context: Context) { holder.view = v }
    }
}
@resultBuilder enum MenuItems {
    static func buildExpression(_ i: NSMenuItem) -> [NSMenuItem] { [i] }
    static func buildExpression(_ i: [NSMenuItem]) -> [NSMenuItem] { i }
    static func buildBlock(_ i: [NSMenuItem]...) -> [NSMenuItem] { i.flatMap(\.self) }
    static func buildOptional(_ i: [NSMenuItem]?) -> [NSMenuItem] { i ?? [] }
    static func buildEither(first i: [NSMenuItem]) -> [NSMenuItem] { i }
    static func buildEither(second i: [NSMenuItem]) -> [NSMenuItem] { i }
    static func buildArray(_ i: [[NSMenuItem]]) -> [NSMenuItem] { i.flatMap(\.self) }
}

struct RedButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).lineLimit(1).foregroundStyle(.white).padding(.horizontal, 16).frame(height: 32)
            .background(Color(hex: configuration.isPressed ? 0x8E1B1B : 0xB3261E), in: .rect(cornerRadius: 9)).opacity(enabled ? 1 : 0.45)
    }
}
/// The Git word beside a plain name, in small letters. It can be switched off.
private struct WordsKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues { var showsGit: Bool { get { self[WordsKey.self] } set { self[WordsKey.self] = newValue } } }
struct GitLabel: View {
    let title: String, git: String
    @Environment(\.showsGit) private var shows
    init(_ title: String, _ git: String) { (self.title, self.git) = (title, git) }
    var body: some View {
        // In a narrow window the plain name stays and git's word goes
        ViewThatFits(in: .horizontal) {
            if shows, !git.isEmpty { HStack(spacing: 7) { Text(verbatim: title); Text(verbatim: git).font(.system(size: 10.5, weight: .medium, design: .monospaced)).opacity(0.72) }.lineLimit(1).fixedSize() }
            Text(verbatim: title).lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
    }
}
/// The command that a button in a sheet runs.
struct CommandLine2: View {
    let text: String
    @Environment(\.showsGit) private var shows
    @Environment(\.skin) private var skin
    init(_ t: String) { text = t }
    var body: some View { if shows, !text.isEmpty { Text(verbatim: text).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(skin.soft).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).accessibilityLabel("Command: " + text) } }
}
struct Field: View {
    let name: String
    @Binding var text: String
    var hint = ""
    @Environment(\.skin) private var skin
    var body: some View {
        TextField(name, text: $text, prompt: Text(verbatim: hint)).labelsHidden().textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 9).frame(height: 30)
            .background(skin.isLight ? .white : .white.opacity(0.08), in: .rect(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(skin.isLight ? Color(hex: 0xCFC7DE) : .white.opacity(0.25))).accessibilityLabel(name)
    }
}
struct Editor: View {
    let name: String
    @Binding var text: String
    var isMono = false
    @Environment(\.skin) private var skin
    var body: some View {
        TextEditor(text: $text).scrollContentBackground(.hidden).font(.system(size: 13, design: isMono ? .monospaced : .default)).padding(5)
            .background(skin.isLight ? .white : .white.opacity(0.08), in: .rect(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(skin.isLight ? Color(hex: 0xCFC7DE) : .white.opacity(0.25))).accessibilityLabel(name)
    }
}
