import Foundation

/// Multi-provider budgets: read every subscription we can, keep a small
/// history, forecast each week, and raise the two alerts people asked for
/// ("burning more than usual", "will run out before reset").
extension AppState {
    /// Local readers touch other apps' files, so they run at most once a minute.
    static let localProviderInterval: TimeInterval = 60

    func refreshBudgets(now: Date = Date()) async {
        guard !isScreenshot else { return }
        if now.timeIntervalSince(lastLocalProviderRead ?? .distantPast) >= Self.localProviderInterval {
            lastLocalProviderRead = now
            let (local, others, pageLines) = await Task.detached(priority: .utility) {
                // The account first: it counts cloud runs (Conductor Build,
                // Codex web) that never touch this Mac's Codex logs.
                ([CodexAccountReader.cachedRead() ?? CodexUsageReader.read(),
                  GrokBotUsageReader.read()].compactMap { $0 },
                 InstalledAITools.detectWithoutUsage(),
                 // Opt-in: Claude's free resets from its own Usage page.
                 ClaudeUsagePage.readLines())
            }.value
            cachedLocalProviders = local
            otherAITools = others
            if let pageLines {
                if let reading = ClaudeUsagePage.parse(pageLines, now: now) {
                    ClaudeUsagePage.store(reading, readAt: now)
                    ClaudeUsagePage.record(.read)
                } else {
                    ClaudeUsagePage.record(.pageNotOpen)
                }
            }
        }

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
        var log = sampleLog
        for reading in raw where !reading.isResetSinceReading && (reading.weekly.resetsAt ?? .distantFuture) > now {
            log = log.appending(UsageSample(at: reading.readAt, percent: reading.weekly.utilization,
                                            resetsAt: reading.weekly.resetsAt), for: reading.provider)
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
            ($0.provider, BurnForecast.assess(usage: $0, samples: log.samples(for: $0.provider),
                                              now: now, threshold: threshold))
        })
        raiseAlerts(settings: settings, now: now)
        if settings.resetLapse { remindBeforeLapse(now: now) }
        hasReadOnce = true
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
        for reading in readings where now.timeIntervalSince(reading.readAt) < 3600 {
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
    func clearLocalHistory() {
        LocalHistory.clearAll()
        sampleLog = UsageSampleLog()
        objectWillChange.send()
    }
}
