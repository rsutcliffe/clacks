import Testing
@testable import Tunnel

struct DownloadLengthTests {
    @Test func aGrownFileIsWholeAndAShortOneIsNot() {
        #expect(MacFiles.isWhole(120, sizeBefore: 100))
        #expect(MacFiles.isWhole(100, sizeBefore: 100))
        #expect(!MacFiles.isWhole(0, sizeBefore: 100))
    }
}
