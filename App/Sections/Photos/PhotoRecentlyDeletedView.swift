import SwiftUI
import NowfrogCore

// Recently Deleted, like Apple Photos: deleted photos wait here for 30 days with what the phone knew about them
// (PhotoTrash.swift); their originals are in the Google Drive trash.

extension PhotosModel {
    /// Brings photos back from the Google Drive trash, with their favorite, title, albums and edits.
    func restoreDeleted(_ ids: [String]) async {
        guard let keeper = trashKeeper() else { return }
        let out = await keeper.restore(ids, step: step("Restoring"))
        endWork()
        if let b = out.blocking { originals.deleteRefused(b) }
        let done = out.done.map(\.id)
        for t in out.done { if let e = t.edit { try? await editStore.save(e) } }
        edits = await editStore.all()
        await didRestore(done)
        updateEditLooks()
        syncEdits()
        toast = trashText(out, "Restored \(done.count)")
    }

    /// Deletes photos in Recently Deleted for good, here and on Google Drive.
    func deleteForever(_ ids: [String]) async {
        guard let keeper = trashKeeper() else { return }
        let out = await keeper.deleteForever(ids, step: step("Deleting"))
        endWork()
        if let b = out.blocking { originals.deleteRefused(b) }
        await refreshLibrary()
        forgetLocally(out.done.map(\.entry))
        toast = trashText(out, "Deleted \(out.done.count)")
    }

    /// Photos whose 30 days are over leave the phone (Google Drive empties them from its trash by itself).
    func expireTrash() async {
        let now = Date()
        guard library.trash.contains(where: { $0.expires <= now }) else { return }
        let expire: @Sendable (inout PhotoLibraryState) -> [PhotoTrashed] = { $0.expireTrash(now: now) }
        let over = (try? await store.update(expire)) ?? []
        await refreshLibrary()
        forgetLocally(over.map(\.entry))
    }

    private func trashKeeper() -> PhotoTrashKeeper? {
        do {
            return PhotoTrashKeeper(store: store, drive: try originals.trashClient())
        } catch {
            toast = "Connect Google Drive in Settings › Photos first"
            return nil
        }
    }

    private func trashText(_ out: PhotoTrashOutcome, _ done: String) -> String {
        let stopped = out.stopped > 0 ? ". Stopped: \(out.stopped) left in Recently Deleted" : ""
        if out.failed.isEmpty { return done + stopped }
        let why = "\(out.failed.count) failed: " + PhotoDeleteText.reasons(out.failed)
        return (out.done.isEmpty ? why : "\(done). \(why)") + stopped
    }

    /// Every copy of these photos on the phone: the cached original, video parts, key photos, edited thumbnails.
    private func forgetLocally(_ entries: [PhotoEntry]) {
        guard !entries.isEmpty else { return }
        let cache = originals.cache, parts = originals.videoParts, edited = Self.editedThumbnails
        for e in entries {
            PhotoViewerImages.forget(e.id)
            keyImages.removeObject(forKey: e.id as NSString)
        }
        thumbs.forget(entries.map(\.id))
        let thumbs = self.thumbs
        Task { await thumbs.erase(entries) }
        Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: edited, includingPropertiesForKeys: nil)) ?? []
            for e in entries {
                cache.remove(e.id)
                let video = e.id + "." + (e.path as NSString).pathExtension
                cache.remove(video)
                VideoPartialFile.discard(directory: parts, key: video)
                PhotoKeyDisk.remove(e.id)
                for f in files where f.lastPathComponent.hasPrefix(e.id + "-") { try? FileManager.default.removeItem(at: f) }
            }
        }
    }
}

/// Collections › Recently Deleted.
struct PhotoRecentlyDeletedScreen: View {
    @Environment(AppEnvironment.self) private var env
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var shown: PhotoTrashed?
    @State private var erasing: [String] = []
    @State private var working = false

    private var model: PhotosModel { env.photos }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        let list = Array(model.library.trash.reversed())
        Group {
            if list.isEmpty {
                ContentUnavailableView("No Recently Deleted Photos", systemImage: "trash",
                                       description: Text("Photos you delete stay here for 30 days."))
            } else {
                ScrollView {
                    Text("Photos stay here for 30 days, then they are deleted for good. Emptying the Google Drive trash deletes them too.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(list) { cell($0) }
                    }
                    .animation(.snappy, value: list.map(\.id))
                    Text(PhotoCount.text(photos: list.count { !$0.entry.isVideo }, videos: list.count { $0.entry.isVideo }))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 14)
                }
            }
        }
        .navigationTitle(selecting && !selection.isEmpty ? "\(selection.count) Selected" : "Recently Deleted")
        .navigationSubtitle(selecting || list.isEmpty ? "" : "\(list.count.formatted()) Item\(list.count == 1 ? "" : "s")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !list.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selecting ? "Done" : "Select") {
                        withAnimation(.snappy) {
                            selecting.toggle()
                            selection = []
                        }
                    }
                    .fontWeight(selecting ? .semibold : .regular)
                }
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if selecting && !list.isEmpty { bar(list) }
        }
        .overlay(alignment: .bottom) { PhotoToast() }
        .fullScreenCover(item: $shown) { t in
            PhotoDeletedPreview(item: t) { restore in
                shown = nil
                if restore { run([t.id], restore: true) } else { run([t.id], restore: false) }
            }
            .environment(env)
        }
        .confirmationDialog("Delete for good?", isPresented: Binding(get: { !erasing.isEmpty }, set: { if !$0 { erasing = [] } }),
                            titleVisibility: .hidden, presenting: erasing.isEmpty ? nil : erasing) { ids in
            Button("Delete \(ids.count) Item\(ids.count == 1 ? "" : "s")", role: .destructive) { run(ids, restore: false) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This can't be undone: the original is deleted from Google Drive too.")
        }
    }

    private func cell(_ t: PhotoTrashed) -> some View {
        let picked = selection.contains(t.id)
        let days = t.daysLeft(now: Date())
        return Button {
            if selecting {
                if picked { selection.remove(t.id) } else { selection.insert(t.id) }
            } else {
                shown = t
            }
        } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { PhotoThumb(entry: t.entry) }
                .overlay(alignment: .bottom) {
                    HStack(spacing: 4) {
                        if t.entry.isVideo { Image(systemName: "video.fill") }
                        Text("\(days) day\(days == 1 ? "" : "s")")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                }
                .overlay(alignment: .topTrailing) {
                    if selecting {
                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, picked ? Color.accentColor : Color.white)
                            .font(.title3)
                            .shadow(color: .black.opacity(0.3), radius: 2)
                            .padding(6)
                    }
                }
                .opacity(picked ? 0.75 : 1)
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(t.entry.isVideo ? "Video" : "Photo"), \(days) day\(days == 1 ? "" : "s") left")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func bar(_ list: [PhotoTrashed]) -> some View {
        // Nothing selected: both act on everything, as the labels say.
        let ids = selection.isEmpty ? list.map(\.id) : list.map(\.id).filter(selection.contains)
        let all = selection.isEmpty ? " All" : ""
        return HStack(spacing: 12) {
            Button(role: .destructive) { erasing = ids } label: {
                Text("Delete\(all)").frame(maxWidth: .infinity).frame(height: 50)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
            .foregroundStyle(.red)
            Button { run(ids, restore: true) } label: {
                Group { if working { ProgressView() } else { Text("Restore\(all)") } }
                    .frame(maxWidth: .infinity).frame(height: 50)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .font(.body.weight(.semibold))
        .disabled(working)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    private func run(_ ids: [String], restore: Bool) {
        guard !working else { return }
        working = true
        Task {
            if restore { await model.restoreDeleted(ids) } else { await model.deleteForever(ids) }
            working = false
            selection = []
            if model.library.trash.isEmpty { selecting = false }
        }
    }
}

/// One deleted photo, full screen: the original when the phone still has it, else its thumbnail.
private struct PhotoDeletedPreview: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let item: PhotoTrashed
    /// true = restore, false = delete for good (confirmed here).
    let act: (Bool) -> Void
    @State private var image: UIImage?
    @State private var erasing = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .navigationTitle(item.entry.takenDate()?.formatted(date: .abbreviated, time: .shortened) ?? "No Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Delete", role: .destructive) { erasing = true }.tint(.red)
                    Spacer()
                    Button("Restore") { act(true) }
                }
            }
            .confirmationDialog("Delete for good?", isPresented: $erasing, titleVisibility: .hidden) {
                Button("Delete \(item.entry.isVideo ? "Video" : "Photo")", role: .destructive) { act(false) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can't be undone: the original is deleted from Google Drive too.")
            }
        }
        .preferredColorScheme(.dark)
        .task {
            let model = env.photos
            image = await model.thumbs.image(for: item.entry)
            guard !item.entry.isVideo, let url = await model.originals.cachedURL(item.entry) else { return }
            if let big = await Task.detached(priority: .userInitiated, operation: { downsample(url: url, maxPixel: 2400) }).value { image = big }
        }
    }
}
