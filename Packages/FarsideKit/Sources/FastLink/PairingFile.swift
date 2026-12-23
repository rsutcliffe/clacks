import Foundation

/// What an iPad leaves for the helper after installing it over SSH.
public struct PairingFile: Codable, Sendable {
    public static let name = "pair.json"
    public var name: String
    public var key: PairedKey
    public init(name: String, key: PairedKey) { self.name = name; self.key = key }

    /// Takes the file in `folder`, if there is one, and deletes it. Only a small file of this user's own that
    /// nobody else can read is believed.
    public static func take(from folder: URL) -> PairingFile? {
        let url = folder.appending(path: name)
        guard let found = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        guard found[.type] as? FileAttributeType == .typeRegular, (found[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (found[.posixPermissions] as? NSNumber).map({ $0.intValue & 0o077 == 0 }) == true, (found[.size] as? NSNumber).map({ $0.intValue < 4096 }) == true,
              let data = try? Data(contentsOf: url), var file = try? JSONDecoder().decode(PairingFile.self, from: data),
              file.key.id.count == 16, file.key.secret.count == 32 else { return nil }
        file.name = String(file.name.filter { !$0.isNewline }.prefix(64))
        return file
    }
}
