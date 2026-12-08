import Foundation

extension MusicLibrary {
    /// Saved aurora palette for an artwork key (SF `library.getPalette`): invalid rows count as missing.
    public func palette(_ url: String) async throws -> [String]? {
        guard let raw = try await db.query("SELECT colors FROM artwork_palettes WHERE url = ?", [.text(url)]).first?["colors"]?.string,
              let data = raw.data(using: .utf8),
              let colors = try? JSONDecoder().decode([String].self, from: data), !colors.isEmpty,
              colors.allSatisfy({ $0.count == 7 && $0.hasPrefix("#") && $0.dropFirst().allSatisfy(\.isHexDigit) }) else { return nil }
        return colors
    }

    public func savePalette(_ url: String, _ colors: [String]) async throws {
        let json = String(decoding: try JSONEncoder().encode(colors), as: UTF8.self)
        try await db.execute("INSERT INTO artwork_palettes (url, colors, computed_at) VALUES (?, ?, ?) ON CONFLICT(url) DO UPDATE SET colors = excluded.colors, computed_at = excluded.computed_at",
                             [.text(url), .text(json), .int(now())])
    }
}
