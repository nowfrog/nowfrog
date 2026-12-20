import AVFoundation
import SwiftUI
import UIKit

func say(_ s: String) { print("PROOF \(s)"); fflush(stdout) }
struct SmileMedia { let key: String }

/// Hands out broken assets the first `bad[key]` times, then the real video.
@MainActor final class SmileMediaLoader {
    var bad: [String: Int] = [:]; var calls: [String: Int] = [:]
    func asset(_ m: SmileMedia) async -> AVURLAsset? {
        calls[m.key, default: 0] += 1
        if let n = bad[m.key], n > 0 { bad[m.key] = n - 1; return AVURLAsset(url: URL(fileURLWithPath: "/nonexistent-\(m.key).mp4")) }
        return AVURLAsset(url: Bundle.main.url(forResource: "test", withExtension: "mp4")!)
    }
}

@main struct ProofApp: App { var body: some Scene { WindowGroup { Root() } } }

struct Layer: UIViewRepresentable {
    let player: AVPlayer
    final class V: UIView { override static var layerClass: AnyClass { AVPlayerLayer.self } }
    func makeUIView(context: Context) -> V { V() }
    func updateUIView(_ v: V, context: Context) { (v.layer as! AVPlayerLayer).player = player }
}

struct Root: View {
    @State private var p: SmileShortsPlayers?
    @State private var loader = SmileMediaLoader()
    @State private var current = "a"
    var body: some View {
        ZStack { Color.black; if let x = p?.players[current] { Layer(player: x) } }
            .task { await drive() }
    }
    func state(_ what: String) {
        let x = p?.players[current]
        say("\(what) | \(current) t=\(x?.currentTime().seconds ?? -1) rate=\(x?.rate ?? -1) ready=\(p?.ready.contains(current) ?? false) failed=\(p?.failed.contains(current) ?? false) buffering=\(p?.buffering ?? false) players=\(p?.players.keys.sorted() ?? []) playing=\(p?.players.filter { $0.value.rate > 0 }.keys.sorted() ?? []) loads=\(loader.calls[current] ?? 0)")
    }
    func go(_ key: String, _ window: [String]) async {
        current = key; p?.focus(key, paused: false); await p?.keep(window.map(SmileMedia.init)); p?.focus(key, paused: false)
    }
    func drive() async {
        func wait(_ s: Double) async { for _ in 0..<Int(s * 2) { p?.tick(); try? await Task.sleep(for: .milliseconds(500)) } }
        let x = SmileShortsPlayers(loader: loader); p = x
        loader.bad = ["b": 2, "c": 99]
        say("up"); await go("a", ["a", "b"]); await wait(8); state("1 first reel plays")
        await go("b", ["a", "b", "c"]); await wait(8); state("2 broken twice, then plays by itself")
        x.players["b"]?.pause(); await wait(3); state("3 paused by iOS: on again")
        let t = x.players["b"]?.currentTime().seconds ?? 0
        if let item = x.players["b"]?.currentItem { NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item) }
        await wait(6); state("4 connection broken at \(t): goes on from there")
        x.focus("b", paused: true); await wait(4); state("5 paused by the person: stays paused"); x.focus("b", paused: false); await wait(2); state("5b on again")
        await go("c", ["b", "c"]); await wait(12); state("6 never loads: reported")
        loader.bad["c"] = 0; x.forgetFailures("c"); await go("c", ["b", "c"]); await wait(6); state("7 a tap tries again")
        await go("a", ["a", "b"]); await go("b", ["a", "b", "d"]); await go("d", ["b", "d", "e"]); await wait(6); state("8 fast swipes: only the last one plays")
        x.releaseAll(); state("9 closed"); say("done"); try? await Task.sleep(for: .seconds(5)); exit(0)
    }
}
