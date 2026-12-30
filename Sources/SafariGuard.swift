import Foundation
import IOKit.pwr_mgt

/// Decides whether Safari can be closed and reopened without losing the user's place.
/// Anything it can't confirm counts as a reason not to.
enum SafariGuard {
    /// Why Safari shouldn't be closed now, or nil if it's fine.
    static func reasonNotToClose(safariPID: pid_t) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let prefs = NSDictionary(contentsOf: home.appendingPathComponent(
            "Library/Containers/com.apple.Safari/Data/Library/Preferences/com.apple.Safari.plist"))
        if let reason = reopenProblem(prefs) { return reason }

        let folder = (prefs?["DownloadsPath"] as? String).map { NSString(string: $0).expandingTildeInPath }
            ?? home.appendingPathComponent("Downloads").path
        switch activeDownload(in: URL(fileURLWithPath: folder)) {
        case nil: return "RepoMark can't tell whether Safari is downloading something."
        case true?: return "Safari is downloading something."
        case false?: break
        }
        switch isKeepingMacAwake(safariPID) {
        case nil: return "RepoMark can't tell whether Safari is busy."
        case true?: return "Safari is busy, for example playing something, on a call or downloading."
        case false?: return nil
        }
    }

    /// Safari must be set to bring back its windows, or closing it would lose the open pages.
    static func reopenProblem(_ prefs: NSDictionary?) -> String? {
        guard let prefs else { return "RepoMark can't tell whether Safari would reopen your pages." }
        if (prefs["AlwaysRestoreSessionAtLaunch"] as? NSNumber)?.boolValue == true { return nil }
        return "Safari isn't set to reopen your pages. To allow this, open Safari's Settings, choose General, and set “Safari opens with” to “All windows from last session”."
    }

    /// Safari keeps an unfinished download as "name.download". Old, abandoned ones don't count.
    static func activeDownload(in folder: URL, now: Date = Date()) -> Bool? {
        let fm = FileManager.default
        let key: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(key)) else { return nil }
        return items.filter { $0.pathExtension == "download" }.contains { item in
            let inside = (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: Array(key))) ?? []
            return ([item] + inside).contains {
                guard let changed = try? $0.resourceValues(forKeys: key).contentModificationDate else { return true }
                return now.timeIntervalSince(changed) < 10 * 60
            }
        }
    }

    /// Playing media, calls and downloads all make Safari ask macOS to stay awake.
    static func isKeepingMacAwake(_ appPID: pid_t) -> Bool? {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]],
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        // Safari's pages and media run in helper processes; this maps a helper to its app.
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        let responsible = unsafeBitCast(symbol, to: Responsible.self)
        return all.values.joined().contains { assertion in
            // System services such as audio hold it on behalf of the app that is playing.
            ["AssertPID", "AssertionOnBehalfOfPID"].compactMap { (assertion[$0] as? NSNumber)?.int32Value }
                .contains { $0 == appPID || responsible($0) == appPID }
        }
    }
}
