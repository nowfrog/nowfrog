import Foundation
import Observation
import UniformTypeIdentifiers
import NowfrogCore

/// The share sheet's items: each with the destinations it accepts and the one chosen (where that kind of file went
/// last time, else the router's guess; see `ShareMemory`).
/// Links and texts are read at once (the router needs them); files are copied only on Send, straight into the
/// shared container, so a batch of big videos never sits in memory.
@MainActor @Observable
final class ShareSheetModel {
    enum Payload {
        case pending
        case provider(NSItemProvider, type: String, filename: String?)
        case fileURL(URL)
        case link(URL, title: String?)
        case text(String)
        case unreadable
    }

    struct Row: Identifiable {
        let id: Int
        var kind: ShareItemKind
        var name: String
        var route: ShareRoute
        /// nil = skipped.
        var choice: ShareDestination?
        var payload: Payload
        /// SmileAI: AI Photos or Shorts, when picked here (videos only); nil = the remembered default.
        var smileChoice: SmileFolder? = nil
        /// Games, Notes, Wardrobe, Shop, Books, Movies, TV: the item the file goes into (see `ShareTargets`).
        var target: ShareTarget? = nil

        var isLoading: Bool { if case .pending = payload { return true } else { return false } }
        var isSupported: Bool { !route.options.isEmpty }
    }

    struct Group: Identifiable {
        let kind: ShareItemKind
        let count: Int
        let options: [ShareDestination]
        var id: String { kind.rawValue }
    }

    var rows: [Row] = []
    var problem: String?
    var sending = false
    var progress = ""
    @ObservationIgnored var finish: ((Bool) -> Void)?
    /// Where the last video sent to SmileAI went: the default for videos.
    let rememberedSmile = SmileUploadTarget.remembered(in: ShareContainer.defaults())
    /// Where each kind of file went last time: the default when the item takes it.
    let rememberedDestinations = ShareMemory.load(from: ShareContainer.defaults())
    /// The library items a file can go into (written by the app when it leaves the foreground).
    let catalog = ShareContainer.groupURL().flatMap { ShareCatalog.load(from: $0) } ?? ShareCatalog()
    /// The picker on screen: a row, or every item of a kind ("All 3 files").
    var picking: TargetPick?

    struct TargetPick: Identifiable {
        let rowId: Int?
        let kind: ShareItemKind
        let destination: ShareDestination
        let filename: String
        let current: ShareTarget?
        var id: String { "\(rowId.map(String.init) ?? kind.rawValue)-\(destination.rawValue)" }
    }

    var canSend: Bool {
        problem == nil && !sending && rows.contains { $0.choice != nil } && !rows.contains(where: \.isLoading)
            && rows.allSatisfy(isReady)
    }

    /// A destination that needs an item (a game for a save) has one.
    func isReady(_ row: Row) -> Bool {
        guard let d = row.choice else { return true }
        return ShareTargets.isReady(d, kind: row.kind, target: row.target)
    }

    func spec(_ row: Row) -> ShareTargetSpec? { row.choice.flatMap { ShareTargets.spec($0, kind: row.kind) } }

    var chosenCount: Int { rows.filter { $0.choice != nil }.count }

    /// Kinds with several items and a real choice ("All 9 photos").
    var groups: [Group] {
        var out: [Group] = []
        for kind in ShareItemKind.allCases {
            let same = rows.filter { $0.kind == kind && $0.isSupported }
            guard same.count >= 2, kind != .url, kind != .text, let first = same.first, first.route.options.count > 1 else { continue }
            out.append(Group(kind: kind, count: same.count, options: first.route.options))
        }
        return out
    }

    // MARK: Loading

    func load(_ items: [NSExtensionItem]) {
        if ShareContainer.sharedInbox() == nil {
            problem = "nowfrog can't reach its shared folder. Reinstall nowfrog with SideStore and keep its app extension."
        }
        var next = 0
        for item in items {
            let pageTitle = Self.clean(item.attributedContentText?.string) ?? Self.clean(item.attributedTitle?.string)
            for p in item.attachments ?? [] {
                let id = next
                next += 1
                let ids = p.registeredTypeIdentifiers
                let suggested = p.suggestedName
                let kind = ShareItemKind.classify(typeIdentifiers: ids + ShareTypes.roots(ids), filename: suggested)
                switch kind {
                case .url:
                    rows.append(Row(id: id, kind: .url, name: "Loading…", route: ShareRouter.route(.text("")), choice: nil, payload: .pending))
                    ShareLoad.url(p) { [weak self] url in self?.loaded(id, url: url, title: pageTitle) }
                case .text:
                    rows.append(Row(id: id, kind: .text, name: "Loading…", route: ShareRouter.route(.text("")), choice: nil, payload: .pending))
                    ShareLoad.text(p) { [weak self] text in self?.loaded(id, text: text, pageTitle: pageTitle) }
                default:
                    let type = ShareTypes.loadType(ids, kind: kind)
                    let filename = ShareTypes.filename(suggested: suggested, type: type)
                    let route = ShareRouter.route(.file(kind: kind, filename: filename ?? ""))
                    let payload: Payload = type.map { .provider(p, type: $0, filename: filename) } ?? .unreadable
                    rows.append(Row(id: id, kind: kind, name: filename ?? Self.placeholder(kind, id + 1), route: route,
                                    choice: type == nil ? nil : initialChoice(route, kind), payload: payload))
                }
            }
        }
    }

    private func loaded(_ id: Int, url: URL?, title: String?) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        guard let url else {
            rows[i].payload = .unreadable
            rows[i].name = "Unreadable link"
            return
        }
        if url.isFileURL {
            // Files hands some documents over as a file address
            let kind = ShareItemKind.classify(typeIdentifiers: [], filename: url.lastPathComponent)
            let route = ShareRouter.route(.file(kind: kind, filename: url.lastPathComponent))
            rows[i] = Row(id: id, kind: kind, name: url.lastPathComponent, route: route, choice: initialChoice(route, kind),
                          payload: .fileURL(url))
            return
        }
        // the page title is only worth keeping when it isn't the address itself
        let name = title.flatMap { $0 == url.absoluteString ? nil : $0 }
        let route = ShareRouter.route(.link(url, title: name))
        rows[i] = Row(id: id, kind: .url, name: name ?? Self.display(url), route: route, choice: route.guess, payload: .link(url, title: name))
        dropDuplicateTexts()
    }

    private func loaded(_ id: Int, text: String?, pageTitle: String?) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        guard let text = Self.clean(text) else {
            rows.remove(at: i)
            return
        }
        let item = ShareItem.text(text).normalized
        if case .link(let url, _) = item {
            let route = ShareRouter.route(item)
            rows[i] = Row(id: id, kind: .url, name: pageTitle ?? Self.display(url), route: route, choice: route.guess,
                          payload: .link(url, title: pageTitle))
        } else {
            let route = ShareRouter.route(item)
            let first = text.split(separator: "\n").first.map(String.init) ?? text
            rows[i] = Row(id: id, kind: .text, name: String(first.prefix(80)), route: route, choice: route.guess, payload: .text(text))
        }
        dropDuplicateTexts()
    }

    /// Safari and others send the page's address or title as text next to the link: one item, not two.
    private func dropDuplicateTexts() {
        var links: Set<String> = []
        var titles: Set<String> = []
        for r in rows {
            if case .link(let url, let title) = r.payload {
                links.insert(url.absoluteString)
                if let title { titles.insert(title) }
            }
        }
        var seen: Set<String> = []
        rows.removeAll { r in
            switch r.payload {
            case .text(let t):
                let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
                return links.contains(s) || titles.contains(s)
            case .link(let url, _):
                // the same address twice (as a link and as text)
                return !seen.insert(url.absoluteString).inserted
            default:
                return false
            }
        }
    }

    // MARK: Choosing

    private func initialChoice(_ route: ShareRoute, _ kind: ShareItemKind) -> ShareDestination? {
        ShareMemory.preferred(route, kind: kind, remembered: rememberedDestinations)
    }

    func pick(_ d: ShareDestination, for id: Int) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].choice = rows[i].choice == d ? nil : d
        keepTarget(i)
        // a destination that needs an item opens the picker at once
        if let c = rows[i].choice, ShareTargets.spec(c, kind: rows[i].kind)?.required == true, rows[i].target == nil {
            choose(for: id)
        }
    }

    func pickAll(_ d: ShareDestination, kind: ShareItemKind) {
        for i in rows.indices where rows[i].kind == kind && rows[i].route.options.contains(d) {
            rows[i].choice = d
            keepTarget(i)
        }
    }

    /// A pick stays only while the destination can take it.
    private func keepTarget(_ i: Int) {
        guard let c = rows[i].choice else { rows[i].target = nil; return }
        rows[i].target = ShareTargets.validated(rows[i].target, for: c, kind: rows[i].kind)
    }

    func choose(for id: Int) {
        guard let row = rows.first(where: { $0.id == id }), let d = row.choice else { return }
        picking = TargetPick(rowId: id, kind: row.kind, destination: d, filename: row.name, current: row.target)
    }

    func chooseAll(kind: ShareItemKind) {
        guard let d = groupChoice(kind), let first = rows.first(where: { $0.kind == kind && $0.choice == d }) else { return }
        picking = TargetPick(rowId: nil, kind: kind, destination: d, filename: first.name, current: groupTarget(kind))
    }

    func setTarget(_ target: ShareTarget?, for pick: TargetPick) {
        for i in rows.indices where rows[i].choice == pick.destination && (pick.rowId.map { $0 == rows[i].id } ?? (rows[i].kind == pick.kind)) {
            rows[i].target = target
        }
        picking = nil
    }

    func groupTarget(_ kind: ShareItemKind) -> ShareTarget? {
        let targets = rows.filter { $0.kind == kind && $0.choice != nil }.map(\.target)
        guard let first = targets.first, targets.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    func entries(_ d: ShareDestination) -> [ShareCatalog.Entry] { catalog.entries(d) }

    /// SmileAI's page for the row: photos always AI Photos, videos the pick or the last choice.
    func smileFolder(_ row: Row) -> SmileFolder {
        SmileUploadTarget.resolve(row.smileChoice, isVideo: row.kind == .video, remembered: rememberedSmile)
    }

    func pickSmile(_ folder: SmileFolder, for id: Int) {
        guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].kind == .video else { return }
        rows[i].smileChoice = folder
    }

    func pickAllSmile(_ folder: SmileFolder, kind: ShareItemKind) {
        guard kind == .video else { return }
        for i in rows.indices where rows[i].kind == kind { rows[i].smileChoice = folder }
    }

    func groupSmileFolder(_ kind: ShareItemKind) -> SmileFolder? {
        let folders = Set(rows.filter { $0.kind == kind && $0.choice == .smileAI }.map(smileFolder))
        return folders.count == 1 ? folders.first : nil
    }

    func groupChoice(_ kind: ShareItemKind) -> ShareDestination? {
        let choices = Set(rows.filter { $0.kind == kind && $0.isSupported }.map(\.choice))
        return choices.count == 1 ? choices.first ?? nil : nil
    }

    // MARK: Sending

    func cancel() {
        if let staging = ShareContainer.staging() { try? FileManager.default.removeItem(at: staging) }
        finish?(false)
    }

    func send() async {
        guard let inbox = ShareContainer.sharedInbox(), let staging = ShareContainer.staging() else { return }
        sending = true
        let chosen = rows.filter { $0.choice != nil }
        var failed = 0
        var smilePicks: [(isVideo: Bool, folder: SmileFolder)] = []
        var picks: [ShareMemory.Pick] = []
        for (n, row) in chosen.enumerated() {
            guard let destination = row.choice else { continue }
            picks.append(ShareMemory.Pick(kind: row.kind, route: row.route, choice: destination))
            let smile: SmileFolder? = destination == .smileAI ? smileFolder(row) : nil
            let target = ShareTargets.validated(row.target, for: destination, kind: row.kind)
            if let smile { smilePicks.append((row.kind == .video, smile)) }
            progress = "Saving \(n + 1) of \(chosen.count)…"
            do {
                switch row.payload {
                case .link(let url, let title):
                    try inbox.addLink(url, title: title, destination: destination, origin: .shareSheet)
                case .text(let text):
                    try inbox.addText(text, destination: destination, origin: .shareSheet)
                case .fileURL(let url):
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    try inbox.addFile(at: url, move: false, filename: url.lastPathComponent, kind: row.kind,
                                      destination: destination, origin: .shareSheet, smileFolder: smile, target: target)
                case .provider(let p, let type, let filename):
                    let copy: URL? = await withCheckedContinuation { c in
                        ShareLoad.file(p, type: type, into: staging) { c.resume(returning: $0) }
                    }
                    guard let copy else { failed += 1; continue }
                    let name = filename.map { ShareTypes.keepExtension($0, of: copy) } ?? copy.lastPathComponent
                    try inbox.addFile(at: copy, move: true, filename: name, kind: row.kind, destination: destination, origin: .shareSheet,
                                      smileFolder: smile, target: target)
                case .pending, .unreadable:
                    failed += 1
                }
            } catch {
                failed += 1
            }
        }
        try? FileManager.default.removeItem(at: staging)
        if let last = SmileUploadTarget.lastVideoChoice(smilePicks) {
            SmileUploadTarget.remember(last, isVideo: true, in: ShareContainer.defaults())
        }
        ShareMemory.remember(picks, in: ShareContainer.defaults())
        if failed > 0 {
            progress = "\(failed) item\(failed == 1 ? "" : "s") couldn't be read."
            try? await Task.sleep(for: .seconds(1.5))
        } else {
            progress = "Sent. nowfrog adds them the next time it opens."
            try? await Task.sleep(for: .seconds(0.8))
        }
        finish?(true)
    }

    // MARK: Helpers

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    static func display(_ url: URL) -> String {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        let path = url.path == "/" ? "" : url.path
        return String((host + path).prefix(80))
    }

    static func placeholder(_ kind: ShareItemKind, _ n: Int) -> String {
        switch kind {
        case .image: return "Photo \(n)"
        case .video: return "Video \(n)"
        case .audio: return "Audio \(n)"
        default: return "File \(n)"
        }
    }
}

/// Type identifiers of the shared items.
enum ShareTypes {
    /// The general identifiers the router knows, for whatever specific types an item declares.
    static func roots(_ ids: [String]) -> [String] {
        var out: [String] = []
        for id in ids {
            guard let t = UTType(id) else { continue }
            if t.conforms(to: .image) { out.append("public.image") }
            if t.conforms(to: .movie) { out.append("public.movie") }
            if t.conforms(to: .audio) { out.append("public.audio") }
            if t.conforms(to: .pdf) { out.append("com.adobe.pdf") }
            if t.conforms(to: .epub) { out.append("org.idpf.epub-container") }
            if t.conforms(to: .commaSeparatedText) { out.append("public.comma-separated-values-text") }
            if t.conforms(to: .fileURL) {
                out.append("public.file-url")
            } else if t.conforms(to: .url) {
                out.append("public.url")
            }
            if t.conforms(to: .plainText) { out.append("public.plain-text") }
        }
        return out
    }

    /// The declared type to ask the file in: one matching the kind, else any data type.
    static func loadType(_ ids: [String], kind: ShareItemKind) -> String? {
        var root: UTType?
        switch kind {
        case .image: root = UTType.image
        case .video: root = UTType.movie
        case .audio: root = UTType.audio
        case .pdf: root = UTType.pdf
        case .epub: root = UTType.epub
        case .csv: root = UTType.commaSeparatedText
        default: root = nil
        }
        if let root, let id = ids.first(where: { UTType($0)?.conforms(to: root) == true }) { return id }
        return ids.first { id in
            guard let t = UTType(id) else { return false }
            return t.conforms(to: .data) && !t.conforms(to: .url)
        }
    }

    /// The suggested name with an extension (Photos suggests "IMG_1234" alone).
    static func filename(suggested: String?, type: String?) -> String? {
        guard let s = suggested?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if !(s as NSString).pathExtension.isEmpty { return s }
        guard let ext = type.flatMap({ UTType($0)?.preferredFilenameExtension }) else { return s }
        return s + "." + ext
    }

    /// The copy's real extension wins (Photos may hand a JPEG for a HEIC).
    static func keepExtension(_ name: String, of copy: URL) -> String {
        let real = copy.pathExtension
        guard !real.isEmpty, real.lowercased() != (name as NSString).pathExtension.lowercased() else { return name }
        return (name as NSString).deletingPathExtension + "." + real
    }
}

/// NSItemProvider calls back on its own queues: the closures are formed here, outside the main actor.
enum ShareLoad {
    nonisolated static func url(_ p: NSItemProvider, _ done: @escaping @MainActor @Sendable (URL?) -> Void) {
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            Task { @MainActor in done(url) }
        }
    }

    nonisolated static func text(_ p: NSItemProvider, _ done: @escaping @MainActor @Sendable (String?) -> Void) {
        _ = p.loadObject(ofClass: String.self) { text, _ in
            Task { @MainActor in done(text) }
        }
    }

    /// Copies the provider's file into `dir` (the provider deletes its own copy when the handler returns).
    nonisolated static func file(_ p: NSItemProvider, type: String, into dir: URL, _ done: @escaping @MainActor @Sendable (URL?) -> Void) {
        _ = p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
            var result: URL?
            if let url {
                let folder = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let target = folder.appendingPathComponent(url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: target)
                    result = target
                } catch {
                    result = nil
                }
            }
            let copied = result
            Task { @MainActor in done(copied) }
        }
    }
}
