import SwiftUI
import UIKit
import NowfrogCore

/// What a preview shows: everything, everything but the markup (the Markup tab draws it live), or only the geometry
/// before the crop (the Crop tab draws the crop rectangle over it; light, colour and filter are kept).
enum PhotoEditPreviewKind: Sendable, Hashable {
    case full, noMarkup, uncropped
}

/// The editor's live preview: the source downscaled once (≤ 1600 px for previews, ≤ 240 px for the filter strip),
/// renders made off the main thread one at a time (requests made meanwhile collapse into the newest), so a slider
/// drag never queues work and the image shown is always the last one finished.
@MainActor
@Observable
final class PhotoEditSession {
    nonisolated static let previewPixel: CGFloat = 1600

    let source: UIImage
    private(set) var base: CGImage?
    private(set) var small: CGImage?
    /// The newest finished render and what it shows.
    private(set) var image: UIImage?
    private(set) var imageKind: PhotoEditPreviewKind = .full
    /// Filter strip thumbnails by `PhotoFilterPreset.rawValue` ("original" for none).
    private(set) var filterThumbs: [String: UIImage] = [:]

    struct Job: Sendable, Equatable {
        var recipe: PhotoEditRecipe
        var turn: Int
        var kind: PhotoEditPreviewKind
    }

    @ObservationIgnored private var pending: Job?
    @ObservationIgnored private var requested: Job?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var thumbsKey: Job?
    @ObservationIgnored private var thumbsTask: Task<Void, Never>?

    init(source: UIImage) {
        self.source = source
    }

    /// The source as a CGImage, downscaled off the main thread (once).
    func prepare() async {
        guard base == nil else { return }
        guard let cg = Self.cgImage(source) else { return }
        let px = Self.previewPixel
        let scaled = await Task.detached(priority: .userInitiated) { () -> (CGImage?, CGImage?) in
            let b = PhotoEditRenderer.render(PhotoEditRecipe(), turn: 0, image: cg, maxPixel: px)
            let s = PhotoEditRenderer.render(PhotoEditRecipe(), turn: 0, image: b ?? cg, maxPixel: 240)
            return (b, s)
        }.value
        base = scaled.0 ?? cg
        small = scaled.1 ?? base
        if pending != nil, worker == nil { startWorker() }
    }

    /// An upright CGImage of the UIImage (redrawn when it carries an orientation or has no bitmap).
    private static func cgImage(_ img: UIImage) -> CGImage? {
        if img.imageOrientation == .up, let cg = img.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat()
        format.scale = img.scale
        return UIGraphicsImageRenderer(size: img.size, format: format).image { _ in img.draw(at: .zero) }.cgImage
    }

    /// Renders `recipe` (shown when done; a newer request replaces one not yet started).
    func request(_ recipe: PhotoEditRecipe, turn: Int, kind: PhotoEditPreviewKind) {
        var r = recipe
        switch kind {
        case .full: break
        case .noMarkup: r.markup = nil
        case .uncropped:
            r.markup = nil
            r.crop = nil
        }
        // Bookkeeping never changes pixels.
        r.place = nil
        r.rotations = []
        r.aspect = nil
        let job = Job(recipe: r, turn: PhotoEdit.normalized(turn), kind: kind)
        guard job != requested else { return }
        requested = job
        pending = job
        if worker == nil, base != nil { startWorker() }
    }

    private func startWorker() {
        worker = Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        // A short debounce: a slider moving fast sends many requests, only the newest is rendered.
        try? await Task.sleep(for: .milliseconds(30))
        while let job = pending, let base {
            pending = nil
            let cg = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                PhotoEditRenderer.render(job.recipe, turn: job.turn, image: base, maxPixel: nil)
            }.value
            if let cg {
                image = UIImage(cgImage: cg)
                imageKind = job.kind
            }
        }
        worker = nil
    }

    /// The filter strip: the photo as edited (without filter and markup) under each filter, rendered small, once per
    /// change of the rest of the edit.
    func makeFilterThumbs(_ recipe: PhotoEditRecipe, turn: Int) {
        guard let small else { return }
        var r = recipe
        r.filter = nil
        r.filterAmount = 1
        r.markup = nil
        r.place = nil
        r.rotations = []
        r.aspect = nil
        let key = Job(recipe: r, turn: PhotoEdit.normalized(turn), kind: .noMarkup)
        guard key != thumbsKey else { return }
        thumbsKey = key
        thumbsTask?.cancel()
        thumbsTask = Task { [weak self] in
            let out = await Task.detached(priority: .utility) { () -> [(PhotoFilterPreset?, CGImage)] in
                guard let edited = PhotoEditRenderer.render(key.recipe, turn: key.turn, image: small, maxPixel: 200) else { return [] }
                return PhotoEditRenderer.filterThumbnails(edited)
            }.value
            guard let self, !Task.isCancelled else { return }
            var d: [String: UIImage] = [:]
            for (p, cg) in out { d[p?.rawValue ?? "original"] = UIImage(cgImage: cg) }
            self.filterThumbs = d
        }
    }
}

/// Layout helpers shared by the editor's panes.
enum PhotoEditGeometry {
    /// `size` fitted (aspect kept) and centred in `bounds`.
    static func fit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let s = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
}
