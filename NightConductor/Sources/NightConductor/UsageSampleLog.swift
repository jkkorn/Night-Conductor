import Foundation

/// A rolling history of weekly-percent readings per provider: the memory
/// behind "more than usual". Immutable: `appending` returns a new log.
///
/// Written to Application Support (not UserDefaults, which is meant for small
/// prefs). Only numbers and dates are stored, no session titles or content.
struct UsageSampleLog: Codable, Equatable {
    static let maxAge: TimeInterval = 8 * 86_400
    static let clockTolerance: TimeInterval = 60
    static let maxPerProvider = 2_000
    /// Unchanged readings are skipped, but one is kept every 15 minutes so the
    /// "last hour" window always has a starting point.
    static let heartbeat: TimeInterval = 15 * 60

    private(set) var byProvider: [String: [UsageSample]] = [:]

    func samples(for provider: ProviderID) -> [UsageSample] {
        byProvider[provider.rawValue] ?? []
    }

    func appending(_ reading: UsageSample, for provider: ProviderID, now: Date = Date()) -> UsageSampleLog {
        let latest = now.addingTimeInterval(Self.clockTolerance)
        let oldest = now.addingTimeInterval(-Self.maxAge)
        var copy = self
        let sample = Self.sanitized(reading)
        var list = samples(for: provider)
        // If the system clock moved back since the last poll, a future
        // tail must not cause every subsequent real observation to be dropped.
        if let last = list.last, last.at > latest {
            list.removeAll { $0.at > latest }
            copy.byProvider[provider.rawValue] = list
        }
        guard sample.at >= oldest, sample.at <= latest else { return copy }
        if let last = list.last {
            let unchanged = last.percent == sample.percent && last.resetsAt == sample.resetsAt
            let tooSoon = sample.at.timeIntervalSince(last.at) < Self.heartbeat
            if sample.at <= last.at || (unchanged && tooSoon) { return copy }
        }
        list.append(sample)
        list = Array(list.filter { $0.at >= oldest }.suffix(Self.maxPerProvider))
        copy.byProvider[provider.rawValue] = list
        return copy
    }

    // MARK: persistence

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Night Conductor/usage-samples.json")
    }

    /// The file is ours, but anyone can edit it: every percent is clamped
    /// again on the way in (a hand-written 1e308 would otherwise reach the
    /// forecast as an infinite rate), unknown providers are dropped, and each
    /// list is sorted and capped like `appending` keeps it.
    static func load(from url: URL = defaultURL, now: Date = Date()) -> UsageSampleLog {
        guard let data = SafeFile.readAll(url, maxBytes: 4 * 1024 * 1024),
              let log = try? JSONDecoder().decode(UsageSampleLog.self, from: data)
        else { return UsageSampleLog() }
        return log.sanitized(now: now)
    }

    func sanitized(now: Date = Date()) -> UsageSampleLog {
        let oldest = now.addingTimeInterval(-Self.maxAge)
        let latest = now.addingTimeInterval(Self.clockTolerance)
        var copy = UsageSampleLog()
        for (key, list) in byProvider where ProviderID(rawValue: key) != nil {
            let clean = list
                .filter { $0.at >= oldest && $0.at <= latest }
                .map(Self.sanitized)
                .sorted { $0.at < $1.at }
            copy.byProvider[key] = Array(clean.suffix(Self.maxPerProvider))
        }
        return copy
    }

    static func sanitized(_ sample: UsageSample) -> UsageSample {
        UsageSample(at: sample.at, percent: SafeFile.clampPercent(sample.percent),
                    resetsAt: sample.resetsAt.flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil })
    }

    func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic])
    }
}
