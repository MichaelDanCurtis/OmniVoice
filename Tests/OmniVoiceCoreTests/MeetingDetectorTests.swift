import XCTest
@testable import OmniVoiceCore

final class MeetingDetectorTests: XCTestCase {
    func testDetectsMicrosoftTeamsMeetingWithActiveMic() {
        let event = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.microsoft.teams2"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.microsoft.teams2",
                    localizedName: "Microsoft Teams",
                    windowTitle: "Weekly Standup | Meeting | Microsoft Teams"
                ),
            ],
            microphoneActive: true
        )
        XCTAssertEqual(event?.app, .teams)
    }

    func testDetectsFaceTimeAndPhoneCalls() {
        let facetime = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.apple.FaceTime"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.apple.FaceTime",
                    localizedName: "FaceTime",
                    windowTitle: "Alex Rivera"
                ),
            ],
            microphoneActive: true
        )
        XCTAssertEqual(facetime?.app, .facetime)

        let phone = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.apple.FaceTime"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.apple.FaceTime",
                    localizedName: "FaceTime",
                    windowTitle: "Phone Call with Sam"
                ),
            ],
            microphoneActive: true
        )
        XCTAssertEqual(phone?.app, .phoneCall)
    }

    func testDetectsGoogleMeetInBrowserOnlyWhenMicIsActive() {
        let window = RunningWindowSnapshot(
            bundleIdentifier: "com.google.Chrome",
            localizedName: "Google Chrome",
            windowTitle: "Meet - abc-defg-hij"
        )
        XCTAssertNil(
            MeetingAppMatcher.detect(
                runningBundleIDs: ["com.google.Chrome"],
                windows: [window],
                microphoneActive: false
            )
        )
        let detected = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.google.Chrome"],
            windows: [window],
            microphoneActive: true
        )
        XCTAssertEqual(detected?.app, .googleMeet)
    }

    func testDetectsTeamsPreJoinLobbyBeforeMicActivatesAndIgnoresPoppedOutChats() {
        let lobby = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.microsoft.teams2"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.microsoft.teams2",
                    localizedName: "Microsoft Teams",
                    windowTitle: "Chat | Microsoft Teams"
                ),
                RunningWindowSnapshot(
                    bundleIdentifier: "com.microsoft.teams2",
                    localizedName: "Microsoft Teams",
                    windowTitle: "Choose your audio and video settings | Microsoft Teams"
                ),
            ],
            microphoneActive: false
        )
        XCTAssertEqual(lobby?.app, .teams)
        XCTAssertEqual(lobby?.isPreJoin, true)

        // Popped-out Teams Chat or non-call window with mic OFF must NOT falsely trigger a meeting.
        let poppedChat = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.microsoft.teams2"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.microsoft.teams2",
                    localizedName: "Microsoft Teams",
                    windowTitle: "Calendar | Microsoft Teams"
                ),
                RunningWindowSnapshot(
                    bundleIdentifier: "com.microsoft.teams2",
                    localizedName: "Microsoft Teams",
                    windowTitle: "Weekly Standup Notes"
                ),
            ],
            microphoneActive: false
        )
        XCTAssertNil(poppedChat)
    }

    func testDetectsTeamsWebPreJoinAndActiveTabInBrowser() {
        let preJoin = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.microsoft.edgemac"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.microsoft.edgemac",
                    localizedName: "Microsoft Edge",
                    windowTitle: "Join conversation | Microsoft Teams"
                ),
            ],
            microphoneActive: false
        )
        XCTAssertEqual(preJoin?.app, .teams)
        XCTAssertEqual(preJoin?.isPreJoin, true)

        let active = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.google.Chrome"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.google.Chrome",
                    localizedName: "Google Chrome",
                    windowTitle: "Weekly Design Sync | Microsoft Teams"
                ),
            ],
            microphoneActive: true
        )
        XCTAssertEqual(active?.app, .teams)
    }

    func testGenericTwoWayCallRequiresPerProcessDuplexAndExplicitCallTitle() {
        // Without per-process attribution, generic fallback must NOT fire (eliminates false positives).
        let noAttribution = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.example.CustomDialer"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.example.CustomDialer",
                    localizedName: "Custom Dialer",
                    windowTitle: "Call with Jamie"
                ),
            ],
            microphoneActive: true,
            systemAudioActive: true,
            frontmostBundleID: "com.example.CustomDialer"
        )
        XCTAssertNil(noAttribution)

        // Ableton Live / DAWs doing duplex audio must NEVER trigger a meeting.
        let ableton = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.ableton.live"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.ableton.live",
                    localizedName: "Live",
                    windowTitle: "Untitled"
                ),
            ],
            microphoneActive: true,
            systemAudioActive: true,
            frontmostBundleID: "com.ableton.live",
            activeInputBundleIDs: ["com.ableton.live"],
            activeOutputBundleIDs: ["com.ableton.live"]
        )
        XCTAssertNil(ableton)

        // Chrome duplex audio across unrelated tabs (YouTube + voice widget) must NEVER trigger a meeting.
        let chromeTabs = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.google.Chrome"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.google.Chrome",
                    localizedName: "Google Chrome",
                    windowTitle: "YouTube — Music Mix"
                ),
            ],
            microphoneActive: true,
            systemAudioActive: true,
            frontmostBundleID: "com.google.Chrome",
            activeInputBundleIDs: ["com.google.Chrome.helper"],
            activeOutputBundleIDs: ["com.google.Chrome.helper"]
        )
        XCTAssertNil(chromeTabs)

        // WebKit GPU helpers (Ember / NeroNook / OmniFlow) and empty-PID daemons must NEVER trigger.
        let webkitAndPid = MeetingAppMatcher.detect(
            runningBundleIDs: ["local.neronook", "org.omniflow.edge-mac"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "local.neronook",
                    localizedName: "NeroNook",
                    windowTitle: "NeroNook"
                ),
            ],
            microphoneActive: true,
            systemAudioActive: true,
            frontmostBundleID: "local.neronook",
            activeInputBundleIDs: ["com.apple.WebKit.GPU", "pid.29511"],
            activeOutputBundleIDs: ["com.apple.WebKit.GPU", "pid.29511"]
        )
        XCTAssertNil(webkitAndPid)

        // Idle FaceTime window with mic OFF must NOT trigger.
        let idleFaceTime = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.apple.FaceTime"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.apple.FaceTime",
                    localizedName: "FaceTime",
                    windowTitle: "Alex Rivera"
                ),
            ],
            microphoneActive: false
        )
        XCTAssertNil(idleFaceTime)

        // Continuity Phone call via TelephonyUtilities active mic DOES trigger.
        let continuityCall = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.apple.TelephonyUtilities"],
            windows: [],
            microphoneActive: true,
            systemAudioActive: true,
            activeInputBundleIDs: ["com.apple.TelephonyUtilities"],
            activeOutputBundleIDs: ["com.apple.TelephonyUtilities"]
        )
        XCTAssertEqual(continuityCall?.app, .phoneCall)
    }

    func testDoesNotTriggerTwoWayCallForDisjointProcessesOrNonCallAIHelpers() {
        // Exact real-world false positive: ChatGPT/Codex audio spectrum helper reading mic
        // while Safari WebKit plays video/audio in the background.
        let disjoint = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.apple.Safari", "com.openai.chat", "com.microsoft.VSCode"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.microsoft.VSCode",
                    localizedName: "Code",
                    windowTitle: "OmniVoice"
                ),
                RunningWindowSnapshot(
                    bundleIdentifier: "com.apple.Safari",
                    localizedName: "Safari",
                    windowTitle: "YouTube"
                ),
            ],
            microphoneActive: true,
            systemAudioActive: true,
            frontmostBundleID: "com.microsoft.VSCode",
            activeInputBundleIDs: ["com.openai.codex.system-audio-spectrum"],
            activeOutputBundleIDs: ["com.apple.WebKit.GPU"]
        )
        XCTAssertNil(disjoint)

        // Idling Zoom/Teams in the background must NOT fire when a different app uses the mic.
        let backgroundZoom = MeetingAppMatcher.detect(
            runningBundleIDs: ["us.zoom.xos", "com.example.VoiceRecorder"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "us.zoom.xos",
                    localizedName: "zoom.us",
                    windowTitle: "Zoom Workplace"
                ),
            ],
            microphoneActive: true,
            systemAudioActive: true,
            frontmostBundleID: "com.example.VoiceRecorder",
            activeInputBundleIDs: ["com.example.VoiceRecorder"],
            activeOutputBundleIDs: ["com.apple.WebKit.GPU"]
        )
        XCTAssertNil(backgroundZoom)

        // True same-app duplex call (same app family doing both input and output) DOES fire.
        let realDuplex = MeetingAppMatcher.detect(
            runningBundleIDs: ["com.example.CustomDialer", "com.microsoft.VSCode"],
            windows: [
                RunningWindowSnapshot(
                    bundleIdentifier: "com.microsoft.VSCode",
                    localizedName: "Code",
                    windowTitle: "Editor"
                ),
                RunningWindowSnapshot(
                    bundleIdentifier: "com.example.CustomDialer",
                    localizedName: "Custom Dialer",
                    windowTitle: "Call with Jamie"
                ),
            ],
            microphoneActive: true,
            systemAudioActive: true,
            frontmostBundleID: "com.microsoft.VSCode",
            activeInputBundleIDs: ["com.example.CustomDialer.helper"],
            activeOutputBundleIDs: ["com.example.CustomDialer"]
        )
        XCTAssertEqual(realDuplex?.app, .twoWayCall)
        XCTAssertEqual(realDuplex?.bundleIdentifier, "com.example.CustomDialer")
        XCTAssertEqual(realDuplex?.windowTitle, "Call with Jamie")
    }

    func testQuestionDetectorIdentifiesSpokenQuestions() {
        XCTAssertTrue(MeetingQuestionDetector.looksLikeQuestion("What is our target launch date?"))
        XCTAssertTrue(MeetingQuestionDetector.looksLikeQuestion("Can you remind me how we handle token refresh"))
        XCTAssertFalse(MeetingQuestionDetector.looksLikeQuestion("Sounds good to me."))
        XCTAssertFalse(MeetingQuestionDetector.looksLikeQuestion("Okay"))
    }

    func testTalkTimeStatsComputeMeVersusThemBalance() {
        let segments = [
            ConversationSegment(
                id: "1",
                sessionID: "s1",
                speakerID: TwoTrackSpeaker.me.speakerID,
                speakerDisplayName: "Me",
                startMs: 0,
                endMs: 4_000,
                text: "Hello everyone",
                state: .settled
            ),
            ConversationSegment(
                id: "2",
                sessionID: "s1",
                speakerID: TwoTrackSpeaker.them.speakerID,
                speakerDisplayName: "Them",
                startMs: 4_000,
                endMs: 10_000,
                text: "Thanks for joining",
                state: .settled
            ),
        ]
        let stats = MeetingTalkTimeStats.compute(from: segments)
        XCTAssertEqual(stats.mePercent, 40)
        XCTAssertEqual(stats.themPercent, 60)
    }

    func testMeetingWrapUpSummaryParsesStructuredJSON() {
        let json = """
        ```json
        {
          "executive_summary": "Aligned on the Q4 ship date.",
          "decisions": ["Ship on Dec 3"],
          "action_items": ["Alex: finalize release notes"],
          "follow_up_draft": "Thanks all — we're set for Dec 3."
        }
        ```
        """
        let summary = MeetingWrapUpSummary.parse(from: json, fallbackTitle: "Q4 Launch")
        XCTAssertEqual(summary?.title, "Q4 Launch")
        XCTAssertEqual(summary?.executiveSummary, "Aligned on the Q4 ship date.")
        XCTAssertEqual(summary?.decisions, ["Ship on Dec 3"])
        XCTAssertEqual(summary?.actionItems, ["Alex: finalize release notes"])
        XCTAssertEqual(summary?.followUpDraft, "Thanks all — we're set for Dec 3.")
    }

    func testJargonDetectorExtractsUnfamiliarAcronymsAndSkipsStopwords() {
        let terms = MeetingJargonDetector.extractAcronyms(
            from: "We need SOC2 compliance and better NRR before the API launch with EBITDA targets.",
            excluding: ["EBITDA"]
        )
        XCTAssertEqual(terms, ["SOC2", "NRR"])
    }

    func testCommitmentDetectorTracksFirstPersonPromisesFromMeOnly() {
        XCTAssertEqual(
            MeetingCommitmentDetector.extractCommitment(
                from: "I'll send the updated architecture deck by Friday.",
                speakerID: TwoTrackSpeaker.me.speakerID,
                speakerDisplayName: "Me"
            ),
            "I'll send the updated architecture deck by Friday."
        )
        XCTAssertNil(
            MeetingCommitmentDetector.extractCommitment(
                from: "I'll send the updated architecture deck by Friday.",
                speakerID: TwoTrackSpeaker.them.speakerID,
                speakerDisplayName: "Them"
            )
        )
        XCTAssertNil(
            MeetingCommitmentDetector.extractCommitment(
                from: "Sounds like a solid plan.",
                speakerID: TwoTrackSpeaker.me.speakerID,
                speakerDisplayName: "Me"
            )
        )
    }
}
