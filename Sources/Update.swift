import CryptoKit
import Foundation
import Security

struct UpdateProblem: LocalizedError { let errorDescription: String? }

/// Finding, checking and unpacking a new version. Nothing is opened until its signature is confirmed.
struct Update {
    struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let draft: Bool
        let assets: [Asset]
        func asset(_ name: String) -> URL? { assets.first { $0.name == name }?.browser_download_url }
    }

    /// The public half of the key releases are signed with (Tools/sign-update.swift).
    var publicKey = "E/xIcIx03zHqVfmFabpErIdpJL5Q0ZhDLnvg7x7KDO8="
    /// RepoMark's own certificate (Tools/make-signing.sh). macOS keeps Full Disk Access for apps that match it.
    var requirement = #"identifier "local.github-bookmarks" and certificate leaf = H"c7733b33666f8c3c1f47f7719fe09a2fe4f8d330""#

    /// The highest version newer than this one that has a signed Mac download.
    static func newest(_ releases: [Release], than current: String) -> Release? {
        releases.filter { !$0.draft && $0.asset("RepoMark.zip") != nil && $0.asset("RepoMark.zip.sig") != nil
                && isNewer($0.tag_name, than: current) }
            .max { isNewer($1.tag_name, than: $0.tag_name) }
    }

    /// "v0.0.10-alpha" is newer than "0.0.9". Only the numbers count.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = numbers(a), y = numbers(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
    private static func numbers(_ version: String) -> [Int] {
        version.drop { !$0.isNumber }.prefix { $0 != "-" }.split(separator: ".").map { Int($0) ?? 0 }
    }

    /// Checks the download, unzips it into `folder`, and checks the app inside is a newer, genuine RepoMark.
    func unpack(_ zip: Data, signature: Data, newerThan current: String, into folder: URL) throws -> URL {
        let text = String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let keyData = Data(base64Encoded: publicKey), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let signature = Data(base64Encoded: text), key.isValidSignature(signature, for: zip)
        else { throw UpdateProblem(errorDescription: "The update's signature didn't match, so it wasn't installed.") }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("RepoMark.zip")
        try zip.write(to: file)
        guard try Helper.run("/usr/bin/ditto", ["-x", "-k", file.path, folder.path]).status == 0
        else { throw UpdateProblem(errorDescription: "The update couldn't be unzipped.") }
        let app = folder.appendingPathComponent("RepoMark.app")
        guard isGenuine(app) else {
            throw UpdateProblem(errorDescription: "The update isn't signed as RepoMark, so it wasn't installed.")
        }
        // The version inside counts, not the release's name, so an old copy can't be passed off as new.
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let version = info?["CFBundleShortVersionString"] as? String, Self.isNewer(version, than: current)
        else { throw UpdateProblem(errorDescription: "The update isn't newer than this version.") }
        return app
    }

    func isGenuine(_ app: URL) -> Bool {
        var code: SecStaticCode?, rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }
}
