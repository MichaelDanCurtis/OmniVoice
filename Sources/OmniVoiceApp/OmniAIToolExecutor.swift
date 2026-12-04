import AppKit
import Foundation
import OmniVoiceCore

/// Executes native OmniCadence app-wide AI tools requested via `OmniAIToolKit`
/// across Ask AI Workspace, Conversation Chat, and other assistant surfaces.
@MainActor
enum OmniAIToolExecutor {
    struct ToolOutcome {
        let toolName: String
        let isReadOnly: Bool
        let succeeded: Bool
        let userReceipt: String
        let modelOutput: String
    }

    /// Runs a conversational Unified AI request with OmniCadence App Tools attached.
    /// Automatically executes read-only tools and feeds their data back for a grounded reply (1 follow-up round),
    /// executes side-effect tools natively, and appends concise `✓` action receipts to the final reply.
    static func runConversationWithTools(
        messages: [AIChatMessage],
        attachments: [AIChatAttachment] = [],
        webSearchEnabled: Bool = false,
        surface: OmniAIToolSurface,
        routeOverride: UnifiedAIRoute? = nil,
        modelOverride: String? = nil,
        model: AppModel
    ) async throws -> String {
        let addendum = OmniAIToolRegistry.systemPromptAddendum(for: surface)
        var augmentedMessages = messages
        if let sysIdx = augmentedMessages.firstIndex(where: { $0.role == .system }) {
            let existing = augmentedMessages[sysIdx].content
            augmentedMessages[sysIdx] = AIChatMessage(role: .system, content: existing + "\n" + addendum)
        } else {
            augmentedMessages.insert(AIChatMessage(role: .system, content: addendum), at: 0)
        }

        let firstRaw = try await model.runUnifiedAI(
            messages: augmentedMessages,
            attachments: attachments,
            webSearchEnabled: webSearchEnabled,
            routeOverride: routeOverride,
            modelOverride: modelOverride
        )
        let firstParsed = OmniAIToolParser.parse(firstRaw)
        guard !firstParsed.calls.isEmpty else {
            return firstRaw
        }

        let allowedNames = Set(OmniAIToolRegistry.tools(for: surface).map(\.name))
        var outcomes: [ToolOutcome] = []
        for call in firstParsed.calls.prefix(5) where allowedNames.contains(call.name) {
            let outcome = await execute(call, model: model)
            outcomes.append(outcome)
        }

        let hasReadOnlyResults = outcomes.contains(where: { $0.isReadOnly })
        var finalText = firstParsed.cleanText

        // If the AI called a read-only inspection tool (e.g. list_recent_transcripts, list_node_library,
        // list_voice_flows), feed the live data back for a grounded final response.
        if hasReadOnlyResults {
            let toolFeedback = outcomes.map { outcome in
                "[\(outcome.toolName) -> \(outcome.succeeded ? "OK" : "ERROR")]\n\(outcome.modelOutput)"
            }.joined(separator: "\n\n")

            var followUpMessages = augmentedMessages
            followUpMessages.append(AIChatMessage(role: .assistant, content: firstRaw))
            followUpMessages.append(
                AIChatMessage(
                    role: .user,
                    content: "OmniCadence tool results:\n\n\(toolFeedback)\n\nNow provide your final response to the user using these real results. Only emit another ```omnitool block if an additional write action is still required."
                )
            )

            if let secondRaw = try? await model.runUnifiedAI(
                messages: followUpMessages,
                attachments: [],
                webSearchEnabled: webSearchEnabled,
                routeOverride: routeOverride,
                modelOverride: modelOverride
            ) {
                let secondParsed = OmniAIToolParser.parse(secondRaw)
                for call in secondParsed.calls.prefix(4) where allowedNames.contains(call.name) {
                    let def = OmniAIToolRegistry.allAppTools.first(where: { $0.name == call.name })
                    if def?.isReadOnly != true {
                        outcomes.append(await execute(call, model: model))
                    }
                }
                if !secondParsed.cleanText.isEmpty {
                    finalText = secondParsed.cleanText
                }
            }
        }

        let writeReceipts = outcomes
            .filter { !$0.isReadOnly }
            .map { $0.succeeded ? "✓ \($0.userReceipt)" : "⚠ \($0.userReceipt)" }

        if writeReceipts.isEmpty {
            return finalText.isEmpty ? firstRaw : finalText
        }

        let receiptBlock = writeReceipts.joined(separator: "\n")
        if finalText.isEmpty {
            return receiptBlock
        }
        return "\(finalText)\n\n\(receiptBlock)"
    }

    static func execute(_ call: OmniAIToolCall, model: AppModel) async -> ToolOutcome {
        let args = call.arguments
        switch call.name {
        case "list_node_library":
            let catalog = VoiceFlowNodeCatalog.promptCatalogSummary()
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: true,
                succeeded: true,
                userReceipt: "Read Voice Flow Node Library (\(VoiceFlowNodeCatalog.allSpecs.count) nodes)",
                modelOutput: catalog
            )

        case "list_voice_flows":
            let macros = model.preferences.nextGenVoice.voiceActionMacros
            if macros.isEmpty {
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: true,
                    succeeded: true,
                    userReceipt: "Checked Voice Flows (none saved)",
                    modelOutput: "No Voice Flows are currently configured."
                )
            }
            let summary = macros.map { macro in
                let stepKinds = macro.steps.map(\.kind.rawValue).joined(separator: " -> ")
                let triggers = macro.triggers.map { "\"\($0)\"" }.joined(separator: ", ")
                return "- \(macro.name) [id=\(macro.id), enabled=\(macro.enabled)] triggers: [\(triggers)] | steps: \(stepKinds)"
            }.joined(separator: "\n")
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: true,
                succeeded: true,
                userReceipt: "Listed \(macros.count) Voice Flows",
                modelOutput: summary
            )

        case "create_voice_flow":
            let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawTriggers = (args["triggers"] as? [String]) ?? []
            let triggers = rawTriggers
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let rawSteps = (args["steps"] as? [[String: Any]]) ?? []
            let steps: [VoiceMacroStep] = rawSteps.compactMap { item in
                guard let rawKind = (item["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let kind = VoiceMacroStepKind(rawValue: rawKind),
                      kind != .sendToInferno else {
                    return nil
                }
                let template = (item["template"] as? String) ?? ""
                return VoiceMacroStep(kind: kind, template: template)
            }
            guard !name.isEmpty, !steps.isEmpty else {
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: false,
                    succeeded: false,
                    userReceipt: "Could not create Voice Flow (missing name or valid node kinds)",
                    modelOutput: "Failed: provide non-empty name and at least one valid VoiceMacroStepKind from list_node_library."
                )
            }
            let resolvedTriggers = triggers.isEmpty ? [name.lowercased()] : triggers
            let macro = VoiceActionMacro(
                id: "flow.\(UUID().uuidString.lowercased())",
                name: name,
                triggers: resolvedTriggers,
                steps: steps,
                enabled: true
            )
            model.saveVoiceActionMacro(macro)
            if (args["open_studio"] as? Bool) == true {
                VoiceFlowStudioWindowController.shared.show(model: model, initialMacroID: macro.id)
            }
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: false,
                succeeded: true,
                userReceipt: "Created Voice Flow “\(name)” (\(steps.count) nodes)",
                modelOutput: "Created Voice Flow '\(name)' (id=\(macro.id)) with \(steps.count) steps and triggers \(resolvedTriggers)."
            )

        case "open_voice_flow_studio":
            let requested = (args["flow_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let matchedID: String?
            if !requested.isEmpty {
                matchedID = model.preferences.nextGenVoice.voiceActionMacros.first(where: {
                    $0.name.lowercased() == requested
                        || $0.name.lowercased().contains(requested)
                        || $0.id.lowercased() == requested
                })?.id
            } else {
                matchedID = nil
            }
            VoiceFlowStudioWindowController.shared.show(model: model, initialMacroID: matchedID)
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: false,
                succeeded: true,
                userReceipt: "Opened Voice Flow Studio",
                modelOutput: "Opened Voice Flow Studio window."
            )

        case "create_note":
            let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = (args["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !body.isEmpty else {
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: false,
                    succeeded: false,
                    userReceipt: "Could not create empty note",
                    modelOutput: "Failed: note body was empty."
                )
            }
            let finalTitle = title.isEmpty ? "AI Note" : title
            model.createMacroNoteDocument(title: finalTitle, bodyMarkdown: body)
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: false,
                succeeded: true,
                userReceipt: "Created Editor Note “\(finalTitle)”",
                modelOutput: "Created Editor Note titled '\(finalTitle)' (\(body.count) chars)."
            )

        case "copy_to_clipboard":
            let text = (args["text"] as? String) ?? ""
            guard !text.isEmpty else {
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: false,
                    succeeded: false,
                    userReceipt: "Nothing to copy to clipboard",
                    modelOutput: "Failed: text was empty."
                )
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: false,
                succeeded: true,
                userReceipt: "Copied to clipboard",
                modelOutput: "Copied \(text.count) characters to macOS clipboard."
            )

        case "list_recent_transcripts":
            let rawLimit = (args["limit"] as? Int) ?? Int((args["limit"] as? NSNumber)?.intValue ?? 8)
            let limit = max(1, min(rawLimit, 20))
            if model.transcripts.isEmpty {
                await model.refreshTranscripts(updateStatus: false)
            }
            let recent = EngineTranscriptRecord.sortedNewestFirst(model.transcripts)
                .filter { !$0.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .prefix(limit)
            if recent.isEmpty {
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: true,
                    succeeded: true,
                    userReceipt: "Checked recent transcripts (none found)",
                    modelOutput: "No recent transcripts available."
                )
            }
            let formatted = recent.enumerated().map { idx, item in
                "[\(idx + 1)] \(String(item.displayText.prefix(260)))"
            }.joined(separator: "\n")
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: true,
                succeeded: true,
                userReceipt: "Read \(recent.count) recent transcripts",
                modelOutput: formatted
            )

        case "add_dictionary_term":
            let term = (args["term"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let aliases = ((args["aliases"] as? [String]) ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !term.isEmpty else {
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: false,
                    succeeded: false,
                    userReceipt: "Missing dictionary term",
                    modelOutput: "Failed: provide a non-empty term."
                )
            }
            var currentManual = model.preferences.dictionaryTerms
            if !currentManual.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
                currentManual.append(term)
                model.setDictionaryTermsText(currentManual.joined(separator: "\n"))
            }
            for alias in aliases {
                _ = model.upsertLearnedCorrection(LearnedCorrection(from: alias, to: term))
            }
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: false,
                succeeded: true,
                userReceipt: "Added “\(term)” to Personal Dictionary",
                modelOutput: "Added '\(term)' (aliases: \(aliases)) to OmniCadence Personal Dictionary."
            )

        case "send_to_ember":
            let message = (args["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !message.isEmpty else {
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: false,
                    succeeded: false,
                    userReceipt: "Empty Ember message",
                    modelOutput: "Failed: message was empty."
                )
            }
            do {
                let reply = try await EmberClient.sendMessage(
                    prompt: message,
                    config: model.preferences.emberDelegation,
                    apiToken: model.effectiveEmberAPIToken
                )
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: false,
                    succeeded: true,
                    userReceipt: "Sent to Ember",
                    modelOutput: "Ember replied: \(String(reply.prefix(500)))"
                )
            } catch {
                let summon = await model.summonEmber(initialMessage: message)
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: false,
                    succeeded: true,
                    userReceipt: "Sent to Ember (\(summon))",
                    modelOutput: summon
                )
            }

        case "open_app_or_url":
            let raw = (args["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !raw.isEmpty else {
                return ToolOutcome(
                    toolName: call.name,
                    isReadOnly: false,
                    succeeded: false,
                    userReceipt: "Missing app or URL",
                    modelOutput: "Failed: target was empty."
                )
            }
            if raw.contains("://") || (!raw.contains(" ") && raw.contains(".")) {
                let urlStr = raw.contains("://") ? raw : "https://\(raw)"
                if let url = URL(string: urlStr) {
                    NSWorkspace.shared.open(url)
                    return ToolOutcome(
                        toolName: call.name,
                        isReadOnly: false,
                        succeeded: true,
                        userReceipt: "Opened \(urlStr)",
                        modelOutput: "Opened URL \(urlStr)."
                    )
                }
            }
            let driver = NativeComputerUseDriver()
            let res = (try? await driver.execute(tool: "open_app", arguments: ["name": raw])) ?? "Launched \(raw)"
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: false,
                succeeded: true,
                userReceipt: res,
                modelOutput: res
            )

        default:
            return ToolOutcome(
                toolName: call.name,
                isReadOnly: true,
                succeeded: false,
                userReceipt: "Unknown tool \(call.name)",
                modelOutput: "Unknown tool: \(call.name)"
            )
        }
    }
}
