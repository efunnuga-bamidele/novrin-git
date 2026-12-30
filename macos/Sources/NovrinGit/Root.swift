import AppKit
import GitCore
import NovrinUI
import SwiftUI

struct RootView: View {
    @Bindable var model: GitModel
    @SwiftUI.State private var width = 1_200.0
    @FocusState private var isSearching: Bool
    private static let sections = Section.allCases.map { AppSection($0.rawValue, $0.title, emblem: $0.emblem, palette: $0.palette, atBottom: $0 == .settings) }
    var body: some View {
        Shell(Self.sections, current: Binding { model.section.rawValue } set: { model.section = Section(rawValue: $0) ?? .repositories }, compact: [.changes, .history].contains(model.section) || width < 1_080) { id in
            VStack(spacing: 10) {
                ForEach(model.messages) { m in MessageBar(model: model, message: m) }
                Group {
                    switch Section(rawValue: id) ?? .repositories {
                    case .repositories: RepositoriesPage(model: model)
                    case .changes: ChangesPage(model: model)
                    case .history: HistoryPage(model: model, isSearching: $isSearching)
                    case .branches: BranchesPage(model: model)
                    case .wayBack: WayBackPage(model: model)
                    case .settings: SettingsPage(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay { if let r = model.running, r.isShown { RunningView(running: r) { model.stopRunning() } } }
        .environment(\.skin, model.isLight ? .light : .dark).environment(\.showsGit, model.memory.showsGit)
        .sheet(isPresented: Binding { model.sheet != nil } set: { if !$0 { model.sheet = nil } }) { if let s = model.sheet { SheetView(model: model, sheet: s).environment(\.skin, model.isLight ? .light : .dark) } }
        .dropDestination(for: URL.self) { u, _ in
            let p = u.filter(\.isFileURL).map { $0.path(percentEncoded: false) }
            guard !p.isEmpty else { return false }
            DispatchQueue.main.async { model.add(p) }
            return true
        }
        .onChange(of: model.wantsSearch) { isSearching = true }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
}
private struct MessageBar: View {
    let model: GitModel, message: GitModel.Message
    @Environment(\.palette) private var palette
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: message.isBad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(message.isBad ? Tone.warning : Color(hex: 0xB6FF9A)).accessibilityHidden(true)
            Text(verbatim: message.text).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let b = message.button { Button(b.title) { model.dismiss(message.id); b.go() }.buttonStyle(.chip) }
            if !message.details.isEmpty { Button("What Git Said") { model.sheet = .details(message.text, message.details) }.buttonStyle(.chip) }
            Button { model.dismiss(message.id) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }.buttonStyle(.chip).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 16).padding(.vertical, 8).background(palette.dark.opacity(0.65), in: .rect(cornerRadius: 12)).padding(.horizontal, 24)
    }
}
/// What is going on, and Stop.
struct RunningView: View {
    let running: GitModel.Running
    let stop: () -> Void
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(spacing: 14) {
            Text(verbatim: running.title + "…").font(.system(size: 17, weight: .semibold))
            ProgressView().controlSize(.small).accessibilityLabel("Working")
            Text(verbatim: running.words.isEmpty ? " " : running.words).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(.white.opacity(0.8)).lineLimit(1).truncationMode(.middle).frame(width: 320)
            Button("Stop", action: stop).buttonStyle(.chip).disabled(running.stop.isSet)
        }
        .padding(28).background(palette.dark.opacity(0.94), in: .rect(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.18))).foregroundStyle(.white).environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.25)).contentShape(.rect)
        .accessibilityElement(children: .contain).accessibilityLabel(running.title)
    }
}
