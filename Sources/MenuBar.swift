import SwiftUI

/// The drop-down menu of the top bar icon.
struct MenuContent: View {
    @ObservedObject var model: Model
    @ObservedObject var updater: Updater
    let showWindow: () -> Void

    var body: some View {
        Text(model.statusLine)
        Divider()
        Button("Open RepoMark") { showWindow() }
        Button("\(model.changesLabel)…") { showWindow(); model.apply() }.disabled(!model.canApply)
        Button("Check Now") { Task { await model.reload() } }.disabled(model.busy)
        Divider()
        Button("Setup Guide…") { showWindow(); model.openSetup() }.disabled(model.busy)
        Button("Check for Updates") { showWindow(); Task { await updater.check() } }.disabled(updater.checking)
        Divider()
        Button("Quit RepoMark") { NSApp.terminate(nil) }
    }
}

enum MenuIcon {
    static let image: NSImage = {
        let image = NSImage(contentsOf: Bundle.main.url(forResource: "menubar", withExtension: "svg")!)!
        image.isTemplate = true   // macOS colours it for light and dark menu bars
        return image
    }()
}
