import NowfrogCore
import UIKit

/// How a note stores a picture (Choose Photo, Take Photo, a pasted image, a photo Claude sent): at most 2048 px a
/// side at scale 1, JPEG 0.85, saved as `NotesStore.imageFileName`.
enum NoteImages {
    static let maxSide: CGFloat = 2048

    static func jpeg(_ image: UIImage) -> Data? {
        downscaled(image, max: maxSide).jpegData(compressionQuality: 0.85)
    }

    /// Untrusted bytes (a photo Claude sent): never `UIImage(data:)`. The size is checked on the header first
    /// (`StagedImage.check`, about 100 MP at most), then ImageIO's thumbnailer decodes it straight to at most
    /// `maxSide`, upright, and it is encoded as the editor's JPEG.
    static func jpeg(_ data: Data) -> Data? {
        StagedImage.jpeg(data, maxPixel: Int(maxSide), quality: 0.85)
    }

    static func downscaled(_ image: UIImage, max side: CGFloat) -> UIImage {
        let big = Swift.max(image.size.width, image.size.height)
        guard big > side else { return image }
        let s = side / big
        let size = CGSize(width: image.size.width * s, height: image.size.height * s)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// Claude's `notes.add_image`: the photo through the editor's pipeline, off the main thread.
struct NoteCommandImages: NoteImagePreparing {
    func prepare(_ data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) { NoteImages.jpeg(data) }.value
    }
}
