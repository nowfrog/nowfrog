import NowfrogCore
import SceneKit
import UIKit
import XCTest

// The Atlas globe drawn the way the app draws it (App/Sections/Atlas: the same SceneKit sphere, surface shader,
// atmosphere rim and starry sky), with made-up shapes only: a few rectangles and a ring for countries, never real
// borders or places. Checks that the shaders compile (a broken shader modifier leaves the sphere undrawn) and writes
// PNGs to look at: the world, a zoomed detail level, Light and Dark Mode.

final class AtlasPreviewSheets: XCTestCase {
    nonisolated var out: URL {
        let env = ProcessInfo.processInfo.environment["PREVIEW_OUT"]
        let url = env.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("widget-previews")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let size = CGSize(width: 390, height: 640)

    private static func box(_ id: String, _ w: Double, _ s: Double, _ e: Double, _ n: Double, name: String) -> AtlasOutline {
        let ring = [AtlasPoint(lon: w, lat: s), AtlasPoint(lon: e, lat: s), AtlasPoint(lon: e, lat: n),
                    AtlasPoint(lon: w, lat: n), AtlasPoint(lon: w, lat: s)]
        return AtlasOutline(id: id, box: AtlasBox(west: w, south: s, east: e, north: n), rings: [ring], name: name)
    }

    /// A made-up world: "home" around the camera's home, neighbours, and far lands.
    private static func world() -> (AtlasFile, AtlasOutlines) {
        let lands = [
            box("AAA", 6, 37, 18, 47, name: "Homeland"),
            box("BBB", -5, 42, 6, 51, name: "Westland"),
            box("CCC", 18, 40, 30, 50, name: "Eastland"),
            box("DDD", -10, 5, 40, 33, name: "Southland"),
            box("EEE", 60, 10, 140, 60, name: "Farland"),
            box("FFF", -120, 25, -70, 55, name: "Overland"),
        ]
        // regions and units of home: a grid
        var regions: [AtlasOutline] = [], units: [AtlasOutline] = []
        for i in 0..<3 {
            for j in 0..<2 {
                let w = 6 + Double(i) * 4, s = 37 + Double(j) * 5
                regions.append(box("AAA.R.\(i)\(j)", w, s, w + 4, s + 5, name: "Region \(i)\(j)"))
                for a in 0..<4 {
                    for b in 0..<5 {
                        let uw = w + Double(a), us = s + Double(b)
                        units.append(box("AAA.U.\(i)\(j)\(a)\(b)", uw, us, uw + 1, us + 1, name: "U"))
                    }
                }
            }
        }
        let visited = units.enumerated().filter { $0.offset % 3 == 0 }.map {
            AtlasUnit(id: $0.element.id, name: "Place \($0.offset)", c: "AAA", r: "AAA.R.00", photos: ["x"],
                      days: ["2024-05-0\(1 + $0.offset % 9)"])
        }
        let file = AtlasFile(countries: [
            AtlasCountry(id: "AAA", iso2: "", name: "Homeland", totalUnits: units.count, totalRegions: regions.count),
            AtlasCountry(id: "EEE", iso2: "", name: "Farland"),
        ], units: visited + [AtlasUnit(id: "EEE.U.1", name: "Far place", c: "EEE", photos: ["y"], days: ["2023-08-02"])])
        return (file, AtlasOutlines(world: lands, regions: regions, units: units))
    }

    @MainActor func testGlobe() throws {
        let (file, outlines) = Self.world()
        for dark in [false, true] {
            let paint = AtlasPaint(file: file, year: nil, style: .green, dark: dark)
            let texture = try XCTUnwrap(AtlasTextureRenderer.render(paint: paint, outlines: outlines, flags: [:],
                                                                    width: 2048, height: 1024))
            let controller = AtlasGlobeController()
            let view = controller.makeView()
            view.frame = CGRect(origin: .zero, size: Self.size)
            view.layoutIfNeeded()
            controller.viewDidLayout(Self.size)
            controller.set(dark: dark)
            controller.set(texture: UIImage(cgImage: texture.cg))
            controller.goHome(animated: false)
            try write(view, controller: controller, name: "atlas-globe-\(dark ? "dark" : "light")")

            // zoomed in: the detail level over the same sphere
            controller.fly(to: controller.framing(AtlasBox(west: 6, south: 37, east: 18, north: 47), fill: 0.8), duration: 0)
            let cam = controller.camera
            XCTAssertTrue(cam.wantsDetail, "the framing should be close enough for the detail level")
            if let box = cam.visibleBox() {
                let size = cam.detailSize(box, pixelsPerPoint: 2)
                let labels = outlines.world.map { AtlasMapLabel(text: $0.name ?? $0.id, point: $0.labelPoint, kind: .country, box: $0.mainBox) }
                    + outlines.regions.map { AtlasMapLabel(text: $0.name ?? $0.id, point: $0.labelPoint, kind: .region, box: $0.mainBox) }
                let extras = AtlasDetailExtras(units: outlines.units, regions: outlines.regions, labels: labels)
                let pointsPerDegree = cam.height / max(cam.visibleDegrees, 1e-6)
                let detail = try XCTUnwrap(AtlasTextureRenderer.renderDetail(
                    paint: paint, outlines: outlines, extras: extras, flags: [:], box: box, width: size.width,
                    height: size.height, pxPerPt: Double(size.height) / box.height / pointsPerDegree))
                controller.set(detail: UIImage(cgImage: detail.cg), box: box, animated: false)
            }
            try write(view, controller: controller, name: "atlas-detail-\(dark ? "dark" : "light")")
            controller.stopMotion()
        }
    }

    /// The globe over the sky, as a PNG; fails when the sphere did not draw (a shader that did not compile).
    @MainActor private func write(_ view: SCNView, controller: AtlasGlobeController, name: String) throws {
        let globe = view.snapshot()
        let centre = Self.pixel(globe, x: 0.5, y: 0.5)
        XCTAssertGreaterThan(centre.a, 0.9, "\(name): nothing drawn at the centre of the globe (shader not compiled?)")
        let sky = AtlasStarfieldView.still(size: Self.size)
        let image = UIGraphicsImageRenderer(size: Self.size).image { _ in
            sky.draw(in: CGRect(origin: .zero, size: Self.size))
            globe.draw(in: CGRect(origin: .zero, size: Self.size))
        }
        let file = out.appendingPathComponent("\(name).png")
        try XCTUnwrap(image.pngData()).write(to: file)
        print("wrote \(file.path)")
    }

    /// RGBA 0...1 of the pixel at a fraction of the image.
    private static func pixel(_ image: UIImage, x: Double, y: Double) -> (r: Double, g: Double, b: Double, a: Double) {
        guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return (0, 0, 0, 0) }
        var data = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (0, 0, 0, 0) }
        let px = Double(cg.width) * x, py = Double(cg.height) * (1 - y)
        ctx.draw(cg, in: CGRect(x: -px, y: -py, width: Double(cg.width), height: Double(cg.height)))
        return (Double(data[0]) / 255, Double(data[1]) / 255, Double(data[2]) / 255, Double(data[3]) / 255)
    }
}
