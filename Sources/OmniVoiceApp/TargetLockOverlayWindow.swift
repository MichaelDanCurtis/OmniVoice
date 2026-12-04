import AppKit
import OmniVoiceCore
import SwiftUI

/// Non-activating floating HUD + subtle target highlight shown while Target-Locked
/// Dictation is pinned to a specific text box (`⌃⌥L` or configured mouse button).
///
/// Stays completely click-through on the highlighted field border so the user can
/// keep typing/clicking naturally while the compact top-center pill lets them unlock
/// with a click (or by pressing Return / Esc / ⌃⌥L).
@MainActor
final class TargetLockOverlayWindow {
    private var pillPanel: NSPanel?
    private var highlightPanel: NSPanel?
    var onUnlock: (() -> Void)?

    func show(
        appName: String,
        targetFieldFrame: CGRect?,
        theme: OmniVoiceTheme,
        appearanceMode: AppAppearanceMode
    ) {
        showPill(appName: appName, theme: theme, appearanceMode: appearanceMode)
        if let frame = targetFieldFrame, frame.width >= 20, frame.height >= 14 {
            showHighlight(axFrame: frame, theme: theme, appearanceMode: appearanceMode)
        } else {
            highlightPanel?.orderOut(nil)
            highlightPanel?.contentView = nil
        }
    }

    func hide() {
        pillPanel?.orderOut(nil)
        pillPanel?.contentView = nil
        highlightPanel?.orderOut(nil)
        highlightPanel?.contentView = nil
    }

    private func showPill(
        appName: String,
        theme: OmniVoiceTheme,
        appearanceMode: AppAppearanceMode
    ) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let pillSize = CGSize(width: 420, height: 42)
        let origin = CGPoint(
            x: visibleFrame.midX - pillSize.width * 0.5,
            y: visibleFrame.maxY - pillSize.height - 14
        )
        let frame = CGRect(origin: origin, size: pillSize)

        let panel: NSPanel
        if let existing = pillPanel {
            panel = existing
        } else {
            let created = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.level = .statusBar
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = true
            created.hidesOnDeactivate = false
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            pillPanel = created
            panel = created
        }

        let rootView = TargetLockPillView(
            appName: appName,
            theme: theme,
            onUnlock: { [weak self] in
                self?.onUnlock?()
            }
        )
        .preferredColorScheme(appearanceMode.colorScheme)

        panel.setFrame(frame, display: false)
        panel.contentView = NSHostingView(rootView: rootView)
        panel.orderFrontRegardless()
    }

    private func showHighlight(
        axFrame: CGRect,
        theme: OmniVoiceTheme,
        appearanceMode: AppAppearanceMode
    ) {
        guard let primaryScreen = NSScreen.screens.first else { return }
        let primaryHeight = primaryScreen.frame.height
        // AX coordinates use top-left of primary screen (Y down); convert to AppKit (Y up).
        let appKitY = primaryHeight - axFrame.maxY
        let pad: CGFloat = 5
        let frame = CGRect(
            x: axFrame.minX - pad,
            y: appKitY - pad,
            width: axFrame.width + pad * 2,
            height: axFrame.height + pad * 2
        )

        let panel: NSPanel
        if let existing = highlightPanel {
            panel = existing
        } else {
            let created = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.level = .statusBar
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.ignoresMouseEvents = true
            created.hidesOnDeactivate = false
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            highlightPanel = created
            panel = created
        }

        let borderView = TargetLockFieldHighlightView(theme: theme)
            .preferredColorScheme(appearanceMode.colorScheme)

        panel.setFrame(frame, display: false)
        panel.contentView = NSHostingView(rootView: borderView)
        panel.orderFrontRegardless()
    }
}

private struct TargetLockPillView: View {
    let appName: String
    let theme: OmniVoiceTheme
    let onUnlock: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = Color(themeColor: theme.resolvedPalette(for: colorScheme).accentGraphic)

        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 1) {
                Text("Locked to \(appName)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text("Voice routes here · Enter commits & unlocks · Esc cancels")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("Unlock") {
                onUnlock()
            }
            .buttonStyle(OmniProminentButtonStyle(tint: accent, size: .mini))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(width: 420, height: 42)
        .themeSurface(theme, cornerRadius: 12, strong: true, interactive: false)
    }
}

private struct TargetLockFieldHighlightView: View {
    let theme: OmniVoiceTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = Color(themeColor: theme.resolvedPalette(for: colorScheme).accentGraphic)
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(accent.opacity(0.85), lineWidth: 2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accent.opacity(0.05))
            )
            .padding(2)
            .allowsHitTesting(false)
    }
}
