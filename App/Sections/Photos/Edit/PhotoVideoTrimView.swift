import SwiftUI
import UIKit
import AVFoundation
import NowfrogCore

/// Trim a video like Photos: the video on top, below it a strip of frames with yellow handles at the start and end
/// (at least 0.5 s apart) and a playhead; playback loops inside the range. The file is never cut: Done returns the
/// range (nil when it is the whole video).
struct PhotoVideoTrimView: View {
    let url: URL
    let initialTrim: PhotoVideoTrim?
    let onDone: (PhotoVideoTrim?) -> Void
    let onCancel: () -> Void

    @State private var player: AVPlayer?
    @State private var duration: Double = 0
    @State private var start: Double = 0
    @State private var end: Double = 0
    @State private var playhead: Double = 0
    @State private var playing = false
    @State private var frames: [UIImage] = []
    @State private var failed = false
    /// The handle being dragged and its time when the drag began.
    @State private var dragStart: (left: Bool, time: Double)?
    @State private var scrubbing = false

    private static let minLength = 0.5
    private static let frameCount = 10
    private let handleWidth: CGFloat = 20

    init(url: URL, trim: PhotoVideoTrim?, onDone: @escaping (PhotoVideoTrim?) -> Void, onCancel: @escaping () -> Void) {
        self.url = url
        self.initialTrim = trim
        self.onDone = onDone
        self.onCancel = onCancel
    }

    private var isWhole: Bool { start <= 0.05 && end >= duration - 0.05 }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                topBar
                ZStack {
                    if let player {
                        PhotoTrimPlayerView(player: player)
                            .contentShape(Rectangle())
                            .onTapGesture { togglePlay() }
                    } else if failed {
                        Text("The video could not be opened.")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.7))
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack {
                    Text(Self.time(start)).monospacedDigit()
                    Spacer()
                    Text(Self.time(max(0, end - start))).monospacedDigit().foregroundStyle(.white)
                    Spacer()
                    Text(Self.time(end)).monospacedDigit()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.horizontal, 20)
                HStack(spacing: 12) {
                    Button(action: togglePlay) {
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 48, height: 56)
                    }
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                    .accessibilityLabel(playing ? "Pause" : "Play")
                    trimBar
                        .frame(height: 56)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .disabled(duration <= 0)
            }
        }
        .environment(\.colorScheme, .dark)
        .task { await load() }
        .task(id: playing) { await loop() }
        .onDisappear { player?.pause() }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                player?.pause()
                onCancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Cancel")
            Spacer(minLength: 0)
            Text("Trim")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .glassEffect(.regular, in: .capsule)
            Spacer(minLength: 0)
            if duration > 0, !isWhole {
                Button("Revert") {
                    start = 0
                    end = duration
                    seek(0)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(height: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            Button {
                player?.pause()
                onDone(duration <= 0 || isWhole ? nil : PhotoVideoTrim(start: start, end: end))
            } label: {
                Image(systemName: "checkmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
            }
            .glassEffect(.regular.tint(.yellow).interactive(), in: .circle)
            .accessibilityLabel("Done")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    // MARK: Trim bar

    private var trimBar: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let inner = max(1, geo.size.width - 2 * handleWidth)
            let x: (Double) -> CGFloat = { t in
                handleWidth + (duration > 0 ? CGFloat(t / duration) * inner : 0)
            }
            let xs = x(start), xe = x(end)
            ZStack(alignment: .topLeading) {
                // Frames.
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { i in
                        Image(uiImage: frames[i])
                            .resizable()
                            .scaledToFill()
                            .frame(width: inner / CGFloat(max(frames.count, 1)), height: h - 8)
                            .clipped()
                    }
                }
                .frame(width: inner, height: h - 8, alignment: .leading)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .offset(x: handleWidth, y: 4)
                .contentShape(Rectangle())
                .gesture(scrub(inner: inner))
                // Outside the range dimmed.
                Rectangle().fill(Color.black.opacity(0.6))
                    .frame(width: max(0, xs - handleWidth), height: h - 8)
                    .offset(x: handleWidth, y: 4)
                    .allowsHitTesting(false)
                Rectangle().fill(Color.black.opacity(0.6))
                    .frame(width: max(0, handleWidth + inner - xe), height: h - 8)
                    .offset(x: xe, y: 4)
                    .allowsHitTesting(false)
                // The yellow frame: top and bottom borders, handles with chevrons.
                Rectangle().fill(Color.yellow)
                    .frame(width: max(0, xe - xs), height: 3)
                    .offset(x: xs, y: 0)
                    .allowsHitTesting(false)
                Rectangle().fill(Color.yellow)
                    .frame(width: max(0, xe - xs), height: 3)
                    .offset(x: xs, y: h - 3)
                    .allowsHitTesting(false)
                handle(left: true, height: h)
                    .offset(x: xs - handleWidth, y: 0)
                    .gesture(handleDrag(left: true, inner: inner))
                handle(left: false, height: h)
                    .offset(x: xe, y: 0)
                    .gesture(handleDrag(left: false, inner: inner))
                // Playhead.
                if duration > 0 {
                    Capsule().fill(Color.white)
                        .frame(width: 4, height: h + 6)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .offset(x: x(min(max(playhead, start), end)) - 2, y: -3)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func handle(left: Bool, height: CGFloat) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: left ? 6 : 0, bottomLeadingRadius: left ? 6 : 0,
                               bottomTrailingRadius: left ? 0 : 6, topTrailingRadius: left ? 0 : 6)
            .fill(Color.yellow)
            .frame(width: handleWidth, height: height)
            .overlay {
                Image(systemName: left ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.black.opacity(0.7))
            }
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(left ? "Start" : "End")
            .accessibilityValue(Self.time(left ? start : end))
            .accessibilityAdjustableAction { dir in
                let delta = dir == .increment ? 0.5 : -0.5
                if left {
                    start = min(max(start + delta, 0), end - Self.minLength)
                    seek(start)
                } else {
                    end = max(min(end + delta, duration), start + Self.minLength)
                    seek(end)
                }
            }
    }

    private func handleDrag(left: Bool, inner: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { g in
                if dragStart == nil {
                    dragStart = (left, left ? start : end)
                    player?.pause()
                }
                guard let d = dragStart, duration > 0 else { return }
                let t = d.time + Double(g.translation.width / inner) * duration
                if left {
                    start = min(max(t, 0), max(0, end - Self.minLength))
                    seek(start)
                } else {
                    end = max(min(t, duration), min(duration, start + Self.minLength))
                    seek(end)
                }
            }
            .onEnded { _ in
                dragStart = nil
                seek(start)
                if playing { player?.play() }
            }
    }

    private func scrub(inner: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                guard duration > 0 else { return }
                if !scrubbing {
                    scrubbing = true
                    player?.pause()
                }
                let t = Double(g.location.x / inner) * duration
                seek(min(max(t, start), end))
            }
            .onEnded { _ in
                scrubbing = false
                if playing { player?.play() }
            }
    }

    // MARK: Playback

    private func togglePlay() {
        guard let player else { return }
        if playing {
            player.pause()
            playing = false
        } else {
            if playhead < start || playhead >= end - 0.05 { seek(start) }
            player.play()
            playing = true
        }
    }

    private func seek(_ t: Double) {
        playhead = t
        player?.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// While playing: follow the playhead and loop inside the range.
    private func loop() async {
        guard playing else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
            guard let player, dragStart == nil, !scrubbing else { continue }
            let t = player.currentTime().seconds
            if t.isFinite { playhead = t }
            if t >= end - 0.03 || player.timeControlStatus == .paused {
                seek(start)
                player.play()
            }
        }
    }

    private func load() async {
        guard player == nil else { return }
        guard let d = await Self.duration(url), d > 0 else {
            failed = true
            return
        }
        duration = d
        start = min(max(initialTrim?.start ?? 0, 0), d)
        end = min(max(initialTrim?.end ?? d, start), d)
        if end - start < Self.minLength {
            start = 0
            end = d
        }
        let p = AVPlayer(url: url)
        p.actionAtItemEnd = .pause
        player = p
        seek(start)
        let cgs = await Self.thumbnails(url: url, duration: d, count: Self.frameCount)
        frames = cgs.map { UIImage(cgImage: $0) }
    }

    nonisolated private static func duration(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let d = try? await asset.load(.duration) else { return nil }
        let s = d.seconds
        return s.isFinite ? s : nil
    }

    /// `count` frames evenly spaced, small, decoded off the main thread.
    nonisolated private static func thumbnails(url: URL, duration: Double, count: Int) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        var out: [CGImage] = []
        for i in 0..<count {
            let t = duration * (Double(i) + 0.5) / Double(count)
            if let cg = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image {
                out.append(cg)
            } else if let last = out.last {
                out.append(last)
            }
        }
        return out
    }

    private static func time(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let total = Int(s.rounded(.down))
        let tenths = Int(((s - Double(total)) * 10).rounded(.down))
        return String(format: "%d:%02d.%d", total / 60, total % 60, tenths)
    }
}

/// An AVPlayerLayer showing the player (no system controls).
private struct PhotoTrimPlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PhotoTrimPlayerLayerView {
        let v = PhotoTrimPlayerLayerView()
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ v: PhotoTrimPlayerLayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

private final class PhotoTrimPlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    // swiftlint:disable:next force_cast
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
