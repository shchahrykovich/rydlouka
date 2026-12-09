import Foundation

/// What one session did, when, and what each part of it cost.
public struct SessionDetail: Codable, Equatable, Sendable {
    public var id: String
    /// The main session first, then its subagents by start time.
    public var lanes: [Lane]
    public var turns: [Turn]
    public var costMicros: Int
    /// What made the model run, the most cost first.
    public var causes: [Cause]
    /// What to change to spend less, the most money first.
    public var tips: [Tip]

    public var startedAt: Date? { lanes.compactMap(\.startedAt).min() }
    public var endedAt: Date? { lanes.compactMap(\.endedAt).max() }

    /// One transcript file: the main session or one subagent.
    public struct Lane: Codable, Equatable, Sendable, Identifiable {
        public static let main = "main"

        /// `main`, or the subagent's id.
        public var id: String
        /// The lane whose tool call started this one.
        public var parent: String?
        public var name: String
        public var agentType: String?
        /// The model with the most calls.
        public var model: String?
        public var startedAt: Date?
        public var endedAt: Date?
        public var usage = TokenUsage()
        public var costMicros = 0
        public var events: [Event] = []
        /// The size of the context at each model call, split by what filled it.
        public var context: [ContextPoint] = []
        public var contextItems: [ContextItem] = []

        var toolUseID: String?
        var isMain: Bool { id == Self.main }
    }

    public struct Event: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case prompt, answer, tool, compact, error
            /// A message from another agent, such as the report of a background subagent.
            case report
        }

        public var kind: Kind
        public var start: Date
        public var end: Date
        /// The start of a prompt or an answer, or a short form of a tool's input.
        public var text: String?
        public var model: String?
        public var usage: TokenUsage?
        public var tool: String?
        var toolUseID: String?
        public var isError = false
        public var resultBytes: Int?
        /// The subagent a tool call started, or the sender of a report.
        public var agentID: String?
        /// The tokens this event added to the context, estimated.
        public var addedTokens: Int?
        /// The program a Bash command ran.
        public var program: String?
        public var error: String?
        /// An answer's own cost. For anything else: its part of the model call that came after it.
        public var costMicros = 0

        var contextTokens: Int { usage?.inputTotal ?? 0 }
    }

    /// What filled the context, in the four groups the Context page shows.
    public enum ContextGroup: String, Codable, Sendable, CaseIterable {
        /// System prompt, tool definitions, CLAUDE.md and the first prompt.
        case start
        case conversation
        case files
        case tools
    }

    public struct ContextPoint: Codable, Equatable, Sendable {
        public var at: Date
        /// Index into the lane's `events`: the answer of this call.
        public var event: Int
        /// Exact; the split into `groups` is estimated and adds up to it.
        public var total: Int
        /// In the order of `ContextGroup.allCases`.
        public var groups: [Int]
    }

    /// One thing in the context, and the model calls that read it.
    public struct ContextItem: Codable, Equatable, Sendable {
        /// Index into the lane's `events`; nil for the session start and for what cannot be told.
        public var event: Int?
        public var group: ContextGroup
        /// Indexes into the lane's `context`.
        public var firstCall: Int
        public var lastCall: Int
        public var tokens: Int
    }

    /// A prompt and everything up to the next one.
    public struct Turn: Codable, Equatable, Sendable {
        /// Index into the main lane's `events`; nil for what came before the first prompt.
        public var event: Int?
        public var prompt: String
        public var start: Date
        public var end: Date
        /// With the subagents started in this turn.
        public var costMicros = 0
        public var toolCalls = 0
        public var subagents: [String] = []
    }

    /// One thing that made the model run, and what those model calls cost.
    public struct Cause: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable, Comparable {
            case prompt, task, tool, compact, report, other

            public static func < (left: Kind, right: Kind) -> Bool { left.rawValue < right.rawValue }
        }

        public var kind: Kind
        public var name: String
        public var count = 0
        public var errors = 0
        public var costMicros = 0
        /// The part of `costMicros` that came after failed calls.
        public var errorCostMicros = 0
        /// The average context those model calls read.
        public var averageContext = 0
        /// Every call behind this cause, in time order.
        public var items: [CallCost] = []
    }

    public struct CallCost: Codable, Equatable, Sendable {
        /// Index into `lanes`.
        public var lane: Int
        /// Index into the lane's `events`.
        public var event: Int
        public var costMicros: Int
    }

    public struct Tip: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case manyCalls, errors, model, bigContext, bigResults, cacheRewrites, lateCompaction
        }

        public var kind: Kind
        public var title: String
        public var detail: String
        /// The cost the tip is about.
        public var costMicros: Int
        /// What the change could save, when it can be computed.
        public var savingMicros: Int?
    }
}

/// The full texts of one lane's events, for the Transcript page.
public struct EventText: Equatable, Sendable {
    /// Index into the lane's `events`.
    public var event: Int
    public var text: String?
    /// The answer had thinking. Its text is not in the transcript; its tokens are in the output.
    public var hasThinking = false
    public var input: String?
    public var output: String?
    public var outputIsCut = false
}
