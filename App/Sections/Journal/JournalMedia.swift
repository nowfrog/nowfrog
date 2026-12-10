import SwiftUI
import AVFoundation
import AVKit
import CoreLocation
import ImageIO
import NowfrogCore

// MARK: Images

enum JournalImages {
    /// A downsampled image from a file (HEIC, JPEG, PNG), decoded off the main thread.
    nonisolated static func thumbnail(_ url: URL, maxPixel: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    nonisolated static func thumbnail(_ data: Data, maxPixel: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }
}

/// A saved photo of an entry. Never cached outside the Journal's protected folder.
struct JournalThumbnail: View {
    let entryID: UUID
    let attachment: JournalAttachment
    var maxPixel = 300
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(.tertiarySystemFill))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: attachment.kind == .video ? "video" : "photo").foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: "\(entryID)/\(attachment.fileName)") {
            guard attachment.kind == .photo, let url = await env.journal.attachmentURL(attachment, of: entryID) else { return }
            image = await JournalImages.thumbnail(url, maxPixel: maxPixel)
        }
    }
}

/// Saved and not-yet-saved media in the editor, each removable.
struct JournalMediaStrip: View {
    let entryID: UUID?
    let attachments: [JournalAttachment]
    let pending: [JournalPendingMedia]
    let remove: (JournalAttachment) -> Void
    let removePending: (JournalPendingMedia) -> Void

    var body: some View {
        if !attachments.isEmpty || !pending.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let entryID {
                        ForEach(attachments) { a in
                            tile(remove: { remove(a) }) {
                                if a.kind == .audio {
                                    audioTile(a.fileName)
                                } else {
                                    JournalThumbnail(entryID: entryID, attachment: a)
                                }
                            }
                        }
                    }
                    ForEach(pending) { p in
                        tile(remove: { removePending(p) }) {
                            if p.kind == .audio {
                                audioTile("New recording")
                            } else {
                                JournalPendingThumbnail(data: p.data)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func audioTile(_ name: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: "waveform").font(.title2)
            Text(name).font(.caption2).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.tertiarySystemFill))
    }

    private func tile<C: View>(remove: @escaping () -> Void, @ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(width: 84, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .padding(4)
                .accessibilityLabel("Remove")
            }
    }
}

struct JournalPendingThumbnail: View {
    let data: Data
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(.tertiarySystemFill))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .clipped()
        .task { image = await JournalImages.thumbnail(data, maxPixel: 300) }
    }
}

// MARK: Audio

/// Records one clip (AAC, .m4a) into `Journal/.recording/` (complete protection), hands back its bytes and deletes
/// the file. Leftovers from a crash are swept at launch (`JournalScratch.sweep`).
///
/// nowfrog's music pauses when the recording starts (`AudioHandoff`) and stays paused after it: the user resumes it.
@MainActor @Observable
final class JournalRecorder {
    private(set) var isRecording = false
    private(set) var elapsed: TimeInterval = 0
    private(set) var level: Float = 0
    var message: String?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let journal: URL
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private let music: @MainActor () -> MusicService?
    @ObservationIgnored private let handoff = AudioHandoff(resumeAfter: false)

    init(journal: URL, music: @escaping @MainActor () -> MusicService? = { nil }) {
        self.journal = journal
        self.music = music
    }

    func start() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Allow the microphone for nowfrog in Settings to record."
            return
        }
        await handoff.begin(music: music())
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let target = try JournalScratch.newRecordingURL(in: journal)
            url = target
            let r = try AVAudioRecorder(url: target, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else {
                message = "Could not start recording."
                discard()
                releaseSession()
                return
            }
            recorder = r
            isRecording = true
            elapsed = 0
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } catch {
            message = error.localizedDescription
            discard()
            releaseSession()
        }
    }

    /// Back to playback, as the music player expects (the music stays paused).
    private func releaseSession() {
        let music = self.music
        let handoff = self.handoff
        Task { await handoff.end(music: music()) }
    }

    private func discard() {
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
    }

    private func tick() {
        guard let recorder else { return }
        recorder.updateMeters()
        elapsed = recorder.currentTime
        level = max(0, (recorder.averagePower(forChannel: 0) + 60) / 60)
    }

    /// Stops and returns the clip (nil if nothing was recorded).
    func stop() -> Data? {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        releaseSession()
        guard let url else { return nil }
        let data = try? Data(contentsOf: url)
        discard()
        return data
    }

    func cancel() {
        _ = stop()
    }
}

struct JournalRecorderView: View {
    let done: (Data?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var recorder: JournalRecorder

    init(journal: URL, music: @escaping @MainActor () -> MusicService? = { nil }, done: @escaping (Data?) -> Void) {
        self.done = done
        _recorder = State(initialValue: JournalRecorder(journal: journal, music: music))
    }

    var body: some View {
        VStack(spacing: 18) {
            Text(recorder.isRecording ? "Recording" : "Audio Recording")
                .font(.headline)
            Text(Duration.seconds(recorder.elapsed).formatted(.time(pattern: .minuteSecond)))
                .font(.system(size: 40, weight: .light, design: .rounded).monospacedDigit())
            Capsule()
                .fill(Color.red.opacity(0.7))
                .frame(width: 40 + CGFloat(recorder.level) * 200, height: 6)
                .animation(.linear(duration: 0.1), value: recorder.level)
            if let message = recorder.message {
                Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack(spacing: 24) {
                Button("Cancel") {
                    recorder.cancel()
                    dismiss()
                }
                Button {
                    if recorder.isRecording {
                        done(recorder.stop())
                        dismiss()
                    } else {
                        Task { await recorder.start() }
                    }
                } label: {
                    Image(systemName: recorder.isRecording ? "stop.circle.fill" : "record.circle")
                        .font(.system(size: 56))
                        .foregroundStyle(.red)
                }
                .accessibilityLabel(recorder.isRecording ? "Stop and keep" : "Start recording")
            }
        }
        .padding()
        .onDisappear { if recorder.isRecording { recorder.cancel() } }
    }
}

/// Plays one recording of an entry.
@MainActor @Observable
final class JournalAudioPlayer {
    private(set) var playing: String?
    @ObservationIgnored private var player: AVAudioPlayer?

    func toggle(_ url: URL, key: String) {
        if playing == key {
            stop()
            return
        }
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            p.play()
            player = p
            playing = key
        } catch {
            playing = nil
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }
}

// MARK: Place

/// One location fix and its place name, asked only when an entry is being written.
@MainActor
final class JournalLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    static func current() async -> JournalLocation? {
        let locator = JournalLocator()
        guard let fix = await locator.fix() else { return nil }
        let lat = fix.coordinate.latitude, lon = fix.coordinate.longitude
        let name = await placeName(fix) ?? String(format: "%.3f, %.3f", lat, lon)
        return JournalLocation(name: name, latitude: (lat * 10_000).rounded() / 10_000, longitude: (lon * 10_000).rounded() / 10_000)
    }

    private func fix() async -> CLLocation? {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        switch manager.authorizationStatus {
        case .denied, .restricted: return nil
        default: break
        }
        return await withCheckedContinuation { c in
            continuation = c
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(15))
                self?.finish(nil)
            }
        }
    }

    private func finish(_ location: CLLocation?) {
        continuation?.resume(returning: location)
        continuation = nil
        manager.delegate = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            switch status {
            case .authorizedWhenInUse, .authorizedAlways: self.manager.requestLocation()
            case .denied, .restricted: finish(nil)
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let last = locations.last
        MainActor.assumeIsolated { finish(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(nil) }
    }

    /// "Messina, Italy" style name from the system's reverse geocoder.
    nonisolated private static func placeName(_ location: CLLocation) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            CLGeocoder().reverseGeocodeLocation(location) { placemarks, _ in
                let p = placemarks?.first
                let parts = [p?.name, p?.locality, p?.country].compactMap { $0 }
                var seen = Set<String>()
                let unique = parts.filter { seen.insert($0).inserted }
                c.resume(returning: unique.isEmpty ? nil : unique.prefix(2).joined(separator: ", "))
            }
        }
    }
}
