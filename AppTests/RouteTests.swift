import Testing
@testable import Farside

@MainActor struct RouteTests {
    @Test func meshAddressesAreTold() {
        for host in ["100.93.99.206", "100.127.0.1", "mac.nord", "Mac.tail1.ts.net"] { #expect(Route.isMesh(host), "\(host)") }
        for host in ["192.168.1.9", "100.63.0.1", "100.128.0.1", "studio.local", "100.90.1"] { #expect(!Route.isMesh(host), "\(host)") }
    }

    @Test func aSavedMeshAddressGivesWayToALocalOne() {
        var mac = Computer(name: "Studio", host: "100.90.192.111")
        mac.otherHosts = ["studio.local", "192.168.1.9"]
        #expect(Route.addresses(of: mac) == ["studio.local", "192.168.1.9", "100.90.192.111"])
    }

    @Test func theLocalAddressComesBeforeTheMeshOne() async {
        var mac = Computer(name: "Studio", host: "studio.local")
        mac.otherHosts = ["100.90.192.111"]
        #expect(await Route.find(mac) { hosts, _ in hosts.first } == .local)
        #expect(await Route.find(mac) { hosts, _ in hosts.first { Route.isMesh($0) } } == .mesh)
        #expect(await Route.find(mac) { _, _ in nil } == .unreachable)
        mac.jumpHost = "me@gate"
        #expect(await Route.find(mac) { hosts, _ in hosts.first } == nil)
    }
}
