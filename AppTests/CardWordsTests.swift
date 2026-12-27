import Testing
@testable import Farside

@MainActor struct CardWordsTests {
    @Test func aCardSaysWhereItsMacIsInFewWords() {
        #expect(CardWords.badge(.local, meshName: "Meshnet") == "Local")
        #expect(CardWords.badge(.mesh, meshName: "Tailscale") == "Tailscale")
        #expect(CardWords.condition(status: .helperReady, route: .local, mesh: "Meshnet").words == "Helper ready · Meshnet")
        #expect(CardWords.condition(status: nil, route: .mesh, mesh: "Meshnet").words == "Remote")
        #expect(CardWords.condition(status: nil, route: nil, mesh: nil).words == "Checking")
    }
}
