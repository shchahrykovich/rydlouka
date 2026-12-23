import Foundation

/// Token counts of model calls. Claude Code writes one answer as several lines, each with the full usage, so a
/// reader counts an answer once.
public struct TokenUsage: Codable, Equatable, Sendable {
    /// Input the model read new, not from the cache.
    public var input = 0
    public var cacheWrite = 0
    /// The part of `cacheWrite` with the one-hour lifetime, which costs more than the five-minute one.
    public var cacheWrite1h = 0
    public var cacheRead = 0
    public var output = 0
    /// Calls to the model.
    public var requests = 0

    public init(input: Int = 0, cacheWrite: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0, output: Int = 0, requests: Int = 0) {
        self.input = input
        self.cacheWrite = cacheWrite
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
        self.output = output
        self.requests = requests
    }

    public var total: Int { inputTotal + output }
    public var inputTotal: Int { input + cacheWrite + cacheRead }

    /// The part of the input that came from the cache, 0 to 1.
    public var cachedPart: Double { inputTotal == 0 ? 0 : Double(cacheRead) / Double(inputTotal) }

    static func += (left: inout TokenUsage, right: TokenUsage) {
        left.input += right.input
        left.cacheWrite += right.cacheWrite
        left.cacheWrite1h += right.cacheWrite1h
        left.cacheRead += right.cacheRead
        left.output += right.output
        left.requests += right.requests
    }

    static func -= (left: inout TokenUsage, right: TokenUsage) {
        left.input = max(0, left.input - right.input)
        left.cacheWrite = max(0, left.cacheWrite - right.cacheWrite)
        left.cacheWrite1h = max(0, left.cacheWrite1h - right.cacheWrite1h)
        left.cacheRead = max(0, left.cacheRead - right.cacheRead)
        left.output = max(0, left.output - right.output)
        left.requests = max(0, left.requests - right.requests)
    }
}

/// What a call would cost at Anthropic's API prices, in dollars per million tokens. A subscription is not billed
/// by token; the cost weights tokens, so use can be compared with a weekly limit.
struct ModelPrice: Equatable {
    var input: Double
    var output: Double
    var cacheWrite5m: Double
    var cacheWrite1h: Double
    var cacheRead: Double

    private init(_ input: Double, _ output: Double, cacheRead: Double? = nil) {
        self.input = input
        self.output = output
        cacheWrite5m = input * 1.25
        cacheWrite1h = input * 2
        self.cacheRead = cacheRead ?? input * 0.1
    }

    /// Claude Haiku 5.5 bills a call by a second rate card when its prompt is longer than this.
    static let haikuLongPrompt = 100_000

    /// Prices from the Claude API reference of 2026-12-23. An unknown model gets the price of the newest model of
    /// its family, and any other name the price of Claude Opus 5.6.
    static func of(_ model: String, promptTokens: Int = 0) -> ModelPrice {
        var name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasPrefix("anthropic.") { name.removeFirst("anthropic.".count) }
        func named(_ ids: String...) -> Bool {
            ids.contains { id in
                guard name.hasPrefix(id) else { return false }
                let rest = name.dropFirst(id.count)
                // `-20260801` is a date, but the `-6` of `claude-opus-5-6` makes it another model
                return rest.isEmpty || rest.hasPrefix("@") || rest.hasPrefix("-") && rest.dropFirst().prefix { $0 != "-" }.count > 2
            }
        }
        if named("claude-fable-5-2", "claude-mythos-5-2") { return ModelPrice(8, 40, cacheRead: 0.20) }
        if named("claude-fable-5-1", "claude-mythos-5-1") { return ModelPrice(10, 50, cacheRead: 0.25) }
        if named("claude-fable-5", "claude-mythos-5") { return ModelPrice(10, 50) }
        if named("claude-opus-5-6", "claude-opus-5-5") { return ModelPrice(4, 20, cacheRead: 0.20) }
        if named("claude-opus-5", "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6") { return ModelPrice(5, 25) }
        if named("claude-sonnet-5-6", "claude-sonnet-5-5") { return ModelPrice(2, 10, cacheRead: 0.10) }
        if named("claude-sonnet-5") { return ModelPrice(2, 10) }
        if named("claude-sonnet-4-6") { return ModelPrice(3, 15) }
        if named("claude-haiku-5-5") { return promptTokens > haikuLongPrompt ? ModelPrice(0.50, 2.50) : ModelPrice(0.10, 0.50) }
        if named("claude-haiku-4-5") { return ModelPrice(1, 5) }
        if name.contains("fable") || name.contains("mythos") { return of("claude-fable-5-2", promptTokens: promptTokens) }
        if name.contains("sonnet") { return of("claude-sonnet-5-6", promptTokens: promptTokens) }
        if name.contains("haiku") { return of("claude-haiku-5-5", promptTokens: promptTokens) }
        return of("claude-opus-5-6", promptTokens: promptTokens)
    }

    /// The cost of one call, in millionths of a dollar.
    static func costMicros(_ model: String, _ usage: TokenUsage) -> Int {
        let price = of(model, promptTokens: usage.inputTotal)
        let write1h = min(usage.cacheWrite1h, usage.cacheWrite)
        let write5m = usage.cacheWrite - write1h
        // tokens × dollars per million tokens = millionths of a dollar
        var micros = Double(usage.input) * price.input
        micros += Double(usage.output) * price.output
        micros += Double(write5m) * price.cacheWrite5m
        micros += Double(write1h) * price.cacheWrite1h
        micros += Double(usage.cacheRead) * price.cacheRead
        return Int(micros.rounded())
    }
}

/// How amounts are written everywhere in Usage.
public enum UsageFormat {
    /// `812`, `46K`, `9.3M`, `1.2B`.
    public static func tokens(_ count: Int) -> String {
        let value = Double(count)
        switch count {
        case ..<1000: return String(count)
        case ..<999_500: return String(format: "%.0fK", (value / 1e3).rounded())
        case ..<9_950_000: return String(format: "%.1fM", value / 1e6)
        case ..<999_500_000: return String(format: "%.0fM", (value / 1e6).rounded())
        default: return String(format: "%.1fB", value / 1e9)
        }
    }

    public static func dollars(_ micros: Int) -> String { money(micros, digits: 2) }

    /// For amounts that are only an estimate. Nothing is below zero: a limit that is passed has nothing left.
    public static func wholeDollars(_ micros: Int) -> String { money(max(0, micros), digits: 0) }

    private static func money(_ micros: Int, digits: Int) -> String {
        "$" + (Double(micros) / 1e6).formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US")))
    }

    public static func percent(_ part: Int, of total: Int) -> String {
        String(format: "%.0f%%", Double(part) * 100 / Double(max(total, 1)))
    }

    /// `claude-opus-5-5` as `Opus 5.5`.
    public static func model(_ id: String) -> String {
        let name = id.hasPrefix("claude-") ? String(id.dropFirst("claude-".count)) : id
        var parts = name.split(separator: "-", omittingEmptySubsequences: false)[...]
        let family = parts.popFirst().map(String.init) ?? ""
        let version = parts.prefix { $0.utf8.count <= 2 && $0.utf8.allSatisfy { (0x30 ... 0x39).contains($0) } }
        let title = family.prefix(1).uppercased() + family.dropFirst()
        return version.isEmpty ? title : title + " " + version.joined(separator: ".")
    }
}
