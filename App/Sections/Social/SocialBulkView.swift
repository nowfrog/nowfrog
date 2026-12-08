import SwiftUI
import PhotosUI
import NowfrogCore

/// Many photos or videos at once: one post per file, same caption and hashtags, spread over time or left to the filler.
/// (Shortcuts can do the same with "Add Post to Queue" in a Repeat loop.)
struct SocialBulkView: View {
    enum Spacing: String, CaseIterable {
        case queue, daily, hourly

        var title: String {
            switch self {
            case .queue: return "Next free slots"
            case .daily: return "Every few days"
            case .hourly: return "Every few hours"
            }
        }
    }

    let model: SocialModel
    @Environment(\.dismiss) private var dismiss
    @State private var channelId: String
    @State private var caption = ""
    @State private var tagsText = ""
    @State private var options = SocialPostOptions()
    @State private var picks: [PhotosPickerItem] = []
    @State private var files: [URL] = []
    @State private var showFiles = false
    @State private var spacing: Spacing = .queue
    @State private var start = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 9, minute: 0), matchingPolicy: .nextTime) ?? Date()
    @State private var every = 1
    @State private var progress: (done: Int, total: Int)?
    @State private var error: String?

    init(model: SocialModel) {
        self.model = model
        _channelId = State(initialValue: model.channelFilter ?? model.postableChannels.first?.id ?? "")
    }

    private var channel: SocialChannel? { model.channel(channelId) }
    private var rules: SocialServiceRules { channel?.rules ?? SocialServiceRules.for("") }
    private var count: Int { picks.count + files.count }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Channel", selection: $channelId) {
                        ForEach(model.postableChannels) { ch in Label(ch.title, systemImage: ch.rules.symbol).tag(ch.id) }
                    }
                } footer: {
                    if channel?.usesReminders == true {
                        Text("Reminder publishing: Buffer will notify you to post each one from the Buffer app.")
                    }
                }
                Section {
                    PhotosPicker(selection: $picks, maxSelectionCount: 200, matching: .any(of: [.images, .videos])) {
                        Label(picks.isEmpty ? "Choose from Photos" : "\(picks.count) from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        showFiles = true
                    } label: {
                        Label(files.isEmpty ? "Choose from Files" : "\(files.count) from Files", systemImage: "folder")
                    }
                } header: {
                    Text("Media · one post each")
                }
                Section("Caption for every post") {
                    TextField("Caption", text: $caption, axis: .vertical).lineLimit(2...8)
                    TextField("#hashtags", text: $tagsText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if rules.supportsPostType {
                        Picker("Post as", selection: $options.instagramType) {
                            ForEach(InstagramPostType.allCases, id: \.self) { t in Text(t.label).tag(t) }
                        }
                    }
                    if rules.supportsFirstComment {
                        Toggle("Hashtags in first comment", isOn: $options.firstComment)
                    }
                }
                Section {
                    Picker("Timing", selection: $spacing) {
                        ForEach(Spacing.allCases, id: \.self) { s in Text(s.title).tag(s) }
                    }
                    if spacing != .queue {
                        DatePicker("First post", selection: $start, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                        Stepper(spacing == .daily ? "Every \(every) day\(every == 1 ? "" : "s")" : "Every \(every) hour\(every == 1 ? "" : "s")",
                                value: $every, in: 1...(spacing == .daily ? 30 : 48))
                    }
                } footer: {
                    Text("Buffer's \(model.state.plan.name) plan holds \(model.state.plan.maxQueuePerChannel) scheduled posts per channel. The rest wait here; Check & Fill (and the daily check) sends more as slots free up.")
                }
                if let progress {
                    Section {
                        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                            Text("Adding \(progress.done) of \(progress.total)…")
                        }
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Bulk Upload")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(progress != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(count == 0 ? "Add" : "Add \(count)") { Task { await add() } }
                        .disabled(count == 0 || channel == nil || progress != nil
                                  || (caption + tagsText).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { files = urls }
            }
            .interactiveDismissDisabled(progress != nil)
        }
    }

    private func add() async {
        guard let channel else { return }
        let rules = self.rules
        let total = count
        progress = (0, total)
        error = nil
        let tags = SocialCaption.normalizeTags(tagsText.components(separatedBy: .whitespaces))
        let built = SocialCaption.build(body: caption, tags: tags, firstComment: rules.supportsFirstComment && options.firstComment)
        let metadata = options.metadata(service: channel.service, firstCommentText: built.firstComment)
        let schedule: SocialBulkSchedule
        switch spacing {
        case .queue: schedule = .queue
        case .daily: schedule = .everyDays(start: start, days: every)
        case .hourly: schedule = .everyHours(start: start, hours: every)
        }
        let dates = schedule.dates(count: total, calendar: .autoupdatingCurrent)
        var failures: [String] = []
        var index = 0
        let postType = rules.supportsPostType ? options.instagramType : nil
        func post(_ staged: SocialLocalMedia) async {
            let problems = SocialValidation.issues(text: built.text, media: [staged.type], rules: rules, instagramType: postType)
            if let blocking = problems.first(where: { $0.severity == .blocking }) {
                failures.append(blocking.message)
                return
            }
            let input = SocialDraftInput(text: built.text, channelId: channel.id, tags: tags, media: [.local(staged)],
                                         scheduledAt: dates[index], platformMetadata: metadata)
            do {
                try await SocialStores.shared.perform(.create(input), syncNow: false)
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        for item in picks {
            do {
                if let staged = try await SocialMediaPicking.stage([item]).first { await post(staged) }
            } catch {
                failures.append(error.localizedDescription)
            }
            index += 1
            progress = (index, total)
        }
        for url in files {
            do {
                if let staged = try await SocialMediaPicking.stage(files: [url]).first { await post(staged) }
            } catch {
                failures.append(error.localizedDescription)
            }
            index += 1
            progress = (index, total)
        }
        progress = nil
        Task { await SocialStores.shared.syncSoon() }
        if failures.isEmpty {
            dismiss()
        } else {
            error = "\(failures.count) of \(total) could not be added: \(failures.first ?? "")"
            picks = []
            files = []
        }
    }
}
