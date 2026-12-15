import Foundation

/// How the week stands: red from 90% of the limit, orange while more of the limit is used than of the week has
/// passed, green otherwise. The same rule as ccop's menu bar battery.
public enum LimitTone: Sendable, Equatable {
    case ok, warn, bad

    /// `elapsed` is the part of the week that has passed; nil when the reset time is unknown.
    public init(used: Double, elapsed: Double?) {
        if used >= 1 {
            self = .bad
        } else if let elapsed, used <= elapsed {
            self = .ok
        } else if used >= WeekStatus.nearlyUsed {
            self = .bad
        } else {
            self = elapsed == nil ? .ok : .warn
        }
    }

    public init(used: Double, resetsAt: Date?, now: Date) {
        self.init(used: used, elapsed: resetsAt.map { 1 - min(1, max(0, $0.timeIntervalSince(now) / WeekStatus.length)) })
    }
}

public enum LimitBattery {
    public static let blocks = 5

    /// How many blocks of one half are lit: any use lights one, a whole part or more lights all, a broken number too.
    public static func lit(_ part: Double) -> Int {
        let part = part.isFinite ? max(0, part) : 1
        return part <= 0 ? 0 : max(1, min(blocks, Int((part * Double(blocks)).rounded())))
    }

    /// The hue of today's part: green at 0, yellow at half, red at the whole part and above.
    public static func todayHue(_ part: Double) -> Double {
        (1 - min(1, max(0, part.isFinite ? part : 1))) / 3
    }
}
