import AppKit
import SwiftUI
import OmniVoiceCore

extension SettingsView {
    @ViewBuilder
    var translationSection: some View {
        let readiness = model.translationReadinessStatus
        let languages = model.translationTargetLanguageOptions
        overviewCard("Live Translation", systemImage: "globe") {
            // Clear Engine Readiness Banner (Red warning + direct Download Model button when missing; Green ready badge when available)
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: readiness.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(readiness.isReady ? .green : .red)

                VStack(alignment: .leading, spacing: 2) {
                    Text(readiness.isReady ? "Translation Ready · \(readiness.engineLabel)" : "Live Translation Engine Not Installed")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(readiness.isReady ? Color.primary : Color.red)
                    Text(readiness.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if !readiness.isReady {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            selectedTab = .models
                        }
                    } label: {
                        Label("Download Model…", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(OmniProminentButtonStyle(tint: .red, size: .small))
                } else {
                    HStack(spacing: 6) {
                        OmniStatusPill(
                            title: "\(readiness.languageCount) Languages Ready",
                            tint: .green,
                            systemImage: "globe",
                            theme: model.activeTheme
                        )
                        OmniHelpPopoverButton(
                            title: "All \(readiness.languageCount) Ready Languages",
                            shortTip: "See every language supported by \(readiness.engineLabel)",
                            detail: "\(readiness.engineLabel) supports all \(readiness.languageCount) languages in the Translate To picker — plus you can speak any language name inline (e.g. “in Spanish, …” or “translate to Korean, …”).",
                            bullets: [
                                languages.map { "\($0.name) (\($0.code))" }.joined(separator: ", ")
                            ]
                        )
                    }
                }
            }
            .padding(12)
            .background(
                (readiness.isReady ? Color.green : Color.red).opacity(readiness.isReady ? 0.10 : 0.14),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke((readiness.isReady ? Color.green : Color.red).opacity(0.45), lineWidth: 1)
            }

            Toggle("Translate dictated speech", isOn: liveTranslationEnabledBinding)

            Text("When enabled, every dictation is automatically translated into the target language below. You can also leave this Off and say \u{201C}in Spanish, …\u{201D} or \u{201C}translate to Japanese, …\u{201D} inline anytime.")
                .font(.caption)
                .foregroundStyle(.secondary)

            // Quick 1-click language chip bar matching the floating Crystal Quick Bar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Quick Target Language (click to toggle on/off)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    OmniHelpPopoverButton(
                        title: "Available Languages",
                        shortTip: "Click a flag to turn Live Translation on for that language",
                        detail: "With Apple Silicon MLX Qwen3 or any configured AI Engine, all \(max(languages.count, 8))+ languages in the \"Translate To\" dropdown are available immediately — clicking a flag chip activates that language right away, and clicking it again turns Live Translation off."
                    )
                }

                HStack(spacing: 6) {
                    ForEach(["es", "fr", "ja", "de", "zh", "it", "pt", "ko"], id: \.self) { code in
                        let info = InlineTranslationParser.languageInfo(forCode: code)
                        let selected = model.preferences.liveTranslationEnabled
                            && model.preferences.translationTargetLanguage.lowercased() == code
                        Button {
                            model.selectQuickTranslationLanguage(selected ? nil : code)
                        } label: {
                            Text(info.map { "\($0.flag) \($0.code.uppercased())" } ?? code.uppercased())
                                .font(.caption.weight(selected ? .bold : .medium))
                        }
                        .buttonStyle(selected
                            ? AnyButtonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .mini))
                            : AnyButtonStyle(OmniSecondaryButtonStyle(size: .mini)))
                    }
                }
            }

            Picker("Translate To", selection: translationTargetLanguageBinding) {
                ForEach(languages) { language in
                    Text("\(language.name) (\(language.code))")
                        .tag(language.code)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Quick Bar Languages")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(0..<OmniVoicePreferences.translationQuickTargetLanguageSlotCount, id: \.self) { slot in
                        GridRow {
                            Text("\(slot + 1)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 16, alignment: .leading)

                            Picker("Quick Language \(slot + 1)", selection: translationQuickTargetLanguageBinding(slot: slot)) {
                                Text("Not used").tag("")
                                ForEach(languages) { language in
                                    Text("\(language.name) (\(language.code))")
                                        .tag(language.code)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                        }
                    }
                }

                Text("Open the Crystal Quick Bar with your Hot Menu shortcut to switch languages in one click.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

            DisclosureGroup("TranslateGemma & Hugging Face (Advanced)") {
                VStack(alignment: .leading, spacing: 10) {
                    if TranslationProviderKind.userSelectableCases.count > 1 {
                        Picker("Provider", selection: translationProviderBinding) {
                            ForEach(TranslationProviderKind.userSelectableCases) { provider in
                                Text(provider.displayName).tag(provider)
                            }
                        }
                    } else {
                        LabeledContent("Provider", value: TranslationProviderKind.translateGemmaMLX.displayName)
                    }

                    if let info = selectedTranslationProviderInfo {
                        LabeledContent("Runtime", value: info.available ? "Available" : (info.reason ?? "Unavailable"))
                    }

                    Picker("Model", selection: translationModelProviderIDBinding) {
                        ForEach(TranslationModelRecommendation.allCases) { recommendation in
                            Text(model.modelStatus(forProviderID: recommendation.providerID)?.label ?? recommendation.displayName)
                                .tag(recommendation.providerID)
                        }
                    }

                    if let translationModelStatus = selectedTranslationModelStatus {
                        LabeledContent("Repository", value: translationModelStatus.repoID)
                        LabeledContent("Installed", value: translationModelStatus.installed ? "Yes" : "No")
                        LabeledContent("Update", value: modelUpdateText(forProviderID: model.selectedTranslationModelProviderID()))

                        if let message = selectedTranslationModelMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        HStack {
                            Button("Open Agreement") { model.openSelectedTranslationModelAgreement() }
                            Button("HF Tokens") { model.openHuggingFaceTokenSettings() }
                            Button("Check Update") { Task { await model.checkSelectedTranslationModelUpdate() } }
                            Button(translationModelDownloadButtonTitle) {
                                Task { await model.downloadSelectedTranslationModel() }
                            }
                            .disabled(isTranslationModelActionRunning)
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("Hugging Face Access Token")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                model.openHuggingFaceTokenSettings()
                            } label: {
                                Label("Open Hugging Face API Console", systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .help("Opens https://huggingface.co/settings/tokens in your browser to create or copy an API token")
                        }

                        Text("Sign in to Hugging Face, create a Read token in the API Console, and paste it below. Gated models like TranslateGemma also require accepting the model agreement once.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        SecureField("hf_… (Hugging Face Token)", text: $model.huggingFaceTokenDraft)
                            .textFieldStyle(.roundedBorder)

                        HStack {
                            Button("Load Saved Token") { model.loadHuggingFaceTokenFromKeychain() }
                            Button("Save Token") { model.saveHuggingFaceTokenToKeychain() }
                            Button("Validate Access") { Task { await model.validateHuggingFaceAccess() } }
                            Button("Clear") { model.clearHuggingFaceToken() }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }

                    if let status = model.huggingFaceAuthStatus {
                        LabeledContent("Hugging Face", value: statusSummary(status))
                        Text(status.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Picker("Spoken Language", selection: translationSourceLanguageBinding) {
                        ForEach(model.translationSourceLanguageOptions) { language in
                            Text(model.translationLanguageLabel(for: language.code, in: model.translationSourceLanguageOptions))
                                .tag(language.code)
                        }
                    }
                    .disabled(model.translationCapabilities?.sourceLanguageLocked ?? true)

                    LabeledContent("Override Folder", value: model.preferences.customTranslationModelPath.isEmpty ? "Using managed download" : model.preferences.customTranslationModelPath)
                    HStack {
                        Button("Choose Local Folder") {
                            chooseDirectory(title: "Choose Translation Model Folder", onSelect: model.setCustomTranslationModelPath)
                        }
                        Button("Clear Override") {
                            model.setCustomTranslationModelPath("")
                        }
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                }
                .padding(.top, 6)
            }

            HStack(spacing: 8) {
                Button("Test Translation") {
                    Task { await model.runTranslationTest() }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                Button("Validate Languages") {
                    Task { await model.runTranslationLanguageValidation() }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                Button("Refresh Providers") {
                    Task { await model.refreshProviderAndModelStatus() }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }

            if !model.translationTestResult.isEmpty {
                Text(model.translationTestResult)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

}
