import AppKit
import AVFoundation
import Foundation
import OmniVoiceCore
import UserNotifications

/// Executes chained multi-step `VoiceActionMacro` pipelines ("Pipeline Snippets", #6)
/// sequentially with live HUD progress updates and clean fallback handling.
@MainActor
final class VoiceMacroExecutor {
    struct ExecutionOutcome {
        let macroName: String
        let summary: String
        let completedSteps: Int
        let failed: Bool
    }

    private let computerUseDriver = NativeComputerUseDriver()

    func stopSpeaking() {
        OmniVoiceSpeaker.shared.stopSpeaking()
    }

    func execute(
        _ match: MatchedVoiceMacro,
        target: TextInsertionService.Target?,
        insertionService: TextInsertionService,
        model: AppModel,
        onProgress: @escaping (String) -> Void
    ) async -> ExecutionOutcome {
        let macro = match.macro
        let inputText = match.trailingInput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var previousOutput = inputText
        var clipboardText = NSPasteboard.general.string(forType: .string) ?? ""
        var windowContextText = ""
        var selectedText = target?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var capturedAttachments: [AIChatAttachment] = []
        var completedSteps = 0

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let dateString = dateFormatter.string(from: Date())

        for (index, step) in macro.steps.enumerated() {
            onProgress("[\(index + 1)/\(macro.steps.count)] \(step.kind.displayName)…")

            let rendered = VoiceActionMacroParser.renderTemplate(
                step.template,
                input: inputText,
                previous: previousOutput,
                clipboard: clipboardText,
                windowContext: windowContextText,
                dateString: dateString,
                selection: selectedText
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            switch step.kind {
            case .stopActiveMeetingRecording:
                if model.isConversationRecording {
                    await model.stopConversationRecording()
                    previousOutput = "Stopped active meeting recording."
                } else {
                    previousOutput = "No active meeting recording was running."
                }
                completedSteps += 1

            case .summarizeActiveMeeting:
                let summary = await summarizeLatestMeeting(model: model)
                previousOutput = summary
                completedSteps += 1

            case .captureActiveWindowContext:
                let snapshot = ActiveWindowContextReader.captureWindowSnapshot(for: target)
                windowContextText = snapshot.formattedSummary
                if !windowContextText.isEmpty {
                    previousOutput = windowContextText
                }
                completedSteps += 1

            case .captureClipboard:
                clipboardText = NSPasteboard.general.string(forType: .string) ?? ""
                if !clipboardText.isEmpty {
                    previousOutput = clipboardText
                }
                completedSteps += 1

            case .captureSelectedText:
                let liveSelection = target?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? insertionService.captureTarget().selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !liveSelection.isEmpty {
                    selectedText = liveSelection
                    previousOutput = liveSelection
                }
                completedSteps += 1

            case .captureScreenshot:
                if let snapshot = await MeetingScreenCaptureHelper.captureActiveDisplaySnapshot(
                    title: "Flow Screen Snapshot",
                    description: "Screen captured during Voice Flow '\(macro.name)'"
                ) {
                    capturedAttachments.append(snapshot.attachment)
                    if previousOutput.isEmpty {
                        previousOutput = "Captured active screen (\(snapshot.pixelWidth)x\(snapshot.pixelHeight))."
                    }
                }
                completedSteps += 1

            case .askAI:
                let prompt = rendered.isEmpty ? previousOutput : rendered
                guard !prompt.isEmpty || !capturedAttachments.isEmpty else {
                    completedSteps += 1
                    continue
                }
                do {
                    let reply = try await model.runUnifiedAI(
                        messages: [
                            AIChatMessage(role: .system, content: "You are a crisp, actionable assistant running inside an OmniCadence Voice Action Macro. Return clean, well-structured text with no meta chatter."),
                            AIChatMessage(role: .user, content: prompt.isEmpty ? "Describe what is visible on this screen and suggest the next step." : prompt),
                        ],
                        attachments: capturedAttachments
                    )
                    let cleaned = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        previousOutput = cleaned
                    }
                    completedSteps += 1
                } catch {
                    return ExecutionOutcome(
                        macroName: macro.name,
                        summary: "AI step failed: \(error.localizedDescription)",
                        completedSteps: completedSteps,
                        failed: true
                    )
                }

            case .rewriteWithTone:
                let sourceText = previousOutput.isEmpty ? (selectedText.isEmpty ? clipboardText : selectedText) : previousOutput
                guard !sourceText.isEmpty else {
                    completedSteps += 1
                    continue
                }
                let styleInstruction = rendered.isEmpty
                    ? "Rewrite clearly and concisely as polished professional prose."
                    : rendered
                do {
                    let reply = try await model.runUnifiedAI(
                        messages: [
                            AIChatMessage(role: .system, content: "You are an expert editor. Apply the requested tone/formatting instruction to the user's text. Output ONLY the rewritten text with no preamble or commentary."),
                            AIChatMessage(role: .user, content: "Instruction: \(styleInstruction)\n\nText:\n\(sourceText)"),
                        ]
                    )
                    let cleaned = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        previousOutput = cleaned
                    }
                    completedSteps += 1
                } catch {
                    return ExecutionOutcome(
                        macroName: macro.name,
                        summary: "Rewrite step failed: \(error.localizedDescription)",
                        completedSteps: completedSteps,
                        failed: true
                    )
                }

            case .translateText:
                let sourceText = previousOutput.isEmpty ? (selectedText.isEmpty ? clipboardText : selectedText) : previousOutput
                guard !sourceText.isEmpty else {
                    completedSteps += 1
                    continue
                }
                let targetLanguage = rendered.isEmpty
                    ? (InlineTranslationParser.languageInfo(forCode: model.preferences.translationTargetLanguage)?.name ?? model.preferences.translationTargetLanguage)
                    : rendered
                do {
                    let reply = try await model.runUnifiedAI(
                        messages: [
                            AIChatMessage(role: .system, content: "You are a precise translator. Translate the user's text naturally into \(targetLanguage). Output ONLY the translated text with no quotes, labels, or commentary."),
                            AIChatMessage(role: .user, content: sourceText),
                        ]
                    )
                    let cleaned = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        previousOutput = cleaned
                    }
                    completedSteps += 1
                } catch {
                    return ExecutionOutcome(
                        macroName: macro.name,
                        summary: "Translate step failed: \(error.localizedDescription)",
                        completedSteps: completedSteps,
                        failed: true
                    )
                }

            case .extractActionItems:
                let sourceText = rendered.isEmpty ? previousOutput : rendered
                guard !sourceText.isEmpty || !capturedAttachments.isEmpty else {
                    completedSteps += 1
                    continue
                }
                do {
                    let reply = try await model.runUnifiedAI(
                        messages: [
                            AIChatMessage(role: .system, content: "Extract concrete action items and next steps as a crisp Markdown checklist (`- [ ] Task — Owner / Due` when known). Output ONLY the checklist with no intro or filler."),
                            AIChatMessage(role: .user, content: sourceText.isEmpty ? "Extract all visible tasks and action items from this screenshot." : sourceText),
                        ],
                        attachments: capturedAttachments
                    )
                    let cleaned = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        previousOutput = cleaned
                    }
                    completedSteps += 1
                } catch {
                    return ExecutionOutcome(
                        macroName: macro.name,
                        summary: "Extract Action Items failed: \(error.localizedDescription)",
                        completedSteps: completedSteps,
                        failed: true
                    )
                }

            case .sendToEmber:
                let payload = rendered.isEmpty ? previousOutput : rendered
                guard !payload.isEmpty else {
                    completedSteps += 1
                    continue
                }
                do {
                    let reply = try await EmberClient.sendMessage(
                        prompt: payload,
                        config: model.preferences.emberDelegation,
                        apiToken: model.effectiveEmberAPIToken
                    )
                    let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        previousOutput = trimmed
                    }
                    completedSteps += 1
                } catch {
                    // Fallback to summoning Ember directly if its local engine wasn't warmed yet.
                    let summonSummary = await model.summonEmber(initialMessage: payload)
                    previousOutput = summonSummary
                    completedSteps += 1
                }

            case .sendToInferno:
                return ExecutionOutcome(
                    macroName: macro.name,
                    summary: "Inferno has been retired — switch this step to Send to Ember in Voice Flow Studio.",
                    completedSteps: completedSteps,
                    failed: true
                )

            case .runCommandModeAction:
                let commandText = rendered.isEmpty ? previousOutput : rendered
                guard !commandText.isEmpty else {
                    completedSteps += 1
                    continue
                }
                if let fast = NativeDesktopFastPath.match(commandText) {
                    var args: [String: Any] = [:]
                    for (k, v) in fast.stringArgs { args[k] = v }
                    for (k, v) in fast.boolArgs { args[k] = v }
                    for (k, v) in fast.intArgs { args[k] = v }
                    for (k, v) in fast.arrayArgs { args[k] = v }
                    if let result = try? await computerUseDriver.execute(tool: fast.tool, arguments: args) {
                        previousOutput = result
                    }
                } else {
                    let desktop = computerUseDriver.captureDesktopState()
                    let sys = """
                    You control macOS natively via OmniCadence Computer-Use. Return ONLY valid JSON:
                    {"calls": [{"tool": "open_app", "arguments": {"name": "Safari"}}]}
                    Tools:
                    \(NativeComputerUseDriver.toolsPromptSummary)
                    """
                    if let plan = await model.planCommandModeTools(
                        systemPrompt: sys,
                        userPrompt: "Request: \"\(commandText)\"\n\nDesktop:\n\(desktop.summary)",
                        attachments: capturedAttachments
                    ),
                       let data = Self.extractFirstJSONObject(from: plan)?.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let calls = obj["calls"] as? [[String: Any]] {
                        var lastResult = ""
                        for item in calls.prefix(4) {
                            guard let tool = item["tool"] as? String else { continue }
                            let args = (item["arguments"] as? [String: Any]) ?? [:]
                            if let res = try? await computerUseDriver.execute(tool: tool, arguments: args) {
                                lastResult = res
                            }
                            try? await Task.sleep(for: .milliseconds(90))
                        }
                        if !lastResult.isEmpty {
                            previousOutput = lastResult
                        }
                    }
                }
                completedSteps += 1

            case .openURLOrApp:
                let rawTarget = rendered.isEmpty ? previousOutput : rendered
                let cleanedTarget = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanedTarget.isEmpty else {
                    completedSteps += 1
                    continue
                }
                if cleanedTarget.contains("://") || (!cleanedTarget.contains(" ") && cleanedTarget.contains(".")) {
                    let urlString = cleanedTarget.contains("://") ? cleanedTarget : "https://\(cleanedTarget)"
                    if let url = URL(string: urlString) {
                        NSWorkspace.shared.open(url)
                        previousOutput = "Opened \(urlString)"
                    }
                } else if let res = try? await computerUseDriver.execute(tool: "open_app", arguments: ["name": cleanedTarget]) {
                    previousOutput = res
                }
                completedSteps += 1

            case .saveToNotes:
                let body = rendered.isEmpty ? previousOutput : rendered
                let finalBody = body.isEmpty ? "(Empty note from \(macro.name))" : body
                let noteTitle = "\(macro.name) — \(dateString)"
                model.createMacroNoteDocument(title: noteTitle, bodyMarkdown: finalBody)
                previousOutput = finalBody
                completedSteps += 1

            case .copyToClipboard:
                let text = rendered.isEmpty ? previousOutput : rendered
                if !text.isEmpty {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                    clipboardText = text
                }
                completedSteps += 1

            case .insertText:
                let text = rendered.isEmpty ? previousOutput : rendered
                if !text.isEmpty {
                    try? await insertionService.insert(text, target: target)
                }
                completedSteps += 1

            case .speakSummary:
                let text = rendered.isEmpty ? previousOutput : rendered
                if !text.isEmpty {
                    OmniVoiceSpeaker.shared.speak(
                        text,
                        engineClient: model.engineClient,
                        preferLfm3: model.isLfm3AudioInstalled
                    )
                }
                completedSteps += 1

            case .runShellCommand:
                let command = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !command.isEmpty else {
                    completedSteps += 1
                    continue
                }
                do {
                    let output = try await Self.runLocalShell(
                        command: command,
                        envExtras: [
                            "OMNICADENCE_INPUT": inputText,
                            "OMNICADENCE_PREVIOUS": previousOutput,
                            "OMNICADENCE_SELECTION": selectedText,
                            "OMNICADENCE_CLIPBOARD": clipboardText,
                        ]
                    )
                    if !output.isEmpty {
                        previousOutput = output
                    }
                    completedSteps += 1
                } catch {
                    return ExecutionOutcome(
                        macroName: macro.name,
                        summary: "Shell command failed: \(error.localizedDescription)",
                        completedSteps: completedSteps,
                        failed: true
                    )
                }

            case .sendNotification:
                let body = rendered.isEmpty ? previousOutput : rendered
                let cleanBody = body.isEmpty ? "\(macro.name) finished." : String(body.prefix(240))
                model.statusText = cleanBody
                Self.postUserNotification(title: macro.name, body: cleanBody)
                completedSteps += 1
            }
        }

        let preview = previousOutput
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let summaryText = preview.isEmpty
            ? "\(macro.name) completed (\(completedSteps) steps)"
            : "\(macro.name): \(String(preview.prefix(90)))"

        return ExecutionOutcome(
            macroName: macro.name,
            summary: summaryText,
            completedSteps: completedSteps,
            failed: false
        )
    }

    private func summarizeLatestMeeting(model: AppModel) async -> String {
        let liveSegments = model.conversationSegments.filter {
            $0.state != .live && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let segmentsToSummarize: [ConversationSegment]
        if !liveSegments.isEmpty {
            segmentsToSummarize = liveSegments
        } else if let selected = model.selectedConversationDetail?.segments.filter({
            $0.state != .live && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }), !selected.isEmpty {
            segmentsToSummarize = selected
        } else {
            return "No recent meeting transcript available to summarize."
        }

        let transcriptBlock = segmentsToSummarize.suffix(80).map { seg in
            "[\(seg.speakerDisplayName)] \(seg.text)"
        }.joined(separator: "\n")

        do {
            let summary = try await model.runUnifiedAI(
                messages: [
                    AIChatMessage(
                        role: .system,
                        content: "Summarize this meeting transcript into concise bullet points: Key Decisions, Action Items (with owners), and Open Questions."
                    ),
                    AIChatMessage(role: .user, content: transcriptBlock),
                ]
            )
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? transcriptBlock : trimmed
        } catch {
            return "Meeting Transcript Excerpt:\n\n\(String(transcriptBlock.prefix(1_800)))"
        }
    }

    private static func runLocalShell(
        command: String,
        envExtras: [String: String],
        timeoutSeconds: Double = 15.0
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            var env = ProcessInfo.processInfo.environment
            let home = NSHomeDirectory()
            let extraPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            env["PATH"] = env["PATH"].map { "\($0):\(extraPath)" } ?? extraPath
            for (k, v) in envExtras {
                env[k] = v
            }
            process.environment = env

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            try process.run()
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while process.isRunning && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning {
                process.terminate()
                throw NSError(
                    domain: "com.omnicadence.voiceflow",
                    code: 408,
                    userInfo: [NSLocalizedDescriptionKey: "Shell command timed out after \(Int(timeoutSeconds))s"]
                )
            }
            let outText = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let errText = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if process.terminationStatus != 0 {
                throw NSError(
                    domain: "com.omnicadence.voiceflow",
                    code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: errText.isEmpty ? "Exit status \(process.terminationStatus)" : String(errText.prefix(180))]
                )
            }
            return outText
        }.value
    }

    private static func postUserNotification(title: String, body: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    private static func extractFirstJSONObject(from text: String) -> String? {
        var depth = 0
        var inString = false
        var escaped = false
        var startIdx: String.Index?
        for idx in text.indices {
            let ch = text[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" {
                inString = true
            } else if ch == "{" {
                if depth == 0 { startIdx = idx }
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0, let s = startIdx {
                    return String(text[s...idx])
                }
            }
        }
        return nil
    }
}
