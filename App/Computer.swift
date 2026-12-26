import FastLink
import Foundation
import Observation
import Tunnel
import UIKit
import WidgetKit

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
    /// Set when the person turns Less data off. Clacks then never turns it on by itself.
    var keepsFullColour: Bool?
    var isMuted: Bool?
    /// Learnt while connected, for waking it later.
    var hardwareAddresses: [String]?
    var wakesForNetwork: Bool?
    /// Its helper can send that signal to other Macs.
    var helperWakes: Bool?
    /// Other names and numbers its helper says reach it, such as a Tailscale one.
    var otherHosts: [String]?
    /// The helper it last said it runs.
    var helperVersion: HelperVersion?
    /// The fingerprint of its helper's certificate, for coming back over QUIC.
    var quicPin: Data?
    /// A machine to go through first, written as name@address:port.
    var jumpHost: String?
    var jumpIdentity: HostIdentity?
    var showsInFiles: Bool?
    /// The connection stats card, for finding out why a Mac feels slow.
    var showsFrameRate: Bool?
    /// The size picked while each app was in front, by the app's name.
    var appSizes: [String: ScreenSize]?
    /// Whether its picture on the Computers screen is blurred, for when someone else may see it. Nil follows Settings.
    var blursPicture: Bool?

    func isBlurred(byDefault: Bool) -> Bool { blursPicture ?? byDefault }

    /// The button on its picture. A choice that matches Settings is not kept, so that changing Settings reaches this Mac.
    mutating func toggleBlur(byDefault: Bool) {
        let next = !(blursPicture ?? byDefault)
        blursPicture = next == byDefault ? nil : next
    }

    /// The jump host taken apart. The name and port may be left out.
    var jump: (username: String, host: String, port: Int)? {
        var rest = Substring((jumpHost ?? "").trimmingCharacters(in: .whitespaces))
        var user = username, port = 22
        if let at = rest.lastIndex(of: "@") { user = String(rest[..<at]); rest = rest[rest.index(after: at)...] }
        // An IPv6 address has colons of its own, so only a single colon or one after ] marks a port.
        if let colon = rest.lastIndex(of: ":"), rest.filter({ $0 == ":" }).count == 1 || rest[..<colon].hasSuffix("]") {
            guard let number = Int(rest[rest.index(after: colon)...]), (1...65535).contains(number) else { return nil }
            port = number
            rest = rest[..<colon]
        }
        let host = rest.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host.isEmpty || user.isEmpty ? nil : (user, host, port)
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Everything secret, by computer.
enum Secrets {
    static func password(_ id: UUID) throws -> String? { try Keychain.read("password-\(id)").map { String(decoding: $0, as: UTF8.self) } }
    static func setPassword(_ value: String?, _ id: UUID) throws { try Keychain.write(value.map { Data($0.utf8) }, "password-\(id)") }

    static func pairedKey(_ id: UUID) throws -> PairedKey? { try Keychain.read("paired-\(id)").map { try JSONDecoder().decode(PairedKey.self, from: $0) } }
    static func setPairedKey(_ value: PairedKey?, _ id: UUID) throws { try Keychain.write(try value.map { try JSONEncoder().encode($0) }, "paired-\(id)") }

    /// This device's SSH keys, the one to hand out first. One is made the first time it is needed, in the
    /// security chip where there is one. A key from before that is still offered, so Macs set up with it go on working.
    static func sshKeys() throws -> [SSHKey] {
        var keys: [SSHKey] = []
        if let saved = try Keychain.read("ssh-hardware-key") {
            keys.append(try SSHKey.inHardware(rawRepresentation: saved))
        } else if SSHKey.hardwareIsAvailable, let made = try? SSHKey.inHardware() {
            try Keychain.write(made.rawRepresentation, "ssh-hardware-key")
            keys.append(made)
        }
        if let saved = try Keychain.read("ssh-key") {
            keys.append(try SSHKey(rawRepresentation: saved))
        } else if keys.isEmpty {
            let made = SSHKey()
            try Keychain.write(made.rawRepresentation, "ssh-key")
            keys.append(made)
        }
        return keys
    }
}

@MainActor @Observable final class ComputerStore {
    private(set) var computers: [Computer] = []
    /// Goes up when a picture changes, so cards load it again.
    private(set) var pictureVersion = 0
    @ObservationIgnored private let folder: URL
    private var file: URL { folder.appending(path: "computers.json") }

    /// Only the person's real list is told to Shortcuts and the widget.
    @ObservationIgnored private let isShared: Bool

    init(folder: URL? = nil) {
        isShared = folder == nil
        let folder = folder ?? .applicationSupportDirectory.appending(path: "Farside")
        self.folder = folder
        defer { share() }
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
        Task { try? await FilesShare.remove(computer) }
        try Secrets.setPairedKey(nil, computer.id)
        try? FileManager.default.removeItem(at: picture(computer.id))
        loaded[computer.id] = nil
    }

    private func write(_ next: [Computer]) throws {
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
        computers = next
        share()
    }

    private func share() {
        let macs = computers.map { MacEntity(id: $0.id, name: $0.name) }
        guard isShared, macs.map(\.name) != MacEntity.all.map(\.name) || macs.map(\.id) != MacEntity.all.map(\.id) else { return }
        MacEntity.all = macs
        WidgetCenter.shared.reloadAllTimelines()
        FarsideShortcuts.updateAppShortcutParameters()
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
