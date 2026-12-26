import CoreText
import NowfrogCore
import SwiftUI
import UIKit
import WidgetKit
import XCTest

// Draws every widget kind in every size and theme, in Light and Dark Mode (and the tinted Home Screen for a few),
// with long made-up content, into PNG contact sheets: one per kind and appearance, a row per theme. Written to
// $PREVIEW_OUT (the workflow passes TEST_RUNNER_PREVIEW_OUT), else the temporary directory.
//
// Outside WidgetKit the views read `widgetPreview` for the family, rendering mode and content margins; the system's
// container background is drawn by `ThemedWidget`, the rounded corners here. The tinted mode is emulated the way the
// system draws it: every pixel in white at its own opacity, over a wallpaper.
//
// Sizes are an iPhone 13's (390 × 844 pt screen); the iOS 27 extra-large portrait page is estimated from the grid
// (six rows of the large widget's pitch).

final class WidgetPreviewSheets: XCTestCase {
    static let sizes: [String: CGSize] = [
        "small": CGSize(width: 158, height: 158), "medium": CGSize(width: 338, height: 158),
        "large": CGSize(width: 338, height: 354), "xl": CGSize(width: 338, height: 550),
        "rect": CGSize(width: 158, height: 72), "circle": CGSize(width: 72, height: 72), "inline": CGSize(width: 240, height: 22),
    ]

    static let scale: CGFloat = 1.5

    nonisolated var out: URL {
        let env = ProcessInfo.processInfo.environment["PREVIEW_OUT"]
        let url = env.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("widget-previews")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The bundled fonts and the made-up pictures (before every sheet: tests run in any order).
    @MainActor private func prepare() {
        PreviewData.registerFonts()
        // the art sheets' "disk" variant draws real files (`WidgetContainer.imagesDirectoryOverride`)
        if WidgetImageFile.previewImages == nil, WidgetContainer.imagesDirectoryOverride == nil {
            WidgetImageFile.previewImages = PreviewData.images()
        }
    }

    // MARK: Sheets

    @MainActor func testHomeKinds() throws {
        let today = PreviewData.today()
        try sheet("today", families: HomeFamilies.all) { theme in
            var e = today
            e.theme = theme
            return TodayWidgetView(entry: e)
        }
        for kind in HomeKind.allCases {
            try sheet("kind-" + kind.rawValue, families: kind.families) { theme in
                var e = today
                e.theme = theme
                return KindWidgetView(kind: kind, entry: e)
            }
        }
    }

    @MainActor func testNewKinds() throws {
        for kind in NewKind.allCases {
            try sheet("new-" + kind.rawValue, families: kind.families) { theme in
                var e = PreviewData.new()
                e.theme = theme
                return Group {
                    if kind.isLock { NewLockView(kind: kind, entry: e) } else { NewHomeView(kind: kind, entry: e) }
                }
            }
        }
    }

    @MainActor func testLockScreen() throws {
        let today = PreviewData.today()
        try sheet("lock-upnext", families: [.accessoryRectangular, .accessoryCircular, .accessoryInline]) { theme in
            var e = today
            e.theme = theme
            return LockWidgetView(entry: e)
        }
    }

    /// The music widgets (MusicWidgets.swift), Home and Lock Screen.
    @MainActor func testMusicKinds() throws {
        for kind in MusicKind.allCases {
            try sheet("music-" + kind.rawValue, families: kind.families) { theme in
                var e = MusicPreviewData.entry()
                e.theme = theme
                return MusicWidgetView(kind: kind, entry: e)
            }
        }
        try sheet("tinted-music-playlists", families: MusicKind.playlists.families, schemes: [.dark], mode: .accented) { theme in
            var e = MusicPreviewData.entry()
            e.theme = theme
            return MusicWidgetView(kind: .playlists, entry: e)
        }
    }

    /// The Home Screen's tinted and clear modes, for the kinds with buttons and pictures.
    @MainActor func testTinted() throws {
        let today = PreviewData.today()
        try sheet("tinted-today", families: HomeFamilies.all, schemes: [.dark], mode: .accented) { theme in
            var e = today
            e.theme = theme
            return TodayWidgetView(entry: e)
        }
        for kind in [NewKind.tapCounters, .nowPlaying, .wheel] {
            try sheet("tinted-new-" + kind.rawValue, families: kind.families, schemes: [.dark], mode: .accented) { theme in
                var e = PreviewData.new()
                e.theme = theme
                return NewHomeView(kind: kind, entry: e)
            }
        }
    }

    /// The widgets of the "covers vanish" report, in the Terminal theme (and Classic): the Play widget with a game, the
    /// backlog wheel and the Playlists widget. "disk": the pictures as JPEG files in a folder, read through the
    /// phone's own path (`WidgetImageFile`: the header, the memory check, ImageIO's downsampling); "missing": the
    /// files gone (title tiles, the symbol on its own line).
    @MainActor func testArt() throws {
        prepare()
        let themes: [WidgetThemeID] = [.terminal, .classic]
        let saved = WidgetImageFile.previewImages
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widget-art-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, image) in PreviewData.images().merging(ArtPreviewData.images(), uniquingKeysWith: { a, _ in a }) {
            try XCTUnwrap(image.jpegData(compressionQuality: 0.85)).write(to: folder.appendingPathComponent(name))
        }
        defer {
            WidgetImageFile.previewImages = saved
            WidgetContainer.imagesDirectoryOverride = nil
            try? FileManager.default.removeItem(at: folder)
        }
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("widget-art-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        for (variant, directory) in [("disk", folder), ("missing", empty)] {
            WidgetImageFile.previewImages = nil
            WidgetImageFile.purge()
            WidgetContainer.imagesDirectoryOverride = directory
            // the real path finds every picture of the report on disk, and none in the empty folder
            for name in ArtPreviewData.gameNames + ArtPreviewData.movieNames + ["rockstar.jpg"] {
                XCTAssertEqual(WidgetImageFile.isAvailable(name), variant == "disk", name)
                XCTAssertEqual(WidgetImageFile.load(name, fill: CGSize(width: 60, height: 90), scale: 3) != nil,
                               variant == "disk", name)
            }
            try sheet("art-play-" + variant, families: [.systemSmall, .systemMedium], schemes: [.dark], themes: themes) { theme in
                var e = ArtPreviewData.today()
                e.theme = theme
                return KindWidgetView(kind: .play, entry: e)
            }
            try sheet("art-today-" + variant, families: [.systemSmall], schemes: [.dark], themes: themes) { theme in
                var e = ArtPreviewData.today()
                e.theme = theme
                return TodayWidgetView(entry: e)
            }
            try sheet("art-wheel-" + variant, families: [.systemLarge, .systemMedium], schemes: [.dark], themes: themes) { theme in
                var e = ArtPreviewData.wheel()
                e.theme = theme
                return NewHomeView(kind: .wheel, entry: e)
            }
            try sheet("art-playlists-" + variant, families: MusicKind.playlists.families, schemes: [.dark], themes: themes) { theme in
                var e = ArtPreviewData.playlists()
                e.theme = theme
                return MusicWidgetView(kind: .playlists, entry: e)
            }
        }
        try? FileManager.default.removeItem(at: empty)
    }

    // MARK: Drawing

    /// PNGs per appearance, a row per theme (five themes a sheet), a column per family.
    @MainActor private func sheet<V: View>(_ name: String, families: [WidgetFamily], schemes: [ColorScheme] = [.light, .dark],
                                mode: WidgetRenderingMode = .fullColor, themes: [WidgetThemeID] = WidgetThemeID.allCases,
                                _ make: @escaping (WidgetThemeID) -> V) throws {
        prepare()
        let chunks = stride(from: 0, to: themes.count, by: 5).map { Array(themes[$0..<min($0 + 5, themes.count)]) }
        for scheme in schemes {
            for (index, chunk) in chunks.enumerated() {
                let page = VStack(alignment: .leading, spacing: 18) {
                    Text("\(name) · \(scheme == .dark ? "Dark" : "Light") Mode\(mode == .fullColor ? "" : " · tinted") · \(index + 1)/\(chunks.count)")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(scheme == .dark ? .white : .black)
                    ForEach(chunk, id: \.self) { theme in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(WidgetThemes.info(theme).name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(scheme == .dark ? Color.white.opacity(0.7) : Color.black.opacity(0.6))
                            HStack(alignment: .top, spacing: 18) {
                                ForEach(Array(families.enumerated()), id: \.offset) { pair in
                                    self.tile(make(theme), family: pair.element, scheme: scheme, mode: mode)
                                }
                            }
                        }
                    }
                }
                .padding(24)
                .background(wallpaper(scheme))
                .environment(\.colorScheme, scheme)

                let file = out.appendingPathComponent("\(name)-\(scheme == .dark ? "dark" : "light")-\(index + 1).png")
                guard let png = Self.png(page) else {
                    XCTFail("\(file.lastPathComponent) did not render")
                    continue
                }
                try png.write(to: file)
                print("wrote \(file.path)")
            }
        }
    }

    /// The view as an 8-bit sRGB PNG (the renderer may hand back a wide-colour image the PNG encoder refuses).
    @MainActor private static func png<V: View>(_ view: V) -> Data? {
        // the first renders of a run can come back blank (all black) while images load: try again
        var image: CGImage?
        for _ in 0..<3 {
            let renderer = ImageRenderer(content: view)
            renderer.scale = scale
            image = renderer.cgImage
            if let image, !isBlank(image) { break }
        }
        guard let cg = image else { return nil }
        let size = CGSize(width: cg.width, height: cg.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
            ctx.cgContext.translateBy(x: 0, y: size.height)
            ctx.cgContext.scaleBy(x: 1, y: -1)
            ctx.cgContext.draw(cg, in: CGRect(origin: .zero, size: size))
        }
    }

    /// Every pixel black (a sheet always has its wallpaper).
    private static func isBlank(_ image: CGImage) -> Bool {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return !pixels.enumerated().contains { $0.offset % 4 != 3 && $0.element > 2 }
    }

    @MainActor private func size(_ f: WidgetFamily) -> CGSize {
        switch f {
        case .systemSmall: return Self.sizes["small"]!
        case .systemMedium: return Self.sizes["medium"]!
        case .systemLarge: return Self.sizes["large"]!
        case .accessoryRectangular: return Self.sizes["rect"]!
        case .accessoryCircular: return Self.sizes["circle"]!
        case .accessoryInline: return Self.sizes["inline"]!
        default: return Self.sizes["xl"]!
        }
    }

    @MainActor private func isAccessory(_ f: WidgetFamily) -> Bool {
        f == .accessoryRectangular || f == .accessoryCircular || f == .accessoryInline
    }

    @MainActor @ViewBuilder
    private func tile<V: View>(_ view: V, family: WidgetFamily, scheme: ColorScheme, mode: WidgetRenderingMode) -> some View {
        let s = size(family)
        let accessory = isAccessory(family)
        let corner = CGFloat(accessory ? (family == .accessoryCircular ? 36 : 10) : WidgetInsets.cornerRadius(family.insetFamily))
        let margins = accessory ? EdgeInsets() : EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let content = view
            .environment(\.widgetPreview, WidgetPreviewContext(family: family,
                                                                renderingMode: accessory ? .vibrant : mode, margins: margins))
            .environment(\.colorScheme, scheme)
            .frame(width: s.width, height: s.height)
            .containerShape(shape)
        Group {
            if accessory || mode != .fullColor {
                // the system draws these by alpha, in white (tinted, clear and the Lock Screen)
                ZStack {
                    shape.fill(Color.white.opacity(accessory ? 0.12 : 0.18))
                    Color.white.mask { content }
                }
            } else {
                content
            }
        }
        .frame(width: s.width, height: s.height)
        .clipShape(shape)
    }

    @MainActor private func wallpaper(_ scheme: ColorScheme) -> some View {
        LinearGradient(colors: scheme == .dark ? [Color(red: 0.08, green: 0.1, blue: 0.16), Color(red: 0.2, green: 0.12, blue: 0.22)]
                                              : [Color(red: 0.78, green: 0.86, blue: 0.95), Color(red: 0.95, green: 0.84, blue: 0.8)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
