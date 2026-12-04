import Foundation

struct UsageWindow: Equatable {
    let utilization: Double // 0..100
    let resetsAt: Date?
}

struct UsageSnapshot: Equatable {
    /// The short rolling window. Claude dropped it (the API now sends
    /// `five_hour: null`), so nil means "weekly-only plan", never "0% used".
    let fiveHour: UsageWindow?
    let sevenDay: UsageWindow
    /// A per-model weekly cap the plan scopes separately (e.g. Fable's own
    /// weekly allowance), from the usage API's `limits` array. nil when the
    /// plan has no scoped weekly limit.
    var scopedWeekly: ScopedWeekly? = nil
    /// When the current weekly window opened, if the API says so.
    var weeklyStartedAt: Date? = nil
    /// Plan name as Claude shows it ("Ultra"), from the local credential.
    var plan: String? = nil
    let fetchedAt: Date
}

/// A weekly usage cap scoped to one model, like Fable's own allowance.
struct ScopedWeekly: Equatable {
    let modelName: String        // e.g. "Fable"
    let window: UsageWindow
}

enum ISO {
    /// Parse ISO-8601 timestamps with any fractional-second precision
    /// (the usage API emits 6 digits, Conductor's DB emits 3).
    static func parse(_ raw: String) -> Date? {
        var cleaned = raw.replacingOccurrences(
            of: #"\.\d+"#, with: "", options: .regularExpression
        )
        // Some SQLite writers separate date and time with a space, not "T".
        if !cleaned.contains("T"), let space = cleaned.firstIndex(of: " ") {
            cleaned.replaceSubrange(space...space, with: "T")
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        // A timestamp with no timezone designator (e.g. SQLite's
        // datetime('now') → "2026-06-26T10:30:00") fails .withInternetDateTime.
        // Assume UTC and retry, so such rows aren't silently dropped — which
        // would either miss a real stall or, where the caller falls back to
        // "now", resurrect a long-abandoned one and waste the token budget.
        return formatter.date(from: cleaned) ?? formatter.date(from: cleaned + "Z")
    }
}
