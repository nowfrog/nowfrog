import Foundation

/// HalfFrog keeps a game's save as one ZIP. Emulator saves come as anything (`.sav`, `.srm`, `.state`, `.7z`…):
/// a ZIP goes up as it is, any other file is wrapped in a ZIP that holds it under its own name, so downloading the
/// save gives the original file back.
public enum GameSaveArchive {
    /// The largest file taken as a save (the whole file is read into memory to upload).
    public static let maxBytes = 200 * 1024 * 1024

    public enum ArchiveError: Error, Equatable, LocalizedError {
        case empty
        case tooBig(Int)

        public var errorDescription: String? {
            switch self {
            case .empty: return "The save file is empty."
            case .tooBig(let n): return "The save file is \(n / (1024 * 1024)) MB; HalfFrog takes saves up to \(GameSaveArchive.maxBytes / (1024 * 1024)) MB."
            }
        }
    }

    /// Starts like a ZIP: a local file header, or the end record of an empty archive.
    public static func isZip(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b = [UInt8](data.prefix(4))
        return b[0] == 0x50 && b[1] == 0x4B && ((b[2] == 0x03 && b[3] == 0x04) || (b[2] == 0x05 && b[3] == 0x06))
    }

    /// The bytes to upload as the save: the ZIP itself, or the file wrapped in one under `filename`.
    public static func zip(_ data: Data, filename: String) throws -> Data {
        guard !data.isEmpty else { throw ArchiveError.empty }
        guard data.count <= maxBytes else { throw ArchiveError.tooBig(data.count) }
        if isZip(data) { return data }
        return StoredZip.write([StoredZip.Entry(name: entryName(filename), data: data)])
    }

    /// The file's own name, without folders; "save.dat" when there is none.
    static func entryName(_ filename: String) -> String {
        let last = filename.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let t = last.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "save.dat" : t
    }
}
