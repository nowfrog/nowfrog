import SwiftUI
import NowfrogCore

struct TodayView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased())
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    attention

                    LifeClockCard()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Your day").font(.title3.bold())
                        Text("Up next, reading, listening, reminders and counters appear here as each section arrives.")
                            .foregroundStyle(.secondary)
                    }
                    .card()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Today")
            .profileToolbar()
            .refreshable { await env.syncAll() }
        }
    }

    /// Services that need the user (login expired, errors), as in the mockup's connection hint.
    @ViewBuilder private var attention: some View {
        let problems = ServiceCatalog.all.filter { (env.statuses[$0.id] ?? ConnectionStatus()).health == .bad }
        if !problems.isEmpty {
            Button {
                env.showSettings = true
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Label("\(problems.count) connection\(problems.count == 1 ? "" : "s") need attention", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.red)
                    ForEach(problems, id: \.id) { d in
                        HStack {
                            StatusDot(health: .bad)
                            Text(d.name).foregroundStyle(.primary)
                            Spacer()
                            Text((env.statuses[d.id] ?? ConnectionStatus()).summary(now: .now))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .card()
            }
            .buttonStyle(.plain)
        }
    }
}
