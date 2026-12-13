import SwiftUI
import NowfrogCore

/// "Send to nowfrog": every shared item with its destination chips (the guess preselected). Tapping the chosen chip
/// again skips the item.
struct ShareSheetView: View {
    @Bindable var model: ShareSheetModel

    private static let green = Color(red: 0.20, green: 0.78, blue: 0.35)

    var body: some View {
        NavigationStack {
            List {
                if let problem = model.problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                ForEach(model.groups) { group in
                    Section("All \(group.count) \(Self.plural(group.kind))") {
                        DestinationChips(options: group.options, selected: model.groupChoice(group.kind), tint: Self.green) { d in
                            model.pickAll(d, kind: group.kind)
                        }
                        if group.kind == .video, model.groupChoice(group.kind) == .smileAI {
                            SmileTargetChips(isVideo: true, selected: model.groupSmileFolder(group.kind), tint: Self.green) { f in
                                model.pickAllSmile(f, kind: group.kind)
                            }
                        }
                        if let d = model.groupChoice(group.kind), let spec = ShareTargets.spec(d, kind: group.kind) {
                            TargetButton(spec: spec, target: model.groupTarget(group.kind), all: true) { model.chooseAll(kind: group.kind) }
                        }
                    }
                }
                Section {
                    ForEach(model.rows) { row in
                        ShareRowView(row: row, tint: Self.green, smileFolder: model.smileFolder(row), spec: model.spec(row),
                                     pickSmile: { f in model.pickSmile(f, for: row.id) },
                                     chooseTarget: { model.choose(for: row.id) }) { d in model.pick(d, for: row.id) }
                    }
                } footer: {
                    Text("nowfrog adds them to its sections the next time it opens. Tap the chosen destination again to skip an item.")
                }
            }
            .sheet(item: $model.picking) { pick in
                if let spec = ShareTargets.spec(pick.destination, kind: pick.kind) {
                    ShareTargetPicker(destination: pick.destination, spec: spec, entries: model.entries(pick.destination),
                                      filename: pick.filename, current: pick.current,
                                      onPick: { model.setTarget($0, for: pick) },
                                      onCancel: { model.picking = nil })
                        .tint(Self.green)
                }
            }
            .navigationTitle("Send to nowfrog")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancel() }
                        .disabled(model.sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await model.send() }
                    } label: {
                        Text(verbatim: model.chosenCount > 1 ? "Send \(model.chosenCount)" : "Send")
                    }
                    .disabled(!model.canSend)
                }
            }
            .overlay {
                if model.sending {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(model.progress)
                            .font(.callout)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
        }
        .tint(Self.green)
    }

    static func plural(_ kind: ShareItemKind) -> String {
        switch kind {
        case .image: return "photos"
        case .video: return "videos"
        case .audio: return "recordings"
        case .pdf, .epub: return "books"
        case .csv, .ofx: return "statements"
        case .gameSave: return "saves"
        case .opml: return "feed lists"
        case .url: return "links"
        case .text: return "texts"
        case .other: return "files"
        }
    }
}

private struct ShareRowView: View {
    let row: ShareSheetModel.Row
    let tint: Color
    let smileFolder: SmileFolder
    let spec: ShareTargetSpec?
    let pickSmile: (SmileFolder) -> Void
    let chooseTarget: () -> Void
    let pick: (ShareDestination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: Self.symbol(row.kind))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                Text(row.name)
                    .lineLimit(2)
                    .font(.subheadline)
                Spacer(minLength: 0)
                if row.isLoading { ProgressView() }
            }
            if !row.isLoading {
                if !row.isSupported {
                    Text("nowfrog doesn't take this kind of item.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    if row.route.needsChoice {
                        Text("Check where it goes")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    DestinationChips(options: row.route.options, selected: row.choice, tint: tint, pick: pick)
                    if row.choice == .smileAI {
                        SmileTargetChips(isVideo: row.kind == .video, selected: smileFolder, tint: tint, pick: pickSmile)
                    }
                    if let spec {
                        TargetButton(spec: spec, target: row.target, all: false, action: chooseTarget)
                    }
                    if row.choice == nil {
                        Text("Skipped")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    static func symbol(_ kind: ShareItemKind) -> String {
        switch kind {
        case .image: return "photo"
        case .video: return "video"
        case .audio: return "waveform"
        case .pdf: return "doc.richtext"
        case .epub: return "book"
        case .csv, .ofx: return "tablecells"
        case .gameSave: return "gamecontroller"
        case .opml: return "dot.radiowaves.up.forward"
        case .url: return "link"
        case .text: return "text.alignleft"
        case .other: return "doc"
        }
    }
}

private struct DestinationChips: View {
    let options: [ShareDestination]
    let selected: ShareDestination?
    let tint: Color
    let pick: (ShareDestination) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { d in
                    let on = selected == d
                    Button {
                        pick(d)
                    } label: {
                        Label(d.title, systemImage: d.symbol)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(on ? tint : Color.secondary.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// SmileAI's page: AI Photos or Shorts. Shorts take videos only (shown, but off, for a photo).
private struct SmileTargetChips: View {
    let isVideo: Bool
    let selected: SmileFolder?
    let tint: Color
    let pick: (SmileFolder) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("To")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(SmileFolder.allCases, id: \.self) { f in
                let enabled = SmileUploadTarget.options(isVideo: isVideo).contains(f)
                let on = selected == f
                Button {
                    pick(f)
                } label: {
                    Text(SmileUploadTarget.title(f))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(on ? tint : Color.primary)
                        .overlay(Capsule().stroke(on ? tint : Color.secondary.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.35)
                .accessibilityLabel("SmileAI \(SmileUploadTarget.title(f))")
            }
        }
    }
}

/// "Choose a game" (orange while Send waits for it) or the pick: "Zelda · Save".
private struct TargetButton: View {
    let spec: ShareTargetSpec
    let target: ShareTarget?
    let all: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: target == nil ? "questionmark.circle" : "arrow.turn.down.right")
                if let target {
                    Text(target.label(spec)).lineLimit(1)
                } else if spec.required {
                    Text(all ? "Choose one \(spec.noun) for all" : "Choose a \(spec.noun)")
                } else {
                    Text(spec.whenNone ?? "Choose a \(spec.noun)").lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(target == nil && spec.required ? Color.orange : Color.primary)
        }
        .buttonStyle(.plain)
    }
}
