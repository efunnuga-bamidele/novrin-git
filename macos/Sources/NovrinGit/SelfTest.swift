#if DEBUG
import AppKit
import GitCore
@MainActor enum SelfTest {
    nonisolated static let folder = ProcessInfo.processInfo.environment["NOVRIN_SELFTEST"].flatMap { $0.isEmpty ? nil : Repo.real($0) }
    static func runIfAsked(_ app: AppDelegate) -> Bool { false }
}
#endif
