import UIKit
import Network
import NowfrogCore

/// Thumbnails from the archive's packs (`/photos/packs/<name>`, immutable). A screenful is fetched with a few Range
/// requests (requests gathered for 30 ms, neighbouring ranges merged); whole packs are then downloaded in the
/// background on an unmetered network and read from disk from then on. Decoded images stay in memory (NSCache).
actor PhotoThumbnails {
    let packsDirectory: URL
    nonisolated(unsafe) private let memory = NSCache<NSString, UIImage>()
    private var api: APIClient?
    private var waiting: [String: [CheckedContinuation<UIImage?, Never>]] = [:]
    private var queued: [String: [PhotoEntry]] = [:]
    private var flushScheduled = false
    private var prefetching = false
    private let path = NWPathMonitor()

    init(packsDirectory: URL) {
        self.packsDirectory = packsDirectory
        memory.countLimit = 1500
        path.start(queue: DispatchQueue(label: "nowfrog.photos.path"))
    }

    func setAPI(_ api: APIClient) { self.api = api }

    /// Already decoded (no await): lets a cell show its image on the first frame.
    nonisolated func cached(_ id: String) -> UIImage? { memory.object(forKey: id as NSString) }

    private func packURL(_ name: String) -> URL { packsDirectory.appendingPathComponent(name) }

    func image(for p: PhotoEntry) async -> UIImage? {
        if let img = cached(p.id) { return img }
        guard let pack = p.pack, p.len > 0 else { return nil }
        if let data = readFromPack(pack, off: p.off, len: p.len) { return decode(data, id: p.id) }
        return await withCheckedContinuation { c in
            waiting[p.id, default: []].append(c)
            if waiting[p.id]!.count == 1 { queued[pack, default: []].append(p) }
            scheduleFlush()
        }
    }

    /// The JPEG bytes (share, send when there is no original).
    func data(for p: PhotoEntry) async -> Data? {
        guard let pack = p.pack, p.len > 0 else { return nil }
        if let d = readFromPack(pack, off: p.off, len: p.len) { return d }
        guard let api else { return nil }
        let r = try? await api.raw("GET", "photos/packs/\(pack)", body: nil,
                                   headers: ["Range": "bytes=\(p.off)-\(p.off + p.len - 1)", "Accept": "*/*"])
        return r.flatMap { $0.body.count == p.len ? $0.body : nil }
    }

    private func readFromPack(_ pack: String, off: Int, len: Int) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: packURL(pack)) else { return nil }
        defer { try? h.close() }
        guard (try? h.seek(toOffset: UInt64(off))) != nil, let d = try? h.read(upToCount: len), d.count == len else { return nil }
        return d
    }

    private func decode(_ data: Data, id: String) -> UIImage? {
        guard let img = UIImage(data: data)?.preparingForDisplay() else { return nil }
        memory.setObject(img, forKey: id as NSString)
        return img
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            await self.flush()
        }
    }

    private func flush() {
        flushScheduled = false
        let batch = queued
        queued = [:]
        for (pack, entries) in batch {
            Task { await self.fetch(pack, entries) }
        }
    }

    private func fetch(_ pack: String, _ entries: [PhotoEntry]) async {
        let merged = PhotoRanges.coalesce(entries.map { (off: $0.off, len: $0.len) }, maxGap: 96_000, maxSpan: 3_000_000)
        await withTaskGroup(of: Void.self) { group in
            for m in merged {
                group.addTask {
                    let body = await self.range(pack, m.start, m.end)
                    for i in m.members {
                        let e = entries[i]
                        let lo = e.off - m.start
                        let slice: Data? = body.flatMap { b in lo >= 0 && lo + e.len <= b.count ? b.subdata(in: lo..<(lo + e.len)) : nil }
                        await self.finish(e.id, slice)
                    }
                }
            }
        }
    }

    private func range(_ pack: String, _ start: Int, _ end: Int) async -> Data? {
        guard let api else { return nil }
        let r = try? await api.raw("GET", "photos/packs/\(pack)", body: nil,
                                   headers: ["Range": "bytes=\(start)-\(end - 1)", "Accept": "*/*"])
        return r?.body
    }

    private func finish(_ id: String, _ data: Data?) {
        let img = data.flatMap { decode($0, id: id) }
        for c in waiting.removeValue(forKey: id) ?? [] { c.resume(returning: img) }
    }

    // MARK: Whole packs

    /// Downloads the packs not on disk yet, in the order they first appear (newest photos first), one at a time,
    /// only on Wi-Fi or another unmetered network.
    func prefetchPacks(_ names: [String]) async {
        guard !prefetching else { return }
        prefetching = true
        defer { prefetching = false }
        var seen: Set<String> = []
        let order = names.filter { seen.insert($0).inserted }
        try? FileManager.default.createDirectory(at: packsDirectory, withIntermediateDirectories: true)
        for name in order {
            if FileManager.default.fileExists(atPath: packURL(name).path) { continue }
            let p = path.currentPath
            guard p.status == .satisfied, !p.isExpensive, !p.isConstrained, let api else { return }
            guard let r = try? await api.raw("GET", "photos/packs/\(name)", body: nil, headers: ["Accept": "*/*"]),
                  r.status == 200, !r.body.isEmpty else { return }
            try? r.body.write(to: packURL(name), options: .atomic)
        }
    }

    func diskSize() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: packsDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: packsDirectory)
    }
}
