import Foundation

/// What to change in a session like this one to spend less.
enum SpendTips {
    private typealias Tip = SessionDetail.Tip
    private typealias Lane = SessionDetail.Lane

    /// An agent whose calls read more than this on average gets a tip.
    private static let bigContext = 100_000
    private static let bigResult = 10000
    private static let manyCalls = 10
    private static let sonnet = "claude-sonnet-5-5"
    /// The largest first: when two save the same, the tip names the one that compacts less.
    private static let compactWindows = [400_000, 300_000, 200_000]
    /// What a compaction keeps of the history, on top of the start context.
    private static let keptByCompaction = 30000
    /// The output of the call that writes a summary; that call is not in the transcript.
    private static let summaryOutput = 5000

    static func tips(_ lanes: [SessionDetail.Lane], _ causes: [SessionDetail.Cause], total: Int) -> [SessionDetail.Tip] {
        guard total > 0 else { return [] }
        var tips = manyCalls(lanes, causes, total)
        tips += [errors(lanes, causes, total), model(lanes, total), bigContext(lanes, total), bigResults(lanes, total),
                 cacheRewrites(lanes, total), lateCompaction(lanes, total)].compactMap(\.self)
        return tips.sorted { $0.savingMicros ?? $0.costMicros > $1.savingMicros ?? $1.costMicros }
    }

    private static func plural(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }

    private static func answers(_ lane: SessionDetail.Lane) -> [SessionDetail.Event] { lane.events.filter { $0.kind == .answer && $0.usage != nil } }

    /// A tool whose results made the model run for a large part of the cost.
    private static func manyCalls(_ lanes: [SessionDetail.Lane], _ causes: [SessionDetail.Cause], _ total: Int) -> [SessionDetail.Tip] {
        causes.filter { $0.kind == .tool && $0.count >= manyCalls && $0.costMicros * 5 >= total }.map { cause in
            var most = ""
            if cause.name == "Bash" {
                let programs = Dictionary(grouping: cause.items) { lanes[$0.lane].events[$0.event].program ?? "" }.mapValues(\.count)
                let list = programs.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(5).map { "\($0.key) \($0.value)" }
                most = " Most calls: \(list.joined(separator: ", "))."
            }
            return Tip(kind: .manyCalls, title: "\(cause.name) calls made the model run for \(UsageFormat.percent(cause.costMicros, of: total)) of the cost",
                       detail: "\(cause.count) \(cause.name) calls.\(most) After each result the model runs again and reads the whole context again: "
                           + "\(UsageFormat.tokens(cause.averageContext)) tokens on average. Join small steps into one command or one script, and ask for short output.",
                       costMicros: cause.costMicros)
        }
    }

    /// A failed call usually means one more model call to try again.
    private static func errors(_ lanes: [SessionDetail.Lane], _ causes: [SessionDetail.Cause], _ total: Int) -> SessionDetail.Tip? {
        let failed = causes.filter { $0.errors > 0 }
        let count = failed.reduce(0) { $0 + $1.errors }
        let cost = failed.reduce(0) { $0 + $1.errorCostMicros }
        guard count >= 3, cost * 50 >= total else { return nil }
        let list = failed.sorted { ($1.errors, $0.name) < ($0.errors, $1.name) }.map { "\($0.name) \($0.errors)" }.joined(separator: ", ")
        var reasons: [String: (count: Int, order: Int)] = [:]
        for event in lanes.flatMap(\.events) where event.kind == .tool && event.isError {
            let message = event.error ?? "(no error text)"
            let reason = explanation(message, event.program) ?? "\"\(TranscriptText.clip(message, 60))\"."
            let order = reasons.count
            reasons[reason, default: (0, order)].count += 1
        }
        let why = reasons.sorted { ($1.value.count, $0.value.order) < ($0.value.count, $1.value.order) }.prefix(3).map { "\($0.value.count)× \($0.key)" }
        return Tip(kind: .errors, title: "\(count) tool calls failed, and the model had to try again",
                   detail: "Failed: \(list). Why: \(why.joined(separator: " "))", costMicros: cost, savingMicros: cost)
    }

    /// Why a call failed and what to do, for the error texts that are known.
    static func explanation(_ message: String, _ program: String?) -> String? {
        let text = message.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("isolated in the worktree") {
            return "The session works in its own git worktree, and Claude Code refuses a command when its text does not show that git stays inside it. "
                + "Use plain commands with full paths, without variables, loops or pipes into programs."
        }
        if has("unexpected argument", "unknown option", "invalid option", "unrecognized", "usage:") { return "Wrong arguments for the program." }
        if has("string to replace not found") { return "Edit did not find the text to replace: the file changed, or the text was not copied exactly." }
        if has("file has not been read yet") { return "Edit or Write before Read: the session must read a file before it changes it." }
        if has("command not found") { return "The program is not installed, or not on the PATH." }
        if has("no such file or directory", "does not exist") { return "A wrong path: the file or folder is not there." }
        if has("syntaxerror", "syntax error", "unexpected eof", "unterminated") { return "A script inside the command has a syntax error. Put longer scripts in a file." }
        if has("permission denied", "requires approval", "was blocked", "doesn't want to proceed") { return "The call was not allowed: by file permissions, settings, a hook or the person." }
        if has("timed out") { return "The command ran too long and was stopped. Make it do less, or run it in the background." }
        if program == "grep", text.trimmingCharacters(in: .whitespaces) == "exit code 1" { return "grep found no match. That is not a real failure: add `|| true`." }
        return nil
    }

    /// Subagents on a model that costs more than Sonnet.
    private static func model(_ lanes: [SessionDetail.Lane], _ total: Int) -> SessionDetail.Tip? {
        let picked = lanes.dropFirst().filter { $0.model.map { ModelPrice.of($0).input > ModelPrice.of(sonnet).input } ?? false }
        let cost = picked.reduce(0) { $0 + $1.costMicros }
        let cheaper = picked.reduce(0) { $0 + answers($1).reduce(0) { $0 + ModelPrice.costMicros(sonnet, $1.usage ?? TokenUsage()) } }
        let saving = max(0, cost - cheaper)
        guard !picked.isEmpty, saving * 20 >= total else { return nil }
        let models = Set(picked.compactMap(\.model).map(UsageFormat.model)).sorted().joined(separator: ", ")
        let top = picked.sorted { $0.costMicros > $1.costMicros }.prefix(3).map { "\($0.name) (\(UsageFormat.dollars($0.costMicros)))" }
        return Tip(kind: .model, title: "\(plural(picked.count, "subagent")) ran on \(models); Sonnet would cost about \(UsageFormat.dollars(cheaper))",
                   detail: "The most expensive: \(top.joined(separator: ", ")). For work that does not need the largest model, set `model: sonnet` in the "
                       + "agent's definition, or ask for Sonnet when you start it. Compare the quality on one task first.",
                   costMicros: cost, savingMicros: saving)
    }

    /// Agents whose calls read a large context. The part above the start is what the work added.
    private static func bigContext(_ lanes: [SessionDetail.Lane], _ total: Int) -> SessionDetail.Tip? {
        let picked = lanes.compactMap { lane -> (text: String, growth: Int)? in
            let answers = answers(lane)
            guard answers.count >= manyCalls, let start = answers.first?.contextTokens else { return nil }
            let average = answers.reduce(0) { $0 + $1.contextTokens } / answers.count
            guard average >= bigContext else { return nil }
            let growth = answers.reduce(0) { $0 + ModelPrice.costMicros($1.model ?? "", TokenUsage(cacheRead: max(0, $1.contextTokens - start), requests: 1)) }
            return ("\(lane.name): \(UsageFormat.tokens(average)) on average, \(answers.count) calls", growth)
        }.sorted { $0.growth > $1.growth }
        let cost = picked.reduce(0) { $0 + $1.growth }
        guard !picked.isEmpty, cost * 20 >= total else { return nil }
        let list = picked.prefix(3).map(\.text)
        return Tip(kind: .bigContext, title: "\(plural(picked.count, "agent")) read over \(UsageFormat.tokens(bigContext)) tokens of context in each call",
                   detail: "\(list.joined(separator: "; ")). Every call reads the whole context again. Give an agent a smaller task, or start a new agent "
                       + "for each part of the work.", costMicros: cost)
    }

    /// Large tool results: the next call writes them to the cache, and every later call reads them again.
    private static func bigResults(_ lanes: [SessionDetail.Lane], _ total: Int) -> SessionDetail.Tip? {
        var found: [(event: SessionDetail.Event, later: Int, cost: Int)] = []
        for lane in lanes {
            for (i, event) in lane.events.enumerated() where event.kind == .tool && event.addedTokens ?? 0 >= bigResult {
                let added = event.addedTokens ?? 0
                var calls = 0
                var cost = 0
                for next in lane.events[(i + 1)...] {
                    if next.kind == .compact { break }
                    guard next.kind == .answer, let usage = next.usage else { continue }
                    let tokens = calls == 0 ? TokenUsage(cacheWrite: added, cacheWrite1h: usage.cacheWrite1h > 0 ? added : 0) : TokenUsage(cacheRead: added)
                    cost += ModelPrice.costMicros(next.model ?? "", tokens)
                    calls += 1
                }
                found.append((event, max(0, calls - 1), cost))
            }
        }
        let cost = found.reduce(0) { $0 + $1.cost }
        guard !found.isEmpty, cost * 20 >= total else { return nil }
        let list = found.sorted { $0.cost > $1.cost }.prefix(3).map {
            "\($0.event.tool ?? "Tool") \(shortPath($0.event.text ?? "")): \(UsageFormat.tokens($0.event.addedTokens ?? 0)) tokens, read again by \(plural($0.later, "later call"))"
        }
        return Tip(kind: .bigResults, title: "\(plural(found.count, "tool result")) of over \(UsageFormat.tokens(bigResult)) tokens stayed in the context",
                   detail: "The largest: \(list.joined(separator: "; ")). Read only the lines you need, and filter command output before it reaches the model.",
                   costMicros: cost)
    }

    /// Calls that read much less from the cache than the call before them had in its context.
    private static func cacheRewrites(_ lanes: [SessionDetail.Lane], _ total: Int) -> SessionDetail.Tip? {
        var count = 0
        var extra = 0
        for lane in lanes {
            var previous: Int?
            for event in lane.events {
                if event.kind == .compact { previous = nil }
                guard event.kind == .answer, let usage = event.usage else { continue }
                if let previous, previous >= 20000, usage.cacheRead * 2 < previous {
                    let lost = min(usage.cacheWrite, previous - usage.cacheRead)
                    var read = usage
                    read.cacheRead += lost
                    read.cacheWrite -= lost
                    read.cacheWrite1h = max(0, read.cacheWrite1h - lost)
                    count += 1
                    extra += max(0, event.costMicros - ModelPrice.costMicros(event.model ?? "", read))
                }
                previous = usage.inputTotal
            }
        }
        guard count > 0, extra * 33 >= total else { return nil }
        return Tip(kind: .cacheRewrites, title: "\(plural(count, "time")) the whole context was written to the cache again",
                   detail: "This happens after a pause of 5 minutes or 1 hour, or when the start of the context changes: another model, other tools, a changed "
                       + "CLAUDE.md. Avoid long pauses in the middle of a task, or start a new session after one.",
                   costMicros: extra, savingMicros: extra)
    }

    /// One lane played again with an earlier auto-compact window.
    private struct Replay {
        var saved = 0.0
        /// The summary calls and the new cache writes of the extra compactions.
        var paid = 0.0
        var compactions = 0
        var net: Double { saved - paid }
    }

    /// When a call's context would pass `window`, the lane compacts: that costs a summary call and a cache write of the
    /// short context, and every later call reads less until a real compaction.
    private static func replay(_ lane: SessionDetail.Lane, _ window: Int) -> Replay {
        var out = Replay()
        let short = (answers(lane).first?.contextTokens ?? 0) + keptByCompaction
        guard short < window else { return out }
        let oneHour = lane.events.contains { $0.usage?.cacheWrite1h ?? 0 > 0 }
        var removed = 0
        for event in lane.events {
            if event.kind == .compact { removed = 0 }
            guard event.kind == .answer, event.usage != nil else { continue }
            let actual = event.contextTokens
            let price = ModelPrice.of(event.model ?? "", promptTokens: actual)
            let context = max(0, actual - removed)
            if context > window {
                out.paid += Double(context) * price.cacheRead + Double(summaryOutput) * price.output
                out.paid += Double(short) * ((oneHour ? price.cacheWrite1h : price.cacheWrite5m) - price.cacheRead)
                out.compactions += 1
                removed = actual - short
            }
            out.saved += Double(min(removed, actual)) * price.cacheRead
        }
        return out
    }

    private static func lateCompaction(_ lanes: [SessionDetail.Lane], _ total: Int) -> SessionDetail.Tip? {
        var best: (window: Int, replays: [Replay], net: Double)?
        for window in compactWindows {
            let replays = lanes.map { replay($0, window) }
            let net = replays.reduce(0) { $0 + $1.net }
            if best.map({ net > $0.net }) ?? true { best = (window, replays, net) }
        }
        guard let best else { return nil }
        let net = Int(max(0, best.net.rounded()))
        guard net > 0, net * 20 >= total else { return nil }
        let picked = zip(lanes, best.replays).filter { $1.compactions > 0 && $1.net > 0 }.sorted { $0.1.net > $1.1.net }
        let list = picked.prefix(3).map { "\($0.name) saves \(UsageFormat.dollars(Int($1.net.rounded()))) with \(plural($1.compactions, "compaction"))" }
        let window = UsageFormat.tokens(best.window)
        return Tip(kind: .lateCompaction, title: "Compacting the conversation at \(window) tokens would cost less",
                   detail: "\(list.joined(separator: "; ")). Run `/autocompact \(window.lowercased())` to set this for the current model. The estimate does not count "
                       + "files the model must read again after a compaction, so try it on one long session first.",
                   costMicros: Int(best.replays.reduce(0) { $0 + $1.saved }.rounded()), savingMicros: net)
    }

    /// A path as its last two parts; other text as it is.
    private static func shortPath(_ text: String) -> String {
        let parts = text.split(separator: "/")
        guard text.hasPrefix("/") || text.hasPrefix("…"), !text.contains(" "), parts.count > 2 else { return text }
        return "…/" + parts.suffix(2).joined(separator: "/")
    }
}
