import FastLink
import Foundation
import Observation
import Tunnel
import UIKit

struct Computer: Codable, Identifiable, Equatable, Hashable {
    enum SSHSignIn: String, Codable, CaseIterable { case password, key }

    var id = UUID()
    var name = ""
    var host = ""
    var username = ""
    var screenSharingPort = 5900
    var usesTunnel = true
    var sshPort = 22
    var sshSignIn = SSHSignIn.password
    var identity: HostIdentity?
    var isPaired = false
    var reducedColour = false
    var lastUsed: Date?
    /// Asked for on each visit. Nil leaves the Mac at its own size.
    var screenSize: ScreenSize?
    // Added after the first release, so optional: Macs saved before must still load.
    /// Set when the person turns Less data off. Farside then never turns it on by itself.
    var keepsFullColour: Bool?
    var isMuted: Bool?
    /// Learnt while connected, for waking it later.
    var hardwareAddresses: [String]?
    var wakesForNetwork: Bool?
    /// Its helper can send that signal to other Macs.
    var helperWakes: Bool?
    /// Other names and numbers its helper says reach it, such as a Tailscale one.
    var otherHosts: [String]?
    /// The fingerprint of its helper's certificate, for coming back over QUIC.
    var quicPin: Data?

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Everything secret, by computer.
enum Secrets {
    static func password(_ id: UUID) throws -> String? { try Keychain.read("password-\(id)").map { String(decoding: $0, as: UTF8.self) } }
    static func setPassword(_ value: String?, _ id: UUID) throws { try Keychain.write(value.map { Data($0.utf8) }, "password-\(id)") }

    static func pairedKey(_ id: UUID) throws -> PairedKey? { try Keychain.read("paired-\(id)").map { try JSONDecoder().decode(PairedKey.self, from: $0) } }
    static func setPairedKey(_ value: PairedKey?, _ id: UUID) throws { try Keychain.write(try value.map { try JSONEncoder().encode($0) }, "paired-\(id)") }

    /// This device's SSH key, made the first time it is needed.
    static func sshKey() throws -> SSHKey {
        if let saved = try Keychain.read("ssh-key") { return try SSHKey(rawRepresentation: saved) }
        let key = SSHKey()
        try Keychain.write(key.rawRepresentation, "ssh-key")
        return key
    }
}

@MainActor @Observable final class ComputerStore {
    private(set) var computers: [Computer] = []
    /// Goes up when a picture changes, so cards load it again.
    private(set) var pictureVersion = 0
    @ObservationIgnored private let folder: URL
    private var file: URL { folder.appending(path: "computers.json") }

    init(folder: URL = .applicationSupportDirectory.appending(path: "Farside")) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: file) else { return }
        do { computers = try JSONDecoder().decode([Computer].self, from: data) } catch {
            // Keep a file this version cannot read. Saving over it would lose the person's list.
            try? FileManager.default.moveItem(at: file, to: folder.appending(path: "computers-unreadable-\(Int(Date.now.timeIntervalSince1970)).json"))
        }
    }

    func save(_ computer: Computer) throws {
        var next = computers
        if let i = next.firstIndex(where: { $0.id == computer.id }) { next[i] = computer } else { next.append(computer) }
        try write(next)
    }

    func remove(_ computer: Computer) throws {
        try write(computers.filter { $0.id != computer.id })
        try Secrets.setPassword(nil, computer.id)
        try Secrets.setPairedKey(nil, computer.id)
        try? FileManager.default.removeItem(at: picture(computer.id))
        loaded[computer.id] = nil
    }

    private func write(_ next: [Computer]) throws {
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
        computers = next
    }

    // MARK: Last screens

    private func picture(_ id: UUID) -> URL { folder.appending(path: "\(id).jpg") }
    /// Read from disk once. The cards ask every time they are drawn.
    @ObservationIgnored private var loaded: [UUID: UIImage?] = [:]
    func lastScreen(_ id: UUID) -> UIImage? {
        _ = pictureVersion
        if let known = loaded[id] { return known }
        let image = UIImage(contentsOfFile: picture(id).path)
        loaded[id] = .some(image)
        return image
    }
    func setLastScreen(_ image: UIImage, _ id: UUID) {
        guard computers.contains(where: { $0.id == id }) else { return }
        try? image.jpegData(compressionQuality: 0.7)?.write(to: picture(id), options: [.atomic, .completeFileProtection])
        loaded[id] = nil
        pictureVersion += 1
    }
}
