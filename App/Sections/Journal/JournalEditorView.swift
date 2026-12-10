import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import NowfrogCore

/// Media picked or recorded before the entry is first saved; written into the entry's folder on Save.
struct JournalPendingMedia: Identifiable {
    let id = UUID()
    let kind: JournalAttachmentKind
    let data: Data
    let ext: String
}

/// New entry or edit: date, title, text, mood and feelings, tags, photos, a recording, place and weather.
struct JournalEditorView: View {
    let entry: JournalEntry?
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var date = Date()
    @State private var title = ""
    @State private var text = ""
    @State private var mood: JournalMood?
    @State private var feelingsText = ""
    @State private var tagsText = ""
    @State private var bookmarked = false
    @State private var location: JournalLocation?
    @State private var weather: JournalWeather?
    @State private var prompt: String?
    @State private var attachments: [JournalAttachment] = []
    @State private var removed: [JournalAttachment] = []
    @State private var pending: [JournalPendingMedia] = []
    @State private var picked: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var showRecorder = false
    @State private var locating = false
    @State private var suggestions: [JournalSuggestion] = []
    @State private var saving = false
    @State private var loaded = false

    var body: some View {
        let model = env.journal
        NavigationStack {
            Form {
                Section {
                    DatePicker("Date", selection: $date)
                    TextField("Title", text: $title)
                        .font(.headline)
                    if let prompt {
                        HStack {
                            Label(prompt, systemImage: "lightbulb").font(.subheadline).foregroundStyle(.secondary)
                            Spacer()
                            Button { self.prompt = nil } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.tertiary)
                                .accessibilityLabel("Remove prompt")
                        }
                    }
                    TextEditor(text: $text)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 200)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("Write about your day…")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                if entry == nil {
                    Section("Ideas") {
                        Menu {
                            ForEach(JournalPrompts.all, id: \.self) { p in
                                Button(p) { prompt = p }
                            }
                        } label: {
                            Label("Writing prompt", systemImage: "lightbulb")
                        }
                        if !suggestions.isEmpty {
                            ForEach(suggestions) { s in
                                Button {
                                    text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + s.text
                                } label: {
                                    Label(s.text, systemImage: "plus.circle")
                                }
                            }
                        }
                    }
                }

                Section("How did it feel?") {
                    JournalMoodPicker(mood: $mood)
                    TextField("Feelings (e.g. Calm, Grateful)", text: $feelingsText)
                }

                Section("Photos & recordings") {
                    JournalMediaStrip(entryID: entry?.id, attachments: attachments, pending: pending,
                                      remove: { a in
                                          attachments.removeAll { $0 == a }
                                          removed.append(a)
                                      },
                                      removePending: { p in pending.removeAll { $0.id == p.id } })
                    PhotosPicker(selection: $picked, maxSelectionCount: 20, matching: .images) {
                        Label("Add Photos", systemImage: "photo.on.rectangle")
                    }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showCamera = true } label: { Label("Take Photo", systemImage: "camera") }
                    }
                    Button { showRecorder = true } label: { Label("Record Audio", systemImage: "mic") }
                }

                Section("Details") {
                    HStack {
                        if let location {
                            Label(location.name, systemImage: "mappin.and.ellipse")
                            Spacer()
                            Button { self.location = nil; weather = nil } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.tertiary)
                                .accessibilityLabel("Remove place")
                        } else {
                            Button {
                                Task { await addHere(weatherToo: model.settings.addWeather) }
                            } label: {
                                Label(locating ? "Finding where you are…" : "Add Current Place", systemImage: "location")
                            }
                            .disabled(locating)
                        }
                    }
                    if let weather {
                        Label("\(weather.temperatureC.formatted(.number.precision(.fractionLength(0))))° · \(weather.summary)",
                              systemImage: weather.symbol)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        TextField("Tags (comma separated)", text: $tagsText)
                            .textInputAutocapitalization(.never)
                        Text("A #word in the text is a tag too.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Toggle(isOn: $bookmarked) { Label("Bookmark", systemImage: "bookmark") }
                }
            }
            .navigationTitle(entry == nil ? "New Entry" : "Edit Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || (title.trimmingCharacters(in: .whitespaces).isEmpty
                                             && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                             && attachments.isEmpty && pending.isEmpty))
                }
            }
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                Task { await load(items) }
            }
            .fullScreenCover(isPresented: $showCamera) {
                BookCameraPicker { image in
                    showCamera = false
                    if let data = image?.jpegData(compressionQuality: 0.85) {
                        pending.append(JournalPendingMedia(kind: .photo, data: data, ext: "jpg"))
                    }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showRecorder) {
                JournalRecorderView(journal: env.journal.folders.url(.journal), music: { [env] in env.music }) { data in
                    if let data { pending.append(JournalPendingMedia(kind: .audio, data: data, ext: "m4a")) }
                }
                .presentationDetents([.height(280)])
                .journalPrivate()
            }
            .task {
                guard !loaded else { return }
                loaded = true
                fill()
                if entry == nil {
                    suggestions = await model.suggestions(for: Date())
                    if model.settings.addLocation { await addHere(weatherToo: model.settings.addWeather) }
                }
            }
        }
    }

    private func fill() {
        guard let e = entry else { return }
        date = e.date
        title = e.title
        text = e.text
        mood = e.mood
        feelingsText = e.feelings.joined(separator: ", ")
        tagsText = e.tags.joined(separator: ", ")
        bookmarked = e.bookmarked
        location = e.location
        weather = e.weather
        prompt = e.prompt
        attachments = e.attachments
    }

    private func addHere(weatherToo: Bool) async {
        guard location == nil, !locating else { return }
        locating = true
        defer { locating = false }
        guard let here = await JournalLocator.current() else { return }
        location = here
        if weatherToo, let lat = here.latitude, let lon = here.longitude {
            weather = try? await env.journal.weather.current(latitude: lat, longitude: lon)
        }
    }

    private func load(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            pending.append(JournalPendingMedia(kind: .photo, data: data, ext: ext))
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let model = env.journal
        let feelings = feelingsText.components(separatedBy: ",")
        let tags = tagsText.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
        var saved: JournalEntry?
        if var e = entry {
            for a in removed { await model.removeAttachment(a, from: e.id) }
            e = model.entry(e.id) ?? e
            e.date = date
            e.title = title
            e.text = text
            e.mood = mood
            e.feelings = feelings
            e.tags = tags
            e.bookmarked = bookmarked
            e.location = location
            e.weather = weather
            e.prompt = prompt
            saved = await model.update(e)
        } else {
            var draft = JournalDraft(date: date, title: title, text: text, mood: mood, feelings: feelings, tags: tags,
                                     bookmarked: bookmarked, location: location, weather: weather, prompt: prompt)
            if title.trimmingCharacters(in: .whitespaces).isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Only photos or a recording: the entry is titled with its day.
                draft.title = date.formatted(date: .long, time: .omitted)
            }
            saved = await model.create(draft)
        }
        guard let saved else { return }
        for p in pending {
            await model.addAttachment(p.data, kind: p.kind, ext: p.ext, to: saved.id)
        }
        dismiss()
    }
}

/// Apple's State of Mind scale as seven faces.
struct JournalMoodPicker: View {
    @Binding var mood: JournalMood?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                ForEach(JournalMood.allCases, id: \.self) { m in
                    Button {
                        mood = mood == m ? nil : m
                    } label: {
                        Text(m.emoji)
                            .font(.title2)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(mood == m ? Color.accentColor.opacity(0.2) : .clear, in: Circle())
                            .opacity(mood == nil || mood == m ? 1 : 0.45)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(m.label)
                }
            }
            Text(mood?.label ?? "Tap a face (optional)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// A few of the prompts Apple Journal offers, to get started.
enum JournalPrompts {
    static let all = [
        "What made you smile today?",
        "What are you grateful for right now?",
        "What did you learn today?",
        "Describe a moment you want to remember.",
        "What is on your mind?",
        "What would make tomorrow great?",
        "Who made a difference to you today?",
        "What challenged you today, and how did you handle it?",
    ]
}
