import AVFoundation
import Speech
import NowfrogCore

/// On-device transcription of a recording: nothing leaves the phone. SpeechAnalyzer/SpeechTranscriber first (iOS 26,
/// long-form, its language model downloaded once by the system); where the phone or the language does not support
/// it, the older recognizer forced on-device. If neither can run on the phone, it fails rather than use a server.
enum VoiceMemoTranscriber {
    /// The text and the language actually used (BCP 47).
    nonisolated static func transcribe(_ url: URL, language: String?) async throws -> (text: String, language: String) {
        let wanted = Locale(identifier: language ?? Locale.current.identifier)
        do {
            if let result = try await analyzer(url, wanted: wanted) { return result }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // fall through to the on-device recognizer
        }
        return try await recognizer(url, wanted: wanted)
    }

    /// nil when SpeechTranscriber does not handle this phone or language.
    nonisolated private static func analyzer(_ url: URL, wanted: Locale) async throws -> (text: String, language: String)? {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        let collect = Task { () -> [String] in
            var parts: [String] = []
            for try await result in transcriber.results where result.isFinal {
                parts.append(String(result.text.characters))
            }
            return parts
        }
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let parts = try await collect.value
        return (VoiceMemoTranscript.join(parts), locale.identifier(.bcp47))
    }

    nonisolated private static func recognizer(_ url: URL, wanted: Locale) async throws -> (text: String, language: String) {
        guard await authorize() else { throw VoiceMemoError.speechNotAllowed }
        let name = wanted.localizedString(forIdentifier: wanted.identifier) ?? wanted.identifier
        guard let recognizer = SFSpeechRecognizer(locale: wanted), recognizer.supportsOnDeviceRecognition else {
            throw VoiceMemoError.transcriptionUnavailable(name)
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let text = try await run(recognizer, request)
        return (text, wanted.identifier(.bcp47))
    }

    /// The recognizer's callbacks come on its own queue: formed here, outside any actor.
    nonisolated private static func run(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechURLRecognitionRequest) async throws -> String {
        let once = ResumeOnce()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        if once.claim() { c.resume(returning: result.bestTranscription.formattedString) }
                    } else if let error {
                        // "No speech detected" is an empty transcript, not a failure.
                        let ns = error as NSError
                        if ns.domain == "kAFAssistantErrorDomain" && (ns.code == 1110 || ns.code == 1101) {
                            if once.claim() { c.resume(returning: "") }
                        } else if once.claim() {
                            c.resume(throwing: error)
                        }
                    }
                }
                once.task = task
            }
        } onCancel: {
            once.task?.cancel()
        }
    }

    nonisolated private static func authorize() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        default:
            return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { status in
                    c.resume(returning: status == .authorized)
                }
            }
        }
    }

    /// Languages the picker offers: SpeechTranscriber's, else the recognizer's.
    nonisolated static func languages() async -> [Locale] {
        let modern = await SpeechTranscriber.supportedLocales
        let list = modern.isEmpty ? Array(SFSpeechRecognizer.supportedLocales()) : modern
        var seen = Set<String>()
        return list.filter { seen.insert($0.identifier(.bcp47)).inserted }
            .sorted { name($0) < name($1) }
    }

    nonisolated static func name(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }
}

/// Resumes a continuation once, from whichever callback comes first; holds the task for cancellation.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var _task: SFSpeechRecognitionTask?

    var task: SFSpeechRecognitionTask? {
        get { lock.withLock { _task } }
        set { lock.withLock { _task = newValue } }
    }

    func claim() -> Bool {
        lock.withLock {
            if done { return false }
            done = true
            return true
        }
    }
}
