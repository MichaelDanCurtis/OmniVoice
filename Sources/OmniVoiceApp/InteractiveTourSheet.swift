import OmniVoiceCore
import SwiftUI

/// Describes one individual control/option inside a Settings section for the
/// Tour's "Learn more about this section" deep-dive breakdown.
struct SettingsTourOptionDetail: Identifiable {
    let id: String
    let icon: String
    let name: String
    let explanation: String

    init(_ name: String, icon: String, _ explanation: String) {
        self.id = name
        self.icon = icon
        self.name = name
        self.explanation = explanation
    }
}

/// Live, in-place interactive tour step definition.
/// Instead of blocking Settings with a modal dialog, each step automatically navigates
/// to the real Settings tab, scrolls to the target card, and highlights it live so the
/// user can see and click the actual controls right underneath the compact coachmark bar.
enum SettingsTourStep: Int, CaseIterable, Identifiable {
    case dictationStylesAndRules = 0
    case powerWorkflowsAndStudio
    case hotkeysAndMouse
    case modelsAndHelpIcons
    case liveTranslation
    case unifiedAIAndCommandMode

    var id: Int { rawValue }

    var tabRawValue: String {
        switch self {
        case .dictationStylesAndRules, .powerWorkflowsAndStudio: "dictation"
        case .hotkeysAndMouse: "appearance"
        case .modelsAndHelpIcons: "models"
        case .liveTranslation: "translation"
        case .unifiedAIAndCommandMode: "integrations"
        }
    }

    var targetAnchorID: String {
        switch self {
        case .dictationStylesAndRules: "tour.dictation.core"
        case .powerWorkflowsAndStudio: "tour.dictation.workflows"
        case .hotkeysAndMouse: "tour.personalize.shortcuts"
        case .modelsAndHelpIcons: "tour.models.speech"
        case .liveTranslation: "tour.translate.main"
        case .unifiedAIAndCommandMode: "tour.ai.default"
        }
    }

    var icon: String {
        switch self {
        case .dictationStylesAndRules: "waveform.and.mic"
        case .powerWorkflowsAndStudio: "point.3.connected.trianglepath.dotted"
        case .hotkeysAndMouse: "keyboard.badge.ellipsis"
        case .modelsAndHelpIcons: "shippingbox.fill"
        case .liveTranslation: "globe"
        case .unifiedAIAndCommandMode: "sparkles"
        }
    }

    var title: String {
        switch self {
        case .dictationStylesAndRules: "Cleanup Styles & Fine-Grained Rules"
        case .powerWorkflowsAndStudio: "Target-Lock, Time Machine & Flow Studio"
        case .hotkeysAndMouse: "Unified Hotkeys & Mouse Controls"
        case .modelsAndHelpIcons: "On-Device Models & ? Explanations"
        case .liveTranslation: "Zero-Config Live Translation"
        case .unifiedAIAndCommandMode: "Default AI, Per-Task Routing & Command Mode"
        }
    }

    var pointerText: String {
        switch self {
        case .dictationStylesAndRules:
            "Look right below: pick Pure for instant zero-LLM dictation, click + New Style to save your own preset, or click Configure Rules… to toggle Work-Safe profanity guard, macOS spellcheck, and all 971 Harper rules."
        case .powerWorkflowsAndStudio:
            "Highlighted below: bind custom hotkeys to 15s Retro-Capture, Target-Lock (pin voice to one box until Enter), Ember Walkie-Talkie, or launch the resizable Voice Flow Studio."
        case .hotkeysAndMouse:
            "Every keyboard shortcut and extra mouse button in OmniCadence lives here in one place — click Record on any row to rebind immediately."
        case .modelsAndHelpIcons:
            "Parakeet CoreML runs natively on the Apple Neural Engine (~66 MB RAM). Click any ? icon on a model card for a plain-English explanation, or download Qwen3 MLX & Diarization below."
        case .liveTranslation:
            "The banner below shows your active translation engine and all 30 ready languages. Click a flag chip to toggle live translation, or say “in Spanish, …” inline anytime."
        case .unifiedAIAndCommandMode:
            "Pick one AI engine everywhere — or flip on “Use different AI engines per task” to mix Claude, Codex, Local MLX, and APIs for Ask AI vs. Command Mode right below."
        }
    }

    var quickActionTitle: String? {
        switch self {
        case .dictationStylesAndRules: "Open Rules…"
        case .powerWorkflowsAndStudio: "Open Flow Studio…"
        default: nil
        }
    }

    /// Complete option-by-option breakdown shown when the user clicks "Learn more about this section".
    var optionBreakdowns: [SettingsTourOptionDetail] {
        switch self {
        case .dictationStylesAndRules:
            return [
                SettingsTourOptionDetail(
                    "ASR Provider & Microphone",
                    icon: "mic.fill",
                    "Chooses which on-device speech model transcribes your voice (Parakeet TDT CoreML is fastest on Apple Neural Engine) and which input microphone to capture from."
                ),
                SettingsTourOptionDetail(
                    "Mute background audio while dictating",
                    icon: "speaker.slash.fill",
                    "Automatically silences music, videos, or system playback the instant you hold your dictation key, then restores audio on release."
                ),
                SettingsTourOptionDetail(
                    "Cleanup Style (Neutral / Professional / Concise / Expanded / Pure)",
                    icon: "text.badge.star",
                    "Pure skips LLMs completely for sub-15 ms direct dictation + local polish. Neutral fixes grammar lightly; Professional, Concise, and Expanded rewrite tone & structure when Smart AI Cleanup is enabled."
                ),
                SettingsTourOptionDetail(
                    "+ New Style… (Custom Dictation Styles)",
                    icon: "plus.circle.fill",
                    "Snapshot your favorite combination of base tone, AI mode, custom instructions, punctuation engine, and grammar engine as a reusable named style."
                ),
                SettingsTourOptionDetail(
                    "Smart AI cleanup (LLM)",
                    icon: "sparkles",
                    "Enables an optional AI rewrite pass (via your Default AI Engine, Local MLX, CLI Agent, or API) for deeper semantic formatting and tone polish in non-Pure styles."
                ),
                SettingsTourOptionDetail(
                    "Live type draft into cursor",
                    icon: "keyboard",
                    "Streams live draft text directly into plain native macOS text fields while you're still talking, then swaps in the polished final text on release."
                ),
                SettingsTourOptionDetail(
                    "Punctuation Engine (Off / Fast Rules / CoreML ANE)",
                    icon: "textformat",
                    "Off leaves raw speech-model output untouched; Fast Rules adds commas, lists, and question marks in <1 ms; CoreML ANE runs Lark neural punctuation on Metal GPU in ~15 ms with zero word rewrites."
                ),
                SettingsTourOptionDetail(
                    "Grammar Engine (Off / Harper / macOS / Both) & Configure Rules…",
                    icon: "slider.horizontal.below.rectangle",
                    "Runs offline Harper Rust (<2 ms) and/or Apple NSSpellChecker (~8 ms). Click Configure Rules… to toggle Work-Safe profanity censoring (AvoidCurses), 7 dictation rules, 4 macOS checks, and all 971 individual Harper lints."
                ),
                SettingsTourOptionDetail(
                    "Restore commas & punctuation live in the voice stream",
                    icon: "waveform",
                    "Applies live punctuation and capitalization to the floating caption overlay as you speak so captions read cleanly in real time."
                ),
                SettingsTourOptionDetail(
                    "Use active window words as temporary vocabulary hints",
                    icon: "macwindow",
                    "Reads visible terms from your foreground app (project names, people, filenames) as temporary hints so brand and code names spell right on the first try."
                ),
            ]

        case .powerWorkflowsAndStudio:
            return [
                SettingsTourOptionDetail(
                    "Instant Paste + Silent AI Upgrade",
                    icon: "bolt.fill",
                    "In Professional, Concise, and Expanded styles, immediately inserts the <15 ms local polish at your cursor, then silently upgrades it in place if AI finishes before you start typing."
                ),
                SettingsTourOptionDetail(
                    "Prosody-aware punctuation (? / ! / …)",
                    icon: "waveform.path.ecg",
                    "Measures pitch rise, emphasis, and trailing pause cadence directly from your 16 kHz mic buffer in <1 ms to detect questions and exclamations from how you say them."
                ),
                SettingsTourOptionDetail(
                    "Live Repo / Git-Aware Code Speak",
                    icon: "chevron.left.forwardslash.chevron.right",
                    "When dictating inside an IDE or terminal, indexes files and symbols in the active git repo so spoken names format automatically like AppDelegate.swift and finishDictation (optionally wrapped in backticks)."
                ),
                SettingsTourOptionDetail(
                    "15-Second Time Machine Retro-Capture",
                    icon: "clock.arrow.circlepath",
                    "Opt-in, RAM-only rolling 15-second mic buffer (never written to disk, auto-pauses during calls). Hit your shortcut (default ⌃⌥R) to transcribe something great you just said out loud."
                ),
                SettingsTourOptionDetail(
                    "Local Speaker Voiceprint Memory",
                    icon: "person.wave.2.fill",
                    "Opt-in, local-only (0600 file, never uploaded). Renaming a speaker in a meeting transcript enrolls their voiceprint to auto-label them in future calls."
                ),
                SettingsTourOptionDetail(
                    "Target-Locked Dictation (Until Enter)",
                    icon: "lock.rectangle.on.rectangle",
                    "Click any text box and press your Target-Lock hotkey (default ⌃⌥L) or mouse button to pin voice-to-text onto that specific box — even if you look elsewhere — until you press Enter or Esc."
                ),
                SettingsTourOptionDetail(
                    "Chained Voice Action Macros & Flow Studio…",
                    icon: "point.3.connected.trianglepath.dotted",
                    "Multi-step workflows triggered by voice phrases (“file a bug”, “quick note this”) or custom hotkeys. Open Flow Studio to drag nodes, wire steps, scroll/zoom, and draft prompts with Ask AI."
                ),
                SettingsTourOptionDetail(
                    "Ember Walkie-Talkie Mode",
                    icon: "flame.fill",
                    "Hands-free back-and-forth voice loop with Ember. Start via voice (“walkie talkie with ember”), the Start Loop button, or your custom keyboard/mouse shortcut; optionally speaks replies aloud."
                ),
                SettingsTourOptionDetail(
                    "Mic & Voice Profiler + Personal Dictionary",
                    icon: "book.closed.fill",
                    "15-second guided mic calibration tunes noise floor & pitch baseline per mic. Personal Dictionary preserves custom terms and automatically learns corrections when you fix a misheard word."
                ),
            ]

        case .hotkeysAndMouse:
            return [
                SettingsTourOptionDetail(
                    "Signature Looks, Visual Look & Color Palette",
                    icon: "paintpalette.fill",
                    "Mix any of 11 structural looks (Liquid Glass, Studio Pro, Omni Glass, etc.) with 41 color palettes and System/Dark/Light appearance."
                ),
                SettingsTourOptionDetail(
                    "Waveform Style, Commit Trail & Drawer Side",
                    icon: "sparkles",
                    "Choose the listening visualizer, pick the text-landing animation (Magic Poof, Comet Trail, Glyph Stream, Beam Snap), tune Trail Size/Speed, and dock the side drawer Left or Right."
                ),
                SettingsTourOptionDetail(
                    "Listening HUD Glass Opacity",
                    icon: "circle.lefthalf.filled",
                    "Adjusts how translucent vs. frosted the floating live caption HUD appears over your apps."
                ),
                SettingsTourOptionDetail(
                    "Recording Cues",
                    icon: "speaker.wave.2.fill",
                    "Plays subtle start/stop/empty audio cues with selectable sound sets, volume slider, and instant preview buttons."
                ),
                SettingsTourOptionDetail(
                    "Dictation Hotkey & Alternate Hotkeys",
                    icon: "keyboard",
                    "Hold to push-to-talk, or double-tap to latch hands-free. Add extra alternate shortcuts (including modifier-only chords like ⌃⌥) if you switch keyboards."
                ),
                SettingsTourOptionDetail(
                    "Style Hotkey, Hot Menu & Transcript Cache",
                    icon: "command",
                    "Style cycles cleanup styles; Hot Menu opens the directional quick radial/bar (click Advanced to customize all 4 directions); Transcript Cache opens your recent dictation picker."
                ),
                SettingsTourOptionDetail(
                    "Power Mode & Per-Macro Hotkeys",
                    icon: "bolt.circle.fill",
                    "Record custom keyboard shortcuts for 15s Retro-Capture, Target-Lock, Ember Walkie-Talkie, Command Mode, and every individual Chained Voice Action Macro."
                ),
                SettingsTourOptionDetail(
                    "Mouse Controls (Extra Side/Thumb Buttons)",
                    icon: "computermouse.fill",
                    "Single-line toggles + button recorders for Push-to-Talk, Cache Picker, Target-Lock, Retro-Capture, and Walkie-Talkie. Left, right, and middle clicks are always left untouched."
                ),
            ]

        case .modelsAndHelpIcons:
            return [
                SettingsTourOptionDetail(
                    "Service Mode (Cloud / Outbound)",
                    icon: "cloud.bolt.fill",
                    "Optional toggle to offload speech-to-text to Deepgram or OpenAI and LLM tasks to your existing cloud subscriptions instead of running locally."
                ),
                SettingsTourOptionDetail(
                    "Parakeet TDT CoreML (Neural Engine)",
                    icon: "cpu.fill",
                    "Recommended default ASR model: runs natively in-process on Apple Neural Engine (~66 MB active RAM, zero Python) with sub-100 ms dictation."
                ),
                SettingsTourOptionDetail(
                    "LiquidAI LFM3 Audio & Apple Speech",
                    icon: "waveform",
                    "Download LiquidAI LFM3 Audio (ONNX) for local end-to-end speech + translation on-device, or switch to built-in Apple Speech Recognition for instant zero-download multilingual dictation."
                ),
                SettingsTourOptionDetail(
                    "Smart AI Cleanup & Translation Models (Apple Silicon MLX)",
                    icon: "sparkles",
                    "Local Qwen3 models running via MLX-Swift. Qwen3 1.7B (~968 MB) powers fast on-device Live Translation and private Smart AI Cleanup; Qwen3 4B (~2.3 GB) gives richer rewrites."
                ),
                SettingsTourOptionDetail(
                    "Dual-Track Meeting Recording & Voiceprint Memory",
                    icon: "person.2.wave.2",
                    "Captures your microphone and system audio on separate tracks so local Parakeet CoreML, Deepgram, or OpenAI automatically separates You vs. Remote speakers, with opt-in local voiceprint labeling."
                ),
                SettingsTourOptionDetail(
                    "Managed Model Storage & ? Info Icons",
                    icon: "folder.fill",
                    "Models download directly into your managed local cache with one-click cleanup and automatic idle RAM unloading. Click any ? icon on a card anytime for a quick plain-English refresher."
                ),
            ]

        case .liveTranslation:
            return [
                SettingsTourOptionDetail(
                    "Translation Readiness Banner",
                    icon: "checkmark.seal.fill",
                    "Shows at a glance which engine is powering translation (LiquidAI LFM3, Apple Silicon MLX Qwen3, or your AI Engine) and how many languages are ready — or jumps straight to Models if none is installed."
                ),
                SettingsTourOptionDetail(
                    "Translate dictated speech (Global Toggle)",
                    icon: "globe",
                    "When On, every dictation is automatically translated into your chosen target language. Leave it Off for normal English dictation and use inline phrases (“in Spanish, …”) whenever you want a one-off translation."
                ),
                SettingsTourOptionDetail(
                    "Quick Target Language Chips",
                    icon: "flag.fill",
                    "One-click flag buttons (ES, FR, JA, DE, ZH, IT, PT, KO). Clicking a flag turns Live Translation On for that language; clicking the active flag again turns Live Translation Off."
                ),
                SettingsTourOptionDetail(
                    "Translate To (30 Languages)",
                    icon: "character.bubble.fill",
                    "Sets the active target language from all 30 supported languages (and you can click the ? next to the Ready badge to view the full list)."
                ),
                SettingsTourOptionDetail(
                    "Quick Bar Languages (Slots 1–4)",
                    icon: "rectangle.grid.1x2.fill",
                    "Customizes the 4 favorite languages shown inside your floating Crystal Quick Bar when you hold the Hot Menu shortcut."
                ),
                SettingsTourOptionDetail(
                    "Test & Validate Translation",
                    icon: "wrench.and.screwdriver.fill",
                    "Run live Test Translation and Validate Languages checks against your active translation engine."
                ),
            ]

        case .unifiedAIAndCommandMode:
            return [
                SettingsTourOptionDetail(
                    "Default AI Engine (Auto / AI Agent / API / OAuth / Local MLX)",
                    icon: "sparkles",
                    "Sets the primary AI brain used across OmniCadence. Inactive provider sections automatically tuck away so you only see what matters for your selected mode."
                ),
                SettingsTourOptionDetail(
                    "Use different AI engines per task",
                    icon: "arrow.triangle.branch",
                    "Flip this On to assign separate engines for Dictation Cleanup, Ask AI, Command Mode (Computer Use), and Live Translation — e.g. Local MLX for cleanup and Claude/Codex for Ask AI."
                ),
                SettingsTourOptionDetail(
                    "Command Mode (Built-in Native Computer-Use)",
                    icon: "command.square.fill",
                    "Say “go into command mode” (or press your custom hotkey) to click, type, switch windows, and control macOS hands-free using native Accessibility + CGEvent."
                ),
                SettingsTourOptionDetail(
                    "Agent Configurations (CLI Auto-Detection)",
                    icon: "terminal.fill",
                    "Automatically detects installed CLI subscriptions on your PATH (Claude, Gemini, Codex, Antigravity, Copilot, OpenCode, Goose, Kimi, Inferno) — no extra API keys required."
                ),
                SettingsTourOptionDetail(
                    "API & OAuth Configurations",
                    icon: "key.fill",
                    "Connect OpenAI, Anthropic, OpenRouter, custom OpenAI-compatible gateways, or OAuth providers (Claude Pro/Max, Codex, GitHub Copilot) with keys stored securely in macOS Keychain."
                ),
                SettingsTourOptionDetail(
                    "Ember & Inferno Integration",
                    icon: "flame.fill",
                    "Always lets you say “ember” to summon Ember.app. Flip “Override Ask AI to delegate to Ember” On only if you want “ask ai …” and Ask AI Workspace routed to Ember instead of your Default AI."
                ),
                SettingsTourOptionDetail(
                    "Voice Patterns, Voice Edit & Voice Snippets",
                    icon: "quote.bubble.fill",
                    "Bind spoken keywords (“ask claude …”), transform highlighted text by voice, enable per-app Auto-Tone, and define reusable voice snippets with {{date}}, {{time}}, and {{clipboard}}."
                ),
            ]
        }
    }
}

/// Compact floating coachmark bar docked at the top of SettingsView while a live tour is active.
/// Never covers or blocks the controls underneath so the user can interact with the highlighted
/// Settings controls directly, with an expandable "Learn more about this section" deep dive.
struct SettingsLiveTourBanner: View {
    let step: SettingsTourStep
    let theme: OmniVoiceTheme
    let onBack: () -> Void
    let onNext: () -> Void
    let onQuickAction: (() -> Void)?
    let onExit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showSectionBreakdown = false

    private var activeAccent: Color {
        Color(themeColor: theme.resolvedPalette(for: colorScheme).accentGraphic)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: step.icon)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(activeAccent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("GUIDED TOUR · STEP \(step.rawValue + 1) OF \(SettingsTourStep.allCases.count)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(activeAccent)
                        HStack(spacing: 4) {
                            ForEach(SettingsTourStep.allCases) { s in
                                Capsule()
                                    .fill(s == step ? activeAccent : Color.primary.opacity(0.2))
                                    .frame(width: s == step ? 16 : 5, height: 5)
                            }
                        }
                    }
                    Text(step.title)
                        .font(.callout.weight(.semibold))
                }

                Spacer(minLength: 8)

                if let actionTitle = step.quickActionTitle, let onQuickAction {
                    Button(actionTitle) {
                        onQuickAction()
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                }

                if step.rawValue > 0 {
                    Button {
                        onBack()
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                }

                if step.rawValue < SettingsTourStep.allCases.count - 1 {
                    Button {
                        onNext()
                    } label: {
                        HStack(spacing: 3) {
                            Text("Next")
                            Image(systemName: "chevron.right")
                        }
                    }
                    .buttonStyle(OmniProminentButtonStyle(tint: activeAccent, size: .mini))
                } else {
                    Button("Finish") {
                        onExit()
                    }
                    .buttonStyle(OmniProminentButtonStyle(tint: activeAccent, size: .mini))
                }

                Button {
                    onExit()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                .help("Exit Guided Tour")
            }

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(activeAccent)
                    .padding(.top, 1)
                Text(step.pointerText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Expandable option-by-option breakdown toggle
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        showSectionBreakdown.toggle()
                    }
                } label: {
                    Label(
                        showSectionBreakdown
                            ? "Hide section breakdown"
                            : "Learn more about this section (\(step.optionBreakdowns.count) options)",
                        systemImage: showSectionBreakdown ? "chevron.up.circle.fill" : "book.pages.fill"
                    )
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .mini))

                Spacer()

                if showSectionBreakdown {
                    Text("Every control in this section explained")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if showSectionBreakdown {
                Divider().opacity(0.3)

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(step.optionBreakdowns) { item in
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: item.icon)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(activeAccent)
                                    .frame(width: 18, alignment: .center)
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(item.explanation)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 240)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(activeAccent.opacity(colorScheme == .dark ? 0.14 : 0.10))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(activeAccent.opacity(0.65), lineWidth: 1.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .onChange(of: step) { _, _ in
            withAnimation(.snappy(duration: 0.18)) {
                showSectionBreakdown = false
            }
        }
    }
}

/// Highlights the target Settings card/section with a crisp glowing spotlight ring during a live tour step.
struct TourSpotlightModifier: ViewModifier {
    let isHighlighted: Bool
    let accent: Color

    func body(content: Content) -> some View {
        content
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(accent, lineWidth: 2.2)
                        .shadow(color: accent.opacity(0.55), radius: 10)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: isHighlighted)
    }
}

extension View {
    func tourSpotlight(active: Bool, accent: Color) -> some View {
        modifier(TourSpotlightModifier(isHighlighted: active, accent: accent))
    }
}
