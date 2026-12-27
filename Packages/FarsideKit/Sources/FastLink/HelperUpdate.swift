#if os(macOS)
import Foundation
import Security

/// A newer Clacks Helper, as the project's GitHub releases list it.
public struct HelperRelease: Equatable, Sendable {
    public var version: String
    public var download: URL

    public static let latest = URL(string: "https://api.github.com/repos/rsutcliffe/clacks/releases/latest")!
    static let file = "ClacksHelper.zip", identifier = "com.richardsutcliffe.farside.helper"

    /// Nil when the release is not newer than what runs, or carries no helper.
    public static func newer(than current: String, in data: Data) throws -> HelperRelease? {
        struct Release: Decodable { var tag_name: String; var assets: [Asset] }
        struct Asset: Decodable { var name: String; var browser_download_url: URL }
        let release = try JSONDecoder().decode(Release.self, from: data)
        let version = String(release.tag_name.drop { $0 == "v" })
        guard isVersion(version, newerThan: current), let asset = release.assets.first(where: { $0.name == file }),
              asset.browser_download_url.scheme == "https", asset.browser_download_url.host() == "github.com" else { return nil }
        return HelperRelease(version: version, download: asset.browser_download_url)
    }

    /// What to say when GitHub lists nothing newer. A build made since the last release can still be newer, and only the iPad's copy knows it.
    public static func nothingNewer(than running: HelperVersion) -> String {
        "No newer release on GitHub. This is \(running.version) (build \(running.build)). Clacks on your iPad may carry a newer build."
    }

    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let numbers = { (text: String) in text.split(separator: ".").map { Int($0) ?? 0 } }
        var x = numbers(a), y = numbers(b)
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }

    /// What code must be to count as ours, in Apple's requirement language.
    public static func requirement(_ identifier: String, team: String) -> String? {
        // The team goes into a requirement's text, so only the form a team identifier takes is let through.
        guard team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// Whether the app at `url` is an intact Clacks Helper signed by the team given.
    public static func isSigned(_ url: URL, team: String) -> Bool {
        guard let wanted = requirement(identifier, team: team) else { return false }
        var code: SecStaticCode?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(wanted as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate), requirement) == errSecSuccess
    }

    /// The team that signed the program now running, nil when it is not signed by one.
    public static func ownTeam() -> String? {
        var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
#endif
