import Foundation

extension ActivityKind {
    /// A voice memo was recorded (value: its length in minutes).
    public static let recorded = ActivityKind(rawValue: "recorded")
}

/// One recording of the Voice Memos section (design §6). On disk, in `Documents/Voice Memos/[<folder>/]`:
/// `<name>.m4a` (the audio), `<name>.json` (this metadata) and, once transcribed, `<name>.txt`.
/// The folder and the file name come from where the files are, not from the JSON.
public struct VoiceMemo: Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// The full title as typed (the file name is a cleaned-up copy).
    public var title: String
    public var recordedAt: Date
    /// Seconds; 0 while unknown (audio added from the Files app, not measured yet).
    public var duration: TimeInterval
    /// nil = top level ("All Recordings" only).
    public var folder: String?
    public var favorite: Bool
    /// Levels 0…255 spread evenly over the recording.
    public var waveform: [UInt8]
    public var transcriptLanguage: String?
    public var transcribedAt: Date?
    public var editedAt: Date?
    /// Set while the memo is in Recently Deleted.
    public var deletedAt: Date?
    public var hasTranscript: Bool
    /// The file name without extension.
    public var fileBase: String

    public init(id: UUID = UUID(), title: String, recordedAt: Date, duration: TimeInterval, folder: String? = nil,
                favorite: Bool = false, waveform: [UInt8] = [], transcriptLanguage: String? = nil, transcribedAt: Date? = nil,
                editedAt: Date? = nil, deletedAt: Date? = nil, hasTranscript: Bool = false, fileBase: String = "") {
        self.id = id
        self.title = title
        self.recordedAt = recordedAt
        self.duration = duration
        self.folder = folder
        self.favorite = favorite
        self.waveform = waveform
        self.transcriptLanguage = transcriptLanguage
        self.transcribedAt = transcribedAt
        self.editedAt = editedAt
        self.deletedAt = deletedAt
        self.hasTranscript = hasTranscript
        self.fileBase = fileBase.isEmpty ? VoiceMemoNaming.sanitize(title) : fileBase
    }
}

/// `<name>.json`: what the audio file itself cannot hold. Tolerant: hand-edited files with keys missing still load.
struct VoiceMemoSidecar: Codable, Equatable {
    var version = 1
    var id: UUID
    var title: String
    var recordedAt: Date
    var duration: TimeInterval
    var favorite: Bool
    var waveform: [UInt8]
    var transcriptLanguage: String?
    var transcribedAt: Date?
    var editedAt: Date?
    var deletedAt: Date?
    /// The folder a deleted memo came from (nil = top level), so Restore puts it back there.
    var deletedFrom: String?

    init(_ m: VoiceMemo, deletedFrom: String? = nil) {
        id = m.id
        title = m.title
        recordedAt = m.recordedAt
        duration = m.duration
        favorite = m.favorite
        waveform = m.waveform
        transcriptLanguage = m.transcriptLanguage
        transcribedAt = m.transcribedAt
        editedAt = m.editedAt
        deletedAt = m.deletedAt
        self.deletedFrom = deletedFrom
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, title, recordedAt, duration, favorite, waveform, transcriptLanguage, transcribedAt, editedAt
        case deletedAt, deletedFrom
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        id = try c.decode(UUID.self, forKey: .id)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        recordedAt = try c.decode(Date.self, forKey: .recordedAt)
        duration = max(0, (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? 0)
        favorite = (try? c.decodeIfPresent(Bool.self, forKey: .favorite)) ?? false
        waveform = (try? c.decodeIfPresent([UInt8].self, forKey: .waveform)) ?? []
        transcriptLanguage = try? c.decodeIfPresent(String.self, forKey: .transcriptLanguage)
        transcribedAt = try? c.decodeIfPresent(Date.self, forKey: .transcribedAt)
        editedAt = try? c.decodeIfPresent(Date.self, forKey: .editedAt)
        deletedAt = try? c.decodeIfPresent(Date.self, forKey: .deletedAt)
        deletedFrom = try? c.decodeIfPresent(String.self, forKey: .deletedFrom)
    }

    func memo(folder: String?, fileBase: String, hasTranscript: Bool) -> VoiceMemo {
        VoiceMemo(id: id, title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fileBase : title,
                  recordedAt: recordedAt, duration: duration, folder: folder, favorite: favorite, waveform: waveform,
                  transcriptLanguage: transcriptLanguage, transcribedAt: transcribedAt, editedAt: editedAt,
                  deletedAt: deletedAt, hasTranscript: hasTranscript, fileBase: fileBase)
    }
}

/// The section's preferences: `Voice Memos/settings.json` (in Files and in the backup).
public struct VoiceMemoSettings: Codable, Equatable, Sendable {
    /// Transcribe each new recording on the phone as soon as it is saved.
    public var autoTranscribe: Bool
    /// Transcription language (BCP 47, e.g. "it-IT"); nil = the phone's language.
    public var language: String?
    /// Days a deleted memo stays in Recently Deleted; 0 = until erased by hand.
    public var keepDeletedDays: Int

    public init(autoTranscribe: Bool = true, language: String? = nil, keepDeletedDays: Int = 30) {
        self.autoTranscribe = autoTranscribe
        self.language = language
        self.keepDeletedDays = keepDeletedDays
    }

    private enum CodingKeys: String, CodingKey { case autoTranscribe, language, keepDeletedDays }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoTranscribe = (try? c.decodeIfPresent(Bool.self, forKey: .autoTranscribe)) ?? true
        language = try? c.decodeIfPresent(String.self, forKey: .language)
        keepDeletedDays = max(0, (try? c.decodeIfPresent(Int.self, forKey: .keepDeletedDays)) ?? 30)
    }
}

// MARK: Naming

public enum VoiceMemoNaming {
    public static let maxLength = 80
    /// Names a memo's files may not take (the section's own files sit next to them).
    static let reserved: Set<String> = ["activity", "settings"]

    /// A file-system-safe name from a title: separators become "-", other forbidden characters go,
    /// whitespace collapses, no leading or trailing dots.
    public static func sanitize(_ title: String) -> String {
        var out = ""
        for ch in title {
            switch ch {
            case "/", "\\", ":": out.append("-")
            case "*", "?", "\"", "<", ">", "|": continue
            default:
                if ch.unicodeScalars.allSatisfy({ CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) {
                    out.append(" ")
                } else {
                    out.append(ch)
                }
            }
        }
        let collapsed = out.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        var trimmed = Substring(collapsed)
        while let f = trimmed.first, f == "." || f == " " { trimmed = trimmed.dropFirst() }
        while let l = trimmed.last, l == "." || l == " " { trimmed = trimmed.dropLast() }
        var result = String(trimmed.prefix(maxLength))
        while let l = result.last, l == "." || l == " " { result.removeLast() }
        return result.isEmpty ? "Recording" : result
    }

    /// `base`, or `base 2`, `base 3`… so it is not among `taken` (compared ignoring case).
    public static func uniqueBase(_ base: String, taken: Set<String>) -> String {
        let lower = Set(taken.map { $0.lowercased() }).union(reserved)
        if !lower.contains(base.lowercased()) { return base }
        var n = 2
        while lower.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    /// "New Recording", then "New Recording 2", … one past the highest in use.
    public static func defaultTitle(existing: [String]) -> String {
        let stem = "New Recording"
        var highest = 0
        for t in existing {
            if t == stem { highest = max(highest, 1); continue }
            guard t.hasPrefix(stem + " "), let n = Int(t.dropFirst(stem.count + 1)) else { continue }
            highest = max(highest, n)
        }
        return highest == 0 ? stem : "\(stem) \(highest + 1)"
    }
}

// MARK: Format

public enum VoiceMemoFormat {
    /// "0:05", "12:34", "1:02:03".
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// The running clock while recording: "01:05.32", "1:02:05.50".
    public static func recording(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, seconds) : 0
        let hundredths = Int((total * 100).rounded(.down))
        let cs = hundredths % 100
        let s = hundredths / 100
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d.%02d", h, m, sec, cs) : String(format: "%02d:%02d.%02d", m, sec, cs)
    }
}

// MARK: Waveform

public enum VoiceMemoWaveform {
    /// Points kept in a memo's sidecar (about one per second for ten minutes; longer recordings are squeezed).
    public static let maxStoredPoints = 600
    /// Meter readings at or below this many dB count as silence.
    public static let floorDecibels: Float = -50

    /// A meter reading (dBFS) as 0…1.
    public static func level(decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels - floorDecibels) / -floorDecibels))
    }

    /// `count` points from `levels`: the loudest of each bucket when shrinking, repeated points when growing.
    public static func resample(_ levels: [Float], to count: Int) -> [Float] {
        guard count > 0, !levels.isEmpty else { return [] }
        if levels.count == count { return levels }
        if levels.count < count {
            return (0..<count).map { levels[min(levels.count - 1, $0 * levels.count / count)] }
        }
        return (0..<count).map { i in
            let from = i * levels.count / count
            let to = max(from + 1, (i + 1) * levels.count / count)
            return levels[from..<to].max() ?? 0
        }
    }

    /// The peak (absolute value, at most 1) of each of `buckets` equal slices of PCM samples.
    public static func peaks(samples: [Float], buckets: Int) -> [Float] {
        resample(samples.map { min(1, abs($0)) }, to: min(buckets, samples.count))
    }

    public static func encode(_ levels: [Float]) -> [UInt8] {
        levels.map { UInt8((min(1, max(0, $0.isFinite ? $0 : 0)) * 255).rounded()) }
    }

    public static func decode(_ bytes: [UInt8]) -> [Float] {
        bytes.map { Float($0) / 255 }
    }

    /// The points that cover the kept parts of the timeline (after a trim), in order.
    public static func crop<T>(_ levels: [T], duration: TimeInterval, segments: [ClosedRange<TimeInterval>]) -> [T] {
        guard duration > 0, !levels.isEmpty else { return [] }
        var out: [T] = []
        let n = Double(levels.count)
        for seg in segments {
            let from = max(0, Int((seg.lowerBound / duration * n).rounded()))
            let to = min(levels.count, Int((seg.upperBound / duration * n).rounded()))
            if from < to { out.append(contentsOf: levels[from..<to]) }
        }
        return out
    }
}

// MARK: Trim

public enum VoiceMemoTrim {
    public enum Mode: Sendable { case keep, remove }
    /// Nothing shorter than this is kept or removed.
    public static let minimumLength: TimeInterval = 0.5

    /// The parts of the recording that stay: the selection (keep) or what is around it (remove).
    /// nil when the edit would change nothing, leave nothing, or touch less than `minimumLength`.
    public static func segments(_ mode: Mode, start: TimeInterval, end: TimeInterval,
                                duration: TimeInterval) -> [ClosedRange<TimeInterval>]? {
        guard duration > minimumLength else { return nil }
        let a = min(max(0, min(start, end)), duration)
        let b = min(max(0, max(start, end)), duration)
        guard b - a >= minimumLength else { return nil }
        switch mode {
        case .keep:
            if a == 0 && b == duration { return nil }
            return [a...b]
        case .remove:
            var out: [ClosedRange<TimeInterval>] = []
            if a > 0 { out.append(0...a) }
            if b < duration { out.append(b...duration) }
            guard length(out) >= minimumLength else { return nil }
            return out
        }
    }

    public static func length(_ segments: [ClosedRange<TimeInterval>]) -> TimeInterval {
        segments.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }
}

// MARK: Playback

public enum VoiceMemoPlayback {
    public static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    public static let skip: TimeInterval = 15

    public static func nextSpeed(after current: Float) -> Float {
        speeds.first { $0 > current + 0.001 } ?? speeds[0]
    }

    public static func seek(from current: TimeInterval, by delta: TimeInterval, duration: TimeInterval) -> TimeInterval {
        min(max(0, current + delta), max(0, duration))
    }

    /// "1×", "1.25×", "0.5×".
    public static func speedLabel(_ speed: Float) -> String {
        var s = String(format: "%.2f", speed)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s + "×"
    }
}

// MARK: Transcript

public enum VoiceMemoTranscript {
    /// The recognizer's pieces as one text.
    public static func join(_ segments: [String]) -> String {
        segments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

// MARK: Query

public enum VoiceMemoQuery {
    public enum Scope: Hashable, Sendable {
        case all, favorites
        case folder(String)
    }

    /// Newest first; `text` matches the title, folder or transcript, ignoring case and accents.
    public static func filter(_ memos: [VoiceMemo], scope: Scope, text: String, transcripts: [UUID: String]) -> [VoiceMemo] {
        let terms = SearchIndex.words(SearchIndex.fold(text)).map(String.init)
        return memos.filter { m in
            switch scope {
            case .all: break
            case .favorites: guard m.favorite else { return false }
            case .folder(let f): guard m.folder == f else { return false }
            }
            guard !terms.isEmpty else { return true }
            let hay = SearchIndex.fold([m.title, m.folder ?? "", transcripts[m.id] ?? ""].joined(separator: "\n"))
            return terms.allSatisfy { hay.contains($0) }
        }
        .sorted { ($0.recordedAt, $0.id.uuidString) > ($1.recordedAt, $1.id.uuidString) }
    }
}
