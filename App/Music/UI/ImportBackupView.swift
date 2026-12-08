import NowfrogCore
import SwiftUI
import UniformTypeIdentifiers

/// Import a Spotifrog backup (spotifrog-backup.json): parse and validate first, show what's inside, then replace
/// nowfrog's music library in one transaction (nothing changes if anything fails).
struct ImportBackupView: View {
    let music: MusicService
    @State private var picking = false
    @State private var pending: LibrarySnapshot?
    @State private var imported: LibrarySnapshot?
    @State private var message: String?
    @State private var working = false
    @State private var current: LibrarySnapshot?

    var body: some View {
        List {
            if let current {
                Section(SFText.t("import.current")) { counts(current) }
            }
            Section {
                Button(SFText.t("import.choose")) { picking = true }.disabled(working)
            } footer: {
                Text(SFText.t("import.replaceWarning"))
            }
            if let pending {
                Section(SFText.t("import.inBackup")) {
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
        pending = nil; message = nil
        working = true
        defer { working = false }
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            switch await MusicService.parseBackup(data) {
            case .success(let s): pending = s
            case .failure(let e): message = describe(e)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func confirm() async {
        guard let s = pending else { return }
        working = true
        defer { working = false }
        do {
            try await music.importBackup(s)
            imported = s
            pending = nil
            current = try? await music.library.snapshot()
            message = "\(SFText.t("import.done")): \(s.tracks.count) \(SFText.t("count.tracks").lowercased()), \(s.plays.count) \(SFText.t("count.plays").lowercased())."
        } catch {
            message = error.localizedDescription
        }
    }

    /// Same messages as Spotifrog's parseBackup (`SF/src/core/backup/format.ts`).
    private func describe(_ e: BackupError) -> String {
        func damaged(_ what: String) -> String { SFText.t("backup.invalid.damaged", ["detail": .string("\(e.path): \(what)")]) }
        switch e.reason {
        case .invalidJSON: return SFText.t("backup.invalid.json")
        case .notABackup: return SFText.t("backup.invalid.notBackup")
        case .badVersion: return SFText.t("backup.invalid.version")
        case .newer(let v): return SFText.t("backup.invalid.newer", ["version": .string(String(v))])
        case .badDate: return damaged(SFText.t("backup.invalid.date"))
        case .notAnObject: return damaged(SFText.t("backup.invalid.object"))
        case .notAList: return damaged(SFText.t("backup.invalid.list"))
        case .notAString: return damaged(SFText.t("backup.invalid.string"))
        case .emptyString: return damaged(SFText.t("backup.invalid.emptyString"))
        case .notANumber: return damaged(SFText.t("backup.invalid.number"))
        case .notABoolean: return damaged(SFText.t("backup.invalid.boolean"))
        case .notStrings: return damaged(SFText.t("backup.invalid.strings"))
        case .notAPositiveInteger: return damaged(SFText.t("backup.invalid.positiveInteger"))
        case .duplicate(let k): return damaged(SFText.t("backup.invalid.duplicate", ["key": .string(k)]))
        case .unknownTrack(let id): return damaged(SFText.t("backup.invalid.unknownTrack", ["id": .string(id)]))
        }
    }
}
