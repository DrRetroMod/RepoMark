import AppKit
import ServiceManagement

enum Appearance: String, CaseIterable, Identifiable {
    case auto = "Auto", light = "Light", dark = "Dark"
    var id: String { rawValue }
    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil   // follow the Mac
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
final class Model: ObservableObject {
    static let newFolder = "new"
    static let checkInterval: TimeInterval = 60 * 60

    @Published var repos: [Repo] = []
    @Published var folders: [Folder] = []
    @Published var alreadySaved: [String: String] = [:]   // address → Safari folder
    @Published var needsAccess = false
    @Published var canReadBookmarks = false
    @Published var busy = false
    @Published var waitingForSafari = false
    @Published var status = ""
    @Published var error: String?

    // Everything below is remembered between launches.
    @Published var folderID: String { didSet { defaults.set(folderID, forKey: "folderID"); rememberFolderPath() } }
    @Published var newName: String { didSet { defaults.set(newName, forKey: "newName") } }
    @Published var includeShared: Bool {
        didSet { defaults.set(includeShared, forKey: "includeShared"); Task { await reload(askAboutNew: false) } }
    }
    @Published var leaveOutArchived: Bool { didSet { defaults.set(leaveOutArchived, forKey: "leaveOutArchived"); rulesChanged() } }
    @Published var leaveOutForks: Bool { didSet { defaults.set(leaveOutForks, forKey: "leaveOutForks"); rulesChanged() } }
    @Published var setupStep: Int { didSet { defaults.set(setupStep, forKey: "setupStep") } }
    @Published var showSetup: Bool
    @Published var auto: Bool { didSet { defaults.set(auto, forKey: "auto"); autoApply() } }
    /// Ticks the user has set. Anything not in here follows the defaults, which can change over time.
    @Published private var choices: [Int: Bool] { didSet { save(choices, "choices") } }
    /// Forks, and whether they contain the user's own code.
    @Published private var forkCode: [Int: Bool] { didSet { save(forkCode, "forkCode") } }
    @Published var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance"); NSApp.appearance = appearance.nsAppearance }
    }
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled

    /// Bookmarked repos the user has unticked, to be removed from Safari.
    @Published private var removing: Set<Int> { didSet { defaults.set(Array(removing), forKey: "removing") } }
    private var approvedRemovals: Set<Int> = [] { didSet { defaults.set(Array(approvedRemovals), forKey: "approvedRemovals") } }

    private let defaults = UserDefaults.standard
    private let store: BookmarkStore
    let signIn = SignIn()
    private var lastCheck = Date.distantPast
    private var approved: Set<Int> = [] { didSet { defaults.set(Array(approved), forKey: "approved") } }

    init() {
        folderID = defaults.string(forKey: "folderID") ?? Self.newFolder
        newName = defaults.string(forKey: "newName") ?? "GitHub"
        includeShared = defaults.bool(forKey: "includeShared")
        auto = defaults.bool(forKey: "auto")
        leaveOutArchived = defaults.object(forKey: "leaveOutArchived") as? Bool ?? true
        leaveOutForks = defaults.object(forKey: "leaveOutForks") as? Bool ?? true
        setupStep = min(max(defaults.integer(forKey: "setupStep"), 0), 3)
        showSetup = !defaults.bool(forKey: "setupDone")
        func load(_ key: String) -> [Int: Bool]? {
            (UserDefaults.standard.dictionary(forKey: key) as? [String: Bool]).map {
                Dictionary(uniqueKeysWithValues: $0.compactMap { id, on in Int(id).map { ($0, on) } })
            }
        }
        // Version 1.1 kept one list of unticked repos; the archived ones in it weren't the user's choice.
        let old = Set(defaults.array(forKey: "skipped") as? [Int] ?? [])
            .subtracting(defaults.array(forKey: "seenArchived") as? [Int] ?? [])
        choices = load("choices") ?? Dictionary(uniqueKeysWithValues: old.map { ($0, false) })
        forkCode = load("forkCode") ?? [:]
        removing = Set(defaults.array(forKey: "removing") as? [Int] ?? [])
        appearance = Appearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .auto

        approved = Set(defaults.array(forKey: "approved") as? [Int] ?? [])
        approvedRemovals = Set(defaults.array(forKey: "approvedRemovals") as? [Int] ?? [])

        // The file is fixed on purpose: with Full Disk Access, letting another program
        // choose it would let that program use this app to copy protected files.
        let safari = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari")
        store = BookmarkStore(
            file: safari.appendingPathComponent("Bookmarks.plist"),
            // Inside Safari's folder so macOS protects the backups like the original.
            backupDir: safari.appendingPathComponent("RepoMark Backups"))
    }

    private func save(_ values: [Int: Bool], _ key: String) {
        defaults.set(Dictionary(uniqueKeysWithValues: values.map { (String($0), $1) }), forKey: key)
    }

    func start() {
        save(choices, "choices")
        defaults.removeObject(forKey: "skipped")
        defaults.removeObject(forKey: "seenArchived")
        NSApp.appearance = appearance.nsAppearance
        // Tick every minute rather than hourly so a check isn't missed after the Mac sleeps.
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, Date().timeIntervalSince(self.lastCheck) >= Self.checkInterval else { return }
                await self.reload(quietly: true)
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.apple.Safari" else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))   // let Safari finish saving
                self?.autoApply()
            }
        }
        Task { await reload() }
    }

    // MARK: - What to add

    var destination: Destination {
        folderID == Self.newFolder ? .newFolder(name: trimmedName) : .existing(id: folderID)
    }
    private var trimmedName: String { newName.trimmingCharacters(in: .whitespaces) }

    func savedFolder(_ repo: Repo) -> String? { alreadySaved[BookmarkStore.normalise(repo.html_url)] }
    func hasOwnCode(_ repo: Repo) -> Bool { forkCode[repo.id] ?? false }
    private func wantedByDefault(_ repo: Repo) -> Bool {
        Selection.wantedByDefault(archived: repo.archived, fork: repo.fork, ownCode: hasOwnCode(repo),
                                  leaveOutArchived: leaveOutArchived, leaveOutForks: leaveOutForks)
    }
    func isTicked(_ repo: Repo) -> Bool {
        savedFolder(repo) != nil ? !removing.contains(repo.id) : choices[repo.id] ?? wantedByDefault(repo)
    }
    /// Unticking a bookmarked repo marks it for removal; nothing changes in Safari until the user confirms.
    func setTicked(_ repos: [Repo], _ on: Bool) {
        let saved = Set(repos.filter { savedFolder($0) != nil }.map(\.id))
        if on { removing.subtract(saved); approvedRemovals.subtract(saved) } else { removing.formUnion(saved) }
        tick(repos.filter { !saved.contains($0.id) }, on)
    }
    private func tick(_ repos: [Repo], _ on: Bool) {
        choices.merge(repos.map { ($0.id, on) }) { _, new in new }
    }
    var toAdd: [Repo] { repos.filter { isTicked($0) && savedFolder($0) == nil } }
    /// Added without a further question: everything ticked in automatic mode, otherwise what the user said yes to.
    var queued: [Repo] { auto ? toAdd : toAdd.filter { approved.contains($0.id) } }
    var toRemove: [Repo] { repos.filter { removing.contains($0.id) && savedFolder($0) != nil } }
    /// Removals the user has already confirmed, waiting for Safari to quit.
    private var queuedRemovals: [Repo] { toRemove.filter { approvedRemovals.contains($0.id) } }
    var canApply: Bool {
        !busy && !needsAccess && (!toAdd.isEmpty && hasDestination || !toRemove.isEmpty)
    }
    var changesLabel: String { Self.describe(add: toAdd.count, remove: toRemove.count) }
    static func describe(add: Int, remove: Int) -> String {
        remove == 0 ? "Add \(add) to Safari" : add == 0 ? "Remove \(remove) from Safari" : "Add \(add), Remove \(remove)"
    }
    var statusLine: String {
        if needsAccess { return "Needs access to Safari's bookmarks" }
        guard waitingForSafari else { return status }
        let count = queued.count + queuedRemovals.count
        return "\(count) change\(count == 1 ? "" : "s") will be made when you quit Safari"
    }
    var hasDestination: Bool { folderID != Self.newFolder || !trimmedName.isEmpty }

    // MARK: - Setup guide

    func openSetup(at step: Int = 0) { setupStep = step; showSetup = true }

    func closeSetup(finished: Bool) {
        if finished { defaults.set(true, forKey: "setupDone"); setupStep = 0 }
        showSetup = false
        Task { await reload() }
    }

    func openAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!)
    }
    func showInFinder() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }

    func relaunch() {
        if (try? Helper.reopenAfterQuit(Bundle.main.bundleURL)) != nil { NSApp.terminate(nil) }
    }

    /// Repos that become ticked because the user changed a rule aren't new, so don't ask about them.
    private func rulesChanged() {
        if !repos.isEmpty && !needsAccess { handleNew(ask: false) }
        autoApply()
    }

    // MARK: - Checking

    /// Background checks are quiet: problems go in the status line instead of an alert.
    func reload(quietly: Bool = false, askAboutNew: Bool = true) async {
        guard !busy else { return }
        busy = true
        lastCheck = Date()
        var fetched = false
        status = "Checking GitHub…"
        do {
            let found = try await GitHub.repos(includeShared: includeShared)
            // Checked every time, since pushing to a fork or merging it upstream changes the answer.
            // If a fork can't be checked, the last known answer stands.
            let checked = await GitHub.forksWithOwnCode(found.filter(\.fork))
            forkCode.merge(checked) { _, new in new }
            repos = found
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            fetched = true
            status = "\(repos.count) repos, checked \(Date().formatted(date: .omitted, time: .shortened))"
        } catch {
            await signIn.refresh()
            switch signIn.account {
            case .signedOut, .notInstalled:
                status = "Not signed in to GitHub"
                if !quietly { openSetup(at: 0) }
            default:
                status = "Couldn't reach GitHub"
                if !quietly && !showSetup { self.error = error.localizedDescription }
            }
        }
        loadFolders(quietly: quietly)
        busy = false
        if fetched && !needsAccess && !showSetup { handleNew(ask: askAboutNew) }
        autoApply()
    }

    /// Asks about repos that have appeared since the last check.
    private func handleNew(ask: Bool) {
        let wanted = Set(repos.filter(wantedByDefault).map(\.id))
        let unwanted = Set(repos.map(\.id)).subtracting(wanted)
        let known = (defaults.array(forKey: "known") as? [Int]).map(Set.init)
        let fresh = Selection.newRepos(wanted: wanted, known: known)
        let new = toAdd.filter { fresh.contains($0.id) }
        if ask && !auto && !new.isEmpty { askAbout(new) }
        // Saved only after the answer, so quitting mid-question means being asked again.
        // Unwanted ones are left out, so a fork is offered once it gains the user's code.
        defaults.set(Array(wanted.union(known ?? []).subtracting(unwanted)), forKey: "known")
    }

    private func askAbout(_ new: [Repo]) {
        ask(new.count == 1 ? "Bookmark your new repo “\(new[0].name)”?" : "Bookmark your \(new.count) new repos?",
            add: new, no: "Don't Add") { self.tick(new, false) }
    }

    /// Offers to make the changes now, or when Safari is next quit. Only offers to close Safari when that is safe.
    private func ask(_ question: String, add: [Repo], remove: [Repo] = [], no: String, onNo: @escaping () -> Void) {
        func names(_ repos: [Repo]) -> String {
            repos.prefix(8).map(\.name).joined(separator: ", ") + (repos.count > 8 ? " and \(repos.count - 8) more" : "")
        }
        var text: [String] = []
        if !add.isEmpty {
            text.append("Add to \(folders.first { $0.id == folderID }?.path ?? trimmedName): \(names(add))")
        }
        if !remove.isEmpty {
            text.append("Remove from Safari, in every folder they're in: \(names(remove)). The repos themselves stay on GitHub.")
        }
        let verb = remove.isEmpty ? "Add" : add.isEmpty ? "Remove" : "Update"

        var choices: [(title: String, action: () -> Void)] = []
        let now = { _ = Task { await self.write(add: add, remove: remove, mayCloseSafari: true) } }
        if let safari {
            if let reason = SafariGuard.reasonNotToClose(safariPID: safari.processIdentifier) {
                text.append("Safari has to be closed for this, and now isn't a good time. \(reason)")
            } else {
                text.append("Safari has to be closed for this. Doing it now closes Safari and reopens it with the same pages. Private windows and anything half-typed on a page may be lost.")
                choices.append(("Close Safari and \(verb) Now", now))
            }
            choices.append(("\(verb) When I Quit Safari", {
                self.approved.formUnion(add.map(\.id))
                self.approvedRemovals.formUnion(remove.map(\.id))
                self.autoApply()
            }))
        } else {
            choices.append((verb, now))
        }
        choices.append((no, onNo))

        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = text.joined(separator: "\n\n")
        for choice in choices { alert.addButton(withTitle: choice.title) }
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        let picked = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if choices.indices.contains(picked) { choices[picked].action() }
    }

    func loadFolders(quietly: Bool = false) {
        canReadBookmarks = false
        do {
            folders = try store.folders()
            alreadySaved = try store.saved()
            needsAccess = false
            canReadBookmarks = true
        } catch BookmarkError.noAccess {
            needsAccess = true
            return
        } catch {
            if quietly { status = "Couldn't read Safari's bookmarks" } else { self.error = error.localizedDescription }
            return
        }
        if folderID != Self.newFolder && !folders.contains(where: { $0.id == folderID }) {
            // Syncing can give a folder a new ID, so look for the same place by name.
            if let same = folders.first(where: { $0.path == defaults.string(forKey: "folderPath") }) {
                folderID = same.id
            } else {
                auto = false   // don't auto-add somewhere the user didn't choose
                folderID = Self.newFolder
            }
        }
        rememberFolderPath()

        // If a bookmark was deleted in Safari, untick it so it isn't added straight back.
        let before = Set(defaults.array(forKey: "seenSaved") as? [Int] ?? [])
        let now = Set(repos.filter { savedFolder($0) != nil }.map(\.id))
        let deleted = Selection.deletedInSafari(seenBefore: before, savedNow: now, listed: Set(repos.map(\.id)))
        if !deleted.isEmpty { tick(repos.filter { deleted.contains($0.id) }, false) }
        defaults.set(Array(before.union(now).subtracting(deleted)), forKey: "seenSaved")
    }

    private func rememberFolderPath() {
        if let path = folders.first(where: { $0.id == folderID })?.path { defaults.set(path, forKey: "folderPath") }
    }

    // MARK: - Adding

    private var safari: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first
    }

    /// Makes changes already agreed to, but never closes Safari: if it is open, waits until the user quits it.
    private func autoApply() {
        let add = hasDestination ? queued : [], remove = queuedRemovals
        guard !showSetup, !busy, !needsAccess, !(add.isEmpty && remove.isEmpty) else { waitingForSafari = false; return }
        waitingForSafari = safari != nil
        if !waitingForSafari { Task { await write(add: add, remove: remove, mayCloseSafari: false) } }
    }

    /// The main button.
    func apply() {
        let add = hasDestination ? toAdd : [], remove = toRemove
        if add.isEmpty && remove.isEmpty { return }
        if safari == nil && remove.isEmpty { Task { await write(add: add, remove: [], mayCloseSafari: false) }; return }
        ask(Self.describe(add: add.count, remove: remove.count) + "?", add: add, remove: remove, no: "Cancel") {}
    }

    private func write(add: [Repo], remove: [Repo], mayCloseSafari: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        var reopen = false
        if let app = safari {
            guard mayCloseSafari else { waitingForSafari = true; return }
            // Look again: something may have started since the question was asked.
            if let reason = SafariGuard.reasonNotToClose(safariPID: app.processIdentifier) {
                error = "Safari was left open and nothing was changed. " + reason
                return
            }
            status = "Closing Safari…"
            app.terminate()
            for _ in 0..<50 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(200)) }
            guard app.isTerminated else {
                status = ""
                error = "Safari didn't want to close, so nothing was changed. It may be asking you about something."
                return
            }
            reopen = true
        }
        do {
            let done = try store.change(add: add.map(\.link), remove: remove.map(\.link), in: destination)
            status = [done.added > 0 || done.removed == 0 ? "Added \(done.added)" : nil,
                      done.removed > 0 ? "Removed \(done.removed)" : nil].compactMap { $0 }.joined(separator: ", ")
            waitingForSafari = false
            approved.subtract(add.map(\.id))
            let gone = remove.map(\.id)
            removing.subtract(gone)
            approvedRemovals.subtract(gone)
            tick(remove, false)   // so they aren't added straight back
        } catch {
            status = "Nothing was changed"
            if mayCloseSafari || !auto { self.error = error.localizedDescription }
        }
        loadFolders(quietly: true)
        // Once created, keep pointing at that exact folder even if it is renamed.
        if folderID == Self.newFolder, let made = folders.first(where: { $0.path == trimmedName }) {
            folderID = made.id
        }
        if reopen, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    func setOpenAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { self.error = "Couldn't change the login setting: \(error.localizedDescription)" }
        openAtLogin = SMAppService.mainApp.status == .enabled
        if on && SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
