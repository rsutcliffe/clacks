#if os(macOS)
@testable import FastLink
import Foundation
import Security
import Testing

struct HelperUpdateTests {
    private func release(_ tag: String, name: String = "ClacksHelper.zip", url: String = "https://github.com/rsutcliffe/clacks/releases/download/v/ClacksHelper.zip") -> Data {
        Data(#"{"tag_name":"\#(tag)","assets":[{"name":"\#(name)","browser_download_url":"\#(url)"}]}"#.utf8)
    }

    @Test func onlyANewerReleaseFromGitHubIsOffered() throws {
        #expect(try HelperRelease.newer(than: "1.0", in: release("v1.1"))?.version == "1.1")
        #expect(try HelperRelease.newer(than: "1.9", in: release("v1.10")) != nil)
        #expect(try HelperRelease.newer(than: "1.0", in: release("v1.0.0")) == nil)
        #expect(try HelperRelease.newer(than: "1.1", in: release("v1.0")) == nil)
        #expect(try HelperRelease.newer(than: "1.0", in: release("v1.1", name: "other.zip")) == nil)
        #expect(try HelperRelease.newer(than: "1.0", in: release("v1.1", url: "https://example.com/ClacksHelper.zip")) == nil)
        #expect(try HelperRelease.newer(than: "1.0", in: release("v1.1", url: "http://github.com/ClacksHelper.zip")) == nil)
        #expect(throws: (any Error).self) { try HelperRelease.newer(than: "1.0", in: Data("not json".utf8)) }
    }

    @Test func nothingNewerDoesNotClaimToBeNewest() {
        let text = HelperRelease.nothingNewer(than: HelperVersion(version: "1.0", build: 2612271455))
        #expect(text.contains("1.0 (build 2612271455)"))
        #expect(!text.contains("newest"))
    }

    @Test func onlyATeamIdentifierGoesIntoARequirement() throws {
        let text = try #require(HelperRelease.requirement("a.b", team: "ABCDE12345"))
        var made: SecRequirement?
        #expect(SecRequirementCreateWithString(text as CFString, [], &made) == errSecSuccess)
        #expect(HelperRelease.requirement("a.b", team: "\" or anchor apple") == nil)
    }

    @Test func anotherProgramIsNotTakenForTheHelper() {
        let calculator = URL(filePath: "/System/Applications/Calculator.app")
        #expect(!HelperRelease.isSigned(calculator, team: "ABCDE12345"))
        #expect(!HelperRelease.isSigned(calculator, team: "\" or anchor apple"))
    }
}
#endif
