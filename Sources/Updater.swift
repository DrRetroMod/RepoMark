import AppKit

/// Keeps RepoMark up to date from its GitHub releases: checks every hour, then swaps itself and restarts.
@MainActor
final class Updater: ObservableObject {
    @Published private(set) var status = ""
    @Published private(set) var checking = false
    @Published var automatic = UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "autoUpdate")
            if automatic { Task { await check(quietly: true) } }
        }
    }

    static let afterUpdate = "--after-update"
    static let feed = URL(string: "https://api.github.com/repos/DrRetroMod/RepoMark/releases?per_page=20")!
    let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private let update = Update()
    private var ready: URL?
    private var lastCheck = Date.distantPast
    /// True while the user is in the middle of something a restart would interrupt.
    private let isBusy: () -> Bool

    init(isBusy: @escaping () -> Bool) { self.isBusy = isBusy }

    func start() {
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.automatic else { return }
                if self.ready != nil { self.install() }
                else if Date().timeIntervalSince(self.lastCheck) >= 3600 { await self.check(quietly: true) }
            }
        }
        if automatic { Task { await check(quietly: true) } }
    }

    func check(quietly: Bool = false) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        lastCheck = Date()
        if !quietly { status = "Checking for updates…" }
        do {
            let releases = try JSONDecoder().decode([Update.Release].self, from: try await fetch(Self.feed))
            guard let release = Update.newest(releases, than: current),
                  let zipURL = release.asset("RepoMark.zip"), let sigURL = release.asset("RepoMark.zip.sig") else {
                status = quietly ? "" : "RepoMark \(current) is the latest version"
                return
            }
            status = "Downloading \(release.tag_name)…"
            let zip = try await fetch(zipURL), signature = try await fetch(sigURL)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RepoMark-update-\(UUID().uuidString)")
            let update = update, current = current
            ready = try await Task.detached {
                do { return try update.unpack(zip, signature: signature, newerThan: current, into: folder) }
                catch { try? FileManager.default.removeItem(at: folder); throw error }
            }.value
            status = "\(release.tag_name) will install in a moment"
            install()
        } catch let problem as UpdateProblem {
            status = problem.errorDescription ?? ""
        } catch {
            status = quietly ? "" : "Couldn't check for updates"
        }
    }

    private func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("RepoMark-Updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private func install() {
        guard let new = ready, !isBusy() else { return }   // tried again every few seconds
        let here = Bundle.main.bundleURL
        guard here.pathExtension == "app", FileManager.default.isWritableFile(atPath: here.deletingLastPathComponent().path) else {
            ready = nil
            status = "Move RepoMark to your Applications folder so it can update itself"
            return
        }
        ready = nil
        do {
            _ = try FileManager.default.replaceItemAt(here, withItemAt: new, options: .usingNewMetadataOnly)
            try? FileManager.default.removeItem(at: new.deletingLastPathComponent())
            // Opens the new copy once this one has quit.
            _ = try Helper.start("/bin/sh", ["-c",
                "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open -n -g \"$2\" --args \"$3\"",
                "repomark-restart", String(getpid()), here.path, Self.afterUpdate])
            NSApp.terminate(nil)
        } catch { status = "Couldn't install the update: \(error.localizedDescription)" }
    }
}
