import NovrinUI

extension Emblem {
    /// The app itself: a line of commits and a branch that comes back to it. Clear at 16 pixels too.
    static let app = Emblem(light: 0xFFC3DE, middle: 0xC0286F, dark: 0x4A0B30, body: square, marks: [
        .init("M88 62v116", stroke: 14), .init("M156 92c0 40-68 22-68 58", stroke: 14), .init("M88 44a18 18 0 1 0 .1 0ZM156 60a18 18 0 1 0 .1 0ZM88 160a18 18 0 1 0 .1 0Z"),
    ])
    static let changes = Emblem(light: 0xB8C8FF, middle: 0x3554D1, dark: 0x141C66, body: folded, marks: [
        .init("M120 74v52M94 100h52", stroke: 14), .init("M94 156h52", stroke: 14),
    ])
    static let history = Emblem(light: 0xB8FFF2, middle: 0x1F9C90, dark: 0x0A4650, body: circle, marks: [
        .init("M120 70v50l34 20", stroke: 14),
    ])
    static let branches = Emblem(light: 0xD8FFC4, middle: 0x3F9A4A, dark: 0x0F3E22, body: diamond, marks: [
        .init("M96 78v84", stroke: 13), .init("M146 96c0 34-50 22-50 50", stroke: 13), .init("M96 62a15 15 0 1 0 .1 0ZM146 72a15 15 0 1 0 .1 0ZM96 150a15 15 0 1 0 .1 0Z"),
    ])
    static let wayBack = Emblem(light: 0xFFE0A8, middle: 0xD26A1D, dark: 0x5A2108, body: dome, marks: [
        .init("M100 82l-28 28 28 28", stroke: 14), .init("M76 110h52c40 0 40 54 0 54h-16", stroke: 14),
    ])
}
enum Section: String, CaseIterable, Identifiable {
    case repositories, changes, history, branches, wayBack, settings
    var id: String { rawValue }
    var title: String { switch self { case .repositories: "Repositories"; case .changes: "Changes"; case .history: "History"; case .branches: "Branches"; case .wayBack: "Way Back"; case .settings: "Settings" } }
    var emblem: Emblem { switch self { case .repositories: .app; case .changes: .changes; case .history: .history; case .branches: .branches; case .wayBack: .wayBack; case .settings: .settings } }
    var palette: Palette { switch self { case .repositories: .pink; case .changes: .indigo; case .history: .teal; case .branches: .green; case .wayBack: .orange; case .settings: .violet } }
}
