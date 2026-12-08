import NowfrogCore
import PhotosUI
import SwiftUI

/// A user playlist (SF `playlist/[id].tsx`): cover page; toolbar Edit/Done and ⋯ (Start radio, Export, Rename, Choose
/// photo, Remove cover, Delete); Remove in swipes; edit mode is a native List with move and delete, the cover button and the name field.
struct PlaylistPage: View {
    let ui: MusicUI
    let id: Int64
    @State private var summary: PlaylistSummary?
    @State private var tracks: [Track] = []
    @State private var loaded = false
    @State private var failed = false
    @State private var editing = false
    @State private var pageColor = PageColor.fallback
    @State private var photo: PhotosPickerItem?
    @State private var pickingPhoto = false
    @State private var naming: NameAlert?
    @State private var confirmDelete = false
    /// Edit writes not finished yet (SF `busy`): Edit stays disabled until they end.
    @State private var pending = 0
    @Environment(\.dismiss) private var dismiss

    private var library: MusicLibrary { ui.music.library }
    private var context: PlayContext { PlayContext(type: .playlist, id: String(id), title: summary?.name ?? "") }

    var body: some View {
        Group {
            if failed {
                SFEmptyState(symbol: "exclamationmark.triangle", title: SFText.t("playlist.readError.title"), retry: { Task { await reload() } })
            } else if loaded && summary == nil {
                SFEmptyState(symbol: "music.note.list", title: SFText.t("playlist.notFound.title"), message: SFText.t("playlist.notFound.message"))
            } else if editing, let summary {
                PlaylistEditor(ui: ui, summary: summary, tracks: $tracks, pending: $pending, pickPhoto: { pickingPhoto = true },
                               removeCover: removeCover)
                    .transition(.opacity)
            } else {
                page
            }
        }
        .animation(.easeInOut(duration: 0.2), value: editing)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let summary {
                    if !editing && !tracks.isEmpty {
                        CollectionDownloadButton(store: ui.downloads, kind: .playlist, id: String(id), title: summary.name, tracks: tracks, onColor: true)
                    }
                    // Edit only with tracks; disabled while edits are still being saved
                    if editing || !tracks.isEmpty {
                        Button(editing ? SFText.t("queue.done") : SFText.t("queue.edit")) { editing.toggle() }
                            .disabled(!editing && pending > 0)
                            .accessibilityHint(editing ? "" : SFText.t("playlist.editHint"))
                    }
                    if !editing { moreMenu }
                }
            }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                do { try await PlaylistCovers.save(item, playlist: id, replacing: summary?.coverPath, library: library) }
                catch { ui.toast.show(SFText.t("menu.coverSaveFailed"), symbol: "exclamationmark.triangle") }
                photo = nil
            }
        }
        .namePrompt($naming) { _, name in rename(name) }
        .confirmationDialog(SFText.t("menu.deleteConfirm.title", ["name": .string(summary?.name ?? "")]), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(SFText.t("menu.delete"), role: .destructive) { delete() }
        }
        .task(id: ui.version) { await reload() }
    }

    private var page: some View {
        CoverPage(pageColor: Color(hexString: pageColor), title: summary?.name ?? "", hasTracks: !tracks.isEmpty,
                  play: { ui.playAll(tracks, context: context) },
                  shuffle: { ui.playAll(tracks, context: context, shuffle: true) }) { size in
            if let summary { PlaylistArtwork(summary: summary, size: size, radius: 0) } else { Color.clear }
        } header: {
            VStack(spacing: 6) {
                CoverHeaderText(title: summary?.name ?? "", meta: SFText.translator.collectionSummary(tracks.map(\.durationSec)))
                CollectionDownloadStatus(store: ui.downloads, kind: .playlist, id: String(id), tracks: tracks, onColor: true)
            }
        } rows: {
            if loaded && tracks.isEmpty {
                SFEmptyState(symbol: "music.note", title: SFText.t("playlist.empty.title"), message: SFText.t("playlist.empty.message"))
            }
            ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                let menu = TrackMenuItems(track: t, ui: ui, extras: AnyView(
                    Button(role: .destructive) { remove(at: i) } label: { Label(SFText.t("playlist.removeFromPlaylist"), systemImage: "minus.circle") }))
                VStack(spacing: 0) {
                    TrackRow(track: t, playing: ui.music.state.queue.current?.id == t.id, liked: ui.isLiked(t), onColor: true,
                             menu: AnyView(menu))
                    OnColorSeparator()
                }
                .onTapGesture { ui.playAll(tracks, from: i, context: context) }
                .contextMenu { menu }
                .trackSwipes(t, ui, trailing: (SFText.t("common.remove"), "trash.fill", { remove(at: i) }))
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            if !tracks.isEmpty {
                Button {
                    ui.discovery.startRadio(.tracks(id: "playlist:\(id)", title: summary?.name ?? "", tracks: tracks))
                } label: { Label(SFText.t("common.startRadio"), systemImage: "dot.radiowaves.left.and.right") }
                CollectionExportMenu(name: summary?.name ?? "", tracks: tracks, ui: ui)
            }
            Button { naming = summary.map { .rename($0) } } label: { Label(SFText.t("playlist.rename"), systemImage: "pencil") }
            Button { pickingPhoto = true } label: { Label(SFText.t("playlist.choosePhoto"), systemImage: "photo.badge.plus") }
            if summary?.coverPath != nil {
                Button(role: .destructive, action: removeCover) { Label(SFText.t("playlist.removeCover"), systemImage: "trash") }
            }
            Button(role: .destructive) { confirmDelete = true } label: { Label(SFText.t("playlist.delete"), systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(SFText.t("playlist.moreActions"))
    }

    private func removeCover() {
        Task {
            do { try await PlaylistCovers.remove(playlist: id, current: summary?.coverPath, library: library) }
            catch { ui.toast.show(SFText.t("menu.coverRemoveFailed"), symbol: "exclamationmark.triangle") }
        }
    }

    private func reload() async {
        do {
            summary = try await library.playlist(id)
            tracks = try await library.playlistTracks(id)
            loaded = true
            failed = false
            if let s = summary {
                let urls = s.coverPath != nil ? [] : (s.artworkUrls.count >= 4 ? [s.artworkUrls[2], s.artworkUrls[3]] : Array(s.artworkUrls.prefix(1)))
                if let url = PlaylistCoverFiles.url(s.coverPath) {
                    // the saved photo is ≤ 1024 px; read off the main thread and cached by path
                    pageColor = await PageColorCache.pageColor([url.absoluteString])
                } else {
                    pageColor = await PageColorCache.pageColor(urls)
                }
            }
        } catch {
            failed = true
        }
    }

    private func remove(at position: Int) {
        let name = summary?.name ?? ""
        Task {
            do {
                try await library.removeFromPlaylist(id, position: position)
                ui.toast.show(SFText.t("playlist.removed", ["name": .string(name)]))
            } catch {
                ui.toast.show(SFText.t("playlist.removeTrackFailed"), symbol: "exclamationmark.triangle")
            }
        }
    }

    private func rename(_ name: String) {
        Task {
            do { try await library.renamePlaylist(id, name) }
            catch LibraryError.emptyName { ui.toast.show(SFText.t("playlist.nameEmpty"), symbol: "exclamationmark.triangle") }
            catch { ui.toast.show(SFText.t("playlist.renameFailed"), symbol: "exclamationmark.triangle") }
        }
    }

    private func delete() {
        guard let s = summary else { return }
        Task {
            do {
                try await library.deletePlaylist(id)
                if let url = PlaylistCoverFiles.url(s.coverPath) { try? FileManager.default.removeItem(at: url) }
                ui.toast.show(SFText.t("playlist.deleted", ["name": .string(s.name)]))
                dismiss()
            } catch {
                ui.toast.show(SFText.t("playlist.deleteFailed"), symbol: "exclamationmark.triangle")
            }
        }
    }
}

/// Edit mode (SF: native SwiftUI List with `.editMode(.active)`, onMove, onDelete): cover button min(300, 0.7·width),
/// radius 12, with a 34 pt photo badge; the name field 22 bold, centred, saved when editing ends.
struct PlaylistEditor: View {
    let ui: MusicUI
    let summary: PlaylistSummary
    @Binding var tracks: [Track]
    @Binding var pending: Int
    let pickPhoto: () -> Void
    let removeCover: () -> Void
    @State private var name = ""
    @State private var coverActions = false
    @State private var width: CGFloat = 390
    @Environment(\.colorScheme) private var scheme

    private var library: MusicLibrary { ui.music.library }

    var body: some View {
        List {
            VStack(spacing: 16) {
                // the iOS action sheet: Choose Photo, Remove Cover (if there is one), Cancel (Apple Music playlist edit)
                Button { coverActions = true } label: {
                    PlaylistArtwork(summary: summary, size: min(300, 0.7 * width), radius: 12)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "photo.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 34, height: 34).glassEffect(.regular, in: Circle()).padding(10)
                        }
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityLabel(SFText.t("playlist.coverLabel"))
                .accessibilityHint(SFText.t("playlist.coverHint"))
                .confirmationDialog("", isPresented: $coverActions, titleVisibility: .hidden) {
                    Button(SFText.t("playlist.choosePhoto"), action: pickPhoto)
                    if summary.coverPath != nil {
                        Button(SFText.t("playlist.removeCover"), role: .destructive, action: removeCover)
                    }
                    Button(SFText.t("common.cancel"), role: .cancel) {}
                }
                TextField(SFText.t("playlist.namePlaceholder"), text: $name)
                    .font(.sf(22, weight: .bold)).multilineTextAlignment(.center)
                    .submitLabel(.done)
                    .onSubmit(saveName)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowSeparator(.hidden)
            .moveDisabled(true).deleteDisabled(true)

            ForEach(Array(tracks.enumerated()), id: \.offset) { _, t in
                TrackRow(track: t, liked: ui.isLiked(t)).listRowInsets(EdgeInsets())
            }
            .onMove(perform: move)
            .onDelete(perform: delete)
        }
        .listStyle(.plain)
        .environment(\.editMode, .constant(.active))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { name = summary.name }
        .onDisappear(perform: saveName)
    }

    private func saveName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != summary.name else { return }
        guard !trimmed.isEmpty else {
            ui.toast.show(SFText.t("playlist.nameEmpty"), symbol: "exclamationmark.triangle")
            name = summary.name
            return
        }
        Task {
            do { try await library.renamePlaylist(summary.id, trimmed) }
            catch { ui.toast.show(SFText.t("playlist.renameFailed"), symbol: "exclamationmark.triangle") }
        }
    }

    private func move(_ source: IndexSet, _ destination: Int) {
        guard let r = PlaylistEdit.applyMove(tracks, sourceIndices: Array(source), destination: destination) else { return }
        tracks = r.rows
        pending += 1
        Task {
            do { try await library.movePlaylistTrack(summary.id, from: r.from, to: r.to) }
            catch { ui.toast.show(SFText.t("playlist.editFailed"), symbol: "exclamationmark.triangle") }
            pending -= 1
        }
    }

    private func delete(_ offsets: IndexSet) {
        guard let r = PlaylistEdit.applyRemove(tracks, indices: Array(offsets)) else { return }
        tracks = r.rows
        pending += 1
        Task {
            do { try await library.removeFromPlaylist(summary.id, position: r.position) }
            catch { ui.toast.show(SFText.t("playlist.removeTrackFailed"), symbol: "exclamationmark.triangle") }
            pending -= 1
        }
    }
}
