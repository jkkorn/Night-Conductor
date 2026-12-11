import Foundation

/// Multi-provider budgets: read every subscription we can, keep a small
/// history, forecast each week, and raise the two alerts people asked for
/// ("burning more than usual", "will run out before reset").
extension AppState {
    /// Local readers touch other apps' files, so they run at most once a minute.
    static let localProviderInterval: TimeInterval = 60

    func refreshBudgets(now: Date = Date()) async {
        guard !isScreenshot, !budgetsRefreshInProgress else { return }
        budgetsRefreshInProgress = true
        defer { budgetsRefreshInProgress = false }
        let generation = historyGeneration
        var now = now
        if now.timeIntervalSince(lastLocalProviderRead ?? .distantPast) >= Self.localProviderInterval {
            lastLocalProviderRead = now
            let (local, others) = await Task.detached(priority: .utility) {
                // The account first: it counts cloud runs (Conductor Build,
                // Codex web) that never touch this Mac's Codex logs.
                ([CodexAccountReader.cachedRead() ?? CodexUsageReader.read(),
                  GrokBotUsageReader.read()].compactMap { $0 },
                 InstalledAITools.detectWithoutUsage())
            }.value
            // A privacy change while the read was pending invalidates its
            // result. It must not restore data the user just asked to forget.
            guard generation == historyGeneration else { return }
            now = Date()
            cachedLocalProviders = local
            otherAITools = others
        }
        rebuildBudgets(now: now)
        hasReadOnce = true
    }

    /// Read only the opt-in visible Claude window. Never waits for Codex or
    /// the usage endpoint; never overlaps another Accessibility traversal.
    func refreshClaudePage() async {
        guard !isScreenshot, ClaudeUsagePage.isEnabled, !pageReadInProgress else { return }
        guard ClaudeUsagePage.isTrusted else {
            ClaudeUsagePage.record(.notAllowed)
            claudePageStatus = .notAllowed
            return
        }
        guard ClaudeUsagePage.isClaudeInFront else {
            // Permission may have just been granted while Settings is front.
            // Preserve a successful read, but never keep claiming it is denied.
            if ClaudeUsagePage.lastStatus != .read {
                ClaudeUsagePage.record(.pageNotOpen)
                claudePageStatus = .pageNotOpen
            }
            return
        }
        pageReadInProgress = true
        defer { pageReadInProgress = false }
        let generation = historyGeneration
        let previousStatus = ClaudeUsagePage.lastStatus
        let lines = await Task.detached(priority: .utility) { ClaudeUsagePage.readLines(attempts: 1) }.value
        guard generation == historyGeneration, ClaudeUsagePage.isEnabled else { return }
        let now = Date()
        if let lines, let reading = ClaudeUsagePage.parse(lines, now: now) {
            ClaudeUsagePage.store(reading, readAt: now)
            ClaudeUsagePage.record(.read)
            rebuildBudgets(now: now)
        } else {
            if lines != nil { ClaudeUsagePage.record(.pageNotOpen) }
            if previousStatus != ClaudeUsagePage.lastStatus { objectWillChange.send() }
        }
        claudePageStatus = ClaudeUsagePage.lastStatus
    }

    private func rebuildBudgets(now: Date) {
        var claudeRows = usage.map { [ProviderUsage.claude(from: $0)] } ?? []
        if ClaudeUsagePage.isEnabled, let page = ClaudeUsagePage.stored(now: now) {
            // The Usage page is newer than our own reading (e.g. an expired
            // sign-in): take this week's percent and renewal from it.
            if let used = page.weeklyUsed, page.readAt > (claudeRows.first?.readAt ?? .distantPast) {
                let plan = claudeRows.first?.plan ?? usage?.plan
                claudeRows = [ProviderUsage(provider: .claude, source: "Claude app", plan: plan,
                                            weekly: UsageWindow(utilization: used, resetsAt: page.renews),
                                            readAt: page.readAt)]
            }
            if !claudeRows.isEmpty { claudeRows[0].freeResets = page.resets }
        }
        // Claude never just disappears: with no reading at all (an expired
        // sign-in at launch), it shows as "No reading yet".
        if signInExpired, !claudeRows.isEmpty, claudeRows[0].source != "Claude app" {
            claudeRows[0].cannotRefresh = true
        }
        if claudeRows.isEmpty, signInExpired {
            var none = ProviderUsage(provider: .claude, source: "Claude Code", plan: nil,
                                     weekly: UsageWindow(utilization: 0, resetsAt: nil), readAt: now)
            none.isResetSinceReading = true
            claudeRows = [none]
        }
        let raw = claudeRows + cachedLocalProviders
        if let cutoff = historyClearedAt, cutoff > now.addingTimeInterval(60) {
            historyClearedAt = now
            UserDefaults.standard.set(now, forKey: LocalHistory.cutoffKey)
        }
        var log = sampleLog
        for reading in raw where reading.canUseForPlanning(now: now)
            && reading.readAt > (historyClearedAt ?? .distantPast) {
            log = log.appending(UsageSample(at: reading.readAt, percent: reading.weekly.utilization,
                                            resetsAt: reading.weekly.resetsAt), for: reading.provider, now: now)
        }
        if log != sampleLog {
            sampleLog = log
            try? log.save()
        }

        let settings = AlertSettings.fromDefaults()
        noticeResets(raw, notify: settings.weekReset, now: now)
        let threshold = settings.sensitivity.threshold
        providers = raw.map { $0.normalized(now: now) }
        assessments = Dictionary(uniqueKeysWithValues: providers.map {
            let base = BurnForecast.assess(usage: $0, samples: log.samples(for: $0.provider),
                                           now: now, threshold: threshold)
            return ($0.provider, WorkingPace.assess(usage: $0, base: base, schedule: workSchedule,
                                                   now: now, calendar: .current))
        })
        raiseAlerts(settings: settings, now: now)
        if settings.resetLapse { remindBeforeLapse(now: now) }
    }

    /// The day before a free reset would be wasted, say so once.
    private func remindBeforeLapse(now: Date) {
        let key = "sentLapseReminders"
        let stored = UserDefaults.standard.dictionary(forKey: key) as? [String: Date] ?? [:]
        // A reset lasts at most weeks; forget reminders older than 60 days.
        var sent = stored.filter { now.timeIntervalSince($0.value) < 60 * 86_400 }
        for row in plannerRows {
            guard let id = ResetPlanner.lapseAlertKey(row.advice, provider: row.usage.provider,
                                                      sent: Set(sent.keys), now: now)
            else { continue }
            sent[id] = now
            Notifications.postResetLapse(provider: row.usage.provider,
                                         body: ResetPlanner.sentence(row.advice, provider: row.usage.provider, now: now, usage: row.usage))
            log("Reminded: \(row.usage.provider.displayName) free reset lapses soon")
        }
        if sent != stored { UserDefaults.standard.set(sent, forKey: key) }
    }

    /// Remember each provider's reset time; when it jumps a day or more
    /// later, that week just reset. Say so once, from a fresh reading only
    /// (a cached Grok or Codex value is never "news").
    private func noticeResets(_ readings: [ProviderUsage], notify: Bool, now: Date) {
        let defaults = UserDefaults.standard
        for reading in readings where reading.canUseForPlanning(now: now) && now.timeIntervalSince(reading.readAt) < 3600 {
            guard let current = reading.weekly.resetsAt else { continue }
            let key = "lastResetsAt.\(reading.provider.rawValue)"
            let previous = defaults.object(forKey: key) as? Date
            if ResetWatch.didReset(previous: previous, current: current, now: now) {
                log("\(reading.provider.displayName)'s week reset")
                if notify { Notifications.postWeekReset(provider: reading.provider, next: current) }
            }
            // Only move forward (or past a reset that already happened): a
            // fallback source with an older date must not rewind it, or the
            // next fresh reading would look like a second reset.
            if ResetWatch.shouldStore(current: current, previous: previous, now: now) {
                defaults.set(current, forKey: key)
            }
        }
    }

    private func raiseAlerts(settings: AlertSettings, now: Date) {
        guard settings.burnHot || settings.runOut else { return }
        let candidates = providers.flatMap { usage in
            UsageAlerts.candidates(usage: usage, assessment: assessments[usage.provider] ?? .unknown,
                                   settings: settings, now: now)
        }
        let sent = UsageAlerts.loadSent()
        let fresh = UsageAlerts.unsent(candidates, sent: sent, now: now)
        guard !fresh.isEmpty else { return }
        UsageAlerts.saveSent(UsageAlerts.marking(fresh, sent: sent, now: now))
        for alert in fresh {
            UsageAlerts.post(alert)
            log("🔔 \(alert.title)")
        }
    }
}

extension AppState {
    /// Wipe what the app remembers about past nights, on disk and in memory.
    func clearLocalHistory(defaults: UserDefaults = .standard,
                           samplesURL: URL = UsageSampleLog.defaultURL,
                           now: Date = Date()) {
        historyGeneration += 1
        historyClearedAt = now
        WeeklyRecapExporter.discardPreview()
        LocalHistory.clearAll(defaults: defaults, samplesURL: samplesURL)
        defaults.set(now, forKey: LocalHistory.cutoffKey)
        sampleLog = UsageSampleLog()
        activity = []
        removeClaudePageReading()
        assessments = [:]
        objectWillChange.send()
    }

    /// Opt-out takes effect in the current UI as well as on disk; an old
    /// in-flight Accessibility read cannot put the forgotten data back.
    func claudePageReadingChanged() {
        historyGeneration += 1
        lastLocalProviderRead = nil
        if !ClaudeUsagePage.isEnabled {
            ClaudeUsagePage.forget()
            removeClaudePageReading()
        }
        Task {
            await refreshClaudePage()
            await refreshBudgets()
        }
    }

    private func removeClaudePageReading() {
        providers.removeAll { $0.provider == .claude }
        if let usage {
            var fallback = ProviderUsage.claude(from: usage).normalized(now: Date())
            fallback.cannotRefresh = signInExpired
            providers.insert(fallback, at: 0)
        }
        assessments[.claude] = .unknown
    }
}
