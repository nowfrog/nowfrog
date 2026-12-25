import SwiftUI
import NowfrogCore

/// Settings › nowfrog: where the running backup is, with Cancel; or why the last one did not end.
struct BackupProgressSection: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let p = env.backupProgress {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(p.phaseName).font(.headline)
                        Spacer()
                        if p.phase == .uploading {
                            Text("\(Int((p.fraction * 100).rounded(.down)))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    if p.phase == .uploading {
                        ProgressView(value: p.fraction)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if p.phase != .preparing {
                        LabeledContent("Sent", value: p.bytesLine)
                        LabeledContent("Files", value: p.filesLine)
                    }
                    if let section = p.section {
                        LabeledContent("Now", value: section)
                    }
                    if let speed = p.speedLine {
                        Text(speed).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .animation(.default, value: p.fraction)
                Button("Cancel", role: .destructive) { env.cancelBackup() }
            } header: {
                Text("Backup")
            } footer: {
                Text("Leaving nowfrog pauses the backup; it goes on when you come back.")
            }
        } else if let note = env.backupNote {
            Section("Backup") {
                Text(note).foregroundStyle(.secondary)
            }
        }
    }
}

/// The backup's one-line progress (or its last note), where its status shows in Settings.
struct BackupProgressLine: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let p = env.backupProgress {
            VStack(alignment: .leading, spacing: 4) {
                Text(p.compactLine).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                if p.phase == .uploading { ProgressView(value: p.fraction) }
            }
        } else if let note = env.backupNote {
            Text(note).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// Settings › nowfrog: the R2 bucket's space, used against the limit, and what takes it.
struct StorageUsageSection: View {
    @Environment(AppEnvironment.self) private var env
    @State private var usage: StorageUsage?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        Section {
            if let usage {
                VStack(alignment: .leading, spacing: 8) {
                    SegmentedStorageBar(segments: usage.segments, others: usage.otherBuckets.map(\.name))
                        .frame(height: 14)
                    Text(usage.summaryLine).font(.subheadline).monospacedDigit()
                    if let note = usage.accountNote {
                        Text(note).font(.caption).foregroundStyle(.orange)
                    } else if let at = usage.accountMeasuredAt {
                        Text("Other buckets as of \(at.formatted(date: .omitted, time: .shortened)) (Cloudflare's figures can be an hour late)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                ForEach(usage.rows + usage.bucketRows) { row in
                    StorageRow(row: row, color: StorageColors.color(row.id, others: usage.otherBuckets.map(\.name)))
                }
                if usage.accountKnown {
                    StorageRow(row: .init(id: "free", name: "Free", size: StorageUsage.format(usage.freeBytes),
                                          detail: "Of the free tier, for the whole Cloudflare account"),
                               color: Color.secondary.opacity(0.18))
                }
                Text("Old backup copies are deleted after 14 days.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Reading the bucket…").foregroundStyle(.secondary)
                    Spacer()
                    ProgressView()
                }
            }
        } header: {
            HStack {
                Text("Cloudflare storage")
                Spacer()
                if loading && usage != nil { ProgressView().controlSize(.mini) }
            }
        } footer: {
            Text("R2's free tier is 10 GB for the whole Cloudflare account: the bar shows nowfrog's parts, then your other apps' buckets, then what is free. nowfrog's figures are read from its bucket (every 10 minutes); the other buckets come from Cloudflare's analytics. Full-size photos are not uploaded: Photos holds the thumbnails and the search index. Older copies are files deleted on the iPhone that the server keeps for 14 days.")
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            usage = try await env.storageUsage()
            error = nil
        } catch is CancellationError {
            // the screen went away
        } catch {
            if usage == nil { self.error = AppEnvironment.describe(error) }
        }
    }
}

private struct StorageRow: View {
    let row: StorageUsage.Row
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                if let detail = row.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(row.size).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

private struct SegmentedStorageBar: View {
    let segments: [StorageUsage.Segment]
    var others: [String] = []

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(segments, id: \.id) { s in
                    Rectangle()
                        .fill(StorageColors.color(s.id, others: others))
                        .frame(width: max(s.fraction > 0 ? 2 : 0, geo.size.width * s.fraction))
                }
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, alignment: .leading)
            .background(Color.secondary.opacity(0.18))
            .clipShape(Capsule())
        }
        .accessibilityElement()
        .accessibilityLabel(segments.map { "\($0.name) \(Int(($0.fraction * 100).rounded()))%" }.joined(separator: ", "))
    }
}

enum StorageColors {
    /// `others`: the account's other buckets, in the bar's order (each gets the next colour).
    static func color(_ id: String, others: [String] = []) -> Color {
        switch id {
        case "backup": return .blue
        case "photos": return .orange
        case "music": return .pink
        case "saved": return .green
        case "presence": return .purple
        case "social": return .teal
        case "other": return .gray
        default:
            // the account's other buckets, one colour each
            let palette: [Color] = [.indigo, .mint, .brown, .cyan, .yellow, .red]
            let name = id.hasPrefix("bucket:") ? String(id.dropFirst(7)) : id
            let index = others.firstIndex(of: name) ?? id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            return palette[index % palette.count]
        }
    }
}
