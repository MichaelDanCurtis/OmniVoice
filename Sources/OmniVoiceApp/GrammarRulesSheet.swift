import OmniVoiceCore
import SwiftUI

/// Unified, searchable fine-tuning panel for ALL local dictation & grammar rules:
/// 1. Spoken Dictation & Formatting Rules (self-corrections, spoken punctuation, lists/bullets, fillers, commas)
/// 2. macOS Native Spell & Grammar Rules (`NSSpellChecker` grammar, spelling, autocorrect, proper noun guard)
/// 3. Harper Rust Individual Rules (every curated `harper-core` rule fetched live, including `AvoidCurses` profanity filter)
struct GrammarRulesSheet: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case quick = "Dictation & macOS"
        case harper = "Harper Rust Rules"
        var id: String { rawValue }
    }

    enum HarperFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case enabled = "Enabled"
        case disabled = "Disabled"
        case modified = "Custom"
        var id: String { rawValue }
    }

    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeTab: SectionTab = .quick
    @State private var harperSearch: String = ""
    @State private var harperFilter: HarperFilter = .all

    private var polish: LocalStreamPolishConfiguration {
        model.preferences.localStreamPolish
    }

    private var accent: Color {
        Color(themeColor: model.activeTheme.resolvedPalette(for: colorScheme).accentGraphic)
    }

    private var filteredHarperRules: [GrammarRuleInfo] {
        let query = harperSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return model.harperGrammarRules.filter { rule in
            let effectiveEnabled = polish.harperRuleOverrides[rule.id] ?? rule.defaultEnabled
            let isModified = polish.harperRuleOverrides[rule.id] != nil
            switch harperFilter {
            case .all: break
            case .enabled: guard effectiveEnabled else { return false }
            case .disabled: guard !effectiveEnabled else { return false }
            case .modified: guard isModified else { return false }
            }
            if query.isEmpty { return true }
            return rule.id.lowercased().contains(query)
                || rule.displayName.lowercased().contains(query)
                || rule.description.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.below.rectangle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rules & Fine-Tuning")
                        .font(.headline)
                    Text("Toggle individual Dictation, macOS Native, and Harper Rust rules — changes apply immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if polish.customizedRuleCount > 0 {
                    OmniStatusPill(
                        title: "\(polish.customizedRuleCount) Custom",
                        tint: accent,
                        systemImage: "wrench.and.screwdriver.fill",
                        theme: model.activeTheme
                    )
                }
            }

            // Section Picker
            Picker("Section", selection: $activeTab) {
                Text("Dictation & macOS").tag(SectionTab.quick)
                Text("Harper Rust Rules (\(model.harperGrammarRules.count))").tag(SectionTab.harper)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Divider().opacity(0.35)

            if activeTab == .quick {
                quickRulesPane
            } else {
                harperRulesPane
            }

            Divider().opacity(0.35)

            // Footer
            HStack {
                Button("Reset All to Defaults") {
                    model.resetAllLocalPolishRulesToDefaults()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(polish.customizedRuleCount == 0)

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .buttonStyle(OmniProminentButtonStyle(tint: accent, size: .regular))
            }
        }
        .padding(18)
        .frame(width: 660, height: 600)
        .themeWindowBackground(model.activeTheme)
        .task {
            await model.loadHarperGrammarRules()
        }
    }

    // MARK: - Tab 1: Dictation, Safety & macOS Native Rules

    private var quickRulesPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Featured Safety Toggle
                VStack(alignment: .leading, spacing: 8) {
                    Label("Work-Safe Speech Guard", systemImage: "shield.checkered")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)

                    let censorProfanityBinding = Binding<Bool>(
                        get: { polish.harperRuleOverrides["AvoidCurses"] ?? false },
                        set: { model.setHarperRuleOverride(id: "AvoidCurses", enabled: $0, defaultEnabled: false) }
                    )
                    ruleToggleRow(
                        title: "Censor Profanity (Harper AvoidCurses)",
                        detail: "Replaces curse words with **** automatically (Off by default — flip On for work calls, Slack, or client emails).",
                        isOn: censorProfanityBinding
                    )
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .themeSurface(model.activeTheme, cornerRadius: 12, strong: false)

                // Spoken Dictation & Formatting Rules
                VStack(alignment: .leading, spacing: 10) {
                    Label("Dictation & Formatting Rules", systemImage: "waveform.and.mic")
                        .font(.subheadline.weight(.semibold))

                    ruleToggleRow(
                        title: "Spoken Self-Corrections",
                        detail: "Resolves inline repairs like “actually scratch that…”, “no wait…”, and “I mean…”.",
                        isOn: Binding(
                            get: { polish.selfCorrectionEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.selfCorrectionEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "Spoken Punctuation Commands",
                        detail: "Converts spoken “comma”, “period”, “question mark”, “new line”, and “new paragraph”.",
                        isOn: Binding(
                            get: { polish.spokenPunctuationEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.spokenPunctuationEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "Smart Numbered Lists & Bullet Points",
                        detail: "Formats “One, … Two, … Three, …” into 1. 2. 3. and “Make bullet points…” into - bullets.",
                        isOn: Binding(
                            get: { polish.smartListsAndBulletsEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.smartListsAndBulletsEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "Strip Hesitation Fillers (um, uh, er)",
                        detail: "Automatically removes spoken filler sounds in Neutral, Professional, Concise, and Expanded styles.",
                        isOn: Binding(
                            get: { polish.stripHesitationFillersEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.stripHesitationFillersEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "Collapse Accidental Doubled Words",
                        detail: "Fixes stutters like “the the” or “we we” automatically.",
                        isOn: Binding(
                            get: { polish.collapseDoubledWordsEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.collapseDoubledWordsEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "Introductory & Clause Commas",
                        detail: "Adds natural commas after openers (“However,”, “For example,”) and before independent clauses.",
                        isOn: Binding(
                            get: { polish.introductoryAndClauseCommasEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.introductoryAndClauseCommasEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "Auto Terminal Punctuation (. / ?)",
                        detail: "Adds a closing period or question mark when finalizing an utterance.",
                        isOn: Binding(
                            get: { polish.autoTerminalPunctuationEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.autoTerminalPunctuationEnabled = val } }
                        )
                    )
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .themeSurface(model.activeTheme, cornerRadius: 12, strong: false)

                // macOS Native NSSpellChecker Rules
                VStack(alignment: .leading, spacing: 10) {
                    Label("macOS Native Grammar & Spelling (NSSpellChecker)", systemImage: "apple.logo")
                        .font(.subheadline.weight(.semibold))

                    ruleToggleRow(
                        title: "macOS Grammar Checking",
                        detail: "Applies Apple's native sentence-level grammar corrections.",
                        isOn: Binding(
                            get: { polish.macOSGrammarEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.macOSGrammarEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "macOS Spelling Auto-Correction",
                        detail: "Fixes misspelled single words using macOS en_US dictionary.",
                        isOn: Binding(
                            get: { polish.macOSSpellingEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.macOSSpellingEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "macOS Text Auto-Substitutions",
                        detail: "Applies macOS system text corrections (e.g. missing apostrophes like “dont” → “don't”).",
                        isOn: Binding(
                            get: { polish.macOSAutocorrectEnabled },
                            set: { val in model.updateLocalStreamPolish { $0.macOSAutocorrectEnabled = val } }
                        )
                    )
                    ruleToggleRow(
                        title: "Protect Capitalized Proper Nouns",
                        detail: "Prevents macOS spellcheck from overwriting capitalized brand names, people, and project names.",
                        isOn: Binding(
                            get: { polish.macOSProtectCapitalizedWords },
                            set: { val in model.updateLocalStreamPolish { $0.macOSProtectCapitalizedWords = val } }
                        )
                    )
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .themeSurface(model.activeTheme, cornerRadius: 12, strong: false)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Tab 2: Searchable Harper Rust Individual Rules

    private var harperRulesPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Search \(model.harperGrammarRules.count) Harper rules (e.g. curse, comma, spelling, passive)…", text: $harperSearch)
                    .textFieldStyle(.roundedBorder)

                Picker("Filter", selection: $harperFilter) {
                    ForEach(HarperFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 245)
            }

            if model.isLoadingHarperRules && model.harperGrammarRules.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading Harper Rust rules from local engine…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.harperGrammarRules.isEmpty {
                VStack(spacing: 8) {
                    Text("Local engine rules unavailable")
                        .font(.callout.weight(.medium))
                    Button("Retry") {
                        Task { await model.loadHarperGrammarRules() }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(filteredHarperRules) { rule in
                            let isEnabled = polish.harperRuleOverrides[rule.id] ?? rule.defaultEnabled
                            let isModified = polish.harperRuleOverrides[rule.id] != nil

                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(rule.displayName)
                                            .font(.callout.weight(.medium))
                                        Text(rule.id)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                        if isModified {
                                            Text("CUSTOM")
                                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                                .foregroundStyle(accent)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(accent.opacity(0.14), in: Capsule())
                                        }
                                    }
                                    Text(rule.description)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                Toggle("", isOn: Binding(
                                    get: { isEnabled },
                                    set: { newValue in
                                        model.setHarperRuleOverride(
                                            id: rule.id,
                                            enabled: newValue,
                                            defaultEnabled: rule.defaultEnabled
                                        )
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .themeSurface(model.activeTheme, cornerRadius: 9, strong: false, interactive: false)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func ruleToggleRow(title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}
