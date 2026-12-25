#if DEBUG
import FastLink
import Foundation

/// Settings the UI tests pass in the environment. Debug builds only.
@MainActor enum TestLaunch {
    /// The pretend Mac's details, from `CLACKS_FAKE`.
    struct Fake: Codable {
        var vncPort: Int
        var helperPort: UInt16
        var key: PairedKey
    }

    /// One fixed id, so that each run's key replaces the last one in the Keychain.
    private static let fakeID = UUID(uuidString: "00000000-0000-0000-0000-00000000FA4E")!
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static var isTesting: Bool { environment["CLACKS_FAKE"] != nil || environment["CLACKS_OPEN"] != nil }
    /// How many times the control bar has been built, for the test that it stays still.
    static var barBuilds = 0

    static func store() -> ComputerStore {
        let store: ComputerStore
        if let json = environment["CLACKS_FAKE"], let fake = try? JSONDecoder().decode(Fake.self, from: Data(json.utf8)) {
            // A list of its own, so that the person's Macs are never touched.
            let folder = URL.temporaryDirectory.appending(path: "ui-test")
            try? FileManager.default.removeItem(at: folder)
            store = ComputerStore(folder: folder)
            let mac = Computer(id: fakeID, name: "Test Mac", host: "127.0.0.1", username: "test", screenSharingPort: fake.vncPort, usesTunnel: false, isPaired: true)
            Session.helperPort = fake.helperPort
            try? Secrets.setPairedKey(fake.key, mac.id)
            try? store.save(mac)
        } else {
            store = ComputerStore()
        }
        if let name = environment["CLACKS_OPEN"], let mac = store.computers.first(where: { $0.name == name }) {
            Demand.shared.wanted = .connect(mac.id)
        }
        return store
    }
}
#endif
