import Foundation

/// An AI subscription whose weekly allowance Night Conductor can read.
enum ProviderID: String, Codable, CaseIterable, Sendable {
    case claude
    case chatgpt
    case grok

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .chatgpt: return "ChatGPT"
        case .grok: return "Grok"
        }
    }

    var allowanceScopeNote: String? {
        self == .chatgpt ? "ChatGPT and Codex can share this allowance." : nil
    }

    var allowanceScopeDetail: String? {
        self == .chatgpt
            ? "On shared plans, Codex, higher reasoning in ChatGPT, Voice and image generation draw from this allowance. Instant text replies don’t."
            : nil
    }

    /// SF Symbol shown beside the meter. Generic on purpose: we don't ship
    /// other companies' logos.
    var symbol: String {
        switch self {
        case .claude: return "sparkle"
        case .chatgpt: return "circle.hexagongrid.fill"
        case .grok: return "bolt.fill"
        }
    }
}

/// One provider's weekly allowance, in a single shape whatever the source
/// (an HTTPS endpoint, a Codex log line, a Grok Bot cache file), so the
/// forecast and alert logic never needs to know where a number came from.
struct ProviderUsage: Equatable, Identifiable, Sendable {
    static let week: TimeInterval = 7 * 86_400

    let provider: ProviderID
    let source: String          // where it was read: "Claude Code", "Codex", "Grok Bot"
    let plan: String?
    let weekly: UsageWindow
    var windowLength: TimeInterval = ProviderUsage.week
    let readAt: Date            // when the SOURCE took this reading
    var explicitStart: Date? = nil
    /// The reading predates a reset we've since passed (see `normalized`).
    var isResetSinceReading = false
    /// The source can't refresh this reading right now (Claude's sign-in
    /// expired): shown as an old reading everywhere, never "on track".
    var cannotRefresh = false
    /// Old enough (or unrefreshable) that it shouldn't be presented as now.
    func isOld(now: Date = Date()) -> Bool {
        cannotRefresh || !readAt.timeIntervalSince1970.isFinite
            || readAt.timeIntervalSince(now) > 60 || now.timeIntervalSince(readAt) > 24 * 3600
    }
    /// Free resets the account has been granted and not yet used, each with
    /// its expiry when the source reports one. Shown and planned around,
    /// never redeemed for you: spending one is your call.
    var freeResets: [FreeReset] = []
    /// A provider can return a meter without reporting its reset inventory.
    var resetInventoryReadAt: Date? = nil
    /// Claude reports this independently of any weekly or model reset.
    var holidayBonus: ClaudeUsagePage.HolidayBonus? = nil
    var freeResetsAvailable: Int { freeResets.count }

    var id: ProviderID { provider }

    var windowStart: Date? {
        explicitStart ?? weekly.resetsAt?.addingTimeInterval(-windowLength)
    }

    /// Local caches (Codex, Grok Bot) only update when you use that app, so a
    /// reading can be from a window that has since renewed. Its usage is
    /// unknown until a new reading arrives; never present that as 0% used.
    func normalized(now: Date) -> ProviderUsage {
        let available = freeResets.filter { $0.expiresAt.map { $0 > now } ?? true }
        guard let resets = weekly.resetsAt, resets <= now else {
            var copy = self
            copy.freeResets = available
            return copy
        }
        var copy = ProviderUsage(provider: provider, source: source, plan: plan,
                                 weekly: UsageWindow(utilization: 0, resetsAt: nil),
                                 windowLength: windowLength, readAt: readAt)
        copy.isResetSinceReading = true
        copy.cannotRefresh = cannotRefresh
        copy.freeResets = available
        copy.holidayBonus = holidayBonus
        return copy
    }

    static func claude(from snapshot: UsageSnapshot) -> ProviderUsage {
        ProviderUsage(provider: .claude, source: "Claude Code", plan: snapshot.plan,
                      weekly: snapshot.sevenDay, readAt: snapshot.fetchedAt,
                      explicitStart: snapshot.weeklyStartedAt)
    }
}
