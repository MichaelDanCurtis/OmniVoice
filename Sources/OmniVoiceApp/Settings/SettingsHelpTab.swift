import AppKit
import SwiftUI
import OmniVoiceCore

extension SettingsView {
    @ViewBuilder
    var quickReferenceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Help & Guides", systemImage: "questionmark.circle")
                    .font(.headline)
                Spacer()
                Button {
                    navigateToTourStep(.dictationStylesAndRules)
                } label: {
                    Label("Take a Tour", systemImage: "map.fill")
                }
                .buttonStyle(OmniProminentButtonStyle(
                    tint: Color(themeColor: activePalette.accentGraphic),
                    size: .small
                ))
            }

            OmniVoiceHelpGuide(
                theme: model.activeTheme,
                onSelect: { capability in
                    selectedCapability = capability
                }
            )
        }
    }

}

struct CapabilityCatalogView: View {
    let theme: OmniVoiceTheme
    let onSelect: (CapabilityInfo) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
            ForEach(CapabilityInfo.allCases) { capability in
                Button {
                    onSelect(capability)
                } label: {
                    CapabilityCard(capability: capability, theme: theme)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct OmniVoiceHelpGuide: View {
    let theme: OmniVoiceTheme
    let onSelect: (CapabilityInfo) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HelpHeroCard(theme: theme)

            VStack(alignment: .leading, spacing: 8) {
                Text("Capability Reference")
                    .font(.headline)

                CapabilityCatalogView(theme: theme, onSelect: onSelect)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Things You Can Say")
                    .font(.headline)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                    HelpPhraseCard(
                        icon: "text.quote",
                        phrase: "No wait, Thursday at 3 PM.",
                        detail: "Instantly replaces the mistaken clause instead of appending every word you spoke.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "list.bullet",
                        phrase: "Make bullet points. One, build. Two, ship.",
                        detail: "Formats spoken numbered or bulleted lists automatically with zero LLM wait.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "globe",
                        phrase: "In Spanish, see you at five.",
                        detail: "Translates a single utterance inline without toggling global Live Translation.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "sparkle.magnifyingglass",
                        phrase: "Ask Claude, summarize my clipboard.",
                        detail: "Routes spoken prompts directly to any installed CLI agent, API, or Local MLX.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "command.square",
                        phrase: "Go into command mode.",
                        detail: "Controls macOS windows, clicks, and apps hands-free with native Accessibility.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "point.3.connected.trianglepath.dotted",
                        phrase: "File a bug / Quick note this.",
                        detail: "Runs multi-step Voice Action Macros built in Voice Flow Studio.",
                        theme: theme
                    )
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Use It Like This")
                    .font(.headline)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                    ForEach(HelpWorkflow.allCases) { workflow in
                        HelpWorkflowCard(workflow: workflow, theme: theme)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct HelpHeroCard: View {
    let theme: OmniVoiceTheme
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .stroke(Color(themeColor: theme.accentColor).opacity(0.14), lineWidth: 1.4)
                        .frame(width: CGFloat(52 + index * 20), height: CGFloat(52 + index * 20))
                        .scaleEffect(animate && !reduceMotion ? 1.06 : 0.94)
                        .opacity(animate && !reduceMotion ? 0.34 : 0.54)
                        .animation(.easeOut(duration: 0.6 + Double(index) * 0.12), value: animate)
                }

                Image(systemName: "waveform.and.mic")
                    .font(.system(size: 30, weight: .semibold))
                    .themeAccentForeground(theme)
                    .frame(width: 70, height: 70)
                    .whisperBlobSurface(
                        accent: Color(themeColor: theme.accentColor),
                        secondary: Color(themeColor: theme.secondaryAccentColor),
                        tint: Color(themeColor: theme.surfaceTint),
                        fillOpacity: 0.10,
                        edgeOpacity: 0.20,
                        glowOpacity: 0.14,
                        edgeBlurRadius: 1.8,
                        edgeBleed: 4,
                        interactive: true
                    )
            }
            .frame(width: 112, height: 96)

            VStack(alignment: .leading, spacing: 7) {
                Text("Speak once. Use it anywhere.")
                    .font(.title3.weight(.bold))

                Text("OmniCadence listens on your Apple Neural Engine, shows live captions, polishes punctuation & grammar locally in <15 ms, and lands crisp text right at your cursor.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HelpSignalStrip(theme: theme, animate: animate && !reduceMotion)
                    .frame(height: 28)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themeSurface(theme, cornerRadius: 14, strong: true, interactive: false)
        .onAppear {
            animate = true
        }
    }
}

private struct HelpSignalStrip: View {
    let theme: OmniVoiceTheme
    let animate: Bool

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<18, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(themeColor: theme.accentColor).opacity(0.88),
                                Color(themeColor: theme.secondaryAccentColor).opacity(0.40)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 5, height: barHeight(index))
                    .opacity(index % 3 == 0 ? 0.74 : 0.96)
                    .animation(.easeOut(duration: 0.45 + Double(index % 5) * 0.06), value: animate)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let base: CGFloat = [9, 14, 20, 12, 24, 16, 11, 22, 15][index % 9]
        return animate ? base : max(8, base * 0.58)
    }
}

private struct HelpWorkflowCard: View {
    let workflow: HelpWorkflow
    let theme: OmniVoiceTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: workflow.systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .themeAccentForeground(theme)
                    .frame(width: 30, height: 30)
                    .themePillSurface(theme, interactive: false)

                VStack(alignment: .leading, spacing: 2) {
                    Text(workflow.title)
                        .font(.callout.weight(.semibold))
                    Text(workflow.kicker)
                        .font(.caption2.weight(.semibold))
                        .themeAccentForeground(theme)
                        .textCase(.uppercase)
                }

                Spacer(minLength: 0)
            }

            Text(workflow.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(workflow.example)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(themeColor: theme.surfaceTint).opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 154, alignment: .topLeading)
        .themeSurface(theme, cornerRadius: 10, strong: false)
    }
}

private struct HelpPhraseCard: View {
    let icon: String
    let phrase: String
    let detail: String
    let theme: OmniVoiceTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .themeAccentForeground(theme)
                    .frame(width: 30, height: 30)
                    .themePillSurface(theme, interactive: false)

                Text("Say This")
                    .font(.caption2.weight(.semibold))
                    .themeAccentForeground(theme)
                    .textCase(.uppercase)

                Spacer(minLength: 0)
            }

            Text(phrase)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(themeColor: theme.surfaceTint).opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 136, alignment: .topLeading)
        .themeSurface(theme, cornerRadius: 10, strong: false)
    }
}

private enum HelpWorkflow: String, CaseIterable, Identifiable {
    case dictate
    case translate
    case converse
    case write
    case askAI

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictate:
            "Dictate"
        case .translate:
            "Translate"
        case .converse:
            "Conversation"
        case .write:
            "Editor"
        case .askAI:
            "Ask AI"
        }
    }

    var kicker: String {
        switch self {
        case .dictate:
            "Cursor first"
        case .translate:
            "Local model"
        case .converse:
            "Speaker turns"
        case .write:
            "Notes to docs"
        case .askAI:
            "Context aware"
        }
    }

    var detail: String {
        switch self {
        case .dictate:
            "Hold the dictation hotkey, talk naturally, release to insert polished text at the cursor."
        case .translate:
            "Enable live translation, pick a target language, and OmniCadence captions the translated result."
        case .converse:
            "Record a meeting, split speaker turns when diarization is enabled, then ask questions about the transcript."
        case .write:
            "Capture rough notes by subject, then send the whole subject into the editor as writing context."
        case .askAI:
            "Add conversations, notes, files, images, or audio to a chat and choose the provider/model per session."
        }
    }

    var example: String {
        switch self {
        case .dictate:
            "No wait, make that..."
        case .translate:
            "Translate to French"
        case .converse:
            "What action items did Mike take?"
        case .write:
            "Write a letter using this subject"
        case .askAI:
            "Read this and draft a reply"
        }
    }

    var systemImage: String {
        switch self {
        case .dictate:
            "mic"
        case .translate:
            "globe"
        case .converse:
            "person.2.wave.2"
        case .write:
            "doc.richtext"
        case .askAI:
            "sparkle.magnifyingglass"
        }
    }
}

enum CapabilityDemoKind {
    case dictationFlow
    case captionStream
    case correctionRewrite
    case quoteTransform
    case punctuationLayout
    case commandBranch
    case literalFreeze
    case dictionaryPreserve
    case modelPipeline
    case translationFlow
    case aiRoute
    case conversationStack
}

private struct CapabilityDemoVisual: View {
    let capability: CapabilityInfo
    let theme: OmniVoiceTheme
    let compact: Bool
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool {
        animate && !reduceMotion
    }

    var body: some View {
        ZStack {
            demoBackdrop

            switch capability.demoKind {
            case .dictationFlow:
                dictationFlow
            case .captionStream:
                captionStream
            case .correctionRewrite:
                correctionRewrite
            case .quoteTransform:
                quoteTransform
            case .punctuationLayout:
                punctuationLayout
            case .commandBranch:
                commandBranch
            case .literalFreeze:
                literalFreeze
            case .dictionaryPreserve:
                dictionaryPreserve
            case .modelPipeline:
                modelPipeline
            case .translationFlow:
                translationFlow
            case .aiRoute:
                aiRoute
            case .conversationStack:
                conversationStack
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: compact ? 8 : 12, style: .continuous))
        .onAppear {
            animate = true
        }
    }

    private var demoBackdrop: some View {
        ZStack {
            RoundedRectangle(cornerRadius: compact ? 8 : 12, style: .continuous)
                .fill(Color(themeColor: theme.surfaceTint).opacity(0.12))

            RadialGradient(
                colors: [
                    Color(themeColor: theme.accentColor).opacity(active ? 0.18 : 0.09),
                    .clear
                ],
                center: active ? .topTrailing : .bottomLeading,
                startRadius: 4,
                endRadius: compact ? 64 : 140
            )
            .animation(.easeOut(duration: 0.45), value: active)

            RadialGradient(
                colors: [
                    Color(themeColor: theme.secondaryAccentColor).opacity(active ? 0.14 : 0.07),
                    .clear
                ],
                center: active ? .bottomLeading : .topTrailing,
                startRadius: 4,
                endRadius: compact ? 58 : 120
            )
            .animation(.easeOut(duration: 0.55), value: active)
        }
    }

    private var dictationFlow: some View {
        HStack(spacing: compact ? 8 : 18) {
            demoIcon("mic.fill")
            flowLine
            demoTextPill(active ? "clean text" : "raw speech")
                .offset(x: active ? 0 : -8)
                .opacity(active ? 1 : 0.72)
            flowLine
            demoIcon("cursorarrow.click.2")
        }
        .padding(.horizontal, compact ? 8 : 18)
    }

    private var captionStream: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 9) {
            HStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { index in
                    Capsule()
                        .fill(Color(themeColor: theme.accentColor).opacity(index < (active ? 7 : 4) ? 0.82 : 0.24))
                        .frame(width: compact ? CGFloat(14 + index % 3 * 5) : CGFloat(24 + index % 3 * 8), height: compact ? 5 : 7)
                        .animation(.easeOut(duration: 0.45 + Double(index) * 0.04), value: animate)
                }
            }
            demoTextPill(active ? "captioning live..." : "listening...")
                .frame(maxWidth: compact ? 150 : 260, alignment: .leading)
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var correctionRewrite: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 12) {
            ZStack(alignment: .leading) {
                Text("store")
                    .font(.system(size: compact ? 13 : 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                Rectangle()
                    .fill(Color.red.opacity(0.70))
                    .frame(width: active ? (compact ? 42 : 74) : 4, height: 2)
                    .offset(y: 1)
                    .animation(.easeOut(duration: 0.48), value: animate)
            }
            HStack(spacing: 7) {
                Image(systemName: "arrow.turn.down.right")
                    .themeAccentForeground(theme)
                Text("house")
                    .font(.system(size: compact ? 15 : 28, weight: .bold, design: .rounded))
                    .themeAccentForeground(theme)
                    .scaleEffect(active ? 1 : 0.92)
                    .animation(.spring(response: 0.42, dampingFraction: 0.72), value: animate)
            }
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var quoteTransform: some View {
        HStack(spacing: compact ? 7 : 14) {
            Text(active ? "“" : "quote")
                .font(.system(size: compact ? 18 : 40, weight: .bold, design: .serif))
                .themeAccentForeground(theme)
            demoTextPill("hello Jane")
            Text(active ? "”" : "close")
                .font(.system(size: compact ? 18 : 40, weight: .bold, design: .serif))
                .themeSecondaryAccentForeground(theme)
        }
        .padding(.horizontal, compact ? 8 : 18)
        .animation(.snappy(duration: 0.42), value: animate)
    }

    private var punctuationLayout: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 9) {
            demoLine(width: compact ? 120 : 250)
            demoLine(width: active ? (compact ? 70 : 140) : (compact ? 115 : 230))
            if !compact {
                Spacer(minLength: 3)
            }
            demoLine(width: active ? (compact ? 128 : 260) : (compact ? 46 : 94))
                .offset(y: active ? (compact ? 6 : 12) : 0)
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.62), value: animate)
    }

    private var commandBranch: some View {
        HStack(spacing: compact ? 8 : 18) {
            demoTextPill("Command")
            flowLine
            VStack(spacing: compact ? 5 : 9) {
                demoIcon("safari")
                if !compact {
                    Text("open app")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .offset(y: active ? -6 : 6)
            .animation(.spring(response: 0.52, dampingFraction: 0.76), value: animate)
        }
        .padding(.horizontal, compact ? 8 : 18)
    }

    private var literalFreeze: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(spacing: 7) {
                Image(systemName: "lock.fill")
                    .themeAccentForeground(theme)
                Text("literal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            demoTextPill(compact ? "/Users/michael/..." : "/Users/michael/project && npm run build")
                .font(.caption.monospaced())
                .overlay(alignment: .trailing) {
                    Image(systemName: "checkmark.seal.fill")
                        .themeAccentForeground(theme)
                        .offset(x: compact ? 8 : 10)
                        .opacity(active ? 1 : 0.35)
                }
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dictionaryPreserve: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            demoTextPill("parakeet tdt")
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Image(systemName: "text.book.closed.fill")
                    .themeAccentForeground(theme)
                Text("Parakeet TDT")
                    .font(.system(size: compact ? 13 : 22, weight: .bold, design: .rounded))
                    .themeAccentForeground(theme)
                    .padding(.horizontal, compact ? 8 : 12)
                    .padding(.vertical, compact ? 4 : 7)
                    .background(Color(themeColor: theme.accentColor).opacity(0.15), in: Capsule())
            }
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modelPipeline: some View {
        HStack(spacing: compact ? 5 : 12) {
            pipelineNode("HF", icon: "arrow.down.circle")
            flowLine
            pipelineNode("MLX", icon: "cpu")
            flowLine
            pipelineNode("Ready", icon: "checkmark.circle.fill")
        }
        .padding(.horizontal, compact ? 7 : 16)
    }

    private var translationFlow: some View {
        HStack(spacing: compact ? 6 : 14) {
            demoTextPill("Hello")
            Image(systemName: "globe")
                .font(.system(size: compact ? 17 : 34, weight: .semibold))
                .themeAccentForeground(theme)
                .rotationEffect(.degrees(active ? 8 : -8))
                .animation(.easeOut(duration: 0.45), value: animate)
            demoTextPill(active ? "Hola" : "...")
                .themeAccentForeground(theme)
        }
        .padding(.horizontal, compact ? 8 : 18)
    }

    private var aiRoute: some View {
        HStack(spacing: compact ? 7 : 14) {
            demoIcon("text.bubble")
            flowLine
            demoIcon("sparkles")
                .scaleEffect(active ? 1.06 : 0.96)
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: animate)
            flowLine
            demoTextPill("answer")
        }
        .padding(.horizontal, compact ? 8 : 18)
    }

    private var conversationStack: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            speakerRow("S1", width: compact ? 118 : 250, color: Color(themeColor: theme.accentColor))
            speakerRow("S2", width: compact ? 92 : 200, color: Color(themeColor: theme.secondaryAccentColor))
                .padding(.leading, compact ? 18 : 38)
            speakerRow("S1", width: compact ? 104 : 230, color: Color(themeColor: theme.accentColor))
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .offset(y: active ? 0 : 5)
        .animation(.easeOut(duration: 0.55), value: animate)
    }

    private var flowLine: some View {
        Capsule()
            .fill(Color(themeColor: theme.accentColor).opacity(0.42))
            .frame(width: compact ? 18 : 46, height: 2)
            .overlay(alignment: .trailing) {
                Circle()
                    .fill(Color(themeColor: theme.accentColor))
                    .frame(width: compact ? 4 : 6, height: compact ? 4 : 6)
                    .offset(x: active ? 4 : -14)
                    .animation(.easeOut(duration: 0.45), value: animate)
            }
    }

    private func demoIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: compact ? 17 : 30, weight: .semibold))
            .themeAccentForeground(theme)
            .frame(width: compact ? 34 : 58, height: compact ? 34 : 58)
            .background(Color(themeColor: theme.surfaceTint).opacity(0.16), in: Circle())
            .overlay {
                Circle()
                    .stroke(Color(themeColor: theme.accentColor).opacity(0.22), lineWidth: 1)
            }
    }

    private func demoTextPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: compact ? 11 : 18, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.70)
            .padding(.horizontal, compact ? 8 : 13)
            .padding(.vertical, compact ? 5 : 8)
            .background(.thinMaterial, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .stroke(Color(themeColor: theme.accentColor).opacity(0.20), lineWidth: 1)
            }
    }

    private func demoLine(width: CGFloat) -> some View {
        Capsule()
            .fill(Color(themeColor: theme.accentColor).opacity(0.45))
            .frame(width: width, height: compact ? 6 : 9)
    }

    private func pipelineNode(_ label: String, icon: String) -> some View {
        VStack(spacing: compact ? 3 : 7) {
            Image(systemName: icon)
                .font(.system(size: compact ? 14 : 23, weight: .semibold))
            Text(label)
                .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                .lineLimit(1)
        }
        .themeAccentForeground(theme)
        .frame(width: compact ? 48 : 78, height: compact ? 48 : 78)
        .background(Color(themeColor: theme.surfaceTint).opacity(0.14), in: RoundedRectangle(cornerRadius: compact ? 8 : 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: compact ? 8 : 14, style: .continuous)
                .stroke(Color(themeColor: theme.accentColor).opacity(active ? 0.38 : 0.18), lineWidth: 1)
        }
    }

    private func speakerRow(_ speaker: String, width: CGFloat, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(speaker)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
                .frame(width: compact ? 24 : 34)
            Capsule()
                .fill(color.opacity(0.62))
                .frame(width: active ? width : width * 0.68, height: compact ? 8 : 12)
        }
    }
}

private struct CapabilityCard: View {
    let capability: CapabilityInfo
    let theme: OmniVoiceTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: capability.systemImage)
                    .themeAccentForeground(theme)
                    .frame(width: 18)
                Text(capability.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            CapabilityDemoVisual(capability: capability, theme: theme, compact: true)
                .frame(height: 70)

            Text(capability.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 164, alignment: .topLeading)
        .padding(10)
        .themeSurface(theme, cornerRadius: 8, strong: false)
    }
}

struct CapabilityDetailSheet: View {
    let capability: CapabilityInfo
    let theme: OmniVoiceTheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: capability.systemImage)
                            .font(.title2)
                            .themeAccentForeground(theme)
                            .frame(width: 34, height: 34)
                            .themePillSurface(theme, interactive: false)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(capability.title)
                                .font(.title3.weight(.bold))
                            Text(capability.summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer()
                    }

                    CapabilityDemoVisual(capability: capability, theme: theme, compact: false)
                        .frame(height: 170)
                        .padding(12)
                        .themeSurface(theme, cornerRadius: 14, strong: true, interactive: false)

                    CapabilityDetailBlock(
                        title: "What It Does",
                        text: capability.whatItDoes,
                        systemImage: "sparkles",
                        theme: theme
                    )

                    CapabilityDetailBlock(
                        title: "Say This",
                        lines: capability.sayThis,
                        systemImage: "quote.bubble",
                        theme: theme
                    )

                    CapabilityDetailBlock(
                        title: "What Happens",
                        text: capability.whatHappens,
                        systemImage: "arrow.down.forward.and.arrow.up.backward",
                        theme: theme
                    )
                }
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 620, height: 640)
        .themeWindowBackground(theme)
    }
}

private struct CapabilityDetailBlock: View {
    let title: String
    let text: String?
    let lines: [String]
    let systemImage: String
    let theme: OmniVoiceTheme

    init(title: String, text: String, systemImage: String, theme: OmniVoiceTheme) {
        self.title = title
        self.text = text
        self.lines = []
        self.systemImage = systemImage
        self.theme = theme
    }

    init(title: String, lines: [String], systemImage: String, theme: OmniVoiceTheme) {
        self.title = title
        self.text = nil
        self.lines = lines
        self.systemImage = systemImage
        self.theme = theme
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.callout.weight(.semibold))
                .themeAccentForeground(theme)

            if let text {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .background(Color(themeColor: theme.surfaceTint).opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themeSurface(theme, cornerRadius: 10, strong: false, interactive: false)
    }
}

enum CapabilityInfo: String, CaseIterable, Identifiable {
    case dictation
    case liveCaptions
    case corrections
    case quotes
    case punctuation
    case commandMode
    case literalMode
    case personalDictionary
    case modelControl
    case translation
    case aiHandoff
    case conversationHistory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictation:
            "Pure & Custom Styles"
        case .liveCaptions:
            "Target-Lock & Live Captions"
        case .corrections:
            "Self-Corrections & Rules"
        case .quotes:
            "Quotes & Smart Lists"
        case .punctuation:
            "Local Punctuation & Grammar"
        case .commandMode:
            "Command Mode (Computer-Use)"
        case .literalMode:
            "Code Speak & Literal Mode"
        case .personalDictionary:
            "Personal Dictionary & Auto-Learn"
        case .modelControl:
            "Neural Engine & MLX Models"
        case .translation:
            "Zero-Config Translation"
        case .aiHandoff:
            "Ask AI & Voice Flow Studio"
        case .conversationHistory:
            "Calls, Voiceprints & Cache"
        }
    }

    var summary: String {
        switch self {
        case .dictation:
            "Hold hotkey for zero-lag Pure dictation, or build Custom Styles in Dictation."
        case .liveCaptions:
            "Stream live captions or pin voice-to-text to one text box until Enter (⌃⌥L)."
        case .corrections:
            "Spoken self-corrections plus 971 Harper, macOS, and profanity rules."
        case .quotes:
            "Speak quote markers, numbered lists, or bullet points naturally."
        case .punctuation:
            "Instant <15 ms punctuation, prosody (? / !), and customizable rules."
        case .commandMode:
            "Control macOS windows, clicks, and apps natively by voice."
        case .literalMode:
            "Git-aware Code Speak formats filenames & symbols like AppDelegate.swift."
        case .personalDictionary:
            "Auto-learns your manual edits while ignoring URLs and preserving acronyms."
        case .modelControl:
            "Parakeet CoreML on Apple Neural Engine plus optional MLX cleanup models."
        case .translation:
            "Translate via Apple Silicon MLX or your AI Engine, or inline (“in Spanish, …”)."
        case .aiHandoff:
            "Ask installed CLI agents, route per-task AI, or build visual Voice Flows."
        case .conversationHistory:
            "15s Time Machine retro-capture, Transcript Cache, and speaker voiceprints."
        }
    }

    var systemImage: String {
        switch self {
        case .dictation:
            "mic"
        case .liveCaptions:
            "captions.bubble"
        case .corrections:
            "text.badge.checkmark"
        case .quotes:
            "quote.bubble"
        case .punctuation:
            "textformat"
        case .commandMode:
            "command"
        case .literalMode:
            "curlybraces"
        case .personalDictionary:
            "text.book.closed"
        case .modelControl:
            "shippingbox"
        case .translation:
            "globe"
        case .aiHandoff:
            "sparkle.magnifyingglass"
        case .conversationHistory:
            "bubble.left.and.text.bubble.right"
        }
    }

    var examples: [String] {
        switch self {
        case .dictation:
            [
                "Hold the dictation hotkey, speak, then release.",
                "The cleaned text lands wherever the cursor was when dictation started.",
            ]
        case .liveCaptions:
            [
                "Watch the caption overlay while speaking to confirm the engine is hearing you.",
                "Drag the caption overlay to choose its normal position.",
            ]
        case .corrections:
            [
                "I'm going to the store. No wait, I'm going to the house.",
                "Scratch that. We should move the meeting to Thursday.",
            ]
        case .quotes:
            [
                "Open quote hello Jane close quote.",
                "Say quote, then the phrase, then close quote.",
            ]
        case .punctuation:
            [
                "New paragraph",
                "Comma, period, question mark, exclamation mark, new line.",
            ]
        case .commandMode:
            [
                "Command, open Safari.",
                "Command, undo last dictation.",
                "Command, show commands.",
            ]
        case .literalMode:
            [
                "Pure dictation slash users slash michael slash desktop.",
                "Code Speak inside IDEs formats AppDelegate.swift and finishDictation automatically.",
            ]
        case .personalDictionary:
            [
                "Add OmniCadence, MLX, Parakeet TDT, or client names one per line.",
                "Manual edits you make right after dictation are learned automatically (⌃⌥T teaches one manually).",
            ]
        case .modelControl:
            [
                "Parakeet TDT CoreML runs directly on the Apple Neural Engine (~66 MB RAM, zero Python).",
                "Click any ? icon in Models for a plain-English explanation of what each model does.",
            ]
        case .translation:
            [
                "Say “in Spanish, see you at five” for instant inline translation anytime.",
                "Or enable Live Translation via Apple Silicon MLX Qwen3 or your configured AI Engine.",
            ]
        case .aiHandoff:
            [
                "Say “Ask Claude, summarize my clipboard” or “File a bug”.",
                "Open Voice Flow Studio to drag nodes, wire custom flows, and bind hotkeys.",
            ]
        case .conversationHistory:
            [
                "Press ⌃⌥R for 15-Second Time Machine Retro-Capture or open the Transcript Cache drawer.",
                "Rename a speaker in a call to enroll their local voiceprint automatically.",
            ]
        }
    }

    var sayThis: [String] {
        examples
    }

    var demoKind: CapabilityDemoKind {
        switch self {
        case .dictation:
            .dictationFlow
        case .liveCaptions:
            .captionStream
        case .corrections:
            .correctionRewrite
        case .quotes:
            .quoteTransform
        case .punctuation:
            .punctuationLayout
        case .commandMode:
            .commandBranch
        case .literalMode:
            .literalFreeze
        case .personalDictionary:
            .dictionaryPreserve
        case .modelControl:
            .modelPipeline
        case .translation:
            .translationFlow
        case .aiHandoff:
            .aiRoute
        case .conversationHistory:
            .conversationStack
        }
    }

    var whatItDoes: String {
        switch self {
        case .dictation:
            "Turns a held hotkey into a local speech-to-text session, cleans the result, and inserts the final text into the foreground app."
        case .liveCaptions:
            "Shows a lightweight caption overlay while audio is being processed, so you can see that OmniCadence is hearing you before final insertion."
        case .corrections:
            "Detects self-correction phrases and rewrites the previous clause instead of blindly appending every word you spoke."
        case .quotes:
            "Converts spoken quote markers into punctuation so dictated messages, prompts, and snippets read naturally."
        case .punctuation:
            "Maps spoken punctuation and layout commands into commas, periods, line breaks, and paragraph breaks."
        case .commandMode:
            "Routes command phrases into app actions rather than text insertion, keeping dictation and control separate."
        case .literalMode:
            "Keeps exact wording, file paths, commands, and code-like fragments from being over-polished by cleanup."
        case .personalDictionary:
            "Injects names, products, acronyms, and preferred casing into cleanup so recurring terms survive dictation."
        case .modelControl:
            "Keeps the local model stack visible: what is selected, what is installed, and what can be downloaded or updated."
        case .translation:
            "Runs dictated English through the local translation model and shows the active target language in the caption flow."
        case .aiHandoff:
            "Hands a spoken prompt to the selected AI provider/model, then inserts or displays the answer where the workflow needs it."
        case .conversationHistory:
            "Stores conversation transcripts so they can be copied, opened in the editor, or attached to Ask AI as context."
        }
    }

    var whatHappens: String {
        switch self {
        case .dictation:
            "The raw transcript stays local, cleanup runs, and the cursor ends at the end of the inserted text."
        case .liveCaptions:
            "The overlay appears during capture, updates while you speak, then fades back after the final text is handled."
        case .corrections:
            "The mistaken phrase is removed from the final text and the replacement phrase becomes the sentence."
        case .quotes:
            "The spoken markers disappear and the final text contains typographic quote characters around the intended phrase."
        case .punctuation:
            "The words that name punctuation are transformed into formatting, giving you readable prose without manual cleanup."
        case .commandMode:
            "OmniCadence performs the action, reports status, and avoids dumping the command words into the active text field."
        case .literalMode:
            "Cleanup backs off and preserves spacing, symbols, casing, and command-shaped text as closely as possible."
        case .personalDictionary:
            "Matched terms are favored during cleanup, which reduces recurring fixes for client names, model names, and product names."
        case .modelControl:
            "The app checks local availability, downloads or updates models when requested, and reports model health in Settings."
        case .translation:
            "Captions and final output use the selected target language while the app keeps the source/target state visible."
        case .aiHandoff:
            "The request is sent with any configured context, files, conversations, or transcripts, then the response lands in the AI flow."
        case .conversationHistory:
            "Speaker turns and transcripts remain available after recording so later writing and AI work can reuse the context."
        }
    }
}

