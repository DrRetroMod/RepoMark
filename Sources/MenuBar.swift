import AppKit
import Combine

/// The top bar icon and its menu.
@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
    private let model: Model
    private let updater: Updater
    private let openWindow: () -> Void
    private let item: NSStatusItem
    private var watcher: AnyCancellable?

    init(model: Model, updater: Updater, openWindow: @escaping () -> Void) {
        self.model = model
        self.updater = updater
        self.openWindow = openWindow
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        let image = Bundle.main.url(forResource: "menubar", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "bookmark", accessibilityDescription: nil)!
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true   // macOS colours it for light and dark menu bars
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = "RepoMark"
        item.button?.setAccessibilityLabel("RepoMark")

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu

        watcher = model.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.item.button?.title = self.model.waitingForSafari ? "\(self.model.queued.count)" : ""
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, enabled: Bool = true, _ action: Selector? = nil, key: String = "") {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.target = self
            entry.isEnabled = enabled && action != nil
            menu.addItem(entry)
        }
        add(model.needsAccess ? "Needs access to Safari's bookmarks" : model.status)
        if model.waitingForSafari { add("\(model.queued.count) will be added when you quit Safari") }
        menu.addItem(.separator())
        add("Add \(model.toAdd.count) to Safari…", enabled: model.canAdd, #selector(addAll))
        add("Check Now", enabled: !model.busy, #selector(check))
        add("Open RepoMark", #selector(open))
        add("Setup Guide…", enabled: !model.busy, #selector(setup))
        if !updater.status.isEmpty { add(updater.status) }
        add("Check for Updates", enabled: !updater.checking, #selector(update))
        menu.addItem(.separator())
        add("Quit RepoMark", #selector(quit), key: "q")
    }

    @objc private func addAll() { openWindow(); model.add() }
    @objc private func check() { Task { await model.reload() } }
    @objc private func open() { openWindow() }
    @objc private func setup() { openWindow(); model.openSetup() }
    @objc private func update() { openWindow(); Task { await updater.check() } }
    @objc private func quit() { NSApp.terminate(nil) }
}
