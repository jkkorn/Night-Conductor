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

    static let durations = [30, 60, 120, 240]

    static func evaluate(usage: ProviderUsage, assessment: BurnAssessment,
                         minutes: Int, now: Date) -> WorkBlockEstimate {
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
        if projected >= 100 {
            return .estimate(projectedUsed: 100, tight: true)
        }
        // Whole percentages only. Don't round an estimate into exhaustion.
        let displayed = min(99, projected.rounded())
        return .estimate(projectedUsed: displayed, tight: displayed >= ResetPlanner.nearLimit)
    }
}
