import Tunnel
import Foundation
import Testing
@testable import Farside

private final class PretendCloud: CloudStore {
    var dictionaryRepresentation: [String: Any] = [:]
    func set(_ data: Data?, forKey key: String) { dictionaryRepresentation[key] = data }
    func synchronize() -> Bool { true }
}

@MainActor struct MacSyncTests {
    private let cloud = PretendCloud()

    private func device() -> ComputerStore {
        let store = ComputerStore(folder: .temporaryDirectory.appending(path: UUID().uuidString), cloud: cloud)
        store.syncs = { true }
        return store
    }

    @Test func addingEditingAndRemovingReachTheOtherDevice() throws {
        let pad = device(), phone = device()
        var mac = Computer(name: "Studio", host: "studio.local", username: "me")
        try pad.save(mac)
        phone.sync()
        #expect(phone.computers.map(\.name) == ["Studio"])
        #expect(phone.computers[0].movedElsewhere == nil)

        mac.name = "Loft"
        try pad.save(mac)
        phone.sync()
        #expect(phone.computers[0].name == "Loft")
        #expect(phone.computers[0].movedElsewhere == nil)

        try pad.remove(mac)
        phone.sync()
        #expect(phone.computers.isEmpty)
        // A connection still open on the other device does not bring it back.
        try phone.save(mac)
        #expect(phone.computers.isEmpty)
        pad.sync()
        #expect(pad.computers.isEmpty)
    }

    @Test func aDeviceThatWasAwayCannotBringARemovedMacBack() throws {
        let pad = device(), phone = device()
        let mac = Computer(name: "Studio", host: "studio.local")
        try pad.save(mac)
        phone.sync()
        phone.syncs = { false }
        try pad.remove(mac)
        phone.syncs = { true }
        phone.sync()
        #expect(phone.computers.isEmpty)
    }

    @Test func aNewAddressFromElsewhereIsNotTrustedAndWhatIsOwnStays() throws {
        let pad = device(), phone = device()
        var mac = Computer(name: "Studio", host: "studio.local")
        try pad.save(mac)
        phone.sync()
        var own = phone.computers[0]
        own.identity = try JSONDecoder().decode(HostIdentity.self, from: Data(#"{"publicKey":"ssh-ed25519 AAAA"}"#.utf8))
        own.isPaired = true
        own.blursPicture = true
        try phone.save(own)

        mac.host = "elsewhere.example"
        try pad.save(mac)
        phone.sync()
        let moved = try #require(phone.computers.first)
        #expect(moved.host == "elsewhere.example")
        #expect(moved.identity == nil)
        #expect(moved.movedElsewhere == true)
        #expect(moved.isPaired && moved.blursPicture == true)
    }

    @Test func theSameMacAddedOnBothIsListedOnce() throws {
        let pad = device(), phone = device()
        phone.syncs = { false }
        let first = Computer(name: "Studio", host: "studio.local", username: "me")
        try pad.save(first)
        try phone.save(Computer(name: "My Studio", host: "Studio.local", username: "me"))
        phone.syncs = { true }
        phone.sync()
        #expect(phone.computers.map(\.id) == [first.id])
        #expect(phone.computers[0].name == "Studio")
    }

    @Test func nothingLeavesUntilItIsTurnedOn() throws {
        let pad = device()
        pad.syncs = { false }
        try pad.save(Computer(name: "Studio", host: "studio.local"))
        pad.sync()
        #expect(cloud.dictionaryRepresentation.isEmpty)
        pad.syncs = { true }
        pad.sync()
        #expect(cloud.dictionaryRepresentation.count == 1)
    }
}
