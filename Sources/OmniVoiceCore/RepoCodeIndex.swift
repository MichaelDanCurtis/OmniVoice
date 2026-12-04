import Foundation

/// Immutable snapshot of a local repository's active filenames, spoken filename mappings,
/// and extracted code symbols for live git-aware "Code Speak" formatting and vocabulary hints.
public struct RepoCodeSnapshot: Equatable, Sendable {
    public let repoRootPath: String
    public let fileNames: [String]
    public let fileStems: [String: String]
    public let symbols: [String]
    public let capturedAt: Date

    public init(
        repoRootPath: String,
        fileNames: [String],
        fileStems: [String: String],
        symbols: [String],
        capturedAt: Date = Date()
    ) {
        self.repoRootPath = repoRootPath
        self.fileNames = fileNames
        self.fileStems = fileStems
        self.symbols = symbols
        self.capturedAt = capturedAt
    }

    /// Combined unique filenames and symbols for `DictionaryMatcher` / LLM vocabulary hints,
    /// preserving priority order and deduplicating case-insensitively.
    public var vocabularyTerms: [String] {
        var result: [String] = []
        result.reserveCapacity(fileNames.count + symbols.count)
        var seen = Set<String>()
        for term in fileNames + symbols {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

/// Fast (<15 ms), bounded local repository indexer that resolves repository roots from window
/// titles or file paths, prioritizes recently modified / git-status files, builds spoken-to-filename
/// mappings, and extracts code symbols across Swift, TypeScript/JavaScript, Rust, and Python.
public enum RepoCodeIndexer {
    private static let supportedExtensions: Set<String> = [
        "swift",
        "ts", "tsx", "js", "jsx", "mts", "cts", "mjs", "cjs",
        "rs",
        "py",
    ]

    private static let preferredSourceSubdirs: [String] = [
        "Sources", "src", "crates", "app",
    ]

    private static let ignoredDirectoryNames: Set<String> = [
        ".git", ".build", ".swiftpm", ".next", ".nuxt", ".venv", ".tox", ".mypy_cache",
        "node_modules", "target", "DerivedData", "dist", "build", "vendor",
        "__pycache__", "Pods", "Carthage", "coverage", ".idea", ".vscode",
    ]

    private static let maxFileBytesToScan = 256 * 1024
    private static let maxFilesystemEntriesVisited = 600
    private static let maxFilesystemDepth = 6

    private static let extensionSpokenAliases: [String: [String]] = [
        "rs": ["rust"],
        "py": ["python"],
        "ts": ["typescript"],
        "js": ["javascript"],
    ]

    private static let genericSingleWordStems: Set<String> = CorrectionClassifier.commonWords.union([
        "lib", "mod", "main", "index", "app", "utils", "util", "helper", "helpers",
        "common", "shared", "core", "base", "types", "type", "model", "models",
        "config", "configs", "settings", "options", "constants", "strings", "errors",
        "error", "client", "server", "router", "routes", "handler", "handlers",
        "service", "services", "manager", "managers", "store", "stores", "state",
        "cache", "parser", "builder", "factory", "worker", "workers", "runner",
        "engine", "stream", "context", "session", "storage", "network", "request",
        "response", "message", "messages", "content", "default", "defaults", "example",
        "examples", "test", "tests", "testing", "spec", "specs", "mock", "mocks",
        "fixture", "fixtures", "package", "library", "module", "modules", "plugin",
        "plugins", "window", "windows", "screen", "screens", "view", "views",
        "button", "buttons", "layout", "styles", "theme", "themes", "assets",
        "entry", "entries", "record", "records", "query", "queries",
        "result", "results", "update", "updates", "change", "changes", "detail",
        "details", "summary", "history", "profile", "account", "project", "feature",
        "process", "support", "runtime", "tooling", "logging", "metrics", "events",
        "actions", "commands", "scripts", "tools", "init",
    ])

    private static let symbolStopWords: Set<String> = [
        "a", "an", "the", "is", "are", "was", "were", "be", "been", "being",
        "to", "of", "in", "on", "at", "by", "for", "as", "or", "and", "not",
        "it", "its", "if", "do", "does", "did", "no", "so", "up", "my", "we",
        "he", "me", "us", "this", "that", "from", "with", "into", "onto",
    ]

    private static let skippedSymbolNames: Set<String> = [
        "_", "init", "deinit", "get", "set", "self", "super",
        "true", "false", "nil", "null", "none", "undefined",
    ]

    // MARK: - Compiled Symbol Extraction Regexes

    private static let swiftSymbolRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:(?:@\w+(?:\([^)\n]*\))?|(?:public|internal|private|fileprivate)(?:[ \t]*\([ \t]*set[ \t]*\))?|open|final|static|class|override|mutating|nonmutating|lazy|weak|unowned|nonisolated|isolated|async|indirect|convenience|required|consuming|borrowing)[ \t]+)*(?:func|struct|class|enum|actor|protocol|var)[ \t]+`?([A-Za-z_][A-Za-z0-9_]*)`?"#,
        options: []
    )

    private static let tsJsSymbolRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:(?:export|default|async|declare|abstract)[ \t]+)*(?:function\*?|class|interface|type|enum|const)[ \t]+([A-Za-z_$][A-Za-z0-9_$]*)"#,
        options: []
    )

    private static let rustSymbolRegex = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*(?:(?:pub(?:\([^)\n]*\))?|async|unsafe|default|extern(?:[ \t]+"[^"\n]*")?)[ \t]+)*(?:const[ \t]+fn|fn|struct|enum|trait|mod|const)[ \t]+([A-Za-z_][A-Za-z0-9_]*)"#,
        options: []
    )

    private static let pythonSymbolRegex = try! NSRegularExpression(
        pattern: #"(?m)^(?:[ \t]*(?:async[ \t]+)?(?:def|class)[ \t]+([A-Za-z_][A-Za-z0-9_]*)|([A-Z][A-Z0-9_]{2,})[ \t]*(?::[^=\n]+)?=(?!=))"#,
        options: []
    )

    // MARK: - Repo Root Resolution

    /// Resolves a repository root path from a filesystem path, file URL, or window title hint,
    /// checking embedded paths, walking upward for `.git`, and matching folder names against
    /// `knownWorkspaceRoots` (both the roots themselves and their direct child directories).
    public static func resolveRepoRoot(
        fromHintPathOrTitle hint: String,
        knownWorkspaceRoots: [String] = []
    ) -> String? {
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Direct path / file URL check on the entire hint.
        if let directRoot = resolveExistingPathToRepoRoot(trimmed) {
            return directRoot
        }

        // 2. Check segments split by common window-title separators for embedded filesystem paths.
        let titleSegments = splitTitleSegments(trimmed)
        for segment in titleSegments {
            if let root = resolveExistingPathToRepoRoot(segment) {
                return root
            }
            if let embedded = extractEmbeddedPath(from: segment),
               let root = resolveExistingPathToRepoRoot(embedded)
            {
                return root
            }
        }

        // Also scan full hint for an embedded path if separators didn't isolate it.
        if let embedded = extractEmbeddedPath(from: trimmed),
           let root = resolveExistingPathToRepoRoot(embedded)
        {
            return root
        }

        // 3. Match folder names inside `knownWorkspaceRoots` (roots themselves and immediate children).
        guard !knownWorkspaceRoots.isEmpty else { return nil }

        let candidateNames = buildCandidateFolderNames(from: trimmed, segments: titleSegments)
        guard !candidateNames.isEmpty else { return nil }

        let fm = FileManager.default
        var bestMatch: (path: String, hasGit: Bool, nameLength: Int)?

        for rawRoot in knownWorkspaceRoots {
            let expandedRoot = expandPath(rawRoot)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: expandedRoot, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            let rootURL = URL(fileURLWithPath: expandedRoot).standardizedFileURL
            let rootName = rootURL.lastPathComponent.lowercased()
            if candidateNames.contains(rootName) {
                let resolved = findGitRoot(startingAt: rootURL.path)
                let hasGit = resolved != nil
                let path = resolved ?? rootURL.path
                bestMatch = pickBetterMatch(bestMatch, (path, hasGit, rootName.count))
            }

            if let children = try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for child in children {
                    let values = try? child.resourceValues(forKeys: [.isDirectoryKey])
                    guard values?.isDirectory == true else { continue }
                    let childName = child.lastPathComponent.lowercased()
                    guard candidateNames.contains(childName) else { continue }
                    let standardizedChild = child.standardizedFileURL.path
                    let gitRoot = findGitRoot(startingAt: standardizedChild)
                    let hasGit = gitRoot != nil
                    let path = gitRoot ?? standardizedChild
                    bestMatch = pickBetterMatch(bestMatch, (path, hasGit, childName.count))
                }
            }
        }

        return bestMatch?.path
    }

    // MARK: - Repository Scanning

    /// Performs a fast, bounded local repository scan prioritizing git-modified and recently
    /// committed files, falling back to recently modified source files in `Sources/`, `src/`,
    /// `crates/`, `app/`, or the root directory if git is unavailable or returns fewer files.
    public static func scanRepository(
        at rootPath: String,
        maxFiles: Int = 40,
        maxSymbols: Int = 180
    ) -> RepoCodeSnapshot {
        let clampedMaxFiles = max(0, maxFiles)
        let clampedMaxSymbols = max(0, maxSymbols)
        let expandedRoot = expandPath(rootPath)
        let standardizedRoot = URL(fileURLWithPath: expandedRoot).standardizedFileURL.path

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard clampedMaxFiles > 0,
              fm.fileExists(atPath: standardizedRoot, isDirectory: &isDir),
              isDir.boolValue
        else {
            return RepoCodeSnapshot(
                repoRootPath: standardizedRoot,
                fileNames: [],
                fileStems: [:],
                symbols: [],
                capturedAt: Date()
            )
        }

        var orderedFilePaths: [String] = []
        var seenPaths = Set<String>()

        func appendCandidatePath(_ path: String) {
            guard orderedFilePaths.count < clampedMaxFiles else { return }
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            guard seenPaths.insert(standardized).inserted else { return }
            let ext = URL(fileURLWithPath: standardized).pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { return }
            var childIsDir: ObjCBool = false
            guard fm.fileExists(atPath: standardized, isDirectory: &childIsDir), !childIsDir.boolValue else {
                return
            }
            orderedFilePaths.append(standardized)
        }

        // 1. Prioritize git-status and recent git-diff files when inside a git repo.
        if let gitRoot = findGitRoot(startingAt: standardizedRoot),
           fm.isExecutableFile(atPath: "/usr/bin/git")
        {
            for relPath in gitStatusPaths(in: standardizedRoot) {
                let full = URL(fileURLWithPath: relPath, relativeTo: URL(fileURLWithPath: gitRoot)).standardizedFileURL.path
                appendCandidatePath(full)
            }
            if orderedFilePaths.count < clampedMaxFiles {
                for relPath in gitRecentDiffPaths(in: standardizedRoot) {
                    let full = URL(fileURLWithPath: relPath, relativeTo: URL(fileURLWithPath: gitRoot)).standardizedFileURL.path
                    appendCandidatePath(full)
                }
            }
        }

        // 2. Fallback / supplement with top recently modified source files.
        if orderedFilePaths.count < clampedMaxFiles {
            let recentFiles = discoverRecentSourceFiles(
                at: standardizedRoot,
                limit: clampedMaxFiles - orderedFilePaths.count + seenPaths.count
            )
            for path in recentFiles {
                appendCandidatePath(path)
                if orderedFilePaths.count >= clampedMaxFiles { break }
            }
        }

        // 3. Build fileNames, spoken fileStems, and extracted symbols in priority order.
        var fileNames: [String] = []
        var seenFileNames = Set<String>()
        var fileStems: [String: String] = [:]
        var symbols: [String] = []
        var seenSymbols = Set<String>()

        for filePath in orderedFilePaths {
            let url = URL(fileURLWithPath: filePath)
            let fileName = url.lastPathComponent
            let ext = url.pathExtension.lowercased()

            if seenFileNames.insert(fileName).inserted {
                fileNames.append(fileName)
            }

            for variant in spokenFilenameVariants(for: fileName) {
                if fileStems[variant] == nil {
                    fileStems[variant] = fileName
                }
            }

            if symbols.count < clampedMaxSymbols,
               let source = readBoundedSource(at: url)
            {
                let extracted = extractSymbols(from: source, fileExtension: ext)
                for symbol in extracted {
                    guard symbols.count < clampedMaxSymbols else { break }
                    if seenSymbols.insert(symbol).inserted {
                        symbols.append(symbol)
                    }
                }
            }
        }

        return RepoCodeSnapshot(
            repoRootPath: standardizedRoot,
            fileNames: fileNames,
            fileStems: fileStems,
            symbols: symbols,
            capturedAt: Date()
        )
    }

    // MARK: - Symbol Extraction

    /// Extracts declared symbol names (functions, structs, classes, enums, actors, protocols,
    /// traits, interfaces, types, vars, modules, constants) from source code for the given
    /// file extension (`swift`, `ts`, `tsx`, `js`, `jsx`, `rs`, `py`, etc.).
    public static func extractSymbols(from source: String, fileExtension: String) -> [String] {
        guard !source.isEmpty else { return [] }
        let ext = fileExtension
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
            .lowercased()

        let regex: NSRegularExpression
        switch ext {
        case "swift":
            regex = swiftSymbolRegex
        case "ts", "tsx", "js", "jsx", "mts", "cts", "mjs", "cjs":
            regex = tsJsSymbolRegex
        case "rs":
            regex = rustSymbolRegex
        case "py":
            regex = pythonSymbolRegex
        default:
            return []
        }

        let nsSource = source as NSString
        let matches = regex.matches(in: source, options: [], range: NSRange(location: 0, length: nsSource.length))
        guard !matches.isEmpty else { return [] }

        var results: [String] = []
        var seen = Set<String>()

        for match in matches {
            var captured: String?
            for groupIndex in 1..<match.numberOfRanges {
                let range = match.range(at: groupIndex)
                if range.location != NSNotFound, range.length > 0 {
                    captured = nsSource.substring(with: range)
                    break
                }
            }
            guard let name = captured else { continue }
            guard isValidExtractedSymbol(name) else { continue }
            if seen.insert(name).inserted {
                results.append(name)
            }
        }

        return results
    }

    // MARK: - Spoken Identifier & Filename Helpers

    /// Splits a camelCase, PascalCase, acronym-mixed, snake_case, kebab-case, or dotted
    /// identifier into normalized lowercase spoken words.
    static func splitIdentifierWords(_ identifier: String) -> [String] {
        guard !identifier.isEmpty else { return [] }
        let rawSegments = identifier.components(separatedBy: CharacterSet(charactersIn: "_-. \t\r\n"))
        var words: [String] = []

        for segment in rawSegments where !segment.isEmpty {
            let chars = Array(segment)
            var current = ""
            for idx in chars.indices {
                let ch = chars[idx]
                if idx > 0 && ch.isUppercase {
                    let prev = chars[idx - 1]
                    let nextIsLower = (idx + 1 < chars.count) && chars[idx + 1].isLowercase
                    if prev.isLowercase || prev.isNumber || (prev.isUppercase && nextIsLower) {
                        if !current.isEmpty {
                            words.append(current.lowercased())
                            current = ""
                        }
                    }
                }
                current.append(ch)
            }
            if !current.isEmpty {
                words.append(current.lowercased())
            }
        }

        return words
    }

    /// Generates normalized lowercase spoken phrases that refer to `fileName`
    /// (e.g. `"AppDelegate.swift"` -> `["appdelegate.swift", "app delegate dot swift",
    /// "appdelegate dot swift", "app delegate"]`).
    static func spokenFilenameVariants(for fileName: String) -> [String] {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let url = URL(fileURLWithPath: trimmed)
        let ext = url.pathExtension.lowercased()
        let stem = ext.isEmpty ? trimmed : url.deletingPathExtension().lastPathComponent
        let words = splitIdentifierWords(stem)
        let spokenStem = words.joined(separator: " ")
        let compactStem = words.joined()

        var variants: [String] = []
        var seen = Set<String>()
        func add(_ phrase: String) {
            let normalized = phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { return }
            variants.append(normalized)
        }

        // Exact lowercased filename (e.g. "appdelegate.swift", "lib.rs")
        add(trimmed.lowercased())

        // Explicit extension spoken forms (e.g. "app delegate dot swift", "lib dot rs")
        if !ext.isEmpty, !spokenStem.isEmpty {
            add("\(spokenStem) dot \(ext)")
            if compactStem != spokenStem {
                add("\(compactStem) dot \(ext)")
            }
            if let aliases = extensionSpokenAliases[ext] {
                for alias in aliases {
                    add("\(spokenStem) dot \(alias)")
                }
            }
        }

        // Bare spoken stem without extension — only when distinctive enough to avoid false positives.
        if !spokenStem.isEmpty {
            if words.count >= 2 && compactStem.count >= 6 {
                let allStopWords = words.allSatisfy { symbolStopWords.contains($0) }
                if !allStopWords {
                    add(spokenStem)
                }
            } else if words.count == 1 && compactStem.count >= 7 && !genericSingleWordStems.contains(compactStem) {
                add(spokenStem)
            }
        }

        return variants
    }

    static func isDistinctiveSymbol(_ symbol: String) -> Bool {
        guard symbol.count >= 6 else { return false }
        let words = splitIdentifierWords(symbol)
        guard words.count >= 2 else { return false }
        if words.allSatisfy({ symbolStopWords.contains($0) }) {
            return false
        }
        return true
    }

    // MARK: - Private Helpers

    private static func isValidExtractedSymbol(_ name: String) -> Bool {
        guard name.count >= 2 else { return false }
        if name.hasPrefix("__") && name.hasSuffix("__") {
            return false
        }
        if skippedSymbolNames.contains(name.lowercased()) {
            return false
        }
        return true
    }

    private static func expandPath(_ raw: String) -> String {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.lowercased().hasPrefix("file://"),
           let url = URL(string: candidate),
           url.isFileURL
        {
            candidate = url.path
        }
        if candidate.hasPrefix("~") {
            candidate = (candidate as NSString).expandingTildeInPath
        }
        return candidate
    }

    private static func resolveExistingPathToRepoRoot(_ rawCandidate: String) -> String? {
        let cleaned = rawCandidate.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: "\"'()[]{}<>")
        ))
        guard !cleaned.isEmpty else { return nil }
        guard cleaned.hasPrefix("/") || cleaned.hasPrefix("~/") || cleaned == "~" || cleaned.lowercased().hasPrefix("file://") else {
            return nil
        }

        let expanded = expandPath(cleaned)
        guard FileManager.default.fileExists(atPath: expanded) else { return nil }
        return findGitRoot(startingAt: expanded)
    }

    private static func findGitRoot(startingAt path: String) -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return nil }

        var currentURL = URL(fileURLWithPath: path).standardizedFileURL
        if !isDir.boolValue {
            currentURL = currentURL.deletingLastPathComponent()
        }

        for _ in 0..<64 {
            let gitEntry = currentURL.appendingPathComponent(".git").path
            if fm.fileExists(atPath: gitEntry) {
                return currentURL.path
            }
            let parent = currentURL.deletingLastPathComponent()
            if parent.path == currentURL.path {
                break
            }
            currentURL = parent
        }
        return nil
    }

    private static func splitTitleSegments(_ title: String) -> [String] {
        var working = title
        for separator in [" — ", " – ", " | ", " · ", " - ", "\t", "\n"] {
            working = working.replacingOccurrences(of: separator, with: "\u{001F}")
        }
        return working
            .split(separator: "\u{001F}")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func extractEmbeddedPath(from text: String) -> String? {
        let prefixes = ["file://", "~/", "/"]
        for prefix in prefixes {
            var searchStart = text.startIndex
            while let range = text.range(of: prefix, range: searchStart..<text.endIndex) {
                let isBoundary: Bool
                if range.lowerBound == text.startIndex {
                    isBoundary = true
                } else {
                    let prev = text[text.index(before: range.lowerBound)]
                    isBoundary = prev.isWhitespace || ":([\"'@".contains(prev)
                }
                if isBoundary {
                    let tail = String(text[range.lowerBound...])
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(
                            CharacterSet(charactersIn: "\"'()[]{}<>,;")
                        ))
                    if !tail.isEmpty {
                        // Try progressively trimming trailing whitespace-separated tokens to handle paths with spaces
                        var candidate = tail
                        while !candidate.isEmpty {
                            let expanded = expandPath(candidate)
                            if FileManager.default.fileExists(atPath: expanded) {
                                return candidate
                            }
                            guard let lastSpace = candidate.lastIndex(of: " ") else { break }
                            candidate = String(candidate[..<lastSpace]).trimmingCharacters(
                                in: CharacterSet(charactersIn: "\"'()[]{}<>,;:")
                            )
                        }
                    }
                }
                searchStart = range.upperBound
            }
        }
        return nil
    }

    private static func buildCandidateFolderNames(from hint: String, segments: [String]) -> Set<String> {
        var names = Set<String>()
        for segment in segments {
            let trimmed = segment.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(
                CharacterSet(charactersIn: "\"'()[]{}<>")
            ))
            if !trimmed.isEmpty {
                names.insert(trimmed.lowercased())
            }
            // Strip trailing parenthetical annotations like "OmniVoice (Workspace)" -> "OmniVoice"
            if let parenIdx = trimmed.firstIndex(of: "(") {
                let prefix = String(trimmed[..<parenIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty {
                    names.insert(prefix.lowercased())
                }
            }
        }
        let tokenSeparators = CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: "/\\—–|•·()[]{}<>,;:\"'")
        )
        for token in hint.components(separatedBy: tokenSeparators) {
            let lowered = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lowered.count >= 3 {
                names.insert(lowered)
            }
        }
        return names
    }

    private static func pickBetterMatch(
        _ current: (path: String, hasGit: Bool, nameLength: Int)?,
        _ candidate: (path: String, hasGit: Bool, nameLength: Int)
    ) -> (path: String, hasGit: Bool, nameLength: Int) {
        guard let current else { return candidate }
        if candidate.hasGit != current.hasGit {
            return candidate.hasGit ? candidate : current
        }
        if candidate.nameLength != current.nameLength {
            return candidate.nameLength > current.nameLength ? candidate : current
        }
        return current
    }

    private static func gitStatusPaths(in rootPath: String) -> [String] {
        guard let output = runGit(
            in: rootPath,
            arguments: ["--no-optional-locks", "-c", "core.quotepath=false", "status", "--porcelain"]
        ) else {
            return []
        }

        var paths: [String] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.count >= 4 else { continue }
            let status = String(line.prefix(2))
            if status.contains("D") { continue }
            var pathPart = String(line.dropFirst(3))
            if let arrowRange = pathPart.range(of: " -> ") {
                pathPart = String(pathPart[arrowRange.upperBound...])
            }
            if pathPart.hasPrefix("\""), pathPart.hasSuffix("\""), pathPart.count >= 2 {
                pathPart = String(pathPart.dropFirst().dropLast())
            }
            if !pathPart.isEmpty {
                paths.append(pathPart)
            }
        }
        return paths
    }

    private static func gitRecentDiffPaths(in rootPath: String) -> [String] {
        guard let output = runGit(
            in: rootPath,
            arguments: ["--no-optional-locks", "-c", "core.quotepath=false", "diff", "--name-only", "HEAD~3..HEAD"]
        ) else {
            return []
        }

        return output
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func runGit(in rootPath: String, arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", rootPath] + arguments

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func discoverRecentSourceFiles(at rootPath: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: rootPath).standardizedFileURL

        var searchRoots: [URL] = []
        for subdir in preferredSourceSubdirs {
            let candidate = rootURL.appendingPathComponent(subdir)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                searchRoots.append(candidate)
            }
        }
        // Always include the root directory as a fallback so flat temp repos and root-level files are covered.
        searchRoots.append(rootURL)

        var discovered: [(path: String, modifiedAt: Date)] = []
        var seenPaths = Set<String>()
        var visitedCount = 0

        for searchRoot in searchRoots {
            guard visitedCount < maxFilesystemEntriesVisited else { break }
            let baseComponentCount = searchRoot.standardizedFileURL.pathComponents.count

            guard let enumerator = fm.enumerator(
                at: searchRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            while let url = enumerator.nextObject() as? URL {
                visitedCount += 1
                if visitedCount > maxFilesystemEntriesVisited {
                    break
                }

                let standardized = url.standardizedFileURL
                let depth = standardized.pathComponents.count - baseComponentCount
                let values = try? standardized.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])

                if values?.isDirectory == true {
                    let name = standardized.lastPathComponent
                    if ignoredDirectoryNames.contains(name) || depth >= maxFilesystemDepth {
                        enumerator.skipDescendants()
                    }
                    continue
                }

                let ext = standardized.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else { continue }
                guard seenPaths.insert(standardized.path).inserted else { continue }

                let modifiedAt = values?.contentModificationDate ?? .distantPast
                discovered.append((standardized.path, modifiedAt))
            }
        }

        discovered.sort { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.path < rhs.path
        }

        return Array(discovered.prefix(limit).map(\.path))
    }

    private static func readBoundedSource(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxFileBytesToScan), !data.isEmpty else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

/// Formats dictated text using a live `RepoCodeSnapshot`, replacing spoken filename phrases
/// and distinctive multi-word code symbol phrases with exact repository filenames and identifiers,
/// optionally wrapped in Markdown inline backticks while preserving existing code spans.
public enum CodeSpeakFormatter {
    private struct Segment {
        let isCode: Bool
        let text: String
    }

    private struct ProseToken {
        let range: Range<String.Index>
        let text: String
        let lower: String
        let isWord: Bool
    }

    /// Replaces spoken filenames and distinctive multi-word symbols in `text` using `snapshot`.
    /// Existing inline backticks and fenced code blocks are preserved verbatim so code is never double-wrapped.
    public static func format(
        _ text: String,
        snapshot: RepoCodeSnapshot,
        wrapInBackticks: Bool = true
    ) -> String {
        guard !text.isEmpty else { return text }

        // Build lookup tables: explicit fileStems > derived fileNames > distinctive multi-word symbols.
        var phraseMap: [String: String] = [:]
        var exactFilenameMap: [String: String] = [:]
        var exactIdentifierMap: [String: String] = [:]

        // 1. Explicit fileStems from snapshot (highest precedence).
        for (rawPhrase, fileName) in snapshot.fileStems {
            let trimmedFile = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedFile.isEmpty else { continue }
            let normalized = normalizePhrase(rawPhrase)
            guard !normalized.isEmpty else { continue }
            if normalized.contains(".") && !normalized.contains(" ") {
                exactFilenameMap[normalized] = trimmedFile
            }
            phraseMap[normalized] = trimmedFile
        }

        // 2. Derived spoken forms from snapshot.fileNames (fills any missing variants).
        for rawFileName in snapshot.fileNames {
            let fileName = rawFileName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fileName.isEmpty else { continue }
            for variant in RepoCodeIndexer.spokenFilenameVariants(for: fileName) {
                if variant.contains(".") && !variant.contains(" ") {
                    if exactFilenameMap[variant] == nil {
                        exactFilenameMap[variant] = fileName
                    }
                }
                if phraseMap[variant] == nil {
                    phraseMap[variant] = fileName
                }
            }
        }

        // 3. Distinctive multi-word symbols (length >= 6, >= 2 camel/snake words, never single common words).
        for rawSymbol in snapshot.symbols {
            let symbol = rawSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
            guard RepoCodeIndexer.isDistinctiveSymbol(symbol) else { continue }
            let spoken = RepoCodeIndexer.splitIdentifierWords(symbol).joined(separator: " ")
            guard !spoken.isEmpty else { continue }
            if phraseMap[spoken] == nil {
                phraseMap[spoken] = symbol
            }
            if exactIdentifierMap[symbol] == nil {
                exactIdentifierMap[symbol] = symbol
            }
        }

        guard !phraseMap.isEmpty || !exactFilenameMap.isEmpty || !exactIdentifierMap.isEmpty else {
            return text
        }

        let maxPhraseWords = min(
            8,
            max(1, phraseMap.keys.map { $0.split(separator: " ").count }.max() ?? 1)
        )

        let segments = splitCodeSpans(text)
        var output = ""
        output.reserveCapacity(text.count + 16)

        for segment in segments {
            if segment.isCode {
                output.append(segment.text)
            } else {
                output.append(formatProse(
                    segment.text,
                    phraseMap: phraseMap,
                    exactFilenameMap: exactFilenameMap,
                    exactIdentifierMap: exactIdentifierMap,
                    maxPhraseWords: maxPhraseWords,
                    wrapInBackticks: wrapInBackticks
                ))
            }
        }

        return output
    }

    // MARK: - Code-Span Splitting & Prose Replacement

    /// Splits `text` into protected code spans (inline `` `...` `` and fenced ```` ```...``` ````)
    /// and unprotected prose segments so existing backticks are never double-wrapped.
    private static func splitCodeSpans(_ text: String) -> [Segment] {
        guard text.contains("`") else {
            return [Segment(isCode: false, text: text)]
        }

        var segments: [Segment] = []
        var proseStart = text.startIndex
        var cursor = text.startIndex

        while cursor < text.endIndex {
            if text[cursor] == "`" {
                // Count opening backtick run.
                let tickStart = cursor
                var tickCount = 0
                while cursor < text.endIndex, text[cursor] == "`" {
                    tickCount += 1
                    cursor = text.index(after: cursor)
                }

                // Search for matching closing backtick run.
                var search = cursor
                var closingEnd: String.Index?
                while search < text.endIndex {
                    if text[search] == "`" {
                        var closeCount = 0
                        var closeCursor = search
                        while closeCursor < text.endIndex, text[closeCursor] == "`" {
                            closeCount += 1
                            closeCursor = text.index(after: closeCursor)
                        }
                        if (tickCount >= 3 && closeCount >= tickCount) || (tickCount < 3 && closeCount == tickCount) {
                            closingEnd = closeCursor
                            break
                        }
                        search = closeCursor
                    } else {
                        search = text.index(after: search)
                    }
                }

                if let end = closingEnd {
                    if proseStart < tickStart {
                        segments.append(Segment(isCode: false, text: String(text[proseStart..<tickStart])))
                    }
                    segments.append(Segment(isCode: true, text: String(text[tickStart..<end])))
                    proseStart = end
                    cursor = end
                }
            } else {
                cursor = text.index(after: cursor)
            }
        }

        if proseStart < text.endIndex {
            segments.append(Segment(isCode: false, text: String(text[proseStart..<text.endIndex])))
        }

        return segments
    }

    private static func formatProse(
        _ prose: String,
        phraseMap: [String: String],
        exactFilenameMap: [String: String],
        exactIdentifierMap: [String: String],
        maxPhraseWords: Int,
        wrapInBackticks: Bool
    ) -> String {
        let tokens = tokenizeProse(prose)
        guard !tokens.isEmpty else { return prose }

        var output = ""
        output.reserveCapacity(prose.count + 16)

        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            guard token.isWord else {
                output.append(token.text)
                i += 1
                continue
            }

            // Collect up to `maxPhraseWords` consecutive joinable word tokens.
            var wordIndices: [Int] = [i]
            var hasHyphenJoin = false
            while wordIndices.count < maxPhraseWords {
                let sepIdx = wordIndices[wordIndices.count - 1] + 1
                let nextWordIdx = sepIdx + 1
                guard nextWordIdx < tokens.count,
                      !tokens[sepIdx].isWord,
                      tokens[nextWordIdx].isWord,
                      canJoinWords(across: tokens[sepIdx].text)
                else {
                    break
                }
                if tokens[sepIdx].text == "-" {
                    hasHyphenJoin = true
                }
                wordIndices.append(nextWordIdx)
            }

            var matchedReplacement: String?
            var matchedEndTokenIndex = i

            // Longest phrase match first.
            for count in stride(from: wordIndices.count, through: 1, by: -1) {
                if count >= 2 {
                    let phrase = wordIndices[0..<count]
                        .map { tokens[$0].lower }
                        .joined(separator: " ")
                    if let hit = phraseMap[phrase] {
                        matchedReplacement = hit
                        matchedEndTokenIndex = wordIndices[count - 1]
                        break
                    }
                    if hasHyphenJoin {
                        let startIdx = tokens[wordIndices[0]].range.lowerBound
                        let endIdx = tokens[wordIndices[count - 1]].range.upperBound
                        let rawLower = String(prose[startIdx..<endIdx]).lowercased()
                        if let hit = exactFilenameMap[rawLower] {
                            matchedReplacement = hit
                            matchedEndTokenIndex = wordIndices[count - 1]
                            break
                        }
                    }
                } else {
                    if let hit = exactFilenameMap[token.lower] {
                        matchedReplacement = hit
                        matchedEndTokenIndex = i
                        break
                    }
                    if let hit = exactIdentifierMap[token.text] {
                        matchedReplacement = hit
                        matchedEndTokenIndex = i
                        break
                    }
                    if let hit = phraseMap[token.lower] {
                        matchedReplacement = hit
                        matchedEndTokenIndex = i
                        break
                    }
                }
            }

            if let replacement = matchedReplacement {
                output.append(wrapInBackticks ? "`\(replacement)`" : replacement)
                i = matchedEndTokenIndex + 1
            } else {
                output.append(token.text)
                i += 1
            }
        }

        return output
    }

    private static func tokenizeProse(_ prose: String) -> [ProseToken] {
        var tokens: [ProseToken] = []
        var cursor = prose.startIndex

        while cursor < prose.endIndex {
            let ch = prose[cursor]
            if isWordStartChar(ch) {
                let start = cursor
                cursor = prose.index(after: cursor)
                while cursor < prose.endIndex {
                    let c = prose[cursor]
                    if isWordStartChar(c) {
                        cursor = prose.index(after: cursor)
                    } else if c == "." {
                        let next = prose.index(after: cursor)
                        if next < prose.endIndex && isWordStartChar(prose[next]) {
                            cursor = next
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }
                let slice = String(prose[start..<cursor])
                tokens.append(ProseToken(range: start..<cursor, text: slice, lower: slice.lowercased(), isWord: true))
            } else {
                let start = cursor
                cursor = prose.index(after: cursor)
                while cursor < prose.endIndex && !isWordStartChar(prose[cursor]) {
                    cursor = prose.index(after: cursor)
                }
                let slice = String(prose[start..<cursor])
                tokens.append(ProseToken(range: start..<cursor, text: slice, lower: slice.lowercased(), isWord: false))
            }
        }

        return tokens
    }

    private static func isWordStartChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private static func canJoinWords(across separator: String) -> Bool {
        if separator == "-" {
            return true
        }
        return !separator.isEmpty && separator.allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func normalizePhrase(_ phrase: String) -> String {
        phrase
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
