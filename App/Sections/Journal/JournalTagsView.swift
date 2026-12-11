import SwiftUI
import NowfrogCore

/// Every tag in the Journal with how many entries carry it (hashtags written in the text count). Tapping one
/// shows its entries in the timeline. Only inside the unlocked Journal: tags never reach search, Today or Spotlight.
struct JournalTagsView: View {
    let select: (String) -> Void
    /// The Journal's page switcher, as the list's first row (see `SectionPagePicker`).
    var pagePicker: Binding<JournalMode>?
    @Environment(AppEnvironment.self) private var env
    @State private var query = ""

    var body: some View {
        let all = JournalQuery.tagCounts(env.journal.entries)
        let folded = query.trimmingCharacters(in: .whitespaces)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let shown = folded.isEmpty ? all : all.filter {
            $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(folded)
        }
        List {
            if let pagePicker {
                ListPagePickerSection(title: "View", selection: pagePicker)
            }
            if all.isEmpty {
                ContentUnavailableView {
                    Label("No Tags Yet", systemImage: "number")
                } description: {
                    Text("Write a #word in an entry, or add tags in its details.")
                }
                .listRowSeparator(.hidden)
            } else {
                JournalSearchField(text: $query, prompt: "Search tags")
                    .listRowSeparator(.hidden)
                ForEach(shown) { t in
                    Button { select(t.name) } label: {
                        HStack {
                            Label(t.name, systemImage: "number")
                            Spacer()
                            Text("\(t.count)").foregroundStyle(.secondary).monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(t.name), \(t.count) \(t.count == 1 ? "entry" : "entries")")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// A tag as a small capsule; tappable when `action` is given.
struct JournalTagChip: View {
    let tag: String
    var action: ((String) -> Void)?

    var body: some View {
        if let action {
            Button { action(tag) } label: { label }
                .buttonStyle(.borderless)
                .accessibilityLabel("Show entries tagged \(tag)")
        } else {
            label
        }
    }

    private var label: some View {
        Text("#" + tag)
            .font(.caption2.weight(.medium))
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
    }
}

/// Tag chips in a row: the first few, then "+N" (the reader lists them all).
struct JournalTagRow: View {
    let tags: [String]
    var action: ((String) -> Void)?
    var limit = 3

    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: 6) {
                ForEach(Array(tags.prefix(limit)), id: \.self) { JournalTagChip(tag: $0, action: action) }
                if tags.count > limit {
                    Text("+\(tags.count - limit)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Every tag of an entry, wrapping onto as many lines as needed.
struct JournalTagFlow: View {
    let tags: [String]
    var action: ((String) -> Void)?

    var body: some View {
        JournalFlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { JournalTagChip(tag: $0, action: action) }
        }
    }
}

/// Lays its children out left to right, wrapping to a new line when the width runs out.
struct JournalFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var line: CGFloat = 0
        var widest: CGFloat = 0
        for v in subviews {
            let size = v.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var line: CGFloat = 0
        for v in subviews {
            let size = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// An entry's text: paragraphs, bulleted, numbered and check lists, inline **bold** / *italic*, and hashtags
/// that open their tag. Nothing is drawn on a background: quotes and indented lines show as plain text.
struct JournalRichText: View {
    static let tagScheme = "nowfrog-journal-tag"

    let text: String
    var onTag: ((String) -> Void)?

    var body: some View {
        let blocks = JournalMarkdown.blocks(text)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                row(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == Self.tagScheme else { return .systemAction }
            let tag = String(url.absoluteString.dropFirst(Self.tagScheme.count + 1)).removingPercentEncoding ?? ""
            if !tag.isEmpty { onTag?(tag) }
            return .handled
        })
    }

    @ViewBuilder
    private func row(_ block: JournalBlock) -> some View {
        switch block {
        case .paragraph(let s):
            Text(Self.attributed(s, tagsAreLinks: onTag != nil))
        case .blank:
            Color.clear.frame(height: 4)
        case .bullet(let level, let s):
            item(level: level, marker: Text("•").foregroundStyle(.secondary), s)
        case .numbered(let level, let number, let s):
            item(level: level, marker: Text(number).monospacedDigit().foregroundStyle(.secondary), s)
        case .check(let level, let checked, let s):
            let mark = Text(Image(systemName: checked ? "checkmark.circle.fill" : "circle"))
                .foregroundStyle(checked ? Color.accentColor : Color.secondary)
            item(level: level, marker: mark, s, dimmed: checked)
        }
    }

    private func item(level: Int, marker: Text, _ s: String, dimmed: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker
            Text(Self.attributed(s, tagsAreLinks: onTag != nil))
                .foregroundStyle(dimmed ? Color.secondary : Color.primary)
        }
        .padding(.leading, CGFloat(level) * 20)
    }

    /// Inline Markdown for the plain runs; each hashtag a link to its tag (handled in the Journal, never opened).
    static func attributed(_ s: String, tagsAreLinks: Bool) -> AttributedString {
        var out = AttributedString()
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        for part in JournalHashtags.segments(s) {
            if let tag = part.tag {
                var a = AttributedString(part.text)
                a.foregroundColor = .accentColor
                if tagsAreLinks, let encoded = tag.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                   let url = URL(string: "\(tagScheme):\(encoded)") {
                    a.link = url
                }
                out += a
            } else {
                out += (try? AttributedString(markdown: part.text, options: options)) ?? AttributedString(part.text)
            }
        }
        return out
    }
}
