import AVFoundation
import OmniVoiceCore
import SwiftUI

/// Guided 3-step Mic & Voice Profiler sheet:
/// 1. Room Silence (2.5 s) → noise floor
/// 2. Natural Voice prompt → baseline F0 pitch, speech loudness, clipping check
/// 3. Question Cadence prompt → personalized question pitch-rise ratio & optional "Me" voiceprint
struct MicProfilerSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var currentStep: MicCalibrationStep = .roomSilence
    @State private var isRecording = false
    @State private var liveLevel: Float = 0
    @State private var recordingElapsed: Double = 0
    @State private var silenceSamples: [Float] = []
    @State private var normalSamples: [Float] = []
    @State private var questionSamples: [Float] = []
    @State private var builtProfile: MicVoiceProfile?
    @State private var enrollAsMeVoiceprint = true
    @State private var errorMessage: String?

    @State private var captureService = AudioCaptureService()
    @State private var timerTask: Task<Void, Never>?

    var body: some View {
        let theme = model.activeTheme
        let accent = Color(themeColor: theme.accentColor)

        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.16))
                        .frame(width: 36, height: 36)
                    Image(systemName: "waveform.and.mic")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Mic & Voice Profiler")
                        .font(.headline)
                    Text("Calibrating: \(model.activeMicrophoneDisplayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Close") {
                    stopCaptureIfNeeded()
                    dismiss()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }

            // Progress pills
            HStack(spacing: 8) {
                ForEach(MicCalibrationStep.allCases) { step in
                    let isCompleted = builtProfile != nil || step.rawValue < currentStep.rawValue
                    let isCurrent = builtProfile == nil && step == currentStep
                    HStack(spacing: 5) {
                        Image(systemName: isCompleted ? "checkmark.circle.fill" : "\(step.rawValue + 1).circle.fill")
                            .font(.caption)
                        Text(step.title)
                            .font(.caption.weight(isCurrent ? .semibold : .regular))
                    }
                    .foregroundStyle(isCompleted ? .green : (isCurrent ? accent : .secondary))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        (isCurrent ? accent.opacity(0.14) : Color.secondary.opacity(0.08)),
                        in: Capsule()
                    )
                }
                Spacer()
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let profile = builtProfile {
                profileSummaryView(profile, accent: accent)
            } else {
                activeStepView(accent: accent)
            }
        }
        .padding(20)
        .frame(width: 500)
        .themeWindowBackground(theme)
        .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
        .onDisappear {
            stopCaptureIfNeeded()
        }
    }

    @ViewBuilder
    private func activeStepView(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(currentStep.instruction)
                .font(.callout)
                .foregroundStyle(.secondary)

            if let script = currentStep.promptScript {
                Text("“\(script)”")
                    .font(.title3.weight(.medium))
                    .lineSpacing(4)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .themeSurface(model.activeTheme, cornerRadius: 12, strong: false)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "ear.and.waveform")
                        .font(.title2)
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isRecording ? "Listening to room silence…" : "Ready to measure ambient noise")
                            .font(.callout.weight(.medium))
                        Text("Keep quiet for 2.5 seconds — advances automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .themeSurface(model.activeTheme, cornerRadius: 12, strong: false)
            }

            // Live reactive level meter
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(isRecording ? "Capturing (\(String(format: "%.1fs", recordingElapsed)))" : "Microphone Input Meter")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isRecording ? accent : .secondary)
                    Spacer()
                    Text("\(Int(min(100, (liveLevel * 420).rounded())))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                GeometryReader { geo in
                    let bars = 28
                    let normalized = min(1.0, Double(liveLevel) * 4.5)
                    HStack(spacing: 3) {
                        ForEach(0..<bars, id: \.self) { idx in
                            let threshold = Double(idx + 1) / Double(bars)
                            let active = isRecording && normalized >= threshold * 0.85
                            Capsule()
                                .fill(active ? (idx > 23 ? Color.red : accent) : Color.secondary.opacity(0.18))
                                .frame(height: active ? 18 : 10)
                        }
                    }
                    .frame(width: geo.size.width, height: 20, alignment: .center)
                }
                .frame(height: 20)
            }
            .padding(12)
            .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)

            HStack {
                if currentStep != .roomSilence && !isRecording {
                    Button("Restart") {
                        resetCalibration()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                if isRecording {
                    if currentStep != .roomSilence {
                        Button(currentStep == .questionIntonation ? "Finish & Build Profile" : "Done Speaking →") {
                            finishCurrentStepRecording()
                        }
                        .buttonStyle(OmniProminentButtonStyle(tint: accent, size: .regular))
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                } else {
                    Button(startButtonTitle) {
                        startCurrentStepRecording()
                    }
                    .buttonStyle(OmniProminentButtonStyle(tint: accent, size: .regular))
                }
            }
        }
    }

    @ViewBuilder
    private func profileSummaryView(_ profile: MicVoiceProfile, accent: Color) -> some View {
        let gradeColor: Color = {
            switch profile.grade {
            case .studio: return .green
            case .good: return accent
            case .noisy, .tooQuiet: return .orange
            case .clipping: return .red
            }
        }()

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                OmniStatusPill(
                    title: profile.grade.displayName,
                    tint: gradeColor,
                    systemImage: profile.grade == .studio || profile.grade == .good ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                    theme: model.activeTheme
                )
                Spacer()
                Text(profile.microphoneName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text(profile.guidanceSummary)
                .font(.callout)
                .foregroundStyle(.primary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                metricCard(title: "Signal-to-Noise", value: "\(Int(profile.snrDecibels.rounded())) dB", subtitle: "Higher is cleaner")
                metricCard(title: "Voice Baseline Pitch", value: "\(Int(profile.baselineF0Hz.rounded())) Hz", subtitle: "Prosody anchor")
                metricCard(title: "Question Rise", value: String(format: "%.2f×", profile.questionPitchRiseRatio), subtitle: "Intonation detector")
                metricCard(title: "VAD Trigger", value: String(format: "%.3f", profile.recommendedVADTrigger), subtitle: profile.recommendedGainBoost > 1.05 ? String(format: "Boost %.1f×", profile.recommendedGainBoost) : "Normal gain")
            }

            if profile.voiceprintEmbedding != nil {
                Toggle("Also save as my local “Me” voiceprint (0600 on-device)", isOn: $enrollAsMeVoiceprint)
                    .font(.callout)
            }

            HStack {
                Button("Re-Calibrate") {
                    resetCalibration()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Save Profile") {
                    model.saveMicVoiceProfile(profile, enrollAsMeVoiceprint: enrollAsMeVoiceprint)
                    dismiss()
                }
                .buttonStyle(OmniProminentButtonStyle(tint: accent, size: .regular))
            }
        }
    }

    @ViewBuilder
    private func metricCard(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)
    }

    private var startButtonTitle: String {
        switch currentStep {
        case .roomSilence: return "Measure Room Silence (2.5s)"
        case .naturalSpeech: return "Start Reading Prompt"
        case .questionIntonation: return "Record Question"
        }
    }

    private func startCurrentStepRecording() {
        errorMessage = nil
        recordingElapsed = 0
        liveLevel = 0

        captureService.onLevel = { level in
            Task { @MainActor in
                liveLevel = level
            }
        }
        captureService.onPCMChunk = nil
        captureService.onPCM16Chunk = nil

        do {
            _ = try captureService.start(deviceUID: model.preferences.microphoneID)
            isRecording = true
        } catch {
            errorMessage = "Could not start microphone capture: \(error.localizedDescription)"
            isRecording = false
            return
        }

        let maxSeconds = currentStep == .roomSilence ? 2.5 : 8.0
        timerTask?.cancel()
        timerTask = Task { @MainActor in
            let started = Date()
            while !Task.isCancelled && isRecording {
                try? await Task.sleep(for: .milliseconds(100))
                recordingElapsed = Date().timeIntervalSince(started)
                if recordingElapsed >= maxSeconds {
                    finishCurrentStepRecording()
                    return
                }
            }
        }
    }

    private func finishCurrentStepRecording() {
        timerTask?.cancel()
        timerTask = nil
        guard isRecording else { return }
        isRecording = false
        captureService.onLevel = nil
        liveLevel = 0

        let capturedSamples: [Float]
        do {
            capturedSamples = try captureService.stopCapturingAudio().samples16kHz
        } catch {
            errorMessage = "Capture failed: \(error.localizedDescription)"
            return
        }

        switch currentStep {
        case .roomSilence:
            silenceSamples = capturedSamples
            currentStep = .naturalSpeech
        case .naturalSpeech:
            normalSamples = capturedSamples
            currentStep = .questionIntonation
        case .questionIntonation:
            questionSamples = capturedSamples
            builtProfile = MicProfileAnalyzer.buildProfile(
                microphoneID: model.preferences.microphoneID,
                microphoneName: model.activeMicrophoneDisplayName,
                silenceSamples16kHz: silenceSamples,
                normalSpeechSamples16kHz: normalSamples,
                questionSamples16kHz: questionSamples
            )
        }
    }

    private func resetCalibration() {
        stopCaptureIfNeeded()
        currentStep = .roomSilence
        silenceSamples = []
        normalSamples = []
        questionSamples = []
        builtProfile = nil
        errorMessage = nil
        recordingElapsed = 0
        liveLevel = 0
    }

    private func stopCaptureIfNeeded() {
        timerTask?.cancel()
        timerTask = nil
        if isRecording {
            captureService.onLevel = nil
            captureService.stop()
            isRecording = false
        }
    }
}
