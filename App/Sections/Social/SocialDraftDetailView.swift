import SwiftUI
import NowfrogCore

/// One post: its media and text, where it stands, and what can be done with it.
struct SocialDraftDetailView: View {
    let model: SocialModel
    let ref: String

    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var confirmDelete = false
    @State private var retrying = false
    @State private var retryAt = Date().addingTimeInterval(3600)
    @State private var retryWithTime = false

    var body: some View {
        if let d = model.draft(ref) {
            content(d)
        } else {
            ContentUnavailableView("Post not found", systemImage: "questionmark.square.dashed",
                                   description: Text("It was deleted or moved."))
        }
    }

    private func content(_ d: SocialDraft) -> some View {
        let channel = model.channel(of: d)
        let retired = channel?.isRetired == true
        let list = SocialQueries.list(of: d, now: Date())
        let canEdit = d.status.isUnsent && !retired
        return List {
            if !(d.media.isEmpty && d.localMedia.isEmpty) {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(d.media, id: \.url) { m in
                                SocialMediaTile(item: .remote(m), staging: model.store.stagingDirectory, size: 160)
                            }
                            ForEach(d.localMedia, id: \.fileName) { m in
                                SocialMediaTile(item: .local(m), staging: model.store.stagingDirectory, size: 160)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            }
            Section {
                Text(d.text.isEmpty ? "No text" : d.text)
                    .textSelection(.enabled)
                if let c = Self.firstComment(d) {
                    LabeledContent("First comment", value: c)
                }
            }
            Section {
                if let channel {
                    LabeledContent("Channel") {
                        Label(channel.title + (retired ? " (retired)" : ""), systemImage: channel.rules.symbol)
                            .foregroundStyle(channel.tint)
                    }
                } else if let name = d.channelName {
                    LabeledContent("Channel", value: name)
                }
                LabeledContent("Status") { SocialStatusBadge(draft: d) }
                LabeledContent("Time", value: SocialFormat.when(d))
                LabeledContent("Written", value: d.createdAt.formatted(date: .abbreviated, time: .shortened))
                if let p = d.postedAt { LabeledContent("Sent to Buffer", value: p.formatted(date: .abbreviated, time: .shortened)) }
                if let p = d.publishedAt { LabeledContent("Published", value: p.formatted(date: .abbreviated, time: .shortened)) }
                if d.attempts > 0 { LabeledContent("Attempts", value: "\(d.attempts)") }
                if channel?.usesReminders == true, d.status == .queued {
                    Text("Buffer will send a reminder to your phone at the time; finish the post in the Buffer app.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if d.syncPending {
                    Label("Waiting to sync", systemImage: "icloud.and.arrow.up").foregroundStyle(.secondary)
                }
            }
            if let e = d.lastError, d.status == .failed || d.status.isUnsent {
                Section("Last error") { Text(e).foregroundStyle(.red) }
            }
            actions(d, channel: channel, retired: retired, list: list, canEdit: canEdit)
        }
        .navigationTitle(d.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if canEdit { Button("Edit") { editing = true } }
            }
        }
        .sheet(isPresented: $editing) { SocialComposeView(model: model, editing: d, channelId: nil) }
        .sheet(isPresented: $retrying) { retrySheet(d) }
        .confirmationDialog("Delete this post?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    if await model.perform(.delete(ref: d.ref)) { dismiss() }
                }
            }
        } message: {
            Text(d.status == .queued && list == .upcoming ? "It is also removed from Buffer's queue." : "This can't be undone.")
        }
    }

    @ViewBuilder
    private func actions(_ d: SocialDraft, channel: SocialChannel?, retired: Bool, list: SocialList, canEdit: Bool) -> some View {
        Section {
            if retired {
                Text("This channel is retired: its posts are kept read-only. Move unsent ones to another channel or delete them.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if d.status == .failed || list == .overdue {
                Button("Retry", systemImage: "arrow.clockwise") { retrying = true }
                    .disabled(retired)
            }
            if d.status.isUnsent, !retired {
                Button("Send Now", systemImage: "paperplane") {
                    Task { await model.sendNow(d, env: env) }
                }
                .disabled(model.isLegacy || d.syncPending)
            }
            if d.status == .queued, list == .upcoming, !retired {
                Button("Take Back from Buffer", systemImage: "tray.and.arrow.down") {
                    Task { await model.perform(.unqueue(ref: d.ref)) }
                }
            }
            if d.status.isUnsent {
                Menu {
                    ForEach(model.postableChannels.filter { $0.id != channel?.id }) { ch in
                        Button(ch.title) { Task { await model.perform(.move(refs: [d.ref], channelId: ch.id)) } }
                    }
                } label: {
                    Label("Move to Channel", systemImage: "arrow.right.arrow.left")
                }
                .disabled(model.isLegacy)
            }
            Menu {
                ForEach(model.postableChannels) { ch in
                    Button(ch.title) {
                        Task { await model.perform(.duplicate(ref: d.ref, clientId: UUID().uuidString.lowercased(), channelId: ch.id)) }
                    }
                }
            } label: {
                Label("Duplicate to…", systemImage: "plus.square.on.square")
            }
            Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
        } footer: {
            if model.isLegacy { Text("Send Now and Move need BufferBuddy 2 on the server.") }
        }
    }

    static func firstComment(_ d: SocialDraft) -> String? {
        for options in d.platformMetadata.values {
            if case .string(let c)? = options["firstComment"], !c.isEmpty { return c }
        }
        return nil
    }

    private func retrySheet(_ d: SocialDraft) -> some View {
        NavigationStack {
            Form {
                Toggle("Choose a new time", isOn: $retryWithTime)
                if retryWithTime {
                    DatePicker("Time", selection: $retryAt, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                }
                Text(retryWithTime ? "The post goes back to the pool with this time." : "The post goes back to the pool and Check & Fill gives it the next free slot.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("Retry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { retrying = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Retry") {
                        let at: Date? = retryWithTime ? retryAt : nil
                        retrying = false
                        Task { await model.perform(.retry(ref: d.ref, setSchedule: true, scheduledAt: at)) }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
