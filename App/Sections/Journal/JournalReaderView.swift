import SwiftUI
import AVKit
import NowfrogCore

/// One entry, to read: photos, recordings, the text and its details.
struct JournalReaderView: View {
    let id: UUID
    /// Shows a tag's entries in the timeline (this sheet closes).
    var onTag: ((String) -> Void)?
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var editing: JournalEntry?
    @State private var confirmDelete = false
    @State private var viewer: JournalAttachment?
    @State private var player = JournalAudioPlayer()

    var body: some View {
        let model = env.journal
        NavigationStack {
            Group {
                if let e = model.entry(id) {
                    content(e)
                } else {
                    ContentUnavailableView("Entry not found", systemImage: "book.closed")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if let e = model.entry(id) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { model.setBookmarked(e, !e.bookmarked) } label: {
                            Image(systemName: e.bookmarked ? "bookmark.fill" : "bookmark")
                        }
                        .accessibilityLabel(e.bookmarked ? "Remove Bookmark" : "Bookmark")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { editing = e } label: { Label("Edit", systemImage: "pencil") }
                            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("More")
                    }
                }
            }
            .sheet(item: $editing) { e in JournalEditorView(entry: e).journalPrivate() }
            .fullScreenCover(item: $viewer) { a in
                JournalMediaViewer(entryID: id, attachment: a).journalPrivate()
            }
            .confirmationDialog("Delete this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Entry", role: .destructive) {
                    if let e = model.entry(id) { model.delete(e) }
                    dismiss()
                }
            }
            .onDisappear { player.stop() }
        }
    }

    private func content(_ e: JournalEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let visual = e.attachments.filter { $0.kind != .audio }
                if !visual.isEmpty {
                    TabView {
                        ForEach(visual) { a in
                            Button { viewer = a } label: {
                                JournalThumbnail(entryID: e.id, attachment: a, maxPixel: 1400)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: visual.count > 1 ? .automatic : .never))
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(e.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute()))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !e.title.isEmpty {
                        Text(e.title).font(.title.bold())
                    }
                }

                if e.mood != nil || !e.feelings.isEmpty {
                    HStack(spacing: 8) {
                        if let mood = e.mood {
                            Text(mood.emoji)
                            Text(mood.label).font(.subheadline.weight(.semibold))
                        }
                        if !e.feelings.isEmpty {
                            Text(e.feelings.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }

                if let prompt = e.prompt {
                    Label(prompt, systemImage: "lightbulb")
                        .font(.subheadline.italic())
                        .foregroundStyle(.secondary)
                }

                if !e.text.isEmpty {
                    JournalRichText(text: e.text, onTag: onTag)
                        .font(.body)
                        .textSelection(.enabled)
                }

                let audio = e.attachments(.audio)
                if !audio.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(audio) { a in
                            Button {
                                Task {
                                    if let url = await env.journal.attachmentURL(a, of: e.id) { player.toggle(url, key: a.fileName) }
                                }
                            } label: {
                                HStack {
                                    Image(systemName: player.playing == a.fileName ? "stop.circle.fill" : "play.circle.fill")
                                        .font(.title2)
                                    Text("Recording \(a.fileName.split(separator: ".").first.map(String.init) ?? "")")
                                    Spacer()
                                    Image(systemName: "waveform").foregroundStyle(.secondary)
                                }
                                .padding(12)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.separator)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    if let place = e.location {
                        Label(place.name, systemImage: "mappin.and.ellipse")
                    }
                    if let w = e.weather {
                        Label("\(w.temperatureC.formatted(.number.precision(.fractionLength(0))))° · \(w.summary)", systemImage: w.symbol)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)

                let tags = e.allTags
                if !tags.isEmpty {
                    JournalTagFlow(tags: tags, action: onTag)
                }
            }
            // Full width whatever the entry holds, so the page is one plain surface (no box around short texts).
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .presentationBackground(Color(.systemBackground))
    }
}

/// A photo full screen, or a video playing.
struct JournalMediaViewer: View {
    let entryID: UUID
    let attachment: JournalAttachment
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player).ignoresSafeArea()
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .white.opacity(0.25))
            }
            .padding()
            .accessibilityLabel("Close")
        }
        .task {
            guard let url = await env.journal.attachmentURL(attachment, of: entryID) else { return }
            if attachment.kind == .video {
                player = AVPlayer(url: url)
                player?.play()
            } else {
                image = await JournalImages.thumbnail(url, maxPixel: 3000)
            }
        }
        .onDisappear { player?.pause() }
    }
}
