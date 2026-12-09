import SwiftUI
import NowfrogCore

/// Channels & Settings: the Buffer plan, each channel's settings, retired channels, the daily check, the server.
struct SocialSettingsView: View {
    let model: SocialModel
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var organizations: [SocialOrganization] = []
    @State private var confirmClear = false
    @State private var showLogin = false

    var body: some View {
        NavigationStack {
            Form {
                planSection
                channelsSection
                if !model.state.retiredChannels.isEmpty { retiredSection }
                fillSection
                bufferSection
                serverSection
            }
            .navigationTitle("Channels & Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .overlay(alignment: .bottom) {
                if let w = model.working {
                    HStack { ProgressView(); Text(w) }
                        .padding(12)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 12)
                }
            }
            .alert("Queue", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.notice ?? "")
            }
            .confirmationDialog("Clear the archive of every channel?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Archive", role: .destructive) { Task { await model.perform(.clearArchive(channelId: nil)) } }
            } message: {
                Text("Removes posts already sent or published, and their media. Unsent posts are kept.")
            }
            .sheet(isPresented: $showLogin, onDismiss: { Task { await model.refresh(env) } }) {
                LoginSheet(service: .bufferbuddy)
            }
        }
    }

    // MARK: Sections

    private var planSection: some View {
        let plan = model.state.plan
        return Section {
            LabeledContent("Buffer plan", value: plan.name.capitalized)
            LabeledContent("Channels", value: "\(model.state.activeChannels.count) of \(plan.maxChannels.map(String.init) ?? "unlimited")")
            LabeledContent("Scheduled posts", value: "\(plan.maxQueuePerChannel) per channel")
            if !model.isLegacy {
                Menu("Change Plan") {
                    Button("Free (3 channels, 10 posts each)") { Task { await model.setPlan("free", env: env) } }
                    Button("Paid (no channel limit, 2,000 posts each)") { Task { await model.setPlan("paid", env: env) } }
                }
            }
        } header: {
            Text("Plan")
        } footer: {
            Text("Buffer's free plan keeps at most \(plan.maxQueuePerChannel) scheduled posts in each channel's queue. BufferBuddy keeps the rest and tops the queue up.")
        }
    }

    private var channelsSection: some View {
        Section {
            ForEach(model.state.activeChannels) { ch in
                NavigationLink {
                    SocialChannelSettingsView(model: model, channelId: ch.id)
                } label: {
                    SocialChannelSettingsRow(channel: ch, isDefault: ch.id == model.defaultChannel)
                }
            }
            Button("Refresh from Buffer", systemImage: "arrow.clockwise") {
                Task { await model.refreshChannels(env: env) }
            }
        } header: {
            Text("Channels")
        } footer: {
            Text("Channels are connected in Buffer. A channel you no longer use can be retired: its history stays, read-only.")
        }
    }

    private var retiredSection: some View {
        Section("Retired") {
            ForEach(model.state.retiredChannels) { ch in
                NavigationLink {
                    SocialChannelSettingsView(model: model, channelId: ch.id)
                } label: {
                    SocialChannelSettingsRow(channel: ch, isDefault: false)
                }
            }
        }
    }

    @ViewBuilder private var fillSection: some View {
        Section {
            Toggle("Daily check", isOn: Binding(
                get: { model.state.dailyCronEnabled },
                set: { on in Task { await model.perform(.config(SocialConfigPatch(dailyCronEnabled: on))) } }))
            if model.state.dailyCronEnabled, !model.isLegacy {
                Picker("Time", selection: Binding(
                    get: { model.state.cronHourUtc },
                    set: { h in Task { await model.perform(.config(SocialConfigPatch(cronHourUtc: h))) } })) {
                    ForEach(0..<24, id: \.self) { h in Text(Self.localHour(utc: h)).tag(h) }
                }
            }
            if let last = model.state.lastFillAt {
                LabeledContent("Last fill", value: last.formatted(.relative(presentation: .named)))
            }
            Button("Check & Fill All Channels", systemImage: "arrow.triangle.2.circlepath") {
                Task { await model.fill(channelId: nil, env: env) }
            }
            Button("Check What Was Published", systemImage: "checkmark.seal") {
                Task { await model.syncStatus(env: env) }
            }
            .disabled(model.isLegacy)
        } header: {
            Text("Automatic fill")
        } footer: {
            Text(model.isLegacy
                 ? "The server checks once a day at its fixed time."
                 : "The server tops up every channel with auto-fill on. The hour takes effect when the server's cron runs hourly (see DEPLOY.md).")
        }
    }

    @ViewBuilder private var bufferSection: some View {
        Section {
            Picker("Organization", selection: Binding(
                get: { model.state.organizationId ?? "" },
                set: { id in Task { await model.perform(.config(SocialConfigPatch(organizationId: id))) } })) {
                if model.state.organizationId == nil { Text("None").tag("") }
                ForEach(orgList) { o in Text(o.name).tag(o.id) }
            }
            .task { if organizations.isEmpty, model.loggedIn { organizations = await model.organizations() } }
            Button("Clear Archive", systemImage: "archivebox", role: .destructive) { confirmClear = true }
                .disabled(model.isLegacy)
        } header: {
            Text("Buffer")
        } footer: {
            if model.isLegacy {
                Text("Clear Archive is off: the first BufferBuddy's version also deletes unsent posts whose date passed. Update the server first.")
            }
        }
    }

    private var orgList: [SocialOrganization] {
        var list = organizations.isEmpty ? model.state.organizations : organizations
        if let id = model.state.organizationId, !list.contains(where: { $0.id == id }) { list.append(SocialOrganization(id: id, name: id)) }
        return list
    }

    @ViewBuilder private var serverSection: some View {
        Section {
            LabeledContent("Server", value: model.version.map { $0 >= 2 ? "BufferBuddy 2" : "BufferBuddy 1" } ?? "Unknown")
            if let last = model.lastPull { LabeledContent("Updated", value: last.formatted(.relative(presentation: .named))) }
            LabeledContent("Changes waiting", value: "\(model.pendingCount)")
            if model.loggedIn {
                Button("Log Out", role: .destructive) {
                    Task {
                        await env.logOut(.bufferbuddy)
                        await model.refresh(env)
                    }
                }
            } else {
                Button("Log In") { showLogin = true }
            }
        } header: {
            Text("Server")
        } footer: {
            if model.version == 1 {
                Text("Channel settings, retiring channels, per-channel fill, Send Now and a safe Clear Archive need BufferBuddy 2 (backend/bufferbuddy/DEPLOY.md).")
            }
        }
    }

    static func localHour(utc: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let today = cal.startOfDay(for: Date())
        let date = cal.date(byAdding: .hour, value: utc, to: today) ?? today
        return "\(date.formatted(date: .omitted, time: .shortened)) (\(utc):00 UTC)"
    }
}

struct SocialChannelSettingsRow: View {
    let channel: SocialChannel
    let isDefault: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: channel.rules.symbol)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(channel.isRetired ? Color.gray : channel.tint, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(channel.title)
                    if isDefault { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                if let problem = channel.problem, channel.missingSince == nil {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var subtitle: String {
        var parts = [channel.rules.displayName]
        if let k = channel.kindLabel { parts.append(k) }
        if channel.isRetired {
            parts.append("Retired")
        } else if channel.missingSince != nil {
            parts.append("Not in Buffer any more")
        } else {
            parts.append(channel.usesReminders ? "Reminders" : "Automatic")
            if !channel.fillerEnabled { parts.append("Auto-fill off") }
        }
        return parts.joined(separator: " · ")
    }
}

/// One channel: name, kind, how Buffer publishes, auto-fill, queue size, default; retire or restore.
struct SocialChannelSettingsView: View {
    let model: SocialModel
    let channelId: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var retireMode: SocialRetireMode = .move
    @State private var moveTo = ""
    @State private var showRetire = false
    @State private var confirmClear = false

    var body: some View {
        if let ch = model.channel(channelId) {
            form(ch)
        } else {
            ContentUnavailableView("Channel not found", systemImage: "questionmark.circle")
        }
    }

    private func patch(_ p: SocialChannelPatch) {
        Task { await model.perform(.channel(id: channelId, patch: p)) }
    }

    private func form(_ ch: SocialChannel) -> some View {
        let counts = model.counts(channel: ch.id)
        let editable = !model.isLegacy && !ch.isRetired
        let maxAllowed = model.state.plan.maxQueuePerChannel
        return Form {
            Section {
                LabeledContent("Network", value: ch.rules.displayName)
                LabeledContent("Account", value: ch.displayName ?? ch.name)
                TextField("Label (shown in the app)", text: $label)
                    .onSubmit { patch(SocialChannelPatch(label: .some(label.isEmpty ? nil : label))) }
                    .disabled(!editable)
                if ch.service == "linkedin" {
                    Picker("Kind", selection: Binding(
                        get: { ch.kind ?? (ch.channelType == "page" ? "page" : "personal") },
                        set: { k in patch(SocialChannelPatch(kind: .some(k))) })) {
                        Text("Personal profile").tag("personal")
                        Text("Company page").tag("page")
                    }
                    .disabled(!editable)
                }
            } footer: {
                if ch.service == "linkedin" {
                    Text("A personal profile posts as you. Company page analytics and some formats are not available to personal profiles.")
                }
            }

            Section {
                Picker("Publishing", selection: Binding(
                    get: { ch.schedulingType },
                    set: { t in patch(SocialChannelPatch(schedulingType: .some(t))) })) {
                    Text("Automatic").tag(SocialSchedulingType.automatic)
                    Text("Reminder").tag(SocialSchedulingType.notification)
                }
                .disabled(!editable)
                Toggle("Auto-fill", isOn: Binding(get: { ch.fillerEnabled }, set: { on in patch(SocialChannelPatch(fillerEnabled: on)) }))
                    .disabled(!editable)
                Stepper("Keep \(min(ch.maxQueue, maxAllowed)) in Buffer", value: Binding(
                    get: { min(ch.maxQueue, maxAllowed) },
                    set: { v in patch(SocialChannelPatch(maxQueue: v)) }), in: 1...max(1, maxAllowed))
                    .disabled(!editable)
                if ch.id != model.defaultChannel, !ch.isRetired {
                    Button("Make Default Channel", systemImage: "star") {
                        Task { await model.perform(.config(SocialConfigPatch(activeChannelId: ch.id))) }
                    }
                }
            } header: {
                Text("Publishing")
            } footer: {
                Text(publishingFooter(ch, maxAllowed: maxAllowed))
            }

            Section("Posts") {
                LabeledContent("Waiting here", value: "\(counts.pending + counts.failed)")
                LabeledContent("In Buffer", value: SocialQueries.queueNumbers(ch).size.map(String.init) ?? "\(counts.queued)")
                LabeledContent("Overdue", value: "\(counts.overdue)")
                LabeledContent("Archive", value: "\(counts.archive)")
                if !ch.isRetired {
                    Button("Check & Fill This Channel", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await model.fill(channelId: ch.id, env: env) }
                    }
                    .disabled(model.isLegacy && ch.id != model.defaultChannel)
                }
                Button("Clear This Channel's Archive", systemImage: "archivebox", role: .destructive) { confirmClear = true }
                    .disabled(model.isLegacy || counts.archive == 0)
            }

            Section {
                if ch.isRetired {
                    Button("Restore Channel", systemImage: "arrow.uturn.backward") {
                        Task { await model.perform(.restore(id: ch.id)) }
                    }
                    .disabled(model.isLegacy || model.state.overChannelLimit
                              || model.state.activeChannels.count >= (model.state.plan.maxChannels ?? Int.max))
                } else {
                    Button("Retire Channel…", systemImage: "archivebox.fill", role: .destructive) {
                        moveTo = model.postableChannels.first { $0.id != ch.id }?.id ?? ""
                        retireMode = moveTo.isEmpty ? .keep : .move
                        showRetire = true
                    }
                    .disabled(model.isLegacy)
                }
            } footer: {
                Text(ch.isRetired
                     ? "Retired \(ch.retiredAt?.formatted(date: .abbreviated, time: .omitted) ?? ""). Its posts are kept, read-only. Restoring needs a free channel slot on your Buffer plan."
                     : "Retiring stops auto-fill and hides the channel; its history stays. Disconnect it in Buffer to free the plan slot.")
            }
        }
        .navigationTitle(ch.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { label = ch.label ?? "" }
        .sheet(isPresented: $showRetire) { retireSheet(ch, unsent: counts.pending + counts.failed) }
        .confirmationDialog("Clear \(ch.title)'s archive?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Archive", role: .destructive) { Task { await model.perform(.clearArchive(channelId: ch.id)) } }
        } message: {
            Text("Removes \(counts.archive) posts already sent or published, and their media. Unsent posts are kept.")
        }
    }

    private func publishingFooter(_ ch: SocialChannel, maxAllowed: Int) -> String {
        var parts: [String] = []
        if ch.service == "instagram" {
            parts.append(ch.channelType == "business"
                         ? "Automatic: Buffer publishes for you."
                         : "This Instagram account isn't linked to a Facebook Page, so Buffer can only remind you: at the time you get a notification and finish the post in the Buffer app. Link a Page in Instagram and refresh to publish automatically.")
        } else if ch.usesReminders {
            parts.append("Reminder: Buffer notifies you at the time and you post from the Buffer app.")
        }
        parts.append("Buffer's \(model.state.plan.name) plan allows \(maxAllowed) scheduled posts per channel.")
        if ch.isQueuePaused { parts.append("The queue is paused in Buffer.") }
        if let problem = ch.problem, ch.missingSince == nil { parts.append(problem) }
        return parts.joined(separator: " ")
    }

    private func retireSheet(_ ch: SocialChannel, unsent: Int) -> some View {
        let others = model.postableChannels.filter { $0.id != ch.id }
        return NavigationStack {
            Form {
                Section {
                    Text("\(ch.title) stops being filled and moves to Retired. Posts already sent stay in its history, read-only.")
                }
                if unsent > 0 {
                    Section {
                        Picker("Its \(unsent) unsent posts", selection: $retireMode) {
                            if !others.isEmpty { Text("Move to another channel").tag(SocialRetireMode.move) }
                            Text("Keep them, read-only").tag(SocialRetireMode.keep)
                            Text("Delete them").tag(SocialRetireMode.delete)
                        }
                        .pickerStyle(.inline)
                        if retireMode == .move {
                            Picker("Move to", selection: $moveTo) {
                                ForEach(others) { o in Text(o.title).tag(o.id) }
                            }
                        }
                    } footer: {
                        Text("Posts in Buffer's queue for this channel are left there; delete them in Buffer or before retiring if they should not go out.")
                    }
                }
            }
            .navigationTitle("Retire \(ch.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showRetire = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Retire", role: .destructive) {
                        let mode = unsent == 0 ? SocialRetireMode.keep : retireMode
                        let target = mode == .move ? moveTo : nil
                        showRetire = false
                        Task { await model.perform(.retire(id: ch.id, unsent: mode, to: target)) }
                    }
                    .disabled(unsent > 0 && retireMode == .move && moveTo.isEmpty)
                }
            }
        }
    }
}

/// What happened: this phone's log (sent to Buffer, published, written) and the server's own log.
struct SocialActivityView: View {
    enum Source: String, CaseIterable { case posts = "Posts", server = "Server log" }

    let model: SocialModel
    @Environment(\.dismiss) private var dismiss
    @State private var source: Source = .posts

    var body: some View {
        NavigationStack {
            List {
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases, id: \.self) { s in Text(s.rawValue).tag(s) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                switch source {
                case .posts:
                    if model.activity.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                    ForEach(model.activity) { e in SocialActivityRow(event: e) }
                case .server:
                    if model.serverLog.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                    ForEach(model.serverLog) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(entry.action).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            }
                            if !entry.details.isEmpty { Text(entry.details).font(.caption).foregroundStyle(.secondary) }
                            if let c = model.channel(entry.channelId) { Text(c.title).font(.caption2).foregroundStyle(c.tint) }
                        }
                    }
                }
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
