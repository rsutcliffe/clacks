import AppIntents
import Foundation
import Observation

/// What Shortcuts and the widget may know of a Mac: what to call it and which one it is. Nothing secret.
struct MacEntity: AppEntity, Codable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Mac" }
    static let defaultQuery = MacQuery()

    var id: UUID
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    /// The app writes the list where the widget can read it too.
    private static var shelf: UserDefaults? { UserDefaults(suiteName: "group.com.richardsutcliffe.farside") }
    static var all: [MacEntity] {
        get { shelf?.data(forKey: "macs").flatMap { try? JSONDecoder().decode([MacEntity].self, from: $0) } ?? [] }
        set { shelf?.set(try? JSONEncoder().encode(newValue), forKey: "macs") }
    }
}

struct MacQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [MacEntity] { MacEntity.all.filter { identifiers.contains($0.id) } }
    func suggestedEntities() async throws -> [MacEntity] { MacEntity.all }
}

/// What has been asked for from outside the app, until a window takes it.
@MainActor @Observable final class Demand {
    enum Wanted: Equatable { case connect(UUID), wake(UUID) }
    static let shared = Demand()
    var wanted: Wanted?
}

// Both open Clacks: it is the app that holds the addresses and may use the local network.
struct ConnectMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to Mac"
    static let description = IntentDescription("Opens a computer's screen in Clacks.")
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Mac") var mac: MacEntity

    init() {}
    init(_ mac: MacEntity) { self.mac = mac }

    @MainActor func perform() async throws -> some IntentResult {
        Demand.shared.wanted = .connect(mac.id)
        return .result()
    }
}

struct WakeMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake Mac"
    static let description = IntentDescription("Asks a sleeping computer to wake.")
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Mac") var mac: MacEntity

    init() {}
    init(_ mac: MacEntity) { self.mac = mac }

    @MainActor func perform() async throws -> some IntentResult {
        Demand.shared.wanted = .wake(mac.id)
        return .result()
    }
}
