import AppKit
import Foundation
import OmniVoiceCore

/// Caches live git/repo filenames & code symbols when the user dictates inside an IDE
/// or Terminal so "Code Speak" (#4) formats spoken filenames and identifiers accurately
/// with zero main-thread filesystem/git I/O blocking.
@MainActor
final class CodeSpeakContextService {
    private static let cacheTTLSeconds: TimeInterval = 20.0
    private static let hintCacheTTLSeconds: TimeInterval = 30.0
    private static let maxCachedRepos = 12

    private static let ideAndTerminalBundlePrefixes: [String] = [
        "com.microsoft.vscode",
        "com.todesktop.230313mzl4w4u92",   // Cursor
        "com.exafunction.windsurf",
        "com.google.antigravity",
        "com.apple.dt.xcode",
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.warp-stable",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "dev.zed.zed",
        "com.jetbrains.",
        "com.sublimetext.",
        "com.panic.nova",
        "com.github.wez.wezterm",
    ]

    private static let ideAndTerminalNameKeywords: [String] = [
        "antigravity", "visual studio code", "code", "cursor", "windsurf",
        "xcode", "terminal", "iterm", "ghostty", "warp", "kitty",
        "alacritty", "zed", "intellij", "pycharm", "webstorm", "goland",
        "clion", "rustrover", "sublime", "nova", "wezterm", "cmux",
    ]

    private var cachedSnapshotsByRoot: [String: RepoCodeSnapshot] = [:]
    private var cachedHintToRoot: [String: (root: String?, resolvedAt: Date)] = [:]
    private var inFlightTasksByHint: [String: Task<RepoCodeSnapshot?, Never>] = [:]
    private var latestActiveSnapshot: RepoCodeSnapshot?

    static func isCodingContext(bundleIdentifier: String?, appName: String?) -> Bool {
        if let bundle = bundleIdentifier?.lowercased() {
            for prefix in ideAndTerminalBundlePrefixes where bundle.hasPrefix(prefix) {
                return true
            }
        }
        if let name = appName?.lowercased() {
            for keyword in ideAndTerminalNameKeywords where name.contains(keyword) {
                return true
            }
        }
        return false
    }

    static let defaultWorkspaceRoots: [String] = {
        let home = NSHomeDirectory()
        var roots = [
            "\(home)/Development",
            "\(home)/Developer",
            "\(home)/Projects",
            "\(home)/Code",
            "\(home)/Workspace",
            "\(home)/src",
            "/Volumes/Main External/Development",
        ]
        let cwd = FileManager.default.currentDirectoryPath
        if cwd != "/" && !roots.contains(cwd) {
            roots.append(cwd)
        }
        return roots
    }()

    /// Call at dictation start: kicks off an async off-main-actor repo resolution + scan
    /// without blocking `@MainActor` on filesystem enumeration or `git`, and immediately returns
    /// any fresh cached snapshot.
    @discardableResult
    func prepareSnapshot(for target: TextInsertionService.Target?) -> RepoCodeSnapshot? {
        let metadata = ActiveWindowContextReader.captureWindowMetadata(for: target)
        guard Self.isCodingContext(
            bundleIdentifier: metadata.bundleIdentifier,
            appName: metadata.appName
        ) else {
            latestActiveSnapshot = nil
            return nil
        }

        let hint = [metadata.windowTitle, metadata.appName]
            .compactMap { $0 }
            .joined(separator: " — ")
        guard !hint.isEmpty else {
            return latestActiveSnapshot
        }

        let now = Date()
        if let cachedHint = cachedHintToRoot[hint],
           now.timeIntervalSince(cachedHint.resolvedAt) <= Self.hintCacheTTLSeconds,
           let root = cachedHint.root,
           let cachedSnap = cachedSnapshotsByRoot[root],
           now.timeIntervalSince(cachedSnap.capturedAt) <= Self.cacheTTLSeconds
        {
            latestActiveSnapshot = cachedSnap
            return cachedSnap
        }

        _ = startOrReuseScanTask(forHint: hint)
        return cachedSnapshotForHint(hint) ?? latestActiveSnapshot
    }

    /// Returns the freshest available snapshot at dictation finish, coalescing with any
    /// in-flight scan started during `prepareSnapshot` (bounded by a 150 ms deadline so
    /// paste latency is never delayed by slow external volumes).
    func currentSnapshot(for target: TextInsertionService.Target?) async -> RepoCodeSnapshot? {
        let metadata = ActiveWindowContextReader.captureWindowMetadata(for: target)
        guard Self.isCodingContext(
            bundleIdentifier: metadata.bundleIdentifier,
            appName: metadata.appName
        ) else {
            return nil
        }

        let hint = [metadata.windowTitle, metadata.appName]
            .compactMap { $0 }
            .joined(separator: " — ")
        if let cached = cachedSnapshotForHint(hint) {
            latestActiveSnapshot = cached
            return cached
        }
        guard !hint.isEmpty else {
            return latestActiveSnapshot
        }

        let task = startOrReuseScanTask(forHint: hint)
        // Race the in-flight scan against a 25 ms deadline (no polling loop) so cold external
        // volumes never stall paste latency while fast scans return immediately.
        let result: RepoCodeSnapshot? = await withTaskGroup(of: RepoCodeSnapshot?.self) { group in
            group.addTask {
                await task.value
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(25))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return result ?? cachedSnapshotForHint(hint) ?? latestActiveSnapshot
    }

    private func cachedSnapshotForHint(_ hint: String) -> RepoCodeSnapshot? {
        guard !hint.isEmpty,
              let rootEntry = cachedHintToRoot[hint],
              let root = rootEntry.root,
              let snap = cachedSnapshotsByRoot[root],
              Date().timeIntervalSince(snap.capturedAt) <= Self.cacheTTLSeconds
        else {
            return nil
        }
        return snap
    }

    private func startOrReuseScanTask(forHint hint: String) -> Task<RepoCodeSnapshot?, Never> {
        if let existing = inFlightTasksByHint[hint] {
            return existing
        }

        let cachedRoot = cachedHintToRoot[hint].flatMap { entry -> String? in
            Date().timeIntervalSince(entry.resolvedAt) <= Self.hintCacheTTLSeconds ? entry.root : nil
        }
        let workspaceRoots = Self.defaultWorkspaceRoots

        let task = Task<RepoCodeSnapshot?, Never> { [weak self] in
            let (resolvedRoot, snapshot): (String?, RepoCodeSnapshot?) = await Task.detached(priority: .userInitiated) {
                let root = cachedRoot ?? RepoCodeIndexer.resolveRepoRoot(
                    fromHintPathOrTitle: hint,
                    knownWorkspaceRoots: workspaceRoots
                )
                guard let root else { return (nil, nil) }
                let fresh = RepoCodeIndexer.scanRepository(at: root, maxFiles: 40, maxSymbols: 180)
                return (root, fresh)
            }.value

            guard let self else { return snapshot }
            self.inFlightTasksByHint.removeValue(forKey: hint)
            self.cachedHintToRoot[hint] = (resolvedRoot, Date())
            if self.cachedHintToRoot.count > 24 {
                self.pruneCaches()
            }
            if let root = resolvedRoot, let snapshot {
                self.cachedSnapshotsByRoot[root] = snapshot
                self.latestActiveSnapshot = snapshot
                if self.cachedSnapshotsByRoot.count > Self.maxCachedRepos {
                    self.pruneCaches()
                }
            }
            return snapshot
        }

        inFlightTasksByHint[hint] = task
        return task
    }

    private func pruneCaches() {
        let now = Date()
        cachedSnapshotsByRoot = cachedSnapshotsByRoot.filter {
            now.timeIntervalSince($0.value.capturedAt) <= Self.cacheTTLSeconds * 3
        }
        while cachedSnapshotsByRoot.count > Self.maxCachedRepos,
              let oldest = cachedSnapshotsByRoot.min(by: { $0.value.capturedAt < $1.value.capturedAt })?.key
        {
            cachedSnapshotsByRoot.removeValue(forKey: oldest)
        }
        cachedHintToRoot = cachedHintToRoot.filter {
            now.timeIntervalSince($0.value.resolvedAt) <= Self.hintCacheTTLSeconds * 2
        }
    }
}
