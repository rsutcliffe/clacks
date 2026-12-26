import FastLink
import Testing
@testable import Farside

@MainActor struct HelperVersionTests {
    @Test func theBuildDecidesWhetherToUpdate() {
        let carried = HelperVersion(text: "1.0 251\n")
        #expect(carried == HelperVersion(version: "1.0", build: 251))
        #expect(HelperVersion(text: "1.0") == nil)
        func standing(_ build: Int?) -> HelperSetup.Standing {
            HelperSetup.standing(installed: build.map { HelperVersion(version: "1.0", build: $0) }, bundled: carried)
        }
        #expect(standing(2) == .older)
        #expect(standing(251) == .current)
        #expect(standing(300) == .newer)
        #expect(standing(nil) == .unknown)
    }
}
