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
        if ClaudeUsagePage.isEnabled,
           let merged = ClaudeUsagePage.mergedUsage(account: claudeRows.first,
                                                    previous: sampleLog.samples(for: .claude).last, now: now) {
            claudeRows = [merged]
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
        if settings.resetLapse {
            let generation = historyGeneration
            Task { [weak self] in
                guard let self, self.historyGeneration == generation else { return }
                await self.remindBeforeLapse(now: now)
            }
        }
    }

    private static let lapseSentKey = "sentLapseReminders"

    /// One reminder during the final useful shift, or within the last day without a schedule.
    func remindBeforeLapse(now: Date, defaults: UserDefaults = .standard,
                           isAllowed: @MainActor () async -> Bool = NotificationPermission.isAllowed,
                           post: @MainActor (ProviderID, String) async throws -> Void = Notifications.postResetLapse) async {
        guard !isScreenshot, AlertSettings.fromDefaults(defaults).resetLapse else { return }
        let generation = historyGeneration
        func sent() -> [String: Date] {
            let stored = defaults.dictionary(forKey: Self.lapseSentKey) as? [String: Date] ?? [:]
            return stored.filter { now.timeIntervalSince($0.value) < 60 * 86_400 }
        }
        for usage in providers {
            guard generation == historyGeneration else { return }
            if let cutoff = historyClearedAt, usage.readAt <= cutoff { continue }
            guard let reminder = ResetPlanner.lapseReminder(
                for: usage, runsOutAt: assessments[usage.provider]?.runsOutAt, schedule: workSchedule,
                sent: Set(sent().keys).union(pendingLapseReminders.keys), now: now, calendar: .current)
            else { continue }
            let token = UUID()
            pendingLapseReminders[reminder.key] = token
            defer {
                if pendingLapseReminders[reminder.key] == token { pendingLapseReminders[reminder.key] = nil }
            }
            func stillEnabled() -> Bool {
                pendingLapseReminders[reminder.key] == token && AlertSettings.fromDefaults(defaults).resetLapse
                    && (usage.provider != .claude || defaults.bool(forKey: ClaudeUsagePage.enabledKey))
            }
            guard await isAllowed(), stillEnabled() else { continue }
            do {
                try await post(usage.provider, reminder.body)
            } catch {
                continue // Leave the grant eligible on the next refresh.
            }
            guard stillEnabled() else { continue }
            // A different account may have finished while this one was awaiting acceptance.
            var accepted = sent()
            accepted[reminder.key] = now
            defaults.set(accepted, forKey: Self.lapseSentKey)
            log("Reminded: \(usage.provider.displayName) free reset")
        }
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
        guard settings.burnHot || settings.runOut || settings.switchWork else { return }
        var candidates = providers.flatMap { usage in
            UsageAlerts.candidates(usage: usage, assessment: assessments[usage.provider] ?? .unknown,
                                   settings: settings, now: now)
        }
        if let opportunity = UsageAlerts.switchOpportunity(usages: providers, assessments: assessments,
                                                            schedule: workSchedule, settings: settings, now: now) {
            candidates.append(opportunity)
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
        pendingLapseReminders.removeAll()
        defaults.removeObject(forKey: Self.lapseSentKey)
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
            forgetClaudeLapseReminders()
            ClaudeUsagePage.forget()
            removeClaudePageReading()
        }
        Task {
            await refreshClaudePage()
            await refreshBudgets()
        }
    }

    /// Claude's reminder keys contain parsed grant titles and expiry dates.
    func forgetClaudeLapseReminders(defaults: UserDefaults = .standard) {
        let prefix = ProviderID.claude.rawValue + "-"
        pendingLapseReminders = pendingLapseReminders.filter { !$0.key.hasPrefix(prefix) }
        guard let sent = defaults.dictionary(forKey: Self.lapseSentKey) as? [String: Date] else { return }
        let kept = sent.filter { !$0.key.hasPrefix(prefix) }
        if kept.isEmpty { defaults.removeObject(forKey: Self.lapseSentKey) }
        else if kept.count != sent.count { defaults.set(kept, forKey: Self.lapseSentKey) }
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
