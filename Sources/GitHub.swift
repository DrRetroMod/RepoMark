import Foundation

struct Repo: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let full_name: String
    let html_url: String
    let description: String?
    let `private`: Bool
    let fork: Bool
    let archived: Bool

    /// Named after the project only, not "owner/project".
    var link: Link { Link(title: name, url: html_url) }
}

struct GitHubError: LocalizedError {
    let errorDescription: String?
}

/// Uses the GitHub CLI's existing login, so this app never handles a token.
enum GitHub {
    static func repos(includeShared: Bool) async throws -> [Repo] {
        try await Task.detached { try fetch(includeShared: includeShared) }.value
    }

    /// For each fork, whether any of its branches has commits by the user that the original lacks.
    /// Forks that couldn't be checked are left out.
    static func forksWithOwnCode(_ forks: [Repo]) async -> [Int: Bool] {
        guard !forks.isEmpty,
              let me = try? await Task.detached(operation: { try lines(["user", "--jq", ".login"]).first }).value
        else { return [:] }
        var result: [Int: Bool] = [:]
        await withTaskGroup(of: (Int, Bool?).self) { group in
            var waiting = forks[...]
            func startNext() {
                guard let fork = waiting.popFirst() else { return }
                group.addTask { (fork.id, try? hasOwnCode(fork, me: me)) }
            }
            for _ in 0..<4 { startNext() }   // at most four at once
            for await (id, own) in group {
                if let own { result[id] = own }
                startNext()
            }
        }
        return result
    }

    private static func hasOwnCode(_ fork: Repo, me: String) throws -> Bool {
        let parent = try lines(["repos/\(fork.full_name)", "--jq",
                                ".parent | .full_name, .owner.login, .default_branch"])
        guard parent.count == 3, parent[0] != "null" else {
            throw GitHubError(errorDescription: "The original of \(fork.name) isn't available.")
        }
        func branches(_ repo: String) throws -> [(name: String, commit: String)] {
            try lines(["--paginate", "repos/\(repo)/branches?per_page=100", "--jq", ".[] | .commit.sha + \" \" + .name"])
                .map { (String($0.dropFirst(41)), String($0.prefix(40))) }
        }
        let original = try branches(parent[0])
        let originalNames = Set(original.map(\.name)), originalCommits = Set(original.map(\.commit))
        // Skip untouched branches, and look at ones the original doesn't have first.
        let changed = try branches(fork.full_name).filter { !originalCommits.contains($0.commit) }
        let ordered = changed.filter { !originalNames.contains($0.name) } + changed.filter { originalNames.contains($0.name) }
        for branch in ordered.prefix(40) {
            let base = originalNames.contains(branch.name) ? branch.name : parent[2]
            let authors = try lines(["--paginate",
                "repos/\(fork.full_name)/compare/\(parent[1]):\(escape(base))...\(escape(branch.name))?per_page=100",
                "--jq", ".commits[].author.login // empty"])
            if authors.contains(where: { $0.caseInsensitiveCompare(me) == .orderedSame }) { return true }
        }
        return false
    }

    private static func escape(_ branch: String) -> String {
        branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~/"))) ?? branch
    }

    private static func lines(_ arguments: [String]) throws -> [String] {
        String(decoding: try api(arguments), as: UTF8.self).split(separator: "\n").map(String.init)
    }

    private static func fetch(includeShared: Bool) throws -> [Repo] {
        let affiliation = includeShared ? "owner,collaborator,organization_member" : "owner"
        let data = try api(["--paginate", "--slurp", "user/repos?per_page=100&sort=full_name&affiliation=\(affiliation)"])
        return try JSONDecoder().decode([[Repo]].self, from: data).flatMap { $0 }
            .filter { $0.html_url.hasPrefix("https://github.com/") }   // only ever bookmark GitHub pages
    }

    private static var tool: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile(atPath:))
    }

    static func account() async -> Account {
        await Task.detached {
            guard let tool else { return .notInstalled }
            guard let result = try? Helper.run(tool, ["api", "--hostname", "github.com", "user", "--jq", ".login"]) else { return .unreachable }
            return account(status: result.status, out: String(decoding: result.out, as: UTF8.self),
                           err: String(decoding: result.err, as: UTF8.self))
        }.value
    }

    static func account(status: Int32, out: String, err: String) -> Account {
        let name = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 0 && !name.isEmpty { return .signedIn(name) }
        return err.contains("gh auth login") || err.contains("HTTP 401") ? .signedOut : .unreachable
    }

    static func startSignIn() throws -> Helper.Running {
        guard let tool else { throw GitHubError(errorDescription: "The GitHub CLI isn't installed.") }
        return try Helper.start(tool, ["auth", "login", "--hostname", "github.com", "--git-protocol", "https", "--skip-ssh-key", "--web"])
    }

    /// Finds the one-time code, such as "ABCD-1234", in what the GitHub CLI prints.
    static func signInCode(in text: String) -> String? {
        text.range(of: "\\b[A-Z0-9]{4}-[A-Z0-9]{4}\\b", options: .regularExpression).map { String(text[$0]) }
    }

    /// Read-only requests to GitHub through the GitHub CLI.
    private static func api(_ arguments: [String]) throws -> Data {
        guard let gh = tool else { throw GitHubError(errorDescription: "The GitHub CLI isn't installed. Run “brew install gh”, then “gh auth login”.") }
        let result = try Helper.run(gh, ["api", "--method", "GET", "--hostname", "github.com"] + arguments)
        guard result.status == 0 else {
            let message = String(decoding: result.err, as: UTF8.self)
            throw GitHubError(errorDescription: "GitHub: " + message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.out
    }
}
