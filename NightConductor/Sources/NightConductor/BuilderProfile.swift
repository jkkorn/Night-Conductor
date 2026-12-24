import Foundation

/// A rolling, local snapshot. A meter increase is evidence of account activity,
/// including remote agents. It cannot tell us whether a person was at the keyboard.
struct BuilderProfile: Equatable, Sendable {
    static let dayCount = 14
    struct Track: Equatable, Identifiable, Sendable {
        let id: ProviderID
        let daily: [Double?] // nil means no comparable pair
        let limitDays: Int
        var activeDays: Int { daily.filter { ($0 ?? 0) > 0 }.count }
        var peak: (index: Int, points: Double)? {
            daily.enumerated().compactMap { i, value -> (Int, Double)? in
                guard let value, value > 0 else { return nil }
                return (i, value)
            }.max { $0.1 < $1.1 }
        }
    }

    let dates: [Date]
    let tracks: [Track]
    let hourlyDays: [Int]
    let lateDays: Int
    let earlyDays: Int
    let daysByCount: [Int]
    let longestRun: Int
    let limitEvents: Int
    let followedByOtherUse: Int
    var activeDays: Int { daysByCount.filter { $0 > 0 }.count }
    var mixedDays: Int { daysByCount.filter { $0 >= 2 }.count }
    var trioDays: Int { daysByCount.filter { $0 >= 3 }.count }
    var isLearning: Bool { activeDays < 4 }

    /// An hour counts at most once per day, even with several tools active.
    var frequentHours: [Int] {
        guard let high = hourlyDays.max(), high >= 3 else { return [] }
        return hourlyDays.indices.filter { hourlyDays[$0] == high }
    }

    enum Pattern: String {
        case learning = "Taking shape"
        case conductor = "The Conductor"
        case late = "Night Owl"
        case early = "Early Bird"
        case duo = "Double Act"
        case regular = "The Regular"
        case rhythm = "My AI rhythm"
    }
    var title: String { pattern.rawValue }
    var pattern: Pattern {
        if isLearning { return .learning }
        if trioDays * 2 >= activeDays { return .conductor }
        let total = hourlyDays.reduce(0, +)
        if total >= 8 {
            let late = hourlyDays.prefix(5).reduce(0, +) + hourlyDays.suffix(2).reduce(0, +)
            if lateDays >= 3, late * 2 > total { return .late }
            if earlyDays >= 3, hourlyDays[5..<10].reduce(0, +) * 2 > total { return .early }
        }
        if mixedDays * 2 >= activeDays { return .duo }
        if activeDays >= 10 { return .regular }
        return .rhythm
    }

    var explanation: String {
        switch pattern {
        case .conductor:
            return "All three tools were active on \(trioDays) of \(activeDays) days."
        case .late:
            return "Over half the active hours we saw fell between 10 PM and 5 AM."
        case .early:
            return "Over half the active hours we saw fell between 5 AM and 10 AM."
        case .duo:
            return "Multiple tools on \(mixedDays) of \(activeDays) active days."
        case .regular:
            return "Usage rose on \(activeDays) of the past 14 complete days."
        case .learning:
            return "Four days with measured activity unlock a pattern. Today counts after midnight."
        case .rhythm:
            return "Your longest run was \(longestRun) \(longestRun == 1 ? "day" : "days") with measured activity."
        }
    }

    var dateRange: String {
        guard let start = dates.first, let end = dates.last else { return "Last 14 complete days" }
        let format = Date.FormatStyle().month(.abbreviated).day()
        return "\(start.formatted(format)) – \(end.formatted(format.year()))"
    }

    var peakNote: String {
        guard !isLearning, let first = frequentHours.first else { return "Still learning your busiest hours" }
        let shown = frequentHours.prefix(2).map { String(format: "%02d:00", $0) }.joined(separator: " & ")
        let more = frequentHours.count > 2 ? " + \(frequentHours.count - 2) more" : ""
        return "\(shown)\(more) · \(hourlyDays[first]) days"
    }

    var insight: String {
        if isLearning { return "Keep Night Conductor open to build a record of how your allowances change." }
        if limitEvents > 0 {
            let lead = limitEvents == 1 ? "A meter reached 100% once." : "Your meters reached 100% \(limitEvents) times."
            let tail = followedByOtherUse == 0 ? "" :
                " Another account showed activity within two hours on \(followedByOtherUse) of \(limitEvents) occasions."
            if let first = frequentHours.first, let last = frequentHours.last, last - first <= 3 {
                return lead + tail + " Before your usual " + String(format: "%02d:00", first)
                    + " rush, check the Busy estimate in Plan a work block."
            }
            return lead + tail + " Before a long run, check the Busy estimate in Plan a work block."
        }
        return "No climbs to 100% were observed. Check the reset dates before choosing a tool for a long task."
    }

    static func make(log: UsageSampleLog, now: Date = Date(), calendar: Calendar = .current) -> BuilderProfile {
        let empty = BuilderProfile(dates: [], tracks: [], hourlyDays: Array(repeating: 0, count: 24),
                                   lateDays: 0, earlyDays: 0, daysByCount: [], longestRun: 0,
                                   limitEvents: 0, followedByOtherUse: 0)
        guard now.timeIntervalSince1970.isFinite else { return empty }
        let end = calendar.startOfDay(for: now)
        let dates = (-dayCount..<0).compactMap {
            calendar.date(byAdding: .day, value: $0, to: end).map(calendar.startOfDay(for:))
        }
        guard dates.count == dayCount, let start = dates.first, start < end else { return empty }
        let period = DateInterval(start: start, end: min(now, end.addingTimeInterval(7200)))
        var counts = Array(repeating: 0, count: dayCount)
        var hours = Array(repeating: Set<Int>(), count: 24)
        var tracks = [Track]()
        var caps = [(ProviderID, Date)]()
        var activity = [ProviderID: [(start: Date, end: Date)]]()
        for provider in ProviderID.allCases {
            let samples = WeeklyRecap.orderedSamples(log.samples(for: provider), from: start, through: period.end)
            var daily = [Double?](repeating: nil, count: dayCount)
            var capDays = Set<Int>()
            WeeklyRecap.observations(samples, during: period) { before, after, gap in
                let delta = after.percent - before.percent
                // A late cap's follow-up can cross midnight, but the profile's
                // daily totals always exclude today's partial observations.
                if delta > 0 { activity[provider, default: []].append((before.at, after.at)) }
                guard after.at <= end else { return }
                let observed = after.at.addingTimeInterval(-min(0.001, gap / 2))
                guard let index = dates.lastIndex(where: { $0 <= observed }) else { return }
                daily[index] = (daily[index] ?? 0) + delta
                guard delta > 0 else { return }
                // Coarser observations are useful for daily totals, not hourly rhythms.
                if gap <= 1800 {
                    hours[calendar.component(.hour, from: observed)].insert(index)
                }
                if after.percent == 100 {
                    capDays.insert(index)
                    caps.append((provider, after.at))
                }
            }
            if daily.contains(where: { $0 != nil }) {
                for i in daily.indices where (daily[i] ?? 0) > 0 { counts[i] += 1 }
                tracks.append(Track(id: provider, daily: daily, limitDays: capDays.count))
            }
        }
        var longest = 0, run = 0
        for count in counts {
            run = count > 0 ? run + 1 : 0
            longest = max(longest, run)
        }
        // No inferred switches. Only count a later pair entirely after the cap.
        let followUps = caps.filter { provider, cap in
            activity.contains { other, periods in
                guard other != provider else { return false }
                let first = periods.partitioningAfter(cap)
                return first < periods.count && periods[first].end.timeIntervalSince(cap) <= 7200
            }
        }.count
        let lateDays = (hours.prefix(5) + hours.suffix(2)).reduce(into: Set<Int>()) { $0.formUnion($1) }
        let earlyDays = hours[5..<10].reduce(into: Set<Int>()) { $0.formUnion($1) }
        return BuilderProfile(dates: dates, tracks: tracks, hourlyDays: hours.map(\.count),
                              lateDays: lateDays.count, earlyDays: earlyDays.count,
                              daysByCount: counts, longestRun: longest, limitEvents: caps.count,
                              followedByOtherUse: followUps)
    }
}

private extension Array where Element == (start: Date, end: Date) {
    func partitioningAfter(_ date: Date) -> Int {
        var low = startIndex, high = endIndex
        while low < high {
            let mid = low + (high - low) / 2
            if self[mid].start < date { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
