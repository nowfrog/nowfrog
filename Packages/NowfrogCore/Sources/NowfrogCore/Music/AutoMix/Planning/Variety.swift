import Foundation

/// Variety of the smart planner (SF `variety.ts`): memory of the last styles used (penalty for repeats) and a stable
/// seed per transition. The memory lives in app_state under `settingMixMemory`: device state, not a setting, so it is
/// not in the backup.
public enum AutoMixVariety {
    /// app_state key of the style memory (not in the backup keys).
    public static let settingMixMemory = "automix.mixMemory"
    /// Styles remembered.
    public static let varietyMemory = 6
    /// Penalty of the last use of a style.
    public static let varietyPenalty: Double = 0.15
    /// Each older use weighs half the previous one.
    public static let varietyDecay: Double = 0.5

    /// A JSON value as JS sees it after JSON.parse (only what parseMixMemory looks at).
    private enum JSONValue: Decodable {
        case bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue]), null

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { self = .null; return }
            if let b = try? c.decode(Bool.self) { self = .bool(b); return }
            if let n = try? c.decode(Double.self) { self = .number(n); return }
            if let s = try? c.decode(String.self) { self = .string(s); return }
            if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    /// Reads the saved memory: unreadable text or invalid fields give a valid memory (unknown styles dropped).
    public static func parseMixMemory(_ raw: String?) -> MixMemory {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .empty }
        let fields: [String: JSONValue]
        switch value {
        case let .object(o): fields = o
        case .array: fields = [:]   // typeof [] === 'object' in JS: no fields
        default: return .empty
        }
        var count = 0
        if case let .number(n)? = fields["count"], n >= 0, n.rounded(.towardZero) == n, let i = Int(exactly: n) { count = i }
        var recent: [MixStyleId] = []
        if case let .array(items)? = fields["recent"] {
            for item in items {
                if case let .string(s) = item, let id = MixStyleId(rawValue: s) { recent.append(id) }
            }
        }
        return MixMemory(count: count, recent: Array(recent.prefix(varietyMemory)))
    }

    /// JSON of the memory, as SF `JSON.stringify({ count, recent })`.
    public static func serializeMixMemory(_ m: MixMemory) -> String {
        let recent = m.recent.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        return "{\"count\":\(m.count),\"recent\":[\(recent)]}"
    }

    /// Records a transition: counter + 1, the style first, memory cut to varietyMemory.
    public static func rememberStyle(_ m: MixMemory, _ style: MixStyleId) -> MixMemory {
        MixMemory(count: m.count + 1, recent: Array(([style] + m.recent).prefix(varietyMemory)))
    }

    /// Sum of varietyPenalty * varietyDecay^k over each use of `style` (k = position, 0 = most recent).
    public static func varietyPenalty(_ m: MixMemory, _ style: MixStyleId) -> Double {
        var total = 0.0
        var weight = varietyPenalty
        for used in m.recent {
            if used == style { total += weight }
            weight *= varietyDecay
        }
        return total
    }

    /// The last two styles used are the same: that style, otherwise nil.
    public static func repeatedTwice(_ m: MixMemory) -> MixStyleId? {
        m.recent.count >= 2 && m.recent[0] == m.recent[1] ? m.recent[0] : nil
    }

    /// Stable seed of the transition (32-bit FNV-1a over the UTF-16 code units of `from\0next\0count`).
    public static func transitionSeed(_ fromId: String, _ nextId: String, _ count: Int) -> UInt32 {
        let text = "\(fromId)\u{0000}\(nextId)\u{0000}\(count)"
        var h: UInt32 = 0x811c_9dc5
        for unit in text.utf16 {
            h ^= UInt32(unit)
            h = h &* 0x0100_0193
        }
        return h
    }

    /// Deterministic pseudo-random generator (mulberry32): values in [0, 1).
    public static func seededRandom(_ seed: UInt32) -> () -> Double {
        var s = seed
        return {
            s = s &+ 0x6d2b_79f5
            var t = s
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4_294_967_296
        }
    }
}
