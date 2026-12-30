import SwiftUI

@main
struct RepoMarkApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: delegate.model, updater: delegate.updater, showWindow: delegate.showWindow)
        } label: {
            Image(nsImage: MenuIcon.image).accessibilityLabel("RepoMark")
        }
    }
}

/// Lives in the menu bar; shows in the Dock only while its window is open.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = Model()
    private(set) lazy var updater = Updater(isBusy: { [model] in
        model.busy || model.showSetup || model.signIn.running || NSApp.modalWindow != nil
    })
    private var window: NSWindow?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // One RepoMark is enough: if another copy is running, show that one instead.
        if let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first(where: { $0 != .current && !$0.isTerminated }) {
            other.activate()
            exit(0)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        updater.start()
        let atLogin = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        // Stay out of the way after an update or at login.
        let quiet = atLogin || CommandLine.arguments.contains(Updater.afterUpdate)
        if !quiet || model.showSetup { showWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func windowWillClose(_ notification: Notification) { NSApp.setActivationPolicy(.accessory) }

    func showWindow() {
        if window == nil {
            let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 720),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            made.title = "RepoMark"
            made.contentViewController = NSHostingController(rootView: ContentView(model: model, updater: updater))
            made.setContentSize(NSSize(width: 580, height: 720))
            made.isReleasedWhenClosed = false
            made.delegate = self
            made.center()
            made.setFrameAutosaveName("main")   // remembers size and position
            window = made
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct ContentView: View {
    @ObservedObject var model: Model
    @ObservedObject var updater: Updater
    @State private var search = ""

    private var shown: [Repo] {
        search.isEmpty ? model.repos : model.repos.filter { $0.full_name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.needsAccess { accessBanner }
            Form {
                FolderPicker(model: model)
                Toggle("Add new repos without asking (checks every hour)", isOn: $model.auto)
                IncludeOptions(model: model)
                Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                HStack {
                    Toggle("Update RepoMark automatically (this is \(updater.current))", isOn: $updater.automatic)
                    Button("Check Now") { Task { await updater.check() } }
                        .controlSize(.small).disabled(updater.checking).help("Check for a new version of RepoMark")
                }
                if !updater.status.isEmpty { Text(updater.status).font(.caption).foregroundStyle(.secondary) }
                Picker("Appearance", selection: $model.appearance) {
                    ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .disabled(model.busy)
            .padding()
            Divider()
            HStack {
                TextField("Filter repos", text: $search).textFieldStyle(.roundedBorder)
                Button("Check Now", systemImage: "arrow.clockwise") { Task { await model.reload() } }
                    .disabled(model.busy)
            }
            .padding(.horizontal).padding(.vertical, 8)
            List(shown) { row($0) }
                .overlay { if model.busy && model.repos.isEmpty { ProgressView() } }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text(model.statusLine)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Select All") { model.setTicked(shown, true) }
                    Button("Select None") { model.setTicked(shown.filter { model.savedFolder($0) == nil }, false) }
                        .help("Unticks everything that isn't bookmarked yet")
                    Button("Setup Guide…") { model.openSetup() }.disabled(model.busy)
                    Spacer()
                    Button(model.changesLabel) { model.apply() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canApply)
                }
            }
            .padding()
        }
        .frame(minWidth: 520, minHeight: 560)
        .tint(.orange)
        .sheet(isPresented: $model.showSetup) { SetupView(model: model, signIn: model.signIn).interactiveDismissDisabled() }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }

    private var accessBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Allow access to Safari's bookmarks").font(.headline)
            Text("macOS protects them, so RepoMark needs your permission once.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Set Up Access…") { model.openSetup(at: 1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.yellow.opacity(0.15))
    }

    private func row(_ repo: Repo) -> some View {
        let folder = model.savedFolder(repo)
        return Toggle(isOn: Binding(
            get: { model.isTicked(repo) },
            set: { model.setTicked([repo], $0) })) {
            HStack {
                VStack(alignment: .leading) {
                    Text(repo.name).help(repo.full_name)
                    if let text = repo.description, !text.isEmpty {
                        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if repo.archived { Text("Archived").font(.caption).foregroundStyle(.secondary) }
                if repo.fork { Text(model.hasOwnCode(repo) ? "Fork with your code" : "Fork").font(.caption).foregroundStyle(.secondary) }
                if repo.private { Image(systemName: "lock").foregroundStyle(.secondary).help("Private") }
                if let folder {
                    Text(model.isTicked(repo) ? "In \(folder)" : "Will be removed").font(.caption)
                        .foregroundStyle(model.isTicked(repo) ? Color.secondary : .red).lineLimit(1)
                        .help("Bookmarked in \(folder). Untick to remove it.")
                }
            }
        }
        .disabled(model.busy)
    }
}
