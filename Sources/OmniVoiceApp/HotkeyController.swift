import Carbon
import AppKit
import Foundation
import OmniVoiceCore

@MainActor
final class HotkeyController {
    enum Event {
        case dictationPressed
        case dictationReleased
        case stylePressed
        case hotMenuPressed
        case hotMenuReleased
        case transcriptCachePressed
        case bubbleInsert
        case bubbleCopy
        case bubbleDismiss
        case teachCorrectionPressed
        case retroCapturePressed
        case targetLockPressed
        case walkieTalkiePressed
        case commandModePressed
        case scrawlPressed
        case voiceMacroPressed(String)

        var dedupeKey: String {
            switch self {
            case .dictationPressed: "dictationPressed"
            case .dictationReleased: "dictationReleased"
            case .stylePressed: "stylePressed"
            case .hotMenuPressed: "hotMenuPressed"
            case .hotMenuReleased: "hotMenuReleased"
            case .transcriptCachePressed: "transcriptCachePressed"
            case .bubbleInsert: "bubbleInsert"
            case .bubbleCopy: "bubbleCopy"
            case .bubbleDismiss: "bubbleDismiss"
            case .teachCorrectionPressed: "teachCorrectionPressed"
            case .retroCapturePressed: "retroCapturePressed"
            case .targetLockPressed: "targetLockPressed"
            case .walkieTalkiePressed: "walkieTalkiePressed"
            case .commandModePressed: "commandModePressed"
            case .scrawlPressed: "scrawlPressed"
            case .voiceMacroPressed(let id): "voiceMacroPressed:\(id)"
            }
        }
    }

    private enum DeliverySource {
        case carbon
        case nsEvent
    }

    enum HotkeyError: Error {
        case handlerInstallFailed(OSStatus)
        case registrationFailed(OSStatus)
    }

    var onEvent: ((Event) -> Void)?

    private var dictationHotkey: EventHotKeyRef?
    private var additionalDictationHotkeys: [EventHotKeyRef?] = []
    private var styleHotkey: EventHotKeyRef?
    private var hotMenuHotkey: EventHotKeyRef?
    private var transcriptCacheHotkey: EventHotKeyRef?
    private var bubbleInsertHotkey: EventHotKeyRef?
    private var bubbleCopyHotkey: EventHotKeyRef?
    private var bubbleDismissHotkey: EventHotKeyRef?
    private var teachCorrectionHotkey: EventHotKeyRef?   // fixed ⌃⌥T
    private var retroCaptureHotkey: EventHotKeyRef?
    private var targetLockHotkey: EventHotKeyRef?
    private var walkieTalkieHotkey: EventHotKeyRef?
    private var commandModeHotkey: EventHotKeyRef?
    private var scrawlHotkey: EventHotKeyRef?
    private var voiceMacroHotkeys: [UInt32: (macroID: String, ref: EventHotKeyRef)] = [:]
    private var eventHandler: EventHandlerRef?
    private struct ExtraModifierChord {
        let binding: HotkeyBinding
        let event: Event
        var isActive: Bool = false
    }

    private var dictationModifierChords: [HotkeyBinding] = []
    private var styleModifierChord: HotkeyBinding?
    private var hotMenuModifierChord: HotkeyBinding?
    private var transcriptCacheModifierChord: HotkeyBinding?
    private var extraModifierChords: [ExtraModifierChord] = []
    private struct ExtendedKeyEntry {
        let binding: HotkeyBinding
        let pressedEvent: Event
        let releasedEvent: Event?
    }

    private var localModifierMonitor: Any?
    private var globalModifierMonitor: Any?
    private var localExtendedKeyMonitor: Any?
    private var globalExtendedKeyMonitor: Any?
    private var extendedKeyBindings: [ExtendedKeyEntry] = []
    private var activeExtendedBindings: Set<HotkeyBinding> = []
    private var lastDeliveredEvent: [String: (source: DeliverySource, timestamp: TimeInterval)] = [:]
    private var activeDictationModifierChord: UInt32?
    private var isStyleModifierActive = false
    private var isHotMenuModifierActive = false
    private var isTranscriptCacheModifierActive = false
    private var isRegistered = false

    func register(
        dictation: HotkeyBinding,
        additionalDictation: [HotkeyBinding],
        style: HotkeyBinding,
        hotMenu: HotkeyBinding,
        transcriptCache: HotkeyBinding,
        retroCapture: HotkeyBinding = .defaultRetroCapture,
        targetLock: HotkeyBinding = .defaultTargetLock,
        walkieTalkie: HotkeyBinding? = nil,
        commandMode: HotkeyBinding? = nil,
        scrawl: HotkeyBinding? = nil,
        voiceMacros: [(id: String, binding: HotkeyBinding)] = []
    ) throws {
        guard !isRegistered else { return }

        let dictationBindings = [dictation] + additionalDictation
        dictationModifierChords = dictationBindings.filter(\.isModifierOnly)
        styleModifierChord = style.isModifierOnly ? style : nil
        hotMenuModifierChord = hotMenu.isModifierOnly ? hotMenu : nil
        transcriptCacheModifierChord = transcriptCache.isModifierOnly ? transcriptCache : nil

        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]

        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData in
                guard let userData, let eventRef else { return noErr }

                var hotkeyID = EventHotKeyID()
                GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotkeyID
                )

                let kind = GetEventKind(eventRef)
                Task { @MainActor in
                    let controller = Unmanaged<HotkeyController>.fromOpaque(userData).takeUnretainedValue()
                    controller.handle(hotkeyID: hotkeyID, kind: kind)
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        guard handlerStatus == noErr else {
            throw HotkeyError.handlerInstallFailed(handlerStatus)
        }

        for (index, binding) in dictationBindings.enumerated() where !binding.isModifierOnly {
            let ref = registerKeyBinding(
                binding,
                carbonID: UInt32(index == 0 ? 1 : 100 + index),
                pressedEvent: .dictationPressed,
                releasedEvent: .dictationReleased
            )
            if index == 0 {
                dictationHotkey = ref
            } else if let ref {
                additionalDictationHotkeys.append(ref)
            }
        }

        if !style.isModifierOnly {
            styleHotkey = registerKeyBinding(
                style,
                carbonID: 2,
                pressedEvent: .stylePressed,
                releasedEvent: nil
            )
        }

        if !hotMenu.isModifierOnly {
            hotMenuHotkey = registerKeyBinding(
                hotMenu,
                carbonID: 3,
                pressedEvent: .hotMenuPressed,
                releasedEvent: .hotMenuReleased
            )
        }

        if !transcriptCache.isModifierOnly {
            transcriptCacheHotkey = registerKeyBinding(
                transcriptCache,
                carbonID: 4,
                pressedEvent: .transcriptCachePressed,
                releasedEvent: nil
            )
        }

        // Fixed teach-correction hotkey: ⌃⌥T (keyCode 17, control+option = 6144). Best-effort
        // — if the combo is taken, teaching is still available; auto-detect is the primary path.
        let teachID = EventHotKeyID(signature: OSType(0x4F4D4E49), id: 8)
        RegisterEventHotKey(17, 6_144, teachID, GetApplicationEventTarget(), 0, &teachCorrectionHotkey)

        // Configurable 15-second Time Machine retro-capture hotkey (default ⌃⌥R).
        if retroCapture.isModifierOnly {
            extraModifierChords.append(ExtraModifierChord(binding: retroCapture, event: .retroCapturePressed))
        } else {
            retroCaptureHotkey = registerKeyBinding(
                retroCapture,
                carbonID: 9,
                pressedEvent: .retroCapturePressed,
                releasedEvent: nil
            )
        }

        // Configurable Target-Lock dictation hotkey (default ⌃⌥L).
        if targetLock.isModifierOnly {
            extraModifierChords.append(ExtraModifierChord(binding: targetLock, event: .targetLockPressed))
        } else {
            targetLockHotkey = registerKeyBinding(
                targetLock,
                carbonID: 10,
                pressedEvent: .targetLockPressed,
                releasedEvent: nil
            )
        }

        // Optional Ember Walkie-Talkie loop toggle hotkey.
        if let walkieTalkie {
            if walkieTalkie.isModifierOnly {
                extraModifierChords.append(ExtraModifierChord(binding: walkieTalkie, event: .walkieTalkiePressed))
            } else {
                walkieTalkieHotkey = registerKeyBinding(
                    walkieTalkie,
                    carbonID: 11,
                    pressedEvent: .walkieTalkiePressed,
                    releasedEvent: nil
                )
            }
        }

        // Optional Command Mode toggle hotkey.
        if let commandMode {
            if commandMode.isModifierOnly {
                extraModifierChords.append(ExtraModifierChord(binding: commandMode, event: .commandModePressed))
            } else {
                commandModeHotkey = registerKeyBinding(
                    commandMode,
                    carbonID: 12,
                    pressedEvent: .commandModePressed,
                    releasedEvent: nil
                )
            }
        }

        // Optional Scrawl Quick HUD & Capture toggle hotkey.
        if let scrawl {
            if scrawl.isModifierOnly {
                extraModifierChords.append(ExtraModifierChord(binding: scrawl, event: .scrawlPressed))
            } else {
                scrawlHotkey = registerKeyBinding(
                    scrawl,
                    carbonID: 13,
                    pressedEvent: .scrawlPressed,
                    releasedEvent: nil
                )
            }
        }

        if dictationBindings.contains(where: \.isModifierOnly)
            || style.isModifierOnly
            || hotMenu.isModifierOnly
            || transcriptCache.isModifierOnly
            || !extraModifierChords.isEmpty {
            installModifierMonitors()
        }

        // Optional per-macro hotkeys (IDs 300+).
        for (offset, entry) in voiceMacros.enumerated() where !entry.binding.isModifierOnly {
            let carbonID = UInt32(300 + offset)
            if let ref = registerKeyBinding(
                entry.binding,
                carbonID: carbonID,
                pressedEvent: .voiceMacroPressed(entry.id),
                releasedEvent: nil
            ) {
                voiceMacroHotkeys[carbonID] = (macroID: entry.id, ref: ref)
            }
        }

        if !extendedKeyBindings.isEmpty {
            installExtendedKeyMonitors()
        }

        isRegistered = true
    }

    /// Registers a non-modifier-only hotkey with Carbon (when supported) AND installs a
    /// passive AppKit `NSEvent` fallback entry. On macOS, Carbon `RegisterEventHotKey` silently
    /// ignores `F1`–`F20` `CGEvent`s emitted without `CGEventFlags.maskSecondaryFn` (common with
    /// macro pads like StreamPad, mouse drivers, and Stream Deck) as well as hotkeys pressed
    /// while Caps Lock is active; the `NSEvent` monitor catches those seamlessly while remaining
    /// deduplicated against Carbon when both paths see an event.
    private func registerKeyBinding(
        _ binding: HotkeyBinding,
        carbonID: UInt32,
        pressedEvent: Event,
        releasedEvent: Event?
    ) -> EventHotKeyRef? {
        extendedKeyBindings.append(
            ExtendedKeyEntry(binding: binding, pressedEvent: pressedEvent, releasedEvent: releasedEvent)
        )
        guard !binding.isUnicodeFunctionKey else { return nil }
        let hotkeyID = EventHotKeyID(signature: OSType(0x4F4D4E49), id: carbonID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.modifiers,
            hotkeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        return status == noErr ? ref : nil
    }

    func unregister() {
        if let dictationHotkey {
            UnregisterEventHotKey(dictationHotkey)
        }
        for hotkey in additionalDictationHotkeys {
            if let hotkey {
                UnregisterEventHotKey(hotkey)
            }
        }
        if let styleHotkey {
            UnregisterEventHotKey(styleHotkey)
        }
        if let hotMenuHotkey {
            UnregisterEventHotKey(hotMenuHotkey)
        }
        if let transcriptCacheHotkey {
            UnregisterEventHotKey(transcriptCacheHotkey)
        }
        unregisterBubbleActions()
        if let teachCorrectionHotkey {
            UnregisterEventHotKey(teachCorrectionHotkey)
        }
        teachCorrectionHotkey = nil
        if let retroCaptureHotkey {
            UnregisterEventHotKey(retroCaptureHotkey)
        }
        retroCaptureHotkey = nil
        if let targetLockHotkey {
            UnregisterEventHotKey(targetLockHotkey)
        }
        targetLockHotkey = nil
        if let walkieTalkieHotkey {
            UnregisterEventHotKey(walkieTalkieHotkey)
        }
        walkieTalkieHotkey = nil
        if let commandModeHotkey {
            UnregisterEventHotKey(commandModeHotkey)
        }
        commandModeHotkey = nil
        if let scrawlHotkey {
            UnregisterEventHotKey(scrawlHotkey)
        }
        scrawlHotkey = nil
        for (_, entry) in voiceMacroHotkeys {
            UnregisterEventHotKey(entry.ref)
        }
        voiceMacroHotkeys.removeAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
        if let localModifierMonitor {
            NSEvent.removeMonitor(localModifierMonitor)
        }
        if let globalModifierMonitor {
            NSEvent.removeMonitor(globalModifierMonitor)
        }
        if let localExtendedKeyMonitor {
            NSEvent.removeMonitor(localExtendedKeyMonitor)
        }
        if let globalExtendedKeyMonitor {
            NSEvent.removeMonitor(globalExtendedKeyMonitor)
        }
        dictationHotkey = nil
        additionalDictationHotkeys = []
        styleHotkey = nil
        hotMenuHotkey = nil
        transcriptCacheHotkey = nil
        eventHandler = nil
        dictationModifierChords = []
        styleModifierChord = nil
        hotMenuModifierChord = nil
        transcriptCacheModifierChord = nil
        extraModifierChords.removeAll()
        localModifierMonitor = nil
        globalModifierMonitor = nil
        localExtendedKeyMonitor = nil
        globalExtendedKeyMonitor = nil
        extendedKeyBindings.removeAll()
        activeExtendedBindings.removeAll()
        lastDeliveredEvent.removeAll()
        activeDictationModifierChord = nil
        isStyleModifierActive = false
        isHotMenuModifierActive = false
        isTranscriptCacheModifierActive = false
        isRegistered = false
    }

    private func emit(_ event: Event, from source: DeliverySource) {
        let key = event.dedupeKey
        let now = Date.timeIntervalSinceReferenceDate
        if let previous = lastDeliveredEvent[key],
           previous.source != source,
           now - previous.timestamp < 0.08 {
            return
        }
        lastDeliveredEvent[key] = (source: source, timestamp: now)
        onEvent?(event)
    }

    private func handle(hotkeyID: EventHotKeyID, kind: UInt32) {
        if hotkeyID.id == 1 || (100..<200).contains(hotkeyID.id) {
            emit(kind == UInt32(kEventHotKeyPressed) ? .dictationPressed : .dictationReleased, from: .carbon)
        } else if hotkeyID.id == 2, kind == UInt32(kEventHotKeyPressed) {
            emit(.stylePressed, from: .carbon)
        } else if hotkeyID.id == 3 {
            emit(kind == UInt32(kEventHotKeyPressed) ? .hotMenuPressed : .hotMenuReleased, from: .carbon)
        } else if hotkeyID.id == 4, kind == UInt32(kEventHotKeyPressed) {
            emit(.transcriptCachePressed, from: .carbon)
        } else if hotkeyID.id == 5, kind == UInt32(kEventHotKeyPressed) {
            emit(.bubbleInsert, from: .carbon)
        } else if hotkeyID.id == 6, kind == UInt32(kEventHotKeyPressed) {
            emit(.bubbleCopy, from: .carbon)
        } else if hotkeyID.id == 7, kind == UInt32(kEventHotKeyPressed) {
            emit(.bubbleDismiss, from: .carbon)
        } else if hotkeyID.id == 8, kind == UInt32(kEventHotKeyPressed) {
            emit(.teachCorrectionPressed, from: .carbon)
        } else if hotkeyID.id == 9, kind == UInt32(kEventHotKeyPressed) {
            emit(.retroCapturePressed, from: .carbon)
        } else if hotkeyID.id == 10, kind == UInt32(kEventHotKeyPressed) {
            emit(.targetLockPressed, from: .carbon)
        } else if hotkeyID.id == 11, kind == UInt32(kEventHotKeyPressed) {
            emit(.walkieTalkiePressed, from: .carbon)
        } else if hotkeyID.id == 12, kind == UInt32(kEventHotKeyPressed) {
            emit(.commandModePressed, from: .carbon)
        } else if hotkeyID.id == 13, kind == UInt32(kEventHotKeyPressed) {
            emit(.scrawlPressed, from: .carbon)
        } else if let macroEntry = voiceMacroHotkeys[hotkeyID.id], kind == UInt32(kEventHotKeyPressed) {
            emit(.voiceMacroPressed(macroEntry.macroID), from: .carbon)
        }
    }

    /// Registers ⟨modifiers⟩+I / +C / +D as global, exclusive hotkeys for the Ask
    /// bubble's Insert / Copy / Dismiss actions. Call when the bubble opens; pair with
    /// `unregisterBubbleActions()` on close so the combos aren't swallowed app-wide.
    /// Reuses the InstallEventHandler from `register(...)`, so that must run first.
    func registerBubbleActions(modifiers: UInt32) {
        unregisterBubbleActions()
        bubbleInsertHotkey = registerActionHotkey(keyCode: 34, modifiers: modifiers, id: 5)   // I
        bubbleCopyHotkey = registerActionHotkey(keyCode: 8, modifiers: modifiers, id: 6)      // C
        bubbleDismissHotkey = registerActionHotkey(keyCode: 2, modifiers: modifiers, id: 7)   // D
    }

    func unregisterBubbleActions() {
        for hotkey in [bubbleInsertHotkey, bubbleCopyHotkey, bubbleDismissHotkey] {
            if let hotkey {
                UnregisterEventHotKey(hotkey)
            }
        }
        bubbleInsertHotkey = nil
        bubbleCopyHotkey = nil
        bubbleDismissHotkey = nil
    }

    private func registerActionHotkey(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> EventHotKeyRef? {
        let hotkeyID = EventHotKeyID(signature: OSType(0x4F4D4E49), id: id)
        var hotkeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotkeyID,
            GetApplicationEventTarget(),
            0,
            &hotkeyRef
        )
        return status == noErr ? hotkeyRef : nil
    }

    private func installModifierMonitors() {
        localModifierMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            let modifiers = Self.carbonModifiers(from: event.modifierFlags)
            MainActor.assumeIsolated {
                self?.handleModifierState(modifiers)
            }
            return event
        }

        globalModifierMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            let modifiers = Self.carbonModifiers(from: event.modifierFlags)
            MainActor.assumeIsolated {
                self?.handleModifierState(modifiers)
            }
        }
    }

    private func handleModifierState(_ modifiers: UInt32) {
        let activeDictationChord = dictationModifierChords.first { $0.modifiers == modifiers }?.modifiers
        if activeDictationChord != activeDictationModifierChord {
            if activeDictationModifierChord != nil {
                activeDictationModifierChord = nil
                onEvent?(.dictationReleased)
            }
            if let activeDictationChord {
                activeDictationModifierChord = activeDictationChord
                onEvent?(.dictationPressed)
            }
        }

        if let styleModifierChord {
            let isActive = modifiers == styleModifierChord.modifiers
            if isActive, !isStyleModifierActive {
                isStyleModifierActive = true
                onEvent?(.stylePressed)
            } else if !isActive {
                isStyleModifierActive = false
            }
        }

        if let hotMenuModifierChord {
            let isActive = modifiers == hotMenuModifierChord.modifiers
            if isActive, !isHotMenuModifierActive {
                isHotMenuModifierActive = true
                onEvent?(.hotMenuPressed)
            } else if !isActive, isHotMenuModifierActive {
                isHotMenuModifierActive = false
                onEvent?(.hotMenuReleased)
            }
        }

        if let transcriptCacheModifierChord {
            let isActive = modifiers == transcriptCacheModifierChord.modifiers
            if isActive, !isTranscriptCacheModifierActive {
                isTranscriptCacheModifierActive = true
                onEvent?(.transcriptCachePressed)
            } else if !isActive {
                isTranscriptCacheModifierActive = false
            }
        }

        for idx in extraModifierChords.indices {
            let isActive = modifiers == extraModifierChords[idx].binding.modifiers
            if isActive, !extraModifierChords[idx].isActive {
                extraModifierChords[idx].isActive = true
                onEvent?(extraModifierChords[idx].event)
            } else if !isActive {
                extraModifierChords[idx].isActive = false
            }
        }
    }

    private func installExtendedKeyMonitors() {
        localExtendedKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let isDown = event.type == .keyDown
            let isRepeat = event.isARepeat
            let keyCode = UInt32(event.keyCode)
            let modifiers = Self.carbonModifiers(from: event.modifierFlags)
            let consumed = MainActor.assumeIsolated { [weak self] () -> Bool in
                guard let self, !self.extendedKeyBindings.isEmpty else { return false }
                let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first?.value
                return self.handleExtendedKeyEvent(
                    isDown: isDown,
                    isRepeat: isRepeat,
                    keyCode: keyCode,
                    modifiers: modifiers,
                    scalar: scalar
                )
            }
            return consumed ? nil : event
        }

        globalExtendedKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let isDown = event.type == .keyDown
            let isRepeat = event.isARepeat
            let keyCode = UInt32(event.keyCode)
            let modifiers = Self.carbonModifiers(from: event.modifierFlags)
            MainActor.assumeIsolated {
                guard let self, !self.extendedKeyBindings.isEmpty else { return }
                let mightMatch = self.extendedKeyBindings.contains { item in
                    item.binding.keyCode == keyCode
                        || item.binding.functionKeyUnicodeScalar != nil
                }
                guard mightMatch else { return }
                let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first?.value
                _ = self.handleExtendedKeyEvent(
                    isDown: isDown,
                    isRepeat: isRepeat,
                    keyCode: keyCode,
                    modifiers: modifiers,
                    scalar: scalar
                )
            }
        }
    }

    @discardableResult
    private func handleExtendedKeyEvent(
        isDown: Bool,
        isRepeat: Bool,
        keyCode: UInt32,
        modifiers: UInt32,
        scalar: UInt32?
    ) -> Bool {
        for entry in extendedKeyBindings {
            let matchesKey: Bool
            if entry.binding.isUnicodeFunctionKey {
                matchesKey = scalar != nil && scalar == entry.binding.functionKeyUnicodeScalar
            } else {
                matchesKey = keyCode == entry.binding.keyCode
                    || (entry.binding.functionKeyUnicodeScalar != nil && scalar == entry.binding.functionKeyUnicodeScalar)
            }
            guard matchesKey else { continue }

            if isDown {
                guard modifiers == (entry.binding.modifiers & HotkeyBinding.modifierMask) else { continue }
                guard !isRepeat else { return true }
                activeExtendedBindings.insert(entry.binding)
                emit(entry.pressedEvent, from: .nsEvent)
                return true
            } else {
                if activeExtendedBindings.remove(entry.binding) != nil {
                    if let released = entry.releasedEvent {
                        emit(released, from: .nsEvent)
                    }
                    return true
                }
            }
        }
        return false
    }

    nonisolated private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        HotkeyBinding.carbonModifiers(
            command: flags.contains(.command),
            option: flags.contains(.option),
            control: flags.contains(.control),
            shift: flags.contains(.shift)
        )
    }
}
