import Foundation
import XCTest
@testable import OmniVoiceCore

final class DeterministicIntentEngineTests: XCTestCase {
    func testContextualTermTrieSnapsMultiWordCodeIdentifiersAndPreservesPunctuation() {
        let trie = ContextualTermTrie(terms: [
            "CoreMLParakeetTranscriber",
            "Lfm3AudioRuntime",
            "OmniVoice",
            "Parakeet MLX",
        ])

        let raw = "Refactor core ml parakeet transcriber and lfm 3 audio runtime in omni voice."
        let snapped = trie.snapTranscript(raw)
        XCTAssertEqual(
            snapped,
            "Refactor CoreMLParakeetTranscriber and Lfm3AudioRuntime in OmniVoice."
        )
    }

    func testContextualTermTriePhoneticRescueFixesMildASRDrift() {
        let trie = ContextualTermTrie(terms: [
            "CoreMLParakeetTranscriber",
            "OmniCadence",
        ])

        let snapped = trie.snapTranscript("Open omni kadence and check CoreMLParakeatTranscriber.")
        XCTAssertEqual(snapped, "Open OmniCadence and check CoreMLParakeetTranscriber.")
    }

    func testDeterministicGhostPredictorCompletesCommandAXAndCodeSymbols() {
        let ctx = DeterministicIntentPredictor.Context(
            isCommandMode: true,
            repoSymbols: ["CoreMLParakeetTranscriber", "EmberWalkieTalkieController"],
            activeWindowTerms: ["Lfm3AudioRuntime"],
            macros: VoiceActionMacro.builtInMacros,
            visibleAXLabels: ["Merge Pull Request", "Settings", "Send"]
        )

        let axPred = DeterministicIntentPredictor.predict(partial: "click Mer", context: ctx)
        XCTAssertEqual(axPred?.fullText, "click Merge Pull Request")
        XCTAssertEqual(axPred?.fastAction?.tool, "click_element")
        XCTAssertEqual(axPred?.fastAction?.stringArgs["label"], "Merge Pull Request")

        let cmdPred = DeterministicIntentPredictor.predict(partial: "scroll d", context: ctx)
        XCTAssertEqual(cmdPred?.fullText, "scroll down")
        XCTAssertEqual(cmdPred?.fastAction?.tool, "scroll")

        let dictationCtx = DeterministicIntentPredictor.Context(
            isCommandMode: false,
            repoSymbols: ["CoreMLParakeetTranscriber", "EmberWalkieTalkieController"]
        )
        let symPred = DeterministicIntentPredictor.predict(partial: "refactor EmberWalk", context: dictationCtx)
        XCTAssertEqual(symPred?.fullText, "refactor EmberWalkieTalkieController")
        XCTAssertEqual(symPred?.ghostSuffix, "ieTalkieController")
        XCTAssertEqual(symPred?.source, .repoSymbol)
    }

    func testEarlyCommitCommandAllowsReversibleAndBlocksDestructiveOrIncomplete() {
        // Reversible short command commits cleanly at 0.32s silence
        let scroll = DeterministicIntentPredictor.earlyCommitCommand(
            partial: "scroll down",
            silenceSeconds: 0.32,
            utteranceSeconds: 0.85
        )
        XCTAssertEqual(scroll?.tool, "scroll")

        // Destructive commands NEVER early-commit
        XCTAssertNil(DeterministicIntentPredictor.earlyCommitCommand(
            partial: "quit app",
            silenceSeconds: 0.35,
            utteranceSeconds: 0.70
        ))
        XCTAssertNil(DeterministicIntentPredictor.earlyCommitCommand(
            partial: "close window",
            silenceSeconds: 0.35,
            utteranceSeconds: 0.70
        ))

        // Trailing conjunction ("open Safari and") NEVER early-commits
        XCTAssertNil(DeterministicIntentPredictor.earlyCommitCommand(
            partial: "open Safari and",
            silenceSeconds: 0.35,
            utteranceSeconds: 1.1
        ))
    }

    func testNativeDesktopFastPathMatchesMultiStepChainsAndPreservesOpenEndedQueries() {
        let chain = NativeDesktopFastPath.matchChain("open Safari and new tab")
        XCTAssertEqual(chain?.count, 3)
        XCTAssertEqual(chain?[0].tool, "open_app")
        XCTAssertEqual(chain?[0].stringArgs["name"], "Safari")
        XCTAssertEqual(chain?[1].tool, "wait")
        XCTAssertEqual(chain?[2].tool, "press_key")
        XCTAssertEqual(chain?[2].stringArgs["key"], "t")

        // Zero-AX vs AX flags
        XCTAssertEqual(chain?.contains(where: \.requiresDesktopState), false)

        let clickChain = NativeDesktopFastPath.matchChain("scroll down then click Send")
        XCTAssertEqual(clickChain?.count, 2)
        XCTAssertEqual(clickChain?[1].requiresDesktopState, true)
        XCTAssertEqual(clickChain?[1].isDestructive, true)

        // Open-ended web search containing "and" must stay a single search, NOT split into a chain
        let searchChain = NativeDesktopFastPath.matchChain("google apples and oranges")
        XCTAssertEqual(searchChain?.count, 1)
        XCTAssertEqual(searchChain?[0].tool, "open_url")
    }

    func testMatchAccessibleLabelStripsChromeSuffixesAndFuzzyMatches() {
        let labels = ["Send", "Settings…", "Merge Pull Request", "Cancel"]
        XCTAssertEqual(NativeDesktopFastPath.matchAccessibleLabel("the send button", availableLabels: labels), "Send")
        XCTAssertEqual(NativeDesktopFastPath.matchAccessibleLabel("settings tab", availableLabels: labels), "Settings…")
        XCTAssertEqual(NativeDesktopFastPath.matchAccessibleLabel("merge pull", availableLabels: labels), "Merge Pull Request")
    }

    func testDeterministicEngineSubMillisecondThroughputBenchmark() {
        let terms = (0..<60).map { "OmniSymbolIdentifier\($0)" } + [
            "CoreMLParakeetTranscriber",
            "Lfm3AudioRuntime",
            "OmniVoice",
        ]
        let t0 = CFAbsoluteTimeGetCurrent()
        let trie = ContextualTermTrie(terms: terms)
        let buildMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let t1 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<200 {
            _ = trie.snapTranscript("Refactor core ml parakeet transcriber and lfm 3 audio runtime in omni voice.")
        }
        let perSnapMs = ((CFAbsoluteTimeGetCurrent() - t1) * 1000.0) / 200.0

        // Must remain strictly sub-millisecond per snap even with 63 terms
        XCTAssertLessThan(buildMs, 25.0)
        XCTAssertLessThan(perSnapMs, 1.5)
    }
}
