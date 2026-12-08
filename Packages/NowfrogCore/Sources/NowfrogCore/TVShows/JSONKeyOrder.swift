import Foundation

/// The order of an object's keys as written in the JSON bytes (decoders return dictionaries, which have none).
enum JSONKeyOrder {
    /// Keys of the object stored under `name` in the top-level object, in file order; `[]` if absent or not an object.
    static func keys(of name: String, in data: Data) -> [String] {
        let b = [UInt8](data)
        var i = 0
        skipSpace(b, &i)
        guard i < b.count, b[i] == UInt8(ascii: "{") else { return [] }
        i += 1
        while true {
            skipSpace(b, &i)
            guard i < b.count, b[i] == UInt8(ascii: "\"") else { return [] }
            guard let key = string(b, &i) else { return [] }
            skipSpace(b, &i)
            guard i < b.count, b[i] == UInt8(ascii: ":") else { return [] }
            i += 1
            skipSpace(b, &i)
            if key == name {
                return i < b.count && b[i] == UInt8(ascii: "{") ? objectKeys(b, &i) : []
            }
            guard skipValue(b, &i) else { return [] }
            skipSpace(b, &i)
            guard i < b.count, b[i] == UInt8(ascii: ",") else { return [] }
            i += 1
        }
    }

    private static func objectKeys(_ b: [UInt8], _ i: inout Int) -> [String] {
        var keys: [String] = []
        i += 1
        while true {
            skipSpace(b, &i)
            guard i < b.count, b[i] == UInt8(ascii: "\""), let key = string(b, &i) else { return keys }
            keys.append(key)
            skipSpace(b, &i)
            guard i < b.count, b[i] == UInt8(ascii: ":") else { return keys }
            i += 1
            skipSpace(b, &i)
            guard skipValue(b, &i) else { return keys }
            skipSpace(b, &i)
            guard i < b.count, b[i] == UInt8(ascii: ",") else { return keys }
            i += 1
        }
    }

    private static func skipSpace(_ b: [UInt8], _ i: inout Int) {
        while i < b.count, b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D { i += 1 }
    }

    /// Reads a string starting at the opening quote; leaves `i` after the closing quote.
    private static func string(_ b: [UInt8], _ i: inout Int) -> String? {
        let start = i
        guard skipString(b, &i) else { return nil }
        let raw = Data(b[start..<i])
        if let s = try? JSONDecoder().decode(String.self, from: raw) { return s }
        return (try? JSONSerialization.jsonObject(with: raw, options: .fragmentsAllowed)) as? String
    }

    private static func skipString(_ b: [UInt8], _ i: inout Int) -> Bool {
        i += 1
        while i < b.count {
            switch b[i] {
            case UInt8(ascii: "\\"): i += 2
            case UInt8(ascii: "\""): i += 1; return true
            default: i += 1
            }
        }
        return false
    }

    private static func skipValue(_ b: [UInt8], _ i: inout Int) -> Bool {
        guard i < b.count else { return false }
        switch b[i] {
        case UInt8(ascii: "\""):
            return skipString(b, &i)
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            var depth = 0
            while i < b.count {
                switch b[i] {
                case UInt8(ascii: "\""):
                    guard skipString(b, &i) else { return false }
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                    if depth == 0 { i += 1; return true }
                default:
                    break
                }
                i += 1
            }
            return false
        default:
            while i < b.count, ![UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]"), 0x20, 0x09, 0x0A, 0x0D].contains(b[i]) { i += 1 }
            return true
        }
    }
}
