import AppKit
import GitCore
import NovrinKit
import Observation
import SwiftUI

typealias Name = GitCore.Name
typealias State = GitCore.State

/// Everything the window shows, and the only place from which something is done.
@MainActor @Observable final class GitModel {
    /// What was read of a repository in one go.
    struct Seen: Sendable { var repo: Repo, state: State, refs: Refs, points: [Point], unread: Int, programs: Programs, isTrusted: Bool }
    struct Card { var seen: State?, trouble: Trouble? }
    struct Running { let id = UUID(); let title: String, stop: Stop; var words = "", isShown = false }
    struct Message: Identifiable {
        let id = UUID()
        let text: String
        var details = "", isBad = false
        var button: (title: String, go: @MainActor () -> Void)?
    }

    var section = Section.repositories { didSet { if section != oldValue, section == .repositories { readCards() } } }
    var isLight = false
    private(set) var memory: Memory
    private(set) var git: Git?
    private(set) var noGit: Trouble?
    private(set) var cards: [String: Card] = [:]
    /// The opened repository. `seen` is nil while it was never read, or when it cannot be read.
    private(set) var path: String?
    private(set) var seen: Seen?
    private(set) var trouble: Trouble?
    private(set) var isReading = false
    private(set) var version = 0
    private(set) var running: Running? {
        didSet {
            // macOS slows an app down whose window nobody sees. Not while it does what the user asked for
            if running != nil, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "A Git action is running") }
            if running == nil, let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        }
    }
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    private(set) var messages: [Message] = []
    private(set) var log: [Command] = []
    var sheet: Sheet?
    /// A new number puts the cursor into the search field.
    var wantsSearch = 0
    /// Drafts of commit messages, by repository.
    var drafts: [String: String] = [:]
    var amends = false { didSet { if amends != oldValue { amendChanged() } } }
    private var draftBefore = ""
    /// The commit that was the last one when “correct” was ticked.
    private(set) var amending: String?
    let changes = ChangesModel(), history = HistoryModel()
    /// Told each time the repository was read. For the self-test.
    var reads = 0
    /// Readings begun, and the number of the last one that ended.
    private(set) var begun = 0
    private(set) var ended = 0
    /// Something changed while the app was busy.
    private var isMissed = false

    private let store: JSONStore<Memory>, env: [String: String]
    private var canSave = true
    private var offered: [String: String] = [:]
    private var generation = 0
    private var wantsAgain = false
    private var lastEnd = Date.distantPast
    private var lastTook = 0.0
    private var isWaiting = false
    private var isDirty = false
    private var watch: Watch?
    private var watched: [String] = []
    /// Set by the window: whether anybody can see it.
    var isVisible = true { didSet { if isVisible, !oldValue, isDirty { isDirty = false; touched() } } }

    init(folder: AppFolder, env: [String: String] = Git.outside(), places: [String] = Git.places) {
        store = Memory.store(folder)
        self.env = env
        memory = Memory()
        (changes.model, history.model) = (self, self)
        do {
            switch try store.load() {
            case .value(let m): memory = m
            case .missing: break
            case .damaged: messages.append(Message(text: "The app's list of repositories was damaged. It starts with an empty one; the repositories themselves are not touched.", isBad: true))
            }
        } catch {
            // Saving now would replace a list that may be fine
            canSave = false
            messages.append(Message(text: "The app's list of repositories cannot be read. Changes to it are not stored.", details: error.localizedDescription, isBad: true))
        }
        findGit(places)
    }
    func findGit(_ places: [String] = Git.places) {
        do { git = try Git.find(in: places, env: env); noGit = nil } catch { git = nil; noGit = Self.trouble(error) }
    }
    static func trouble(_ e: any Error) -> Trouble { e as? Trouble ?? Trouble("This did not work.", details: e.localizedDescription) }
    func start() { readCards(); if let l = memory.last, memory.known.contains(where: { $0.path == l }) { open(l, goes: false) } }

    // MARK: What the app remembers

    func remember(_ change: (inout Memory) -> Void) {
        var m = memory
        change(&m)
        guard m != memory else { return }
        memory = m
        guard canSave else { return }
        do { try store.save(m) } catch { say(Trouble("The app could not store its own list. It will be as before after the next start.", details: error.localizedDescription)) }
    }
    private func trusted(_ p: String?) -> String? { memory.known.first { $0.path == p }?.trusted }

    // MARK: Messages

    func say(_ s: String) { show(Message(text: s)) }
    func say(_ t: Trouble, _ button: (title: String, go: @MainActor () -> Void)? = nil) {
        if t.kind == .stopped { return show(Message(text: t.text)) }
        show(Message(text: t.text, details: t.details, isBad: true, button: button))
    }
    private func show(_ m: Message) {
        messages.removeAll { !$0.isBad || $0.text == m.text }
        messages.append(m)
        if messages.count > 3 { messages.removeFirst() }
        if !m.isBad { Task { try? await Task.sleep(for: .seconds(6)); dismiss(m.id) } }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: m.text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    func dismissAll() { messages = [] }
    func dismiss(_ id: UUID) { messages.removeAll { $0.id == id } }

    // MARK: The list of repositories

    func add(_ folders: [String]) {
        guard let git else { return }
        Task {
            for f in folders {
                do {
                    let r = try await apart { let r = try Repo(f, git: git); return (r.folder, r.root) }
                    if !memory.known.contains(where: { $0.path == r.0 }) { remember { $0.known.append(.init(path: r.0)) } }
                    if folders.count == 1 { open(r.0) } else { readCard(r.0) }
                } catch {
                    let t = Self.trouble(error)
                    if t.kind == .notRepository, folders.count == 1, Repo.real(f) != nil {
                        sheet = .ask(Ask(title: "“\(Plain.text((f as NSString).lastPathComponent))” is not a repository yet", text: "Git does not look after this folder yet. Shall it start now? Your files stay as they are; a hidden folder “.git” is added.", command: "git init", buttons: [.init("Start a Repository Here", .main) { self.make(f) }]))
                    } else { say(t) }
                }
            }
        }
    }
    func forgetRepository(_ p: String) {
        remember { m in m.known.removeAll { $0.path == p }; if m.last == p { m.last = nil } }
        cards[p] = nil
        if path == p { close() }
    }
    func readCards() { for k in memory.known { readCard(k.path) } }
    private func readCard(_ p: String) {
        guard let git else { return }
        let t = trusted(p)
        Task {
            do {
                let s = try await apart { () -> State in
                    var r = try Repo(p, git: git)
                    let p = try Programs(r)
                    r.use(p.fingerprint == "none" || p.fingerprint == t ? p : nil)
                    return try r.state()
                }
                if memory.known.contains(where: { $0.path == p }) { cards[p] = Card(seen: s) }
            } catch { cards[p] = Card(trouble: Self.trouble(error)) }
        }
    }
    func pickFolder() {
        let p = NSOpenPanel()
        (p.canChooseDirectories, p.canChooseFiles, p.allowsMultipleSelection, p.prompt, p.message) = (true, false, true, "Add", "Choose folders that Git looks after, or a folder where it should start.")
        if p.runModal() == .OK { add(p.urls.map(\.path)) }
    }

    // MARK: Opening and reading

    func open(_ p: String, goes: Bool = true) {
        if path != p {
            guard running == nil else { return NSSound.beep() }
            // What was said about one repository does not stand above another
            if path != nil { messages.removeAll { !$0.isBad || $0.button != nil } }
            close()
            path = p
            remember { $0.last = p }
        }
        if goes { section = .changes }
        read()
    }
    func close() {
        // First, while the path still says whose message it was
        amends = false
        generation += 1
        watch?.end()
        (watch, watched, path, seen, trouble, isReading, wantsAgain) = (nil, [], nil, nil, nil, false, false)
        changes.clear()
        history.clear()
        version += 1
    }
    /// Something in the folder has changed. Read at most once a second, and never for longer than a fifth of the time.
    func touched() {
        guard path != nil else { return }
        guard isVisible else { isDirty = true; return }
        guard !isWaiting else { return }
        isWaiting = true
        let wait = max(0, max(1, lastTook * 4) - Date.now.timeIntervalSince(lastEnd))
        Task { try? await Task.sleep(for: .seconds(wait)); isWaiting = false; if running == nil { read() } else { isMissed = true } }
    }
    private func over() { running = nil; if isMissed { isMissed = false; read() } }
    func read() {
        guard let git, let p = path else { return }
        if isReading { wantsAgain = true; return }
        isReading = true
        wantsAgain = false
        begun += 1
        let number = begun
        let g = generation, t = trusted(p), start = Date.now
        Task {
            var new: Seen?, bad: Trouble?
            do {
                new = try await apart {
                    var r = try Repo(p, git: git)
                    let programs = try Programs(r), ok = programs.fingerprint == "none" || programs.fingerprint == t
                    r.use(ok ? programs : nil)
                    let s = try r.state(), f = try r.refs(), w = WayBack(r).points()
                    return Seen(repo: r, state: s, refs: f, points: w.all, unread: w.unread, programs: programs, isTrusted: ok)
                }
            } catch { bad = Self.trouble(error) }
            guard g == generation else { return }
            (isReading, lastEnd, lastTook) = (false, .now, Date.now.timeIntervalSince(start))
            // What cannot be read is not shown as if it were still so
            (seen, trouble) = (new, bad)
            cards[p] = Card(seen: new?.state, trouble: bad)
            version += 1
            if let new { observe(new.repo) }
            if let new { offerWords(p, new.state.operation) }
            changes.update()
            history.update()
            reads += 1
            ended = number
            if wantsAgain { read() }
        }
    }
    /// Git has words ready for the commit that ends a merge. They stand in the field until somebody writes others, and go with the merge.
    private func offerWords(_ p: String, _ o: GitCore.Operation?) {
        let new = o.map { $0.kind == .merge || $0.kind == .pick || $0.kind == .revert ? $0.message.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("#") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) : "" } ?? ""
        guard new != offered[p] ?? "" else { return }
        if (drafts[p] ?? "") == offered[p] ?? "" { drafts[p] = new }
        offered[p] = new
    }
    private func observe(_ r: Repo) {
        let f = Array(Set([r.folder, r.gitDir, r.commonDir])).sorted()
        guard f != watched else { return }
        watch?.end()
        watched = f
        watch = Watch(f) { [weak self] in self?.touched() }
    }

    // MARK: Doing something

    var isWorking: Bool { running != nil }
    private func begin(_ title: String) -> Running {
        let r = Running(title: title, stop: Stop())
        running = r
        Task { try? await Task.sleep(for: .milliseconds(450)); if running?.id == r.id { running?.isShown = true } }
        return r
    }
    func stopRunning() { running?.stop.now(); running?.words = "Stopping…" }
    private func progress(_ id: UUID) -> @Sendable (String) -> Void { { s in Task { @MainActor in if self.running?.id == id, self.running?.stop.isSet == false { self.running?.words = s } } } }
    private var logger: @Sendable (Command) -> Void { { c in Task { @MainActor in self.log.append(c); if self.log.count > 300 { self.log.removeFirst(self.log.count - 300) } } } }

    /// Runs one action with what the page shows now, or with what it showed when a question was asked (`on`). If the repository brings programs nobody has agreed to, it asks first and goes on after a yes.
    func act(_ title: String, on asked: State? = nil, _ go: @escaping @Sendable (Worker, State) throws -> Outcome?, then: (@MainActor (Outcome?) -> Void)? = nil) {
        guard let s = seen, let p = path, running == nil else { return NSSound.beep() }
        let r = begin(title), known = trusted(p), log = logger, words = progress(r.id), state = asked ?? s.state
        Task {
            var out: Outcome?, bad: Trouble?, asks: Programs?
            do {
                let x: (Outcome?, Programs?) = try await apart {
                    let now = try Programs(s.repo)
                    guard now.fingerprint == "none" || now.fingerprint == known else { return (nil, now) }
                    var w = Worker(s.repo, trusted: now.fingerprint, stop: r.stop)
                    (w.log, w.progress) = (log, words)
                    return (try go(w, state), nil)
                }
                (out, asks) = x
            } catch { bad = Self.trouble(error) }
            if let asks {
                over()
                sheet = .trust(asks, isAgain: known != nil) {
                    self.remember { m in if let n = m.known.firstIndex(where: { $0.path == p }) { m.known[n].trusted = asks.fingerprint } }
                    self.act(title, on: state, go, then: then)
                }
                return
            }
            (running, isMissed) = (nil, false)
            if let bad { failed(bad) } else {
                if let out { say(out.text) }
                if case .conflicts? = out { section = .changes }
                then?(out)
            }
            read()
        }
    }
    /// Looks something up for a question, and then shows it.
    func look<T: Sendable>(_ title: String, _ go: @escaping @Sendable (Repo, State) throws -> T, then: @escaping @MainActor (T) -> Void) {
        guard let s = seen, running == nil else { return NSSound.beep() }
        _ = begin(title)
        Task {
            do { let x = try await apart { try go(s.repo, s.state) }; over(); then(x) } catch { over(); failed(Self.trouble(error)) }
        }
    }
    private func failed(_ t: Trouble) {
        switch t.kind {
        case .noName: sheet = .form(nameForm(because: t.text))
        case .locked:
            if let l = seen?.state.lock { say(t, ("Take the Lock Away…", { [weak self] in self?.askUnlock(l) })) } else { say(t) }
        default: say(t)
        }
    }
    func askUnlock(_ l: Date) {
        sheet = .ask(Ask(title: "Take the lock away?", text: "Git writes a small lock file while it works. This one is from \(when(l)). If a terminal or another program is working in this repository right now, wait for it. If nothing is, the lock was left behind and can go.", command: "rm .git/index.lock", buttons: [.init("Take It Away", .red) { [weak self] in self?.act("Taking the lock away") { w, _ in try w.unlock(l); return .done("The lock is gone.") } }]))
    }

    // MARK: Outside of a repository

    func make(_ folder: String) {
        guard let git, running == nil else { return }
        _ = begin("Starting a repository")
        Task {
            do { let p = try await apart { try Network.make(folder, git: git) }; over(); await own(p) } catch { over(); say(Self.trouble(error)) }
        }
    }
    func clone(_ address: String, _ folder: String) {
        guard let git, running == nil else { return }
        let r = begin("Cloning"), words = progress(r.id)
        Task {
            do { let p = try await apart { try Network.clone(address, to: folder, git: git, stop: r.stop, progress: words) }; over(); await own(p) } catch { over(); say(Self.trouble(error)) }
        }
    }
    /// What the app itself made: the programs in it now come from the user's own templates, not from a stranger. Those of a server in a folder may.
    private func own(_ p: String) async {
        guard let git, let r = try? await apart({ let r = try Repo(p, git: git); let p = try Programs(r); return (r.folder, p.hasServer ? nil : p.fingerprint) }) else { return add([p]) }
        remember { m in m.known.removeAll { $0.path == r.0 }; m.known.append(.init(path: r.0, trusted: r.1)) }
        open(r.0)
    }
    func endTrust() { guard let p = path else { return }; remember { m in if let n = m.known.firstIndex(where: { $0.path == p }) { m.known[n].trusted = nil } }; read() }

    // MARK: The last commit, corrected

    private func amendChanged() {
        guard let p = path else { return }
        if !amends { drafts[p] = draftBefore; (draftBefore, amending) = ("", nil); return }
        draftBefore = drafts[p] ?? ""
        guard let h = seen?.state.head else { amends = false; return }
        amending = h
        look("Reading the last commit", { r, _ in try r.detail(h).message }) { [weak self] m in
            guard let self, self.amends, self.amending == h, self.path == p else { return }
            self.drafts[p] = m.trimmingCharacters(in: .newlines)
        }
    }
}

// MARK: - Sheets

/// A question with everything somebody needs to answer it.
struct Ask {
    enum Kind { case main, red, plain }
    struct Choice { let title: String, kind: Kind, go: @MainActor () -> Void; init(_ t: String, _ k: Kind, _ g: @escaping @MainActor () -> Void) { (title, kind, go) = (t, k, g) } }
    var title: String, text: String
    var warning = "", command = "", heading = "", commits: [Commit] = [], more = 0, names: [String] = []
    var buttons: [Choice]
}
struct Form {
    struct Line { let name: String; var text = "", hint = "", isLong = false }
    var title: String, text: String, lines: [Line], button: String, command: @MainActor ([String]) -> String = { _ in "" }
    var tick: String?, isTicked = false
    /// Says what is wrong with it, or nil.
    var check: @MainActor ([String]) -> String? = { $0.contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } ? "" : nil }
    var go: @MainActor ([String], Bool) -> Void
}
enum Sheet {
    case ask(Ask), form(Form), trust(Programs, isAgain: Bool, go: @MainActor () -> Void), send(Sending), clone, typed(ConflictWork, block: Int?), details(String, String)
}
