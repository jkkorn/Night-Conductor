import Foundation
import SwiftUI

/// Reads every AI subscription it can and keeps the readings fresh. One loop:
/// local readers (cheap) every `tick`, the Claude usage endpoint on its own
/// throttled, jittered, backed-off cadence, because that endpoint is shared
/// with Claude Code and rate-limits rapid polling. Nothing here acts on your
/// sessions: the app only reads.
@MainActor
final class AppState: ObservableObject {
    @Published var usage: UsageSnapshot?
    @Published var activity: [String] = []
    @Published var lastTick: Date?
    @Published var update: UpdateChecker.Release?   // set when a newer release exists
    @Published var updateCheckFailed = false
    @Published var signInExpired = false             // Claude Code token expired: tell the user
    // Every AI subscription we can read (Claude, ChatGPT, Grok) plus the
    // forecast for each. Maintained in AppState+Budgets.swift.
    @Published var providers: [ProviderUsage] = []
    @Published var assessments: [ProviderID: BurnAssessment] = [:]
    @Published var otherAITools: [String] = []
    /// Set after the first full read, so "nothing found" can be told apart
    /// from "still reading".
    @Published var hasReadOnce = false
    @Published var workSchedule: WorkSchedule? = WorkScheduleSettings.load()
    @Published var claudePageStatus = ClaudeUsagePage.lastStatus
    var lastLocalProviderRead: Date?
    var cachedLocalProviders: [ProviderUsage] = []
    var budgetsRefreshInProgress = false
    var pageReadInProgress = false
    var historyGeneration = 0
    var pendingLapseReminders: [String: UUID] = [:]
    var historyClearedAt: Date?
    lazy var sampleLog: UsageSampleLog = isScreenshot ? UsageSampleLog() : UsageSampleLog.load()

    static let tick: TimeInterval = 60
    // The usage API rate-limits rapid polling (429 within seconds), so it is
    // re-fetched at most this often, whatever the loop does.
    static let usageRefreshInterval: TimeInterval = 180   // 3 min
    static let usageStaleAfter: TimeInterval = 900        // 15 min: treat as unavailable
    static let minUsageAttemptGap: TimeInterval = 20      // floor between /usage calls, even forced ones
    nonisolated static let staleRetryGap: TimeInterval = 120 // stale + backed off: retry at most this often

    private var loop: Task<Void, Never>?
    private var pageLoop: Task<Void, Never>?
    private var usageRefreshInProgress = false
    private var lastUsageFetchAt: Date?
    private var lastUsageAttemptAt: Date?  // every attempt (success or fail), to floor the rate
    private var usageBackoffUntil: Date?   // set on a 429, grows exponentially
    private var usageBackoffStep = 0
    private var usageJitter: Double = 0     // randomized offset so polls desync
    let isScreenshot: Bool  // true: inert demo state; never hit the live API

    init(forScreenshots: Bool = false, startAutomatically: Bool = true) {
        isScreenshot = forScreenshots
        if forScreenshots { return } // inert state; data injected by caller
        if let cleared = UserDefaults.standard.object(forKey: LocalHistory.cutoffKey) as? Date {
            historyClearedAt = min(cleared, Date())
        }
        usageJitter = Double(Int.random(in: 0...45)) // desync the very first poll too
        if startAutomatically { start() }
    }

    func start() {
        loop?.cancel()
        pageLoop?.cancel()
        LoginItem.ensureDefaultOnFirstLaunch()
        LocalHistory.removeLegacyKeysOnce()
        Task { [weak self] in await self?.checkForUpdates() } // notify if a newer release exists
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshUsage(force: false)
                self?.lastTick = Date()
                try? await Task.sleep(for: .seconds(Self.tick))
            }
        }
        // Page reads have their own cadence: a slow network or account check
        // must not delay a page the user has deliberately brought to the front.
        pageLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshClaudePage()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Check GitHub Releases for a newer version. Throttled to once every 6h
    /// (persisted across launches) so it can't rate-limit GitHub; a manual
    /// check from settings passes `force`. Sets `update` when one is available.
    func checkForUpdates(force: Bool = false) async {
        guard !isScreenshot else { return }
        let now = Date()
        if !force, let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date,
           now.timeIntervalSince(last) < UpdateChecker.minCheckInterval {
            return
        }
        UserDefaults.standard.set(now, forKey: "lastUpdateCheck")
        guard let latest = await UpdateChecker.fetchLatest() else {
            updateCheckFailed = true
            return
        }
        updateCheckFailed = false
        update = UpdateChecker.isNewer(latest.version, than: UpdateChecker.currentVersion)
            ? latest : nil
    }

    /// Fetch usage with three guards against rate-limiting the shared `/usage`
    /// endpoint: a cache window, randomized jitter (so we don't sync up with
    /// Conductor / Claude Code / Claude Desktop polling the same endpoint),
    /// and exponential backoff on a 429. Returns whether usage is fresh
    /// enough to act on.
    @discardableResult
    func refreshUsage(force: Bool) async -> Bool {
        guard !isScreenshot, !usageRefreshInProgress else { return usageIsFresh() }
        usageRefreshInProgress = true
        defer { usageRefreshInProgress = false }
        let now = Date()
        invalidateExpiredReadings(now: now)
        let inBackoff = (usageBackoffUntil.map { now < $0 }) ?? false
        let age = now.timeIntervalSince(lastUsageFetchAt ?? .distantPast)
        let attemptAge = now.timeIntervalSince(lastUsageAttemptAt ?? .distantPast)
        let threshold = Self.usageRefreshInterval + usageJitter
        if Self.shouldFetchUsage(
            force: force, hasUsage: usage != nil, fresh: usageIsFresh(now),
            inBackoff: inBackoff, age: age, threshold: threshold,
            attemptAge: attemptAge, minAttemptGap: Self.minUsageAttemptGap
        ) {
            lastUsageAttemptAt = now
            do {
                usage = try await UsageClient.fetchUsage()
                lastUsageFetchAt = Date()
                usageBackoffUntil = nil
                usageBackoffStep = 0
                signInExpired = false
                usageJitter = Double(Int.random(in: 0...45)) // re-roll for next time
            } catch let error as UsageError where error.isRateLimited {
                let delays = [300.0, 600.0, 1200.0, 1800.0] // 5, 10, 20, 30 min
                usageBackoffStep = min(usageBackoffStep + 1, delays.count)
                usageBackoffUntil = now.addingTimeInterval(delays[usageBackoffStep - 1])
                log("Usage rate-limited, backing off \(Int(delays[usageBackoffStep - 1] / 60))m")
            } catch let error as UsageError where error.isSignInExpired {
                // The fetch was skipped/refused because the Claude Code token
                // expired. No backoff (the call is cheap and we never hit the
                // network) — just surface it so the user knows to refresh.
                signInExpired = true
            } catch {
                // transient / network — keep the cached reading
            }
        }
        await refreshBudgets() // the Claude meter tracks the fresh reading at once
        return usageIsFresh()
    }

    /// Whether to attempt a usage fetch. The 429 backoff throttles polling of
    /// data we ALREADY have fresh, but must never strand us on a stale reading:
    /// a stale "you're maxed" value makes us hold for hours when there's really
    /// headroom (max backoff is 30m, staleness is 15m, so a backoff alone
    /// guarantees such a window). Once the cached data is stale, retry, but
    /// no more than every `staleRetryGap`.
    nonisolated static func shouldFetchUsage(
        force: Bool, hasUsage: Bool, fresh: Bool,
        inBackoff: Bool, age: TimeInterval, threshold: TimeInterval,
        attemptAge: TimeInterval = .greatestFiniteMagnitude, minAttemptGap: TimeInterval = 0
    ) -> Bool {
        // Floor the call rate: never fetch more than once per minAttemptGap,
        // even a forced one, so rapid popover opens can't fire a /usage call per
        // open. This holds even before the first SUCCESS — a failed first fetch
        // (429, signed out, network) leaves `usage` nil, and that must NOT exempt
        // the floor. A true first load (never attempted) has attemptAge of
        // .greatestFiniteMagnitude, so it stays exempt and the meters populate.
        if attemptAge < minAttemptGap { return false }
        // The 429 backoff throttles polling, but must never strand us on a STALE
        // reading (a stale "you're maxed" value would hold for hours). So it
        // blocks when the data is fresh OR when we have no reading at all, and
        // stands down only to recover a stale one.
        // Recovering a stale reading during a backoff is allowed, but not on
        // every tick: at most every `staleRetryGap`, so a sustained 429 isn't
        // met with a call a minute.
        let staleRetryTooSoon = inBackoff && !fresh && hasUsage && attemptAge < staleRetryGap
        let blockedByBackoff = (inBackoff && (fresh || !hasUsage)) || staleRetryTooSoon
        return !blockedByBackoff && (force || !hasUsage || age > threshold)
    }

    func usageIsFresh(_ now: Date = Date()) -> Bool {
        guard usage != nil, let at = lastUsageFetchAt else { return false }
        return now.timeIntervalSince(at) <= Self.usageStaleAfter
    }

    /// Expiry is local knowledge. Hide a previous week's number immediately,
    /// before waiting for a network request or a Keychain prompt to finish.
    func invalidateExpiredReadings(now: Date) {
        providers = providers.map { $0.normalized(now: now) }
        for usage in providers where !usage.canUseForPlanning(now: now) {
            assessments[usage.provider] = .unknown
        }
    }

    var workRecommendation: WorkRecommendation? {
        WorkPlanner.recommendation(usages: providers, assessments: assessments,
                                   schedule: workSchedule, now: Date(), calendar: .current, sampleLog: sampleLog)
    }

    func workingHoursChanged(markCustom: Bool = true) {
        if markCustom { UserDefaults.standard.set("custom", forKey: WorkScheduleSettings.sourceKey) }
        workSchedule = WorkScheduleSettings.load()
        let now = Date()
        let threshold = AlertSettings.fromDefaults().sensitivity.threshold
        assessments = Dictionary(uniqueKeysWithValues: providers.map { usage in
            let base = BurnForecast.assess(usage: usage, samples: sampleLog.samples(for: usage.provider),
                                           now: now, threshold: threshold)
            return (usage.provider, WorkingPace.assess(usage: usage, base: base, schedule: workSchedule,
                                                       now: now, calendar: .current))
        })
    }

    func log(_ message: String) {
        let stamp = Date().formatted(date: .omitted, time: .shortened)
        activity.insert("\(stamp)  \(message)", at: 0)
        if activity.count > 50 { activity.removeLast(activity.count - 50) }
    }
}
