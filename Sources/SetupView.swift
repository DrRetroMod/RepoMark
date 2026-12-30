import SwiftUI

/// The step-by-step guide. Opens by itself the first time, and from "Setup Guide" after that.
struct SetupView: View {
    @ObservedObject var model: Model
    @ObservedObject var signIn: SignIn

    private let titles = ["Connect GitHub", "Allow Safari's bookmarks", "Choose a Safari folder", "Choose what to include"]

    private var stepDone: Bool {
        switch model.setupStep {
        case 0: if case .signedIn = signIn.account { return true } else { return false }
        case 1: return model.canReadBookmarks
        case 2: return model.hasDestination
        default: return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading) {
                    Text("Step \(model.setupStep + 1) of \(titles.count)").font(.caption).foregroundStyle(.secondary)
                    Text(titles[model.setupStep]).font(.title2.bold())
                }
            }
            Divider()
            Group {
                switch model.setupStep {
                case 0: gitHub
                case 1: access
                case 2: folder
                default: include
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                Button("Finish Later") { signIn.cancel(); model.closeSetup(finished: false) }.keyboardShortcut(.cancelAction)
                Spacer()
                if model.setupStep > 0 { Button("Back") { model.setupStep -= 1 } }
                if model.setupStep < titles.count - 1 {
                    Button("Continue") { model.setupStep += 1 }.keyboardShortcut(.defaultAction).disabled(!stepDone)
                } else {
                    Button("Finish") { model.closeSetup(finished: true) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 480, height: 420)
        .tint(.orange)
        .task { await signIn.refresh() }
        .task(id: model.setupStep) {
            // Notice when access is switched on in Settings.
            while model.setupStep == 1 && !Task.isCancelled {
                model.loadFolders(quietly: true)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func done(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
    }

    @ViewBuilder private var gitHub: some View {
        VStack(alignment: .leading, spacing: 12) {
            if signIn.running {
                if let code = signIn.code {
                    Text("Enter this code on GitHub, then approve the request:")
                    Text(code).font(.system(size: 30, weight: .bold, design: .monospaced)).textSelection(.enabled)
                    Button("Copy Code and Open GitHub") { signIn.openPage() }.buttonStyle(.borderedProminent)
                    HStack { ProgressView().controlSize(.small); Text("Waiting for you to approve…").foregroundStyle(.secondary) }
                } else {
                    HStack { ProgressView().controlSize(.small); Text("Getting a code from GitHub…") }
                }
                Button("Cancel Sign-In") { signIn.cancel() }
            } else {
                switch signIn.account {
                case .checking:
                    HStack { ProgressView().controlSize(.small); Text("Checking your GitHub login…") }
                case .signedIn(let name):
                    done("Signed in as \(name)")
                    Text("RepoMark uses this login to list your repos. There's nothing else to do here.").foregroundStyle(.secondary)
                case .signedOut:
                    Text("Sign in so RepoMark can see your repos, including private ones. You sign in on GitHub's own website, so RepoMark never sees your password.")
                    Text("GitHub will name the app asking as “GitHub CLI”. It asks for wide access to your account; RepoMark only reads your repo list and your forks.")
                        .foregroundStyle(.secondary)
                    Button("Sign In to GitHub") { signIn.start() }.buttonStyle(.borderedProminent)
                case .notInstalled:
                    Text("RepoMark connects through GitHub's free command-line tool, which isn't on this Mac yet. Install it with Homebrew (brew install gh), then check again.")
                    HStack {
                        Button("Open GitHub CLI Website") { NSWorkspace.shared.open(URL(string: "https://cli.github.com")!) }
                        Button("Check Again") { Task { await signIn.refresh() } }
                    }
                case .unreachable:
                    Text("RepoMark can't reach GitHub right now. Check your internet connection.")
                    Button("Check Again") { Task { await signIn.refresh() } }
                }
                if let problem = signIn.problem { Text(problem).foregroundStyle(.red) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var access: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.needsAccess {
                Text("macOS protects Safari's bookmarks, so you need to allow RepoMark once:")
                Text("1. Click Open Settings.\n2. Turn on RepoMark under Full Disk Access. If it isn't listed, click + and choose it.\n3. If macOS offers Quit & Reopen, accept. Otherwise click Reopen RepoMark.")
                HStack {
                    Button("Open Settings") { model.openAccessSettings() }.buttonStyle(.borderedProminent)
                    Button("Show App in Finder") { model.showInFinder() }
                    Button("Reopen RepoMark") { model.relaunch() }
                }
                Text("macOS has no bookmarks-only option. RepoMark uses this for Safari's bookmarks and its reopen setting, and to see whether a download is running.")
                    .foregroundStyle(.secondary)
            } else if model.canReadBookmarks {
                done("RepoMark can read Safari's bookmarks")
            } else {
                Text("RepoMark can't find Safari's bookmarks. Open Safari, add any bookmark, then come back here.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var folder: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Where should your repos go?")
            Form { FolderPicker(model: model) }
            Text("RepoMark keeps the repos in this folder in A–Z order. Repos already bookmarked anywhere in Safari are skipped.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var include: some View {
        VStack(alignment: .leading, spacing: 10) {
            IncludeOptions(model: model)
            Divider()
            Picker("When I make a new repo", selection: $model.auto) {
                Text("Ask me").tag(false)
                Text("Add it without asking").tag(true)
            }
            .pickerStyle(.radioGroup)
            Toggle("Open RepoMark at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
            Text("You can still tick or untick any repo yourself. “Without asking” adds every ticked repo, and waits until you quit Safari.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct FolderPicker: View {
    @ObservedObject var model: Model
    var body: some View {
        Picker("Safari folder", selection: $model.folderID) {
            Text("New folder…").tag(Model.newFolder)
            Divider()
            ForEach(model.folders) { Text($0.path).tag($0.id) }
        }
        if model.folderID == Model.newFolder { TextField("Folder name", text: $model.newName) }
    }
}

struct IncludeOptions: View {
    @ObservedObject var model: Model
    var body: some View {
        Toggle("Leave out archived repos", isOn: $model.leaveOutArchived)
        Toggle("Leave out forks without my own code", isOn: $model.leaveOutForks)
        Toggle("Include repos shared with me and from my organizations", isOn: $model.includeShared)
    }
}
