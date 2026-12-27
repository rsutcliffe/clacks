import AppKit
import FastLink
import Observation

/// Looks once a day for a newer Clacks Helper, and puts it in place when the person at the Mac asks.
@MainActor @Observable final class Updater {
    private(set) var available: HelperRelease?
    private(set) var message: String?
    private(set) var isBusy = false
    @ObservationIgnored private var daily: Task<Void, Never>?

    static let running = HelperVersion(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                                       build: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0)

    init() {
        daily = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check(asked: false)
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
            }
        }
    }

    /// Says nothing about a failed or empty look unless the person asked for it.
    func check(asked: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let (data, response) = try await URLSession.shared.data(from: HelperRelease.latest)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("GitHub did not answer. Try again later.") }
            available = try HelperRelease.newer(than: Self.running.version, in: data)
            message = asked && available == nil ? HelperRelease.nothingNewer(than: Self.running) : nil
        } catch {
            if asked { message = "Could not check for updates: \(error.localizedDescription)" }
        }
    }

    func install() async {
        guard let release = available, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = "Downloading version \(release.version)"
        do {
            try await replace(with: release)
            // Opened again once this copy has gone, so the two never want the same port.
            let again = Process()
            again.executableURL = URL(filePath: "/bin/sh")
            again.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                               String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
            try again.run()
            NSApp.terminate(nil)
        } catch {
            message = "Nothing was changed. \(error.localizedDescription)"
        }
    }

    private func replace(with release: HelperRelease) async throws {
        guard let team = HelperRelease.ownTeam() else { throw Failure("This copy is not signed, so it cannot check a new one.") }
        let files = FileManager.default, here = Bundle.main.bundleURL
        guard files.isWritableFile(atPath: here.deletingLastPathComponent().path) else {
            throw Failure("This account cannot write to the folder that holds Clacks Helper. Move it to the Applications folder in your home folder, then try again.")
        }
        // A folder on the same disk as the app, so the swap is one move.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: here, create: true)
        defer { try? files.removeItem(at: folder) }
        let (downloaded, response) = try await URLSession.shared.download(from: release.download)
        defer { try? files.removeItem(at: downloaded) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("The download did not arrive.") }
        let unpacked = folder.appending(path: "new")
        try await Self.run("/usr/bin/ditto", ["-x", "-k", downloaded.path, unpacked.path])
        let new = unpacked.appending(path: "Clacks Helper.app")
        guard HelperRelease.isSigned(new, team: team) else { throw Failure("The download is not signed by the makers of this copy.") }
        // Read from the signed copy itself: an older one, signed just as well, is not an update.
        let version = NSDictionary(contentsOf: new.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
        guard version == release.version else { throw Failure("The download is not the version the release names.") }
        _ = try files.replaceItemAt(here, withItemAt: new)
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        let status: Int32 = try await withCheckedThrowingContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
        guard status == 0 else { throw Failure("The download could not be opened.") }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ why: String) { errorDescription = why }
    }
}
