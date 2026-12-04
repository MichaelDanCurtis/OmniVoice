import Foundation

public enum ScrawlBundleStore {
    public static let preferredExternalCapturesPath = "/Volumes/Main External/captures"

    /// Resolves the active captures directory:
    /// 1. Explicit user-configured path (if non-empty)
    /// 2. `/Volumes/Main External/captures` if the volume/directory exists
    /// 3. `~/Library/Application Support/OmniCadence/captures`
    public static func resolvedCapturesDirectory(configuredPath: String? = nil, fileManager: FileManager = .default) -> URL {
        if let configuredPath {
            let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let expanded = NSString(string: trimmed).expandingTildeInPath
                return URL(fileURLWithPath: expanded, isDirectory: true)
            }
        }

        let preferredURL = URL(fileURLWithPath: preferredExternalCapturesPath, isDirectory: true)
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: preferredURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return preferredURL
        }

        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("OmniCadence", isDirectory: true)
            .appendingPathComponent("captures", isDirectory: true)
    }

    /// Scans the captures directory for `.scrawl` bundles sorted newest-first.
    public static func listMemories(
        in directory: URL,
        limit: Int = 80,
        fileManager: FileManager = .default
    ) -> [ScrawlMemoryItem] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let scrawlFolders = entries.filter { url in
            url.pathExtension.lowercased() == "scrawl"
        }

        var items: [ScrawlMemoryItem] = []
        items.reserveCapacity(scrawlFolders.count)

        let decoder = JSONDecoder()

        for bundleURL in scrawlFolders {
            if let item = loadMemory(at: bundleURL, decoder: decoder, fileManager: fileManager) {
                items.append(item)
            }
        }

        items.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id > rhs.id
        }

        if items.count > limit {
            return Array(items.prefix(limit))
        }
        return items
    }

    public static func loadMemory(
        at bundleURL: URL,
        decoder: JSONDecoder = JSONDecoder(),
        fileManager: FileManager = .default
    ) -> ScrawlMemoryItem? {
        let manifestURL = bundleURL.appendingPathComponent("scrawl.json")
        let summaryURL = bundleURL.appendingPathComponent("summary.md")
        let defaultContactSheetURL = bundleURL.appendingPathComponent("contact-sheet.png")

        let resourceValues = try? bundleURL.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let fallbackDate = resourceValues?.contentModificationDate ?? resourceValues?.creationDate ?? Date.distantPast

        let rawSummary = (try? String(contentsOf: summaryURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let data = try? Data(contentsOf: manifestURL),
           let manifest = try? decoder.decode(ScrawlManifest.self, from: data) {
            let contactSheetName = manifest.contactSheet ?? "contact-sheet.png"
            let contactURL = bundleURL.appendingPathComponent(contactSheetName)
            let resolvedContactURL = fileManager.fileExists(atPath: contactURL.path) ? contactURL : nil

            let summaryText: String
            if let rawSummary, !rawSummary.isEmpty {
                summaryText = rawSummary
            } else {
                summaryText = ScrawlSummaryFormatter.formatSummary(manifest: manifest, bundlePath: bundleURL.path)
            }

            let createdAt = manifest.createdAtMs > 0
                ? Date(timeIntervalSince1970: Double(manifest.createdAtMs) / 1000.0)
                : fallbackDate

            let mode = ScrawlCaptureMode(rawValue: manifest.target.mode.lowercased()) ?? .screen
            let appName = manifest.target.app?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? manifest.target.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? mode.title

            let excerpt = buildExcerpt(manifest: manifest, summaryText: summaryText)

            return ScrawlMemoryItem(
                id: manifest.id,
                bundleURL: bundleURL,
                contactSheetURL: resolvedContactURL,
                summaryText: summaryText,
                appName: appName,
                windowTitle: manifest.target.windowTitle,
                mode: mode,
                createdAt: createdAt,
                durationMs: manifest.durationMs,
                keyframeCount: manifest.keyframes.count,
                excerpt: excerpt
            )
        }

        // Graceful fallback if only summary.md / contact-sheet.png exist
        guard rawSummary != nil || fileManager.fileExists(atPath: defaultContactSheetURL.path) else {
            return nil
        }

        let summaryText = rawSummary ?? "[scrawl 0:00 · Capture · \(bundleURL.path)]"
        let contactURL = fileManager.fileExists(atPath: defaultContactSheetURL.path) ? defaultContactSheetURL : nil
        let id = bundleURL.deletingPathExtension().lastPathComponent
        let excerpt = summaryText
            .split(separator: "\n")
            .dropFirst(2)
            .prefix(2)
            .joined(separator: " ")

        return ScrawlMemoryItem(
            id: id,
            bundleURL: bundleURL,
            contactSheetURL: contactURL,
            summaryText: summaryText,
            appName: "Scrawl Capture",
            windowTitle: nil,
            mode: .screen,
            createdAt: fallbackDate,
            durationMs: 0,
            keyframeCount: 0,
            excerpt: excerpt.isEmpty ? id : excerpt
        )
    }

    @discardableResult
    public static func trashMemory(_ item: ScrawlMemoryItem, fileManager: FileManager = .default) -> Bool {
        do {
            try fileManager.trashItem(at: item.bundleURL, resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }

    private static func buildExcerpt(manifest: ScrawlManifest, summaryText: String) -> String {
        if let spoken = manifest.transcript?.text.trimmingCharacters(in: .whitespacesAndNewlines),
           !spoken.isEmpty {
            return String(spoken.prefix(180))
        }
        let keyframeLines = manifest.keyframes.compactMap { frame -> String? in
            if let said = frame.said?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty {
                return said
            }
            if let event = frame.event?.trimmingCharacters(in: .whitespacesAndNewlines), !event.isEmpty {
                return event
            }
            return nil
        }
        if !keyframeLines.isEmpty {
            return String(keyframeLines.joined(separator: " · ").prefix(180))
        }
        let fallback = summaryText
            .split(separator: "\n")
            .dropFirst(2)
            .joined(separator: " ")
        return String(fallback.prefix(180))
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
