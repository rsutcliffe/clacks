import Foundation
import Testing
@testable import Farside

@Suite struct TerminalTests {
    @Test @MainActor func onlyWebLinksAreOpened() {
        #expect(TerminalSession.mayOpen("https://example.com/a") != nil)
        #expect(TerminalSession.mayOpen("HTTP://example.com") != nil)
        for link in ["file:///etc/passwd", "tel:123", "shortcuts://run-shortcut?name=x", "example.com", ""] {
            #expect(TerminalSession.mayOpen(link) == nil)
        }
    }
}

struct TerminalRetryTests {
    @Test func aShellThatKeepsDroppingWaitsLongerAndThenStops() {
        #expect((0...6).map { TerminalSession.retryDelay(after: $0) } == [1, 2, 4, 8, 8, 8, nil])
    }
}
