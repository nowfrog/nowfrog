import SwiftUI
import NowfrogCore

/// One memo: waveform scrubber, play/pause, ±15 s, speed, the transcript, and every action (rename, folder, trim,
/// transcribe, share, duplicate, delete).
struct VoiceMemoDetailView: View {
    let memoID: UUID
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var renameText = ""
    @State private var showRename = false
    @State private var showTrim = false
    @State private var confirmDelete = false

    var body: some View {
        let model = env.voiceMemos
        if let memo = model.memo(memoID), memo.deletedAt == nil {
            content(memo)
        } else {
            ContentUnavailableView("Recording Deleted", systemImage: "trash",
                                   description: Text("Find it in Recently Deleted."))
        }
    }

    private func content(_ memo: VoiceMemo) -> some View {
        let model = env.voiceMemos
        let player = model.player
        let loaded = player.loadedID == memo.id
        let duration = loaded && player.duration > 0 ? player.duration : memo.duration
        let current = loaded ? player.currentTime : 0
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Button { startRename(memo) } label: {
                        Text(memo.title).font(.title2.weight(.semibold)).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Renames the recording")
                    HStack(spacing: 6) {
                        Text(memo.recordedAt.formatted(date: .long, time: .shortened))
                        if let f = memo.folder { Text("· \(f)") }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }

                VoiceMemoScrubber(levels: VoiceMemoWaveform.decode(memo.waveform), current: current, duration: duration) { t in
                    if !loaded { model.load(memo) }
                    player.seek(to: t)
                }

                HStack {
                    Text(VoiceMemoFormat.duration(current))
                    Spacer()
                    Text("−" + VoiceMemoFormat.duration(max(0, duration - current)))
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)

                controls(memo, loaded: loaded)

                transcript(memo)
            }
            .padding()
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: model.fileURL(memo)) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Share Audio")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    VoiceMemoActions(memo: memo, rename: { startRename(memo) }, trim: { showTrim = true })
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
        .onAppear { model.load(memo) }
        .onDisappear { model.stopPlayback() }
        .sheet(isPresented: $showTrim) {
            VoiceMemoTrimView(memo: memo)
        }
        .alert("Rename", isPresented: $showRename) {
            TextField("Title", text: $renameText)
            Button("Save") { model.rename(memo, to: renameText) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func controls(_ memo: VoiceMemo, loaded: Bool) -> some View {
        let model = env.voiceMemos
        let player = model.player
        return HStack {
            Button {
                player.setSpeed(VoiceMemoPlayback.nextSpeed(after: player.speed))
            } label: {
                Text(VoiceMemoPlayback.speedLabel(player.speed))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 52, minHeight: 36)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            .accessibilityLabel("Speed \(VoiceMemoPlayback.speedLabel(player.speed))")
            Spacer()
            Button {
                if !loaded { model.load(memo) }
                player.skip(-VoiceMemoPlayback.skip)
            } label: { Image(systemName: "gobackward.15").font(.title) }
                .accessibilityLabel("Back 15 seconds")
            Spacer()
            Button {
                if !loaded { model.load(memo) }
                model.togglePlayback()
            } label: {
                Image(systemName: loaded && player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 64))
                    .symbolRenderingMode(.hierarchical)
            }
            .accessibilityLabel(loaded && player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button {
                if !loaded { model.load(memo) }
                player.skip(VoiceMemoPlayback.skip)
            } label: { Image(systemName: "goforward.15").font(.title) }
                .accessibilityLabel("Forward 15 seconds")
            Spacer()
            Button {
                model.setFavorite(memo, !memo.favorite)
            } label: {
                Image(systemName: memo.favorite ? "star.fill" : "star")
                    .font(.title3)
                    .foregroundStyle(memo.favorite ? Color.yellow : Color.primary)
                    .frame(minWidth: 52, minHeight: 36)
            }
            .accessibilityLabel(memo.favorite ? "Remove from Favourites" : "Favourite")
        }
        .buttonStyle(.plain)
        .tint(.red)
    }

    @ViewBuilder private func transcript(_ memo: VoiceMemo) -> some View {
        let model = env.voiceMemos
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Transcript").font(.headline)
                Spacer()
                if let lang = memo.transcriptLanguage, memo.transcribedAt != nil {
                    Text(Locale.current.localizedString(forIdentifier: lang) ?? lang)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if model.transcribing.contains(memo.id) {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(model.transcribing.first == memo.id ? "Transcribing on this iPhone…" : "Waiting to transcribe…")
                        .foregroundStyle(.secondary)
                }
            } else if let text = model.transcript(memo.id) {
                Text(text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") }
                    ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
                    Spacer()
                    Button(role: .destructive) { model.removeTranscript(memo) } label: { Label("Remove", systemImage: "trash") }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                if let error = model.transcriptionErrors[memo.id] {
                    Text(error).font(.footnote).foregroundStyle(.red)
                } else if memo.transcribedAt != nil {
                    Text("No speech was recognized.").foregroundStyle(.secondary)
                } else {
                    Text("Transcribed on this iPhone: the audio never leaves it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button { model.transcribe(memo.id) } label: {
                    Label(memo.transcribedAt == nil ? "Transcribe" : "Try Again", systemImage: "quote.bubble")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func startRename(_ m: VoiceMemo) {
        renameText = m.title
        showRename = true
    }
}

/// Trim (keep the selection) or cut (remove it): drag the two handles, listen, then apply.
struct VoiceMemoTrimView: View {
    let memo: VoiceMemo
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var start: Double = 0
    @State private var end: Double = 1
    @State private var saving = false
    @State private var watcher: Task<Void, Never>?

    var body: some View {
        let duration = memo.duration
        NavigationStack {
            VStack(spacing: 22) {
                GeometryReader { geo in
                    let w = max(1, geo.size.width)
                    ZStack(alignment: .leading) {
                        VoiceMemoWaveformView(levels: VoiceMemoWaveform.decode(memo.waveform), selection: start...end)
                        handle(at: start * w, height: geo.size.height)
                            .gesture(DragGesture().onChanged { v in
                                start = min(max(0, v.location.x / w), end - minimumFraction)
                            })
                            .accessibilityLabel("Start")
                        handle(at: end * w, height: geo.size.height)
                            .gesture(DragGesture().onChanged { v in
                                end = max(min(1, v.location.x / w), start + minimumFraction)
                            })
                            .accessibilityLabel("End")
                    }
                }
                .frame(height: 120)

                HStack {
                    Text(VoiceMemoFormat.duration(start * duration))
                    Spacer()
                    Text("Selection " + VoiceMemoFormat.duration((end - start) * duration)).foregroundStyle(.primary)
                    Spacer()
                    Text(VoiceMemoFormat.duration(end * duration))
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)

                Button {
                    togglePreview(duration)
                } label: {
                    let playing = env.voiceMemos.player.isPlaying
                    Label(playing ? "Stop" : "Play Selection", systemImage: playing ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.bordered)

                HStack(spacing: 12) {
                    Button {
                        apply(.keep, duration)
                    } label: {
                        Label("Trim", systemImage: "scissors").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(segments(.keep, duration) == nil)
                    Button(role: .destructive) {
                        apply(.remove, duration)
                    } label: {
                        Label("Delete Selection", systemImage: "delete.left").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(segments(.remove, duration) == nil)
                }
                Text("Trim keeps only the selection; Delete Selection removes it and joins the rest. The transcript is made again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Spacer()
            }
            .padding()
            .disabled(saving)
            .overlay { if saving { ProgressView("Saving…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
            .navigationTitle("Edit Recording")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear { env.voiceMemos.player.pause() }
            .onDisappear {
                watcher?.cancel()
                env.voiceMemos.player.pause()
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var minimumFraction: Double {
        memo.duration > 0 ? min(1, VoiceMemoTrim.minimumLength / memo.duration) : 0.05
    }

    private func segments(_ mode: VoiceMemoTrim.Mode, _ duration: TimeInterval) -> [ClosedRange<TimeInterval>]? {
        VoiceMemoTrim.segments(mode, start: start * duration, end: end * duration, duration: duration)
    }

    private func handle(at x: CGFloat, height: CGFloat) -> some View {
        Capsule()
            .fill(Color.yellow)
            .frame(width: 8, height: height)
            .overlay(Capsule().fill(Color.yellow.opacity(0.001)).frame(width: 36))
            .contentShape(Rectangle().inset(by: -14))
            .offset(x: x - 4)
    }

    /// Plays the selection on the section's player (so the music handoff applies), stopping at its end.
    private func togglePreview(_ duration: TimeInterval) {
        let model = env.voiceMemos
        let player = model.player
        watcher?.cancel()
        if player.isPlaying {
            player.pause()
            return
        }
        model.load(memo)
        player.seek(to: start * duration)
        model.togglePlayback()
        let stopAt = end * duration
        watcher = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            while !Task.isCancelled && player.isPlaying {
                if player.currentTime >= stopAt { player.pause(); break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func apply(_ mode: VoiceMemoTrim.Mode, _ duration: TimeInterval) {
        guard let segs = segments(mode, duration) else { return }
        watcher?.cancel()
        env.voiceMemos.player.pause()
        saving = true
        Task {
            let ok = await env.voiceMemos.trim(memo, segments: segs)
            saving = false
            if ok { dismiss() }
        }
    }
}
