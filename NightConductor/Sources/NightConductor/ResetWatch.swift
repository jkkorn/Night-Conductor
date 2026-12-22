import Foundation

/// Everything about resets, kept pure (no clocks, no I/O) so each rule is
/// testable: noticing that a week reset, countdown wording, and what we can
/// honestly say about free resets.
enum ResetWatch {
    /// A week reset when its reset time jumps at least a day later than the
    /// one we saw before. Covers the normal case (Friday's reset passed, the
    /// next one is next Friday) and an early restart (a free reset used).
    /// Sub-second jitter in the API's timestamp is not a reset.
    static func didReset(previous: Date?, current: Date?, now: Date) -> Bool {
        guard let previous, let current, current > now else { return false }
        return current.timeIntervalSince(previous) >= 86_400
    }

    /// Whether a newly read reset time should replace the remembered one.
    static func shouldStore(current: Date, previous: Date?, now: Date) -> Bool {
        guard current.timeIntervalSince1970.isFinite, current >= now else { return false }
        guard let previous else { return true }
        return current.timeIntervalSince(previous) > 60 || previous <= now
    }

    /// Deadlines within 48 hours retain minutes rather than dropping most
    /// of an hour immediately after an exact-hour reading.
    static func countdown(to date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds.isFinite, seconds > 0 else { return "now" }
        let minutes = SafeNumber.int(seconds / 60, .towardZero)
        guard minutes > 0 else { return "in less than 1m" }
        if minutes < 60 { return "in \(minutes)m" }
        let hours = minutes / 60
        if hours < 48, minutes % 60 != 0 { return "in \(hours)h \(minutes % 60)m" }
        if hours < 48 { return "in \(hours)h" }
        let days = hours / 24, rem = hours % 24
        return rem == 0 ? "in \(days)d" : "in \(days)d \(rem)h"
    }

    static func deadline(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar,
                                     timeZone: calendar.timeZone).weekday(.abbreviated).hour().minute()
        return "\(countdown(to: date, now: now)) (\(date.formatted(style)))"
    }

    /// What we can truthfully say about free resets, per provider. ChatGPT
    /// reports them to its own Codex app, which we ask. Anthropic only shows
    /// Claude's to its own apps; we could pretend to be one of them, and we
    /// don't. Never redeemed for you either way: spending one is your call.
    static func freeResetNote(provider: ProviderID, available: Int) -> String {
        switch provider {
        case .chatgpt:
            if available <= 0 { return "No free resets right now." }
            return available == 1
                ? "1 free reset available. Use it in Codex when you want."
                : "\(available) free resets available. Use them in Codex when you want."
        case .claude:
            return "Reset count unknown. Check Claude or turn on the reader in Settings."
        case .grok:
            return "Grok doesn't report free resets."
        }
    }
}
