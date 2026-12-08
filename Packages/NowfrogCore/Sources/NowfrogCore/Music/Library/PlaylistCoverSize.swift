/// Playlist photos are saved square, at most 1024 px a side, at scale 1 (a 12 MP photo would otherwise be ~330 MB
/// decoded at screen scale).
public enum PlaylistCoverSize {
    public static let maxSide = 1024
    public static func pixelSide(width: Double, height: Double) -> Int {
        max(1, min(maxSide, Int(min(width, height).rounded(.down))))
    }
}
