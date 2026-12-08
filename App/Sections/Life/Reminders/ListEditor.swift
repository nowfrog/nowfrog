import SwiftUI
import NowfrogCore

enum ListEditorTarget: Identifiable {
    case new
    case edit(ReminderList)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let list): return list.id.uuidString
        }
    }
}

/// New list / list info: name, colour and symbol, with a large preview badge.
struct ListEditor: View {
    let target: ListEditorTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var colorHex: String
    @State private var symbol: String

    init(target: ListEditorTarget) {
        self.target = target
        switch target {
        case .new:
            _name = State(initialValue: "")
            _colorHex = State(initialValue: ReminderList.defaultColor)
            _symbol = State(initialValue: ReminderList.defaultSymbol)
        case .edit(let list):
            _name = State(initialValue: list.name)
            _colorHex = State(initialValue: list.colorHex)
            _symbol = State(initialValue: list.symbol)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 16) {
                        SymbolBadge(symbol: symbol, colorHex: colorHex, size: 84)
                            .shadow(color: Color(lifeHex: colorHex).opacity(0.4), radius: 10, y: 4)
                        TextField("List Name", text: $name)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .foregroundStyle(Color(lifeHex: colorHex))
                            .padding(.vertical, 10)
                            .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 12, style: .continuous))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                Section {
                    ColorSwatchPicker(selection: $colorHex)
                }
                Section {
                    SymbolPicker(symbols: LifePalette.listSymbols, selection: $symbol, tint: Color(lifeHex: colorHex))
                }
            }
            .navigationTitle(isNew ? "New List" : "List Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var isNew: Bool {
        if case .new = target { return true }
        return false
    }

    private func save() {
        switch target {
        case .new:
            env.reminders.createList(name: name, colorHex: colorHex, symbol: symbol)
        case .edit(let list):
            var updated = list
            updated.name = name
            updated.colorHex = colorHex
            updated.symbol = symbol
            env.reminders.updateList(updated)
        }
        dismiss()
    }
}
