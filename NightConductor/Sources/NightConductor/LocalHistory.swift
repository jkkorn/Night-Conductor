import Foundation

/// Everything Night Conductor remembers about past weeks, in one place, so
/// people can wipe it: the usage samples behind the burn-rate forecast, plus
/// anything older versions stored about resumes. Settings and
/// credentials are not touched.
enum LocalHistory {
    static let defaultsKeys = [
        // left behind by the auto-resume versions (1.1.0 and earlier)
        "resumeHistory", "holdLog", "powerLog", "summaryKeys", "summaryBackgroundKeys", "summaryTitle",
        "ledgerDay", "ledgerDayTotal", "ledgerCounts", "ledgerFailures", "ledgerLastResumed",
        "nightCounts", "nightFailures", "nightKey", "pinnedSessions", "lastSummaryNight",
    ]

    /// Set once the leftovers from the auto-resume versions are gone.
    static let legacyCleanupKey = "legacyResumeKeysRemoved"

    /// Once per install: drop what the auto-resume versions stored (session
    /// titles, paths, logs) so it doesn't linger after the feature is gone.
    /// Returns whether it ran.
    @discardableResult
    static func removeLegacyKeysOnce(defaults: UserDefaults = .standard) -> Bool {
        guard !defaults.bool(forKey: legacyCleanupKey) else { return false }
        defaultsKeys.forEach(defaults.removeObject(forKey:))
        defaults.set(true, forKey: legacyCleanupKey)
        return true
    }

    static func clearAll(defaults: UserDefaults = .standard,
                         samplesURL: URL = UsageSampleLog.defaultURL,
                         fileManager: FileManager = .default) {
        defaultsKeys.forEach(defaults.removeObject(forKey:))
        // A fixed file inside our own Application Support folder, never a
        // path read from elsewhere.
        if SafeFile.isRegularNonSymlink(samplesURL) {
            try? fileManager.removeItem(at: samplesURL)
        }
    }
}
