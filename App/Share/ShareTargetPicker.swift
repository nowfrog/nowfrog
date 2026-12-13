import SwiftUI
import NowfrogCore

/// "Which game?": the library items a shared file can go into, searchable, with "New game…" where the destination
/// allows one, and what the file becomes when there is a choice (a photo: Screenshot or Cover). Picking a game that
/// already has a save asks before replacing it, like the game page. Compiled into the app and the share extension.
struct ShareTargetPicker: View {
    let destination: ShareDestination
    let spec: ShareTargetSpec
    let entries: [ShareCatalog.Entry]
    /// The file's name ("Pokemon Emerald.sav"): the title the header shows and the new item's suggested name.
    let filename: String
    let current: ShareTarget?
    let onPick: (ShareTarget?) -> Void
    let onCancel: () -> Void

    @State private var query = ""
    @State private var role: ShareTargetRole
    @State private var newName: String
    @State private var replacing: ShareCatalog.Entry?

    init(destination: ShareDestination, spec: ShareTargetSpec, entries: [ShareCatalog.Entry], filename: String,
         current: ShareTarget?, onPick: @escaping (ShareTarget?) -> Void, onCancel: @escaping () -> Void) {
        self.destination = destination
        self.spec = spec
        self.entries = entries
        self.filename = filename
        self.current = current
        self.onPick = onPick
        self.onCancel = onCancel
        let start = current.flatMap { spec.roles.contains($0.role) ? $0.role : nil } ?? spec.roles.first ?? .attachment
        _role = State(initialValue: start)
        let stem = (filename as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
        _newName = State(initialValue: current?.isNew == true ? current!.title : stem.trimmingCharacters(in: .whitespaces))
    }

    private var hits: [ShareCatalog.Entry] { ShareCatalog.search(entries, query) }

    var body: some View {
        NavigationStack {
            List {
                if spec.roles.count > 1 {
                    Section {
                        Picker("Use it as", selection: $role) {
                            ForEach(spec.roles, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text(role == .cover ? "Replaces the \(spec.noun)'s cover." : "Added to the \(spec.noun)'s screenshots.")
                    }
                }
                if !spec.required, let whenNone = spec.whenNone {
                    Section {
                        Button {
                            onPick(nil)
                        } label: {
                            Label(whenNone, systemImage: current == nil ? "checkmark.circle.fill" : "plus.circle")
                        }
                    }
                }
                if spec.allowsNew {
                    Section(spec.newTitle) {
                        TextField("Name", text: $newName)
                            .submitLabel(.done)
                            .onSubmit(addNew)
                        Button("Add “\(newName.trimmingCharacters(in: .whitespaces))”", action: addNew)
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section {
                    if entries.isEmpty {
                        Text("No \(spec.noun)s yet. The list updates each time you leave nowfrog.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if hits.isEmpty {
                        Text("No \(spec.noun) matches “\(query)”.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(hits) { e in
                        Button {
                            pick(e)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.title).foregroundStyle(Color.primary)
                                    if let detail = e.detail {
                                        Text(detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                if role == .save && e.hasFile {
                                    Text("Has a save").font(.caption2).foregroundStyle(.orange)
                                }
                                if current?.id == e.id {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                } header: {
                    Text(destination.title)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(spec.noun)s")
            .navigationTitle("Choose a \(spec.noun)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            .confirmationDialog(replacing.map { "Replace the save of \($0.title)?" } ?? "",
                                isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }),
                                titleVisibility: .visible, presenting: replacing) { e in
                Button("Replace Save", role: .destructive) {
                    onPick(.existing(e, role: role, replaceConfirmed: true))
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("\(filename) becomes its save file; the current one is replaced.")
            }
        }
    }

    private func pick(_ e: ShareCatalog.Entry) {
        let t = ShareTarget.existing(e, role: role)
        if ShareTargets.needsReplaceConfirmation(t, entry: e) {
            replacing = e
        } else {
            onPick(t)
        }
    }

    private func addNew() {
        guard let t = ShareTarget.new(newName, role: role) else { return }
        onPick(t)
    }
}

extension ShareTarget {
    /// "Zelda · Save", "New game “Metroid”".
    func label(_ spec: ShareTargetSpec) -> String {
        let name = isNew ? "New \(spec.noun) “\(title)”" : title
        return spec.roles.count > 1 || role == .save ? "\(name) · \(role.title)" : name
    }
}
