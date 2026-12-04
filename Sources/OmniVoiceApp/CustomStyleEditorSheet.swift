import OmniVoiceCore
import SwiftUI

/// Sheet for creating or editing a Custom Dictation Style — combining punctuation, grammar,
/// prosody, Code Speak, AI rewrite tier, and custom prompt instructions into a single 1-click Style.
struct CustomStyleEditorSheet: View {
    @Bindable var model: AppModel
    let initialStyle: CustomDictationStyle?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var name: String
    @State private var baseStyle: StyleProfile
    @State private var aiMode: CustomStyleAIMode
    @State private var customPrompt: String
    @State private var punctuationEngine: LocalPunctuationEngine
    @State private var grammarEngine: LocalGrammarEngine
    @State private var prosodyEnabled: Bool
    @State private var codeSpeakEnabled: Bool
    @State private var codeSpeakWrapBackticks: Bool
    @State private var instantPasteSilentUpgrade: Bool

    init(model: AppModel, initialStyle: CustomDictationStyle? = nil) {
        self.model = model
        self.initialStyle = initialStyle
        let seed = initialStyle ?? model.snapshotCurrentSettingsAsCustomStyle(name: "")
        _name = State(initialValue: seed.name)
        _baseStyle = State(initialValue: seed.baseStyle)
        _aiMode = State(initialValue: seed.aiMode)
        _customPrompt = State(initialValue: seed.customPrompt)
        _punctuationEngine = State(initialValue: seed.punctuationEngine)
        _grammarEngine = State(initialValue: seed.grammarEngine)
        _prosodyEnabled = State(initialValue: seed.prosodyPunctuationEnabled)
        _codeSpeakEnabled = State(initialValue: seed.codeSpeakEnabled)
        _codeSpeakWrapBackticks = State(initialValue: seed.codeSpeakWrapBackticks)
        _instantPasteSilentUpgrade = State(initialValue: seed.instantPasteSilentUpgrade)
    }

    var body: some View {
        let palette = model.activeTheme.resolvedPalette(for: colorScheme)
        let accent = Color(themeColor: palette.accentGraphic)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(initialStyle == nil ? "Create Custom Style" : "Edit Custom Style")
                        .font(.headline)
                    Text("Bundle your preferred local polish, AI rewrite mode, and formatting rules into a reusable 1-click style.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Snapshot Current") {
                    let snap = model.snapshotCurrentSettingsAsCustomStyle(name: name)
                    baseStyle = snap.baseStyle
                    aiMode = snap.aiMode
                    punctuationEngine = snap.punctuationEngine
                    grammarEngine = snap.grammarEngine
                    prosodyEnabled = snap.prosodyPunctuationEnabled
                    codeSpeakEnabled = snap.codeSpeakEnabled
                    codeSpeakWrapBackticks = snap.codeSpeakWrapBackticks
                    instantPasteSilentUpgrade = snap.instantPasteSilentUpgrade
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .help("Copy all active settings from your Dictation tab into this style")
            }

            Divider().opacity(0.35)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Style Name")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("e.g. Slack Casual, Code Review, Executive Brief", text: $name)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI Rewrite Tier")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Picker("AI Rewrite Tier", selection: $aiMode) {
                            ForEach(CustomStyleAIMode.allCases, id: \.self) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    if aiMode != .zeroLLM {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Base Tone")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Picker("Base Tone", selection: $baseStyle) {
                                ForEach(StyleProfile.allCases, id: \.self) { style in
                                    Text(style.displayName).tag(style)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Custom AI Instructions (Optional)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextEditor(text: $customPrompt)
                                .font(.system(.callout))
                                .frame(height: 68)
                                .padding(6)
                                .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                            Text("Example: “Write in crisp lowercase Slack style with bullet points for multi-part lists.”")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Local Polish & Intelligence Options")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        HStack {
                            Text("Punctuation Engine")
                                .font(.callout)
                            Spacer()
                            Picker("Punctuation", selection: $punctuationEngine) {
                                ForEach(LocalPunctuationEngine.allCases, id: \.self) { engine in
                                    Text(engine.shortLabel).tag(engine)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 260)
                        }

                        HStack {
                            Text("Grammar Engine")
                                .font(.callout)
                            Spacer()
                            Picker("Grammar", selection: $grammarEngine) {
                                ForEach(LocalGrammarEngine.allCases, id: \.self) { engine in
                                    Text(engine.shortLabel).tag(engine)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 260)
                        }

                        Toggle("Prosody-aware punctuation (? / ! / …)", isOn: $prosodyEnabled)
                            .font(.callout)
                        Toggle("Live Repo / Git-Aware Code Speak", isOn: $codeSpeakEnabled)
                            .font(.callout)
                        if codeSpeakEnabled {
                            Toggle("Wrap matched filenames & symbols in backticks", isOn: $codeSpeakWrapBackticks)
                                .font(.caption)
                                .padding(.leading, 18)
                        }
                        if aiMode == .alwaysAI {
                            Toggle("Instant Paste + Silent AI Upgrade", isOn: $instantPasteSilentUpgrade)
                                .font(.callout)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)
                }
            }

            Divider().opacity(0.35)

            HStack {
                if let existing = initialStyle {
                    Button("Delete Style", role: .destructive) {
                        model.deleteCustomStyle(id: existing.id)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button(initialStyle == nil ? "Save & Activate Style" : "Save Style") {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalName = trimmedName.isEmpty ? "Custom Style \(model.preferences.nextGenVoice.customDictationStyles.count + 1)" : trimmedName
                    let style = CustomDictationStyle(
                        id: initialStyle?.id ?? UUID().uuidString,
                        name: finalName,
                        baseStyle: aiMode == .zeroLLM ? .raw : baseStyle,
                        aiMode: aiMode,
                        customPrompt: customPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                        punctuationEngine: punctuationEngine,
                        grammarEngine: grammarEngine,
                        prosodyPunctuationEnabled: prosodyEnabled,
                        codeSpeakEnabled: codeSpeakEnabled,
                        codeSpeakWrapBackticks: codeSpeakWrapBackticks,
                        instantPasteSilentUpgrade: instantPasteSilentUpgrade
                    )
                    model.saveCustomStyle(style, activate: true)
                    dismiss()
                }
                .buttonStyle(OmniProminentButtonStyle(tint: accent, size: .regular))
            }
        }
        .padding(18)
        .frame(width: 540, height: 560)
        .themeWindowBackground(model.activeTheme)
    }
}
