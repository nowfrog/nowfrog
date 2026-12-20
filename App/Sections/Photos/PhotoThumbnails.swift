import UIKit
import Network
import os
import NowfrogCore

/// Intervals for Instruments (Points of Interest / os_signpost): thumbnail decodes, grid cell configuration, pinches.
let photoSignposter = OSSignposter(subsystem: "com.nowfrog.app", category: "Photos")

/// Thumbnails from the archive's packs (`/photos/packs/<name>`, immutable). A screenful is fetched with a few Range
/// requests (requests gathered for 30 ms, neighbouring ranges merged); whole packs are then downloaded in the
/// background on an unmetered network and read from disk (memory-mapped) from then on. Decoding runs off the main
/// thread and off this actor (ImageIO, several at once), optionally downsampled to the cell's pixel size; decoded
/// images stay in memory (NSCache keyed by id + size bucket), and concurrent requests for one image share the work.
actor PhotoThumbnails {
    let packsDirectory: URL
    nonisolated(unsafe) private let memory = NSCache<NSString, UIImage>()
    private var api: APIClient?
    private var waiting: [String: [CheckedContinuation<Data?, Never>]] = [:]
    private var queued: [String: [PhotoEntry]] = [:]
    private var flushScheduled = false
    private var prefetching = false
    private var mapped: [String: Data] = [:]
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    private let path = NWPathMonitor()
    /// The running far prefetch (a newer one cancels it).
    private let warming = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    /// How an edited photo's thumbnail differs from the pack's: a stamp that changes with the edit (part of the cache
    /// keys), a clockwise turn to add (rotation only), or a rendered thumbnail file (pixel edits).
    struct Look: Sendable, Equatable {
        let stamp: String
        let turn: Int
        let rendered: URL?
    }

    private let looks = OSAllocatedUnfairLock<[String: Look]>(initialState: [:])

    /// The edited photos (replaces the previous set).
    nonisolated func setLooks(_ new: [String: Look]) {
        looks.withLock { $0 = new }
    }

    nonisolated func look(_ id: String) -> Look? { looks.withLock { $0[id] } }

    /// The stamp of a photo's edit ("" when unedited): a cell compares it to know its image is current.
    nonisolated func stamp(_ id: String) -> String { look(id)?.stamp ?? "" }

    /// Drops every decoded size of these photos (their edited thumbnail was just written).
    nonisolated func forget(_ ids: [String]) {
        for id in ids {
            memory.removeObject(forKey: key(id, nil))
            for b in Self.buckets { memory.removeObject(forKey: key(id, b)) }
        }
    }

    /// Size buckets (pixels, long side) a grid asks for; `nil` = the pack's own size.
    static let buckets: [CGFloat] = [160, 256, 384, 512]

    init(packsDirectory: URL) {
        self.packsDirectory = packsDirectory
        // Room for the screens around the grid's (±3 screens at the small size, ±1 at the cells' size): a sixteenth of
        // the device's memory, between 160 and 320 MB. NSCache gives it back under memory pressure.
        let budget = Int(ProcessInfo.processInfo.physicalMemory / 16)
        memory.countLimit = 8000
        memory.totalCostLimit = min(320 * 1024 * 1024, max(160 * 1024 * 1024, budget))
        path.start(queue: DispatchQueue(label: "nowfrog.photos.path"))
    }

    func setAPI(_ api: APIClient) { self.api = api }

    /// The bucket for a cell `pixels` wide.
    nonisolated static func bucket(_ pixels: CGFloat) -> CGFloat {
        buckets.first { $0 >= pixels } ?? buckets[buckets.count - 1]
    }

    /// The memory key: id (plus the edit's stamp) and size bucket.
    nonisolated private func key(_ id: String, _ maxPixel: CGFloat?) -> NSString {
        let s = stamp(id)
        let base = s.isEmpty ? id : id + "~" + s
        return maxPixel.map { "\(base)#\(Int($0))" as NSString } ?? base as NSString
    }

    /// Already decoded (no await): lets a cell show its image on the first frame.
    nonisolated func cached(_ id: String) -> UIImage? { memory.object(forKey: key(id, nil)) }

    /// Already decoded at this size bucket.
    nonisolated func cached(_ id: String, maxPixel: CGFloat?) -> UIImage? { memory.object(forKey: key(id, maxPixel)) }

    /// Any decoded size (largest first): what a cell shows while its own size loads, so it never goes blank.
    nonisolated func cachedAny(_ id: String) -> UIImage? {
        if let img = cached(id) { return img }
        for b in Self.buckets.reversed() { if let img = cached(id, maxPixel: b) { return img } }
        return nil
    }

    private func packURL(_ name: String) -> URL { packsDirectory.appendingPathComponent(name) }

    func image(for p: PhotoEntry) async -> UIImage? { await image(for: p, maxPixel: nil) }

    /// The thumbnail, downsampled to `maxPixel` on the long side when given (use `bucket(_:)`). Visible cells decode at
    /// `.userInitiated`, prefetching at `.utility`.
    func image(for p: PhotoEntry, maxPixel: CGFloat?, priority: TaskPriority = .userInitiated) async -> UIImage? {
        let key = self.key(p.id, maxPixel) as String
        if let img = memory.object(forKey: key as NSString) { return img }
        if let t = inflight[key] { return await t.value }
        let look = self.look(p.id)
        let task = Task<UIImage?, Never>(priority: priority) {
            // An edited thumbnail on disk replaces the pack's; while it is being rendered the pack's stands in (not
            // kept in memory, so the edited one shows once written).
            if let file = look?.rendered, FileManager.default.fileExists(atPath: file.path) {
                let img = await Task.detached(priority: priority) { downsample(url: file, maxPixel: maxPixel ?? 4096) }.value
                if let img, let cg = img.cgImage { self.memory.setObject(img, forKey: key as NSString, cost: cg.bytesPerRow * cg.height) }
                return img
            }
            guard let data = await self.data(for: p) else { return nil }
            let turn = look?.turn ?? 0
            let img = await Task.detached(priority: priority) { () -> UIImage? in
                let state = photoSignposter.beginInterval("thumb.decode")
                defer { photoSignposter.endInterval("thumb.decode", state) }
                let img = downsample(data, maxPixel: maxPixel ?? 4096)
                return turn == 0 ? img : img.flatMap { rotated($0, clockwise: turn) }
            }.value
            if look?.rendered != nil { return img }
            if let img, let cg = img.cgImage {
                self.memory.setObject(img, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
            }
            return img
        }
        inflight[key] = task
        let img = await task.value
        inflight[key] = nil
        return img
    }

    /// Warms the cache for photos about to scroll into view (no await for the caller).
    nonisolated func prefetch(_ entries: [PhotoEntry], maxPixel: CGFloat?) {
        let todo = entries.filter { cached($0.id, maxPixel: maxPixel) == nil }
        guard !todo.isEmpty else { return }
        Task(priority: .utility) {
            for e in todo { _ = await self.image(for: e, maxPixel: maxPixel, priority: .utility) }
        }
    }

    /// The grid's far prefetch, nearest first: `sharp` at the cells' size, then `soft` at the small size. Four decodes
    /// at a time at utility priority; a newer call cancels what this one has not started.
    nonisolated func warm(sharp: [PhotoEntry], sharpPixel: CGFloat, soft: [PhotoEntry], softPixel: CGFloat) {
        let jobs = sharp.filter { cached($0.id, maxPixel: sharpPixel) == nil }.map { ($0, sharpPixel) }
            + soft.filter { cachedAny($0.id) == nil }.map { ($0, softPixel) }
        let task: Task<Void, Never>? = jobs.isEmpty ? nil : Task(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                var running = 0
                for (e, px) in jobs {
                    if Task.isCancelled { break }
                    if running >= 4 {
                        _ = await group.next()
                        running -= 1
                    }
                    group.addTask(priority: .utility) { _ = await self.image(for: e, maxPixel: px, priority: .utility) }
                    running += 1
                }
            }
        }
        warming.withLock { running in
            running?.cancel()
            running = task
        }
    }

    /// The JPEG bytes (share, send when there is no original): from the mapped pack, else a batched Range request.
    func data(for p: PhotoEntry) async -> Data? {
        guard let pack = p.pack, p.len > 0 else { return nil }
        if let d = readFromPack(pack, off: p.off, len: p.len) { return d }
        guard api != nil else { return nil }
        return await withCheckedContinuation { c in
            waiting[p.id, default: []].append(c)
            if waiting[p.id]!.count == 1 { queued[pack, default: []].append(p) }
            scheduleFlush()
        }
    }

    /// A slice of a pack on disk, memory-mapped once per pack (no read per thumbnail).
    private func readFromPack(_ pack: String, off: Int, len: Int) -> Data? {
        if mapped[pack] == nil {
            let url = packURL(pack)
            guard FileManager.default.fileExists(atPath: url.path),
                  let d = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
            mapped[pack] = d
        }
        guard let d = mapped[pack], off >= 0, off + len <= d.count else { return nil }
        return d.subdata(in: off..<(off + len))
    }

    /// Blanks these photos' thumbnails in the packs on disk (photos deleted for good; the PC does the same to its own).
    func erase(_ entries: [PhotoEntry]) {
        for p in entries {
            guard let pack = p.pack, p.len > 0, p.off >= 0, let f = try? FileHandle(forWritingTo: packURL(pack)) else { continue }
            defer { try? f.close() }
            guard let size = try? f.seekToEnd(), UInt64(p.off + p.len) <= size else { continue }
            try? f.seek(toOffset: UInt64(p.off))
            try? f.write(contentsOf: Data(count: p.len))
        }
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
        for c in waiting.removeValue(forKey: id) ?? [] { c.resume(returning: data) }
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
            // not while Music keeps nowfrog running in the background: the next refresh goes on from here
            if await MainActor.run(body: { UIApplication.shared.applicationState == .background }) { return }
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
        mapped = [:]
        try? FileManager.default.removeItem(at: packsDirectory)
    }
}

/// The image turned clockwise by 90, 180 or 270 degrees (an edited rotation the pack thumbnail does not carry yet).
func rotated(_ image: UIImage, clockwise degrees: Int) -> UIImage? {
    guard let cg = image.cgImage else { return nil }
    let orientation: UIImage.Orientation
    switch ((degrees % 360) + 360) % 360 {
    case 90: orientation = .right
    case 180: orientation = .down
    case 270: orientation = .left
    default: return image
    }
    let turned = UIImage(cgImage: cg, scale: image.scale, orientation: orientation)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let size = turned.size
    return UIGraphicsImageRenderer(size: size, format: format).image { _ in turned.draw(in: CGRect(origin: .zero, size: size)) }
}
