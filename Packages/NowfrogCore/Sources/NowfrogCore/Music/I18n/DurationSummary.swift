/// `SF/src/core/music/duration.ts`: album footer ("3 brani, 10 minuti") and collection line ("42 brani · 2 h 31 min").
/// One unknown duration (0) shows only the number of songs: a partial total would be wrong.
extension SFTranslator {
    public func trackCount(_ n: Int) -> String { t("common.trackCount", ["count": .number(Double(n))]) }

    private func totalMinutes(_ d: [Int]) -> (h: Int, m: Int) {
        let total = max(1, Int((Double(d.reduce(0, +)) / 60).rounded(.toNearestOrAwayFromZero)))
        return (total / 60, total % 60)
    }

    public func tracksSummary(_ durations: [Int]) -> String {
        guard !durations.isEmpty else { return "" }
        let tracks = trackCount(durations.count)
        if durations.contains(where: { $0 <= 0 }) { return tracks }
        let (h, m) = totalMinutes(durations)
        let minutes = t("duration.minutes", ["count": .number(Double(m))])
        if h == 0 { return t("duration.summary", ["tracks": .string(tracks), "time": .string(minutes)]) }
        let hours = t("duration.hours", ["count": .number(Double(h))])
        let time = m == 0 ? hours : t("duration.hoursMinutes", ["hours": .string(hours), "minutes": .string(minutes)])
        return t("duration.summary", ["tracks": .string(tracks), "time": .string(time)])
    }

    public func collectionSummary(_ durations: [Int]) -> String {
        let tracks = trackCount(durations.count)
        if durations.isEmpty || durations.contains(where: { $0 <= 0 }) { return tracks }
        let (h, m) = totalMinutes(durations)
        let time = h == 0 ? t("duration.shortMinutes", ["minutes": .number(Double(m))])
            : m == 0 ? t("duration.shortHours", ["hours": .number(Double(h))])
            : t("duration.shortHoursMinutes", ["hours": .number(Double(h)), "minutes": .number(Double(m))])
        return t("duration.collection", ["tracks": .string(tracks), "time": .string(time)])
    }
}
