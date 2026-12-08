import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CoreTransferable
import NowfrogCore

/// A video picked from Photos, copied out of the picker's temporary file.
struct SocialPickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("pick-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return SocialPickedMovie(url: copy)
        }
    }
}

enum SocialMediaPicking {
    /// Stages picked Photos items (videos streamed from disk, photos converted to JPEG when needed).
    static func stage(_ items: [PhotosPickerItem]) async throws -> [SocialLocalMedia] {
        var out: [SocialLocalMedia] = []
        for item in items {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try await item.loadTransferable(type: SocialPickedMovie.self) else { continue }
                defer { try? FileManager.default.removeItem(at: movie.url) }
                out.append(try await SocialStores.shared.stage(file: movie.url))
            } else if let data = try await item.loadTransferable(type: Data.self) {
                out.append(try await SocialStores.shared.stage(imageData: data))
            }
        }
        return out
    }

    /// Stages files picked in Files (security-scoped).
    static func stage(files: [URL]) async throws -> [SocialLocalMedia] {
        var out: [SocialLocalMedia] = []
        for url in files {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            out.append(try await SocialStores.shared.stage(file: url))
        }
        return out
    }
}

/// New post or edit: channel, text with a per-network counter, media, hashtags, network options, time.
struct SocialComposeView: View {
    let model: SocialModel
    let editing: SocialDraft?

    @Environment(\.dismiss) private var dismiss
    @State private var channelId: String
    @State private var bodyText: String
    @State private var tagsText: String
    @State private var media: [SocialMediaItem]
    @State private var options: SocialPostOptions
    @State private var hasTime: Bool
    @State private var time: Date
    @State private var picks: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var staging = false
    @State private var error: String?
    @State private var saving = false
    private let originalMedia: [SocialMediaItem]

    init(model: SocialModel, editing: SocialDraft?, channelId: String?) {
        self.model = model
        self.editing = editing
        let channel = editing.flatMap { model.channel(of: $0) } ?? model.channel(channelId) ?? model.postableChannels.first
        _channelId = State(initialValue: channel?.id ?? "")
        let service = channel?.service ?? ""
        let opts = editing.map { SocialPostOptions(metadata: $0.platformMetadata, service: service) } ?? SocialPostOptions()
        if let d = editing {
            // With first comment on, the hashtags live in the comment and the caption is the body (B-19).
            let split = opts.firstComment ? (body: d.text, tags: d.tags) : SocialCaption.split(text: d.text, tags: d.tags)
            _bodyText = State(initialValue: split.body)
            _tagsText = State(initialValue: split.tags.map { "#\($0)" }.joined(separator: " "))
            let items = d.media.map(SocialMediaItem.remote) + d.localMedia.map(SocialMediaItem.local)
            _media = State(initialValue: items)
            originalMedia = items
            _hasTime = State(initialValue: d.scheduledAt != nil)
            _time = State(initialValue: d.scheduledAt ?? Date().addingTimeInterval(3600))
        } else {
            _bodyText = State(initialValue: "")
            _tagsText = State(initialValue: "")
            _media = State(initialValue: [])
            originalMedia = []
            _hasTime = State(initialValue: false)
            _time = State(initialValue: Calendar.current.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date())
        }
        _options = State(initialValue: opts)
    }

    private var channel: SocialChannel? { model.channel(channelId) }
    private var rules: SocialServiceRules { channel?.rules ?? SocialServiceRules.for("") }
    private var tags: [String] { SocialCaption.normalizeTags(tagsText.components(separatedBy: .whitespaces)) }
    private var caption: (text: String, firstComment: String?) {
        SocialCaption.build(body: bodyText, tags: tags, firstComment: rules.supportsFirstComment && options.firstComment)
    }
    private var issues: [SocialIssue] {
        SocialValidation.issues(text: caption.text, media: media.map(\.kind), rules: rules,
                                instagramType: rules.supportsPostType ? options.instagramType : nil,
                                scheduledAt: hasTime ? time : nil, now: Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                channelSection
                textSection
                mediaSection
                optionsSection
                timeSection
                if !issues.isEmpty {
                    Section {
                        ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                            Label(issue.message, systemImage: issue.severity == .blocking ? "xmark.octagon" : "exclamationmark.triangle")
                                .foregroundStyle(issue.severity == .blocking ? .red : .orange)
                                .font(.footnote)
                        }
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle(editing == nil ? "New Post" : "Edit Post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving || staging {
                        ProgressView()
                    } else {
                        Button(editing == nil ? "Add" : "Save") { Task { await save() } }
                            .disabled(channel == nil || !SocialValidation.isPostable(issues))
                    }
                }
            }
            .onChange(of: picks) { _, items in
                guard !items.isEmpty else { return }
                Task { await addPicks(items) }
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { Task { await addFiles(urls) } }
            }
        }
    }

    // MARK: Sections

    @ViewBuilder private var channelSection: some View {
        Section {
            Picker("Channel", selection: $channelId) {
                ForEach(model.postableChannels) { ch in
                    Label(ch.title, systemImage: ch.rules.symbol).tag(ch.id)
                }
                if let c = channel, c.isRetired { Text("\(c.title) (retired)").tag(c.id) }
            }
            .onChange(of: channelId) { _, _ in
                if let c = channel { options = SocialPostOptions(metadata: options.metadata(service: c.service, firstCommentText: nil), service: c.service) }
            }
        } footer: {
            if let c = channel {
                VStack(alignment: .leading, spacing: 4) {
                    if let k = c.kindLabel { Text(k) }
                    if c.usesReminders {
                        Text("Reminder publishing: this Instagram account isn't linked to a Facebook Page, so on Buffer's free plan Buffer sends a notification to your phone at the time and you finish the post in the Buffer app.")
                    }
                }
            } else if model.postableChannels.isEmpty {
                Text("No channels yet. Log in and refresh, or add channels in Buffer.")
            }
        }
    }

    @ViewBuilder private var textSection: some View {
        Section {
            TextField("What do you want to share?", text: $bodyText, axis: .vertical)
                .lineLimit(4...14)
            TextField("#hashtags", text: $tagsText, axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Text")
        } footer: {
            let count = caption.text.count
            HStack {
                Text(rules.supportsFirstComment && options.firstComment ? "Hashtags go in the first comment." : "Hashtags are added at the end.")
                Spacer()
                Text("\(count)/\(rules.maxText)").monospacedDigit().foregroundStyle(count > rules.maxText ? .red : .secondary)
            }
        }
    }

    @ViewBuilder private var mediaSection: some View {
        Section {
            if !media.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(media.enumerated()), id: \.offset) { index, item in
                            SocialMediaTile(item: item, staging: model.store.stagingDirectory)
                                .overlay(alignment: .topTrailing) {
                                    Button {
                                        media.remove(at: index)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.6))
                                    }
                                    .buttonStyle(.plain)
                                    .padding(4)
                                    .accessibilityLabel("Remove")
                                }
                        }
                    }
                }
            }
            PhotosPicker(selection: $picks, maxSelectionCount: max(1, rules.maxMedia - media.count),
                         matching: .any(of: [.images, .videos])) {
                Label("Add from Photos", systemImage: "photo.on.rectangle")
            }
            .disabled(media.count >= rules.maxMedia)
            Button {
                showFiles = true
            } label: {
                Label("Add from Files", systemImage: "folder")
            }
            .disabled(media.count >= rules.maxMedia)
        } header: {
            Text("Media")
        } footer: {
            Text("\(rules.displayName): up to \(rules.maxMedia) \(rules.videoOnly ? "video" : "photos or one video")\(rules.mediaRequired ? ", required" : ""). Photos up to 10 MB, videos up to 100 MB. Files upload when the post syncs.")
        }
    }

    @ViewBuilder private var optionsSection: some View {
        if rules.supportsPostType || rules.supportsFirstComment || rules.supportsTitle || rules.supportsLink {
            Section("\(rules.displayName) options") {
                if rules.supportsPostType {
                    Picker("Post as", selection: $options.instagramType) {
                        ForEach(InstagramPostType.allCases, id: \.self) { t in Text(t.label).tag(t) }
                    }
                    if options.instagramType == .reel {
                        Toggle("Also share to Feed", isOn: $options.shareToFeed)
                    }
                }
                if rules.supportsFirstComment {
                    Toggle("Hashtags in first comment", isOn: $options.firstComment)
                }
                if rules.supportsTitle {
                    TextField("Title (optional)", text: $options.title)
                }
                if rules.supportsLink {
                    TextField("Link (optional)", text: $options.link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                }
            }
        }
    }

    @ViewBuilder private var timeSection: some View {
        Section {
            Toggle("Choose the time", isOn: $hasTime)
            if hasTime {
                DatePicker("Time", selection: $time, in: Date()..., displayedComponents: [.date, .hourAndMinute])
            }
        } footer: {
            Text(hasTime ? "Check & Fill sends it to Buffer with this time." : "Check & Fill gives it Buffer's next free slot.")
        }
    }

    // MARK: Actions

    private func addPicks(_ items: [PhotosPickerItem]) async {
        staging = true
        defer { staging = false; picks = [] }
        do {
            let staged = try await SocialMediaPicking.stage(items)
            media += staged.map(SocialMediaItem.local)
        } catch {
            self.error = "Could not add the media: \(error.localizedDescription)"
        }
    }

    private func addFiles(_ urls: [URL]) async {
        staging = true
        defer { staging = false }
        do {
            let staged = try await SocialMediaPicking.stage(files: urls)
            media += staged.map(SocialMediaItem.local)
        } catch {
            self.error = "Could not add the file: \(error.localizedDescription)"
        }
    }

    private func save() async {
        guard let channel else { return }
        saving = true
        defer { saving = false }
        let built = caption
        let metadata = options.metadata(service: channel.service, firstCommentText: built.firstComment)
        let ok: Bool
        if let d = editing {
            let patch = SocialDraftPatch(text: built.text, tags: tags, media: media == originalMedia ? nil : media,
                                         setSchedule: true, scheduledAt: hasTime ? time : nil, platformMetadata: metadata,
                                         channelId: channel.id == model.channel(of: d)?.id ? nil : channel.id)
            ok = await model.perform(.update(ref: d.ref, patch: patch))
        } else {
            let input = SocialDraftInput(text: built.text, channelId: channel.id, tags: tags, media: media,
                                         scheduledAt: hasTime ? time : nil, platformMetadata: metadata)
            ok = await model.perform(.create(input))
        }
        if ok { dismiss() }
    }
}

struct SocialMediaTile: View {
    let item: SocialMediaItem
    let staging: URL
    var size: CGFloat = 88

    var body: some View {
        ZStack {
            Color(.tertiarySystemFill)
            switch item {
            case .local(let m):
                if m.type == .image, let img = UIImage(contentsOfFile: staging.appendingPathComponent(m.fileName).path) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: "video.fill").font(.title2).foregroundStyle(.secondary)
                }
            case .remote(let m):
                if m.type == .image, let url = URL(string: m.url) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else { ProgressView() }
                    }
                } else {
                    Image(systemName: "video.fill").font(.title2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
