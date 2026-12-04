import Foundation

/// Color-coded signal type carried along wires between modular pipeline nodes.
public enum PipelinePortKind: String, Codable, CaseIterable, Sendable {
    case audio
    case image
    case memory
    case text
    case condition
    case speech
    case tool

    public var displayName: String {
        switch self {
        case .audio: "Audio (16 kHz)"
        case .image: "Vision Frame"
        case .memory: "Memory (FTS5)"
        case .text: "Text"
        case .condition: "Logic Branch"
        case .speech: "Speech (24 kHz)"
        case .tool: "Tool Call"
        }
    }

    public var accentHex: String {
        switch self {
        case .audio: "#38BDF8"
        case .image: "#EC4899"
        case .memory: "#A855F7"
        case .text: "#22C55E"
        case .condition: "#F59E0B"
        case .speech: "#14B8A6"
        case .tool: "#F97316"
        }
    }
}

public enum PipelineNodeCategory: String, Codable, CaseIterable, Sendable {
    case input
    case memory
    case logic
    case compute
    case output

    public var title: String {
        switch self {
        case .input: "Inputs"
        case .memory: "Memories"
        case .logic: "Logic & Routing"
        case .compute: "Brains & Transforms"
        case .output: "Outputs"
        }
    }
}

public enum PipelineModuleKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case earsAudioIn
    case eyesVisionIn
    case memoryRecall
    case memorySave
    case logicBranch
    case complexityGate
    case translatorNode
    case tier1Lfm3
    case tier2Frontier
    case pasteOutput
    case mouthTTS

    public var id: String { rawValue }

    public var category: PipelineNodeCategory {
        switch self {
        case .earsAudioIn, .eyesVisionIn: .input
        case .memoryRecall, .memorySave: .memory
        case .logicBranch, .complexityGate: .logic
        case .translatorNode, .tier1Lfm3, .tier2Frontier: .compute
        case .pasteOutput, .mouthTTS: .output
        }
    }

    public var defaultTitle: String {
        switch self {
        case .earsAudioIn: "Ears · Mic In"
        case .eyesVisionIn: "Eyes · Screen/Image"
        case .memoryRecall: "Memory Recall"
        case .memorySave: "Save Memory"
        case .logicBranch: "Logic Router"
        case .complexityGate: "Complexity Gate"
        case .translatorNode: "Translator"
        case .tier1Lfm3: "Tier 1 · LFM3 ONNX"
        case .tier2Frontier: "Tier 2 · Frontier ACP"
        case .pasteOutput: "Paste to App"
        case .mouthTTS: "Mouth · 24 kHz TTS"
        }
    }

    public var systemImage: String {
        switch self {
        case .earsAudioIn: "ear.fill"
        case .eyesVisionIn: "eye.fill"
        case .memoryRecall: "brain.head.profile"
        case .memorySave: "square.and.arrow.down.fill"
        case .logicBranch: "arrow.triangle.branch"
        case .complexityGate: "gauge.with.dots.needle.67percent"
        case .translatorNode: "globe"
        case .tier1Lfm3: "cpu.fill"
        case .tier2Frontier: "sparkles"
        case .pasteOutput: "doc.on.clipboard.fill"
        case .mouthTTS: "waveform.and.mic"
        }
    }

    public var accentHex: String {
        switch self {
        case .earsAudioIn: "#38BDF8"
        case .eyesVisionIn: "#EC4899"
        case .memoryRecall, .memorySave: "#A855F7"
        case .logicBranch, .complexityGate: "#F59E0B"
        case .translatorNode: "#10B981"
        case .tier1Lfm3: "#0EA5E9"
        case .tier2Frontier: "#F97316"
        case .pasteOutput: "#22C55E"
        case .mouthTTS: "#14B8A6"
        }
    }

    public var inputPorts: [PipelinePortKind] {
        switch self {
        case .earsAudioIn, .eyesVisionIn: []
        case .memoryRecall, .memorySave: [.text]
        case .logicBranch: [.text]
        case .complexityGate: [.text, .memory, .image]
        case .translatorNode: [.text, .condition]
        case .tier1Lfm3: [.text, .audio, .image, .memory, .condition]
        case .tier2Frontier: [.text, .image, .memory, .condition]
        case .pasteOutput: [.text]
        case .mouthTTS: [.text, .speech]
        }
    }

    public var outputPorts: [PipelinePortKind] {
        switch self {
        case .earsAudioIn: [.text, .audio]
        case .eyesVisionIn: [.image]
        case .memoryRecall, .memorySave: [.memory, .text]
        case .logicBranch: [.condition, .text]
        case .complexityGate: [.condition, .text]
        case .translatorNode: [.text, .speech]
        case .tier1Lfm3: [.text, .speech]
        case .tier2Frontier: [.text, .tool]
        case .pasteOutput, .mouthTTS: []
        }
    }

    public var defaultSubtitle: String {
        switch self {
        case .earsAudioIn: "16 kHz mic + active app"
        case .eyesVisionIn: "Lazy vision_encoder_q8"
        case .memoryRecall: "SQLite FTS5 BM25 recall"
        case .memorySave: "Persist fact to SQLite"
        case .logicBranch: "Match phrase / regex"
        case .complexityGate: "Score < 0.45 vs ≥ 0.45"
        case .translatorNode: "Translate payload"
        case .tier1Lfm3: "On-device Q4 + TTS"
        case .tier2Frontier: "Claude / Codex / Gemini"
        case .pasteOutput: "Insert into focused window"
        case .mouthTTS: "Speak reply at 24 kHz"
        }
    }
}

public struct PipelinePoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct PipelineNodeConfig: Codable, Equatable, Sendable {
    /// Pipe-separated (`|`) case-insensitive trigger phrases or prefixes for `.logicBranch`.
    public var matchPattern: String
    /// Strips the matched trigger prefix from the forwarded text payload.
    public var stripTriggerPrefix: Bool
    /// Target language name for `.translatorNode` (e.g. "Spanish", "French", "Japanese").
    public var targetLanguage: String
    /// Complexity escalation threshold (0.0...1.0) for `.complexityGate`.
    public var complexityThreshold: Double
    /// Optional agent override ID for `.tier2Frontier` (empty = active preference).
    public var agentID: String
    /// Whether `.mouthTTS` prefers on-device 24 kHz LFM3 synthesis.
    public var preferNeuralVoice: Bool

    public init(
        matchPattern: String = "",
        stripTriggerPrefix: Bool = true,
        targetLanguage: String = "Spanish",
        complexityThreshold: Double = 0.45,
        agentID: String = "",
        preferNeuralVoice: Bool = true
    ) {
        self.matchPattern = matchPattern
        self.stripTriggerPrefix = stripTriggerPrefix
        self.targetLanguage = targetLanguage
        self.complexityThreshold = complexityThreshold
        self.agentID = agentID
        self.preferNeuralVoice = preferNeuralVoice
    }
}

public struct PipelineNode: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var kind: PipelineModuleKind
    public var title: String
    public var subtitle: String
    public var position: PipelinePoint
    public var enabled: Bool
    public var config: PipelineNodeConfig

    public init(
        id: String = UUID().uuidString,
        kind: PipelineModuleKind,
        title: String? = nil,
        subtitle: String? = nil,
        position: PipelinePoint,
        enabled: Bool = true,
        config: PipelineNodeConfig = PipelineNodeConfig()
    ) {
        self.id = id
        self.kind = kind
        self.title = title ?? kind.defaultTitle
        self.subtitle = subtitle ?? kind.defaultSubtitle
        self.position = position
        self.enabled = enabled
        self.config = config
    }
}

public struct PipelineEdge: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let sourceNodeID: String
    public var sourcePort: PipelinePortKind
    public let targetNodeID: String
    public var targetPort: PipelinePortKind
    /// Optional edge condition/label such as `"Match"`, `"Else"`, `"Simple"`, `"Escalate"`.
    public var label: String?

    public init(
        id: String = UUID().uuidString,
        sourceNodeID: String,
        sourcePort: PipelinePortKind,
        targetNodeID: String,
        targetPort: PipelinePortKind,
        label: String? = nil
    ) {
        self.id = id
        self.sourceNodeID = sourceNodeID
        self.sourcePort = sourcePort
        self.targetNodeID = targetNodeID
        self.targetPort = targetPort
        self.label = label
    }
}

public struct ModularSystemGraph: Codable, Equatable, Sendable {
    public var name: String
    public var nodes: [PipelineNode]
    public var edges: [PipelineEdge]

    public init(name: String, nodes: [PipelineNode], edges: [PipelineEdge]) {
        self.name = name
        self.nodes = nodes
        self.edges = edges
    }

    public static let defaultCopilotGraph = ModularSystemGraph(
        name: "OmniCopilot Flow",
        nodes: [
            PipelineNode(
                id: "ears",
                kind: .earsAudioIn,
                title: "Ears · Mic / Prompt",
                subtitle: "16 kHz audio or text",
                position: PipelinePoint(x: 40, y: 190)
            ),
            PipelineNode(
                id: "eyes",
                kind: .eyesVisionIn,
                title: "Eyes · Vision",
                subtitle: "Lazy screenshot / image",
                position: PipelinePoint(x: 40, y: 345)
            ),
            PipelineNode(
                id: "mem-recall",
                kind: .memoryRecall,
                title: "Memories · Recall",
                subtitle: "SQLite FTS5 lookup",
                position: PipelinePoint(x: 290, y: 345)
            ),
            PipelineNode(
                id: "logic-spanish",
                kind: .logicBranch,
                title: "Logic · Say in Spanish",
                subtitle: "Matches \"say this in spanish\"",
                position: PipelinePoint(x: 290, y: 40),
                config: PipelineNodeConfig(
                    matchPattern: "say this in spanish|say in spanish|in spanish|translate to spanish|translate this to spanish|dilo en español",
                    stripTriggerPrefix: true
                )
            ),
            PipelineNode(
                id: "logic-remember",
                kind: .logicBranch,
                title: "Logic · Remember Fact",
                subtitle: "Matches \"remember that ...\"",
                position: PipelinePoint(x: 290, y: 190),
                config: PipelineNodeConfig(
                    matchPattern: "remember that|remember this|remember my|don't forget that",
                    stripTriggerPrefix: true
                )
            ),
            PipelineNode(
                id: "gate-complexity",
                kind: .complexityGate,
                title: "Complexity Gate",
                subtitle: "Score < 0.45 vs ≥ 0.45",
                position: PipelinePoint(x: 560, y: 330),
                config: PipelineNodeConfig(complexityThreshold: 0.45)
            ),
            PipelineNode(
                id: "translate-es",
                kind: .translatorNode,
                title: "Translator · Spanish",
                subtitle: "Translate payload → ES",
                position: PipelinePoint(x: 560, y: 40),
                config: PipelineNodeConfig(targetLanguage: "Spanish")
            ),
            PipelineNode(
                id: "mem-save",
                kind: .memorySave,
                title: "Save Memory",
                subtitle: "Write fact to SQLite",
                position: PipelinePoint(x: 560, y: 185)
            ),
            PipelineNode(
                id: "tier1-lfm3",
                kind: .tier1Lfm3,
                title: "Tier 1 · LFM3 ONNX",
                subtitle: "Fast on-device answer",
                position: PipelinePoint(x: 840, y: 245)
            ),
            PipelineNode(
                id: "tier2-frontier",
                kind: .tier2Frontier,
                title: "Tier 2 · Frontier ACP",
                subtitle: "Claude / Codex / Gemini",
                position: PipelinePoint(x: 840, y: 395)
            ),
            PipelineNode(
                id: "out-paste",
                kind: .pasteOutput,
                title: "Paste to App",
                subtitle: "Insert into active app",
                position: PipelinePoint(x: 1120, y: 65)
            ),
            PipelineNode(
                id: "out-mouth",
                kind: .mouthTTS,
                title: "Mouth · 24 kHz TTS",
                subtitle: "Speak reply aloud",
                position: PipelinePoint(x: 1120, y: 255),
                config: PipelineNodeConfig(preferNeuralVoice: true)
            ),
        ],
        edges: [
            PipelineEdge(id: "e-ears-spanish", sourceNodeID: "ears", sourcePort: .text, targetNodeID: "logic-spanish", targetPort: .text, label: "Inspect"),
            PipelineEdge(id: "e-ears-remember", sourceNodeID: "ears", sourcePort: .text, targetNodeID: "logic-remember", targetPort: .text, label: "Inspect"),
            PipelineEdge(id: "e-ears-recall", sourceNodeID: "ears", sourcePort: .text, targetNodeID: "mem-recall", targetPort: .text, label: "Query"),
            PipelineEdge(id: "e-ears-gate", sourceNodeID: "ears", sourcePort: .text, targetNodeID: "gate-complexity", targetPort: .text, label: "Route"),
            PipelineEdge(id: "e-eyes-gate", sourceNodeID: "eyes", sourcePort: .image, targetNodeID: "gate-complexity", targetPort: .image, label: "Vision"),
            PipelineEdge(id: "e-recall-gate", sourceNodeID: "mem-recall", sourcePort: .memory, targetNodeID: "gate-complexity", targetPort: .memory, label: "Facts"),
            PipelineEdge(id: "e-spanish-trans", sourceNodeID: "logic-spanish", sourcePort: .condition, targetNodeID: "translate-es", targetPort: .condition, label: "Match"),
            PipelineEdge(id: "e-remember-save", sourceNodeID: "logic-remember", sourcePort: .condition, targetNodeID: "mem-save", targetPort: .text, label: "Match"),
            PipelineEdge(id: "e-trans-paste", sourceNodeID: "translate-es", sourcePort: .text, targetNodeID: "out-paste", targetPort: .text, label: "Translated"),
            PipelineEdge(id: "e-trans-mouth", sourceNodeID: "translate-es", sourcePort: .speech, targetNodeID: "out-mouth", targetPort: .speech, label: "Speak ES"),
            PipelineEdge(id: "e-save-mouth", sourceNodeID: "mem-save", sourcePort: .text, targetNodeID: "out-mouth", targetPort: .text, label: "Confirm"),
            PipelineEdge(id: "e-gate-tier1", sourceNodeID: "gate-complexity", sourcePort: .condition, targetNodeID: "tier1-lfm3", targetPort: .condition, label: "Simple"),
            PipelineEdge(id: "e-gate-tier2", sourceNodeID: "gate-complexity", sourcePort: .text, targetNodeID: "tier2-frontier", targetPort: .text, label: "Escalate"),
            PipelineEdge(id: "e-tier1-mouth", sourceNodeID: "tier1-lfm3", sourcePort: .speech, targetNodeID: "out-mouth", targetPort: .speech, label: "Speak"),
            PipelineEdge(id: "e-tier2-paste", sourceNodeID: "tier2-frontier", sourcePort: .text, targetNodeID: "out-paste", targetPort: .text, label: "Result"),
        ]
    )
}

public enum ModularRouteAction: String, Equatable, Sendable {
    case translate
    case saveMemory
    case tier1Local
    case tier2Escalate
}

public struct ModularExecutionPlan: Equatable, Sendable {
    public let action: ModularRouteAction
    public let payloadText: String
    public let targetLanguage: String?
    public let matchedRuleName: String?
    public let complexityScore: Double
    public let useMemories: Bool
    public let useVision: Bool
    public let sendToPaste: Bool
    public let sendToMouth: Bool
    public let tier2AgentOverride: String?
    public let traversedNodeIDs: [String]
    public let traversedEdgeIDs: [String]
}

/// Deterministic evaluator that walks an editable ``ModularSystemGraph`` to decide which branch,
/// logic router, transform (e.g. Translator), and output nodes execute for a given utterance.
public enum ModularGraphEvaluator {
    public static func evaluate(
        text: String,
        hasImage: Bool = false,
        graph: ModularSystemGraph
    ) -> ModularExecutionPlan {
        let enabledNodes = Dictionary(uniqueKeysWithValues: graph.nodes.filter(\.enabled).map { ($0.id, $0) })
        let enabledEdges = graph.edges.filter {
            enabledNodes[$0.sourceNodeID] != nil && enabledNodes[$0.targetNodeID] != nil
        }
        var outgoingBySource: [String: [PipelineEdge]] = [:]
        outgoingBySource.reserveCapacity(enabledNodes.count)
        var incomingTargets = Set<String>()
        for edge in enabledEdges {
            outgoingBySource[edge.sourceNodeID, default: []].append(edge)
            incomingTargets.insert(edge.targetNodeID)
        }

        let earsNode = graph.nodes.first(where: { $0.enabled && $0.kind == .earsAudioIn })
        let earsID = earsNode?.id

        // Active Context helpers (Eyes + Memory Recall wired toward routing)
        let recallEdges = enabledEdges.filter { edge in
            enabledNodes[edge.targetNodeID]?.kind == .memoryRecall || enabledNodes[edge.sourceNodeID]?.kind == .memoryRecall
        }
        let useMemories = graph.nodes.contains(where: { $0.enabled && $0.kind == .memoryRecall })
            && !recallEdges.isEmpty
        let visionNodes = graph.nodes.filter { $0.enabled && $0.kind == .eyesVisionIn }
        let visionEdges = enabledEdges.filter { edge in
            visionNodes.contains(where: { $0.id == edge.sourceNodeID })
        }
        let useVision = !visionEdges.isEmpty

        var traversedNodes: [String] = []
        var traversedEdges: [String] = []
        if let earsID { traversedNodes.append(earsID) }
        if hasImage && useVision {
            for edge in visionEdges {
                traversedNodes.append(edge.sourceNodeID)
                traversedEdges.append(edge.id)
            }
        }
        if useMemories {
            for edge in recallEdges where enabledNodes[edge.targetNodeID]?.kind == .memoryRecall {
                traversedEdges.append(edge.id)
                traversedNodes.append(edge.targetNodeID)
            }
        }

        // 1. Evaluate all enabled Logic Router nodes reachable from Ears (or standalone enabled logic nodes).
        let earsOutgoing = earsID.flatMap { outgoingBySource[$0] } ?? []
        let logicNodes: [PipelineNode] = graph.nodes.filter { node in
            guard node.enabled && node.kind == .logicBranch else { return false }
            if earsID != nil {
                let isWiredFromEars = earsOutgoing.contains { $0.targetNodeID == node.id }
                let hasIncomingEdge = incomingTargets.contains(node.id)
                return isWiredFromEars || !hasIncomingEdge
            }
            return true
        }

        for logicNode in logicNodes {
            if let strippedPayload = matchLogicPattern(logicNode.config.matchPattern, against: text, stripPrefix: logicNode.config.stripTriggerPrefix) {
                if let edgeFromEars = earsOutgoing.first(where: { $0.targetNodeID == logicNode.id }) {
                    traversedEdges.append(edgeFromEars.id)
                }
                traversedNodes.append(logicNode.id)

                let outgoing = outgoingBySource[logicNode.id] ?? []
                // Walk downstream from the matched Logic node to Translator / MemorySave / Tier1 / Tier2 / Outputs
                var downstreamNodes: [String] = []
                var downstreamEdges: [String] = []
                var queue: [String] = outgoing.map {
                    downstreamEdges.append($0.id)
                    return $0.targetNodeID
                }
                var queueHead = 0
                var visited = Set<String>([logicNode.id])
                var matchedTranslator: PipelineNode?
                var matchedMemorySave = false
                var matchedTier2: PipelineNode?
                var wantsPaste = false
                var wantsMouth = false

                while queueHead < queue.count {
                    let nid = queue[queueHead]
                    queueHead += 1
                    guard visited.insert(nid).inserted, let node = enabledNodes[nid] else { continue }
                    downstreamNodes.append(nid)
                    switch node.kind {
                    case .translatorNode:
                        matchedTranslator = node
                    case .memorySave:
                        matchedMemorySave = true
                    case .tier2Frontier:
                        matchedTier2 = node
                    case .pasteOutput:
                        wantsPaste = true
                    case .mouthTTS:
                        wantsMouth = true
                    default:
                        break
                    }
                    if let nextEdges = outgoingBySource[nid] {
                        for nextEdge in nextEdges {
                            downstreamEdges.append(nextEdge.id)
                            queue.append(nextEdge.targetNodeID)
                        }
                    }
                }

                traversedNodes.append(contentsOf: downstreamNodes)
                traversedEdges.append(contentsOf: downstreamEdges)

                if let translator = matchedTranslator {
                    return ModularExecutionPlan(
                        action: .translate,
                        payloadText: strippedPayload,
                        targetLanguage: translator.config.targetLanguage.isEmpty ? "Spanish" : translator.config.targetLanguage,
                        matchedRuleName: logicNode.title,
                        complexityScore: 0.15,
                        useMemories: useMemories,
                        useVision: useVision,
                        sendToPaste: wantsPaste,
                        sendToMouth: wantsMouth,
                        tier2AgentOverride: nil,
                        traversedNodeIDs: uniquePreservingOrder(traversedNodes),
                        traversedEdgeIDs: uniquePreservingOrder(traversedEdges)
                    )
                }

                if matchedMemorySave {
                    return ModularExecutionPlan(
                        action: .saveMemory,
                        payloadText: strippedPayload,
                        targetLanguage: nil,
                        matchedRuleName: logicNode.title,
                        complexityScore: 0.10,
                        useMemories: true,
                        useVision: useVision,
                        sendToPaste: wantsPaste,
                        sendToMouth: wantsMouth,
                        tier2AgentOverride: nil,
                        traversedNodeIDs: uniquePreservingOrder(traversedNodes),
                        traversedEdgeIDs: uniquePreservingOrder(traversedEdges)
                    )
                }

                if let tier2 = matchedTier2 {
                    let override = tier2.config.agentID.trimmingCharacters(in: .whitespacesAndNewlines)
                    return ModularExecutionPlan(
                        action: .tier2Escalate,
                        payloadText: strippedPayload,
                        targetLanguage: nil,
                        matchedRuleName: logicNode.title,
                        complexityScore: 0.85,
                        useMemories: useMemories,
                        useVision: useVision,
                        sendToPaste: wantsPaste,
                        sendToMouth: wantsMouth,
                        tier2AgentOverride: override.isEmpty ? nil : override,
                        traversedNodeIDs: uniquePreservingOrder(traversedNodes),
                        traversedEdgeIDs: uniquePreservingOrder(traversedEdges)
                    )
                }
            }
        }

        // 2. Otherwise evaluate Complexity Gate -> Tier 1 (Local) vs Tier 2 (Escalate)
        let score = estimateComplexityScore(text: text, hasImage: hasImage)
        let gateNode = graph.nodes.first(where: { $0.enabled && $0.kind == .complexityGate })
        let threshold = gateNode?.config.complexityThreshold ?? 0.45
        if let gateNode {
            if let earsID, let e = enabledEdges.first(where: { $0.sourceNodeID == earsID && $0.targetNodeID == gateNode.id }) {
                traversedEdges.append(e.id)
            }
            for e in recallEdges where e.targetNodeID == gateNode.id {
                traversedEdges.append(e.id)
            }
            traversedNodes.append(gateNode.id)
        }

        let shouldEscalate = score >= threshold
        let preferredBrainKind: PipelineModuleKind = shouldEscalate ? .tier2Frontier : .tier1Lfm3
        let brainNode = graph.nodes.first(where: { $0.enabled && $0.kind == preferredBrainKind })
            ?? graph.nodes.first(where: { $0.enabled && ($0.kind == .tier1Lfm3 || $0.kind == .tier2Frontier) })

        var wantsPaste = false
        var wantsMouth = false
        var tier2Override: String?
        if let brain = brainNode {
            if let gateNode, let e = enabledEdges.first(where: { $0.sourceNodeID == gateNode.id && $0.targetNodeID == brain.id }) {
                traversedEdges.append(e.id)
            }
            traversedNodes.append(brain.id)
            if brain.kind == .tier2Frontier {
                let rawID = brain.config.agentID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawID.isEmpty { tier2Override = rawID }
            }
            for outEdge in outgoingBySource[brain.id] ?? [] {
                traversedEdges.append(outEdge.id)
                if let outNode = enabledNodes[outEdge.targetNodeID] {
                    traversedNodes.append(outNode.id)
                    if outNode.kind == .pasteOutput { wantsPaste = true }
                    if outNode.kind == .mouthTTS { wantsMouth = true }
                }
            }
        }

        return ModularExecutionPlan(
            action: (brainNode?.kind == .tier2Frontier || shouldEscalate) ? .tier2Escalate : .tier1Local,
            payloadText: text.trimmingCharacters(in: .whitespacesAndNewlines),
            targetLanguage: nil,
            matchedRuleName: nil,
            complexityScore: score,
            useMemories: useMemories,
            useVision: useVision,
            sendToPaste: wantsPaste,
            sendToMouth: wantsMouth,
            tier2AgentOverride: tier2Override,
            traversedNodeIDs: uniquePreservingOrder(traversedNodes),
            traversedEdgeIDs: uniquePreservingOrder(traversedEdges)
        )
    }

    private static let punctuationTrimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,.-"))
    private static let agentMarkers = [
        "ask claude", "use claude", "tell claude", "ask codex", "use codex",
        "ask gemini", "use gemini", "ask ember", "hey ember", "deep think",
    ]
    private static let complexCues = [
        "refactor", "debug", "stack trace", "compile error", "architecture",
        "algorithm", "optimize", "implement", "write a function", "analyze",
        "compare", "tradeoff", "sql", "rust", "swift", "typescript", "python",
        "docker", "kubernetes", "git ", "pull request", "why does my",
    ]

    public static func matchLogicPattern(
        _ rawPattern: String,
        against input: String,
        stripPrefix: Bool
    ) -> String? {
        let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else { return nil }

        let variants = rawPattern
            .split(whereSeparator: { $0 == "|" || $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }

        for phrase in variants {
            if let anchored = trimmedInput.range(of: phrase, options: [.caseInsensitive, .anchored]) {
                if !stripPrefix { return trimmedInput }
                let after = String(trimmedInput[anchored.upperBound...])
                    .trimmingCharacters(in: punctuationTrimSet)
                return after.isEmpty ? nil : after
            }
            // Also allow polite openers like "please say this in spanish ..." or "could you ..."
            if let range = trimmedInput.range(of: phrase, options: [.caseInsensitive]) {
                if !stripPrefix { return trimmedInput }
                let after = String(trimmedInput[range.upperBound...])
                    .trimmingCharacters(in: punctuationTrimSet)
                if !after.isEmpty {
                    return after
                }
                let before = String(trimmedInput[..<range.lowerBound])
                    .trimmingCharacters(in: punctuationTrimSet)
                if !before.isEmpty {
                    return before
                }
            }
        }
        return nil
    }

    public static func estimateComplexityScore(text: String, hasImage: Bool) -> Double {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return hasImage ? 0.30 : 0.05 }

        if agentMarkers.contains(where: { lower.contains($0) }) {
            return 0.95
        }

        var score = hasImage ? 0.25 : 0.0
        var hits = 0
        for cue in complexCues where lower.contains(cue) {
            hits += 1
        }
        if hits > 0 {
            score += min(0.65, 0.35 + Double(hits - 1) * 0.15)
        }
        let words = lower.split(whereSeparator: \.isWhitespace).count
        if words >= 24 {
            score += 0.25
        } else if words >= 14 {
            score += 0.10
        }
        return min(1.0, max(0.0, score))
    }

    private static func uniquePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
