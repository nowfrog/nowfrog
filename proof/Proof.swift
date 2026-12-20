import SwiftUI
import UIKit

// The real Duplicates screen over a stand-in model.
public struct PhotoFace: Codable, Hashable, Sendable { public var c: Int }
public struct PhotoEntry: Identifiable, Hashable, Sendable {
    public var id: String; var aspect: Double; var city: String?; var faces: [PhotoFace] = []
    func takenDate() -> Date? { Date(timeIntervalSince1970: 1_714_557_600) }
}
@MainActor @Observable final class AppEnvironment { let photos = PhotosModel() }
@MainActor @Observable final class PhotosModel {
    var library = PhotoLibraryState(favorites: ["b2"])
    var photos: [PhotoEntry] = []
    var byID: [String: Int] = [:]
    let raw = [["a1", "a2"], ["b1", "b2", "b3"], ["c1", "c2", "c3", "c4", "c5"]]
    var similar: [PhotoSimilarGroup] { PhotoSimilarGroup.groups(raw, library: library) { byID[$0] != nil } }
    init() {
        for (g, ids) in raw.enumerated() { for id in ids { byID[id] = photos.count; photos.append(PhotoEntry(id: id, aspect: g == 1 ? 1.33 : 0.75, city: g == 0 ? "Taormina" : nil)) } }
    }
    func photo(_ id: String) -> PhotoEntry? { byID[id].map { photos[$0] } }
    func isFavorite(_ id: String) -> Bool { library.isFavorite(id) }
    func keepSimilar(_ ids: [String]) async { library.keepSimilar(ids) }
    func inherit(_ d: [String], by k: String, from b: PhotoLibraryState) async { library.inherit(d, by: k, from: b) }
}
@MainActor @Observable final class PhotoPresenter {
    var namespace: Namespace.ID?
    func open(_ i: [Int], at: Int, photos: [PhotoEntry]) {}
}
struct PhotoThumb: View {
    let entry: PhotoEntry
    var body: some View { ZStack { Color(hue: Double(abs(entry.id.hashValue % 100)) / 100, saturation: 0.5, brightness: 0.8); Text(entry.id).font(.largeTitle) } }
}
struct PhotoToast: View { var body: some View { EmptyView() } }
extension View {
    func photoViewerHost() -> some View { self }
    @ViewBuilder func photoZoomSource(_ id: String, _ ns: Namespace.ID?) -> some View { if let ns { matchedTransitionSource(id: id, in: ns) } else { self } }
    func photoDeleteFlow(_ r: Binding<[String]?>, confirms: Bool, working: Binding<Bool>, onDeleted: @escaping ([String]) -> Void) -> some View { self }
}
@main struct ProofApp: App {
    @State private var env = AppEnvironment()
    var body: some Scene {
        WindowGroup {
            NavigationStack { PhotoDuplicatesScreen() }.environment(env)
                .task {
                    print("PROOF up groups=\(env.photos.similar.map(\.best))"); fflush(stdout)
                    try? await Task.sleep(for: .seconds(60)); await env.photos.keepSimilar(["a1", "a2"])
                    print("PROOF kept groups=\(env.photos.similar.count)"); fflush(stdout)
                    try? await Task.sleep(for: .seconds(60)); print("PROOF done"); fflush(stdout)
                }
        }
    }
}
