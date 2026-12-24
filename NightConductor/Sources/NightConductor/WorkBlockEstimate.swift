import Foundation

/// A scenario for continuous use at an observed busy-hour rate. A task's
/// actual cost depends on the model and work and is not observable here.
enum WorkBlockEstimate: Equatable, Sendable {
    case refresh
    case atLimit
    case renewsDuringBlock(Date)
    case limitBeforeRenewal(Date)
    case learning
    case estimate(projectedUsed: Double, tight: Bool)
    case scenarios(typical: Double, busy: Double)

    static let durations = [30, 60, 120, 240]

    static func evaluate(usage: ProviderUsage, assessment: BurnAssessment,
                         minutes: Int, now: Date, samples: [UsageSample] = []) -> WorkBlockEstimate {
        guard durations.contains(minutes), now.timeIntervalSinceReferenceDate.isFinite,
              usage.canAdvise(now: now) else { return .refresh }

        let used = usage.weekly.utilization
        if used == 100 { return .atLimit }
        guard let renewal = usage.weekly.resetsAt, let start = usage.windowStart,
              start <= usage.readAt, renewal.timeIntervalSince(start) <= WorkingPace.maxWindow else {
            return .refresh
        }
        let end = now.addingTimeInterval(Double(minutes) * 60)
        if let prediction = assessment.runsOutAt {
            guard usage.currentRunOut(prediction, now: now) != nil else { return .refresh }
            // The weekly forecast is independent of the busy-hour baseline.
            if prediction <= end {
                return renewal <= end ? .limitBeforeRenewal(renewal) : .estimate(projectedUsed: 100, tight: true)
            }
        }

        // Even a very busy last hour cannot establish a personal baseline.
        // A valid observed interval can use 100 points in as little as 45 min.
        let maxRate = 100 * BurnForecast.hour / BurnForecast.minRecentSpan
        let recent = assessment.recentRate ?? 0
        guard let usual = assessment.usualRate, usual > 0, usual <= maxRate,
              (0...maxRate).contains(recent) else {
            return renewal <= end ? .renewsDuringBlock(renewal) : .learning
        }

        let rate = max(usual, recent)
        if renewal <= end {
            // Only work before renewal draws on the current allowance.
            let reachesLimitFirst = rate * renewal.timeIntervalSince(now) > (100 - used) * BurnForecast.hour
            return reachesLimitFirst ? .limitBeforeRenewal(renewal) : .renewsDuringBlock(renewal)
        }
        let projected = used + rate * Double(minutes) / 60
        if let history = observedCosts(samples: samples, minutes: minutes, through: usage.readAt) {
            let typical = used + history.median
            let busy = max(projected, used + history.high)
            if typical < 100 {
                return .scenarios(typical: min(99, typical.rounded()),
                                  busy: busy >= 100 ? 100 : min(99, busy.rounded()))
            }
            return .estimate(projectedUsed: 100, tight: true)
        }
        if projected >= 100 { return .estimate(projectedUsed: 100, tight: true) }
        // Whole percentages only. Don't round an estimate into exhaustion.
        let displayed = min(99, projected.rounded())
        return .estimate(projectedUsed: displayed, tight: displayed >= ResetPlanner.nearLimit)
    }

    /// UsageSampleLog supplies ordered samples. Measure independent active
    /// blocks without projecting a single burst across several hours.
    static func observedCosts(samples: [UsageSample], minutes: Int, through end: Date)
        -> (median: Double, high: Double)? {
        guard durations.contains(minutes) else { return nil }
        let duration = Double(minutes * 60)
        let earliest = end.addingTimeInterval(-UsageSampleLog.maxAge)
        var start: UsageSample?
        var previous: UsageSample?
        var costs = [Double]()
        for s in samples {
            defer { previous = s }
            guard s.at >= earliest, s.at <= end, (0..<100).contains(s.percent),
                  let renewal = s.resetsAt, renewal.timeIntervalSinceReferenceDate.isFinite,
                  renewal > s.at, renewal.timeIntervalSince(s.at) <= WorkingPace.maxWindow else {
                // Hitting the cap can hide additional demand.
                start = nil
                continue
            }
            guard let first = start, let prior = previous, let original = first.resetsAt,
                  abs(original.timeIntervalSince(renewal)) <= 60, original > s.at,
                  s.percent >= prior.percent, s.at > prior.at, s.at.timeIntervalSince(prior.at) <= 25 * 60,
                  s.at.timeIntervalSince(first.at) <= duration + 300 else {
                start = s
                continue
            }
            guard s.at.timeIntervalSince(first.at) >= duration - 300 else { continue }
            if s.percent > first.percent { costs.append(s.percent - first.percent) }
            start = s
        }
        guard costs.count >= 8 else { return nil }
        let recent = costs.suffix(16).sorted()
        let mid = (recent[(recent.count - 1) / 2] + recent[recent.count / 2]) / 2
        return (mid, recent[Int(ceil(Double(recent.count) * 0.85)) - 1])
    }
}
