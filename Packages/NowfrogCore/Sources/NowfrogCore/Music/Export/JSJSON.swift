import Foundation

/// A JSON value with ordered keys, written exactly like JavaScript's `JSON.stringify(value, null, 2)`: Spotifrog's
/// export files compare byte for byte (key order, two-space indentation, `[]`/`{}` when empty, `/` and non-ASCII kept).
public indirect enum JSJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSJSON])
    case object([(String, JSJSON)])

    public static func == (a: JSJSON, b: JSJSON) -> Bool { a.stringify() == b.stringify() }

    public func stringify(indent: Int = 2) -> String {
        var out = ""
        write(into: &out, indent: indent, level: 0)
        return out
    }

    private func write(into out: inout String, indent: Int, level: Int) {
        let pad = String(repeating: " ", count: indent * (level + 1))
        let close = String(repeating: " ", count: indent * level)
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n): out += Self.number(n)
        case .string(let s): Self.quote(s, into: &out)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "[\n"
            for (i, v) in items.enumerated() {
                out += pad
                v.write(into: &out, indent: indent, level: level + 1)
                out += i < items.count - 1 ? ",\n" : "\n"
            }
            out += close + "]"
        case .object(let pairs):
            if pairs.isEmpty { out += "{}"; return }
            out += "{\n"
            for (i, (k, v)) in pairs.enumerated() {
                out += pad
                Self.quote(k, into: &out)
                out += ": "
                v.write(into: &out, indent: indent, level: level + 1)
                out += i < pairs.count - 1 ? ",\n" : "\n"
            }
            out += close + "}"
        }
    }

    /// JavaScript number text: integers without a decimal point, other values in their shortest form; not finite → null.
    static func number(_ n: Double) -> String {
        guard n.isFinite else { return "null" }
        if n == n.rounded(), abs(n) < 1e21 {
            if n == 0 { return "0" }
            if abs(n) < 9.0e15 { return String(Int64(n)) }
        }
        return "\(n)"
    }

    /// JSON.stringify string escaping: `"` `\` and control characters only (short forms where JavaScript uses them).
    static func quote(_ s: String, into out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 {
                    let hex = String(u.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        out += "\""
    }
}
