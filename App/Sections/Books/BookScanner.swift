import SwiftUI
import VisionKit
import NowfrogCore

/// The barcode scanner (VisionKit replaces the web app's zbar-wasm): the first EAN that reads as an ISBN
/// (978/979…, or any valid ISBN-10/13) is returned.
struct BookScannerSheet: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var manual = ""

    private var supported: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        NavigationStack {
            Group {
                if supported {
                    BookBarcodeScanner(found: found)
                        .ignoresSafeArea(edges: .bottom)
                        .overlay(alignment: .bottom) {
                            Text("Point the camera at the barcode on the back cover.")
                                .font(.subheadline)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .glassEffect(.regular, in: .capsule)
                                .padding(.bottom, 30)
                        }
                } else {
                    Form {
                        Section {
                            Text("The camera is not available. Type the ISBN instead.")
                                .foregroundStyle(.secondary)
                            TextField("ISBN", text: $manual)
                                .keyboardType(.numbersAndPunctuation)
                                .onSubmit(useManual)
                            Button("Look Up", action: useManual)
                                .disabled(ISBN.normalize(manual).isEmpty)
                        }
                    }
                }
            }
            .navigationTitle("Scan Barcode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func useManual() {
        let n = ISBN.normalize(manual)
        guard !n.isEmpty else { return }
        found(n)
    }
}

struct BookBarcodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce, .code128])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        if !controller.isScanning { try? controller.startScanning() }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false

        init(found: @escaping (String) -> Void) {
            self.found = found
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems { check(item) }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            check(item)
        }

        private func check(_ item: RecognizedItem) {
            guard !done, case .barcode(let code) = item, let value = code.payloadStringValue else { return }
            let n = ISBN.normalize(value)
            // Price add-ons and shop codes are not ISBNs; an EAN-13 that starts 978/979 always is.
            guard ISBN.isValid(n) || (n.count == 13 && (n.hasPrefix("978") || n.hasPrefix("979"))) else { return }
            done = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            found(n)
        }
    }
}
