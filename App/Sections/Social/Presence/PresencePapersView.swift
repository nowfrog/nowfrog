import SwiftUI
import UIKit
import NowfrogCore

/// An academic profile's papers: count, citations, the list sortable by year or citations, each opening its DOI or
/// source page. Read from Documents/Presence/papers.json, so it works offline.
struct PresencePapersView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openURL) private var openURL
    let platform: PresencePlatform
    @State private var sort: PresencePaperSort = .year
    @State private var query = ""

    var body: some View {
        let model = env.presence
        let list = model.paperList(platform)
        List {
            PageSearchSection(grouped: true)
            summary(list)
            if let list, !list.papers.isEmpty {
                Section {
                    Picker("Sort by", selection: $sort) {
                        ForEach(PresencePaperSort.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                papersSection(list)
            } else {
                Section {
                    emptyText
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("\(platform.name) Papers")
        .navigationBarTitleDisplayMode(.inline)
        .contentSearchable(text: $query, prompt: "Title, author or venue")
        .refreshable {
            await Task { await model.sync(userInitiated: true) }.value
        }
    }

    // MARK: Summary

    /// Scholar fetched from this phone: a failure says why; a captcha offers the profile in Safari, where solving it
    /// once clears this network.
    @ViewBuilder private func scholarPhoneRow(_ state: ScholarPhoneState) -> some View {
        switch state {
        case .failed(let why):
            Label(why, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
        case .captcha:
            if let handle = env.presence.settings.handles[.scholar], let url = PresencePlatform.scholar.profileURL(handle: handle) {
                Button {
                    openURL(url)
                } label: {
                    Label("Open Scholar in Safari", systemImage: "safari")
                }
            }
        case .idle, .reading, .updated:
            EmptyView()
        }
    }

    @ViewBuilder private func summary(_ list: PresencePaperList?) -> some View {
        let model = env.presence
        let reading = PresenceTrends.latestGood(model.snapshots, platform)?.reading
        let countKey = platform == .scopus ? "documents" : "publications"
        Section {
            HStack(spacing: 0) {
                stat(list?.countText ?? reading?.metrics[countKey].map(PresenceFormat.count) ?? "–", "Papers")
                stat(reading?.metrics["citations"].map(PresenceFormat.count) ?? "–", "Citations")
                stat(reading?.metrics["hIndex"].map(PresenceFormat.count) ?? "–", "h-index")
            }
            .padding(.vertical, 4)
            if let quiet = model.quietLine(platform) {
                Label(quiet, systemImage: model.quietSymbol(platform))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if case .unavailable(_, let reason) = model.state(platform) {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if platform == .scopus, case .failed(let why) = model.scopusPhone {
                Label(why, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if platform == .scholar {
                scholarPhoneRow(model.scholarPhone)
            }
            NavigationLink(value: PresenceRoute.platform(platform)) {
                Label("Trends & History", systemImage: "chart.xyaxis.line")
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title2.weight(.bold))
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: List

    private func papersSection(_ list: PresencePaperList) -> some View {
        let shown = PresencePapers.sorted(PresencePapers.filtered(list.papers, query: query), by: sort)
        let rows = Array(shown.enumerated())
        return Section {
            ForEach(rows, id: \.offset) { row in
                PaperRow(paper: row.element) { url in openURL(url) }
            }
        } header: {
            Text(query.isEmpty ? list.summary : "\(shown.count) of \(list.papers.count)")
        } footer: {
            footer(list)
        }
    }

    private func footer(_ list: PresencePaperList) -> some View {
        var parts: [String] = []
        if !list.complete {
            parts.append(platform == .scholar
                ? "Google Scholar lists the first \(list.papers.count) here; the profile page has the rest."
                : "The first \(list.papers.count) of \(PresenceFormat.count(Double(list.total))) are listed here.")
        }
        let when = list.takenAt.formatted(date: .abbreviated, time: .shortened)
        switch platform {
        case .scopus: parts.append("Read from Scopus on \(when).")
        default: parts.append("Read from the \(platform.name) profile on \(when).")
        }
        return Text(parts.joined(separator: " "))
    }

    private var emptyText: Text {
        let model = env.presence
        if model.settings.handles[platform] == nil {
            return Text("Add your \(platform.name) profile in Presence › Profiles to see your papers here.")
        }
        if platform == .scopus && !model.hasScopusKey {
            return Text("No papers yet. Add your Scopus API key in Presence › Profiles: the phone reads Scopus itself when it is on the UniMe network (or its VPN).")
        }
        if platform == .scopus {
            return Text("No papers yet. They are read when the phone is on the UniMe network (or its VPN): open Presence or pull to refresh there.")
        }
        return Text("No papers yet. They arrive with the next snapshot (every day at \(model.nextRunText), or Take Snapshot Now).")
    }
}

/// One paper: title, authors, venue · year, citations. Tapping opens the DOI or the source page; a long press offers
/// the copies and a DOI search for every paper, with or without a link.
private struct PaperRow: View {
    let paper: PresencePaper
    let open: (URL) -> Void

    var body: some View {
        Button {
            if let link = paper.link { open(link) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(paper.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    if let authors = paper.authors {
                        Text(authors)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if !venueLine.isEmpty {
                        Text(venueLine)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .italic()
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                citationBadge
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // not .disabled: a disabled row has no context menu, and papers without a link need it most
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
    }

    private var venueLine: String {
        [paper.venue, paper.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var citationBadge: some View {
        if let c = paper.citations {
            VStack(spacing: 0) {
                Text(PresenceFormat.count(Double(c)))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                Text(c == 1 ? "citation" : "citations")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 56)
        }
    }

    @ViewBuilder private var menu: some View {
        if let link = paper.link {
            Button {
                open(link)
            } label: {
                Label("Open", systemImage: "safari")
            }
            ShareLink(item: link) {
                Label("Share Link", systemImage: "square.and.arrow.up")
            }
        }
        if let doi = paper.doi {
            Button {
                UIPasteboard.general.string = doi
            } label: {
                Label("Copy DOI", systemImage: "doc.on.doc")
            }
        }
        Button {
            UIPasteboard.general.string = paper.title
        } label: {
            Label("Copy Title", systemImage: "textformat")
        }
        Button {
            UIPasteboard.general.string = paper.citationText
        } label: {
            Label("Copy Citation", systemImage: "text.quote")
        }
        if let search = paper.doiSearchURL {
            Button {
                open(search)
            } label: {
                Label(paper.doi == nil ? "Find DOI" : "Search Crossref", systemImage: "magnifyingglass")
            }
        }
    }
}
