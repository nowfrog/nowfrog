import MapKit
import SwiftUI
import UIKit
import NowfrogCore

/// One country: a map with its region borders and the visited units in the current style; tap a unit for its photos.
struct AtlasCountryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @AppStorage("atlas.style") private var style: AtlasStyle = .green
    let countryID: String
    let year: Int?
    @State private var unit: AtlasUnitRoute?
    @State private var showList = false
    @State private var content: AtlasMapContent?

    private var model: AtlasModel { env.atlas }

    var body: some View {
        Group {
            if let file = model.file, let country = file.country(countryID), let outlines = model.outlines {
                let stats = AtlasStats.compute(file, year: year)
                let row = stats.countries.first { $0.id == countryID }
                ZStack(alignment: .top) {
                    if let content {
                        AtlasCountryMap(content: content, onTap: { p in
                            if let id = outlines.unit(at: p), id.hasPrefix(countryID + "."),
                               stats.visitedUnits.contains(id) { unit = AtlasUnitRoute(id: id) }
                        })
                        .ignoresSafeArea(edges: .bottom)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    header(country, row)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
                .task(id: "\(style.rawValue)|\(scheme == .dark)|\(year ?? 0)|\(file.generated ?? "")") {
                    if style == .flags { await model.loadFlags([country.iso2]) }
                    let paint = AtlasPaint(file: file, year: year, style: style, dark: scheme == .dark)
                    content = AtlasMapContent.make(country: country, outlines: outlines, paint: paint, flags: model.flags)
                }
                .navigationTitle(country.name)
            } else {
                ContentUnavailableView("Not Found", systemImage: "globe")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { showList = true } label: { Label("Places", systemImage: "list.bullet") }
        }
        .navigationDestination(item: $unit) { u in AtlasUnitView(unitID: u.id, year: year) }
        .navigationDestination(isPresented: $showList) { AtlasListView(year: year, countryID: countryID) }
    }

    private func header(_ c: AtlasCountry, _ row: AtlasStats.Country?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let row {
                Text("\(row.headline) · \(row.regions) / \(row.totalRegions) \(row.regionLabel)")
                    .font(.headline)
                if let first = row.firstDay, let last = row.lastDay {
                    Text(first == last ? AtlasFormat.day(first) : "\(AtlasFormat.day(first)) – \(AtlasFormat.day(last))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(year.map { "No photos here in \(String($0))" } ?? "Not explored yet").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

// MARK: - Map content (immutable, drawn on MapKit's tile threads)

/// Everything the overlay renderer draws, in map points: region borders and the visited units with their fills.
final class AtlasMapContent: NSObject, MKOverlay, @unchecked Sendable {
    struct Item {
        let rect: MKMapRect
        let rings: [[MKMapPoint]]
    }

    struct Unit {
        let item: Item
        let fill: AtlasPaint.Fill
    }

    let regions: [Item]
    let units: [Unit]
    let flags: [String: CGImage]
    let border: CGColor
    let unitBorder: CGColor
    let boundingMapRect: MKMapRect
    let focusRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(regions: [Item], units: [Unit], flags: [String: CGImage], border: CGColor, unitBorder: CGColor,
         bounds: MKMapRect, focus: MKMapRect) {
        self.regions = regions
        self.units = units
        self.flags = flags
        self.border = border
        self.unitBorder = unitBorder
        boundingMapRect = bounds
        focusRect = focus
        coordinate = MKMapPoint(x: bounds.midX, y: bounds.midY).coordinate
    }

    @MainActor static func make(country: AtlasCountry, outlines: AtlasOutlines, paint: AtlasPaint,
                                flags: [String: UIImage]) -> AtlasMapContent {
        let prefix = country.id + "."
        let regions = outlines.regions.filter { $0.id.hasPrefix(prefix) }.map(item)
        var units: [Unit] = []
        for o in outlines.units where o.id.hasPrefix(prefix) {
            if let fill = paint.unitFill(o.id) { units.append(Unit(item: item(o), fill: fill)) }
        }
        let all = regions.map(\.rect) + units.map(\.item.rect)
        let bounds = all.reduce(MKMapRect.null) { $0.union($1) }
        var focus = units.map(\.item.rect).reduce(MKMapRect.null) { $0.union($1) }
        if focus.isNull { focus = bounds }
        let pad = max(focus.width, focus.height) * 0.35 + 20_000
        focus = focus.insetBy(dx: -pad, dy: -pad)
        let images = flags.compactMapValues(\.cgImage)
        let b = paint.border
        return AtlasMapContent(regions: regions, units: units, flags: images,
                               border: CGColor(srgbRed: b.r, green: b.g, blue: b.b, alpha: 0.9),
                               unitBorder: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: paint.dark ? 0.25 : 0.55),
                               bounds: bounds.isNull ? MKMapRect.world : bounds, focus: focus.isNull ? .world : focus)
    }

    private static func item(_ o: AtlasOutline) -> Item {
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

        var flagPaths: [String: (CGMutablePath, AtlasBox)] = [:]
        for u in c.units where visible(u.item.rect) {
            let path = self.path(u.item)
            switch u.fill {
            case .color(let rgb):
                ctx.setFillColor(CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.82))
                ctx.addPath(path)
                ctx.fillPath(using: .evenOdd)
            case .flag(let iso2, let box):
                let e = flagPaths[iso2] ?? (CGMutablePath(), box)
                e.0.addPath(path)
                flagPaths[iso2] = e
            }
        }
        for (iso2, (clip, box)) in flagPaths {
            guard let img = c.flags[iso2] else {
                ctx.setFillColor(CGColor(srgbRed: 0.3, green: 0.7, blue: 0.4, alpha: 0.8))
                ctx.addPath(clip)
                ctx.fillPath(using: .evenOdd)
                continue
            }
            let nw = MKMapPoint(CLLocationCoordinate2D(latitude: box.north, longitude: min(box.west, 180)))
            let se = MKMapPoint(CLLocationCoordinate2D(latitude: box.south, longitude: box.east > 180 ? box.east - 360 : box.east))
            var r = rect(for: MKMapRect(x: nw.x, y: nw.y, width: max(se.x - nw.x, 1), height: max(se.y - nw.y, 1)))
            if box.east > 180 { r.size.width += rect(for: MKMapRect(x: 0, y: 0, width: MKMapSize.world.width, height: 1)).width }
            ctx.saveGState()
            ctx.addPath(clip)
            ctx.clip(using: .evenOdd)
            ctx.setAlpha(0.92)
            ctx.translateBy(x: r.minX, y: r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
            ctx.restoreGState()
        }
        // unit outlines, then region borders on top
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
        ctx.strokePath()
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

/// The country map: MapKit's muted map (no points of interest) under the Atlas overlay.
struct AtlasCountryMap: UIViewRepresentable {
    let content: AtlasMapContent
    let onTap: (AtlasPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let v = MKMapView(frame: .zero)
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        v.preferredConfiguration = config
        v.delegate = context.coordinator
        v.showsUserLocation = false
        v.isRotateEnabled = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        v.addGestureRecognizer(tap)
        context.coordinator.onTap = onTap
        context.coordinator.show(content, in: v, first: true)
        return v
    }

    func updateUIView(_ v: MKMapView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.show(content, in: v, first: false)
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var onTap: ((AtlasPoint) -> Void)?
        private weak var current: AtlasMapContent?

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

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            overlay is AtlasMapContent ? AtlasMapRenderer(overlay: overlay) : MKOverlayRenderer(overlay: overlay)
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? MKMapView else { return }
            let c = v.convert(g.location(in: v), toCoordinateFrom: v)
            onTap?(AtlasPoint(lon: c.longitude, lat: c.latitude))
        }
    }
}
