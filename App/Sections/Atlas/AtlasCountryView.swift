import MapKit
import SwiftUI
import UIKit
import NowfrogCore

/// One country: a map with the grey scratch-off coating over what is still unexplored, the visited units in the
/// current style and the borders of every unit and region. Tap a visited unit for its photos; tap anywhere else to
/// mark the place (unit, region or the whole country) by hand. Scratch mode: rub an unexplored place with a finger,
/// a coin follows it and the coating comes off; past ~60 % the rest clears and the place is marked.
struct AtlasCountryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("atlas.style") private var style: AtlasStyle = .green
    let countryID: String
    let year: Int?
    @State private var unit: AtlasUnitRoute?
    @State private var showList = false
    @State private var content: AtlasMapContent?
    @State private var scratchMode = false
    @State private var choice: AtlasMarkChoice?
    @State private var packLoaded = false

    private var model: AtlasModel { env.atlas }

    private var country: AtlasCountry? {
        model.file?.country(countryID) ?? model.packs[countryID]?.country ?? model.worldCountry(countryID)
    }

    var body: some View {
        Group {
            if let file = model.file, let country, let outlines = model.outlines {
                let stats = AtlasStats.compute(file, year: year)
                let row = stats.countries.first { $0.id == countryID }
                ZStack(alignment: .top) {
                    if let content {
                        AtlasCountryMap(content: content, scratchMode: scratchMode, reduceMotion: reduceMotion,
                                        dark: scheme == .dark,
                                        onTap: { tapped($0, stats: stats, outlines: outlines) },
                                        target: { scratchTarget(at: $0, stats: stats) },
                                        onScratched: { scratched($0) })
                            .ignoresSafeArea(edges: .bottom)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    header(country, row)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
                .task(id: contentKey(file)) {
                    if !packLoaded {
                        await model.loadPack(countryID)
                        packLoaded = true
                    }
                    if style == .flags { await model.loadFlags([country.iso2]) }
                    let paint = AtlasPaint(file: file, year: year, style: style, dark: scheme == .dark)
                    content = AtlasMapContent.make(country: country, outlines: model.outlines ?? outlines,
                                                   pack: model.outlinesOfPack(countryID), paint: paint, flags: model.flags)
                }
                .navigationTitle(country.name)
            } else {
                ContentUnavailableView("Not Found", systemImage: "globe")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .confirmationDialog(choice?.title ?? "", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
                            titleVisibility: .visible, presenting: choice) { c in
            ForEach(c.actions) { a in
                Button(a.label) { perform(a) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { c in
            Text(c.message)
        }
        .navigationDestination(item: $unit) { u in AtlasUnitView(unitID: u.id, year: year) }
        .navigationDestination(isPresented: $showList) { AtlasListView(year: year, countryID: countryID) }
    }

    private func contentKey(_ file: AtlasFile) -> String {
        "\(style.rawValue)|\(scheme == .dark)|\(year ?? 0)|\(file.generated ?? "")|\(model.marks.marks.count)|"
            + "\(model.marks.marks.last?.id ?? "")|\(packLoaded)|\(model.flags.count)"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                withAnimation(.snappy) { scratchMode.toggle() }
            } label: {
                Label(scratchMode ? "Done Scratching" : "Scratch", systemImage: scratchMode ? "hand.draw.fill" : "hand.draw")
            }
            .accessibilityHint("Rub an unexplored place with your finger to scratch it off")
            Menu {
                if let c = country {
                    if model.isMarked(countryID) {
                        Button("Unmark \(c.name)", systemImage: "xmark.circle") { model.unmark(countryID) }
                    } else {
                        Button("Mark \(c.name) as Visited", systemImage: "checkmark.circle") {
                            if let m = model.makeMark(id: countryID, level: .country, countryID: countryID) { model.mark(m) }
                        }
                    }
                }
                Button("Places", systemImage: "list.bullet") { showList = true }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    private func header(_ c: AtlasCountry, _ row: AtlasStats.Country?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if scratchMode {
                Text("Rub an unexplored place with one finger").font(.headline)
                Text("Two fingers move and zoom the map").font(.footnote).foregroundStyle(.secondary)
            } else if let row {
                Text("\(row.headline) · \(row.regions) / \(row.totalRegions) \(row.regionLabel)")
                    .font(.headline)
                if let first = row.firstDay, let last = row.lastDay {
                    Text(first == last ? AtlasFormat.day(first) : "\(AtlasFormat.day(first)) – \(AtlasFormat.day(last))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if row.marked || row.photos == 0 {
                    Text("Marked by hand").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text(year.map { "No photos here in \(String($0))" } ?? "Not explored yet").font(.headline)
                Text("Tap Scratch and rub a place, or tap it to mark it").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    // MARK: tap: photos, or mark by hand

    private func tapped(_ p: AtlasPoint, stats: AtlasStats, outlines: AtlasOutlines) {
        let pack = model.outlinesOfPack(countryID)
        let unitID = outlines.unit(at: p) ?? pack?.unit(at: p)
        if let unitID, unitID.hasPrefix(countryID + "."), stats.visitedUnits.contains(unitID),
           model.file?.units.first(where: { $0.id == unitID })?.photos.isEmpty == false {
            unit = AtlasUnitRoute(id: unitID)
            return
        }
        guard model.outlines?.world.first(where: { $0.id == countryID })?.contains(p) ?? true else { return }
        var actions: [AtlasMarkChoice.Action] = []
        var title = country?.name ?? countryID
        var message = "Not explored yet"
        if let unitID, unitID.hasPrefix(countryID + "."), let m = model.makeMark(id: unitID, level: .unit, countryID: countryID) {
            title = m.name
            if model.isMarked(unitID) {
                message = "Marked by hand"
                actions.append(.init(kind: .unmark(unitID), label: "Unmark \(m.name)"))
            } else if stats.visitedUnits.contains(unitID) {
                message = "In your photos"
            } else {
                actions.append(.init(kind: .mark(m), label: "Mark \(m.name) as Visited"))
                actions.append(.init(kind: .scratch, label: "Scratch It Off"))
            }
        }
        if let regionID = pack?.region(at: p) ?? outlines.region(at: p), regionID.hasPrefix(countryID + ".") {
            if model.isMarked(regionID) {
                let name = model.marks.mark(regionID)?.name ?? regionID
                actions.append(.init(kind: .unmark(regionID), label: "Unmark \(name) (whole region)"))
            } else if let m = model.makeMark(id: regionID, level: .region, countryID: countryID) {
                actions.append(.init(kind: .mark(m), label: "Mark \(m.name) (whole region)"))
            }
        }
        if model.isMarked(countryID) {
            actions.append(.init(kind: .unmark(countryID), label: "Unmark \(country?.name ?? countryID) (whole country)"))
        } else if !stats.countries.contains(where: { $0.id == countryID }),
                  let m = model.makeMark(id: countryID, level: .country, countryID: countryID) {
            actions.append(.init(kind: .mark(m), label: "Mark \(m.name) (whole country)"))
        }
        guard !actions.isEmpty else { return }
        choice = AtlasMarkChoice(title: title, message: message, actions: actions)
    }

    private func perform(_ a: AtlasMarkChoice.Action) {
        switch a.kind {
        case .mark(let m): model.mark(m)
        case .unmark(let id): model.unmark(id)
        case .scratch: withAnimation(.snappy) { scratchMode = true }
        }
    }

    // MARK: scratch

    /// What a finger at `p` would scratch: the unexplored unit there (from the country pack), else the whole country
    /// when it is still unexplored and the PC never built its units.
    private func scratchTarget(at p: AtlasPoint, stats: AtlasStats) -> AtlasScratchTarget? {
        let dark = scheme == .dark
        let green = AtlasPaint.Fill.color(AtlasPalette.green(level: AtlasShade.level(days: 1), dark: dark))
        var flag: AtlasPaint.Fill?
        if style == .flags, let c = country, !c.iso2.isEmpty { flag = .flag(iso2: c.iso2, box: AtlasBox(c.flagBox)) }
        if let pack = model.outlinesOfPack(countryID) {
            guard let o = pack.units.first(where: { $0.contains(p) }), !stats.visitedUnits.contains(o.id) else { return nil }
            return AtlasScratchTarget(id: o.id, level: .unit, outline: o, fill: flag ?? green)
        }
        guard !stats.countries.contains(where: { $0.id == countryID }),
              let o = model.outlines?.world.first(where: { $0.id == countryID }), o.contains(p) else { return nil }
        return AtlasScratchTarget(id: countryID, level: .country, outline: o, fill: flag ?? green)
    }

    private func scratched(_ t: AtlasScratchTarget) {
        guard let m = model.makeMark(id: t.id, level: t.level, countryID: countryID, scratched: true) else { return }
        model.mark(m)
    }
}

/// The marking actions offered for a tapped place.
struct AtlasMarkChoice: Identifiable {
    struct Action: Identifiable {
        enum Kind {
            case mark(AtlasMark)
            case unmark(String)
            case scratch
        }

        let id = UUID()
        let kind: Kind
        let label: String
    }

    let id = UUID()
    let title: String
    let message: String
    let actions: [Action]
}

/// A place being scratched off: its outline and what appears under the coating.
struct AtlasScratchTarget {
    let id: String
    let level: AtlasMark.Level
    let outline: AtlasOutline
    let fill: AtlasPaint.Fill
}

// MARK: - Map content (immutable, drawn on MapKit's tile threads)

/// Everything the overlay renderer draws, in map points: the country's coating, every unit's and region's border, the
/// visited units and the marked regions with their fills.
final class AtlasMapContent: NSObject, MKOverlay, @unchecked Sendable {
    struct Item {
        let rect: MKMapRect
        let rings: [[MKMapPoint]]
    }

    struct Unit {
        let item: Item
        let fill: AtlasPaint.Fill
    }

    let country: Item?
    /// The coating's colour (grey; tinted greener with the share explored), or the flag of a country marked as a whole.
    let countryFill: AtlasPaint.Fill
    let regions: [Item]
    let markedRegions: [Unit]
    let units: [Unit]
    /// Every unit of the country (pack): faint borders on the coating, so a place can be found and scratched.
    let allUnits: [Item]
    let flags: [String: CGImage]
    let border: CGColor
    let unitBorder: CGColor
    let faintBorder: CGColor
    let dark: Bool
    let boundingMapRect: MKMapRect
    let focusRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(country: Item?, countryFill: AtlasPaint.Fill, regions: [Item], markedRegions: [Unit], units: [Unit],
         allUnits: [Item], flags: [String: CGImage], border: CGColor, unitBorder: CGColor, faintBorder: CGColor,
         dark: Bool, bounds: MKMapRect, focus: MKMapRect) {
        self.country = country
        self.countryFill = countryFill
        self.regions = regions
        self.markedRegions = markedRegions
        self.units = units
        self.allUnits = allUnits
        self.flags = flags
        self.border = border
        self.unitBorder = unitBorder
        self.faintBorder = faintBorder
        self.dark = dark
        boundingMapRect = bounds
        focusRect = focus
        coordinate = MKMapPoint(x: bounds.midX, y: bounds.midY).coordinate
    }

    @MainActor static func make(country: AtlasCountry, outlines: AtlasOutlines, pack: AtlasOutlines?, paint: AtlasPaint,
                                flags: [String: UIImage]) -> AtlasMapContent {
        let prefix = country.id + "."
        let all = pack.map { outlines.adding($0) } ?? outlines
        let regionOutlines = all.regions.filter { $0.id.hasPrefix(prefix) }
        let regions = regionOutlines.map { item($0) }
        var marked: [Unit] = []
        for o in regionOutlines {
            if let fill = paint.regionFill(o.id, country: country.id) { marked.append(Unit(item: item(o), fill: fill)) }
        }
        var units: [Unit] = []
        for o in all.units where o.id.hasPrefix(prefix) {
            if let fill = paint.unitFill(o.id) { units.append(Unit(item: item(o), fill: fill)) }
        }
        let allUnits = (pack?.units ?? []).filter { $0.id.hasPrefix(prefix) }.map { item($0) }
        let worldOutline = outlines.world.first { $0.id == country.id }
        let world = worldOutline.map { item($0) }
        var rects = regions.map(\.rect) + units.map(\.item.rect)
        if let world { rects.append(world.rect) }
        let bounds = rects.reduce(MKMapRect.null) { $0.union($1) }
        var focus = units.map(\.item.rect).reduce(MKMapRect.null) { $0.union($1) }
        if focus.isNull { focus = world?.rect ?? bounds }
        let pad = max(focus.width, focus.height) * 0.35 + 20_000
        focus = focus.insetBy(dx: -pad, dy: -pad)
        let images = flags.compactMapValues(\.cgImage)
        let b = paint.border
        let fill = paint.countryFlag(country.id) ?? .color(paint.countryFill(country.id))
        return AtlasMapContent(country: world, countryFill: fill, regions: regions, markedRegions: marked, units: units,
                               allUnits: allUnits, flags: images,
                               border: CGColor(srgbRed: b.r, green: b.g, blue: b.b, alpha: 0.9),
                               unitBorder: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: paint.dark ? 0.25 : 0.55),
                               faintBorder: CGColor(gray: paint.dark ? 0.7 : 1, alpha: paint.dark ? 0.16 : 0.45),
                               dark: paint.dark, bounds: bounds.isNull ? MKMapRect.world : bounds,
                               focus: focus.isNull ? .world : focus)
    }

    static func item(_ o: AtlasOutline) -> Item {
        var rect = MKMapRect.null
        let rings = o.rings.map { ring -> [MKMapPoint] in
            ring.map { p in
                let m = MKMapPoint(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
                rect = rect.union(MKMapRect(origin: m, size: MKMapSize(width: 0, height: 0)))
                return m
            }
        }
        return Item(rect: rect, rings: rings)
    }
}

final class AtlasMapRenderer: MKOverlayRenderer {
    private var content: AtlasMapContent { overlay as! AtlasMapContent }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        let c = content
        // Level of detail: shapes smaller than ~1.5 px at this zoom are skipped; only shapes meeting the tile are drawn.
        let minSize = 1.5 / Double(zoomScale)
        let visible = { (r: MKMapRect) in r.intersects(mapRect) && max(r.width, r.height) >= minSize }
        ctx.setLineJoin(.round)

        // the coating over the whole country (or its flag when marked as a whole)
        if let country = c.country, country.rect.intersects(mapRect) {
            let clip = path(country)
            switch c.countryFill {
            case .color(let rgb):
                // grain about 128 screen pixels wide, sheen across the whole country (the same on every tile)
                AtlasCoating.paint(ctx, clip: clip, bounds: rect(for: country.rect), dark: c.dark,
                                   grainSize: 128 / zoomScale, fill: rgb, alpha: 0.97)
            case .flag(let iso2, let box):
                drawFlag(c.flags[iso2], clip: clip, box: box, ctx)
            }
        }
        for r in c.markedRegions where visible(r.item.rect) {
            fill(r, ctx)
        }
        var flagPaths: [String: (CGMutablePath, AtlasBox)] = [:]
        for u in c.units where visible(u.item.rect) {
            switch u.fill {
            case .color:
                fill(u, ctx)
            case .flag(let iso2, let box):
                let e = flagPaths[iso2] ?? (CGMutablePath(), box)
                e.0.addPath(path(u.item))
                flagPaths[iso2] = e
            }
        }
        for (iso2, (clip, box)) in flagPaths {
            drawFlag(c.flags[iso2], clip: clip, box: box, ctx)
        }
        // every unit's border, faint (once big enough to matter), then the visited ones, then regions and the country
        let faintMin = 12 / Double(zoomScale)
        ctx.setLineWidth(0.6 / zoomScale)
        ctx.setStrokeColor(c.faintBorder)
        for u in c.allUnits where u.rect.intersects(mapRect) && max(u.rect.width, u.rect.height) >= faintMin {
            ctx.addPath(path(u))
        }
        ctx.strokePath()
        ctx.setLineWidth(0.8 / zoomScale)
        ctx.setStrokeColor(c.unitBorder)
        for u in c.units where visible(u.item.rect) {
            ctx.addPath(path(u.item))
        }
        ctx.strokePath()
        ctx.setLineWidth(1.2 / zoomScale)
        ctx.setStrokeColor(c.border)
        for r in c.regions where visible(r.rect) {
            ctx.addPath(path(r))
        }
        if let country = c.country, country.rect.intersects(mapRect) { ctx.addPath(path(country)) }
        ctx.strokePath()
    }

    private func fill(_ u: AtlasMapContent.Unit, _ ctx: CGContext) {
        switch u.fill {
        case .color(let rgb):
            ctx.setFillColor(CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.95))
            ctx.addPath(path(u.item))
            ctx.fillPath(using: .evenOdd)
        case .flag(let iso2, let box):
            drawFlag(content.flags[iso2], clip: path(u.item), box: box, ctx)
        }
    }

    private func drawFlag(_ img: CGImage?, clip: CGPath, box: AtlasBox, _ ctx: CGContext) {
        guard let img else {
            ctx.setFillColor(CGColor(srgbRed: 0.3, green: 0.7, blue: 0.4, alpha: 0.9))
            ctx.addPath(clip)
            ctx.fillPath(using: .evenOdd)
            return
        }
        let nw = MKMapPoint(CLLocationCoordinate2D(latitude: box.north, longitude: min(box.west, 180)))
        let se = MKMapPoint(CLLocationCoordinate2D(latitude: box.south, longitude: box.east > 180 ? box.east - 360 : box.east))
        var r = rect(for: MKMapRect(x: nw.x, y: nw.y, width: max(se.x - nw.x, 1), height: max(se.y - nw.y, 1)))
        if box.east > 180 { r.size.width += rect(for: MKMapRect(x: 0, y: 0, width: MKMapSize.world.width, height: 1)).width }
        ctx.saveGState()
        ctx.addPath(clip)
        ctx.clip(using: .evenOdd)
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
    }

    private func path(_ item: AtlasMapContent.Item) -> CGMutablePath {
        let p = CGMutablePath()
        for ring in item.rings where ring.count >= 3 {
            p.move(to: point(for: ring[0]))
            for m in ring.dropFirst() { p.addLine(to: point(for: m)) }
            p.closeSubpath()
        }
        return p
    }
}

/// The country map: MapKit's muted map (no points of interest) under the Atlas overlay, and the scratch layer.
struct AtlasCountryMap: UIViewRepresentable {
    let content: AtlasMapContent
    let scratchMode: Bool
    let reduceMotion: Bool
    let dark: Bool
    let onTap: (AtlasPoint) -> Void
    let target: (AtlasPoint) -> AtlasScratchTarget?
    let onScratched: (AtlasScratchTarget) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let v = MKMapView(frame: .zero)
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        v.preferredConfiguration = config
        v.delegate = context.coordinator
        v.showsUserLocation = false
        v.isRotateEnabled = false
        context.coordinator.install(on: v)
        update(context.coordinator)
        context.coordinator.show(content, in: v, first: true)
        return v
    }

    func updateUIView(_ v: MKMapView, context: Context) {
        update(context.coordinator)
        context.coordinator.show(content, in: v, first: false)
    }

    private func update(_ c: Coordinator) {
        c.onTap = onTap
        c.target = target
        c.onScratched = onScratched
        c.reduceMotion = reduceMotion
        c.dark = dark
        c.setScratchMode(scratchMode)
    }

    static func dismantleUIView(_ v: MKMapView, coordinator: Coordinator) {
        coordinator.endSession()
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var onTap: ((AtlasPoint) -> Void)?
        var target: ((AtlasPoint) -> AtlasScratchTarget?)?
        var onScratched: ((AtlasScratchTarget) -> Void)?
        var reduceMotion = false
        var dark = false
        private weak var current: AtlasMapContent?
        private weak var map: MKMapView?
        private let tapGesture = UITapGestureRecognizer()
        private let scratchGesture = UIPanGestureRecognizer()
        private let moveGesture = UIPanGestureRecognizer()
        private var scratchMode = false
        private var session: AtlasScratchSession?

        func install(on v: MKMapView) {
            map = v
            tapGesture.addTarget(self, action: #selector(tap(_:)))
            v.addGestureRecognizer(tapGesture)
            scratchGesture.addTarget(self, action: #selector(scratch(_:)))
            scratchGesture.minimumNumberOfTouches = 1
            scratchGesture.maximumNumberOfTouches = 1
            scratchGesture.isEnabled = false
            scratchGesture.delegate = self
            v.addGestureRecognizer(scratchGesture)
            moveGesture.addTarget(self, action: #selector(move(_:)))
            moveGesture.minimumNumberOfTouches = 2
            moveGesture.maximumNumberOfTouches = 2
            moveGesture.isEnabled = false
            moveGesture.delegate = self
            v.addGestureRecognizer(moveGesture)
        }

        func show(_ content: AtlasMapContent, in v: MKMapView, first: Bool) {
            guard content !== current else { return }
            v.removeOverlays(v.overlays)
            v.addOverlay(content, level: .aboveRoads)
            current = content
            if first {
                v.setVisibleMapRect(content.focusRect, edgePadding: UIEdgeInsets(top: 90, left: 20, bottom: 30, right: 20),
                                    animated: false)
            }
        }

        /// Scratch mode: one finger scratches, two fingers move the map (pinch still zooms).
        func setScratchMode(_ on: Bool) {
            guard on != scratchMode, let v = map else { return }
            scratchMode = on
            v.isScrollEnabled = !on
            scratchGesture.isEnabled = on
            moveGesture.isEnabled = on
            tapGesture.isEnabled = !on
            if !on { endSession() }
        }

        func endSession() {
            session?.remove()
            session = nil
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            overlay is AtlasMapContent ? AtlasMapRenderer(overlay: overlay) : MKOverlayRenderer(overlay: overlay)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            session?.layout()
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            g === moveGesture || other === moveGesture
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? MKMapView else { return }
            let c = v.convert(g.location(in: v), toCoordinateFrom: v)
            onTap?(AtlasPoint(lon: c.longitude, lat: c.latitude))
        }

        @objc func move(_ g: UIPanGestureRecognizer) {
            guard let v = map, g.state == .changed else { return }
            let t = g.translation(in: v)
            g.setTranslation(.zero, in: v)
            let mid = CGPoint(x: v.bounds.midX - t.x, y: v.bounds.midY - t.y)
            v.setCenter(v.convert(mid, toCoordinateFrom: v), animated: false)
        }

        @objc func scratch(_ g: UIPanGestureRecognizer) {
            guard let v = map else { return }
            let p = g.location(in: v)
            switch g.state {
            case .began:
                let c = v.convert(p, toCoordinateFrom: v)
                let point = AtlasPoint(lon: c.longitude, lat: c.latitude)
                if let s = session, s.target.outline.contains(point) {
                    s.begin(at: p)
                } else if let t = target?(point) {
                    endSession()
                    guard let s = AtlasScratchSession(target: t, map: v, dark: dark, reduceMotion: reduceMotion) else { return }
                    s.onRevealed = { [weak self] t in self?.onScratched?(t) }
                    session = s
                    s.begin(at: p)
                }
            case .changed:
                session?.scratch(to: p)
            default:
                session?.end()
            }
        }
    }
}

/// One place being scratched by hand: over the map, the place's revealed fill and above it its coating, in a bitmap
/// erased where the coin passes (clipped to the place's outline: the bitmap is transparent outside it). Coverage is
/// counted with `AtlasScratchMask`; past the threshold the rest clears with a flourish and `onRevealed` marks the place.
@MainActor
final class AtlasScratchSession {
    let target: AtlasScratchTarget
    var onRevealed: ((AtlasScratchTarget) -> Void)?
    private weak var map: MKMapView?
    private let host = UIView()
    private let revealLayer = CALayer()
    private let coatLayer = CALayer()
    private let coating: CGContext
    private var mask: AtlasScratchMask
    private let rect: MKMapRect
    /// Bitmap pixels per map point.
    private let k: Double
    private let shape: CGPath
    private let fx = AtlasScratchFX()
    private let reduceMotion: Bool
    private var last: CGPoint?
    private var done = false
    private var rng = SystemRandomNumberGenerator()

    init?(target: AtlasScratchTarget, map: MKMapView, dark: Bool, reduceMotion: Bool) {
        let item = AtlasMapContent.item(target.outline)
        let scale = 900 / max(item.rect.width, item.rect.height, 1)
        let w = max(8, Int(item.rect.width * scale)), h = max(8, Int(item.rect.height * scale))
        let rings = item.rings.map { ring in
            ring.map { m in AtlasProjection.Pixel(x: (m.x - item.rect.minX) * scale, y: (m.y - item.rect.minY) * scale) }
        }
        let shape = CGMutablePath()
        for ring in rings where ring.count >= 3 {
            shape.addLines(between: ring.map { CGPoint(x: $0.x, y: $0.y) })
            shape.closeSubpath()
        }
        guard let coating = AtlasRevealDirector.coatingContext(width: w, height: h, shape: shape, dark: dark) else { return nil }
        self.target = target
        self.map = map
        self.reduceMotion = reduceMotion
        self.coating = coating
        self.shape = shape
        rect = item.rect
        k = scale
        mask = AtlasScratchMask(rings: rings, resolution: 72)
        coating.setBlendMode(.clear)
        coating.setLineCap(.round)
        coating.setLineJoin(.round)
        revealLayer.contents = Self.revealed(target.fill, shape: shape, width: w, height: h, rect: item.rect, k: scale,
                                             flags: (map.overlays.first as? AtlasMapContent)?.flags ?? [:])
        coatLayer.contents = coating.makeImage()
        host.isUserInteractionEnabled = false
        host.frame = map.bounds
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.layer.addSublayer(revealLayer)
        host.layer.addSublayer(coatLayer)
        map.addSubview(host)
        fx.dark = dark
        fx.attach(to: host)
        layout()
    }

    /// Keeps the layers on the place while the map moves or zooms.
    func layout() {
        guard let map else { return }
        let nw = map.convert(MKMapPoint(x: rect.minX, y: rect.minY).coordinate, toPointTo: host)
        let se = map.convert(MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate, toPointTo: host)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let f = CGRect(x: nw.x, y: nw.y, width: max(1, se.x - nw.x), height: max(1, se.y - nw.y))
        revealLayer.frame = f
        coatLayer.frame = f
        CATransaction.commit()
    }

    func begin(at p: CGPoint) {
        last = p
        scratch(to: p)
    }

    func scratch(to p: CGPoint) {
        guard !done, let map else { return }
        let from = last ?? p
        last = p
        fx.move(to: map.convert(p, to: host), scratching: true)
        // view points → bitmap pixels; the coin's radius (~18 pt) at this zoom
        let a = pixel(from), b = pixel(p)
        let pointsPerPixel = Double(coatLayer.frame.width) / Double(max(coating.width, 1))
        let radius = 18 / max(pointsPerPixel, 1e-6)
        coating.setLineWidth(radius * 2)
        coating.beginPath()
        coating.move(to: CGPoint(x: a.x, y: a.y))
        coating.addLine(to: CGPoint(x: b.x, y: b.y))
        coating.strokePath()
        for _ in 0..<2 {
            let ang = Double.random(in: 0..<(2 * .pi), using: &rng)
            let r = radius * Double.random(in: 0.8...1.15, using: &rng)
            let d = radius * Double.random(in: 0.15...0.35, using: &rng)
            coating.fillEllipse(in: CGRect(x: b.x + cos(ang) * r - d / 2, y: b.y + sin(ang) * r - d / 2, width: d, height: d))
        }
        coatLayer.contents = coating.makeImage()
        mask.scratch(from: a, to: b, radius: radius)
        if mask.isRevealed { reveal() }
    }

    func end() {
        last = nil
        fx.lift()
    }

    private func pixel(_ p: CGPoint) -> AtlasProjection.Pixel {
        guard let map else { return .init(x: 0, y: 0) }
        let f = coatLayer.frame
        let sx = Double(coating.width) / Double(max(f.width, 1)), sy = Double(coating.height) / Double(max(f.height, 1))
        let q = map.convert(p, to: host)
        return AtlasProjection.Pixel(x: Double(q.x - f.minX) * sx, y: Double(q.y - f.minY) * sy)
    }

    /// Past the threshold: the rest of the coating clears with a flourish, the place is marked.
    private func reveal() {
        guard !done else { return }
        done = true
        fx.lift()
        let f = coatLayer.frame
        var t = CGAffineTransform(translationX: f.minX, y: f.minY)
            .scaledBy(x: f.width / CGFloat(coating.width), y: f.height / CGFloat(coating.height))
        if let onScreen = shape.copy(using: &t) {
            fx.flourish(shape: onScreen, in: host.layer, reduceMotion: reduceMotion)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0.3 : 0.45)
        coatLayer.opacity = 0
        CATransaction.commit()
        onRevealed?(target)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1900))
            self?.remove()
        }
    }

    func remove() {
        fx.detach()
        host.removeFromSuperview()
    }

    /// What is under the coating: the place's fill (green or flag) clipped to its outline.
    private static func revealed(_ fill: AtlasPaint.Fill, shape: CGPath, width: Int, height: Int, rect: MKMapRect, k: Double,
                                 flags: [String: CGImage]) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.addPath(shape)
        ctx.clip(using: .evenOdd)
        switch fill {
        case .color(let c):
            ctx.setFillColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 0.95))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        case .flag(let iso2, let box):
            let nw = MKMapPoint(CLLocationCoordinate2D(latitude: box.north, longitude: min(box.west, 180)))
            let se = MKMapPoint(CLLocationCoordinate2D(latitude: box.south, longitude: min(box.east, 180)))
            let r = CGRect(x: (nw.x - rect.minX) * k, y: (nw.y - rect.minY) * k, width: max(1, (se.x - nw.x) * k),
                           height: max(1, (se.y - nw.y) * k))
            if let img = flags[iso2] {
                ctx.translateBy(x: r.minX, y: r.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
            } else {
                ctx.setFillColor(CGColor(srgbRed: 0.3, green: 0.7, blue: 0.4, alpha: 0.95))
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        return ctx.makeImage()
    }
}
