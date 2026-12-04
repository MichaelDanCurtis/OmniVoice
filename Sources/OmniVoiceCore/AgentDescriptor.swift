import Foundation

public enum AgentStreamFormat: String, Codable, Equatable, Sendable {
    case plainText
}

public enum AgentInvocation: Equatable, Sendable {
    case args([String])    // "{prompt}" token replaced by the prompt argument
    case stdin([String])   // fixed args; prompt written to stdin
}

public enum AgentWarmTransport: String, Codable, Equatable, Sendable {
    /// Standard JSON-RPC 2.0 Agent Client Protocol over stdio (`initialize`, `session/new`, `session/prompt`).
    case acpStdio
    /// Claude Code persistent bidirectional NDJSON stdio pipe (`-p --input-format stream-json --output-format stream-json`).
    case claudeStreamJSON
}

public struct AgentDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let keywords: [String]
    public let binaryName: String          // resolved on PATH unless binaryPath set
    public let binaryPath: String?
    public let invocation: AgentInvocation
    public let streamFormat: AgentStreamFormat
    /// Arguments to launch this CLI as a persistent warm stdio worker
    /// (e.g. `["acp"]` / `["--acp"]` for ACP, or `["-p", "--input-format", "stream-json", ...]` for Claude),
    /// or `nil` if the CLI only supports one-shot runs.
    public let acpArgs: [String]?
    /// Ordered substrings/IDs preferred when selecting a low-latency model on a warm
    /// cleanup session (via `session/set_model` for ACP or `--model` for Claude stream-json).
    public let acpFastModelPreference: [String]
    /// Protocol used by `ACPAgentPool` to manage persistent warm workers for this agent.
    public let warmTransport: AgentWarmTransport?

    public var primaryKeyword: String {
        keywords.first ?? id.lowercased()
    }

    /// True when this agent can run inside `ACPAgentPool` as a persistent warm worker
    /// (either native JSON-RPC 2.0 ACP or Claude Code bidirectional `stream-json`).
    public var supportsACP: Bool {
        warmTransport != nil && acpArgs != nil
    }

    public init(id: String, displayName: String, keywords: [String],
                binaryName: String, binaryPath: String? = nil,
                invocation: AgentInvocation, streamFormat: AgentStreamFormat,
                acpArgs: [String]? = nil,
                acpFastModelPreference: [String] = [],
                warmTransport: AgentWarmTransport? = nil) {
        self.id = id; self.displayName = displayName; self.keywords = keywords
        self.binaryName = binaryName; self.binaryPath = binaryPath
        self.invocation = invocation; self.streamFormat = streamFormat
        self.acpArgs = acpArgs
        self.acpFastModelPreference = acpFastModelPreference
        self.warmTransport = warmTransport ?? (acpArgs != nil ? .acpStdio : nil)
    }

    public func withBinaryPath(_ path: String) -> AgentDescriptor {
        AgentDescriptor(
            id: id,
            displayName: displayName,
            keywords: keywords,
            binaryName: binaryName,
            binaryPath: path,
            invocation: invocation,
            streamFormat: streamFormat,
            acpArgs: acpArgs,
            acpFastModelPreference: acpFastModelPreference,
            warmTransport: warmTransport
        )
    }

    public func render(prompt: String) -> (args: [String], stdin: String?) {
        switch invocation {
        case .args(let template):
            return (template.map { $0 == "{prompt}" ? prompt : $0 }, nil)
        case .stdin(let args):
            return (args, prompt)
        }
    }
}

public struct DiscoveredAgent: Identifiable, Equatable, Sendable {
    public let descriptor: AgentDescriptor
    public let resolvedPath: String

    public var id: String { descriptor.id }
    public var displayName: String { descriptor.displayName }
    public var primaryKeyword: String { descriptor.primaryKeyword }

    public init(descriptor: AgentDescriptor, resolvedPath: String) {
        self.descriptor = descriptor.withBinaryPath(resolvedPath)
        self.resolvedPath = resolvedPath
    }
}

public struct AgentConfiguration: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var keyword: String
    public var binaryPath: String
    public var argsTemplate: [String]   // contains "{prompt}" unless usesStdin
    public var usesStdin: Bool
    public var streamFormat: AgentStreamFormat

    public init(id: String, displayName: String, keyword: String, binaryPath: String,
                argsTemplate: [String] = ["{prompt}"], usesStdin: Bool = false,
                streamFormat: AgentStreamFormat = .plainText) {
        self.id = id; self.displayName = displayName; self.keyword = keyword
        self.binaryPath = binaryPath; self.argsTemplate = argsTemplate
        self.usesStdin = usesStdin; self.streamFormat = streamFormat
    }

    public func descriptor() -> AgentDescriptor {
        AgentDescriptor(
            id: id, displayName: displayName, keywords: [keyword.lowercased()],
            binaryName: (binaryPath as NSString).lastPathComponent, binaryPath: binaryPath,
            invocation: usesStdin ? .stdin(argsTemplate) : .args(argsTemplate),
            streamFormat: streamFormat
        )
    }
}
