import QuickLook
import SwiftUI
import Tunnel

/// Finds files on a Mac by name, over SSH, and brings one here to look at, share or save.
/// The Files app on iPad cannot ask an app to search, so this is done here.
struct FindFilesScreen: View {
    let computer: Computer
    let close: () -> Void

    @State private var words = ""
    /// What was searched for last, and what came back.
    @State private var results: (words: String, found: [MacFound])?
    @State private var problem: String?
    @State private var isSearching = false
    @State private var fetching: (path: String, done: Double)?
    @State private var work: Task<Void, Never>?
    @State private var tunnel: SSHTunnel?
    @State private var preview: URL?
    @Environment(\.scenePhase) private var phase

    @State private var folder = URL.temporaryDirectory.appending(path: "found-\(UUID().uuidString)")

    var body: some View {
        NavigationStack {
            List {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                ForEach(results?.found ?? [], id: \.path) { found in row(found) }
            }
            .overlay {
                if isSearching { ProgressView("Searching \(computer.name)") }
                else if let results, results.found.isEmpty { ContentUnavailableView.search(text: results.words) }
                else if results == nil, problem == nil {
                    ContentUnavailableView("Find a file", systemImage: "magnifyingglass", description: Text("Type part of its name, then press return. The home folder on \(computer.name) is searched."))
                }
            }
            .navigationTitle(computer.name)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name of a file")
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .onSubmit(of: .search, search)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark", action: close) } }
        }
        .quickLookPreview($preview)
        // The preview is the system's own screen, which the app's lock cannot cover, so it goes before the app does.
        .onChange(of: phase) { _, now in if now == .background { preview = nil } }
        .onDisappear {
            work?.cancel()
            tunnel?.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func row(_ found: MacFound) -> some View {
        Button { fetch(found) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(found.file.name).foregroundStyle(.primary).lineLimit(2)
                    Text("\((found.path as NSString).deletingLastPathComponent.isEmpty ? "Home" : (found.path as NSString).deletingLastPathComponent) · \(Int64(found.file.size).formatted(.byteCount(style: .file)))")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if fetching?.path == found.path { ProgressView(value: fetching?.done).progressViewStyle(.circular) }
            }
        }
        .disabled(fetching != nil)
    }

    private func search() {
        let words = words.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return }
        run {
            isSearching = true
            defer { isSearching = false }
            results = nil
            let found = try await files().search(words)
            try Task.checkCancellation()
            results = (words, found)
        }
    }

    private func fetch(_ found: MacFound) {
        run {
            fetching = (found.path, 0)
            defer { fetching = nil }
            // A folder of its own, so that the file keeps its name and nothing else is ever written over.
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: found.file.name)
            let size = Double(max(1, found.file.size))
            try await files().download(found.path, to: url) { done in
                Task { @MainActor in if fetching?.path == found.path { fetching?.done = min(1, Double(done) / size) } }
            }
            try Task.checkCancellation()
            preview = url
        }
    }

    /// One piece of work at a time. A new one puts an end to the last.
    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        let last = work
        last?.cancel()
        work = Task {
            await last?.value
            problem = nil
            do { try await body() }
            catch {
                if Task.isCancelled { return }
                problem = switch error {
                case TunnelError.newHost, TunnelError.changedHost, TunnelError.newJumpHost, TunnelError.changedJumpHost, TunnelError.signInRefused:
                    "Open Terminal on this Mac once, to check who it is and sign in. Then search again."
                default: error.localizedDescription
                }
            }
        }
    }

    private func files() async throws -> MacFiles {
        if let tunnel, tunnel.isOpen { return MacFiles(tunnel) }
        let password = try Secrets.password(computer.id)
        if computer.sshSignIn == .password, password == nil || computer.username.isEmpty { throw TunnelError.signInRefused(keyTried: false) }
        let made = try await HelperSetup.reach(computer, password: password)
        if Task.isCancelled { made.close(); throw CancellationError() }
        tunnel = made
        return MacFiles(made)
    }
}
