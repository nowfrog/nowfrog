import SwiftUI
import NowfrogCore

/// Today's "last memo" card (design §5): the newest recording and a Record button.
struct TodayVoiceMemoCard: View {
    let memo: VoiceMemo
    let count: Int
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        TodayCardFrame(card: .voiceMemos, summary: count == 1 ? "1 recording" : "\(count) recordings") {
            HStack(spacing: 12) {
                ItemLink(route: .voiceMemo(memo.id)) {
                    TodayRow(title: memo.title,
                             detail: TodayFormat.day(memo.recordedAt, now: Date()) + " · " + TodayFormat.time(memo.recordedAt),
                             trailing: VoiceMemoFormat.duration(memo.duration))
                }
                Button {
                    env.voiceMemos.requestRecording()
                } label: {
                    Image(systemName: "mic.circle.fill")
                        .font(.system(size: 30))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Record a voice memo")
            }
        }
    }
}
