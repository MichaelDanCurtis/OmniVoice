import Foundation
import XCTest
@testable import OmniVoiceCore

final class CustomStyleAndTargetLockTests: XCTestCase {
    func testCustomDictationStyleRoundTripsAndPreservesSettings() throws {
        let custom = CustomDictationStyle(
            id: "style-slack-casual",
            name: "Slack Casual",
            baseStyle: .concise,
            aiMode: .alwaysAI,
            customPrompt: "Keep messages short, warm, and bulleted for lists.",
            punctuationEngine: .fastRules,
            grammarEngine: .harperRust,
            prosodyPunctuationEnabled: true,
            codeSpeakEnabled: true,
            codeSpeakWrapBackticks: false,
            instantPasteSilentUpgrade: true
        )

        var config = NextGenVoiceConfiguration.defaults
        config.customDictationStyles = [custom]
        config.activeCustomStyleID = custom.id
        config.targetLockMouseEnabled = true
        config.targetLockMouseButton = MouseButtonBinding(buttonNumber: 4)

        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(NextGenVoiceConfiguration.self, from: encoded)

        XCTAssertEqual(decoded.customDictationStyles, [custom])
        XCTAssertEqual(decoded.activeCustomStyleID, "style-slack-casual")
        XCTAssertTrue(decoded.targetLockMouseEnabled)
        XCTAssertEqual(decoded.targetLockMouseButton, MouseButtonBinding(buttonNumber: 4))
        XCTAssertTrue(custom.summaryLine.contains("AI Polish"))
        XCTAssertTrue(custom.summaryLine.contains("Code Speak"))
    }

    func testLegacyNextGenConfigurationDecodesDefaultsForNewFields() throws {
        let legacyJSON = """
        {
            "instant_paste_silent_upgrade_enabled": true,
            "retro_capture_enabled": false,
            "prosody_punctuation_enabled": true,
            "code_speak_enabled": true,
            "code_speak_wrap_backticks": true,
            "speaker_voiceprints_enabled": false,
            "voice_action_macros_enabled": true,
            "ember_walkie_talkie_auto_speak_enabled": true
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(NextGenVoiceConfiguration.self, from: legacyJSON)
        XCTAssertFalse(decoded.targetLockMouseEnabled)
        XCTAssertEqual(decoded.targetLockMouseButton, .defaultTargetLock)
        XCTAssertTrue(decoded.customDictationStyles.isEmpty)
        XCTAssertNil(decoded.activeCustomStyleID)
    }
}
