import Foundation
import XCTest
@testable import OmniVoiceCore

final class RepoCodeIndexTests: XCTestCase {

    // MARK: - Symbol Extraction

    func testExtractSymbolsAcrossSwiftTypeScriptRustAndPython() {
        let swiftSource = """
        import Foundation

        // func ignoredCommentFunc() {}

        @MainActor
        public final class AppDelegate {
            public private(set) var localStreamPolish = true
            public func finishDictation(reason: String) async {}
        }

        public struct RepoCodeSnapshot: Sendable {}
        enum StreamMode { case live }
        actor AudioPipelineActor {}
        protocol SpeechProvider {}
        """

        let swiftSymbols = RepoCodeIndexer.extractSymbols(from: swiftSource, fileExtension: "swift")
        XCTAssertEqual(
            swiftSymbols,
            [
                "AppDelegate",
                "localStreamPolish",
                "finishDictation",
                "RepoCodeSnapshot",
                "StreamMode",
                "AudioPipelineActor",
                "SpeechProvider",
            ]
        )

        let tsSource = """
        // function ignoredTsComment() {}
        export interface RepoSnapshot {
            root: string;
        }
        export type CodeFormatMode = "markdown" | "plain";
        export async function scanWorkspaceFiles(root: string) {
            const localStreamPolish = true;
            return localStreamPolish;
        }
        export default class StreamPunctuator {}
        export const MAX_SYMBOL_COUNT = 180;
        """

        let tsSymbols = RepoCodeIndexer.extractSymbols(from: tsSource, fileExtension: ".tsx")
        XCTAssertEqual(
            tsSymbols,
            [
                "RepoSnapshot",
                "CodeFormatMode",
                "scanWorkspaceFiles",
                "localStreamPolish",
                "StreamPunctuator",
                "MAX_SYMBOL_COUNT",
            ]
        )

        let rustSource = """
        // fn ignored_rust_comment() {}
        pub mod audio_engine;
        pub struct TranscriptBuffer {
            pub text: String,
        }
        pub enum RecordingState {
            Idle,
        }
        pub trait CodeSpeakFormatter {
            fn format_transcript(&self, input: &str) -> String;
        }
        pub(crate) async fn finish_dictation() {}
        pub const fn compute_window_score() -> usize { 42 }
        const MAX_FILES: usize = 40;
        """

        let rustSymbols = RepoCodeIndexer.extractSymbols(from: rustSource, fileExtension: "rs")
        XCTAssertEqual(
            rustSymbols,
            [
                "audio_engine",
                "TranscriptBuffer",
                "RecordingState",
                "CodeSpeakFormatter",
                "format_transcript",
                "finish_dictation",
                "compute_window_score",
                "MAX_FILES",
            ]
        )

        let pythonSource = """
        # def ignored_python_comment(): pass
        DEFAULT_MAX_SYMBOLS = 180

        class RepoCodeIndexer:
            def __init__(self):
                pass

            async def scan_repository(self, root_path: str):
                if DEFAULT_MAX_SYMBOLS == 180:
                    return []

        def finish_dictation(session_id: str) -> None:
            pass
        """

        let pythonSymbols = RepoCodeIndexer.extractSymbols(from: pythonSource, fileExtension: "py")
        XCTAssertEqual(
            pythonSymbols,
            [
                "DEFAULT_MAX_SYMBOLS",
                "RepoCodeIndexer",
                "scan_repository",
                "finish_dictation",
            ]
        )
    }

    // MARK: - CodeSpeakFormatter

    func testFormatTransformsSpokenFilenamesAndDistinctiveSymbols() {
        let snapshot = RepoCodeSnapshot(
            repoRootPath: "/tmp/OmniVoice",
            fileNames: [
                "AppDelegate.swift",
                "StreamPunctuator.swift",
                "LocalGrammarCorrector.swift",
            ],
            fileStems: [
                "app delegate": "AppDelegate.swift",
                "app delegate dot swift": "AppDelegate.swift",
                "appdelegate.swift": "AppDelegate.swift",
                "stream punctuator": "StreamPunctuator.swift",
                "stream punctuator dot swift": "StreamPunctuator.swift",
                "streampunctuator.swift": "StreamPunctuator.swift",
                "local grammar corrector": "LocalGrammarCorrector.swift",
            ],
            symbols: [
                "finishDictation",
                "localStreamPolish",
                "AppDelegate",
                "StreamPunctuator",
                "check",
                "file",
                "work",
                "finish",
            ],
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let formatted = CodeSpeakFormatter.format(
            "in app delegate, check finish dictation and update stream punctuator dot swift",
            snapshot: snapshot
        )
        XCTAssertEqual(
            formatted,
            "in `AppDelegate.swift`, check `finishDictation` and update `StreamPunctuator.swift`"
        )

        let formattedMore = CodeSpeakFormatter.format(
            "check local grammar corrector and update local stream polish.",
            snapshot: snapshot
        )
        XCTAssertEqual(
            formattedMore,
            "check `LocalGrammarCorrector.swift` and update `localStreamPolish`."
        )

        let plain = CodeSpeakFormatter.format(
            "in app delegate, check finish dictation and update stream punctuator dot swift",
            snapshot: snapshot,
            wrapInBackticks: false
        )
        XCTAssertEqual(
            plain,
            "in AppDelegate.swift, check finishDictation and update StreamPunctuator.swift"
        )
    }

    func testFormatPreservesExistingBackticksAndAvoidsFalsePositivesOnOrdinaryProse() {
        let snapshot = RepoCodeSnapshot(
            repoRootPath: "/tmp/OmniVoice",
            fileNames: [
                "AppDelegate.swift",
                "StreamPunctuator.swift",
                "lib.rs",
            ],
            fileStems: [
                "app delegate": "AppDelegate.swift",
                "stream punctuator": "StreamPunctuator.swift",
                "stream punctuator dot swift": "StreamPunctuator.swift",
                "lib dot rs": "lib.rs",
                "lib.rs": "lib.rs",
            ],
            symbols: [
                "finishDictation",
                "localStreamPolish",
                "check",
                "file",
                "finish",
                "work",
            ],
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        // Already-backticked inline code must never be double-wrapped.
        let alreadyFormatted = "in `AppDelegate.swift`, check `finishDictation` and update `StreamPunctuator.swift`"
        XCTAssertEqual(
            CodeSpeakFormatter.format(alreadyFormatted, snapshot: snapshot),
            alreadyFormatted
        )

        // Fenced code blocks must also remain untouched while prose outside is formatted.
        let withFence = """
        ```swift
        // app delegate and finish dictation stay raw here
        ```
        Now check finish dictation in app delegate.
        """
        let expectedWithFence = """
        ```swift
        // app delegate and finish dictation stay raw here
        ```
        Now check `finishDictation` in `AppDelegate.swift`.
        """
        XCTAssertEqual(
            CodeSpeakFormatter.format(withFence, snapshot: snapshot),
            expectedWithFence
        )

        // Ordinary prose must stay completely unchanged.
        let ordinaryProse = "check the file and finish the work"
        XCTAssertEqual(
            CodeSpeakFormatter.format(ordinaryProse, snapshot: snapshot),
            ordinaryProse
        )
    }

    // MARK: - Repository Scanning & Root Resolution

    func testScanRepositoryOnTempDirectoryWithSwiftAndRustFiles() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("RepoCodeIndexTests-\(UUID().uuidString)", isDirectory: true)
        let sourcesDir = tempRoot.appendingPathComponent("Sources", isDirectory: true)
        let rustDir = tempRoot.appendingPathComponent("crates/core/src", isDirectory: true)

        try fm.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: rustDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let swiftFile = sourcesDir.appendingPathComponent("AppDelegate.swift")
        let swiftContent = """
        public final class AppDelegate {
            public func finishDictation() {}
            public var localStreamPolish = true
        }
        """
        try swiftContent.write(to: swiftFile, atomically: true, encoding: .utf8)

        let rustFile = rustDir.appendingPathComponent("lib.rs")
        let rustContent = """
        pub struct AudioChunkBuffer {}
        pub fn process_audio_frame() {}
        """
        try rustContent.write(to: rustFile, atomically: true, encoding: .utf8)

        let snapshot = RepoCodeIndexer.scanRepository(at: tempRoot.path)

        XCTAssertEqual(snapshot.repoRootPath, tempRoot.standardizedFileURL.path)
        XCTAssertTrue(snapshot.fileNames.contains("AppDelegate.swift"))
        XCTAssertTrue(snapshot.fileNames.contains("lib.rs"))

        XCTAssertEqual(snapshot.fileStems["app delegate"], "AppDelegate.swift")
        XCTAssertEqual(snapshot.fileStems["app delegate dot swift"], "AppDelegate.swift")
        XCTAssertEqual(snapshot.fileStems["appdelegate.swift"], "AppDelegate.swift")
        XCTAssertEqual(snapshot.fileStems["lib dot rs"], "lib.rs")
        XCTAssertEqual(snapshot.fileStems["lib.rs"], "lib.rs")
        XCTAssertNil(snapshot.fileStems["lib"], "Generic single-word stem 'lib' must not map without extension")

        XCTAssertTrue(snapshot.symbols.contains("AppDelegate"))
        XCTAssertTrue(snapshot.symbols.contains("finishDictation"))
        XCTAssertTrue(snapshot.symbols.contains("localStreamPolish"))
        XCTAssertTrue(snapshot.symbols.contains("AudioChunkBuffer"))
        XCTAssertTrue(snapshot.symbols.contains("process_audio_frame"))

        let vocab = Set(snapshot.vocabularyTerms)
        XCTAssertTrue(vocab.contains("AppDelegate.swift"))
        XCTAssertTrue(vocab.contains("lib.rs"))
        XCTAssertTrue(vocab.contains("finishDictation"))
        XCTAssertTrue(vocab.contains("process_audio_frame"))

        let formatted = CodeSpeakFormatter.format(
            "check app delegate for finish dictation and inspect lib dot rs for process audio frame",
            snapshot: snapshot
        )
        XCTAssertEqual(
            formatted,
            "check `AppDelegate.swift` for `finishDictation` and inspect `lib.rs` for `process_audio_frame`"
        )
    }

    func testResolveRepoRootFromNestedPathAndWorkspaceTitle() throws {
        let fm = FileManager.default
        let workspaceParent = fm.temporaryDirectory
            .appendingPathComponent("RepoRootTests-\(UUID().uuidString)", isDirectory: true)
        let repoDir = workspaceParent.appendingPathComponent("OmniVoiceSample", isDirectory: true)
        let gitDir = repoDir.appendingPathComponent(".git", isDirectory: true)
        let nestedDir = repoDir.appendingPathComponent("Sources/Core", isDirectory: true)

        try fm.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workspaceParent) }

        let nestedFile = nestedDir.appendingPathComponent("RepoCodeIndex.swift")
        try "// sample\n".write(to: nestedFile, atomically: true, encoding: .utf8)

        let expectedRoot = repoDir.standardizedFileURL.path

        XCTAssertEqual(
            RepoCodeIndexer.resolveRepoRoot(fromHintPathOrTitle: nestedFile.path),
            expectedRoot
        )
        XCTAssertEqual(
            RepoCodeIndexer.resolveRepoRoot(
                fromHintPathOrTitle: "RepoCodeIndex.swift — OmniVoiceSample",
                knownWorkspaceRoots: [workspaceParent.path]
            ),
            expectedRoot
        )
        XCTAssertNil(
            RepoCodeIndexer.resolveRepoRoot(
                fromHintPathOrTitle: "Safari — Documentation",
                knownWorkspaceRoots: [workspaceParent.path]
            )
        )
    }
}
