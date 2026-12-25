import Foundation

/// An app installed on the Mac, open or not.
public struct MacApplication: Equatable, Sendable, Identifiable {
    /// The bundle identifier.
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// The list of installed apps: each is a length and the identifier, then a length and the name.
enum ApplicationsWire {
    static let limit = 1000, maxIdentifier = 200

    static func encode(_ all: [MacApplication]) -> Data {
        var w = ByteWriter()
        for app in all.prefix(limit) {
            let id = Data(app.id.utf8), name = Data(app.name.prefix(30).utf8)
            guard !id.isEmpty, id.count <= maxIdentifier, name.count <= 128 else { continue }
            w.u8(UInt8(id.count)); w.bytes(id); w.u8(UInt8(name.count)); w.bytes(name)
        }
        return w.data
    }

    static func decode(_ data: Data) throws -> [MacApplication] {
        var r = ByteReader(data)
        var all: [MacApplication] = []
        while !r.remaining.isEmpty {
            guard all.count < limit else { throw LinkError.tooLarge }
            let id = try identifier(Data(try r.bytes(Int(try r.u8()))))
            all.append(MacApplication(id: id, name: try cleanName(Data(try r.bytes(Int(try r.u8()))))))
        }
        return all
    }

    static func identifier(_ data: Data) throws -> String {
        guard !data.isEmpty, data.count <= maxIdentifier else { throw LinkError.tooLarge }
        return String(decoding: data, as: UTF8.self)
    }
}
