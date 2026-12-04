import Foundation
import XCTest
@testable import OmniVoiceCore

final class StreamPunctuatorTests: XCTestCase {
    func testIntroductoryCommasAndQuestionDetection() {
        let intro = StreamPunctuator.punctuate("however we should ship this before noon", isFinal: true)
        XCTAssertEqual(intro, "However, we should ship this before noon.")

        let multiIntro = StreamPunctuator.punctuate("for example we can run this locally", isFinal: true)
        XCTAssertEqual(multiIntro, "For example, we can run this locally.")

        let question = StreamPunctuator.punctuate("is there a way we can run this locally", isFinal: true)
        XCTAssertEqual(question, "Is there a way we can run this locally?")

        let wellQuestion = StreamPunctuator.punctuate("well can we make this configurable", isFinal: true)
        XCTAssertEqual(wellQuestion, "Well, can we make this configurable?")
    }

    func testCoordinatingClauseCommasWithoutOverPunctuatingShortPhrases() {
        let clause = StreamPunctuator.punctuate("we built the fast local pass but we can also add a CoreML model", isFinal: true)
        XCTAssertEqual(clause, "We built the fast local pass, but we can also add a CoreML model.")

        let shortPhrase = StreamPunctuator.punctuate("cats and dogs", isFinal: true)
        XCTAssertEqual(shortPhrase, "Cats and dogs.")
    }

    func testLivePartialAddsCommasWithoutPrematureTerminalPeriod() {
        let partial = StreamPunctuator.punctuate("however i think we should keep going", isFinal: false)
        XCTAssertEqual(partial, "However, I think we should keep going")
        XCTAssertFalse(partial.hasSuffix("."))
    }

    func testLocalStreamPolishConfigurationRoundTripsInPreferences() throws {
        var prefs = OmniVoicePreferences.defaults
        XCTAssertEqual(prefs.localStreamPolish, .defaults)
        XCTAssertEqual(prefs.localStreamPolish.punctuationEngine, .coreMLAuto)
        XCTAssertEqual(prefs.localStreamPolish.grammarEngine, .harperAndMacOS)
        XCTAssertTrue(prefs.localStreamPolish.liveStreamPunctuationEnabled)
        XCTAssertTrue(prefs.localStreamPolish.activeWindowVocabularyEnabled)

        prefs.localStreamPolish = LocalStreamPolishConfiguration(
            punctuationEngine: .fastRules,
            grammarEngine: .harperRust,
            liveStreamPunctuationEnabled: false,
            activeWindowVocabularyEnabled: false
        )
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(OmniVoicePreferences.self, from: data)
        XCTAssertEqual(decoded.localStreamPolish, prefs.localStreamPolish)
        XCTAssertFalse(decoded.localStreamPolish.activeWindowVocabularyEnabled)

        let snakeDecoded = try EngineCoding.decoder.decode(OmniVoicePreferences.self, from: data)
        XCTAssertEqual(snakeDecoded.localStreamPolish, prefs.localStreamPolish)
        XCTAssertFalse(snakeDecoded.localStreamPolish.activeWindowVocabularyEnabled)
    }

    func testSpokenNumberedListThreeItemExampleWithLeadIn() {
        let input = "Tell me what you got. First I want to know how long it is. Second, I want to know how big it is. Third, I want to know how wide it is?"
        let expected = """
        Tell me what you got.
        1. I want to know how long it is.
        2. I want to know how big it is.
        3. I want to know how wide it is?
        """
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(input), expected)
        XCTAssertEqual(StreamPunctuator.punctuate(input, isFinal: true), expected)
    }

    func testSpokenNumberedListExplicitPrefixesAndAndFinalConnector() {
        let numberList = "Number one, check the logs. Number two, restart the service. And number three, verify the metrics."
        XCTAssertEqual(
            StreamPunctuator.formatNumberedLists(numberList),
            """
            1. Check the logs.
            2. Restart the service.
            3. Verify the metrics.
            """
        )

        let stepList = "Here is the rollout plan. Step one, run tests. Step two, sign the app. And step three, deploy!"
        XCTAssertEqual(
            StreamPunctuator.formatNumberedLists(stepList),
            """
            Here is the rollout plan.
            1. Run tests.
            2. Sign the app.
            3. Deploy!
            """
        )

        let andThird = "First, open settings. Second, enable fast rules. And third, dictate a list?"
        XCTAssertEqual(
            StreamPunctuator.formatNumberedLists(andThird),
            """
            1. Open settings.
            2. Enable fast rules.
            3. Dictate a list?
            """
        )

        let lyOrdinals = "Firstly, check CPU usage. Secondly, inspect memory. Thirdly, check disk I/O."
        XCTAssertEqual(
            StreamPunctuator.formatNumberedLists(lyOrdinals),
            """
            1. Check CPU usage.
            2. Inspect memory.
            3. Check disk I/O.
            """
        )
    }

    func testSpokenNumberedListGuardrailsLeaveSingleOutOfOrderAndIdiomsUntouched() {
        let singleMarker = "First, let's check the logs."
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(singleMarker), singleMarker)
        XCTAssertEqual(StreamPunctuator.punctuate(singleMarker, isFinal: true), singleMarker)

        let outOfOrder = "Second, review the diff. First, pull main."
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(outOfOrder), outOfOrder)

        let timeIdiom = "First time we shipped it worked. Second time we shipped it was even faster."
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(timeIdiom), timeIdiom)
        XCTAssertEqual(StreamPunctuator.punctuate(timeIdiom, isFinal: true), timeIdiom)

        let articleIdiom = "The first step is easy and the second step takes a second."
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(articleIdiom), articleIdiom)

        let livePartial = "First I want to know how long it is. Second, I want to know how big it is"
        XCTAssertFalse(StreamPunctuator.punctuate(livePartial, isFinal: false).contains("\n1. "))
    }

    func testBareCardinalNumberedListsFormatCleanly() {
        let userDictation = "One, Comet Trail seems to be fine. Two magic poof happens wherever the overlay box is. It doesn't poof into existence wherever the words are going to be placed. Three glyph stream doesn't show any glyphs. Four beam snap is fine."
        let expected = """
        1. Comet Trail seems to be fine.
        2. Magic poof happens wherever the overlay box is. It doesn't poof into existence wherever the words are going to be placed.
        3. Glyph stream doesn't show any glyphs.
        4. Beam snap is fine.
        """
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(userDictation), expected)
        XCTAssertEqual(StreamPunctuator.punctuate(userDictation, isFinal: true), expected)

        let withLeadIn = "Here is my feedback. One, check the contrast. Two, fix the alignment. And three, ship it."
        XCTAssertEqual(
            StreamPunctuator.formatNumberedLists(withLeadIn),
            """
            Here is my feedback.
            1. Check the contrast.
            2. Fix the alignment.
            3. Ship it.
            """
        )
    }

    func testSpokenBulletPointsWithDirectiveAndExplicitBulletMarkers() {
        let directiveWithBulletPointNumbers = "Make bullet points, bullet point number one check the logs. Number two restart the service. Number three verify metrics."
        XCTAssertEqual(
            StreamPunctuator.formatNumberedLists(directiveWithBulletPointNumbers),
            """
            - Check the logs.
            - Restart the service.
            - Verify metrics.
            """
        )

        let directiveWithBareCardinals = "Here is the checklist. Make bullet points. One, build the binary. Two, sign the bundle. Three, launch the app."
        XCTAssertEqual(
            StreamPunctuator.formatNumberedLists(directiveWithBareCardinals),
            """
            Here is the checklist.
            - Build the binary.
            - Sign the bundle.
            - Launch the app.
            """
        )

        let repeatedBullets = "Shopping list. Bullet point milk. Bullet point eggs. Bullet point sourdough bread."
        XCTAssertEqual(
            StreamPunctuator.formatNumberedLists(repeatedBullets),
            """
            Shopping list.
            - Milk.
            - Eggs.
            - Sourdough bread.
            """
        )
    }

    func testCardinalAndBulletGuardrailsProtectNormalProse() {
        let inlineCount = "You will notice when I give numbers one, two, three, four, it does not format prose."
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(inlineCount), inlineCount)

        let unitProse = "One day we started the refactor. Two weeks later it shipped."
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(unitProse), unitProse)

        let metaDiscussion = "What would be interesting is say make bullet points, and then say bullet point number one number two number three and instead of being numbers it would be bullets."
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(metaDiscussion), metaDiscussion)

        let singleBulletMention = "Let's add a bullet point about pricing before sending."
        XCTAssertEqual(StreamPunctuator.formatNumberedLists(singleBulletMention), singleBulletMention)
    }

    func testFineGrainedLocalPolishRulesRoundTripAndCountCustomizations() throws {
        var config = LocalStreamPolishConfiguration.defaults
        XCTAssertEqual(config.customizedRuleCount, 0)

        config.harperRuleOverrides["AvoidCurses"] = true
        config.harperRuleOverrides["RepeatedWords"] = false
        config.macOSAutocorrectEnabled = false
        config.stripHesitationFillersEnabled = false
        config.smartListsAndBulletsEnabled = false

        XCTAssertEqual(config.customizedRuleCount, 5)

        var prefs = OmniVoicePreferences.defaults
        prefs.localStreamPolish = config

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(OmniVoicePreferences.self, from: data)
        XCTAssertEqual(decoded.localStreamPolish, config)
        XCTAssertEqual(decoded.localStreamPolish.harperRuleOverrides["AvoidCurses"], true)
        XCTAssertEqual(decoded.localStreamPolish.harperRuleOverrides["RepeatedWords"], false)
        XCTAssertFalse(decoded.localStreamPolish.macOSAutocorrectEnabled)
        XCTAssertFalse(decoded.localStreamPolish.stripHesitationFillersEnabled)
        XCTAssertFalse(decoded.localStreamPolish.smartListsAndBulletsEnabled)

        let snakeDecoded = try EngineCoding.decoder.decode(OmniVoicePreferences.self, from: data)
        XCTAssertEqual(snakeDecoded.localStreamPolish, config)

        let ruleInfo = GrammarRuleInfo(
            id: "AvoidCurses",
            description: "Flags profane language.",
            defaultEnabled: false
        )
        XCTAssertEqual(ruleInfo.displayName, "Avoid Curses")
    }

    func testPunctuateRespectsIndividualFormattingRuleToggles() {
        let introWithoutCommas = StreamPunctuator.punctuate(
            "however we should ship this before noon",
            isFinal: true,
            applyCommas: false
        )
        XCTAssertEqual(introWithoutCommas, "However we should ship this before noon.")

        let withoutTerminal = StreamPunctuator.punctuate(
            "however we should ship this before noon",
            isFinal: true,
            applyTerminalPunctuation: false
        )
        XCTAssertEqual(withoutTerminal, "However, we should ship this before noon")

        let listInput = "First, check the logs. Second, restart the service. Third, verify metrics."
        let withoutLists = StreamPunctuator.punctuate(
            listInput,
            isFinal: true,
            applyLists: false
        )
        XCTAssertEqual(withoutLists, listInput)
    }

    func testNextGenVoiceHotkeysMouseAndPerTaskAIRoutingRoundTrip() throws {
        var config = NextGenVoiceConfiguration.defaults
        config.retroCaptureHotkey = HotkeyBinding(keyCode: 15, modifiers: 2_304)
        config.targetLockHotkey = HotkeyBinding(keyCode: 37, modifiers: 2_304)
        config.walkieTalkieHotkey = HotkeyBinding(keyCode: 14, modifiers: 6_144)
        config.commandModeHotkey = HotkeyBinding(keyCode: 8, modifiers: 6_144)
        config.retroCaptureMouseEnabled = true
        config.retroCaptureMouseButton = MouseButtonBinding(buttonNumber: 4)
        config.walkieTalkieMouseEnabled = true
        config.walkieTalkieMouseButton = MouseButtonBinding(buttonNumber: 6)
        config.perTaskAIRoutingEnabled = true
        config.cleanupAIRouteOverride = .localMLX
        config.askAIRouteOverride = .agent(agentID: "claude")
        config.commandModeAIRouteOverride = .agent(agentID: "codex")
        config.translationAIRouteOverride = .localMLX
        if !config.voiceActionMacros.isEmpty {
            config.voiceActionMacros[0].hotkey = HotkeyBinding(keyCode: 18, modifiers: 6_144)
        }

        var prefs = OmniVoicePreferences.defaults
        prefs.nextGenVoice = config

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(OmniVoicePreferences.self, from: data)
        XCTAssertEqual(decoded.nextGenVoice, config)
        XCTAssertEqual(decoded.nextGenVoice.voiceActionMacros.first?.hotkey, HotkeyBinding(keyCode: 18, modifiers: 6_144))

        let snakeDecoded = try EngineCoding.decoder.decode(OmniVoicePreferences.self, from: data)
        XCTAssertEqual(snakeDecoded.nextGenVoice, config)
        XCTAssertTrue(snakeDecoded.nextGenVoice.perTaskAIRoutingEnabled)
        XCTAssertEqual(snakeDecoded.nextGenVoice.askAIRouteOverride, .agent(agentID: "claude"))
        XCTAssertEqual(snakeDecoded.nextGenVoice.commandModeAIRouteOverride, .agent(agentID: "codex"))
    }

    func testTranslationProviderUserSelectableCasesHidePlannedNLLB() {
        XCTAssertTrue(TranslationProviderKind.userSelectableCases.contains(.translateGemmaMLX))
        XCTAssertFalse(TranslationProviderKind.userSelectableCases.contains(.nllbDistilled600M))
        XCTAssertEqual(TranslationProviderKind.nllbDistilled600M.normalizedForUserSelection, .translateGemmaMLX)
    }

    func testSpokenDotJoinsAppsDomainsFilesVersionsAndCodeWithoutBreakingProse() {
        XCTAssertEqual(
            StreamPunctuator.applySpokenDots("Talk to Ember dot app and OmniCadence dot app."),
            "Talk to Ember.app and OmniCadence.app."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenDots("Check fuego dot example dot org right now"),
            "Check fuego.example.org right now"
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenDots("Open SettingsView dot swift and Cargo dot toml"),
            "Open SettingsView.swift and Cargo.toml"
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenDots("Listening on 127 dot 0 dot 0 dot 1 version v2 dot 5"),
            "Listening on 127.0.0.1 version v2.5"
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenDots("Call console dot log and edit dot env and dot gitignore"),
            "Call console.log and edit .env and .gitignore"
        )
        // Normal English prose must remain untouched
        XCTAssertEqual(
            StreamPunctuator.applySpokenDots("She wore a polka dot dress with a red dot on the sleeve."),
            "She wore a polka dot dress with a red dot on the sleeve."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenDots("Put a dot between those words."),
            "Put a dot between those words."
        )
    }

    func testSpokenQuotesHandlesPairedAndStandaloneQuotesWhileGuardingProse() {
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("He said open quote hello world close quote."),
            "He said \"hello world\"."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("He said, open quote, hello world, close quote."),
            "He said, \"hello world\"."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("She replied quote let's go now unquote."),
            "She replied \"let's go now\"."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("I told him quote, fix the bug, end quote."),
            "I told him \"fix the bug\"."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("Type open single quote foo close single quote here."),
            "Type 'foo' here."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("It was quote unquote finished."),
            "It was \"finished\"."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("He shouted open quote watch out"),
            "He shouted \"watch out"
        )
        // Normal English prose about quotes/quotation marks must remain untouched
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("It also doesn't seem to know how to do quotation marks."),
            "It also doesn't seem to know how to do quotation marks."
        )
        XCTAssertEqual(
            StreamPunctuator.applySpokenQuotes("Can you give me a quote for the roof?"),
            "Can you give me a quote for the roof?"
        )
    }
}
