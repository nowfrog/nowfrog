import Foundation

// The frog companion widget: a small pixel frog whose mood follows the day. The mood is worked out here from what
// the widgets already know (reminders done and due, today's TV and total time, new episodes, events left); the frames
// are original 16×16 pixel art, drawn by the widget as rectangles (`FrogSprite.pixels`).

public enum FrogMood: String, CaseIterable, Codable, Sendable {
    /// Reminders done.
    case happy
    /// A new episode is out today.
    case excited
    /// Late at night after a lot of TV (or past the daily limit).
    case sleepy
    /// Something is overdue.
    case worried
    /// Past the daily time limit during the day.
    case dizzy
    /// A full agenda ahead.
    case busy
    /// Nothing in particular.
    case calm
}

/// What the frog knows about the day.
public struct FrogDay: Equatable, Sendable {
    public var remindersDone: Int
    /// Due today or overdue, still open.
    public var remindersOpen: Int
    public var overdue: Int
    public var tvMinutes: Double
    /// Today's dedicated time (every category but music).
    public var totalMinutes: Double
    /// The daily limit the app used to have (Time Spent limits are gone since 1.1.2: always nil now; kept so older
    /// widget files still decode into the same shape). The mood no longer reads it.
    public var limitMinutes: Int?
    /// Episodes out today.
    public var newEpisodes: Int
    /// Today's events not over yet.
    public var eventsLeft: Int

    public init(remindersDone: Int = 0, remindersOpen: Int = 0, overdue: Int = 0, tvMinutes: Double = 0,
                totalMinutes: Double = 0, limitMinutes: Int? = nil, newEpisodes: Int = 0, eventsLeft: Int = 0) {
        self.remindersDone = remindersDone
        self.remindersOpen = remindersOpen
        self.overdue = overdue
        self.tvMinutes = tvMinutes
        self.totalMinutes = totalMinutes
        self.limitMinutes = limitMinutes
        self.newEpisodes = newEpisodes
        self.eventsLeft = eventsLeft
    }

    /// A lot of screen time today (`FrogMoods.lotsOfScreenMinutes`, a fixed 4 h: there are no limits to go past).
    var isLotsOfScreenTime: Bool { totalMinutes >= FrogMoods.lotsOfScreenMinutes }
}

public enum FrogMoods {
    /// "A lot of TV" for the late-night frog.
    public static let lotsOfTVMinutes: Double = 120
    /// "A lot of screen time" in a day (all tracked time but music): 4 h makes a dizzy frog.
    public static let lotsOfScreenMinutes: Double = 240
    /// Reminders done that make a happy frog even with more still to do.
    public static let happyDone = 3
    /// Events left that make a busy frog.
    public static let busyEvents = 3

    /// In order: late night (sleepy after lots of TV or 4 h of screen time, else calm), a new episode, something
    /// overdue, reminders done, 4 h of screen time (dizzy), a full agenda, calm.
    public static func mood(_ d: FrogDay, at date: Date, calendar: Calendar) -> FrogMood {
        let hour = calendar.component(.hour, from: date)
        if hour >= 23 || hour < 5 {
            return d.tvMinutes >= lotsOfTVMinutes || d.isLotsOfScreenTime ? .sleepy : .calm
        }
        if d.newEpisodes > 0 { return .excited }
        if d.overdue > 0 { return .worried }
        if d.remindersDone > 0 && d.remindersOpen == 0 || d.remindersDone >= happyDone { return .happy }
        if d.isLotsOfScreenTime { return .dizzy }
        if d.eventsLeft >= busyEvents { return .busy }
        return .calm
    }

    /// The frog's line under it.
    public static func line(_ mood: FrogMood, day d: FrogDay) -> String {
        switch mood {
        case .happy: return d.remindersDone == 1 ? "1 done today. Ribbit!" : "\(d.remindersDone) done today. Ribbit!"
        case .excited: return d.newEpisodes <= 1 ? "A new episode is out!" : "\(d.newEpisodes) new episodes are out!"
        case .sleepy: return "So much TV… zzz. Bedtime?"
        case .worried: return d.overdue == 1 ? "1 thing is overdue." : "\(d.overdue) things are overdue."
        case .dizzy: return "Lots of screen time. A walk?"
        case .busy: return "\(d.eventsLeft) things on today. Hop to it!"
        case .calm: return "Just chilling on my lily pad."
        }
    }
}

/// The frog's pixel frames: 16×16, one character per pixel ("." is empty), the colours in `palette`.
public enum FrogSprite {
    public static let size = 16

    /// Colour key → "#RRGGBB".
    public static let palette: [Character: String] = [
        "D": "#1F5A2E", // outline, dark green
        "G": "#4CC26A", // body
        "H": "#7FE08F", // highlight
        "L": "#D8F5C8", // belly
        "W": "#FFFFFF", // eye white
        "K": "#14161A", // pupil, mouth
        "P": "#FF8FA8", // cheeks
        "R": "#E2475B", // tongue, open mouth
        "Y": "#FFD43B", // sparkles
        "B": "#5DB8FF", // sweat drop
        "Z": "#C9D3FF", // sleepy z
    ]

    // Rows 0–1: room above the head (z, sparkles, a drop). Rows 2–5: eyes. Rows 6–15: body, mouth, feet.
    private static let body: [String] = [
        ".DGGGGGGGGGGGGD.", // 6
        "DGGPGGGGGGGGPGGD", // 7
        "DGGGGGGGGGGGGGGD", // 8  mouth row (replaced per mood)
        "DGGGGGGGGGGGGGGD", // 9  mouth row (replaced per mood)
        ".DGGLLLLLLLLGGD.", // 10
        ".DGLLLLLLLLLLGD.", // 11
        "DGGDLLLLLLLLDGGD", // 12
        "DGGGDDLLLLDDGGGD", // 13
        ".DGGGDDDDDDGGGD.", // 14
        "..DDD......DDD..", // 15
    ]

    private static let eyesOpen: [String] = [
        "..DDDD....DDDD..", // 2
        ".DWWWWD..DWWWWD.", // 3
        ".DWKKWDDDDWKKWD.", // 4
        ".DGWWGGGGGGWWGD.", // 5
    ]
    private static let eyesClosed: [String] = [
        "..DDDD....DDDD..",
        ".DGGGGD..DGGGGD.",
        ".DKKKKDDDDKKKKD.",
        ".DGGGGGGGGGGGGD.",
    ]
    private static let eyesHappy: [String] = [
        "..DDDD....DDDD..",
        ".DGKKGD..DGKKGD.",
        ".DKGGKDDDDKGGKD.",
        ".DGGGGGGGGGGGGD.",
    ]
    private static let eyesStar: [String] = [
        "..DDDD....DDDD..",
        ".DWYYWD..DWYYWD.",
        ".DYKKYDDDDYKKYD.",
        ".DGWWGGGGGGWWGD.",
    ]
    private static let eyesSpiral: [String] = [
        "..DDDD....DDDD..",
        ".DKKKWD..DKKKWD.",
        ".DKWKKDDDDKWKKD.",
        ".DGWWGGGGGGWWGD.",
    ]
    private static let eyesLookUp: [String] = [
        "..DDDD....DDDD..",
        ".DWKKWD..DWKKWD.",
        ".DWWWWDDDDWWWWD.",
        ".DGWWGGGGGGWWGD.",
    ]

    private static func mouth(_ mood: FrogMood) -> [String] {
        switch mood {
        case .calm: return ["DGGGKGGGGGGKGGGD", "DGGGGKKKKKKGGGGD"]
        case .happy: return ["DGGKGGGGGGGGKGGD", "DGGGKKRRRRKKGGGD"]
        case .excited: return ["DGGKKKKKKKKKKGGD", "DGGGKRRRRRRKGGGD"]
        case .sleepy: return ["DGGGGGGGGGGGGGGD", "DGGGGGGKKGGGGGGD"]
        case .worried: return ["DGGGGGGGGGGGGGGD", "DGGGGKKKKKKGGGGD"]
        case .dizzy: return ["DGGGGKGKGKGGGGGD", "DGGGGGKGKGKGGGGD"]
        case .busy: return ["DGGGGGGGGGGGGGGD", "DGGGGKKKKKKKGGGD"]
        }
    }

    private static func top(_ mood: FrogMood) -> [String] {
        switch mood {
        case .sleepy: return ["...........ZZZ..", "............Z..."].map { String($0.prefix(size)) }
        case .excited: return ["Y..............Y", ".Y............Y."]
        case .worried: return ["..............B.", ".............BB."]
        case .happy: return ["................", "....H......H...."]
        case .dizzy: return ["......Y..Y......", "................"]
        case .busy: return ["...............Y", "................"]
        case .calm: return ["................", "................"]
        }
    }

    private static func eyes(_ mood: FrogMood) -> [String] {
        switch mood {
        case .calm: return eyesOpen
        case .happy: return eyesHappy
        case .excited: return eyesStar
        case .sleepy: return eyesClosed
        case .worried: return eyesLookUp
        case .dizzy: return eyesSpiral
        case .busy: return eyesOpen.enumerated().map { $0.offset == 2 ? ".DWWKKDDDDWWKKD." : $0.element }
        }
    }

    /// The mood's frame, top row first.
    public static func frame(_ mood: FrogMood) -> [String] {
        var rows = top(mood) + eyes(mood) + body
        let m = mouth(mood)
        rows[8] = m[0]
        rows[9] = m[1]
        return rows
    }

    /// Pixel positions (column, row) per colour key: the widget fills one path per colour.
    public static func pixels(_ mood: FrogMood) -> [Character: [(x: Int, y: Int)]] {
        var out: [Character: [(x: Int, y: Int)]] = [:]
        for (y, row) in frame(mood).enumerated() {
            for (x, ch) in row.enumerated() where ch != "." {
                out[ch, default: []].append((x, y))
            }
        }
        return out
    }
}
