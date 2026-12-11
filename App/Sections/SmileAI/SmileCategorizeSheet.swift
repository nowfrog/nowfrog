import SwiftUI
import NowfrogCore

/// The web's categorise modal: AI Model / Origin (existing models + presets, or free text), one Tag (existing or
/// free text), and the prompt (new). With several items it walks through them ("Item i of n"); Skip moves on.
struct SmileCategorizeSheet: View {
    let keys: [String]
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var tag = ""
    @State private var model = ""
    @State private var prompt = ""
    @State private var saving = false

    private var current: SmileMedia? {
        guard keys.indices.contains(index) else { return nil }
        return env.smileai.item(keys[index])
    }

    var body: some View {
        NavigationStack {
            Form {
                if let m = current {
                    Section {
                        HStack(spacing: 12) {
                            SmileThumbView(media: m, px: 240)
                                .frame(width: 84, height: 84)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(m.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(m.kindLabel).font(.caption).foregroundStyle(.secondary)
                                if keys.count > 1 {
                                    Text("Item \(index + 1) of \(keys.count)").font(.caption.weight(.semibold)).foregroundStyle(SmilePalette.red)
                                }
                            }
                        }
                    }
                    Section("AI Model / Origin") {
                        SmileChipFlow(values: SmileQuery.modelChoices(env.smileai.media), selected: [model], tint: .gray) { v in
                            model = model == v ? "" : v
                        }
                        TextField("Or type a model", text: $model)
                            .textInputAutocapitalization(.never)
                    }
                    Section("Tag") {
                        if !env.smileai.tags.isEmpty {
                            SmileChipFlow(values: env.smileai.tags, selected: [tag], tint: SmilePalette.red) { v in
                                tag = tag == v ? "" : v
                            }
                        }
                        TextField("Or type a new tag", text: $tag)
                            .textInputAutocapitalization(.never)
                    }
                    Section {
                        TextField("Prompt or note", text: $prompt, axis: .vertical)
                            .lineLimit(2...8)
                    } header: {
                        Text("Prompt")
                    } footer: {
                        if !(env.smileai.media.isEmpty) && !promptsOnServer {
                            Text("Kept on this iPhone until the SmileAI server update is deployed.")
                        }
                    }
                } else {
                    ContentUnavailableView("All done", systemImage: "checkmark.circle")
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(keys.count > 1 ? "Tag Items" : "Tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if keys.count > 1 {
                        Button("Skip") { advance() }.disabled(current == nil)
                    }
                    Spacer()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(current == nil || saving)
                }
            }
            .task(id: index) { load() }
            .task { promptsOnServer = await env.smileai.store.promptsSupported }
        }
        .presentationDetents([.large])
    }

    @State private var promptsOnServer = true

    private func load() {
        guard let m = current else { return }
        tag = m.tag ?? ""
        model = m.model ?? ""
        prompt = m.prompt ?? ""
    }

    private func save() {
        guard let m = current else { return }
        saving = true
        Task {
            let ok = await env.smileai.categorize(m.key, tag: tag, model: model, prompt: prompt)
            saving = false
            if ok { advance() }
        }
    }

    private func advance() {
        if index + 1 < keys.count {
            index += 1
        } else {
            env.smileai.toast = keys.count > 1 ? "Tagging done" : "Saved"
            dismiss()
        }
    }
}
