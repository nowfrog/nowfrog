import SwiftUI
import UIKit
import NowfrogCore

/// The Wrapped paintings decoded ahead of time, off the main thread (`byPreparingForDisplay`), so a story page never
/// shows a blank frame while its image decodes: the first page is ready before the story is presented, the neighbours
/// of the page on screen while it plays. A few at a time (each is ~8 MB decoded), the least recently used go first.
@MainActor @Observable
final class WrappedPaintingCache {
    static let shared = WrappedPaintingCache()

    /// Decoded paintings by asset name (observed: a page redraws when its painting becomes ready).
    private var images: [String: UIImage] = [:]
    /// Asset names with no image in the bundle (the page shows its colours alone).
    private(set) var missing: Set<String> = []
    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private var loading: [String: Task<UIImage?, Never>] = [:]

    /// The current page, its two neighbours and one spare (the archive's cover).
    static let capacity = 4

    /// The decoded painting, if ready.
    func image(_ asset: String) -> UIImage? { images[asset] }

    func isMissing(_ asset: String) -> Bool { missing.contains(asset) }

    /// Decodes `assets` in order (those not ready yet); returns once all are ready.
    func prepare(_ assets: [String]) async {
        for asset in assets { _ = await load(asset) }
        trim(keeping: assets)
    }

    /// `prepare` without waiting.
    func preload(_ assets: [String]) {
        Task { await prepare(assets) }
    }

    private func load(_ asset: String) async -> UIImage? {
        if let image = images[asset] {
            touch(asset)
            return image
        }
        if missing.contains(asset) { return nil }
        if let task = loading[asset] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let raw = UIImage(named: asset) else { return nil }
            return await raw.byPreparingForDisplay() ?? raw
        }
        loading[asset] = task
        let image = await task.value
        loading[asset] = nil
        if let image {
            images[asset] = image
            touch(asset)
        } else {
            missing.insert(asset)
        }
        return image
    }

    private func touch(_ asset: String) {
        recent.removeAll { $0 == asset }
        recent.append(asset)
    }

    /// Drops the least recently used beyond `capacity`, never one of `keeping`.
    private func trim(keeping: [String]) {
        let keep = Set(keeping)
        while recent.count > max(Self.capacity, keep.count), let victim = recent.first(where: { !keep.contains($0) }) {
            recent.removeAll { $0 == victim }
            images[victim] = nil
        }
    }
}

extension WrappedStorySession {
    /// The paintings of the pages kept ready around `index` (current, next, previous).
    func paintingAssets(around index: Int) -> [String] {
        WrappedStoryMotion.preload(index: index, count: pages.count).map { theme.painting(for: pages[$0]).asset }
    }
}
