import AppKit
import Foundation

/// Detects an installed OmniFlow desktop app and opens it directly, or guides the user
/// to install OmniFlow when it is not yet present on this Mac.
@MainActor
enum OmniFlowHandoff {
    private static let candidateBundleIDs = [
        "org.omniflow.app",
        "org.omniflow.studio",
        "org.omniflow.edge-mac",
        "com.omniflow.app",
    ]

    private static let candidateAppPaths = [
        "/Applications/OmniFlow.app",
        "/Applications/OmniFlow Studio.app",
        "/Applications/OmniFlowEdgeMac.app",
        "\(NSHomeDirectory())/Applications/OmniFlow.app",
        "\(NSHomeDirectory())/Applications/OmniFlowEdgeMac.app",
    ]

    static let installURL = URL(string: "https://omniflow.org")!

    static func installedAppURL() -> URL? {
        for bundleID in candidateBundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return url
            }
        }
        let fm = FileManager.default
        for path in candidateAppPaths where fm.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static var isInstalled: Bool {
        installedAppURL() != nil
    }

    static var buttonTitle: String {
        isInstalled ? "Open in OmniFlow" : "Install OmniFlow…"
    }

    @discardableResult
    static func openOrInstall() -> Bool {
        if let appURL = installedAppURL() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return true
        }
        NSWorkspace.shared.open(installURL)
        return false
    }
}
