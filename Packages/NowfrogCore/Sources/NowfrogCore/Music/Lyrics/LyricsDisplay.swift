import Foundation

/// Lyrics view rules (SF `core/lyrics/display.ts`).
public enum LyricsDisplay {
    /// A pause (empty line) shorter than this is not shown: the sung line stays lit.
    public static let minPauseMs = 3000
    /// Position extrapolated between player ticks, never beyond this margin.
    public static let maxExtrapolationMs = 1500
    /// Current line: 32 pt over the others' 30, by a scale.
    public static let activeLineScale = 32.0 / 30.0
    /// Width the synced lines wrap in: 1 / scale, so the scaled current line reaches the right edge exactly.
    public static let lineWidthFraction = 1 / activeLineScale

    /// Empty LRC lines are pauses: trailing ones, repeated ones and those shorter than minPauseMs go.
    public static func prepare(_ lines: [LyricLine]) -> [LyricLine] {
        var end = lines.count
        while end > 0, lines[end - 1].text.isEmpty { end -= 1 }
        var out: [LyricLine] = []
        for i in 0..<end {
            let line = lines[i]
            if line.text.isEmpty {
                if let last = out.last, last.text.isEmpty { continue }
                if let next = lines[(i + 1)..<end].first(where: { !$0.text.isEmpty }), next.timeMs - line.timeMs < minPauseMs { continue }
            }
            out.append(line)
        }
        return out
    }

    /// Estimated position (ms): while playing, the last player position plus the time since (capped); paused: still.
    public static func estimatePositionMs(_ positionSec: Double, sinceMs: Double, playing: Bool) -> Int {
        let base = max(0, positionSec) * 1000
        guard playing else { return Int(base) }
        return Int(base + min(max(0, sinceMs), Double(maxExtrapolationMs)))
    }

    /// A line `offset` lines from the current one (negative = sung): current full and bigger, the others fading;
    /// upcoming slightly lighter than past ones.
    public static func appearance(_ offset: Int) -> (opacity: Double, scale: Double) {
        if offset == 0 { return (1, activeLineScale) }
        if offset < 0 { return (offset == -1 ? 0.32 : 0.22, 1) }
        if offset == 1 { return (0.38, 1) }
        if offset == 2 { return (0.3, 1) }
        return (0.22, 1)
    }
}
