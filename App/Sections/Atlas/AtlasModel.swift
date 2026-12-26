import Foundation
import UIKit
import NowfrogCore

/// Life › Atlas: the places of Andrea's photos, published by the PC (tools/photos/nfphotos/atlas.py) next to the
/// Photos manifest, plus the places he marked (or scratched off) by hand, kept on the phone in Documents.
/// Private like Photos: nothing here reaches Today, widgets, Siri, Spotlight or search.
@MainActor @Observable
final class AtlasModel {
    /// The photo places merged with the marks: what every view shows.
    private(set) var file: AtlasFile?
    /// atlas.json's outlines plus the outlines of the places marked by hand (from the country packs).
    private(set) var outlines: AtlasOutlines?
    /// Places marked as visited by hand (Documents/Atlas/atlas-marks.json: the backup copies Documents only).
    private(set) var marks = AtlasMarks()
    /// False while the marks file is there but could not be read (phone locked since a restart): no saving until it
    /// reads, or the real marks would be overwritten; retried when the app becomes active or data becomes available.
    private(set) var marksLoaded = false
    @ObservationIgnored private var seenLoaded = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Every region and unit of a country, fetched when its map opens (marking by hand needs them).
    private(set) var packs: [String: AtlasCountryPack] = [:]
    /// What was already revealed on this phone, as read (any version). UI state, not backed up:
    /// Application Support/nowfrog/atlas-seen.json. The manual marks are another file and never touched here.
    private var seenFile: AtlasSeen?
    /// What counts as revealed (nil: everything is new: Atlas never opened here, or the file is from before
    /// `AtlasSeen.currentVersion`, the one-time reset of Atlas v2).
    var seen: AtlasSeen? { AtlasSeen.current(seenFile) }
    /// Countries by 10° cell, for taps on the globe.
    @ObservationIgnored private(set) var countryIndex: AtlasCountryIndex?
    private var photoFile: AtlasFile?
    private var baseOutlines: AtlasOutlines?
    @ObservationIgnored private var packOutlines: [String: AtlasOutlines] = [:]
    private(set) var loading = false
    private(set) var loadedOnce = false
    private(set) var error: String?
    /// Flag images by lowercase ISO alpha-2 (Flags style), loaded on demand.
    private(set) var flags: [String: UIImage] = [:]

    @ObservationIgnored var api: (@MainActor () async -> APIClient?)?
    @ObservationIgnored let cache: AtlasCache
    @ObservationIgnored private var textures: [String: UIImage] = [:]
    @ObservationIgnored private var started = false

    @ObservationIgnored let marksURL: URL
    @ObservationIgnored let seenURL: URL

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nowfrog-atlas", isDirectory: true)
        cache = AtlasCache(directory: caches)
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Atlas", isDirectory: true)
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nowfrog", isDirectory: true)
        marksURL = docs.appendingPathComponent("atlas-marks.json")
        seenURL = support.appendingPathComponent("atlas-seen.json")
        AtlasJSONFile.migrate(from: docs.appendingPathComponent("atlas-seen.json"), to: seenURL)  // earlier test builds
        loadStores()
        observers = [UIApplication.didBecomeActiveNotification, UIApplication.protectedDataDidBecomeAvailableNotification]
            .map { name in Self.observe(name) { [weak self] in self?.storesBecameReadable() } }
    }

    /// Formed outside the main actor: NotificationCenter calls the block itself.
    nonisolated private static func observe(_ name: Notification.Name,
                                            _ action: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            Task { @MainActor in action() }
        }
    }

    /// Reads the marks and the revealed places; a file that cannot be read now stays "not loaded" (never empty).
    private func loadStores() {
        if !marksLoaded, let m = AtlasMarks.load(from: marksURL) {
            marks = m
            marksLoaded = true
        }
        if !seenLoaded {
            switch AtlasSeen.load(from: seenURL) {
            case .missing, .corrupt: seenFile = nil; seenLoaded = true
            case .loaded(let s): seenFile = s; seenLoaded = true
            case .unavailable: break
            }
        }
    }

    private func storesBecameReadable() {
        guard !marksLoaded || !seenLoaded else { return }
        let hadMarks = marksLoaded
        loadStores()
        guard !hadMarks, marksLoaded, !marks.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            if self.photoFile == nil { self.photoFile = AtlasFile() }
            await self.loadMarkedPacks()
            self.remerge()
        }
    }

    /// First open of the section: the cached files at once, then the Worker's (a 304 when nothing changed).
    func start() {
        guard !started else { return }
        started = true
        Task {
            await loadCached()
            await refresh()
        }
    }

    func refresh() async {
        guard !loading else { return }
        guard let api = await api?() else {
            if file == nil { error = "Sign in to nowfrog to see your places." }
            loadedOnce = true
            return
        }
        loading = true
        defer {
            loading = false
            loadedOnce = true
        }
        do {
            if try await cache.refresh(api: api) { await loadCached() }
            error = nil
        } catch APIError.rejected(404, _) {
            if file == nil { error = nil }
        } catch {
            if file == nil { self.error = "Could not load your places." }
        }
    }

    private func loadCached() async {
        let loaded = await cache.load()
        guard let loaded else {
            if !marks.isEmpty { photoFile = photoFile ?? AtlasFile(); await loadMarkedPacks(); remerge() }
            return
        }
        photoFile = loaded.file
        baseOutlines = loaded.outlines
        countryIndex = AtlasCountryIndex(loaded.outlines.world)
        textures = [:]
        await loadMarkedPacks()
        remerge()
    }

    /// The merged file and outlines, after the photo file, the marks or a pack changed.
    private func remerge() {
        guard let photoFile else { return }
        file = photoFile.merging(marks)
        var o = baseOutlines ?? AtlasOutlines()
        let marked = Set(marks.marks.map(\.id))
        for (_, po) in packOutlines {
            o = o.adding(AtlasOutlines(regions: po.regions.filter { marked.contains($0.id) },
                                       units: po.units.filter { marked.contains($0.id) }))
        }
        outlines = o
    }

    // MARK: marks (by hand)

    func isMarked(_ id: String) -> Bool { marks.contains(id) }

    /// Marks a place as visited; it is not revealed again automatically (it was just seen being marked or scratched).
    func mark(_ m: AtlasMark) {
        guard storesReadable() else { return }
        marks.add(m)
        saveMarks()
        remerge()
        // only the place just marked: during the one-time reset the others are still to scratch
        setSeen((seen ?? AtlasSeen()).union(AtlasSeen(countries: [m.country], units: m.level == .unit ? [m.id] : [])))
    }

    /// Unmarks a place marked by hand (photos there keep it visited).
    func unmark(_ id: String) {
        guard storesReadable() else { return }
        marks.remove(id)
        saveMarks()
        remerge()
    }

    /// The marks can be changed only once they were read (never over a file that could not be read).
    private func storesReadable() -> Bool {
        loadStores()
        if !marksLoaded { error = "Unlock your iPhone to change the places marked by hand." }
        return marksLoaded
    }

    private func saveMarks() {
        guard marksLoaded else { return }
        do { try marks.save(to: marksURL) } catch { self.error = "Could not save the places marked by hand." }
    }

    /// A mark for a unit, region or country of `countryID`, with what the phone knows of them.
    func makeMark(id: String, level: AtlasMark.Level, countryID: String, scratched: Bool = false) -> AtlasMark? {
        let pack = packs[countryID]
        let country = file?.country(countryID) ?? pack?.country ?? worldCountry(countryID)
        let today = AtlasMark.day(Date())
        switch level {
        case .country:
            guard let country else { return nil }
            return AtlasMark(id: countryID, level: .country, name: country.name, country: countryID, marked: today,
                             scratched: scratched, countryInfo: country)
        case .region:
            let r = pack?.regions.first { $0.id == id } ?? file?.region(id)
            guard let r else { return nil }
            return AtlasMark(id: id, level: .region, name: r.name, country: countryID, marked: today, scratched: scratched,
                             countryInfo: country)
        case .unit:
            let u = pack?.units.first { $0.id == id } ?? file?.units.first { $0.id == id }
            guard let u else { return nil }
            let regionName = u.r.flatMap { r in pack?.regions.first { $0.id == r }?.name ?? file?.region(r)?.name }
            return AtlasMark(id: id, level: .unit, name: u.name, country: countryID, region: u.r, province: u.p,
                             marked: today, scratched: scratched, countryInfo: country, regionName: regionName)
        }
    }

    /// A country known only from the world layer (no photos, no pack): its name and flag.
    func worldCountry(_ id: String) -> AtlasCountry? {
        guard let o = baseOutlines?.world.first(where: { $0.id == id }) else { return nil }
        return AtlasCountry(id: id, iso2: o.iso2 ?? "", name: o.name ?? id, totalUnits: 1, totalRegions: 1,
                            flagBox: [o.box.west, o.box.south, o.box.east, o.box.north])
    }

    // MARK: country packs

    /// Every region and unit of a country (cached; fetched from the Worker the first time). nil when the PC never built
    /// that country: it can still be marked as a whole.
    @discardableResult
    func loadPack(_ countryID: String) async -> AtlasCountryPack? {
        if let p = packs[countryID] { return p }
        let api = await api?()
        guard let loaded = await cache.pack(countryID, api: api) else { return nil }
        packs[countryID] = loaded.pack
        packOutlines[countryID] = loaded.outlines
        remerge()
        return loaded.pack
    }

    /// Outlines of every region and unit of a loaded pack.
    func outlinesOfPack(_ countryID: String) -> AtlasOutlines? { packOutlines[countryID] }

    private func loadMarkedPacks() async {
        let countries = Set(marks.marks.filter { $0.level != .country }.map(\.country))
        for c in countries.sorted() where packs[c] == nil {
            if let loaded = await cache.pack(c, api: nil) {
                packs[c] = loaded.pack
                packOutlines[c] = loaded.outlines
            }
        }
    }

    // MARK: reveal (gratta e vinci)

    /// Both small files were read (a reveal before that would take every place for new).
    var readyForReveal: Bool { marksLoaded && seenLoaded }

    /// The places visited since the last look, to scratch off now (nil when there is nothing new).
    func revealPlan() -> AtlasRevealPlan? {
        // nothing to reveal until both files read: otherwise every place would look new again
        guard let file, marksLoaded, seenLoaded else { return nil }
        let plan = AtlasRevealPlan.make(file: file, stats: AtlasStats.compute(file), seen: seen)
        return plan.isEmpty ? nil : plan
    }

    /// Everything visible now was revealed (the last place scratched, or "Reveal All").
    func markRevealed() {
        guard let file, seenLoaded else { return }
        let now = AtlasSeen.of(AtlasStats.compute(file))
        setSeen((seen ?? AtlasSeen()).union(now))
    }

    /// One place of the queue was scratched: remembered at once, so quitting halfway reveals only the rest next time.
    func saveRevealed(_ s: AtlasSeen) {
        setSeen(s)
    }

    private func setSeen(_ s: AtlasSeen) {
        guard seenLoaded else { return }
        var s = s
        s.version = AtlasSeen.currentVersion
        seenFile = s
        try? s.save(to: seenURL)
    }

    // MARK: flags

    func loadFlags(_ codes: [String]) async {
        let missing = codes.filter { flags[$0] == nil }
        guard !missing.isEmpty else { return }
        let api = await api?()
        for code in missing {
            if let img = await cache.flag(code, api: api) { flags[code] = img }
        }
    }

    // MARK: globe texture

    /// The globe texture for a paint, rendered off the main thread; cached on disk by `paint.cacheKey` unless `persist`
    /// is false (the steps of a reveal and the replay's years: drawn once, never kept).
    func texture(for paint: AtlasPaint, persist: Bool = true, width: Int = AtlasTextureRenderer.width,
                 height: Int = AtlasTextureRenderer.height) async -> UIImage? {
        let key = paint.cacheKey + (width == AtlasTextureRenderer.width ? "" : "-\(width)")
        if let t = textures[key] { return t }
        guard let outlines else { return nil }
        if paint.style == .flags { await loadFlags(paint.flagsNeeded) }
        let flagImages = flags.compactMapValues { $0.cgImage.map(AtlasImage.init) }
        let draw: @Sendable () -> AtlasImage? = {
            AtlasTextureRenderer.render(paint: paint, outlines: outlines, flags: flagImages, width: width, height: height)
        }
        let image: UIImage?
        if persist {
            image = await cache.texture(key: key, render: draw)
        } else {
            image = await Task.detached(priority: .userInitiated) { draw() }.value.map { UIImage(cgImage: $0.cg) }
        }
        if let image, persist {
            if textures.count > 3 { textures.removeAll() }
            textures[key] = image
            if paint.year == nil, width == AtlasTextureRenderer.width { await cache.rememberLast(key: key, dark: paint.dark) }
        }
        return image
    }

    /// The globe as it was last shown (Caches), to put on the sphere at once when Atlas opens, before the files are
    /// read and the texture of today is drawn (v2 showed only water for a moment, then the land popped in).
    func lastTexture(dark: Bool) async -> UIImage? {
        await cache.lastTexture(dark: dark)
    }

    // MARK: detail level

    /// A sharp texture of what the camera sees during a reveal (the place's neighbourhood under its coating card): the
    /// land of the loaded packs' units, visited places, borders; nil when the camera is too far for it to matter.
    func detail(for cam: AtlasGlobeCamera, paint: AtlasPaint, screenScale: Double) async -> (image: UIImage, box: AtlasBox)? {
        guard cam.wantsDetail, let box = cam.visibleBox(), let outlines else { return nil }
        let size = cam.detailSize(box, pixelsPerPoint: screenScale)
        let pointsPerDegree = cam.height / max(cam.visibleDegrees, 1e-6)
        let pxPerPt = Double(size.height) / box.height / pointsPerDegree
        if paint.style == .flags { await loadFlags(paint.flagsNeeded) }
        let flagImages = flags.compactMapValues { $0.cgImage.map(AtlasImage.init) }
        let packUnits = packOutlines.values.flatMap { $0.units }
        let packRegions = packOutlines.values.flatMap { $0.regions }
        let made = await Task.detached(priority: .userInitiated) { () -> AtlasImage? in
            let extras = AtlasDetailExtras(units: packUnits.filter { $0.box.intersects(box) },
                                           regions: packRegions.filter { $0.box.intersects(box) })
            return AtlasTextureRenderer.renderDetail(paint: paint, outlines: outlines, extras: extras, flags: flagImages,
                                                     box: box, width: size.width, height: size.height, pxPerPt: pxPerPt)
        }.value
        guard let made else { return nil }
        return (UIImage(cgImage: made.cg), box)
    }

    /// Region names from atlas.json and the loaded packs.
    func regionNames() -> [String: String] {
        var out = Dictionary((file?.regions ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for p in packs.values {
            for r in p.regions where out[r.id] == nil { out[r.id] = r.name }
        }
        return out
    }

    // MARK: stats

    /// Days abroad, trips and the farthest place, from the units' days (and their outlines' centres): all on the phone.
    func travelStats() -> AtlasTravelStats? {
        guard let file, let outlines else { return nil }
        let key = "\(file.generated ?? "")|\(file.units.count)|\(marks.marks.count)|\(outlines.units.count)"
        if let t = travelMemo, t.key == key { return t.stats }
        var centers: [String: AtlasPoint] = [:]
        let visitedUnits = Set(file.units.map(\.id))
        for o in outlines.units where visitedUnits.contains(o.id) { centers[o.id] = o.center }
        let visited = Set(file.countries.map(\.id))
        for o in outlines.world where visited.contains(o.id) { centers[o.id] = o.labelPoint }
        let home = AtlasTravelStats.homeUnit(file).flatMap { centers[$0] }
            ?? outlines.world.first { $0.id == "ITA" }?.labelPoint
        let stats = AtlasTravelStats.compute(file, centers: centers, homePoint: home)
        travelMemo = (key, stats)
        return stats
    }

    @ObservationIgnored private var travelMemo: (key: String, stats: AtlasTravelStats)?

    /// The outline of a country (world layer) or a unit.
    func outline(_ id: String) -> AtlasOutline? {
        outlines?.world.first { $0.id == id } ?? outlines?.units.first { $0.id == id }
            ?? packOutlines[String(id.prefix(3))]?.units.first { $0.id == id }
    }
}


/// The Atlas files from the Worker (`/photos/atlas`, `/photos/atlas/shapes`, `/photos/atlas/flags/<iso2>.png`) and the
/// rendered globe textures, in Caches (never backed up: everything here can be fetched or drawn again).
actor AtlasCache {
    struct Loaded: Sendable {
        let file: AtlasFile
        let outlines: AtlasOutlines
    }

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    nonisolated private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private func fetch(_ api: APIClient, _ path: String, _ name: String) async throws -> Bool {
        let exists = FileManager.default.fileExists(atPath: url(name).path)
        var headers = ["Accept": "*/*"]
        if exists, let tag = try? String(contentsOf: url(name + ".etag"), encoding: .utf8) { headers["If-None-Match"] = tag }
        let r: HTTPResponse
        do {
            r = try await api.raw("GET", path, body: nil, headers: headers)
        } catch APIError.rejected(304, _) {
            return false
        }
        try FileManager.default.createDirectory(at: url(name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try r.body.write(to: url(name), options: .atomic)
        if let tag = r.headers.first(where: { $0.key.caseInsensitiveCompare("ETag") == .orderedSame })?.value {
            try? tag.write(to: url(name + ".etag"), atomically: true, encoding: .utf8)
        }
        return true
    }

    /// atlas.json, then shapes.json. True when either changed.
    func refresh(api: APIClient) async throws -> Bool {
        let a = try await fetch(api, "photos/atlas", "atlas.json")
        let missing = !FileManager.default.fileExists(atPath: url("shapes.json").path)
        let s = (a || missing) ? try await fetch(api, "photos/atlas/shapes", "shapes.json") : false
        return a || s
    }

    struct Pack: Sendable {
        let pack: AtlasCountryPack
        let outlines: AtlasOutlines
    }

    /// countries/<ISO3>.json: the cached one, else (with `api`) the Worker's.
    func pack(_ iso3: String, api: APIClient?) async -> Pack? {
        guard iso3.count == 3, iso3.allSatisfy({ $0.isASCII && $0.isUppercase }) else { return nil }
        let name = "countries/\(iso3).json"
        if let api { _ = try? await fetch(api, "photos/atlas/countries/\(iso3)", name) }
        guard let d = try? Data(contentsOf: url(name)), let p = try? AtlasCountryPack.decode(d) else { return nil }
        return Pack(pack: p, outlines: p.shapes.outlines())
    }

    func load() -> Loaded? {
        guard let a = try? Data(contentsOf: url("atlas.json")), let file = try? AtlasFile.decode(a),
              let s = try? Data(contentsOf: url("shapes.json")), let shapes = try? AtlasShapes.decode(s) else { return nil }
        return Loaded(file: file, outlines: shapes.outlines())
    }

    func flag(_ code: String, api: APIClient?) async -> UIImage? {
        let name = "flags/\(code).png"
        if let d = try? Data(contentsOf: url(name)), let img = UIImage(data: d) { return img }
        guard let api, (try? await fetch(api, "photos/atlas/flags/\(code).png", name)) != nil,
              let d = try? Data(contentsOf: url(name)) else { return nil }
        return UIImage(data: d)
    }

    private func lastName(dark: Bool) -> String { "globe-last-\(dark ? "dark" : "light").png" }

    /// Keeps a copy of the texture for `key` as the one to show first next time.
    func rememberLast(key: String, dark: Bool) {
        let marker = url(lastName(dark: dark) + ".key")
        if (try? String(contentsOf: marker, encoding: .utf8)) == key { return }
        let fm = FileManager.default
        let source = url("globe-\(key).png"), target = url(lastName(dark: dark))
        guard fm.fileExists(atPath: source.path) else { return }
        try? fm.removeItem(at: target)
        guard (try? fm.copyItem(at: source, to: target)) != nil else { return }
        try? key.write(to: marker, atomically: true, encoding: .utf8)
    }

    /// The texture shown last time, decoded off the main thread so it is ready to draw.
    func lastTexture(dark: Bool) -> UIImage? {
        guard let d = try? Data(contentsOf: url(lastName(dark: dark))), let img = UIImage(data: d) else { return nil }
        return img.preparingForDisplay() ?? img
    }

    /// The texture saved for `key`, else drawn by `render` and saved (older textures are removed).
    func texture(key: String, render: @Sendable () -> AtlasImage?) -> UIImage? {
        let name = "globe-\(key).png"
        if let d = try? Data(contentsOf: url(name)), let img = UIImage(data: d) { return img }
        guard let made = render() else { return nil }
        let img = UIImage(cgImage: made.cg)
        if let png = img.pngData() {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let keep = Set([name])
            if let old = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                // the oldest go (by date: v2 sorted the hashed names, so the one in use could go); the "last" copies stay
                func date(_ f: String) -> Date {
                    ((try? FileManager.default.attributesOfItem(atPath: url(f).path))?[.modificationDate] as? Date) ?? .distantPast
                }
                let globes = old.filter { $0.hasPrefix("globe-") && !$0.hasPrefix("globe-last-") && !keep.contains($0) }
                    .sorted { date($0) < date($1) }
                for f in globes.dropLast(3) { try? FileManager.default.removeItem(at: url(f)) }
            }
            try? png.write(to: url(name), options: .atomic)
        }
        return img
    }
}
