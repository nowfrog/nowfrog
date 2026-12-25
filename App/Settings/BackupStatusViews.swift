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
                    SegmentedStorageBar(segments: usage.segments)
                        .frame(height: 14)
                    Text(usage.summaryLine).font(.subheadline).monospacedDigit()
                }
                .padding(.vertical, 4)
                ForEach(usage.rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle().fill(StorageColors.color(row.id)).frame(width: 10, height: 10)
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
            Text("Space on the R2 bucket of your nowfrog server against its limit (R2's free tier is 10 GB for the whole Cloudflare account). Full-size photos are not uploaded: Photos holds the thumbnails and the search index. Older copies are files deleted on the iPhone that the server keeps for a while. Figures refresh every 10 minutes.")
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

private struct SegmentedStorageBar: View {
    let segments: [StorageUsage.Segment]

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(segments, id: \.id) { s in
                    Rectangle()
                        .fill(StorageColors.color(s.id))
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
    static func color(_ id: String) -> Color {
        switch id {
        case "backup": return .blue
        case "photos": return .orange
        case "music": return .pink
        case "saved": return .green
        case "presence": return .purple
        case "social": return .teal
        default: return .gray
        }
    }
}
