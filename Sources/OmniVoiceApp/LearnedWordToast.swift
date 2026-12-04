import AppKit
import SwiftUI
import OmniVoiceCore

/// A sleek non-activating toast anchored at the **bottom-center of the active screen** whenever
/// OmniCadence adds a word to the Personal Dictionary (auto-learned, taught via `⌃⌥T`, or added
/// manually). Shows what was added plus a 5-second countdown **Undo** button without ever
/// stealing keyboard focus from the app you're typing in.
@MainActor
final class LearnedWordToast {
    var onUndo: ((_ entryID: String, _ previousEntry: DictionaryEntry?) -> Void)?

    private var panel: NSPanel?
    private let model = LearnedWordToastModel()
    private var hideTask: Task<Void, Never>?
    private let width: CGFloat = 390
    private let height: CGFloat = 62
    private let duration: TimeInterval = 5.0

    func show(
        correction: LearnedCorrection,
        entryID: String?,
        previousEntry: DictionaryEntry? = nil,
        theme: OmniVoiceTheme? = nil,
        appearanceMode: AppAppearanceMode = .system
    ) {
        present(
            headline: "Adding to dictionary",
            canonicalWord: correction.to,
            detail: correction.from.lowercased() == correction.to.lowercased()
                ? nil
                : "\(correction.from) → \(correction.to)",
            entryID: entryID,
            previousEntry: previousEntry,
            theme: theme,
            appearanceMode: appearanceMode
        )
    }

    func showAddedWord(
        _ word: String,
        entryID: String?,
        theme: OmniVoiceTheme? = nil,
        appearanceMode: AppAppearanceMode = .system
    ) {
        present(
            headline: "Adding to dictionary",
            canonicalWord: word,
            detail: nil,
            entryID: entryID,
            previousEntry: nil,
            theme: theme,
            appearanceMode: appearanceMode
        )
    }

    func updateTheme(_ theme: OmniVoiceTheme, appearanceMode: AppAppearanceMode) {
        model.theme = theme
        model.appearanceMode = appearanceMode
    }

    private func present(
        headline: String,
        canonicalWord: String,
        detail: String?,
        entryID: String?,
        previousEntry: DictionaryEntry?,
        theme: OmniVoiceTheme?,
        appearanceMode: AppAppearanceMode
    ) {
        hideTask?.cancel()
        hideTask = nil

        model.headline = headline
        model.canonicalWord = canonicalWord
        model.detail = detail
        model.entryID = entryID
        model.previousEntry = previousEntry
        if let theme {
            model.theme = theme
        }
        model.appearanceMode = appearanceMode

        var resetTx = Transaction()
        resetTx.disablesAnimations = true
        withTransaction(resetTx) {
            model.progress = 1.0
        }
        model.onUndo = { [weak self] in self?.undo() }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        layoutAtBottomCenter(panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1
        }
        startCountdown()
    }

    private func startCountdown() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withAnimation(.linear(duration: self.duration)) {
                self.model.progress = 0
            }
        }
        let durationSeconds = duration
        hideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(durationSeconds))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func undo() {
        if let id = model.entryID {
            onUndo?(id, model.previousEntry)
        }
        hide()
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
            }
        })
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Stay cleanly above normal/full-screen windows without ever stealing focus.
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = FirstMouseHostingView(rootView: LearnedWordToastView(model: model))
        return panel
    }

    private func layoutAtBottomCenter(_ panel: NSPanel) {
        let screen = Self.activeScreen()
        guard let visible = screen?.visibleFrame else { return }
        let x = visible.midX - (width / 2)
        // Anchor neatly near the bottom center, just above the Dock / screen bottom edge.
        let y = visible.minY + 34
        panel.setFrame(
            NSRect(x: x, y: y, width: width, height: height),
            display: true
        )
    }

    private static func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let underMouse = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return underMouse
        }
        return NSScreen.main ?? NSScreen.screens.first
    }
}

@MainActor
final class LearnedWordToastModel: ObservableObject {
    @Published var headline = "Adding to dictionary"
    @Published var canonicalWord = ""
    @Published var detail: String?
    @Published var progress: Double = 1
    @Published var theme: OmniVoiceTheme = OmniVoiceTheme.builtInTheme(id: .omniSignal) ?? OmniVoiceTheme.builtIn[0]
    @Published var appearanceMode: AppAppearanceMode = .system
    var entryID: String?
    var previousEntry: DictionaryEntry?
    var onUndo: (() -> Void)?
}

struct LearnedWordToastView: View {
    @ObservedObject var model: LearnedWordToastModel

    var body: some View {
        let accent = Color(themeColor: model.theme.accentColor)
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: "text.book.closed.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(model.headline)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)

                HStack(spacing: 6) {
                    Text("“\(model.canonicalWord)”")
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let detail = model.detail, !detail.isEmpty {
                        Text("(\(detail))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            Spacer(minLength: 8)

            Button(action: { model.onUndo?() }) {
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .stroke(.secondary.opacity(0.28), lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: model.progress)
                            .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 15, height: 15)
                    Text("Undo")
                        .font(.callout.weight(.medium))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(accent.opacity(0.14), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(accent.opacity(0.32), lineWidth: 1)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 390, height: 62, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        )
        .preferredColorScheme(model.appearanceMode.colorScheme)
    }
}
