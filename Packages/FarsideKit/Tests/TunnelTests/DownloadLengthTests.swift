import Foundation
import Testing
@testable import Tunnel

struct DownloadLengthTests {
    @Test func aGrownFileIsWholeAndAShortOneIsNot() {
        #expect(MacFiles.isWhole(120, sizeBefore: 100))
        #expect(MacFiles.isWhole(100, sizeBefore: 100))
        #expect(!MacFiles.isWhole(0, sizeBefore: 100))
    }

    @Test func parseHandlesNewlinesQuotesAndLeadingDash() {
        let reply = """
        100644/12/1700000000/./-rf/
        40755/64/1700000000/./a folder/
        100644/7/1700000000/./two
        lines/

        """
        let parsed = MacFiles.parse(Data(reply.utf8))
        #expect(parsed.map(\.name) == ["-rf", "a folder", "two\nlines"])
        #expect(parsed.map(\.isFolder) == [false, true, false])
        #expect(parsed.map(\.size) == [12, 64, 7])
    }
}
