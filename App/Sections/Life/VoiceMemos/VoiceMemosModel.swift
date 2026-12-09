import SwiftUI
import NowfrogCore

/// Voice Memos as the screens see them (Documents/Voice Memos), plus the one recorder and the one player of the app.
/// Recording and playback share `AudioHandoff`: nowfrog's music pauses while either runs and resumes after.
@MainActor @Observable
final class VoiceMemosModel {
    private(set) var snapshot = VoiceMemoSnapshot()
    private(set) var settings = VoiceMemoSettings()
    /// Memos being transcribed now or waiting their turn.
    private(set) var transcribing: [UUID] = []
    private(set) var transcriptionErrors: [UUID: String] = [:]
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }
    /// The recording sheet is up (it starts recording when it appears).
    var showRecorder = false
    /// Where the next recording goes (the folder open when Record was tapped).
    var recordingFolder: String?
    /// The memo the recording sheet just saved (the list scrolls to it).
    private(set) var lastSaved: UUID?

    let recorder = VoiceMemoRecorder()
    let player = VoiceMemoPlayer()

    @ObservationIgnored let store: VoiceMemoStore
    @ObservationIgnored private let search: SearchIndex
    @ObservationIgnored private let handoff = AudioHandoff()
    /// nowfrog's music player, if it has been opened (set by AppEnvironment).
    @ObservationIgnored var music: @MainActor () -> MusicService? = { nil }
    @ObservationIgnored private var started = false
    @ObservationIgnored private var measured: Set<UUID> = []
    @ObservationIgnored private var worker: Task<Void, Never>?

    /// Documents/Voice Memos.
    let directory: URL

    init(directory: URL, search: SearchIndex) {
        self.directory = directory
        store = VoiceMemoStore(directory: directory)
        self.search = search
        player.onFinish = { [weak self] in
            Task { await self?.releaseAudioIfIdle() }
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let store = self.store
        let search = self.search
        Task { [weak self] in
            // Nothing can be recording at launch: whatever is in .recording/ was cut off by a crash or a kill.
            await store.sweepRecordings()
            let s = await store.settings()
            self?.settings = s
            await store.load()
            await store.purgeExpired(after: s.keepDeletedDays)
            for await snap in await store.changes() {
                guard let self else { return }
                self.snapshot = snap
                await search.replace(section: .voiceMemos, items: await store.searchItems())
                self.measureUnknown()
            }
        }
    }

    // MARK: Reading

    func memo(_ id: UUID) -> VoiceMemo? {
        snapshot.memos.first { $0.id == id } ?? snapshot.deleted.first { $0.id == id }
    }

    func transcript(_ id: UUID) -> String? { snapshot.transcripts[id] }

    /// The memo's file (live memos: `Voice Memos/[folder/]name.ext`).
    func fileURL(_ m: VoiceMemo, ext: String = "m4a") -> URL {
        var url = directory
        if m.deletedAt != nil {
            url = url.appendingPathComponent(VoiceMemoStore.deletedFolder, isDirectory: true)
                .appendingPathComponent(m.id.uuidString, isDirectory: true)
        } else if let f = m.folder {
            url = url.appendingPathComponent(f, isDirectory: true)
        }
        return url.appendingPathComponent("\(m.fileBase).\(ext)")
    }

    var latest: VoiceMemo? { snapshot.memos.first }

    // MARK: Recording

    /// Opens the recording sheet (Record button, Siri, Shortcuts).
    func requestRecording(folder: String? = nil) {
        guard !recorder.isActive else {
            showRecorder = true
            return
        }
        recordingFolder = folder
        showRecorder = true
    }

    func startRecording() async {
        guard !recorder.isActive else { return }
        stopPlayback(release: false)
        await handoff.begin(music: music())
        do {
            let url = try await store.newRecordingURL()
            // on failure the sheet stays up with the recorder's message and a Close button
            if !(await recorder.start(into: url)) { await releaseAudioIfIdle() }
        } catch {
            recorder.message = error.localizedDescription
            await releaseAudioIfIdle()
        }
    }

    /// Stops and files the recording; transcribes it if the setting is on.
    func finishRecording() async {
        guard let r = recorder.finish() else { return }
        await releaseAudioIfIdle()
        let store = self.store
        do {
            var memo: VoiceMemo
            do {
                memo = try await store.addRecording(from: r.url, recordedAt: r.startedAt, duration: r.duration,
                                                    levels: r.levels, folder: recordingFolder)
            } catch LifeStoreError.invalid {
                // the folder went away meanwhile: keep the recording at the top level
                memo = try await store.addRecording(from: r.url, recordedAt: r.startedAt, duration: r.duration,
                                                    levels: r.levels, folder: nil)
            }
            lastSaved = memo.id
            if settings.autoTranscribe { transcribe(memo.id) }
        } catch {
            errorMessage = "The recording couldn't be saved: \(error.localizedDescription)"
        }
    }

    func cancelRecording() {
        recorder.cancel()
        Task { await releaseAudioIfIdle() }
    }

    // MARK: Playback

    func load(_ m: VoiceMemo) {
        player.load(fileURL(m), id: m.id)
    }

    func togglePlayback() {
        if player.isPlaying {
            player.pause()
        } else {
            Task {
                await handoff.begin(music: music())
                player.play()
            }
        }
    }

    /// Leaving the memo: playback stops for good and the music may resume.
    func stopPlayback(release: Bool = true) {
        player.stop()
        if release { Task { await releaseAudioIfIdle() } }
    }

    private func releaseAudioIfIdle() async {
        guard !recorder.isActive, !player.isPlaying else { return }
        await handoff.end(music: music())
    }

    // MARK: Transcription

    func transcribe(_ id: UUID) {
        guard !transcribing.contains(id) else { return }
        transcribing.append(id)
        transcriptionErrors[id] = nil
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let next = self.transcribing.first {
                await self.runTranscription(next)
                self.transcribing.removeAll { $0 == next }
            }
            self?.worker = nil
        }
    }

    private func runTranscription(_ id: UUID) async {
        guard let m = snapshot.memos.first(where: { $0.id == id }) else { return }
        let url = fileURL(m)
        let language = settings.language
        do {
            let result = try await VoiceMemoTranscriber.transcribe(url, language: language)
            try await store.setTranscript(id, text: result.text, language: result.language)
        } catch is CancellationError {
        } catch {
            transcriptionErrors[id] = error.localizedDescription
        }
    }

    func removeTranscript(_ m: VoiceMemo) {
        let id = m.id
        run { try await $0.removeTranscript(id) }
    }

    // MARK: Editing

    func rename(_ m: VoiceMemo, to title: String) {
        let id = m.id
        run { _ = try await $0.rename(id, to: title) }
    }

    func setFavorite(_ m: VoiceMemo, _ on: Bool) {
        let id = m.id
        run { try await $0.setFavorite(id, on) }
    }

    func move(_ m: VoiceMemo, to folder: String?) {
        let id = m.id
        if player.loadedID == id { stopPlayback() }
        run { try await $0.move(id, toFolder: folder) }
    }

    func duplicate(_ m: VoiceMemo) {
        let id = m.id
        run { _ = try await $0.duplicate(id) }
    }

    func delete(_ m: VoiceMemo) {
        let id = m.id
        if player.loadedID == id { stopPlayback() }
        run { try await $0.delete(id) }
    }

    func restore(_ m: VoiceMemo) {
        let id = m.id
        run { _ = try await $0.restore(id) }
    }

    func erase(_ m: VoiceMemo) {
        let id = m.id
        run { try await $0.erase(id) }
    }

    func eraseAllDeleted() {
        run { await $0.eraseAllDeleted() }
    }

    func restoreAllDeleted() {
        let ids = snapshot.deleted.map(\.id)
        run { store in for id in ids { _ = try? await store.restore(id) } }
    }

    /// Keeps or removes the selection, then re-transcribes if the memo had a transcript.
    func trim(_ m: VoiceMemo, segments: [ClosedRange<TimeInterval>]) async -> Bool {
        let id = m.id
        let source = fileURL(m)
        let hadTranscript = m.hasTranscript
        if player.loadedID == id { stopPlayback() }
        do {
            let target = try await store.newRecordingURL()
            try await VoiceMemoFiles.export(source, segments: segments, to: target)
            let info = await VoiceMemoFiles.analyze(target)
            let duration = info?.duration ?? VoiceMemoTrim.length(segments)
            let levels = info?.levels ?? VoiceMemoWaveform.crop(VoiceMemoWaveform.decode(m.waveform), duration: m.duration, segments: segments)
            _ = try await store.replaceAudio(id, with: target, duration: duration, levels: levels)
            if hadTranscript { transcribe(id) }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: Folders

    func createFolder(_ name: String) {
        run { _ = try await $0.createFolder(name) }
    }

    func renameFolder(_ old: String, to name: String) {
        run { try await $0.renameFolder(old, to: name) }
    }

    func deleteFolder(_ name: String) {
        if let id = player.loadedID, memo(id)?.folder == name { stopPlayback() }
        run { try await $0.deleteFolder(name) }
    }

    // MARK: Settings

    func update(_ change: (inout VoiceMemoSettings) -> Void) {
        var s = settings
        change(&s)
        settings = s
        let snapshot = s
        run { try await $0.saveSettings(snapshot) }
    }

    // MARK: Helpers

    /// Audio added from the Files app has no length or waveform yet: read them once.
    private func measureUnknown() {
        let todo = snapshot.memos.filter { $0.duration == 0 && !measured.contains($0.id) }
        guard !todo.isEmpty else { return }
        for m in todo { measured.insert(m.id) }
        let store = self.store
        let jobs = todo.map { ($0.id, fileURL($0)) }
        Task.detached(priority: .utility) {
            for (id, url) in jobs {
                guard let info = await VoiceMemoFiles.analyze(url), info.duration > 0 else { continue }
                try? await store.setDuration(id, info.duration, levels: info.levels)
            }
        }
    }

    private func run(_ work: @escaping @Sendable (VoiceMemoStore) async throws -> Void) {
        let store = self.store
        Task { [weak self] in
            do {
                try await work(store)
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }
}
