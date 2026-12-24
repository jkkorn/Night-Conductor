import XCTest
@testable import NightConductor

final class BuilderProfileTests: XCTestCase {
    private func calendar(_ zone: String = "UTC") -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: zone)!
        return value
    }

    private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar().date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func pair(_ start: Date, from: Double = 10, to: Double = 12,
                      seconds: TimeInterval = 600) -> [UsageSample] {
        let reset = start.addingTimeInterval(86_400)
        return [UsageSample(at: start, percent: from, resetsAt: reset),
                UsageSample(at: start.addingTimeInterval(seconds), percent: to, resetsAt: reset)]
    }

    private func profile(_ rows: [ProviderID: [UsageSample]], now: Date? = nil,
                         zone: String = "UTC") throws -> BuilderProfile {
        // Exercise out-of-order and conflicting saved readings, which appending() would discard.
        let keyed = Dictionary(uniqueKeysWithValues: rows.map { ($0.key.rawValue, $0.value) })
        let log = try JSONDecoder().decode(UsageSampleLog.self, from: JSONEncoder().encode(["byProvider": keyed]))
        return BuilderProfile.make(log: log, now: now ?? date(15, 12), calendar: calendar(zone))
    }

    func testOnlyCompletedLocalDaysAndMidnightClosesThePreviousDay() throws {
        let before = pair(date(1, 2, 45)) // Still November 30 in São Paulo.
        let first = pair(date(1, 3))
        let last = pair(date(15, 2, 50), to: 15)
        let today = pair(date(15, 5), to: 100)
        let p = try profile([.claude: today + last + first + before], zone: "America/Sao_Paulo")
        XCTAssertEqual(p.dates.count, 14)
        XCTAssertEqual(p.dates.first, date(1, 3))
        XCTAssertEqual(p.dates.last, date(14, 3))
        let row = try XCTUnwrap(p.tracks.first)
        XCTAssertEqual(row.daily[0], 2)
        XCTAssertEqual(row.daily[13], 5)
        XCTAssertEqual(row.peak?.index, 13)
        XCTAssertEqual(p.hourlyDays[23], 1)
        XCTAssertEqual(p.activeDays, 2)
        XCTAssertEqual(p.longestRun, 1)
        XCTAssertEqual(p.limitEvents, 0)
    }

    func testQuietPairsDifferFromMissingConflictingAndResetReadings() throws {
        let reset = date(6)
        func sample(_ day: Int, _ minute: Int, _ percent: Double, _ deadline: Date? = nil) -> UsageSample {
            UsageSample(at: date(day, 9, minute), percent: percent, resetsAt: deadline ?? reset)
        }
        let rows = [
            sample(1, 0, 10), sample(1, 10, 10),
            sample(2, 0, 10), sample(2, 5, 20), sample(2, 5, 99), sample(2, 10, 100),
            sample(3, 0, 92), sample(3, 10, 3), sample(3, 20, 70, date(7)),
            sample(4, 0, 70), sample(4, 5, -1), sample(4, 10, 100),
            sample(5, 0, 70), sample(5, 10, 75), sample(5, 10, 75)
        ] + pair(date(8, 1), to: 100, seconds: 7201)
        let p = try profile([.chatgpt: rows, .grok: [sample(1, 10, 100)]])
        XCTAssertEqual(p.tracks.map(\.id), [.chatgpt])
        let row = try XCTUnwrap(p.tracks.first)
        XCTAssertEqual(Array(row.daily.prefix(5)), [0, nil, nil, nil, 5])
        XCTAssertNil(row.daily[7])
        XCTAssertEqual(row.activeDays, 1)
        XCTAssertEqual(p.limitEvents, 0)
        XCTAssertEqual(p.hourlyDays.reduce(0, +), 1)
    }

    func testManyToolsAndReadingsCountOncePerHourPerDay() throws {
        let days = [1, 2, 4, 5, 6]
        let activity = days.flatMap { pair(date($0, 9)) }
        let p = try profile([.claude: activity + pair(date(1, 9, 30)), .chatgpt: activity, .grok: activity])
        XCTAssertEqual(p.hourlyDays[9], days.count)
        XCTAssertEqual(p.frequentHours, [9])
        XCTAssertEqual(p.mixedDays, days.count)
        XCTAssertEqual(p.trioDays, days.count)
        XCTAssertEqual(p.longestRun, 3)
        XCTAssertEqual(p.pattern, .conductor)
    }

    func testSparseOrCoarseReadingsCannotClaimAnHourlyPattern() throws {
        let rows = (1...3).flatMap { day in [1, 2, 3].flatMap { pair(date(day, $0)) } }
        let few = try profile([.chatgpt: rows, .claude: rows, .grok: rows])
        XCTAssertTrue(few.isLearning)
        XCTAssertEqual(few.pattern, .learning)
        let coarse = (1...8).flatMap { pair(date($0, 1), seconds: 1801) }
        let p = try profile([.claude: coarse])
        XCTAssertEqual(p.activeDays, 8)
        XCTAssertTrue(p.frequentHours.isEmpty)
        XCTAssertEqual(p.hourlyDays.reduce(0, +), 0)
        XCTAssertEqual(p.pattern, .rhythm)
        XCTAssertEqual(try profile([:]).activeDays, 0)
    }

    func testPatternNeedsEnoughDistinctActiveHoursAndAStrictMajority() throws {
        let night = (1...8).flatMap { pair(date($0, 1)) }
        let morning = (1...8).flatMap { pair(date($0, 8)) }
        XCTAssertEqual(try profile([.claude: night]).pattern, .late)
        XCTAssertEqual(try profile([.claude: morning]).pattern, .early)
        let tie = try profile([.claude: night + morning])
        XCTAssertEqual(tie.pattern, .rhythm)
        XCTAssertEqual(tie.frequentHours, [1, 8])
        let short = (1...7).flatMap { pair(date($0, 1)) }
        XCTAssertEqual(try profile([.claude: short]).pattern, .rhythm)
        XCTAssertEqual(try profile([.claude: short, .grok: short]).pattern, .duo)
        let regular = (1...10).flatMap { pair(date($0, 14)) }
        XCTAssertEqual(try profile([.claude: regular]).pattern, .regular)
    }

    func testOneUnusualDayDoesNotDefineARecurringSchedule() throws {
        let daytime = (2...4).flatMap { pair(date($0, 14)) }
        for hours in [0...4, 5...9] {
            let spike = hours.flatMap { pair(date(1, $0)) }
            XCTAssertEqual(try profile([.claude: spike + daytime]).pattern, .rhythm)
        }
    }

    func testFallBackDeduplicatesRepeatedLocalHourAndSpringForwardSkipsTwoAM() throws {
        let zone = "America/New_York"
        let fall = try profile([.claude: pair(ISO.parse("2026-11-01T05:10:00Z")!)
                                     + pair(ISO.parse("2026-11-01T06:10:00Z")!)],
                               now: ISO.parse("2026-11-02T10:00:00Z")!, zone: zone)
        XCTAssertEqual(fall.hourlyDays[1], 1)
        XCTAssertEqual(fall.tracks.first?.daily[13], 4)
        let spring = try profile([.claude: pair(ISO.parse("2026-03-08T06:10:00Z")!)
                                       + pair(ISO.parse("2026-03-08T07:10:00Z")!)],
                                 now: ISO.parse("2026-03-09T10:00:00Z")!, zone: zone)
        XCTAssertEqual(Array(spring.hourlyDays[1...3]), [1, 0, 1])
        XCTAssertEqual(spring.dates.last, ISO.parse("2026-03-08T05:00:00Z"))
    }

    func testMidnightClockJumpDoesNotMovePreviousDaysToOneAM() throws {
        let p = try profile([.grok: pair(ISO.parse("2018-11-03T03:10:00Z")!)],
                            now: ISO.parse("2018-11-04T12:00:00Z")!, zone: "America/Sao_Paulo")
        XCTAssertEqual(p.dates.last, ISO.parse("2018-11-03T03:00:00Z"))
        XCTAssertEqual(p.tracks.first?.daily[13], 2)
    }

    func testFollowUpMustBeAnotherAccountsEntireRisingPairWithinTwoHours() throws {
        let hit = pair(date(7, 9, 50), from: 98, to: 100)
        let flat = pair(date(7, 10, 15), from: 100, to: 100)
        let same = pair(date(7, 11))
        let overlapping = pair(date(7, 9, 55))
        let late = pair(date(7, 11, 50), seconds: 601)
        let missed = try profile([.claude: hit + flat + same, .chatgpt: overlapping + late])
        XCTAssertEqual(missed.limitEvents, 1)
        XCTAssertEqual(missed.followedByOtherUse, 0)
        let boundary = pair(date(7, 11, 50))
        let exact = try profile([.claude: hit, .chatgpt: boundary])
        XCTAssertEqual(exact.followedByOtherUse, 1)
        let several = try profile([.claude: hit, .chatgpt: overlapping + boundary, .grok: pair(date(7, 10))])
        XCTAssertEqual(several.followedByOtherUse, 1)
    }

    func testLateCapAcceptsObservedFollowUpTodayWithoutCountingTodayAsAnActiveDay() throws {
        let hit = pair(date(14, 23, 20), from: 99, to: 100)
        let after = pair(date(15, 0, 10), to: 100)
        let rows: [ProviderID: [UsageSample]] = [.claude: hit, .chatgpt: after]
        XCTAssertEqual(try profile(rows, now: date(15, 0, 15)).followedByOtherUse, 0)
        let p = try profile(rows)
        XCTAssertEqual(p.followedByOtherUse, 1)
        XCTAssertEqual(p.limitEvents, 1)
        XCTAssertEqual(p.tracks.map(\.id), [.claude])
        XCTAssertEqual(p.tracks.first?.limitDays, 1)
        XCTAssertEqual(p.hourlyDays[0], 0)
        XCTAssertEqual(p.activeDays, 1)
        XCTAssertEqual(p.mixedDays, 0)
    }
}
