import CryptoKit
import Foundation

// Runs against a made-up bookmarks file in a temp folder, never the real one.
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { exit(1) } }

let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }
let file = dir.appendingPathComponent("Bookmarks.plist")

func list(_ title: String, _ id: String, _ kids: [Any]) -> [String: Any] {
    ["WebBookmarkType": "WebBookmarkTypeList", "Title": title, "WebBookmarkUUID": id, "Children": kids]
}
let leaf: [String: Any] = ["WebBookmarkType": "WebBookmarkTypeLeaf", "WebBookmarkUUID": "L",
                           "URLString": "https://github.com/Me/One/", "URIDictionary": ["title": "One"]]
var sample = list("", "Root", [
    ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History", "WebBookmarkUUID": "H"],
    list("BookmarksBar", "BAR", [list("Work", "WORK", [leaf])]),
    list("BookmarksMenu", "MENU", []),
    list("com.apple.ReadingList", "RL", []),
])
sample["Sync"] = ["ServerData": Data([1, 2, 3])]
let original = try PropertyListSerialization.data(fromPropertyList: sample, format: .binary, options: 0)
try original.write(to: file)
if CommandLine.arguments.count > 1 { try original.write(to: URL(fileURLWithPath: CommandLine.arguments[1])) }

let store = BookmarkStore(file: file, backupDir: dir.appendingPathComponent("Backups"))
let links = [Link(title: "One", url: "https://github.com/me/one"), Link(title: "Two", url: "https://github.com/me/two")]

check(try store.folders().map(\.path) == ["Favorites", "Favorites ▸ Work", "Bookmarks Menu"], "lists folders, hides Reading List")
check(try store.add(links, to: .existing(id: "WORK")) == 1, "adds to nested folder, skips existing link")
check(try store.add(links, to: .existing(id: "WORK")) == 0, "second run adds nothing")
check(try store.add(links, to: .newFolder(name: "GitHub")) == 0, "skips links saved in a different folder")
check(try store.folders().allSatisfy { $0.path != "GitHub" }, "makes no empty folder when there is nothing to add")
check(try store.add([Link(title: "Four", url: "https://github.com/me/four"), Link(title: "Four", url: "https://github.com/me/four")], to: .newFolder(name: "GitHub")) == 1, "creates a new folder, no doubles within one batch")
for form in ["http://www.github.com/Me/Four/", "https://github.com/me/four.git", "https://github.com/me/four?tab=readme#top"] {
    check(try store.add([Link(title: "Four", url: form)], to: .existing(id: "BAR")) == 0, "same page: \(form)")
}
check(try store.add([Link(title: "Four2", url: "https://github.com/me/four2")], to: .existing(id: "MENU")) == 1, "similar name is not mistaken for a double")
check(try store.saved()["github.com/me/one"] == "Favorites ▸ Work", "reports which folder a link is in")
let repo = try JSONDecoder().decode(Repo.self, from: Data(#"{"id":1,"name":"AutoPass","full_name":"someone/AutoPass","html_url":"https://github.com/someone/AutoPass","private":false,"fork":true,"archived":true}"#.utf8))
check(repo.link.title == "AutoPass", "bookmark is named after the project only")
check(try store.add([Link(title: "Three", url: "https://github.com/me/three")], to: .newFolder(name: "GitHub")) == 1, "reuses folder of same name")
check(try store.folders().filter { $0.path == "GitHub" }.count == 1, "no duplicate folder")

let after = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! NSDictionary
check((after["Sync"] as? NSDictionary) == (sample["Sync"] as! NSDictionary), "leaves other Safari data alone")
let before = sample["Children"] as! NSArray, kids = after["Children"] as! NSArray
check(kids[0] as! NSObject == before[0] as! NSObject && kids[3] as! NSObject == before[3] as! NSObject, "leaves other items alone")

let backups = try FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("Backups"), includingPropertiesForKeys: nil)
    .sorted { $0.path < $1.path }
check(try Data(contentsOf: backups[0]) == original, "backup matches the original")

do { try store.add([Link(title: "x", url: "https://x")], to: .existing(id: "GONE")); check(false, "missing folder is refused") }
catch BookmarkError.folderMissing { check(true, "missing folder is refused") }
try Data("junk".utf8).write(to: file)
do { try store.add(links, to: .newFolder(name: "GitHub")); check(false, "damaged file is refused") }
catch BookmarkError.unreadable { check(try Data(contentsOf: file) == Data("junk".utf8), "damaged file is refused, untouched") }

check(Selection.deletedInSafari(seenBefore: [1, 2, 3], savedNow: [1], listed: [1, 2, 4]) == [2], "a bookmark deleted in Safari isn't added back")
check(repo.archived, "reads the archived mark")
let wanted = { Selection.wantedByDefault(archived: $0, fork: $1, ownCode: $2) }
check(wanted(false, false, false) && !wanted(true, false, false), "ticks normal repos, not archived ones")
check(!wanted(false, true, false) && wanted(false, true, true) && !wanted(true, true, true), "ticks forks only with your code, and never archived ones")
check(Selection.wantedByDefault(archived: true, fork: true, ownCode: false, leaveOutArchived: false, leaveOutForks: false), "both rules can be switched off")
check(GitHub.signInCode(in: "\n! One-time code (AB12-9XYZ) copied to clipboard\nOpen this URL") == "AB12-9XYZ", "reads the sign-in code")
check(GitHub.signInCode(in: "! First copy your one-time code: AB12-9XYZ\n") == "AB12-9XYZ" && GitHub.signInCode(in: "Open https://github.com/login/device") == nil, "reads the older wording, and no code from other text")
check(GitHub.account(status: 0, out: "someone\n", err: "") == .signedIn("someone"), "signed in")
check(GitHub.account(status: 1024, out: "", err: "To get started with GitHub CLI, please run:  gh auth login") == .signedOut && GitHub.account(status: 256, out: "", err: "gh: Bad credentials (HTTP 401)") == .signedOut, "signed out or expired")
check(GitHub.account(status: 256, out: "", err: "error connecting to api.github.com") == .unreachable, "offline isn't mistaken for signed out")
let talker = try Helper.start("/bin/sh", ["-c", "echo one >&2; sleep 0.3; echo two >&2; exit 3"])
var heard: [String] = []
check(talker.wait { heard.append($0) } >> 8 == 3 && heard.first == "one\n" && heard.last == "one\ntwo\n", "hears a tool's output as it arrives")
check(Selection.newRepos(wanted: [1, 2, 3], known: [1, 2]) == [3], "spots a new repo")
check(Selection.newRepos(wanted: [1, 2], known: nil).isEmpty, "first run doesn't ask about everything")

func item(_ title: String, _ url: String) -> [String: Any] {
    ["WebBookmarkType": "WebBookmarkTypeLeaf", "WebBookmarkUUID": title, "URLString": url, "URIDictionary": ["title": title]]
}
let mixed = list("", "Root", [list("Mix", "MIX", [
    item("zeta", "https://github.com/me/zeta"), list("Sub", "SUB", []), item("Other site", "https://example.com/a/b"),
    item("Beta", "https://github.com/me/Beta"),
])])
try PropertyListSerialization.data(fromPropertyList: mixed, format: .binary, options: 0).write(to: file)
try store.add([Link(title: "alpha", url: "https://github.com/me/alpha"), Link(title: "app10", url: "https://github.com/me/app10"), Link(title: "app9", url: "https://github.com/me/app9")], to: .existing(id: "MIX"))
let mixedAfter = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! NSDictionary
let order = (((mixedAfter["Children"] as! [NSDictionary])[0])["Children"] as! [NSDictionary]).map { ($0["Title"] ?? ($0["URIDictionary"] as! NSDictionary)["title"]) as! String }
check(order == ["alpha", "Sub", "Other site", "app9", "app10", "Beta", "zeta"], "repos A–Z, everything else stays put: \(order)")

// Removing.
let twice = list("", "Root", [
    list("BookmarksBar", "BAR", [item("alpha", "https://github.com/me/alpha"), list("Sub", "SUB", [item("Alpha again", "http://www.github.com/me/Alpha/"), item("alpha2", "https://github.com/me/alpha2")])]),
    item("alpha issues", "https://github.com/me/alpha/issues"),
    list("com.apple.ReadingList", "RL", [item("alpha", "https://github.com/me/alpha")]),
])
try PropertyListSerialization.data(fromPropertyList: twice, format: .binary, options: 0).write(to: file)
let alpha = Link(title: "alpha", url: "https://github.com/me/alpha")
let changed = try store.change(add: [Link(title: "new", url: "https://github.com/me/new")], remove: [alpha], in: .existing(id: "SUB"))
check(changed.added == 1 && changed.removed == 2, "removes every copy of a repo and adds another in one go")
let left = try store.saved()
check(left["github.com/me/alpha"] == nil && left["github.com/me/alpha2"] != nil && left["github.com/me/alpha/issues"] != nil && left["github.com/me/new"] != nil, "keeps similar names and other pages of the repo")
let afterRemoval = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! NSDictionary
check((afterRemoval["Children"] as! [NSDictionary])[2] == (twice["Children"] as! NSArray)[2] as! NSDictionary, "leaves the Reading List alone")
check(try store.change(add: [], remove: [alpha], in: .existing(id: "GONE")) == (0, 0), "removing something that isn't there changes nothing")
check(try store.change(add: [], remove: [Link(title: "", url: "https://github.com/me/new")], in: .existing(id: "GONE")) == (0, 1), "can remove even if the chosen folder is gone")

// When Safari may be closed.
check(SafariGuard.reopenProblem(["AlwaysRestoreSessionAtLaunch": true]) == nil, "fine when Safari reopens its windows")
check(SafariGuard.reopenProblem(["AlwaysRestoreSessionAtLaunch": false]) != nil && SafariGuard.reopenProblem([:]) != nil && SafariGuard.reopenProblem(nil) != nil, "refuses when pages wouldn't come back, or it can't tell")
let downloads = dir.appendingPathComponent("Downloads"), partial = downloads.appendingPathComponent("film.zip.download")
check(SafariGuard.activeDownload(in: downloads) == nil, "missing downloads folder counts as unknown")
try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
try Data().write(to: downloads.appendingPathComponent("done.zip"))
check(SafariGuard.activeDownload(in: downloads) == false, "finished downloads don't block")
try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
try Data([1]).write(to: partial.appendingPathComponent("film.zip"))
check(SafariGuard.activeDownload(in: downloads) == true, "a running download blocks")
check(SafariGuard.activeDownload(in: downloads, now: Date().addingTimeInterval(3600)) == false, "an abandoned download doesn't")
let awake = Process()
awake.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate"); awake.arguments = ["-i", "-t", "5"]
check(SafariGuard.isKeepingMacAwake(getpid()) == false, "an idle app isn't busy")
try awake.run(); Thread.sleep(forTimeInterval: 0.7)
check(SafariGuard.isKeepingMacAwake(awake.processIdentifier) == true, "an app keeping the Mac awake is busy")
awake.terminate()

// Updates.
check(Update.isNewer("v0.0.10-alpha", than: "0.0.9") && !Update.isNewer("v0.0.2-alpha", than: "0.0.2") && !Update.isNewer("v0.0.1", than: "0.0.2"), "compares versions by number")
func release(_ tag: String, _ files: [String], draft: Bool = false) -> String {
    "{\"tag_name\":\"\(tag)\",\"draft\":\(draft),\"assets\":[" + files.map { "{\"name\":\"\($0)\",\"browser_download_url\":\"https://x/\($0)\"}" }.joined(separator: ",") + "]}"
}
let both = ["RepoMark.zip", "RepoMark.zip.sig"]
let feed = try JSONDecoder().decode([Update.Release].self, from: Data(("[" + [release("v0.0.3", both), release("v0.0.12", both), release("v0.0.20", ["RepoMark.zip"]), release("v0.0.30", both, draft: true)].joined(separator: ",") + "]").utf8))
check(Update.newest(feed, than: "0.0.2")?.tag_name == "v0.0.12", "picks the highest signed version, ignoring drafts and unsigned ones")
check(Update.newest(feed, than: "0.0.12") == nil, "nothing to do when up to date")
let zipped = Data("zip".utf8), signer = Curve25519.Signing.PrivateKey()
let goodSignature = Data(try signer.signature(for: zipped).base64EncodedString().utf8)
var trusting = Update(); trusting.publicKey = signer.publicKey.rawRepresentation.base64EncodedString()
func refusal(_ update: Update, _ zip: Data, _ signature: Data) -> String {
    let folder = dir.appendingPathComponent(UUID().uuidString)
    do { _ = try update.unpack(zip, signature: signature, newerThan: "0", into: folder); return "accepted" }
    catch { return (error.localizedDescription) + (FileManager.default.fileExists(atPath: folder.path) ? " [opened]" : "") }
}
check(refusal(trusting, Data("zap".utf8), goodSignature).contains("didn't match") && refusal(Update(), zipped, goodSignature).contains("didn't match") && refusal(trusting, zipped, Data()).contains("didn't match"), "refuses a changed download, another key, or no signature")
check(!refusal(trusting, Data("zap".utf8), goodSignature).contains("[opened]"), "never opens a download it refused")
check(refusal(trusting, zipped, goodSignature).contains("unzipped"), "a genuine signature gets as far as unzipping")
check(!Update().isGenuine(URL(fileURLWithPath: "/System/Applications/Calculator.app")), "another app doesn't count as RepoMark")

// A helper must be responsible for itself, or it would inherit the app's Full Disk Access.
typealias Responsible = @convention(c) (pid_t) -> pid_t
let responsible = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"), to: Responsible.self)
func child() -> pid_t? {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-P", "\(getpid())", "sleep"]
    p.standardOutput = pipe
    try? p.run()
    return pid_t(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}
let plain = Process()
plain.executableURL = URL(fileURLWithPath: "/bin/sleep"); plain.arguments = ["1"]
try plain.run()
check(responsible(plain.processIdentifier) != plain.processIdentifier, "control: a normal child does inherit")
plain.waitUntilExit()
DispatchQueue.global().async { _ = try? Helper.run("/bin/sleep", ["2"]) }
Thread.sleep(forTimeInterval: 0.7)
let pid = child()
check(pid != nil && responsible(pid!) == pid!, "helper tool does not inherit disk access")
print("All passed")
