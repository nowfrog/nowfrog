import AppIntents
import SwiftUI
import NowfrogCore

/// The recording panel: starts as soon as it appears, live waveform and clock, pause/resume, stop (save) or discard.
/// It cannot be swiped away while recording; leaving the app keeps the recording going.
struct VoiceMemoRecordingSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDiscard = false
    @State private var saving = false

    var body: some View {
        let model = env.voiceMemos
        let recorder = model.recorder
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text(VoiceMemoNaming.defaultTitle(existing: model.snapshot.memos.map(\.title)))
                    .font(.headline)
                Text(model.recordingFolder ?? "All Recordings")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)

            VoiceMemoLiveWaveform(levels: recorder.levels)
                .padding(.horizontal)
                .opacity(recorder.phase == .paused ? 0.45 : 1)

            Text(VoiceMemoFormat.recording(recorder.elapsed))
                .font(.system(size: 44, weight: .light, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
                .accessibilityLabel("Recorded \(VoiceMemoFormat.duration(recorder.elapsed))")

            if let message = recorder.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            if !recorder.isActive && !saving && recorder.message != nil {
                Button("Close") { dismiss() }
                    .buttonStyle(.bordered)
            }

            HStack(spacing: 44) {
                Button {
                    confirmDiscard = true
                } label: {
                    Image(systemName: "trash")
                        .font(.title2)
                        .frame(width: 56, height: 56)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .accessibilityLabel("Discard")
                .disabled(!recorder.isActive || saving)

                Button {
                    stop()
                } label: {
                    ZStack {
                        Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 4).frame(width: 78, height: 78)
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.red).frame(width: 30, height: 30)
                    }
                }
                .accessibilityLabel("Stop and save")
                .disabled(!recorder.isActive || saving)

                Button {
                    if recorder.phase == .paused { recorder.resume() } else { recorder.pause() }
                } label: {
                    Image(systemName: recorder.phase == .paused ? "mic.fill" : "pause.fill")
                        .font(.title2)
                        .foregroundStyle(recorder.phase == .paused ? Color.red : Color.primary)
                        .frame(width: 56, height: 56)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .accessibilityLabel(recorder.phase == .paused ? "Resume" : "Pause")
                .disabled(!recorder.isActive || saving)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .sensoryFeedback(.start, trigger: recorder.phase == .recording)
        .interactiveDismissDisabled(recorder.isActive)
        .task {
            if !model.recorder.isActive { await model.startRecording() }
        }
        .onDisappear {
            // Dismissed some other way while recording: keep what was recorded rather than lose it.
            if model.recorder.isActive { Task { await model.finishRecording() } }
        }
        .confirmationDialog("Discard this recording?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                model.cancelRecording()
                dismiss()
            }
        }
    }

    private func stop() {
        saving = true
        Task {
            await env.voiceMemos.finishRecording()
            saving = false
            dismiss()
        }
    }
}

// MARK: Presenting it from anywhere

/// Asks the app to start a recording (Siri, Shortcuts, the Action button). The open app picks it up at once; a
/// launch picks it up when the shell appears.
@MainActor @Observable
final class VoiceMemoLaunch {
    static let shared = VoiceMemoLaunch()
    private(set) var requests = 0
    func request() { requests += 1 }
}

private struct VoiceMemoRecorderPresenter: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @State private var handled = 0

    func body(content: Content) -> some View {
        @Bindable var model = env.voiceMemos
        content
            .sheet(isPresented: $model.showRecorder) {
                VoiceMemoRecordingSheet()
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.hidden)
            }
            .onChange(of: VoiceMemoLaunch.shared.requests) { _, n in take(n) }
            .onAppear { take(VoiceMemoLaunch.shared.requests) }
    }

    private func take(_ n: Int) {
        guard n > handled else { return }
        handled = n
        // the Spotifrog world is a full-screen cover: the sheet could not appear over it
        env.showMusic = false
        env.showSettings = false
        env.voiceMemos.requestRecording()
    }
}

extension View {
    /// The recording sheet, presented from the root so every entry point shares it.
    func voiceMemoRecorder() -> some View { modifier(VoiceMemoRecorderPresenter()) }
}

// MARK: Siri and Shortcuts

/// "Record a voice memo in nowfrog": opens the app on a new recording (also for the Action button).
struct RecordVoiceMemoIntent: AppIntent {
    static var title: LocalizedStringResource { "Record Voice Memo" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription { IntentDescription("Opens nowfrog and starts a new voice memo.") }
    static var openAppWhenRun: Bool { true }

    @MainActor
    func perform() async throws -> some IntentResult {
        VoiceMemoLaunch.shared.request()
        return .result()
    }
}
