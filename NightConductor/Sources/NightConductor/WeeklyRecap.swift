import Foundation

/// A recap of observations, not a token counter or a productivity score.
struct WeeklyRecap: Equatable, Sendable {
    let currentPeriod: DateInterval
    let previousPeriod: DateInterval
    let providers: [WeeklyProviderRecap]
    let activeDays: Int
    let comparison: WeeklyRecapComparison?
    let isLearning: Bool

    var headline: String {
        if let comparison {
            return "\(comparison.provider.displayName): \(comparison.label)"
        }
        if activeDays > 0 {
            return "\(activeDays) \(activeDays == 1 ? "day" : "days") with observed AI usage"
        }
        if !providers.isEmpty { return "No allowance increases observed yet" }
        return "Your AI week is taking shape"
    }

    var detail: String {
        if let comparison {
            return "\(Self.points(comparison.currentPoints)) allowance points observed this week, "
                + "versus \(Self.points(comparison.previousPoints)) at the same point last week."
        }
        let count = providers.filter { $0.observedPercentagePoints > 0 }.count
        if count > 0 {
            return "Across \(count) \(count == 1 ? "account" : "accounts"), from the readings saved on this Mac."
        }
        if !providers.isEmpty {
            return "Based on local readings. Gaps and resets are not reconstructed."
        }
        return "New readings will build your recap. A first percentage alone does not tell us how much you used this week."
    }

    var coverageNote: String {
        if isLearning {
            return "Learning your week. Comparisons need sufficient, comparable readings from both weeks. "
                + "Gaps are not filled in. Allowance points are not tokens or requests."
        }
        return "Observed allowance changes, compared with the same point last week. "
            + "Gaps are not filled in. Each account has its own allowance; these are not token totals."
    }

    static func points(_ value: Double) -> String {
        let text = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    static func make(log: UsageSampleLog, now: Date = Date(), calendar: Calendar = .current) -> WeeklyRecap {
        guard now.timeIntervalSinceReferenceDate.isFinite,
              let week = calendar.dateInterval(of: .weekOfYear, for: now),
              let previousNow = calendar.date(byAdding: .weekOfYear, value: -1, to: now),
              let previousWeek = calendar.dateInterval(of: .weekOfYear, for: previousNow)
        else { return empty }
        let current = DateInterval(start: week.start, end: now)
        let previous = DateInterval(start: previousWeek.start, end: previousNow)
        var rows: [WeeklyProviderRecap] = []
        var activeDates = Set<Date>()
        for provider in ProviderID.allCases {
            let samples = orderedSamples(log.samples(for: provider), from: previous.start, through: now)
            let currentObservation = observe(samples, during: current, calendar: calendar)
            let previousObservation = observe(samples, during: previous, calendar: calendar)
            guard currentObservation.pairCount > 0 else { continue }
            activeDates.formUnion(currentObservation.activeDates)
            let currentCoverage = currentObservation.coverage(in: current)
            let previousCoverage = previousObservation.coverage(in: previous)
            let comparable = hasComparableHistory(current: currentObservation, previous: previousObservation,
                                                  currentPeriod: current, previousPeriod: previous)
            let comparison: WeeklyRecapComparison?
            if comparable {
                comparison = WeeklyRecapComparison(provider: provider, currentPoints: currentObservation.points,
                                                     previousPoints: previousObservation.points)
            } else {
                comparison = nil
            }
            rows.append(WeeklyProviderRecap(provider: provider,
                                            observedPercentagePoints: currentObservation.points,
                                            previousPercentagePoints: previousObservation.points,
                                            observedDays: currentObservation.activeDates.count,
                                            coverage: currentCoverage, previousCoverage: previousCoverage,
                                            comparison: comparison, hasComparableHistory: comparable))
        }
        let highlight = rows.compactMap(\.comparison).sorted {
            if abs($0.percentChange) != abs($1.percentChange) {
                return abs($0.percentChange) > abs($1.percentChange)
            }
            return $0.provider.rawValue < $1.provider.rawValue
        }.first
        return WeeklyRecap(currentPeriod: current, previousPeriod: previous, providers: rows,
                           activeDays: activeDates.count, comparison: highlight,
                           isLearning: !rows.contains(where: \.hasComparableHistory))
    }

    static let maxObservationGap: TimeInterval = 2 * 3600
    static let minimumComparisonBaseline = 10.0
    static let minimumComparisonChange = 10.0
    static let minimumCoverage = 0.25
    static let minimumSampledDays = 2
    static let minimumPeriod: TimeInterval = 24 * 3600

    private static var empty: WeeklyRecap {
        let epoch = Date(timeIntervalSince1970: 0)
        return WeeklyRecap(currentPeriod: DateInterval(start: epoch, end: epoch),
                           previousPeriod: DateInterval(start: epoch, end: epoch),
                           providers: [], activeDays: 0, comparison: nil, isLearning: true)
    }

    private struct Observation {
        var points = 0.0
        var coveredSeconds: TimeInterval = 0
        var sampledDates = Set<Date>()
        var activeDates = Set<Date>()
        var pairCount = 0

        func coverage(in period: DateInterval) -> Double {
            period.duration > 0 ? min(1, coveredSeconds / period.duration) : 0
        }
    }

    private static func hasComparableHistory(current: Observation, previous: Observation,
                                             currentPeriod: DateInterval, previousPeriod: DateInterval) -> Bool {
        guard currentPeriod.duration >= minimumPeriod, previousPeriod.duration >= minimumPeriod,
              current.sampledDates.count >= minimumSampledDays,
              previous.sampledDates.count >= minimumSampledDays else { return false }
        let currentCoverage = current.coverage(in: currentPeriod)
        let previousCoverage = previous.coverage(in: previousPeriod)
        guard currentCoverage >= minimumCoverage, previousCoverage >= minimumCoverage else { return false }
        // Similar observation coverage avoids turning a newly installed app
        // or a long-offline Mac into a large apparent change in usage.
        return (0.8...1.25).contains(currentCoverage / previousCoverage)
    }

    static func orderedSamples(_ raw: [UsageSample], from start: Date, through now: Date) -> [UsageSample] {
        let valid = raw.filter {
            $0.at.timeIntervalSinceReferenceDate.isFinite && $0.at >= start && $0.at <= now
        }
        // Conflicting readings at one instant establish neither a delta nor
        // an order. Keep a barrier so the neighboring readings cannot bridge it.
        return Dictionary(grouping: valid, by: \.at).compactMap { _, values in
            guard let first = values.first else { return nil }
            guard values.allSatisfy({ $0 == first }) else {
                return UsageSample(at: first.at, percent: .nan, resetsAt: nil)
            }
            return first
        }.sorted { $0.at < $1.at }
    }

    static func observations(_ samples: [UsageSample], during period: DateInterval,
                             visit: (UsageSample, UsageSample, TimeInterval) -> Void) {
        for (before, after) in zip(samples, samples.dropFirst()) {
            let gap = after.at.timeIntervalSince(before.at)
            guard before.at >= period.start, after.at <= period.end,
                  gap > 0, gap <= maxObservationGap,
                  before.percent.isFinite, after.percent.isFinite,
                  (0...100).contains(before.percent), (0...100).contains(after.percent),
                  let beforeReset = before.resetsAt, let afterReset = after.resetsAt,
                  beforeReset.timeIntervalSinceReferenceDate.isFinite,
                  afterReset.timeIntervalSinceReferenceDate.isFinite,
                  abs(beforeReset.timeIntervalSince(afterReset)) <= 60,
                  before.at < beforeReset, after.at < min(beforeReset, afterReset),
                  after.percent >= before.percent else { continue }
            visit(before, after, gap)
        }
    }

    private static func observe(_ samples: [UsageSample], during period: DateInterval,
                                calendar: Calendar) -> Observation {
        var result = Observation()
        observations(samples, during: period) { before, after, gap in
            let delta = after.percent - before.percent
            result.points += delta
            result.coveredSeconds += gap
            result.pairCount += 1
            result.sampledDates.insert(calendar.startOfDay(for: before.at))
            result.sampledDates.insert(calendar.startOfDay(for: after.at))
            // This names the day a rising reading was observed, not the
            // unobservable exact moment work happened within the interval.
            if delta > 0 {
                // A midnight endpoint closes the preceding day's interval;
                // it must not invent activity on a day that has just begun.
                result.activeDates.insert(calendar.startOfDay(for: after.at.addingTimeInterval(-min(0.001, gap / 2))))
            }
        }
        return result
    }
}

struct WeeklyProviderRecap: Equatable, Identifiable, Sendable {
    let provider: ProviderID
    let observedPercentagePoints: Double
    let previousPercentagePoints: Double
    let observedDays: Int
    let coverage: Double
    let previousCoverage: Double
    let comparison: WeeklyRecapComparison?
    let hasComparableHistory: Bool

    var id: ProviderID { provider }
}

struct WeeklyRecapComparison: Equatable, Sendable {
    let provider: ProviderID
    let currentPoints: Double
    let previousPoints: Double

    init?(provider: ProviderID, currentPoints: Double, previousPoints: Double) {
        guard currentPoints.isFinite, currentPoints >= 0,
              previousPoints.isFinite,
              previousPoints + 0.000001 >= WeeklyRecap.minimumComparisonBaseline,
              abs(currentPoints - previousPoints) + 0.000001 >= WeeklyRecap.minimumComparisonChange,
              ((currentPoints / previousPoints - 1) * 100).isFinite else { return nil }
        self.provider = provider
        self.currentPoints = currentPoints
        self.previousPoints = previousPoints
    }

    var ratio: Double { currentPoints / previousPoints }
    var percentChange: Double { (ratio - 1) * 100 }

    var label: String {
        if ratio >= 2 {
            return "\(WeeklyRecap.points(ratio))× the observed allowance use"
        }
        let direction = percentChange >= 0 ? "more" : "less"
        return "\(WeeklyRecap.points(abs(percentChange)))% \(direction) observed allowance use"
    }
}
