import SwiftUI

@main
struct RepoMarkApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Settings { EmptyView() }   // windows and the menu bar icon are managed by AppDelegate
            .commands { CommandGroup(replacing: .appSettings) {} }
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
    private var menuBar: MenuBar?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBar(model: model, updater: updater, openWindow: { [weak self] in self?.showWindow() })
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
                Toggle("Update RepoMark automatically (this is \(updater.current))", isOn: $updater.automatic)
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
                Text(model.waitingForSafari ? "\(model.queued.count) will be added when you quit Safari" : model.status)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Select All") { model.tick(shown, true) }
                    Button("Select None") { model.tick(shown, false) }
                    Button("Setup Guide…") { model.openSetup() }.disabled(model.busy)
                    Spacer()
                    Button("Add \(model.toAdd.count) to Safari") { model.add() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canAdd)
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
        let saved = folder != nil
        return Toggle(isOn: Binding(
            get: { saved || model.isTicked(repo) },
            set: { model.tick([repo], $0) })) {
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
                    Text("In \(folder)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help("Already bookmarked in \(folder)")
                }
            }
        }
        .disabled(saved || model.busy)
    }
}
