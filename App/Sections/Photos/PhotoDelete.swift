import SwiftUI
import NowfrogCore

// Deleting photos: the original moves to the Google Drive trash (Recently Deleted brings it back for 30 days) and the
// photo leaves every grid, search, album and count at once (library.json `deleted`) until the PC publishes a manifest
// without it. Each photo is resolved on Drive before the confirmation and exactly that file is trashed after it.

extension PhotosModel {
    /// The deleter over the connected Drive (throws `notConfigured` / `notConnected`).
    func makeDeleter() throws -> PhotoDeleter {
        let client = try originals.trashClient()
        let paths = Dictionary(photos.map { ($0.id, $0.path) }, uniquingKeysWith: { a, _ in a })
        return PhotoDeleter(store: store, trash: client, record: { [weak self] id in await self?.trashRecord(id) }) { paths[$0] }
    }

    private func trashRecord(_ id: String) -> PhotoTrashRecord? {
        rawEntry(id).map { PhotoTrashRecord(entry: $0, edit: edits[id]) }
    }

    /// Trashes a prepared plan, then shows the library without the photos that went.
    func delete(_ plan: PhotoDeletionPlan, with deleter: PhotoDeleter) async -> PhotoDeletionOutcome {
        let out = await deleter.delete(plan, step: step("Deleting"))
        endWork()
        if let b = out.blocking { originals.deleteRefused(b) }
        // Their edits go too: the local recipe, and `<id>.json` / `<id>.jpg` on Drive (the PC trashes its copy of the original).
        await editsDeleted(out.deleted)
        await didDelete(out.deleted)
        return out
    }

    /// "Photo", "Video", "Item" for a count of these ids.
    func deleteNoun(_ ids: [String], _ n: Int) -> String {
        let videos = ids.filter { photo($0)?.isVideo == true }.count
        let noun = videos == 0 ? "Photo" : videos == ids.count ? "Video" : "Item"
        return "\(n) \(noun)\(n == 1 ? "" : "s")"
    }
}

/// Short, readable lines for the Photos screens (the command result keeps the ids).
enum PhotoDeleteText {
    static func reasons(_ failed: [PhotoDeletionOutcome.Failure]) -> String {
        var seen: [String] = []
        for f in failed where !seen.contains(f.reason) { seen.append(f.reason) }
        return seen.prefix(2).joined(separator: "; ")
    }

    static func done(_ out: PhotoDeletionOutcome) -> String {
        if out.deleted.isEmpty, let b = out.blocking { return b.errorDescription ?? "Google Drive failed" }
        let moved = "Moved \(out.deleted.count) to Recently Deleted"
        let stopped = out.stopped > 0 ? ". Stopped: \(out.stopped) not deleted" : ""
        if out.failed.isEmpty { return moved + stopped }
        if out.deleted.isEmpty { return "Not deleted: " + reasons(out.failed) + stopped }
        return "\(moved). \(out.failed.count) not deleted: " + reasons(out.failed) + stopped
    }
}

extension View {
    /// Runs a delete asked for by setting `request` (photo ids): explains why when Drive is not connected, offers to
    /// reconnect when the connection cannot delete yet, resolves the photos, asks once ("Delete 3 Photos"), trashes,
    /// reports partial failures, and calls `onDeleted` with the ids that went.
    /// `confirms` false: the button that set `request` already said how many photos it deletes. `working` follows the
    /// flow from the request to its end.
    func photoDeleteFlow(_ request: Binding<[String]?>, confirms: Bool = true, working: Binding<Bool> = .constant(false),
                         onDeleted: @escaping ([String]) -> Void = { _ in }) -> some View {
        modifier(PhotoDeleteFlow(request: request, confirms: confirms, busy: working, onDeleted: onDeleted))
    }
}

private struct PhotoDeleteFlow: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @Binding var request: [String]?
    let confirms: Bool
    @Binding var busy: Bool
    let onDeleted: ([String]) -> Void
    @State private var askReconnect = false
    @State private var reconnectIDs: [String] = []
    @State private var pending: Pending?
    @State private var working = false
    @State private var done = 0
    @State private var refused = 0

    struct Pending {
        let ids: [String]
        let plan: PhotoDeletionPlan
        let deleter: PhotoDeleter
    }

    private var model: PhotosModel { env.photos }

    func body(content: Content) -> some View {
        content
            .onChange(of: request) { _, ids in
                guard let ids, !ids.isEmpty else { return }
                request = nil
                Task { await start(ids) }
            }
            .onChange(of: working) { _, w in busy = w }
            .alert("Reconnect Google Drive to delete photos", isPresented: $askReconnect) {
                Button("Cancel", role: .cancel) {}
                Button("Reconnect") {
                    let ids = reconnectIDs
                    Task {
                        await model.originals.connect(forDeleting: true)
                        if model.originals.canDelete {
                            await start(ids)
                        } else if let e = model.originals.lastError {
                            model.toast = e
                        }
                    }
                }
            } message: {
                Text("nowfrog can read your photos on Google Drive. To delete, allow it to move photos to the Google Drive trash (you can restore them for 30 days).")
            }
            .confirmationDialog(pending.map { "Delete \(model.deleteNoun($0.ids, $0.plan.count))" } ?? "",
                                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                                titleVisibility: .hidden, presenting: pending) { p in
                Button("Delete \(model.deleteNoun(p.ids, p.plan.count))", role: .destructive) {
                    Task { await finish(p) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { p in
                Text(message(p))
            }
            .sensoryFeedback(.success, trigger: done)
            .sensoryFeedback(.error, trigger: refused)
    }

    private func message(_ p: Pending) -> String {
        let n = p.plan.count
        var m = n == 1 ? "This photo can be restored for 30 days from Collections › Recently Deleted."
            : "These photos can be restored for 30 days from Collections › Recently Deleted."
        if !p.plan.outcome.failed.isEmpty {
            m += " \(p.plan.outcome.failed.count) can't be deleted: " + PhotoDeleteText.reasons(p.plan.outcome.failed)
        }
        return m
    }

    private func start(_ ids: [String]) async {
        guard !working else { return }
        let o = model.originals
        guard o.config != nil else {
            model.toast = "Google Drive is not set up in this build, so photos can't be deleted."
            refused += 1
            return
        }
        guard o.connected else {
            model.toast = "Connect Google Drive in Settings › Photos to delete photos"
            refused += 1
            return
        }
        guard o.canDelete else {
            reconnectIDs = ids
            askReconnect = true
            return
        }
        guard let deleter = try? model.makeDeleter() else {
            model.toast = "Connect Google Drive in Settings › Photos to delete photos"
            refused += 1
            return
        }
        working = true
        defer { working = false }
        let plan = await deleter.prepare(ids, step: model.step("Checking"))
        model.endWork()
        if plan.outcome.stopped > 0 {
            model.toast = "Stopped: nothing deleted"
            refused += 1
            return
        }
        if plan.outcome.blocking == .needsReconnect {
            model.originals.deleteRefused(.needsReconnect)
            reconnectIDs = ids
            askReconnect = true
            return
        }
        guard plan.count > 0 else {
            if let b = plan.outcome.blocking { model.originals.deleteRefused(b) }
            model.toast = "Can't delete: " + PhotoDeleteText.reasons(plan.outcome.failed)
            refused += 1
            return
        }
        let p = Pending(ids: ids, plan: plan, deleter: deleter)
        if confirms { pending = p } else { await finish(p) }
    }

    private func finish(_ p: Pending) async {
        pending = nil
        working = true
        defer { working = false }
        let out = await model.delete(p.plan, with: p.deleter)
        model.toast = PhotoDeleteText.done(out)
        if out.deleted.isEmpty { refused += 1 } else { done += 1 }
        if !out.deleted.isEmpty { onDeleted(out.deleted) }
    }
}

/// Claude's `photos.delete` (confirmed by Andrea in the chat): the same deleter as the Photos screens.
@MainActor
final class PhotoCommandDeleter: PhotoDeleting {
    weak var model: PhotosModel?

    nonisolated func delete(_ ids: [String]) async -> PhotoDeletionOutcome {
        await deleteOnMain(ids)
    }

    private func deleteOnMain(_ ids: [String]) async -> PhotoDeletionOutcome {
        guard let model else {
            return PhotoDeletionOutcome(failed: ids.map { .init(id: $0, reason: "Photos is not ready") })
        }
        if model.photos.isEmpty { await model.refresh() }
        let deleter: PhotoDeleter
        do {
            deleter = try model.makeDeleter()
        } catch {
            let e = (error as? GoogleDriveError) ?? .notConnected
            return PhotoDeletionOutcome(failed: ids.map { .init(id: $0, reason: e.errorDescription ?? "Google Drive failed") }, blocking: e)
        }
        let plan = await deleter.prepare(ids)
        let out = await model.delete(plan, with: deleter)
        if !out.deleted.isEmpty { model.toast = PhotoDeleteText.done(out) }
        return out
    }
}
