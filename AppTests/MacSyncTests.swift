import Tunnel
import Foundation
import Testing
@testable import Farside

private final class PretendCloud: CloudStore {
    var storage: [String: Any] = [:]
    var reads = 0
    var dictionaryRepresentation: [String: Any] {
        reads += 1
        return storage
    }
    func set(_ data: Data?, forKey key: String) { storage[key] = data }
    func synchronize() -> Bool { true }
}

@MainActor struct MacSyncTests {
    private let cloud = PretendCloud()

    private func device() -> ComputerStore {
        let store = ComputerStore(folder: .temporaryDirectory.appending(path: UUID().uuidString), cloud: cloud)
        store.syncs = { true }
        store.defaults = UserDefaults(suiteName: UUID().uuidString)!     // not what this simulator has saved
        return store
    }

    @Test func theLastUseReachesTheOtherDeviceAndOrdersTheList() throws {
        let pad = device(), phone = device()
        var studio = Computer(name: "Studio", host: "studio.local"), loft = Computer(name: "Loft", host: "loft.local")
        studio.lastUsed = Date(timeIntervalSinceReferenceDate: 100)
        try pad.save(studio)
        try pad.save(loft)
        phone.sync()
        loft.lastUsed = Date(timeIntervalSinceReferenceDate: 200)
        try phone.save(loft)
        pad.sync()
        #expect(pad.computers.lastUsedFirst.map(\.name) == ["Loft", "Studio"])
    }

    @Test func theButtonOrderReachesTheOtherDevice() {
        let pad = device(), mac = device()
        pad.defaults.set("zoom,keys", forKey: "barOrder")
        pad.syncBar()
        mac.syncBar(fromCloud: true)
        #expect(mac.defaults.string(forKey: "barOrder") == "zoom,keys")

        mac.defaults.set("", forKey: "barOrder")            // Reset order
        mac.syncBar()
        pad.syncBar(fromCloud: true)
        #expect(pad.defaults.string(forKey: "barOrder") == "")
    }

    @Test func syncBarIgnoresUnrelatedDefaultsChangesUnlessFromCloud() {
        let pad = device()
        pad.defaults.set("zoom,keys", forKey: "barOrder")
        pad.syncBar()
        cloud.reads = 0

        pad.defaults.set(2.5, forKey: "scrollSpeed")
        pad.syncBar()
        #expect(cloud.reads == 0)

        cloud.set(Data("keys".utf8), forKey: "barOrder")
        pad.syncBar()
        #expect(cloud.reads == 0)
        #expect(pad.defaults.string(forKey: "barOrder") == "zoom,keys")

        pad.syncBar(fromCloud: true)
        #expect(cloud.reads > 0)
        #expect(pad.defaults.string(forKey: "barOrder") == "keys")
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

    /// One device saved it by its Meshnet number, the other by its name, and both lists are already in iCloud.
    @Test func cardsForOneMacUnderTwoAddressesBecomeOne() throws {
        let pad = device(), phone = device()
        var far = Computer(name: "Studio M1", host: "100.64.0.1", username: "me")
        far.otherHosts = ["studio.local"]
        var near = Computer(name: "Studio", host: "Studio.local", username: "me")
        far.hardwareAddresses = ["02:00:00:00:00:00"]
        near.hardwareAddresses = ["aa:bb:cc:dd:ee:ff"]
        near.identity = try JSONDecoder().decode(HostIdentity.self, from: Data(#"{"publicKey":"ssh-ed25519 AAAA"}"#.utf8))
        cloud.set(MacSync.data(SharedMac(far)), forKey: MacSync.key(far.id))
        cloud.set(MacSync.data(SharedMac(near)), forKey: MacSync.key(near.id))
        pad.syncs = { false }
        try pad.save(near)
        pad.syncs = { true }

        pad.sync()
        phone.sync()
        pad.sync()
        #expect(pad.computers.count == 1)
        #expect(phone.computers.map(\.id) == pad.computers.map(\.id))
        let one = try #require(pad.computers.first)
        #expect(one.name == "Studio M1" && one.host == "100.64.0.1")
        #expect(one.otherHosts == ["studio.local"])
        #expect(one.hardwareAddresses == ["aa:bb:cc:dd:ee:ff"])
        #expect(one.identity == near.identity && one.movedElsewhere == nil)
    }

    @Test func macsThatOnlyShareAReportedNumberStayApart() {
        var here = Computer(name: "Here", host: "here.local", username: "me"), there = Computer(name: "There", host: "there.local", username: "me")
        here.otherHosts = ["192.168.1.2"]
        there.otherHosts = ["192.168.1.2"]
        #expect(!SharedMac(here).isSameMac(SharedMac(there)))
    }

    @Test func theTypedRemoteAddressIsSharedAndTriedAfterTheLocalOne() throws {
        let pad = device(), phone = device()
        var mac = Computer(name: "Studio", host: "studio.local")
        mac.remoteHost = "studio.example.com"
        try pad.save(mac)
        phone.sync()
        let there = try #require(phone.computers.first)
        #expect(there.remoteHost == "studio.example.com")
        #expect(MacRoute.addresses(of: there) == ["studio.local", "studio.example.com"])
        #expect(MacRoute.meshAddresses(of: there) == ["studio.example.com"])
        #expect(MacRoute.shown(of: there) == ("studio.local", "studio.example.com"))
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

    @Test func newerEditOrUseBeatsStaleCardWithMoreAddresses() throws {
        var stale = Computer(name: "Old Studio", host: "studio.local", username: "me")
        stale.otherHosts = ["192.168.1.10", "192.168.1.11", "10.0.0.5"]
        stale.updatedAt = Date(timeIntervalSinceReferenceDate: 100)

        var edited = Computer(name: "Renamed Studio", host: "studio.local", username: "me")
        edited.updatedAt = Date(timeIntervalSinceReferenceDate: 200)

        let combinedA = SharedMac(stale).combined(with: SharedMac(edited))
        let combinedB = SharedMac(edited).combined(with: SharedMac(stale))
        for combined in [combinedA, combinedB] {
            #expect(combined.name == "Renamed Studio")
            #expect(combined.updatedAt == Date(timeIntervalSinceReferenceDate: 200))
            #expect(Set(combined.otherHosts ?? []) == ["192.168.1.10", "192.168.1.11", "10.0.0.5"])
        }

        // A newer lastUsed beats an older updatedAt, and equal recency breaks ties by address count.
        var recentlyUsed = Computer(name: "Used Studio", host: "studio.local", username: "me")
        recentlyUsed.lastUsed = Date(timeIntervalSinceReferenceDate: 300)
        #expect(SharedMac(edited).combined(with: SharedMac(recentlyUsed)).name == "Used Studio")

        var olderMoreIPs = Computer(name: "Many IPs", host: "studio.local", username: "me")
        olderMoreIPs.otherHosts = ["192.168.1.10", "192.168.1.11"]
        olderMoreIPs.updatedAt = Date(timeIntervalSinceReferenceDate: 200)
        #expect(SharedMac(edited).combined(with: SharedMac(olderMoreIPs)).name == "Many IPs")

        // Saving a local edit bumps updatedAt so it wins on merge against an unedited card with more LAN IPs.
        let pad = device(), phone = device()
        phone.syncs = { false }
        var padMac = Computer(name: "Old Studio", host: "studio.local", username: "me")
        padMac.otherHosts = ["192.168.1.10", "192.168.1.11"]
        try pad.save(padMac)

        var phoneMac = Computer(name: "Studio", host: "studio.local", username: "me")
        try phone.save(phoneMac)
        phoneMac.name = "Studio M4"
        try phone.save(phoneMac)
        #expect(phone.computers[0].updatedAt != nil)

        phone.syncs = { true }
        phone.sync()
        pad.sync()
        #expect(pad.computers.count == 1)
        #expect(pad.computers[0].name == "Studio M4")
        #expect(Set(pad.computers[0].otherHosts ?? []) == ["192.168.1.10", "192.168.1.11"])
    }
}
