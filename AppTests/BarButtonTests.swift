import Testing
@testable import Farside

@MainActor struct BarButtonTests {
    @Test func nothingSavedGivesTheStartingOrder() {
        #expect(BarButton.ordered("") == BarButton.movable)
        #expect(!BarButton.movable.contains(.hide))
    }

    @Test func aSavedOrderIsKeptAndAButtonItDoesNotNameIsNotLost() {
        let without = BarButton.movable.filter { $0 != .zoom }
        let order = BarButton.ordered(BarButton.saved(without.reversed()))
        #expect(order.count == BarButton.movable.count)
        #expect(order.first == .lessData)
        #expect(order.firstIndex(of: .zoom) == order.firstIndex(of: .lookOnly)! + 1)
    }

    @Test func rubbishIsIgnoredAndAppsCannotBePutAway() {
        #expect(BarButton.ordered("apps,nonsense,apps,hide").filter { $0 == .apps }.count == 1)
        #expect(BarButton.ordered("apps,nonsense,apps,hide").count == BarButton.movable.count)
        #expect(BarButton.hidden("apps,zoom") == [.zoom])
    }
}
