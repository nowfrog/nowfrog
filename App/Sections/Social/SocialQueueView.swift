import SwiftUI
import NowfrogCore

enum SocialSheet: Identifiable {
    case compose(channelId: String?)
    case edit(ref: String)
    case bulk
    case settings
    case activity

    var id: String {
        switch self {
        case .compose(let c): return "compose-\(c ?? "")"
        case .edit(let r): return "edit-\(r)"
        case .bulk: return "bulk"
        case .settings: return "settings"
        case .activity: return "activity"
        }
    }
}

/// Social › Queue: the BufferBuddy client. Channels at the top, then the posts waiting, overdue or sent.
/// Works offline: the last copy is shown and changes wait in the sync queue.
struct SocialQueueView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var model = SocialModel()
    @State private var list: SocialList = .upcoming
    @State private var sort: SocialSort = .scheduleAsc
    @State private var query = ""
    @State private var sheet: SocialSheet?
    @State private var showLogin = false

    var body: some View {
        let posts = model.drafts(list, sort: sort, query: query)
        List {
            // The page's field (its own, or the Social group's: `sectionSearchable`), first row of the content.
            PageSearchSection(grouped: true)
            banners
            channelStrip
            Section {
                Picker("List", selection: $list) {
                    ForEach([SocialList.upcoming, .overdue, .archive], id: \.self) { l in
                        Text(listTitle(l)).tag(l)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                if posts.isEmpty {
                    emptyState
                } else {
                    ForEach(posts) { d in
                        NavigationLink {
                            SocialDraftDetailView(model: model, ref: d.ref)
                        } label: {
                            SocialPostRow(draft: d, channel: model.channel(of: d), staging: model.store.stagingDirectory)
                        }
                    }
                }
            } header: {
                listHeader(count: posts.count)
            } footer: {
                listFooter
            }
            if !model.activity.isEmpty, list == .upcoming, query.isEmpty {
                Section("Recent activity") {
                    ForEach(model.activity.prefix(3)) { e in
                        SocialActivityRow(event: e)
                    }
                    Button("All activity") { sheet = .activity }
                }
            }
        }
        .listStyle(.insetGrouped)
        .sectionSearchable($query, prompt: "Search posts")
        .refreshable { await model.refresh(env) }
        .overlay(alignment: .bottom) { workingBanner }
        .toolbar { toolbar }
        .sheet(item: $sheet) { s in sheetView(s) }
        .sheet(isPresented: $showLogin, onDismiss: { Task { await model.refresh(env) } }) {
            LoginSheet(service: .bufferbuddy)
        }
        .alert("Queue", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.notice ?? "")
        }
        .task {
            await model.start(env)
            if model.lastPull == nil || Date().timeIntervalSince(model.lastPull ?? .distantPast) > 120 {
                await model.refresh(env)
            }
        }
    }

    // MARK: Pieces

    @ViewBuilder private var banners: some View {
        if !model.loggedIn {
            Section {
                Label("Log in to BufferBuddy to see and send your posts. What you write now waits on the phone.",
                      systemImage: "person.crop.circle.badge.exclamationmark")
                Button("Log In") { showLogin = true }
            }
        }
        if model.loaded, model.version == 1 {
            Section {
                Label {
                    Text("The server runs the first BufferBuddy. Posts, the queue and Check & Fill work; channel settings, retiring a channel, per-channel fill and Clear Archive need the update (backend/bufferbuddy/DEPLOY.md).")
                } icon: {
                    Image(systemName: "arrow.up.circle").foregroundStyle(.orange)
                }
                .font(.footnote)
            }
        }
        if model.state.overChannelLimit {
            Section {
                Label("Buffer's \(model.state.plan.name.capitalized) plan allows \(model.state.plan.maxChannels ?? 3) channels. Retire one in Settings.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.footnote)
            }
        }
    }

    @ViewBuilder private var channelStrip: some View {
        let channels = model.state.activeChannels
        if !channels.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        SocialAllChannelsCard(selected: model.channelFilter == nil, counts: model.counts(channel: nil))
                            .onTapGesture { model.channelFilter = nil }
                        ForEach(channels) { ch in
                            SocialChannelCard(channel: ch, plan: model.state.plan, isDefault: ch.id == model.defaultChannel,
                                              counts: model.counts(channel: ch.id), selected: model.channelFilter == ch.id)
                                .onTapGesture { model.channelFilter = model.channelFilter == ch.id ? nil : ch.id }
                                .contextMenu {
                                    Button("New Post", systemImage: "square.and.pencil") { sheet = .compose(channelId: ch.id) }
                                    Button("Check & Fill", systemImage: "arrow.triangle.2.circlepath") {
                                        Task { await model.fill(channelId: ch.id, env: env) }
                                    }
                                    .disabled(model.isLegacy && ch.id != model.defaultChannel)
                                }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                Text("Buffer \(model.state.plan.name.capitalized) plan: up to \(model.state.plan.maxQueuePerChannel) scheduled posts per channel, \(model.state.plan.maxChannels.map(String.init) ?? "unlimited") channels. More posts wait here and Check & Fill tops each queue up.")
            }
        }
    }

    private func listTitle(_ l: SocialList) -> String {
        let c = model.counts(channel: model.channelFilter)
        switch l {
        case .upcoming: return "Upcoming"
        case .overdue: return c.overdue > 0 ? "Overdue \(c.overdue)" : "Overdue"
        case .archive: return "Archive"
        case .all: return "All"
        }
    }

    private func listHeader(count: Int) -> some View {
        HStack {
            Text(model.channelFilter.flatMap { model.channel($0)?.title } ?? "All channels")
            Spacer()
            Text("\(count)")
        }
    }

    @ViewBuilder private var listFooter: some View {
        switch list {
        case .overdue:
            Text("Not sent and their time passed. Retry lets the filler pick a new time, or give one.")
        case .archive:
            Text("Sent to Buffer with a date that passed, or published. Clear Archive removes only these.")
        default:
            if let last = model.lastPull {
                Text("Updated \(last.formatted(.relative(presentation: .named)))\(model.pendingCount > 0 ? " · \(model.pendingCount) changes waiting to sync" : "")")
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch list {
        case .upcoming:
            VStack(alignment: .leading, spacing: 8) {
                Text("Nothing waiting.").font(.headline)
                Text("Write a post or add many at once with Bulk Upload (also from Shortcuts: “Add Post to Queue”).")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("New Post") { sheet = .compose(channelId: model.channelFilter) }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
            .padding(.vertical, 8)
        case .overdue: Text("Nothing overdue.").foregroundStyle(.secondary)
        default: Text("Nothing here yet.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var workingBanner: some View {
        if let w = model.working {
            HStack(spacing: 8) {
                ProgressView()
                Text(w).font(.subheadline)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 16)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Check & Fill", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await model.fill(channelId: model.isLegacy ? nil : model.channelFilter, env: env) }
                }
                Button("Bulk Upload", systemImage: "square.stack.3d.up") { sheet = .bulk }
                Picker("Sort", selection: $sort) {
                    ForEach(SocialSort.allCases, id: \.self) { s in Text(s.title).tag(s) }
                }
                Button("Activity", systemImage: "clock.arrow.circlepath") { sheet = .activity }
                Button("Channels & Settings", systemImage: "gearshape") { sheet = .settings }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                sheet = .compose(channelId: model.channelFilter)
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .accessibilityLabel("New Post")
        }
    }

    @ViewBuilder private func sheetView(_ s: SocialSheet) -> some View {
        switch s {
        case .compose(let c): SocialComposeView(model: model, editing: nil, channelId: c)
        case .edit(let ref): SocialComposeView(model: model, editing: model.draft(ref), channelId: nil)
        case .bulk: SocialBulkView(model: model)
        case .settings: SocialSettingsView(model: model)
        case .activity: SocialActivityView(model: model)
        }
    }
}

// MARK: Rows and cards

struct SocialPostRow: View {
    let draft: SocialDraft
    let channel: SocialChannel?
    let staging: URL

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SocialThumbnail(draft: draft, staging: staging)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.text.isEmpty ? "No text" : draft.text)
                    .font(.subheadline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let channel {
                        Label(channel.title, systemImage: channel.rules.symbol)
                            .foregroundStyle(channel.tint)
                            .lineLimit(1)
                    } else if let name = draft.channelName {
                        Text(name)
                    }
                    SocialStatusBadge(draft: draft)
                    if draft.syncPending {
                        Image(systemName: "icloud.and.arrow.up").foregroundStyle(.secondary).accessibilityLabel("Waiting to sync")
                    }
                }
                .font(.caption)
                Text(SocialFormat.when(draft))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let e = draft.lastError, draft.status == .failed {
                    Text(e).font(.caption).foregroundStyle(.red).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct SocialStatusBadge: View {
    let draft: SocialDraft

    var body: some View {
        let label = SocialSearch.statusLabel(draft, now: Date())
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color(label).opacity(0.15), in: Capsule())
            .foregroundStyle(color(label))
    }

    private func color(_ label: String) -> Color {
        switch label {
        case "Failed", "Overdue": return .red
        case "In Buffer", "Sending": return .blue
        case "Published", "Sent": return .green
        default: return .secondary
        }
    }
}

struct SocialThumbnail: View {
    let draft: SocialDraft
    let staging: URL

    var body: some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let local = draft.localMedia.first {
                if local.type == .image, let img = UIImage(contentsOfFile: staging.appendingPathComponent(local.fileName).path) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: local.type == .video ? "video" : "photo").foregroundStyle(.secondary)
                }
            } else if let m = draft.media.first {
                if m.type == .image, let url = URL(string: m.url) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else { Image(systemName: "photo").foregroundStyle(.secondary) }
                    }
                } else {
                    Image(systemName: "video.fill").foregroundStyle(.secondary)
                }
            } else {
                Image(systemName: "text.alignleft").foregroundStyle(.secondary)
            }
            if draft.media.count + draft.localMedia.count > 1 {
                Text("\(draft.media.count + draft.localMedia.count)")
                    .font(.caption2.bold())
                    .padding(3)
                    .background(.black.opacity(0.6), in: Circle())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(3)
            }
        }
    }
}

struct SocialAllChannelsCard: View {
    let selected: Bool
    let counts: SocialCounts

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("All", systemImage: "square.grid.2x2").font(.subheadline.weight(.semibold))
            Text("\(counts.pending + counts.failed) waiting").font(.caption).foregroundStyle(.secondary)
            Text("\(counts.queued) in Buffer").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 120, height: 104, alignment: .topLeading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
    }
}

struct SocialChannelCard: View {
    let channel: SocialChannel
    let plan: SocialPlan
    let isDefault: Bool
    let counts: SocialCounts
    let selected: Bool

    var body: some View {
        let numbers = SocialQueries.queueNumbers(channel)
        let max = Swift.min(channel.maxQueue, plan.maxQueuePerChannel)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: channel.rules.symbol).foregroundStyle(channel.tint)
                Text(channel.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            ProgressView(value: Double(Swift.min(numbers.size ?? 0, max)), total: Double(Swift.max(max, 1)))
                .tint(channel.tint)
            Text(numbers.size.map { "\($0)/\(max) in Buffer" } ?? "–/\(max) in Buffer")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text("\(counts.pending + counts.failed) waiting")
                if counts.overdue > 0 { Text("· \(counts.overdue) late").foregroundStyle(.red) }
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                if channel.usesReminders { Image(systemName: "bell.badge").accessibilityLabel("Reminder publishing") }
                if !channel.fillerEnabled { Image(systemName: "pause.circle").accessibilityLabel("Auto-fill off") }
                if channel.isQueuePaused || channel.problem != nil {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        .accessibilityLabel(channel.problem ?? "Queue paused in Buffer")
                }
                if isDefault { Image(systemName: "star.fill").accessibilityLabel("Default channel") }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 168, height: 104, alignment: .topLeading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? channel.tint : .clear, lineWidth: 2))
        .accessibilityElement(children: .combine)
    }
}

struct SocialActivityRow: View {
    let event: ActivityEvent

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.subheadline).lineLimit(1)
                Text("\(verb) · \(event.at.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var verb: String {
        switch event.kind {
        case .queued: return "Sent to Buffer"
        case .published: return "Published"
        case .created: return "Written"
        default: return event.kind.rawValue.capitalized
        }
    }

    private var symbol: String {
        switch event.kind {
        case .queued: return "tray.and.arrow.up"
        case .published: return "checkmark.seal"
        default: return "square.and.pencil"
        }
    }
}

enum SocialFormat {
    static func when(_ d: SocialDraft) -> String {
        if d.status == .published, let p = d.publishedAt ?? d.scheduledAt {
            return "Published \(p.formatted(date: .abbreviated, time: .shortened))"
        }
        if let at = d.scheduledAt { return at.formatted(date: .abbreviated, time: .shortened) }
        if d.status == .queued { return "In Buffer's queue" }
        return "Next free slot"
    }
}
