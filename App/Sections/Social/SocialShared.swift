import SwiftUI
import SafariServices
import UIKit
import NowfrogCore

/// "Send to Social queue": a draft for the default BufferBuddy channel, saved offline-first and sent with the queue.
/// Not logged in, or no channel known yet: the text is copied for a draft instead.
struct BufferBuddySocialQueueSink: SocialQueueSink {
    let fallback = PasteboardSocialQueueSink()

    func enqueue(_ item: SocialQueueItem) async throws -> SocialQueueOutcome {
        guard let env = await SocialStores.env(), await env.isLoggedIn(.bufferbuddy) else { return try await fallback.enqueue(item) }
        let stores = SocialStores.shared
        await stores.store.load()
        let state = await stores.store.snapshot().state
        guard let input = SocialQueueRouting.draft(for: item, state: state) else { return try await fallback.enqueue(item) }
        try await stores.perform(.create(input))
        return .queued
    }
}

/// The clipboard fallback of "Send to Social queue".
struct PasteboardSocialQueueSink: SocialQueueSink {
    func enqueue(_ item: SocialQueueItem) async throws -> SocialQueueOutcome {
        let text = item.composedText
        await MainActor.run { UIPasteboard.general.string = text }
        return .copied
    }
}

/// A web page in Safari's in-app view (reader mode available).
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        return SFSafariViewController(url: url, configuration: config)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// Wraps a URL so it can drive `.sheet(item:)`.
struct SafariTarget: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// A short message at the bottom of a Social screen.
struct SocialBanner: ViewModifier {
    @Binding var text: String?

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let text {
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { self.text = nil }
                    }
            }
        }
        .animation(.snappy, value: text)
    }
}

extension View {
    func socialBanner(_ text: Binding<String?>) -> some View { modifier(SocialBanner(text: text)) }
}

/// Sends an item to the Social queue and returns the line to show.
@MainActor
enum SocialQueueAction {
    static func send(_ item: SocialQueueItem, env: AppEnvironment) async -> String {
        do {
            switch try await env.socialQueue.enqueue(item) {
            case .queued: return "Added to the Social queue"
            case .copied: return "Copied for the Social queue"
            }
        } catch {
            return AppEnvironment.describe(error)
        }
    }
}
