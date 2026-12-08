import AVKit
import SwiftUI
import UIKit

/// System AirPlay button (vendored from Spotifrog `AirPlayButtonView.swift`): AVRoutePickerView, white tint.
struct AirPlayButton: UIViewRepresentable {
    var tint: UIColor = .white
    var activeTint: UIColor?

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView(frame: .zero)
        picker.backgroundColor = .clear
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        picker.tintColor = tint
        picker.activeTintColor = activeTint   // nil: system colour for the active route
    }
}
