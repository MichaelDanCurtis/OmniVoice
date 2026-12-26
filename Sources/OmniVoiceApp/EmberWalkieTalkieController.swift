import AppKit
import AVFoundation
import Foundation
import OmniVoiceCore
import SwiftUI

/// Continuous hands-free back-and-forth voice loop with local Ember (`ember-engine :8780`, #7).
///
/// Flow:
/// Listening (VAD open mic) → Transcribing (active ASR) → Thinking (`EmberClient.sendMessage`)
/// → Speaking (`AVSpeechSynthesizer`, mic paused to avoid self-echo) → auto-reopen mic.
/// Say `"goodbye ember"` or click Stop at any time to exit cleanly.
@MainActor
final class EmberWalkieTalkieController: NSObject {
    private let audioCapture = AudioCaptureService()
    private let overlay = EmberWalkieTalkieOverlayWindow()
    private weak var attachedModel: AppModel?

    private(set) var session = EmberWalkieTalkieSession()
    private var isMicMuted = false
    private var isMicCapturing = false
    private var speechStartedAt: TimeInterval?
    private var lastVoiceAt: TimeInterval?
    private var ambientNoiseFloor: Float = 0.004
    private var vadMonitorTask: Task<Void, Never>?
    private var activeTurnTask: Task<Void, Never>?

    var isActive: Bool { session.isActive }
    var onTranscribeAudio: ((Data, [Float]) async throws -> TranscribeResult)?
    var onActiveStateChanged: ((Bool) -> Void)?

    override init() {
        super.init()
    }

    func attach(model: AppModel) {
        attachedModel = model
        overlay.onStop = { [weak self, weak model] in
            guard let self, let model else { return }
            self.stop(model: model)
        }
        overlay.onToggleMute = { [weak self] in
            self?.toggleMute()
        }
        overlay.onInterruptSpeech = { [weak self] in
            self?.interruptSpeechAndResumeListening()
        }
        overlay.onRetry = { [weak self] in
            self?.retryListening()
        }
    }

    func updateTheme(model: AppModel) {
        guard session.isActive else { return }
        overlay.updateTheme(model.activeTheme, appearanceMode: model.preferences.appearanceMode)
    }

    func start(model: AppModel, initialPrompt: String? = nil) async {
        attachedModel = model
        activeTurnTask?.cancel()
        activeTurnTask = nil
        stopListening()
        stopSpeaking()

        session = EmberWalkieTalkieSession(
            autoReopenMicAfterSpeech: true
        )
        session.start()
        isMicMuted = false
        onActiveStateChanged?(true)
        model.statusText = "Ember Walkie-Talkie active"
        overlay.show(
            session: session,
            isMuted: false,
            level: 0,
            theme: model.activeTheme,
            appearanceMode: model.preferences.appearanceMode
        )

        if let prompt = initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            await processUserTurn(prompt, model: model)
        } else {
            startListening(model: model)
        }
    }

    func stop(model: AppModel) {
        activeTurnTask?.cancel()
        activeTurnTask = nil
        stopListening()
        stopSpeaking()
        session.stop()
        isMicMuted = false
        onActiveStateChanged?(false)
        overlay.hide()
        model.statusText = "Ember Walkie-Talkie ended"
    }

    func shutdown() {
        activeTurnTask?.cancel()
        activeTurnTask = nil
        stopListening()
        stopSpeaking()
        session.stop()
        onActiveStateChanged?(false)
        overlay.hide()
    }

    func pauseForManualDictation() {
        guard session.isActive else { return }
        stopListening()
        stopSpeaking()
    }

    func resumeAfterManualDictation() {
        guard session.isActive, !isMicMuted, session.phase == .listening || session.phase == .idle,
              let model = attachedModel
        else { return }
        startListening(model: model)
    }

    private func toggleMute() {
        isMicMuted.toggle()
        if isMicMuted {
            stopListening()
        } else if session.isActive, session.phase != .speaking, session.phase != .thinking,
                  let model = attachedModel
        {
            startListening(model: model)
        }
        syncOverlay(level: 0)
    }

    private func interruptSpeechAndResumeListening() {
        guard session.isActive, let model = attachedModel else { return }
        stopSpeaking()
        session.beginListening()
        syncOverlay(level: 0)
        if !isMicMuted {
            startListening(model: model)
        }
    }

    // MARK: - Open-Mic VAD

    private func startListening(model: AppModel) {
        stopListening()
        guard session.isActive, !isMicMuted else { return }

        session.beginListening()
        speechStartedAt = nil
        lastVoiceAt = nil
        ambientNoiseFloor = model.activeMicVoiceProfile?.ambientNoiseRMS ?? 0.004

        audioCapture.onLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                self?.handleMicLevel(level)
            }
        }
        audioCapture.onPCMChunk = nil
        audioCapture.onPCM16Chunk = nil

        do {
            let gainBoost = model.activeMicVoiceProfile?.recommendedGainBoost ?? 1.0
            _ = try audioCapture.start(deviceUID: model.preferences.microphoneID, gainBoost: gainBoost)
            isMicCapturing = true
            syncOverlay(level: 0)
            startVADMonitorLoop(model: model)
        } catch {
            isMicCapturing = false
            session.fail("Mic unavailable: \(error.localizedDescription)")
            syncOverlay(level: 0)
        }
    }

    private func stopListening() {
        vadMonitorTask?.cancel()
        vadMonitorTask = nil
        speechStartedAt = nil
        lastVoiceAt = nil
        if isMicCapturing {
            audioCapture.onLevel = nil
            audioCapture.stop()
            isMicCapturing = false
        }
    }

    private func handleMicLevel(_ level: Float) {
        guard session.isActive, isMicCapturing, session.phase == .listening else { return }
        let now = Date.timeIntervalSinceReferenceDate

        let calibratedFloor = attachedModel?.activeMicVoiceProfile?.recommendedVADTrigger ?? Float(0.008)
        let triggerThreshold = max(calibratedFloor, min(Float(0.045), ambientNoiseFloor * 2.6))
        let holdThreshold = max(Float(0.0055), triggerThreshold * 0.72)
        let activeThreshold = speechStartedAt == nil ? triggerThreshold : holdThreshold

        if level >= activeThreshold {
            if speechStartedAt == nil {
                speechStartedAt = now
            }
            lastVoiceAt = now
        } else if speechStartedAt == nil {
            ambientNoiseFloor = ambientNoiseFloor * 0.92 + level * 0.08
        }
        // HUD view does not display raw level — avoid ~14 Hz whole-HUD SwiftUI redraws.
    }

    private func startVADMonitorLoop(model: AppModel) {
        vadMonitorTask?.cancel()
        vadMonitorTask = Task { @MainActor [weak self, weak model] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let self, let model,
                      self.session.isActive, self.isMicCapturing, self.session.phase == .listening else {
                    break
                }

                guard let start = self.speechStartedAt, let lastVoice = self.lastVoiceAt else {
                    self.audioCapture.trimToTrailingSeconds(0.55)
                    continue
                }

                let now = Date.timeIntervalSinceReferenceDate
                let silenceDuration = now - lastVoice
                let utteranceDuration = lastVoice - start

                let phrasing = model.preferences.nextGenVoice.speechPhrasing
                let limit = phrasing == .off ? 15.0 : 60.0
                if silenceDuration >= phrasing.endOfTurnSilence || (now - start) >= limit {
                    if utteranceDuration < 0.25 {
                        self.speechStartedAt = nil
                        self.lastVoiceAt = nil
                        self.audioCapture.trimToTrailingSeconds(0.35)
                        continue
                    }

                    // Detach turn finalization so stopping VAD never cancels transcription or Ember HTTP!
                    self.vadMonitorTask = nil
                    self.activeTurnTask?.cancel()
                    self.activeTurnTask = Task { @MainActor [weak self, weak model] in
                        guard let self, let model else { return }
                        await self.finalizeSpokenTurn(model: model)
                    }
                    return
                }
            }
        }
    }

    private func finalizeSpokenTurn(model: AppModel) async {
        defer { activeTurnTask = nil }
        speechStartedAt = nil
        lastVoiceAt = nil

        guard isMicCapturing else { return }
        audioCapture.onLevel = nil
        let capture = try? audioCapture.stopCapturingAudio()
        isMicCapturing = false

        guard let capture, !capture.wavData.isEmpty, let transcribe = onTranscribeAudio else {
            if session.isActive && !isMicMuted { startListening(model: model) }
            return
        }

        session.beginTranscribing()
        syncOverlay(level: 0)

        do {
            let transcript = try await transcribe(capture.wavData, capture.samples16kHz)
            guard !Task.isCancelled, session.isActive else { return }
            let cleaned = TextInsertionEdit.sanitizedInsertionText(transcript.text)
            guard !cleaned.isEmpty else {
                if session.isActive && !isMicMuted { startListening(model: model) }
                return
            }

            if let directive = EmberWalkieTalkieParser.parse(cleaned, isLoopActive: true) {
                switch directive {
                case .stop:
                    RecordingCuePlayer.shared.playStopCue(preferences: model.preferences)
                    stop(model: model)
                    return
                case .cancelSpeech:
                    interruptSpeechAndResumeListening()
                    return
                case .start(let prompt):
                    if let prompt, !prompt.isEmpty {
                        await processUserTurn(prompt, model: model)
                    } else if session.isActive && !isMicMuted {
                        startListening(model: model)
                    }
                    return
                }
            }

            let phrased = await model.preservePhrasing(cleaned, samples: capture.samples16kHz, transcript: transcript)
            guard !Task.isCancelled, session.isActive, !isMicMuted else { return }
            await processUserTurn(phrased, model: model)
        } catch is CancellationError {
            return
        } catch {
            session.fail(error.localizedDescription)
            syncOverlay(level: 0)
            try? await Task.sleep(for: .milliseconds(900))
            if session.isActive && !isMicMuted {
                startListening(model: model)
            }
        }
    }

    private func processUserTurn(_ userText: String, model: AppModel) async {
        session.beginThinking(userText: userText)
        syncOverlay(level: 0)

        do {
            let reply = try await EmberClient.sendMessage(
                prompt: userText,
                config: model.preferences.emberDelegation,
                apiToken: model.effectiveEmberAPIToken
            )
            guard !Task.isCancelled, session.isActive else { return }
            let cleanedReply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedReply.isEmpty else {
                if !isMicMuted { startListening(model: model) }
                return
            }

            session.beginSpeaking(emberReply: cleanedReply)
            syncOverlay(level: 0)

            if model.preferences.nextGenVoice.emberWalkieTalkieAutoSpeakEnabled {
                speak(cleanedReply)
            } else {
                session.finishSpeaking()
                syncOverlay(level: 0)
                if session.isActive && !isMicMuted {
                    startListening(model: model)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            let detail = error.localizedDescription
            session.fail("Ember unavailable: \(detail)")
            syncOverlay(level: 0)
            // Keep the full error visible so the user can read or copy it instead of
            // auto-wiping after 1.5 seconds. User can click Retry or End.
        }
    }

    func retryListening() {
        guard let model = attachedModel, session.isActive else { return }
        isMicMuted = false
        startListening(model: model)
    }

    // MARK: - Local TTS

    private func speak(_ text: String) {
        let model = attachedModel
        OmniVoiceSpeaker.shared.speak(
            text,
            engineClient: model?.engineClient,
            preferLfm3: model?.isLfm3AudioInstalled == true
        ) { [weak self] in
            guard let self, self.session.isActive, self.session.phase == .speaking else { return }
            self.session.finishSpeaking()
            self.syncOverlay(level: 0)
            if self.session.phase == .listening, !self.isMicMuted, let attached = self.attachedModel {
                self.startListening(model: attached)
            }
        }
    }

    private func stopSpeaking() {
        OmniVoiceSpeaker.shared.stopSpeaking()
    }

    private func syncOverlay(level: Float) {
        guard let model = attachedModel else { return }
        overlay.update(
            session: session,
            isMuted: isMicMuted,
            level: level,
            theme: model.activeTheme,
            appearanceMode: model.preferences.appearanceMode
        )
    }
}

// MARK: - Floating Omni Glass Walkie-Talkie HUD

@MainActor
private final class EmberWalkieTalkieOverlayWindow {
    private var panel: NSPanel?
    private let state = EmberWalkieTalkieHUDState()

    var onStop: (() -> Void)?
    var onToggleMute: (() -> Void)?
    var onInterruptSpeech: (() -> Void)?
    var onRetry: (() -> Void)?

    func show(
        session: EmberWalkieTalkieSession,
        isMuted: Bool,
        level: Float,
        theme: OmniVoiceTheme,
        appearanceMode: AppAppearanceMode
    ) {
        update(session: session, isMuted: isMuted, level: level, theme: theme, appearanceMode: appearanceMode)

        if panel == nil {
            let hosting = NSHostingController(
                rootView: EmberWalkieTalkieHUDView(
                    state: state,
                    onStop: { [weak self] in self?.onStop?() },
                    onToggleMute: { [weak self] in self?.onToggleMute?() },
                    onInterruptSpeech: { [weak self] in self?.onInterruptSpeech?() },
                    onRetry: { [weak self] in self?.onRetry?() }
                )
            )
            let window = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 180),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            window.isFloatingPanel = true
            window.level = .floating
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isMovableByWindowBackground = true
            window.contentViewController = hosting
            positionTopRight(window)
            panel = window
        }

        panel?.orderFrontRegardless()
    }

    func update(
        session: EmberWalkieTalkieSession,
        isMuted: Bool,
        level: Float,
        theme: OmniVoiceTheme,
        appearanceMode: AppAppearanceMode
    ) {
        state.phase = session.phase
        state.isMuted = isMuted
        state.level = level
        state.lastError = session.lastError
        state.latestUserText = session.turns.last(where: { $0.isUser })?.text
        state.latestEmberText = session.turns.last(where: { !$0.isUser })?.text
        state.turnCount = session.turns.count
        state.theme = theme
        state.appearanceMode = appearanceMode
        if let panel {
            let desiredHeight: CGFloat = (session.lastError?.isEmpty == false) ? 235 : 168
            if abs(panel.frame.height - desiredHeight) > 4 {
                var frame = panel.frame
                let delta = desiredHeight - frame.height
                frame.origin.y -= delta
                frame.size.height = desiredHeight
                panel.setFrame(frame, display: true, animate: true)
            }
        }
    }

    func updateTheme(_ theme: OmniVoiceTheme, appearanceMode: AppAppearanceMode) {
        state.theme = theme
        state.appearanceMode = appearanceMode
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func positionTopRight(_ window: NSWindow) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        let origin = NSPoint(
            x: frame.maxX - window.frame.width - 20,
            y: frame.maxY - window.frame.height - 20
        )
        window.setFrameOrigin(origin)
    }
}

@MainActor
private final class EmberWalkieTalkieHUDState: ObservableObject {
    @Published var phase: EmberWalkieTalkiePhase = .idle
    @Published var isMuted: Bool = false
    @Published var level: Float = 0
    @Published var lastError: String?
    @Published var latestUserText: String?
    @Published var latestEmberText: String?
    @Published var turnCount: Int = 0
    @Published var theme: OmniVoiceTheme = OmniVoiceTheme.builtInTheme(id: .omniSignal) ?? OmniVoiceTheme.builtIn[0]
    @Published var appearanceMode: AppAppearanceMode = .system
}

private struct EmberWalkieTalkieHUDView: View {
    @ObservedObject var state: EmberWalkieTalkieHUDState
    let onStop: () -> Void
    let onToggleMute: () -> Void
    let onInterruptSpeech: () -> Void
    let onRetry: () -> Void
    @State private var copiedError = false

    private var phaseLabel: String {
        if state.lastError != nil { return "Error" }
        if state.isMuted { return "Muted" }
        switch state.phase {
        case .idle: return "Ready"
        case .listening: return "Listening…"
        case .transcribing: return "Transcribing…"
        case .thinking: return "Ember is thinking…"
        case .speaking: return "Ember speaking…"
        }
    }

    private var phaseTint: Color {
        if state.lastError != nil { return .red }
        if state.isMuted { return .secondary }
        switch state.phase {
        case .idle: return .secondary
        case .listening: return Color(themeColor: state.theme.accentColor)
        case .transcribing: return .cyan
        case .thinking: return .orange
        case .speaking: return .green
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Ember Walkie-Talkie")
                    .font(.callout.weight(.semibold))
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(phaseTint)
                        .frame(width: 7, height: 7)
                    Text(phaseLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(phaseTint)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(phaseTint.opacity(0.14), in: Capsule())
            }

            if let error = state.lastError, !error.isEmpty {
                ScrollView {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 96)
                .padding(8)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if let emberText = state.latestEmberText, !emberText.isEmpty {
                Text(emberText)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
            } else if let userText = state.latestUserText, !userText.isEmpty {
                Text("You: “\(userText)”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                Text("Speak naturally to Ember. Say “goodbye ember” to end.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                if let error = state.lastError, !error.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(error, forType: .string)
                        copiedError = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedError = false
                        }
                    } label: {
                        Label(copiedError ? "Copied" : "Copy Error", systemImage: copiedError ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                    Button {
                        onRetry()
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(OmniProminentButtonStyle(tint: .orange, size: .small))
                } else {
                    Button(action: onToggleMute) {
                        Label(state.isMuted ? "Unmute" : "Mute", systemImage: state.isMuted ? "mic.slash.fill" : "mic.fill")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                    if state.phase == .speaking {
                        Button(action: onInterruptSpeech) {
                            Label("Interrupt", systemImage: "hand.raised.fill")
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }
                }

                Spacer()

                Button(role: .destructive, action: onStop) {
                    Label("End", systemImage: "xmark.circle.fill")
                }
                .buttonStyle(OmniProminentButtonStyle(tint: .red, size: .small))
            }
        }
        .padding(14)
        .frame(width: 380)
        .themeSurface(state.theme, cornerRadius: 16, strong: true)
        .preferredColorScheme(state.appearanceMode.colorScheme)
    }
}
