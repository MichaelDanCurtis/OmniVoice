import AppKit
import CoreAudio
import CoreGraphics
import Foundation
import OmniVoiceCore

/// Lightweight background monitor that detects active and about-to-join Teams,
/// FaceTime, Phone, Zoom, Google Meet, Slack Huddle, Webex, Discord, WhatsApp,
/// Signal, Telegram, RingCentral, Dialpad, Chime, upcoming Calendar meetings, and
/// any generic two-way audio conversation using CoreAudio input+output activity and
/// on-screen window metadata.
@MainActor
final class MeetingDetectionService {
    var onMeetingDetected: ((DetectedMeetingEvent) -> Void)?
    var onMeetingEnded: ((DetectedMeetingEvent) -> Void)?
    var isEnabled: () -> Bool = { true }
    var isRecordingConversation: () -> Bool = { false }
    var isDictating: () -> Bool = { false }
    var upcomingMeetingSoon: () -> MeetingCalendarContext? = { nil }

    private var timer: Timer?
    private var activeCall: DetectedMeetingEvent?
    private var dismissedCallKey: String?
    private var dismissedGenericTwoWayUntil: Date?
    private var consecutiveIdleChecks = 0
    private var consecutiveGenericTwoWayChecks = 0
    private var promptedCalendarKeys: Set<String> = []
    private var cachedUpcomingMeeting: MeetingCalendarContext?
    private var lastCalendarCheckAt: Date = .distantPast

    private struct ExternalAudioProcessSnapshot {
        let inputBundleIDs: Set<String>
        let outputBundleIDs: Set<String>
    }

    func start() {
        guard timer == nil else { return }
        let poll = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollOnce()
            }
        }
        poll.tolerance = 0.5
        timer = poll
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        activeCall = nil
        dismissedCallKey = nil
        dismissedGenericTwoWayUntil = nil
        consecutiveIdleChecks = 0
        consecutiveGenericTwoWayChecks = 0
        promptedCalendarKeys.removeAll()
        cachedUpcomingMeeting = nil
        lastCalendarCheckAt = .distantPast
    }

    func dismissCurrentPrompt() {
        if let activeCall {
            dismissedCallKey = callKey(for: activeCall)
            if activeCall.app == .twoWayCall {
                dismissedGenericTwoWayUntil = Date().addingTimeInterval(600)
            }
        }
    }

    private static let passiveWindowCallBundleIDs: Set<String> = [
        "com.apple.facetime",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "us.zoom.xos",
        "cisco-systems.spark",
        "com.webex.meetingmanager",
        "com.tinyspeck.slackmacgap",
        "net.whatsapp.whatsapp",
        "desktop.whatsapp",
        "org.whispersystems.signal-desktop",
        "com.ringcentral.glip",
        "com.ringcentral.ringcentral",
        "com.dialpad.dialpad",
        "com.amazon.amazonchime",
    ]

    private static let browserBundleIDs: Set<String> = [
        "com.apple.safari",
        "com.google.chrome",
        "com.google.chrome.canary",
        "com.brave.browser",
        "com.microsoft.edgemac",
        "company.thebrowser.browser",
        "org.mozilla.firefox",
        "com.vivaldi.vivaldi",
        "com.operasoftware.opera",
    ]

    private func pollOnce() {
        guard isEnabled() else {
            if let ended = activeCall {
                activeCall = nil
                dismissedCallKey = nil
                consecutiveIdleChecks = 0
                consecutiveGenericTwoWayChecks = 0
                onMeetingEnded?(ended)
            }
            return
        }

        let runningApps = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(runningApps.compactMap(\.bundleIdentifier))
        let frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let frontLower = frontmostBundleID?.lowercased() ?? ""

        // Single-pass per-process CoreAudio inspection (macOS 14.2+) so OmniCadence's own mic usage
        // and non-call AI/audio tools (e.g. ChatGPT/Codex audio helpers, DAWs, recorders) NEVER
        // trigger Two-Way Call Detection — and unrelated mic + speaker apps can't combine into a false call.
        let audioSnapshot = Self.captureExternalAudioProcessSnapshot()
        let effectiveMicActive: Bool
        let systemAudioActive: Bool
        if let audioSnapshot {
            effectiveMicActive = isRecordingConversation() ? false : !audioSnapshot.inputBundleIDs.isEmpty
            systemAudioActive = !audioSnapshot.outputBundleIDs.isEmpty
        } else {
            let micActive = Self.isDefaultAudioDeviceRunning(selector: kAudioHardwarePropertyDefaultInputDevice)
            effectiveMicActive = (isRecordingConversation() || isDictating()) ? false : micActive
            systemAudioActive = Self.isDefaultAudioDeviceRunning(selector: kAudioHardwarePropertyDefaultOutputDevice)
        }

        // Check if an upcoming Calendar meeting starts within the next 2 minutes
        // (cached 30 s so EventKit isn't queried synchronously every 3 s on @MainActor).
        let now = Date()
        if now.timeIntervalSince(lastCalendarCheckAt) >= 30.0 {
            lastCalendarCheckAt = now
            cachedUpcomingMeeting = upcomingMeetingSoon()
            if promptedCalendarKeys.count > 64 {
                promptedCalendarKeys.removeAll()
            }
        }
        if activeCall == nil, !isRecordingConversation(), let upcoming = cachedUpcomingMeeting {
            let stamp = Int((upcoming.startDate ?? Date()).timeIntervalSince1970 / 60)
            let calKey = "cal|\(upcoming.title.lowercased())|\(stamp)"
            if promptedCalendarKeys.insert(calKey).inserted {
                let isTeams = upcoming.title.lowercased().contains("teams")
                    || (upcoming.notes?.lowercased().contains("teams.microsoft.com") ?? false)
                    || (upcoming.notes?.lowercased().contains("teams.live.com") ?? false)
                let event = DetectedMeetingEvent(
                    app: isTeams ? .teams : .upcomingMeeting,
                    bundleIdentifier: isTeams ? "com.microsoft.teams2" : "com.apple.iCal",
                    windowTitle: upcoming.title,
                    isPreJoin: true
                )
                activeCall = event
                if dismissedCallKey != callKey(for: event) {
                    onMeetingDetected?(event)
                }
                return
            }
        }

        // Inspect windows when in a call, mic is active, a comms app is running, or a browser/PWA is frontmost
        // (so we catch Teams Web / Meet / Zoom pre-join lobbies immediately while staying idle otherwise).
        let hasPassiveCallApp = runningBundleIDs.contains { Self.passiveWindowCallBundleIDs.contains($0.lowercased()) }
        let frontIsBrowserOrPWA = Self.browserBundleIDs.contains(frontLower)
            || frontLower.hasPrefix("com.google.chrome.app.")
            || frontLower.hasPrefix("com.microsoft.edgemac.app.")
            || frontLower.hasPrefix("com.brave.browser.app.")

        guard activeCall != nil || effectiveMicActive || hasPassiveCallApp || frontIsBrowserOrPWA else {
            consecutiveGenericTwoWayChecks = 0
            return
        }

        let pidToApp: [pid_t: NSRunningApplication] = Dictionary(
            runningApps.compactMap { app in
                let pid = app.processIdentifier
                return pid > 0 ? (pid, app) : nil
            },
            uniquingKeysWith: { first, _ in first }
        )
        let windows = Self.captureOnScreenWindows(pidToApp: pidToApp)

        if let detected = MeetingAppMatcher.detect(
            runningBundleIDs: runningBundleIDs,
            windows: windows,
            microphoneActive: effectiveMicActive,
            systemAudioActive: systemAudioActive,
            frontmostBundleID: frontmostBundleID,
            activeInputBundleIDs: audioSnapshot?.inputBundleIDs,
            activeOutputBundleIDs: audioSnapshot?.outputBundleIDs
        ) {
            // Require 2 consecutive polls (~6s) for generic unknown two-way calls so brief
            // mic taps never spam; known calling apps and pre-join lobbies prompt immediately.
            if detected.app == .twoWayCall && activeCall == nil {
                if let cooldownUntil = dismissedGenericTwoWayUntil, Date() < cooldownUntil {
                    consecutiveGenericTwoWayChecks = 0
                    return
                }
                consecutiveGenericTwoWayChecks += 1
                guard consecutiveGenericTwoWayChecks >= 2 else { return }
            } else {
                consecutiveGenericTwoWayChecks = 0
            }

            consecutiveIdleChecks = 0
            let key = callKey(for: detected)
            if activeCall == nil {
                activeCall = detected
                if !isRecordingConversation(), dismissedCallKey != key {
                    onMeetingDetected?(detected)
                }
            }
        } else if let previous = activeCall {
            consecutiveGenericTwoWayChecks = 0
            // Don't prematurely end an upcoming calendar pre-join prompt before 15 polls (~45s)
            let idleThreshold = previous.app == .upcomingMeeting ? 15 : 3
            consecutiveIdleChecks += 1
            if consecutiveIdleChecks >= idleThreshold {
                activeCall = nil
                dismissedCallKey = nil
                consecutiveIdleChecks = 0
                if previous.app != .upcomingMeeting {
                    onMeetingEnded?(previous)
                }
            }
        } else {
            consecutiveGenericTwoWayChecks = 0
        }
    }

    private func callKey(for event: DetectedMeetingEvent) -> String {
        "\(event.app.rawValue)|\(event.bundleIdentifier.lowercased())|\(event.windowTitle?.lowercased() ?? "")"
    }

    private static func captureOnScreenWindows(pidToApp: [pid_t: NSRunningApplication]) -> [RunningWindowSnapshot] {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var snapshots: [RunningWindowSnapshot] = []
        snapshots.reserveCapacity(infoList.count)
        for info in infoList {
            guard let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNumber.int32Value)
            guard let app = pidToApp[pid], let bundleID = app.bundleIdentifier else { continue }
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? app.localizedName ?? ""
            snapshots.append(
                RunningWindowSnapshot(
                    bundleIdentifier: bundleID,
                    localizedName: ownerName,
                    windowTitle: title
                )
            )
        }
        return snapshots
    }

    /// Single-pass CoreAudio per-process audio snapshot (`kAudioHardwarePropertyProcessObjectList`,
    /// macOS 14.2+) collecting non-ignored external bundle IDs running input and/or output audio.
    /// Returns `nil` if the property is unavailable so callers can fall back cleanly.
    private static func captureExternalAudioProcessSnapshot() -> ExternalAudioProcessSnapshot? {
        guard #available(macOS 14.2, *) else { return nil }

        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &dataSize
        ) == noErr else {
            return nil
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else {
            return ExternalAudioProcessSnapshot(inputBundleIDs: [], outputBundleIDs: [])
        }

        var processIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &dataSize,
            &processIDs
        ) == noErr else {
            return nil
        }

        let selfPID = getpid()
        var inputBundleIDs = Set<String>()
        var outputBundleIDs = Set<String>()

        var inputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var outputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var bundleAddress = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        for processObjectID in processIDs {
            var runningInput: UInt32 = 0
            var inputSize = UInt32(MemoryLayout<UInt32>.size)
            let hasInput = AudioObjectGetPropertyData(
                processObjectID,
                &inputAddress,
                0,
                nil,
                &inputSize,
                &runningInput
            ) == noErr && runningInput != 0

            var runningOutput: UInt32 = 0
            var outputSize = UInt32(MemoryLayout<UInt32>.size)
            let hasOutput = AudioObjectGetPropertyData(
                processObjectID,
                &outputAddress,
                0,
                nil,
                &outputSize,
                &runningOutput
            ) == noErr && runningOutput != 0

            guard hasInput || hasOutput else { continue }

            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(
                processObjectID,
                &pidAddress,
                0,
                nil,
                &pidSize,
                &pid
            ) == noErr, pid == selfPID {
                continue
            }

            var bundleRef: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bundleID: String
            if AudioObjectGetPropertyData(
                processObjectID,
                &bundleAddress,
                0,
                nil,
                &bundleSize,
                &bundleRef
            ) == noErr,
               let resolved = (bundleRef?.takeRetainedValue() as String?)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !resolved.isEmpty
            {
                bundleID = resolved.lowercased()
            } else {
                bundleID = "pid.\(pid)"
            }

            if MeetingAppMatcher.isNonCallAudioBundle(bundleID) {
                continue
            }

            if hasInput {
                inputBundleIDs.insert(bundleID)
            }
            if hasOutput {
                outputBundleIDs.insert(bundleID)
            }
        }

        return ExternalAudioProcessSnapshot(
            inputBundleIDs: inputBundleIDs,
            outputBundleIDs: outputBundleIDs
        )
    }

    private static func isDefaultAudioDeviceRunning(selector: AudioObjectPropertySelector) -> Bool {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return false
        }

        var isRunning: UInt32 = 0
        var runningSize = UInt32(MemoryLayout<UInt32>.size)
        var runningAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let runningStatus = AudioObjectGetPropertyData(
            deviceID,
            &runningAddress,
            0,
            nil,
            &runningSize,
            &isRunning
        )
        return runningStatus == noErr && isRunning != 0
    }
}
