import NowfrogCore
import SwiftUI
import UniformTypeIdentifiers

/// Import a Spotifrog backup (spotifrog-backup.json): parse and validate first, show what's inside, then replace
/// nowfrog's music library in one transaction (nothing changes if anything fails).
struct ImportBackupView: View {
    let music: MusicService
    @State private var picking = false
    @State private var pending: LibrarySnapshot?
    @State private var pendingData: Data?
    @State private var imported: LibrarySnapshot?
    @State private var message: String?
    @State private var working = false
    @State private var current: LibrarySnapshot?

    var body: some View {
        List {
            if let current {
                Section(SFText.italian ? "Libreria attuale" : "Current library") { counts(current) }
            }
            Section {
                Button(SFText.t("import.choose")) { picking = true }.disabled(working)
            } footer: {
                Text(SFText.t("import.replaceWarning"))
            }
            if let pending {
                Section(SFText.italian ? "Nel backup" : "In the backup") {
                    counts(pending)
                    Button(SFText.t("import.confirm"), role: .destructive) { Task { await confirm() } }.disabled(working)
                }
            }
            if let message {
                Section { Text(message) }
            }
        }
        .overlay { if working { ProgressView() } }
        .navigationTitle(SFText.t("import.title"))
        .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { result in
            Task { await load(result) }
        }
        .task { current = try? await music.library.snapshot() }
    }

    @ViewBuilder
    private func counts(_ s: LibrarySnapshot) -> some View {
        LabeledContent(SFText.t("count.tracks"), value: "\(s.tracks.count)")
        LabeledContent(SFText.t("count.liked"), value: "\(s.liked.count)")
        LabeledContent(SFText.t("count.playlists"), value: "\(s.playlists.count)")
        LabeledContent(SFText.t("count.artists"), value: "\(s.followedArtists.count)")
        LabeledContent(SFText.t("count.albums"), value: "\(s.savedAlbums.count)")
        LabeledContent(SFText.t("count.plays"), value: "\(s.plays.count)")
    }

    private func load(_ result: Result<URL, Error>) async {
        pending = nil; pendingData = nil; message = nil
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            switch SpotifrogBackup.parse(data) {
            case .success(let s): pending = s; pendingData = data
            case .failure(let e): message = "\(SFText.t("import.invalid")): \(describe(e))"
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func confirm() async {
        guard let data = pendingData else { return }
        working = true
        defer { working = false }
        do {
            let s = try await music.importBackup(data)
            imported = s
            pending = nil; pendingData = nil
            current = try? await music.library.snapshot()
            message = "\(SFText.t("import.done")): \(s.tracks.count) \(SFText.t("count.tracks").lowercased()), \(s.plays.count) \(SFText.t("count.plays").lowercased())."
        } catch {
            message = error.localizedDescription
        }
    }

    private func describe(_ e: BackupError) -> String {
        let where_ = e.path.isEmpty ? "" : " (\(e.path))"
        switch e.reason {
        case .invalidJSON: return "JSON" + where_
        case .notABackup: return SFText.italian ? "non è un backup di Spotifrog" : "not a Spotifrog backup"
        case .newer(let v): return (SFText.italian ? "versione più recente" : "newer version") + " \(v)"
        case .unknownTrack(let id): return "\(id)" + where_
        case .duplicate(let k): return "\(k)" + where_
        default: return "\(e.reason)" + where_
        }
    }
}
