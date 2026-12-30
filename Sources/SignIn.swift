import AppKit

enum Account: Equatable {
    case checking, notInstalled, signedOut, unreachable, signedIn(String)
}

/// Signs in to GitHub through the GitHub CLI: it gives a short code, the user enters it on
/// github.com, and the CLI stores the login. RepoMark never sees a password or token.
@MainActor
final class SignIn: ObservableObject {
    @Published private(set) var account = Account.checking
    @Published private(set) var code: String?
    @Published private(set) var running = false
    @Published private(set) var problem: String?
    private var process: Helper.Running?

    static let page = URL(string: "https://github.com/login/device")!

    func refresh() async { account = await GitHub.account() }

    func start() {
        guard !running else { return }
        problem = nil
        code = nil
        do {
            let started = try GitHub.startSignIn()
            process = started
            running = true
            Task {
                let status = await Task.detached {
                    started.wait { text in
                        if let found = GitHub.signInCode(in: text) { Task { @MainActor in self.show(found) } }
                    }
                }.value
                self.running = false
                self.code = nil
                self.process = nil
                await self.refresh()
                if status != 0, case .signedIn = self.account {} else if status != 0 && !self.cancelled {
                    self.problem = "Sign-in didn't finish. Please try again."
                }
                self.cancelled = false
            }
        } catch { problem = error.localizedDescription }
    }

    private var cancelled = false
    func cancel() { cancelled = running; process?.stop() }

    private func show(_ found: String) { if running && code != found { code = found } }

    func openPage() {
        if let code {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
        }
        NSWorkspace.shared.open(Self.page)
    }
}
