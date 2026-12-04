import Foundation

/// Structured descriptor for a single Voice Flow Studio node so AI assistants and planners
/// know every available node kind, its category, inputs, outputs, and template format.
public struct VoiceFlowNodeSpec: Equatable, Sendable {
    public let kind: VoiceMacroStepKind
    public let category: String
    public let summary: String
    public let reads: String
    public let outputsToPrevious: String
    public let templateUsage: String
    public let exampleTemplate: String

    public init(
        kind: VoiceMacroStepKind,
        category: String,
        summary: String,
        reads: String,
        outputsToPrevious: String,
        templateUsage: String,
        exampleTemplate: String
    ) {
        self.kind = kind
        self.category = category
        self.summary = summary
        self.reads = reads
        self.outputsToPrevious = outputsToPrevious
        self.templateUsage = templateUsage
        self.exampleTemplate = exampleTemplate
    }
}

/// Single source of truth for Voice Flow Studio's Node Library documentation, shared by
/// the Flow Studio AI Assistant, Ask AI Workspace, and external/Ember integrations.
public enum VoiceFlowNodeCatalog {
    public static let templateVariables: [(token: String, description: String)] = [
        ("{{input}}", "Spoken trailing text after the trigger phrase"),
        ("{{previous}}", "Output produced by the immediately preceding node"),
        ("{{selection}}", "Highlighted text captured from the frontmost app"),
        ("{{clipboard}}", "Current macOS clipboard text"),
        ("{{window_context}}", "Frontmost app name, window title, and visible text"),
        ("{{date}}", "Current local timestamp (yyyy-MM-dd HH:mm)"),
    ]

    public static let allSpecs: [VoiceFlowNodeSpec] = [
        // Context & Capture
        VoiceFlowNodeSpec(
            kind: .captureSelectedText,
            category: "Context & Capture",
            summary: "Captures highlighted text from the frontmost macOS app.",
            reads: "Active selection in frontmost app",
            outputsToPrevious: "Selected text (also populates {{selection}})",
            templateUsage: "Unused (leave empty)",
            exampleTemplate: ""
        ),
        VoiceFlowNodeSpec(
            kind: .captureActiveWindowContext,
            category: "Context & Capture",
            summary: "Reads frontmost app name, window title, and visible window text.",
            reads: "Frontmost macOS window via Accessibility",
            outputsToPrevious: "Window context summary (also populates {{window_context}})",
            templateUsage: "Unused (leave empty)",
            exampleTemplate: ""
        ),
        VoiceFlowNodeSpec(
            kind: .captureClipboard,
            category: "Context & Capture",
            summary: "Reads current macOS clipboard text.",
            reads: "System pasteboard",
            outputsToPrevious: "Clipboard text (also populates {{clipboard}})",
            templateUsage: "Unused (leave empty)",
            exampleTemplate: ""
        ),
        VoiceFlowNodeSpec(
            kind: .captureScreenshot,
            category: "Context & Capture",
            summary: "Captures a live ScreenCaptureKit JPEG snapshot of the active display.",
            reads: "Active display screen pixels",
            outputsToPrevious: "Attaches image to downstream Ask AI / Extract Action Items / Computer-Use nodes",
            templateUsage: "Unused (leave empty)",
            exampleTemplate: ""
        ),
        VoiceFlowNodeSpec(
            kind: .stopActiveMeetingRecording,
            category: "Context & Capture",
            summary: "Stops an active Conversation / Meeting recording cleanly.",
            reads: "Active meeting recording session",
            outputsToPrevious: "Confirmation status text",
            templateUsage: "Unused (leave empty)",
            exampleTemplate: ""
        ),
        VoiceFlowNodeSpec(
            kind: .summarizeActiveMeeting,
            category: "Context & Capture",
            summary: "Summarizes the active or most recent meeting transcript into Key Decisions, Action Items, and Open Questions.",
            reads: "Latest meeting transcript segments",
            outputsToPrevious: "Structured Markdown meeting summary",
            templateUsage: "Unused (leave empty)",
            exampleTemplate: ""
        ),

        // AI & Transform
        VoiceFlowNodeSpec(
            kind: .askAI,
            category: "AI & Transform",
            summary: "Runs a general AI prompt using OmniCadence's Unified AI Engine (automatically includes any captured screenshot).",
            reads: "Rendered template (or {{previous}} if template is empty) + captured screenshots",
            outputsToPrevious: "Model's clean text response",
            templateUsage: "Full prompt template using {{input}}, {{previous}}, {{selection}}, {{clipboard}}, {{window_context}}, {{date}}",
            exampleTemplate: "Explain the root cause and fix concisely:\n{{previous}}\n\nWindow: {{window_context}}"
        ),
        VoiceFlowNodeSpec(
            kind: .rewriteWithTone,
            category: "AI & Transform",
            summary: "Rewrites {{previous}} (or {{selection}}/{{clipboard}}) into a specific tone or format.",
            reads: "{{previous}} text + tone/format instructions in template",
            outputsToPrevious: "Rewritten text only (no preamble)",
            templateUsage: "Tone or formatting instruction (e.g. 'Executive email', 'Concise Slack message', 'Bullet points')",
            exampleTemplate: "Rewrite as a crisp, friendly executive Slack message."
        ),
        VoiceFlowNodeSpec(
            kind: .translateText,
            category: "AI & Transform",
            summary: "Translates {{previous}} naturally into a target language.",
            reads: "{{previous}} text + target language in template",
            outputsToPrevious: "Translated text only",
            templateUsage: "Target language name (e.g. 'Spanish', 'Japanese', 'French'); blank uses default Translate language",
            exampleTemplate: "Spanish"
        ),
        VoiceFlowNodeSpec(
            kind: .extractActionItems,
            category: "AI & Transform",
            summary: "Extracts concrete tasks, owners, and due dates into a Markdown checklist (`- [ ] ...`).",
            reads: "Rendered template or {{previous}} + any captured screenshot",
            outputsToPrevious: "Markdown task checklist",
            templateUsage: "Usually '{{previous}}' or leave blank to use {{previous}} / screenshot",
            exampleTemplate: "{{previous}}"
        ),

        // Agents & Handoff
        VoiceFlowNodeSpec(
            kind: .sendToEmber,
            category: "Agents & Handoff",
            summary: "Sends a prompt or payload to auto-discovered local Ember.app or configured remote Ember agent.",
            reads: "Rendered template (or {{previous}})",
            outputsToPrevious: "Ember's response",
            templateUsage: "Message/briefing payload to send to Ember",
            exampleTemplate: "Briefing ({{date}}):\n{{previous}}"
        ),
        VoiceFlowNodeSpec(
            kind: .runCommandModeAction,
            category: "Agents & Handoff",
            summary: "Executes a natural-language macOS desktop command via OmniCadence's built-in Computer-Use Driver.",
            reads: "Rendered command instruction (or {{previous}}) + live Accessibility tree",
            outputsToPrevious: "Result of the desktop action",
            templateUsage: "Natural-language desktop instruction (e.g. 'Open Safari and go to github.com')",
            exampleTemplate: "{{input}}"
        ),
        VoiceFlowNodeSpec(
            kind: .openURLOrApp,
            category: "Agents & Handoff",
            summary: "Opens a URL in its default handler or launches/focuses a macOS app by name.",
            reads: "Rendered URL or macOS app name",
            outputsToPrevious: "Confirmation message",
            templateUsage: "App name (e.g. 'Slack', 'Notes', 'Safari') or URL (e.g. 'https://linear.app/new')",
            exampleTemplate: "Safari"
        ),

        // Outputs & Actions
        VoiceFlowNodeSpec(
            kind: .insertText,
            category: "Outputs & Actions",
            summary: "Types/pastes the rendered output directly at the active text cursor.",
            reads: "Rendered template (or {{previous}})",
            outputsToPrevious: "Passes {{previous}} through unchanged",
            templateUsage: "Text to insert (usually '{{previous}}')",
            exampleTemplate: "{{previous}}"
        ),
        VoiceFlowNodeSpec(
            kind: .copyToClipboard,
            category: "Outputs & Actions",
            summary: "Copies the rendered output to the macOS clipboard.",
            reads: "Rendered template (or {{previous}})",
            outputsToPrevious: "Updates {{clipboard}}; passes {{previous}} through",
            templateUsage: "Text to copy (usually '{{previous}}')",
            exampleTemplate: "{{previous}}"
        ),
        VoiceFlowNodeSpec(
            kind: .saveToNotes,
            category: "Outputs & Actions",
            summary: "Creates a timestamped Markdown document inside OmniCadence's built-in Editor Notes.",
            reads: "Rendered template (or {{previous}})",
            outputsToPrevious: "Saved note body",
            templateUsage: "Markdown note content (e.g. 'Summary ({{date}})\\n\\n{{previous}}')",
            exampleTemplate: "{{previous}}"
        ),
        VoiceFlowNodeSpec(
            kind: .speakSummary,
            category: "Outputs & Actions",
            summary: "Speaks the rendered text aloud using macOS speech synthesis.",
            reads: "Rendered template (or {{previous}})",
            outputsToPrevious: "Passes {{previous}} through",
            templateUsage: "Text to speak aloud (usually '{{previous}}')",
            exampleTemplate: "{{previous}}"
        ),
        VoiceFlowNodeSpec(
            kind: .runShellCommand,
            category: "Outputs & Actions",
            summary: "Runs a local zsh command and pipes trimmed stdout into {{previous}} (15s timeout).",
            reads: "Rendered shell command + env vars $OMNICADENCE_PREVIOUS, $OMNICADENCE_INPUT, $OMNICADENCE_SELECTION, $OMNICADENCE_CLIPBOARD",
            outputsToPrevious: "Trimmed stdout of the command",
            templateUsage: "Shell command; prefer env vars like \"$OMNICADENCE_PREVIOUS\" for safe quoting",
            exampleTemplate: "echo \"$OMNICADENCE_PREVIOUS\""
        ),
        VoiceFlowNodeSpec(
            kind: .sendNotification,
            category: "Outputs & Actions",
            summary: "Posts a native macOS banner notification and updates OmniCadence's status bar.",
            reads: "Rendered template (or {{previous}})",
            outputsToPrevious: "Passes {{previous}} through",
            templateUsage: "Notification message (usually '{{previous}}')",
            exampleTemplate: "{{previous}}"
        ),
    ]

    public static func spec(for kind: VoiceMacroStepKind) -> VoiceFlowNodeSpec? {
        allSpecs.first(where: { $0.kind == kind })
    }

    /// Compact, structured Node Library reference formatted for LLM system prompts.
    public static func promptCatalogSummary() -> String {
        var lines: [String] = ["VOICE FLOW STUDIO NODE LIBRARY (\(allSpecs.count) nodes):"]
        let grouped = Dictionary(grouping: allSpecs, by: \.category)
        for category in ["Context & Capture", "AI & Transform", "Agents & Handoff", "Outputs & Actions"] {
            guard let items = grouped[category], !items.isEmpty else { continue }
            lines.append("## \(category)")
            for item in items {
                let tplHint = item.templateUsage == "Unused (leave empty)" ? "template: none" : "template: \(item.templateUsage)"
                lines.append("- `\(item.kind.rawValue)` (\(item.kind.displayName)): \(item.summary) | outputs: \(item.outputsToPrevious) | \(tplHint)")
            }
        }
        lines.append("## Template Variables")
        for v in templateVariables {
            lines.append("- `\(v.token)`: \(v.description)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Identifies which OmniCadence AI surface is requesting tools so each surface exposes
/// the exact right capabilities without bloating unrelated prompts.
public enum OmniAIToolSurface: String, Equatable, Sendable {
    case askAIWorkspace
    case conversationChat
    case voiceFlowStudio
}

/// Canonical definition of an executable tool available to AI assistants inside OmniCadence.
public struct OmniAIToolDefinition: Equatable, Sendable {
    public let name: String
    public let description: String
    public let parametersSchema: String
    public let isReadOnly: Bool

    public init(name: String, description: String, parametersSchema: String, isReadOnly: Bool) {
        self.name = name
        self.description = description
        self.parametersSchema = parametersSchema
        self.isReadOnly = isReadOnly
    }
}

/// A parsed tool call requested by an LLM response.
public struct OmniAIToolCall: Equatable, @unchecked Sendable {
    public let name: String
    public let arguments: [String: Any]

    public init(name: String, arguments: [String: Any]) {
        self.name = name
        self.arguments = arguments
    }

    public static func == (lhs: OmniAIToolCall, rhs: OmniAIToolCall) -> Bool {
        guard lhs.name == rhs.name else { return false }
        let lData = try? JSONSerialization.data(withJSONObject: lhs.arguments, options: [.sortedKeys])
        let rData = try? JSONSerialization.data(withJSONObject: rhs.arguments, options: [.sortedKeys])
        return lData == rData
    }
}

/// Result of parsing an LLM response that may contain conversational prose and/or `omnitool` calls.
public struct OmniAIToolParseResult: Equatable, Sendable {
    public let cleanText: String
    public let calls: [OmniAIToolCall]

    public init(cleanText: String, calls: [OmniAIToolCall]) {
        self.cleanText = cleanText
        self.calls = calls
    }
}

/// Central registry of OmniCadence AI tools across surfaces + model-agnostic prompt builder & parser.
public enum OmniAIToolRegistry {
    public static let allAppTools: [OmniAIToolDefinition] = [
        OmniAIToolDefinition(
            name: "list_node_library",
            description: "Return the full Voice Flow Studio Node Library catalog (all 19 nodes, categories, templates, and variables).",
            parametersSchema: "{}",
            isReadOnly: true
        ),
        OmniAIToolDefinition(
            name: "list_voice_flows",
            description: "List all saved Voice Flows (name, triggers, enabled status, and step kinds).",
            parametersSchema: "{}",
            isReadOnly: true
        ),
        OmniAIToolDefinition(
            name: "create_voice_flow",
            description: "Create and save a new Voice Flow macro in OmniCadence using valid node kinds from the Node Library, and optionally open Voice Flow Studio to it.",
            parametersSchema: #"{"name": "Translate Selection", "triggers": ["translate selection"], "open_studio": true, "steps": [{"kind": "captureSelectedText", "template": ""}, {"kind": "translateText", "template": "Spanish"}, {"kind": "copyToClipboard", "template": "{{previous}}"}]}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "open_voice_flow_studio",
            description: "Open Voice Flow Studio window (optionally focused on a flow by name or ID).",
            parametersSchema: #"{"flow_name": "File a Bug"}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "create_note",
            description: "Create a new Markdown document inside OmniCadence's built-in Editor Notes.",
            parametersSchema: ###"{"title": "Sprint Plan", "body": "## Goals\n- Ship v2"}"###,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "copy_to_clipboard",
            description: "Copy text directly to the macOS clipboard.",
            parametersSchema: #"{"text": "Copied content"}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "list_recent_transcripts",
            description: "Read the user's most recent dictation transcripts for reference (default limit 8, max 20).",
            parametersSchema: #"{"limit": 8}"#,
            isReadOnly: true
        ),
        OmniAIToolDefinition(
            name: "add_dictionary_term",
            description: "Add a custom word, brand, or phrase to OmniCadence's Personal Dictionary so speech recognition spells it accurately.",
            parametersSchema: #"{"term": "OmniCadence", "aliases": ["omni cadence", "omnikadence"]}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "send_to_ember",
            description: "Send a message or task to the user's auto-discovered Ember assistant.",
            parametersSchema: #"{"message": "Summarize my open tasks"}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "open_app_or_url",
            description: "Open a URL in the default browser or launch/focus a macOS app by name.",
            parametersSchema: #"{"target": "https://example.com or Safari"}"#,
            isReadOnly: false
        ),
    ]

    public static let flowStudioTools: [OmniAIToolDefinition] = [
        OmniAIToolDefinition(
            name: "replace_flow",
            description: "Build or replace the entire flow on the canvas with a new name, spoken trigger phrases, and ordered list of nodes from the Node Library.",
            parametersSchema: #"{"name": "Flow Name", "triggers": ["phrase one", "phrase two"], "steps": [{"kind": "captureSelectedText", "template": ""}, {"kind": "rewriteWithTone", "template": "Concise bullet points"}, {"kind": "copyToClipboard", "template": "{{previous}}"}]}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "add_node",
            description: "Insert a single node from the Node Library at 1-based `index` (or at the end if omitted).",
            parametersSchema: #"{"kind": "captureScreenshot", "template": "", "index": 1}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "update_node",
            description: "Modify an existing node's `kind` and/or `template` by its 1-based `step_index`.",
            parametersSchema: #"{"step_index": 2, "kind": "askAI", "template": "Summarize: {{previous}}"}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "remove_node",
            description: "Remove an existing node by its 1-based `step_index`.",
            parametersSchema: #"{"step_index": 3}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "move_node",
            description: "Reorder an existing node from 1-based `from_index` to 1-based `to_index`.",
            parametersSchema: #"{"from_index": 3, "to_index": 1}"#,
            isReadOnly: false
        ),
        OmniAIToolDefinition(
            name: "set_flow_metadata",
            description: "Update the flow's title and/or spoken trigger phrases without changing its nodes.",
            parametersSchema: #"{"name": "New Name", "triggers": ["trigger phrase"]}"#,
            isReadOnly: false
        ),
    ]

    public static func tools(for surface: OmniAIToolSurface) -> [OmniAIToolDefinition] {
        switch surface {
        case .askAIWorkspace:
            return allAppTools
        case .conversationChat:
            let allowed: Set<String> = ["create_note", "copy_to_clipboard", "add_dictionary_term", "send_to_ember", "create_voice_flow"]
            return allAppTools.filter { allowed.contains($0.name) }
        case .voiceFlowStudio:
            return flowStudioTools
        }
    }

    /// Generates the tool-use system prompt addendum for Ask AI Workspace / Conversation Chat.
    public static func systemPromptAddendum(for surface: OmniAIToolSurface) -> String {
        let available = tools(for: surface)
        guard !available.isEmpty else { return "" }
        let toolLines = available.map { tool in
            "- `\(tool.name)`: \(tool.description) | args: \(tool.parametersSchema)"
        }.joined(separator: "\n")

        let nodeHint: String
        if surface == .askAIWorkspace {
            nodeHint = "\nIf the user asks to create a Voice Flow or asks about Voice Flow Studio nodes, valid node `kind` values are: "
                + VoiceMacroStepKind.libraryCases.map(\.rawValue).joined(separator: ", ")
                + ". Call `list_node_library` if you need detailed template/variable docs."
        } else {
            nodeHint = ""
        }

        return """

        OMNICADENCE APP TOOLS:
        You have real native tools inside OmniCadence. Only call a tool when the user explicitly asks you to perform an action or look up live OmniCadence data; for normal questions, answer directly in plain text with NO tool blocks.
        When you want to execute one or more tools, include a fenced ```omnitool block containing valid JSON:
        ```omnitool
        {"calls": [{"tool": "create_note", "arguments": {"title": "Notes", "body": "..."}}]}
        ```
        Available tools:
        \(toolLines)\(nodeHint)
        """
    }

    /// Generates the dedicated system prompt for Voice Flow Studio's AI Assistant, combining
    /// the full Node Library catalog with live canvas-editing tools.
    public static func voiceFlowStudioSystemPrompt() -> String {
        let toolLines = flowStudioTools.map { tool in
            "- `\(tool.name)`: \(tool.description) | args: \(tool.parametersSchema)"
        }.joined(separator: "\n")

        return """
        You are the Voice Flow Studio Architect inside OmniCadence on macOS.
        You know every node in the Node Library and can BOTH explain how to build flows AND directly edit/build the user's live flow canvas using tools.

        \(VoiceFlowNodeCatalog.promptCatalogSummary())

        FLOW CANVAS TOOLS:
        When the user asks you to build a flow, add/edit/remove/reorder nodes, or write/apply a prompt template, include a fenced ```omnitool JSON block with one or more tool calls (plus a brief 1–2 sentence human summary outside the block).
        If the user is only asking a question or asking how to use nodes, answer clearly in plain text without a tool block.

        ```omnitool
        {"calls": [{"tool": "replace_flow", "arguments": {"name": "...", "triggers": ["..."], "steps": [{"kind": "captureSelectedText", "template": ""}]}}]}
        ```

        Available Flow Studio tools:
        \(toolLines)

        Rules:
        - ONLY use valid `kind` raw values from the Node Library above (never invent unknown node kinds).
        - Order nodes logically: Context/Capture → AI/Transform → Agent/App → Output/Action.
        - When updating just the selected step's prompt template, use `update_node` with its 1-based `step_index`.
        - When building a brand-new flow or replacing the whole pipeline, use `replace_flow`.
        """
    }
}

/// Parses fenced ```omnitool JSON blocks (or pure JSON tool envelopes) out of LLM responses
/// while cleanly preserving surrounding prose for display to the user.
public enum OmniAIToolParser {
    public static func parse(_ response: String) -> OmniAIToolParseResult {
        var calls: [OmniAIToolCall] = []
        var remaining = response

        // 1. Extract all ```omnitool ... ``` fenced blocks
        let pattern = #"```omnitool\s*\n([\s\S]*?)```"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let ns = remaining as NSString
            let matches = regex.matches(in: remaining, range: NSRange(location: 0, length: ns.length))
            for match in matches {
                if match.numberOfRanges >= 2 {
                    let body = ns.substring(with: match.range(at: 1))
                    calls.append(contentsOf: decodeCalls(from: body))
                }
            }
            if !matches.isEmpty {
                remaining = regex.stringByReplacingMatches(
                    in: remaining,
                    range: NSRange(location: 0, length: ns.length),
                    withTemplate: ""
                )
            }
        }

        // 2. Fallback: if the model returned a raw ```json or bare JSON object with "calls" (no omnitool tag)
        if calls.isEmpty {
            let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
            var candidate = trimmed
            if candidate.hasPrefix("```") {
                if let firstNL = candidate.firstIndex(of: "\n") {
                    candidate = String(candidate[candidate.index(after: firstNL)...])
                }
                if let lastFence = candidate.range(of: "```", options: .backwards) {
                    candidate = String(candidate[..<lastFence.lowerBound])
                }
                candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let directCalls = decodeCalls(from: candidate)
            if !directCalls.isEmpty {
                calls = directCalls
                remaining = ""
            }
        }

        let cleanText = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        return OmniAIToolParseResult(cleanText: cleanText, calls: calls)
    }

    private static func decodeCalls(from jsonText: String) -> [OmniAIToolCall] {
        let trimmed = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        if let dict = root as? [String: Any] {
            if let arr = dict["calls"] as? [[String: Any]] {
                return arr.compactMap(decodeSingleCall)
            }
            if let arr = dict["tool_calls"] as? [[String: Any]] {
                return arr.compactMap(decodeSingleCall)
            }
            if let single = decodeSingleCall(dict) {
                return [single]
            }
        } else if let arr = root as? [[String: Any]] {
            return arr.compactMap(decodeSingleCall)
        }
        return []
    }

    private static func decodeSingleCall(_ item: [String: Any]) -> OmniAIToolCall? {
        guard let name = (item["tool"] as? String) ?? (item["name"] as? String),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let args = (item["arguments"] as? [String: Any])
            ?? (item["args"] as? [String: Any])
            ?? [:]
        return OmniAIToolCall(name: name.trimmingCharacters(in: .whitespacesAndNewlines), arguments: args)
    }
}
