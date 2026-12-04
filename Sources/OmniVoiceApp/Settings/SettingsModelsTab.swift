import AppKit
import SwiftUI
import OmniVoiceCore

extension SettingsView {
    func speechModelCard(_ recommendation: SpeechModelRecommendation) -> some View {
        let isNativeCoreML = recommendation == .parakeetCoreMLANE
        let status = isNativeCoreML ? nil : model.modelStatus(forProviderID: recommendation.providerID)
        let providerInfo = isNativeCoreML ? nil : model.providerInfo(for: recommendation.providerKind)
        let isSelected = model.preferences.asrProvider == recommendation.providerKind
        let isRunning = isModelActionRunning(providerID: recommendation.providerID)
        let coreMLCached = isNativeCoreML && model.isParakeetModelCached
        let cardState: (label: String, color: Color) = isNativeCoreML
            ? (isSelected ? ("Selected (ANE)", .green) : (coreMLCached ? ("Ready (ANE)", .green) : ("Auto-downloads", .secondary)))
            : speechModelCardState(
                status: status,
                providerInfo: providerInfo,
                isSelected: isSelected
            )
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(status?.label ?? recommendation.displayName)
                            .font(.callout.weight(.semibold))
                        Text(status?.recommendation ?? recommendation.badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(themeColor: model.activeTheme.accentColor))
                        OmniHelpPopoverButton(
                            title: status?.label ?? recommendation.displayName,
                            shortTip: "What this speech model does",
                            detail: speechModelHelpDetail(for: recommendation),
                            bullets: speechModelHelpBullets(for: recommendation)
                        )
                    }
                    Text(status?.detail ?? recommendation.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Text(cardState.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(cardState.color)
            }

            if let status {
                HStack(spacing: 12) {
                    if let size = status.size {
                        Label(size, systemImage: "externaldrive")
                    }
                    if let precision = status.precision {
                        Label(precision, systemImage: "gauge.with.dots.needle.67percent")
                    }
                    if status.requiresHFAuth {
                        Label("HF gated", systemImage: "lock")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            speechModelCapabilityBadges(recommendation)

            if let message = modelMessage(providerID: recommendation.providerID, status: status) {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if let providerInfo, !providerInfo.available, status?.installed == true {
                Text(providerInfo.reason ?? "\(providerInfo.label) runtime is unavailable.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if isRunning {
                HStack(spacing: 8) {
                    if let progress = model.localDownloadProgress[recommendation.providerID], progress > 0.03, progress < 1.0 {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(model.localDownloadMessages[recommendation.providerID] ?? "Downloading...")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else if let localMsg = model.localDownloadMessages[recommendation.providerID], !localMsg.isEmpty {
                Text(localMsg)
                    .font(.caption2)
                    .foregroundStyle(localMsg.lowercased().contains("failed") ? .orange : .secondary)
                    .textSelection(.enabled)
            }

            HStack {
                Button(isSelected ? "Selected" : "Use") {
                    model.setASRProvider(recommendation.providerKind)
                }
                .disabled(isSelected)

                if isNativeCoreML {
                    Button(isRunning ? "Preparing..." : (coreMLCached ? "Re-verify ANE Model" : "Prepare ANE Model")) {
                        Task {
                            await model.downloadModel(providerID: recommendation.providerID)
                        }
                    }
                    .disabled(isRunning)
                } else {
                    Button("Check") {
                        Task {
                            await model.checkModelUpdate(providerID: recommendation.providerID)
                        }
                    }
                    .disabled(isRunning)

                    Button(isRunning ? "Downloading..." : modelButtonTitle(status: status)) {
                        Task {
                            await model.downloadModel(providerID: recommendation.providerID)
                        }
                    }
                    .disabled(isRunning)

                    Button("Delete") {
                        Task {
                            await model.deleteModel(providerID: recommendation.providerID)
                        }
                    }
                    .disabled(isRunning || status?.installed != true)
                }
            }
            .font(.caption)
        }
        .padding(10)
        .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
    }

    @ViewBuilder
    func speechModelCapabilityBadges(_ recommendation: SpeechModelRecommendation) -> some View {
        let badges: [(String, Color)] = {
            switch recommendation {
            case .lfm3Omni2B:
                var items: [(String, Color)] = [("Ears", .blue), ("Eyes Q8", .teal), ("Mouth 24kHz", .pink), ("ONNX", .green)]
                if model.isOmniModelLoadedInRAM && model.omniLoadedProviderID == "lfm3-omni-2b" {
                    items.append(("In RAM", .green))
                }
                return items
            case .lfm3Audio2B:
                var items: [(String, Color)] = [("Ears", .blue), ("Mouth 24kHz", .pink), ("ONNX", .green)]
                if model.isOmniModelLoadedInRAM && model.omniLoadedProviderID == "lfm3-audio-2b" {
                    items.append(("In RAM ~3.1 GB", .green))
                }
                return items
            case .parakeetCoreMLANE:
                var items: [(String, Color)] = [("Ears", .blue), ("CoreML ANE", .orange)]
                if model.isParakeetLoadedInRAM {
                    items.append(("In RAM", .orange))
                }
                return items
            case .parakeetTDTMLX, .whisperLargeV3TurboMLX6Bit, .qwen3ASR17BMLX4Bit:
                return [("Ears", .blue), ("MLX / Python", .secondary)]
            case .canaryQwen25B:
                return [("Ears", .blue), ("Python", .secondary)]
            }
        }()

        HStack(spacing: 5) {
            ForEach(badges, id: \.0) { title, tint in
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(tint.opacity(0.14)))
                    .foregroundStyle(tint)
            }
        }
    }


    @ViewBuilder
    var omniModelsSection: some View {
        let omniInstalled = model.isLfm3OmniInstalled
        let audioInstalled = model.isLfm3AudioOnlyInstalled
        let omniSelected = model.preferences.asrProvider == .lfm3Omni2B
        let audioSelected = model.preferences.asrProvider == .lfm3Audio2B
        let parakeetSelected = model.preferences.asrProvider == .parakeetCoreMLANE
        let accent = Color(themeColor: activePalette.accentGraphic)

        overviewCard("Multimodal Stack · Ears, Eyes, Mouth & ONNX", systemImage: "brain.head.profile") {
            VStack(alignment: .leading, spacing: 12) {
                // Summary comparing what is currently running vs LFM3-Omni-2B
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: omniInstalled ? "eye.fill" : (audioInstalled ? "ear.and.waveform" : "waveform.circle"))
                        .font(.title3)
                        .foregroundStyle(omniInstalled ? .green : (audioInstalled ? accent : .orange))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(activeMultimodalHeadline(omniInstalled: omniInstalled, audioInstalled: audioInstalled, parakeetSelected: parakeetSelected))
                            .font(.callout.weight(.semibold))
                        Text(activeMultimodalSummary(omniInstalled: omniInstalled, audioInstalled: audioInstalled, omniSelected: omniSelected, audioSelected: audioSelected))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button {
                        Task {
                            await model.refreshLoadedModelMemoryState()
                            await model.refreshOmniMemories()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    .help("Refresh loaded model RAM status")
                }

                // Equal 5-pillar capability row: Ears, Eyes, Mouth, Memories, ONNX
                HStack(spacing: 8) {
                    omniCapabilityTile(
                        title: "Ears",
                        detail: model.preferences.asrProvider.isLfm3OmniFamily ? "LFM3 Audio" : (parakeetSelected ? "Parakeet ANE" : model.preferences.asrProvider.displayName),
                        icon: "ear",
                        active: audioInstalled || omniInstalled || model.isParakeetModelCached,
                        tint: .blue
                    )
                    omniCapabilityTile(
                        title: "Eyes",
                        detail: omniInstalled
                            ? (model.isOmniVisionLoadedInRAM ? "Vision Warm" : "Q8 Lazy")
                            : "Needs Omni-2B",
                        icon: "eye",
                        active: omniInstalled,
                        tint: .teal
                    )
                    omniCapabilityTile(
                        title: "Mouth",
                        detail: (audioInstalled || omniInstalled) ? "24 kHz ONNX" : "System TTS",
                        icon: "speaker.wave.2",
                        active: audioInstalled || omniInstalled,
                        tint: .pink
                    )
                    omniCapabilityTile(
                        title: "Memories",
                        detail: "\(model.omniMemories.count) saved",
                        icon: "tray.full",
                        active: true,
                        tint: .purple
                    )
                    omniCapabilityTile(
                        title: "ONNX",
                        detail: model.isOmniModelLoadedInRAM ? "Loaded (~3.1 GB)" : ((audioInstalled || omniInstalled) ? "Ready (Idle)" : "Not installed"),
                        icon: "cpu",
                        active: model.isOmniModelLoadedInRAM,
                        tint: .green
                    )
                }

                // Live Memory Residency bar with direct Unload controls
                VStack(alignment: .leading, spacing: 6) {
                    Text("LOADED IN RAM RIGHT NOW")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        memoryResidentPill(
                            name: "LFM3 ONNX",
                            loaded: model.isOmniModelLoadedInRAM,
                            detail: model.isOmniModelLoadedInRAM
                                ? (model.isOmniVisionLoadedInRAM ? "~3.3 GB (with Vision)" : "~3.1 GB")
                                : "0 MB (Idle)",
                            tint: .green
                        ) {
                            Task { await model.unloadLfm3AudioFromRAM() }
                        }

                        memoryResidentPill(
                            name: "Parakeet ANE",
                            loaded: model.isParakeetLoadedInRAM,
                            detail: model.isParakeetLoadedInRAM ? "~250 MB resident" : "0 MB (Unloaded)",
                            tint: .orange
                        ) {
                            Task { await model.unloadParakeetFromRAM() }
                        }

                        memoryResidentPill(
                            name: "Qwen MLX",
                            loaded: model.isMLXCleanupLoadedInRAM,
                            detail: model.isMLXCleanupLoadedInRAM ? "Loaded (GPU/Unified)" : "0 MB (Idle)",
                            tint: .indigo
                        ) {
                            Task { await model.unloadMLXCleanupFromRAM() }
                        }
                    }
                }
                .padding(9)
                .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

                // Direct comparison between LFM3-Audio-2B and LFM3-Omni-2B
                HStack(alignment: .top, spacing: 10) {
                    omniBundleComparisonCard(
                        recommendation: .lfm3Audio2B,
                        caps: [("Ears", true), ("Mouth 24kHz", true), ("ONNX", true), ("Eyes Vision", false)],
                        note: "audio_encoder + decoder_q4 (768-d) + depth/codec TTS (~2.5 GB disk)."
                    )
                    omniBundleComparisonCard(
                        recommendation: .lfm3Omni2B,
                        caps: [("Ears", true), ("Eyes Vision Q8", true), ("Mouth 24kHz", true), ("ONNX", true)],
                        note: "Adds lazy vision_encoder_q8 + 2048-d multimodal backbone (~2.9 GB disk)."
                    )
                }
            }
        }
    }

    func activeMultimodalHeadline(omniInstalled: Bool, audioInstalled: Bool, parakeetSelected: Bool) -> String {
        if model.preferences.asrProvider == .lfm3Omni2B && omniInstalled {
            return "Active: LFM3-Omni-2B (Full Eyes + Ears + Mouth · ONNX)"
        }
        if model.preferences.asrProvider == .lfm3Audio2B && audioInstalled {
            return omniInstalled
                ? "Active: LFM3-Audio-2B (LFM3-Omni-2B also installed — switch anytime)"
                : "Active: LFM3-Audio-2B (Ears + Mouth · ONNX — no Eyes yet)"
        }
        if parakeetSelected {
            return audioInstalled || omniInstalled
                ? "Active Ears: Parakeet ANE · Tier-1 Brain/Mouth: \(omniInstalled ? "LFM3-Omni-2B" : "LFM3-Audio-2B")"
                : "Active: Parakeet TDT CoreML (Apple Neural Engine)"
        }
        return "Active: \(model.preferences.asrProvider.displayName)"
    }

    func activeMultimodalSummary(omniInstalled: Bool, audioInstalled: Bool, omniSelected: Bool, audioSelected: Bool) -> String {
        if audioInstalled && !omniInstalled {
            return "What you're running right now (LFM3-Audio-2B, 2.5 GB) includes Ears, 24 kHz Mouth, SQLite Memories, and ONNX Q4 decoding—without vision_encoder_q8. Download LFM3-Omni-2B (~2.9 GB) to enable Eyes (screenshots & visual questions)."
        }
        if omniInstalled && !omniSelected {
            return "LFM3-Omni-2B is installed on disk with Eyes + Ears + 24 kHz Mouth. Click Use on LFM3-Omni-2B below to route dictation + Ask AI through one unified ONNX model."
        }
        if omniSelected && omniInstalled {
            return "One ONNX bundle handles Ears (16 kHz audio), lazy Eyes (vision_encoder_q8 only loads when an image is attached), SQLite FTS5 Memories, and 24 kHz neural Mouth."
        }
        if !audioInstalled && !omniInstalled {
            return "Download LFM3-Audio-2B or LFM3-Omni-2B to run the all-in-one Rust ONNX pipeline with zero Python."
        }
        return "Select LFM3-Audio-2B or LFM3-Omni-2B to run dictation, memories, routing, and 24 kHz TTS on a single ONNX stack."
    }

    func omniCapabilityTile(title: String, detail: String, icon: String, active: Bool, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active ? tint : .secondary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active ? .primary : .secondary)
            }
            Text(detail)
                .font(.caption2)
                .foregroundStyle(active ? .secondary : .tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? tint.opacity(0.11) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(active ? tint.opacity(0.32) : Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    func memoryResidentPill(
        name: String,
        loaded: Bool,
        detail: String,
        tint: Color,
        onUnload: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(loaded ? tint : Color.secondary.opacity(0.35))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.caption2.weight(.semibold))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            if loaded {
                Button("Unload") {
                    onUnload()
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(loaded ? tint.opacity(0.08) : Color.secondary.opacity(0.04))
        )
    }

    func omniBundleComparisonCard(
        recommendation: SpeechModelRecommendation,
        caps: [(String, Bool)],
        note: String
    ) -> some View {
        let status = model.modelStatus(forProviderID: recommendation.providerID)
        let isInstalled = status?.installed == true
        let isSelected = model.preferences.asrProvider == recommendation.providerKind
        let isRunning = isModelActionRunning(providerID: recommendation.providerID)

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(recommendation == .lfm3Omni2B ? "LFM3-Omni-2B" : "LFM3-Audio-2B")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(isSelected ? "Active" : (isInstalled ? "Installed" : "Not Installed"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? .green : (isInstalled ? .blue : .secondary))
            }

            HStack(spacing: 4) {
                ForEach(caps, id: \.0) { label, supported in
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(supported ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08))
                        )
                        .foregroundStyle(supported ? .primary : .tertiary)
                }
            }

            Text(note)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isRunning {
                Text(model.localDownloadMessages[recommendation.providerID] ?? "Downloading...")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let localMsg = model.localDownloadMessages[recommendation.providerID], !localMsg.isEmpty {
                Text(localMsg)
                    .font(.caption2)
                    .foregroundStyle(localMsg.lowercased().contains("failed") || localMsg.lowercased().contains("http") ? .orange : .secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                Button(isSelected ? "Selected" : "Use") {
                    model.setASRProvider(recommendation.providerKind)
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                .disabled(isSelected)

                Button(isRunning ? "Downloading..." : (isInstalled ? "Redownload" : "Download")) {
                    Task { await model.downloadModel(providerID: recommendation.providerID) }
                }
                .buttonStyle(isInstalled ? AnyButtonStyle(OmniSecondaryButtonStyle(size: .small)) : AnyButtonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .small)))
                .disabled(isRunning)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
    }

    @ViewBuilder
    var serviceModeSection: some View {
        SettingsServiceModeCard(model: model)
    }

    var modelSection: some View {
        let nativeSpeechCards = SpeechModelRecommendation.allCases.filter {
            !$0.providerKind.requiresPythonLegacyRuntime && !$0.providerKind.isLfm3OmniFamily
        }
        return overviewCard("Speech Recognition Models", systemImage: "waveform") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Native zero-Python speech-to-text models. Click Use on any card (or switch anytime in Dictation).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    OmniHelpPopoverButton(
                        title: "Speech Recognition (ASR) Models",
                        shortTip: "Converts your microphone audio to text on-device",
                        detail: "Speech models transcribe your voice locally on your Mac with zero Python. Parakeet TDT CoreML runs directly on the Apple Neural Engine (~66 MB active RAM) and is the fastest daily driver, while LiquidAI LFM3 models live in the Multimodal Stack card above.",
                        bullets: [
                            "Green \"Selected (ANE)\" or \"Ready (ANE)\" means the model is cached on-device.",
                            "Switch between Parakeet ANE, LiquidAI LFM3, or built-in Apple Speech anytime."
                        ]
                    )
                }

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(nativeSpeechCards) { recommendation in
                        speechModelCard(recommendation)
                    }
                }

                // Active model inspection details — truthful for both CoreML ANE and managed HuggingFace models
                if model.preferences.asrProvider == .parakeetCoreMLANE {
                    let coreMLReady = model.isParakeetModelCached
                    Divider().opacity(0.35)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Active Model Details (Apple Neural Engine)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            OmniStatusPill(
                                title: coreMLReady ? "Installed & Ready" : "Auto-Downloads on First Use",
                                tint: coreMLReady ? .green : .orange,
                                systemImage: coreMLReady ? "checkmark.circle.fill" : "arrow.down.circle",
                                theme: model.activeTheme
                            )
                        }
                        LabeledContent("Runtime", value: "In-Process Apple Neural Engine (Zero Python)")
                        LabeledContent("Repository", value: "FluidInference/parakeet-tdt-0.6b-v3-coreml")
                        LabeledContent("Cache Location", value: CoreMLParakeetTranscriber.cacheDirectoryPath)
                        LabeledContent("Installed", value: coreMLReady ? "Yes (Verified on-device)" : "Not cached yet")

                        HStack {
                            Button(isModelActionRunning(providerID: ASRProviderKind.parakeetCoreMLANE.rawValue) ? "Verifying…" : (coreMLReady ? "Re-verify ANE Model" : "Download ANE Model")) {
                                Task {
                                    await model.downloadModel(providerID: ASRProviderKind.parakeetCoreMLANE.rawValue)
                                }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isModelActionRunning(providerID: ASRProviderKind.parakeetCoreMLANE.rawValue))
                        }
                    }
                } else if model.preferences.asrProvider == .appleSpeech {
                    Divider().opacity(0.35)
                    LabeledContent("Runtime", value: "Built-in macOS SpeechAnalyzer (On-Device)")
                    LabeledContent("Installed", value: "Yes (System Built-In)")
                } else {
                    if let info = model.providerInfo(for: model.preferences.asrProvider) {
                        LabeledContent("Runtime", value: info.available ? "Available" : (info.reason ?? "Unavailable"))
                    }

                    if let modelStatus = selectedModelStatus {
                        Divider().opacity(0.35)
                        LabeledContent("Hugging Face", value: modelStatus.repoID)
                        LabeledContent("Local Path", value: modelStatus.localPath)
                        LabeledContent("Installed", value: modelStatus.installed ? "Yes" : "No")
                        LabeledContent("Revision", value: modelStatus.installedRevision?.prefix(12).description ?? "Not installed")
                        LabeledContent("Update", value: modelUpdateText(forProviderID: model.preferences.asrProvider.rawValue))

                        HStack {
                            Button("Check Update") {
                                Task { await model.checkSelectedModelUpdate() }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isModelActionRunning)

                            Button(modelDownloadButtonTitle) {
                                Task { await model.downloadSelectedModel() }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isModelActionRunning)
                        }

                        if let message = selectedModelMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        if model.selectedProviderIssue != nil {
                            providerRecoveryActions
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    var cleanupModelsSection: some View {
        overviewCard("Smart AI Cleanup & Translation Models (Apple Silicon MLX)", systemImage: "sparkles") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Optional on-device language models that power local AI tone cleanup and zero-config Live Translation with zero API keys.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    OmniHelpPopoverButton(
                        title: "Apple Silicon MLX Language Models",
                        shortTip: "Powers private on-device AI cleanup & Live Translation",
                        detail: "These local Qwen3 models run directly on Apple Silicon unified memory via MLX-Swift. Installing Qwen3 1.7B (~968 MB) unlocks both instant on-device Live Translation and offline Smart AI Cleanup.",
                        bullets: [
                            "Not required if you use Pure mode or an AI Agent (Claude, Codex, Gemini) in Settings → AI.",
                            "Qwen3 1.7B is fastest (~100 ms); Qwen3 4B gives richer rewrites for Professional/Expanded styles."
                        ]
                    )
                }

                ForEach(CleanupModelRecommendation.allCases) { option in
                    let status = model.modelStatus(forProviderID: option.providerID)
                    let isInstalled = model.installedMLXModelIDs.contains(option.providerID) || status?.installed == true
                    let isSelected = model.preferences.llmCleanupLocalModelID == option.providerID
                    let isRunning = isModelActionRunning(providerID: option.providerID)
                    let rightStatusText = isInstalled
                        ? (isSelected ? "Selected · Installed" : "Installed")
                        : (isSelected ? "Selected · Not Installed" : "Not Installed")
                    let rightStatusColor: Color = isInstalled ? .green : (isSelected ? .orange : .secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(status?.label ?? option.displayName)
                                        .font(.callout.weight(.semibold))
                                    OmniStatusPill(
                                        title: status?.size ?? option.badge,
                                        tint: Color(themeColor: model.activeTheme.accentColor),
                                        theme: model.activeTheme
                                    )
                                    OmniHelpPopoverButton(
                                        title: status?.label ?? option.displayName,
                                        shortTip: "Details for \(option.displayName)",
                                        detail: option.detail,
                                        bullets: [
                                            "Runs 100% locally via Apple Silicon MLX (no cloud uploads).",
                                            "Powers both Smart AI Cleanup (Local MLX) and zero-config Live Translation."
                                        ]
                                    )
                                }
                                Text(option.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(rightStatusText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(rightStatusColor)
                        }

                        if isRunning {
                            HStack(spacing: 8) {
                                if let progress = model.localDownloadProgress[option.providerID], progress > 0.03, progress < 1.0 {
                                    ProgressView(value: progress)
                                        .progressViewStyle(.linear)
                                } else {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(model.localDownloadMessages[option.providerID] ?? "Downloading...")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        } else if let msg = model.localDownloadMessages[option.providerID] ?? status?.downloadMessage, !msg.isEmpty {
                            Text(msg)
                                .font(.caption2)
                                .foregroundStyle(msg.lowercased().contains("failed") ? .orange : .secondary)
                                .textSelection(.enabled)
                        }

                        HStack(spacing: 8) {
                            Button(isSelected ? "Selected" : "Use Preset") {
                                model.setLLMCleanupLocalModelID(option.providerID)
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isSelected)

                            Button("Check Update") {
                                Task { await model.checkModelUpdate(providerID: option.providerID) }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isRunning)

                            Button(isRunning ? "Downloading..." : (isInstalled ? "Redownload" : "Download")) {
                                Task { await model.downloadModel(providerID: option.providerID) }
                            }
                            .buttonStyle(isInstalled ? AnyButtonStyle(OmniSecondaryButtonStyle(size: .small)) : AnyButtonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .small)))
                            .disabled(isRunning)

                            if isInstalled {
                                Button("Delete", role: .destructive) {
                                    Task { await model.deleteModel(providerID: option.providerID) }
                                }
                                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                                .disabled(isRunning)
                            }
                        }
                    }
                    .padding(10)
                    .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                }
            }
        }
    }

    @ViewBuilder
    var diarizationModelSection: some View {
        let diarInstalled = selectedDiarizationModelStatus?.installed == true
        overviewCard("Conversation Diarization", systemImage: "person.2.wave.2") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Toggle("Speaker Diarization", isOn: conversationDiarizationEnabledBinding)
                    OmniHelpPopoverButton(
                        title: "Speaker Diarization",
                        shortTip: "Separates who said what during meetings & calls",
                        detail: "Speaker Diarization analyzes meeting audio locally to label turns as Speaker 1, Speaker 2, etc. Combined with Local Speaker Voiceprint Memory, OmniCadence can automatically recognize returning teammates.",
                        bullets: [
                            "FP16 uses less RAM and runs faster on Apple Silicon.",
                            "FP32 offers maximum accuracy for noisy multi-speaker rooms."
                        ]
                    )
                    Spacer()
                    Text(!model.conversationDiarizationEnabled ? "Disabled" : (diarInstalled ? "Installed" : "Not Installed"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(!model.conversationDiarizationEnabled ? Color.secondary : (diarInstalled ? Color.green : Color.orange))
                }

                Picker("Precision", selection: conversationDiarizationPrecisionBinding) {
                    ForEach(DiarizationPrecision.allCases, id: \.self) { precision in
                        Text("\(precision.displayName) - \(precision.detail)").tag(precision)
                    }
                }
                .disabled(!model.conversationDiarizationEnabled)

                LabeledContent("Session Provider", value: conversationDiarizationRuntimeText)

                if let info = selectedDiarizationProviderInfo {
                    LabeledContent("Runtime", value: info.available ? "Available" : (info.reason ?? "Unavailable"))
                }

                if let modelStatus = selectedDiarizationModelStatus {
                    LabeledContent("Hugging Face", value: modelStatus.repoID)
                    LabeledContent("Local Path", value: modelStatus.localPath)
                    LabeledContent("Installed", value: modelStatus.installed ? "Yes" : "No")
                    LabeledContent("Revision", value: modelStatus.installedRevision?.prefix(12).description ?? "Not installed")
                    LabeledContent("Update", value: modelUpdateText(forProviderID: model.conversationDiarizationPrecision.providerID))
                } else {
                    Text("On-device MLX Sortformer speaker diarization model — click Download below to install for local multi-speaker labeling.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if isDiarizationModelActionRunning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(selectedDiarizationModelMessage ?? "Downloading diarization model…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                } else if let message = selectedDiarizationModelMessage, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    Button("Check Update") {
                        Task { await model.checkSelectedDiarizationModelUpdate() }
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    .disabled(isDiarizationModelActionRunning)

                    Button(isDiarizationModelActionRunning ? "Downloading…" : (diarInstalled ? "Redownload" : "Download")) {
                        Task {
                            model.setConversationDiarizationEnabled(true)
                            await model.downloadSelectedDiarizationModel()
                        }
                    }
                    .buttonStyle(diarInstalled
                        ? AnyButtonStyle(OmniSecondaryButtonStyle(size: .small))
                        : AnyButtonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .small)))
                    .disabled(isDiarizationModelActionRunning)

                    if diarInstalled {
                        Button("Delete", role: .destructive) {
                            Task { await model.deleteModel(providerID: model.conversationDiarizationPrecision.providerID) }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                        .disabled(isDiarizationModelActionRunning)
                    }
                }

                if let issue = model.selectedDiarizationProviderIssue {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(issue.title)
                            .font(.callout.weight(.semibold))
                        Text(issue.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                }
            }
        }
    }

    @ViewBuilder
    var customModelSection: some View {
        let hasOverride = !model.preferences.customSpeechModelPath.isEmpty || !model.preferences.customTranslationModelPath.isEmpty
        overviewCard("External Local Models", systemImage: "folder") {
            DisclosureGroup(
                isExpanded: Binding(
                    get: { customModelsExpanded || hasOverride },
                    set: { customModelsExpanded = $0 }
                )
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Custom Speech Model", text: customSpeechModelPathBinding)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Choose Speech Model") {
                            chooseDirectory(title: "Choose Speech Model Folder", onSelect: model.setCustomSpeechModelPath)
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                        Button("Clear Speech Model") {
                            model.setCustomSpeechModelPath("")
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }

                    TextField("Custom Translation Model Folder", text: customTranslationModelPathBinding)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Choose Local Translation Folder") {
                            chooseDirectory(title: "Choose Translation Model Folder", onSelect: model.setCustomTranslationModelPath)
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                        Button("Clear Translation Model") {
                            model.setCustomTranslationModelPath("")
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 6) {
                    Text("Advanced: manual model folder overrides")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    OmniHelpPopoverButton(
                        title: "External Local Model Folders",
                        shortTip: "Optional manual folder overrides for power users",
                        detail: "Leave these blank for normal use — OmniCadence manages its own model downloads automatically. Only set a custom folder if you want to test an external MLX/CoreML model checkpoint stored elsewhere on disk."
                    )
                    Spacer()
                    Text(hasOverride ? "Override Active" : "Managed Defaults")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hasOverride ? Color.cyan : Color.secondary)
                }
            }
        }
    }

    func speechModelHelpDetail(for recommendation: SpeechModelRecommendation) -> String {
        switch recommendation {
        case .parakeetCoreMLANE:
            return "Runs NVIDIA Parakeet TDT v3 natively on the Apple Neural Engine via CoreML. Zero Python required, ~66 MB active RAM, sub-100 ms dictation."
        case .lfm3Omni2B:
            return "LiquidAI LFM3-Omni-2B via Rust ONNX Runtime. Adds lazy-loaded Vision (screenshots & images) on top of 16 kHz Ears, SQLite Memories, and 24 kHz Mouth (~2.9 GB)."
        case .lfm3Audio2B:
            return "LiquidAI LFM3-Audio-2B via Rust ONNX Runtime. Handles ASR, grammar & spelling cleanup, live translation, and optional 24 kHz spoken replies in one local model."
        case .parakeetTDTMLX:
            return "Apple Silicon MLX port of Parakeet TDT. Great accuracy and speed if you prefer the Python/MLX stack."
        case .whisperLargeV3TurboMLX6Bit:
            return "OpenAI Whisper Large v3 Turbo quantized for MLX. Best choice when dictating in non-English or mixed languages across 99 languages."
        case .qwen3ASR17BMLX4Bit:
            return "Qwen3-ASR 1.7B 4-bit via MLX. Strong multilingual & dialect transcription accuracy on Apple Silicon."
        case .canaryQwen25B:
            return "NVIDIA NeMo Canary-Qwen 2.5B English accuracy model. Heavier RAM footprint and requires the Canary runtime."
        }
    }

    func speechModelHelpBullets(for recommendation: SpeechModelRecommendation) -> [String] {
        switch recommendation {
        case .parakeetCoreMLANE:
            return ["Recommended default for almost everyone.", "Auto-caches in Application Support/FluidAudio."]
        case .lfm3Omni2B:
            return ["Eyes + Ears + Mouth + SQLite Memories (~2.9 GB).", "Lazy-loads vision encoder only when screenshots/images are sent."]
        case .lfm3Audio2B:
            return ["100% Rust ONNX Runtime (zero Python).", "Combines ASR, cleanup, live translation, and Smart Complexity Router."]
        case .whisperLargeV3TurboMLX6Bit, .qwen3ASR17BMLX4Bit:
            return ["Great for 99-language / non-English dictation.", "Requires downloading weights in Models."]
        default:
            return ["Click Download to install locally, then click Use to switch."]
        }
    }

}
