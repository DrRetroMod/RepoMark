import Foundation

struct Folder: Identifiable, Hashable {
    let id: String      // Safari's own UUID for the folder
    let path: String    // e.g. "Favorites ▸ Work"
}

struct Link {
    let title: String
    let url: String
}

enum Destination {
    case existing(id: String)
    case newFolder(name: String)   // top level; reused if one with that name exists
}

enum BookmarkError: LocalizedError {
    case noAccess, unreadable, folderMissing, changedOnDisk

    var errorDescription: String? {
        switch self {
        case .noAccess: return "macOS is blocking access to Safari's bookmarks."
        case .unreadable: return "Safari's bookmarks file isn't in a format this app understands. Nothing was changed."
        case .folderMissing: return "That Safari folder no longer exists. Pick another one."
        case .changedOnDisk: return "Safari's bookmarks changed while saving. Nothing was written; try again."
        }
    }
}

/// Reads and edits Safari's Bookmarks.plist.
struct BookmarkStore {
    let file: URL
    let backupDir: URL

    private typealias Node = NSMutableDictionary

    func folders() throws -> [Folder] {
        var result: [Folder] = []
        func walk(_ node: Node, _ prefix: String) {
            for child in lists(in: node) {
                guard let id = child["WebBookmarkUUID"] as? String else { continue }
                let path = prefix.isEmpty ? name(child) : "\(prefix) ▸ \(name(child))"
                result.append(Folder(id: id, path: path))
                walk(child, path)
            }
        }
        walk(try load().root, "")
        return result
    }

    /// Every bookmarked address in Safari, with the folder it is in.
    func saved() throws -> [String: String] { saved(in: try load().root) }

    /// Adds links not already bookmarked anywhere in Safari, and returns how many were added.
    @discardableResult
    func add(_ links: [Link], to destination: Destination) throws -> Int {
        try change(add: links, remove: [], in: destination).added
    }

    /// Adds links to the folder and removes others from wherever they are in Safari, in one save.
    func change(add links: [Link], remove: [Link], in destination: Destination) throws -> (added: Int, removed: Int) {
        let (root, original) = try load()
        let removed = removeAll(Set(remove.map { Self.normalise($0.url) }), from: root)
        var folder = find(destination, in: root)
        var seen = Set(saved(in: root).keys)
        let fresh = links.filter { seen.insert(Self.normalise($0.url)).inserted }
        if fresh.isEmpty && removed == 0 { return (0, 0) }
        if !fresh.isEmpty { try insert(fresh, into: &folder, destination, root) }

        let output = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try backUp(original)
        guard try Data(contentsOf: file) == original else { throw BookmarkError.changedOnDisk }
        try output.write(to: file, options: .atomic)
        return (fresh.count, removed)
    }

    private func insert(_ fresh: [Link], into folder: inout Node?, _ destination: Destination, _ root: Node) throws {
        if folder == nil {
            guard case .newFolder(let name) = destination else { throw BookmarkError.folderMissing }
            let made: Node = [
                "WebBookmarkType": "WebBookmarkTypeList",
                "WebBookmarkUUID": UUID().uuidString,
                "Title": name,
                "Children": NSMutableArray(),
            ]
            children(of: root).add(made)
            folder = made
        }
        let target = children(of: folder!)
        for link in fresh {
            target.add([
                "WebBookmarkType": "WebBookmarkTypeLeaf",
                "WebBookmarkUUID": UUID().uuidString,
                "URLString": link.url,
                "URIDictionary": ["title": link.title],
            ] as NSMutableDictionary)
        }
        sortRepos(in: target)
    }

    /// Removes only bookmarks with exactly these addresses. Folders and the Reading List are left alone.
    private func removeAll(_ urls: Set<String>, from node: Node) -> Int {
        guard !urls.isEmpty, let items = node["Children"] as? NSMutableArray else { return 0 }
        let doomed = IndexSet((0..<items.count).filter { index in
            guard let item = items[index] as? NSDictionary, item["WebBookmarkType"] as? String == "WebBookmarkTypeLeaf",
                  let url = item["URLString"] as? String else { return false }
            return urls.contains(Self.normalise(url))
        })
        items.removeObjects(at: doomed)
        return lists(in: node).reduce(doomed.count) { $0 + removeAll(urls, from: $1) }
    }

    /// Treats variations of the same page as equal: http/https, www, capitals, a trailing
    /// slash or ".git", and anything after ? or #.
    static func normalise(_ url: String) -> String {
        var s = url.lowercased()
        if let end = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<end]) }
        for prefix in ["https://", "http://", "www."] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        return s
    }

    // MARK: - Internals

    private func load() throws -> (root: Node, data: Data) {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoPermission { throw BookmarkError.noAccess }
        guard let root = try? PropertyListSerialization.propertyList(
                from: data, options: .mutableContainersAndLeaves, format: nil) as? Node,
              root["WebBookmarkType"] as? String == "WebBookmarkTypeList",
              root["Children"] is NSMutableArray
        else { throw BookmarkError.unreadable }
        return (root, data)
    }

    private func children(of node: Node) -> NSMutableArray {
        if let existing = node["Children"] as? NSMutableArray { return existing }
        let made = NSMutableArray()
        node["Children"] = made
        return made
    }

    private func lists(in node: Node) -> [Node] {
        ((node["Children"] as? NSArray) ?? []).compactMap { $0 as? Node }.filter {
            $0["WebBookmarkType"] as? String == "WebBookmarkTypeList"
                && $0["Title"] as? String != "com.apple.ReadingList"
        }
    }

    private func name(_ node: Node) -> String {
        switch node["Title"] as? String {
        case "BookmarksBar": return "Favorites"
        case "BookmarksMenu": return "Bookmarks Menu"
        case let title?: return title
        case nil: return "Untitled"
        }
    }

    private func find(_ destination: Destination, in root: Node) -> Node? {
        switch destination {
        case .newFolder(let wanted):
            return lists(in: root).first { name($0) == wanted }
        case .existing(let id):
            func search(_ node: Node) -> Node? {
                for child in lists(in: node) {
                    if child["WebBookmarkUUID"] as? String == id { return child }
                    if let hit = search(child) { return hit }
                }
                return nil
            }
            return search(root)
        }
    }

    /// Puts the folder's GitHub repo bookmarks in A–Z order. Anything else in the folder
    /// (subfolders, other sites) keeps its exact position.
    private func sortRepos(in items: NSMutableArray) {
        func title(_ item: NSDictionary) -> String { (item["URIDictionary"] as? NSDictionary)?["title"] as? String ?? "" }
        let slots = (0..<items.count).filter { index in
            guard let url = (items[index] as? NSDictionary)?["URLString"] as? String else { return false }
            let parts = Self.normalise(url).split(separator: "/")
            return parts.count == 3 && parts[0] == "github.com"
        }
        let sorted = slots.map { items[$0] as! NSDictionary }
            .sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
        for (slot, item) in zip(slots, sorted) { items[slot] = item }
    }

    private func saved(in root: Node) -> [String: String] {
        var result: [String: String] = [:]
        func walk(_ node: Node, _ path: String) {
            for case let item as NSDictionary in (node["Children"] as? NSArray) ?? [] {
                if let url = item["URLString"] as? String, result[Self.normalise(url)] == nil {
                    result[Self.normalise(url)] = path.isEmpty ? "Bookmarks" : path
                }
            }
            for child in lists(in: node) { walk(child, path.isEmpty ? name(child) : "\(path) ▸ \(name(child))") }
        }
        walk(root, "")
        return result
    }

    private func backUp(_ data: Data) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd-HHmmss-SSS"
        try data.write(to: backupDir.appendingPathComponent("Bookmarks-\(stamp.string(from: Date())).plist"))
        let old = try fm.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Bookmarks-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .dropFirst(10)
        for url in old { try? fm.removeItem(at: url) }
    }
}

enum Selection {
    /// Whether a repo starts ticked: not archived, and for a fork, only with the user's own code in it.
    /// The user can switch either rule off.
    static func wantedByDefault(archived: Bool, fork: Bool, ownCode: Bool,
                                leaveOutArchived: Bool = true, leaveOutForks: Bool = true) -> Bool {
        !(leaveOutArchived && archived) && !(leaveOutForks && fork && !ownCode)
    }

    /// Wanted repos not offered before. On the very first check everything is new, so nothing is.
    static func newRepos(wanted: Set<Int>, known: Set<Int>?) -> Set<Int> {
        known.map { wanted.subtracting($0) } ?? []
    }


    /// Repos that used to be bookmarked but no longer are, ignoring any not currently listed.
    static func deletedInSafari(seenBefore: Set<Int>, savedNow: Set<Int>, listed: Set<Int>) -> Set<Int> {
        seenBefore.intersection(listed).subtracting(savedNow)
    }
}
