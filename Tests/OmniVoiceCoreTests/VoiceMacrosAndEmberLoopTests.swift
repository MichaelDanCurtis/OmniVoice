import Foundation
import XCTest
@testable import OmniVoiceCore

final class VoiceMacrosAndEmberLoopTests: XCTestCase {
    // MARK: - VoiceActionMacroParser Tests

    func testBuiltInMacrosContainExpectedWorkflows() {
        let macros = VoiceActionMacro.builtInMacros
        XCTAssertEqual(macros.count, 4)

        let wrapUp = macros.first { $0.name == "Wrap Up This Call" }
        XCTAssertEqual(
            wrapUp?.steps.map(\.kind),
            [.stopActiveMeetingRecording, .summarizeActiveMeeting, .saveToNotes, .sendToEmber]
        )

        let fileBug = macros.first { $0.name == "File a Bug" }
        XCTAssertEqual(
            fileBug?.steps.map(\.kind),
            [.captureActiveWindowContext, .askAI, .copyToClipboard, .sendToEmber]
        )

        let briefing = macros.first { $0.name == "Send Briefing to Ember" }
        XCTAssertEqual(
            briefing?.steps.map(\.kind),
            [.captureActiveWindowContext, .captureClipboard, .sendToEmber]
        )

        let quickNote = macros.first { $0.name == "Quick Note This" }
        XCTAssertEqual(quickNote?.steps.map(\.kind), [.saveToNotes])
    }

    func testVoiceActionMacroParserMatchesTriggersAndTrailingPayloads() {
        let macros = VoiceActionMacro.builtInMacros

        let wrapUp = VoiceActionMacroParser.match("Wrap up this call.", in: macros)
        XCTAssertEqual(wrapUp?.macro.name, "Wrap Up This Call")
        XCTAssertNil(wrapUp?.trailingInput)

        let fileBug = VoiceActionMacroParser.match("Please file a bug, the HUD clipped on resize", in: macros)
        XCTAssertEqual(fileBug?.macro.name, "File a Bug")
        XCTAssertEqual(fileBug?.trailingInput, "the HUD clipped on resize")

        let quickNote = VoiceActionMacroParser.match("Take a quick note: call Sarah tomorrow", in: macros)
        XCTAssertEqual(quickNote?.macro.name, "Quick Note This")
        XCTAssertEqual(quickNote?.trailingInput, "call Sarah tomorrow")

        let briefing = VoiceActionMacroParser.match("Send briefing to Ember", in: macros)
        XCTAssertEqual(briefing?.macro.name, "Send Briefing to Ember")
        XCTAssertNil(briefing?.trailingInput)

        let politeLeadIn = VoiceActionMacroParser.match("Hey, can you brief Ember on this — staging is red", in: macros)
        XCTAssertEqual(politeLeadIn?.macro.name, "Send Briefing to Ember")
        XCTAssertEqual(politeLeadIn?.trailingInput, "staging is red")
    }

    func testVoiceActionMacroParserIgnoresDisabledMacrosAndOrdinaryProse() {
        var macros = VoiceActionMacro.builtInMacros
        if let bugIdx = macros.firstIndex(where: { $0.name == "File a Bug" }) {
            macros[bugIdx].enabled = false
        }

        // Disabled macro must be ignored.
        XCTAssertNil(VoiceActionMacroParser.match("File a bug, dark mode flickers", in: macros))

        // Ordinary mid-sentence prose must never falsely trigger macros.
        XCTAssertNil(
            VoiceActionMacroParser.match(
                "I need to wrap up this call soon with Bob",
                in: VoiceActionMacro.builtInMacros
            )
        )
        XCTAssertNil(
            VoiceActionMacroParser.match(
                "don't file a bug yet",
                in: VoiceActionMacro.builtInMacros
            )
        )
        XCTAssertNil(
            VoiceActionMacroParser.match(
                "We should send briefing to Ember after standup",
                in: VoiceActionMacro.builtInMacros
            )
        )
        XCTAssertNil(
            VoiceActionMacroParser.match(
                "file a bugfix for the sidebar",
                in: VoiceActionMacro.builtInMacros
            )
        )
    }

    func testVoiceActionMacroParserRendersAllTemplatePlaceholders() {
        let template = """
        Date: {{date}}
        Input: {{input}}
        Previous: {{previous}}
        Clipboard: {{clipboard}}
        Window: {{window_context}}
        """

        let rendered = VoiceActionMacroParser.renderTemplate(
            template,
            input: "HUD clipped on resize",
            previous: "Summary output",
            clipboard: "EXC_BAD_ACCESS at 0x0",
            windowContext: "Xcode — OmniVoice.swift",
            dateString: "2026-11-28"
        )

        XCTAssertEqual(
            rendered,
            """
            Date: 2026-11-28
            Input: HUD clipped on resize
            Previous: Summary output
            Clipboard: EXC_BAD_ACCESS at 0x0
            Window: Xcode — OmniVoice.swift
            """
        )

        // Single-pass substitution must not recursively expand placeholder-like text inside values.
        let safeRendered = VoiceActionMacroParser.renderTemplate(
            "User said: {{input}} | Clip: {{clipboard}}",
            input: "literal {{clipboard}} text",
            previous: "",
            clipboard: "SECRET",
            windowContext: "",
            dateString: "2026-11-28"
        )
        XCTAssertEqual(safeRendered, "User said: literal {{clipboard}} text | Clip: SECRET")
    }

    func testVoiceActionMacroCodableRoundTrip() throws {
        let macros = VoiceActionMacro.builtInMacros
        let data = try JSONEncoder().encode(macros)
        let decoded = try JSONDecoder().decode([VoiceActionMacro].self, from: data)
        XCTAssertEqual(decoded, macros)
    }

    func testExpandedNodeLibraryKindsAndSelectionPlaceholder() throws {
        let expectedNewKinds: [VoiceMacroStepKind] = [
            .captureSelectedText,
            .captureScreenshot,
            .rewriteWithTone,
            .translateText,
            .extractActionItems,
            .runCommandModeAction,
            .openURLOrApp,
            .runShellCommand,
            .sendNotification,
        ]
        for kind in expectedNewKinds {
            XCTAssertTrue(VoiceMacroStepKind.libraryCases.contains(kind))
            XCTAssertFalse(kind.displayName.isEmpty)
        }
        XCTAssertFalse(VoiceMacroStepKind.libraryCases.contains(.sendToInferno))

        let customMacro = VoiceActionMacro(
            id: "test.new-nodes",
            name: "Visual Translate Flow",
            triggers: ["translate selection"],
            steps: expectedNewKinds.map { VoiceMacroStep(kind: $0, template: "{{selection}}") }
        )
        let encoded = try JSONEncoder().encode(customMacro)
        let decoded = try JSONDecoder().decode(VoiceActionMacro.self, from: encoded)
        XCTAssertEqual(decoded.steps.map(\.kind), expectedNewKinds)

        let rendered = VoiceActionMacroParser.renderTemplate(
            "Selected: {{selection}} | Prev: {{previous}}",
            input: "",
            previous: "done",
            clipboard: "",
            windowContext: "",
            dateString: "2026-11-29",
            selection: "Hello world"
        )
        XCTAssertEqual(rendered, "Selected: Hello world | Prev: done")
    }

    // MARK: - EmberWalkieTalkieParser Tests

    func testEmberWalkieTalkieParserStartTriggers() {
        XCTAssertEqual(
            EmberWalkieTalkieParser.parse("Walkie talkie with Ember", isLoopActive: false),
            .start(initialPrompt: nil)
        )
        XCTAssertEqual(
            EmberWalkieTalkieParser.parse("Hey, walkie-talkie with Ember.", isLoopActive: false),
            .start(initialPrompt: nil)
        )
        XCTAssertEqual(
            EmberWalkieTalkieParser.parse("Voice chat with Ember, check my deployments", isLoopActive: false),
            .start(initialPrompt: "check my deployments")
        )
        XCTAssertEqual(
            EmberWalkieTalkieParser.parse("Live chat with Ember: summarize today's alerts", isLoopActive: false),
            .start(initialPrompt: "summarize today's alerts")
        )
        XCTAssertEqual(
            EmberWalkieTalkieParser.parse("Please keep talking to Ember", isLoopActive: false),
            .start(initialPrompt: nil)
        )
        XCTAssertEqual(
            EmberWalkieTalkieParser.parse("Start Ember voice mode and check my calendar", isLoopActive: false),
            .start(initialPrompt: "check my calendar")
        )
        XCTAssertEqual(
            EmberWalkieTalkieParser.parse("Can you talk live with Ember?", isLoopActive: false),
            .start(initialPrompt: nil)
        )

        // Ordinary prose mentioning walkie talkie must not trigger.
        XCTAssertNil(
            EmberWalkieTalkieParser.parse("I love using walkie talkie with Ember on drives", isLoopActive: false)
        )
        // Single-shot Ember summons remain handled by EmberVoiceCommandParser.
        XCTAssertNil(EmberWalkieTalkieParser.parse("Talk to Ember", isLoopActive: false))
        XCTAssertNil(EmberWalkieTalkieParser.parse("Hey Ember, check my servers", isLoopActive: false))
    }

    func testEmberWalkieTalkieParserStopAndBargeInRespectActiveState() {
        let stopPhrases = [
            "Goodbye Ember",
            "Goodbye, Ember!",
            "Bye Ember.",
            "Please stop talking to Ember",
            "Exit Ember voice",
            "End voice chat.",
            "Done talking",
            "Okay, that's all, Ember.",
            "That’s all Ember",
        ]

        for phrase in stopPhrases {
            XCTAssertNil(
                EmberWalkieTalkieParser.parse(phrase, isLoopActive: false),
                "Stop phrase '\(phrase)' should be ignored when loop is inactive"
            )
            XCTAssertEqual(
                EmberWalkieTalkieParser.parse(phrase, isLoopActive: true),
                .stop,
                "Stop phrase '\(phrase)' should parse as .stop when loop is active"
            )
        }

        let cancelPhrases = [
            "Stop speaking",
            "Please stop speaking!",
            "Quiet",
            "Shut up",
            "Be quiet.",
            "Hey, hold on!",
        ]

        for phrase in cancelPhrases {
            XCTAssertNil(
                EmberWalkieTalkieParser.parse(phrase, isLoopActive: false),
                "Barge-in phrase '\(phrase)' should be ignored when loop is inactive"
            )
            XCTAssertEqual(
                EmberWalkieTalkieParser.parse(phrase, isLoopActive: true),
                .cancelSpeech,
                "Barge-in phrase '\(phrase)' should parse as .cancelSpeech when loop is active"
            )
        }

        // Mid-sentence prose must not accidentally stop or barge in even while active.
        XCTAssertNil(
            EmberWalkieTalkieParser.parse("Hold on to that idea and draft a follow-up", isLoopActive: true)
        )
        XCTAssertNil(
            EmberWalkieTalkieParser.parse("I am done talking about Q3, let's check Q4", isLoopActive: true)
        )
    }

    // MARK: - EmberWalkieTalkieSession State Machine Tests

    func testEmberWalkieTalkieSessionLifecycleAndAutoReopen() {
        var session = EmberWalkieTalkieSession()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(session.turns.isEmpty)
        XCTAssertNil(session.lastError)
        XCTAssertTrue(session.autoReopenMicAfterSpeech)

        // Transitions while inactive should be no-ops.
        session.beginListening()
        XCTAssertEqual(session.phase, .idle)

        // Start hands-free loop.
        session.start()
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(session.phase, .listening)

        session.beginTranscribing()
        XCTAssertEqual(session.phase, .transcribing)

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        session.beginThinking(userText: "How are the staging pods doing?", timestamp: t1)
        XCTAssertEqual(session.phase, .thinking)
        XCTAssertEqual(session.turns.count, 1)
        XCTAssertTrue(session.turns[0].isUser)
        XCTAssertEqual(session.turns[0].text, "How are the staging pods doing?")
        XCTAssertEqual(session.turns[0].timestamp, t1)

        let t2 = Date(timeIntervalSince1970: 1_700_000_005)
        session.beginSpeaking(emberReply: "All four pods are green.", timestamp: t2)
        XCTAssertEqual(session.phase, .speaking)
        XCTAssertEqual(session.turns.count, 2)
        XCTAssertFalse(session.turns[1].isUser)
        XCTAssertEqual(session.turns[1].text, "All four pods are green.")
        XCTAssertEqual(session.turns[1].timestamp, t2)

        // With autoReopenMicAfterSpeech == true, finishing speech re-enters .listening.
        session.finishSpeaking()
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(session.phase, .listening)

        // With autoReopenMicAfterSpeech == false, finishing speech returns to .idle while staying active.
        session.autoReopenMicAfterSpeech = false
        session.beginSpeaking(emberReply: "Anything else?")
        session.finishSpeaking()
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(session.phase, .idle)

        // Error handling records lastError and parks phase at .idle.
        session.beginListening()
        session.fail("Ember engine unreachable")
        XCTAssertEqual(session.lastError, "Ember engine unreachable")
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(session.isActive)

        // Stopping clears active state and lastError while preserving transcript turns.
        session.stop()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertNil(session.lastError)
        XCTAssertEqual(session.turns.count, 3)
    }
}
