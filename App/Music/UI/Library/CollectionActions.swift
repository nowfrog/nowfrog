import NowfrogCore
import SwiftUI

/// "Export" submenu of a collection (SF `collectionActions.ts` exportCollection): the tracks shown on the page, in
/// their order, as CSV, M3U or JSON in the iOS share sheet.
struct CollectionExportMenu: View {
    let name: String
    let tracks: [Track]
    let ui: MusicUI

    var body: some View {
        Menu {
            ForEach(MusicExport.Format.allCases, id: \.self) { format in
                Button(format.rawValue.uppercased()) { Self.share(name, tracks, format, toast: ui.toast) }
            }
        } label: {
            Label(SFText.t("common.export"), systemImage: "square.and.arrow.up")
        }
    }

    @MainActor
    static func share(_ name: String, _ tracks: [Track], _ format: MusicExport.Format, toast: ToastCenter) {
        MusicShare.share(MusicExport.fileName(name, format), MusicExport.contents(name, tracks, format), toast: toast)
    }
}

/// The ⋯ toolbar menu of the Liked and album pages (SF `liked.tsx`, `album/[id].tsx`): Start Radio and Export.
struct CollectionMoreMenu: View {
    let ui: MusicUI
    let radioId: String
    let title: String
    let tracks: [Track]
    var exportable = true
    var label = SFText.t("common.moreActions")

    var body: some View {
        Menu {
            Button {
                ui.discovery.startRadio(.tracks(id: radioId, title: title, tracks: tracks))
            } label: { Label(SFText.t("common.startRadio"), systemImage: "dot.radiowaves.left.and.right") }
            if exportable { CollectionExportMenu(name: title, tracks: tracks, ui: ui) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(label)
    }
}
