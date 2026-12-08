import SwiftUI
import PhotosUI
import ImageIO
import NowfrogCore

/// The owner's picture: the profile photo, else the initials on the tint colour, else a person symbol.
struct ProfileAvatarView: View {
    let size: CGFloat
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        Group {
            if let photo = env.profile.photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
            } else if let initials = env.profile.profile?.initials {
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.tint)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }
}

/// Image helpers for the profile photo: upright, memory-friendly sources for the crop screen and the final JPEG.
enum ProfilePhotoRender {
    /// Longest side of the image shown in the crop screen (the saved photo is at most `ProfilePhotoStore.maxSide`).
    static let workingMaxSide = 2048

    static func pixelSize(_ image: UIImage) -> ProfilePhotoStore.Size {
        if let cg = image.cgImage { return .init(width: cg.width, height: cg.height) }
        return .init(width: Int(image.size.width * image.scale), height: Int(image.size.height * image.scale))
    }

    /// Picked file data (HEIC, JPEG, PNG…), decoded upright and downsampled without loading the full image.
    static func working(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: workingMaxSide] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// A camera photo redrawn upright (camera images carry an orientation flag) at scale 1, at most `workingMaxSide`.
    static func working(from image: UIImage) -> UIImage {
        let w = image.size.width * image.scale, h = image.size.height * image.scale
        let fit = ProfilePhotoStore.fitted(.init(width: Int(w), height: Int(h)), maxSide: workingMaxSide)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: fit.width, height: fit.height)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func jpeg(_ image: UIImage, size: ProfilePhotoStore.Size) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        return UIGraphicsImageRenderer(size: rect.size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            image.draw(in: rect)
        }
    }
}

/// Settings › Profile › Photo: choose from the library, take one with the camera, crop it to a circle, remove it.
struct ProfilePhotoSection: View {
    @Environment(AppEnvironment.self) private var env
    @State private var pickerItem: PhotosPickerItem?
    @State private var flow: Flow?
    @State private var loading = false

    enum Flow: Identifiable {
        case camera
        case crop(UIImage, UUID)

        var id: String {
            switch self {
            case .camera: return "camera"
            case .crop(_, let id): return id.uuidString
            }
        }
    }

    var body: some View {
        Section {
            HStack(spacing: 16) {
                ProfileAvatarView(size: 72)
                    .overlay {
                        if loading { ProgressView() }
                    }
                VStack(alignment: .leading, spacing: 10) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label("Choose Photo", systemImage: "photo.on.rectangle")
                    }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { flow = .camera } label: { Label("Take Photo", systemImage: "camera") }
                    }
                    if env.profile.profile?.photo != nil {
                        Button(role: .destructive) {
                            env.profile.removePhoto()
                        } label: {
                            Label("Remove Photo", systemImage: "trash")
                        }
                    }
                }
                .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Photo")
        } footer: {
            Text("Shown on the profile button at the top of each tab. Saved in Files › nowfrog › Profile and backed up with your other files.")
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            load(item)
        }
        .fullScreenCover(item: $flow) { step in
            switch step {
            case .camera:
                BookCameraPicker { image in
                    if let image {
                        flow = .crop(ProfilePhotoRender.working(from: image), UUID())
                    } else {
                        flow = nil
                    }
                }
                .ignoresSafeArea()
            case .crop(let image, _):
                ProfilePhotoCropView(image: image, onCancel: { flow = nil }, onDone: { cropped in
                    flow = nil
                    env.profile.setPhoto(cropped)
                })
            }
        }
    }

    private func load(_ item: PhotosPickerItem) {
        loading = true
        Task {
            defer { loading = false }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = ProfilePhotoRender.working(from: data) else { return }
            flow = .crop(image, UUID())
        }
    }
}

/// Square pan-and-zoom crop with a circular guide. `image` must be upright at scale 1 (see `ProfilePhotoRender.working`).
struct ProfilePhotoCropView: View {
    let image: UIImage
    let onCancel: () -> Void
    let onDone: (UIImage) -> Void

    @State private var side: CGFloat = 300
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private static let maxZoom: CGFloat = 6

    private var pixels: CGSize {
        let s = ProfilePhotoRender.pixelSize(image)
        return CGSize(width: max(1, s.width), height: max(1, s.height))
    }

    /// Screen points per image pixel at the current zoom (zoom 1 fills the square).
    private var pointsPerPixel: CGFloat { side / min(pixels.width, pixels.height) * zoom }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .frame(width: pixels.width * pointsPerPixel, height: pixels.height * pointsPerPixel)
                            .offset(offset)
                    }
                    .clipped()
                guide
            }
            .contentShape(.rect)
            .gesture(dragGesture.simultaneously(with: magnifyGesture))
            .onGeometryChange(for: CGFloat.self) { proxy in
                max(100, min(proxy.size.width, proxy.size.height) - 32)
            } action: { newSide in
                side = newSide
                offset = clamped(offset)
                lastOffset = offset
            }
            .navigationTitle("Move and Scale")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Choose") { onDone(cropped()) }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var guide: some View {
        ZStack {
            Rectangle()
                .fill(.black.opacity(0.55))
                .mask {
                    Rectangle()
                        .overlay {
                            Circle()
                                .frame(width: side, height: side)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
            Circle()
                .stroke(.white.opacity(0.85), lineWidth: 1)
                .frame(width: side, height: side)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let moved = CGSize(width: lastOffset.width + value.translation.width,
                                   height: lastOffset.height + value.translation.height)
                offset = clamped(moved)
            }
            .onEnded { _ in lastOffset = offset }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(max(lastZoom * value.magnification, 1), Self.maxZoom)
                offset = clamped(offset)
            }
            .onEnded { _ in
                lastZoom = zoom
                lastOffset = offset
            }
    }

    /// Keeps the image covering the whole square.
    private func clamped(_ o: CGSize) -> CGSize {
        let maxX = max(0, (pixels.width * pointsPerPixel - side) / 2)
        let maxY = max(0, (pixels.height * pointsPerPixel - side) / 2)
        return CGSize(width: min(max(o.width, -maxX), maxX), height: min(max(o.height, -maxY), maxY))
    }

    /// The square under the circle, in image pixels.
    private func cropped() -> UIImage {
        guard let cg = image.cgImage else { return image }
        let scale = pointsPerPixel
        let cropSide = side / scale
        let x = pixels.width / 2 - offset.width / scale - cropSide / 2
        let y = pixels.height / 2 - offset.height / scale - cropSide / 2
        let rect = CGRect(x: x, y: y, width: cropSide, height: cropSide).integral
            .intersection(CGRect(origin: .zero, size: pixels))
        guard !rect.isEmpty, let piece = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: piece)
    }
}
