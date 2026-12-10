import XCTest
@testable import NightConductor

/// The words the Dials and Agenda looks show, kept truthful.
final class LookCopyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func row(_ provider: ProviderID, used: Double, evenPace: Double? = 50,
                     resetsIn: TimeInterval? = 3 * 86_400, advice: ResetAdvice = .none) -> PlannerRow {
        let usage = ProviderUsage(provider: provider, source: "Test", plan: nil,
                                  weekly: UsageWindow(utilization: used, resetsAt: resetsIn.map { now.addingTimeInterval($0) }),
                                  readAt: now)
        let a = BurnAssessment(evenPacePercent: evenPace, runsOutAt: nil, recentRate: nil, usualRate: nil,
                               isBurningHot: false)
        return PlannerRow(usage: usage, assessment: a, advice: advice)
    }

    func testNoRowsIsReading() {
        XCTAssertEqual(DialsCard.of(rows: [], bestMove: nil, now: now).title, "READING")
    }

    func testAllOnPaceIsAllGood() {
        let card = DialsCard.of(rows: [row(.claude, used: 20), row(.grok, used: 30)], bestMove: nil, now: now)
        XCTAssertEqual(card.title, "ALL GOOD")
    }

    func testAtLimitIsNeverAllGood() {
        let rows = [row(.claude, used: 100), row(.grok, used: 30)]
        let card = DialsCard.of(rows: rows, bestMove: nil, now: now)
        XCTAssertEqual(card.title, "HEADS UP")
        XCTAssertTrue(card.sentence.hasPrefix("Claude: At the weekly limit."), card.sentence)
    }

    func testMostUrgentRowWins() {
        // ChatGPT is close (urgency 2), Claude ahead (urgency 3): Claude is named.
        let rows = [row(.chatgpt, used: 55), row(.claude, used: 70)]
        let card = DialsCard.of(rows: rows, bestMove: nil, now: now)
        XCTAssertEqual(card.title, "HEADS UP")
        XCTAssertTrue(card.sentence.hasPrefix("Claude: Using allowance ahead of schedule"), card.sentence)
    }

    func testBestMoveStillLeads() {
        let move = row(.chatgpt, used: 99, advice: .coverShortfall(runsOutAt: now.addingTimeInterval(day), count: 2))
        let card = DialsCard.of(rows: [row(.claude, used: 100), move], bestMove: move, now: now)
        XCTAssertEqual(card.title, "BEST MOVE NOW")
        XCTAssertTrue(card.sentence.hasPrefix("ChatGPT: "), card.sentence)
    }

    func testDialLabelSaysUnknownResetTime() {
        let label = DialsAccessibility.label(row(.grok, used: 40, resetsIn: nil), now: now)
        XCTAssertEqual(label, "Grok: 40% used, renewal time unknown")
        XCTAssertFalse(label.contains("resets now"))
    }

    func testDialLabelCountsDown() {
        XCTAssertEqual(DialsAccessibility.label(row(.claude, used: 12, resetsIn: 2 * day), now: now),
                       "Claude: 12% used, resets in 2d")
    }

    func testShortfallWordingForOneReset() {
        XCTAssertEqual(AgendaLook.shortfallLine(available: 1), "use your free reset then")
        XCTAssertEqual(AgendaLook.shortfallLine(available: 3), "use 1 of 3 free resets then")
    }

    // QA: "all good" must not hide an old or missing reading.
    func testDialsNeverSaysAllGoodOverAnOldReading() {
        let now = Date()
        let old = ProviderUsage(provider: .grok, source: "Grok Bot", plan: nil,
                                weekly: UsageWindow(utilization: 40, resetsAt: now.addingTimeInterval(3 * 86_400)),
                                readAt: now.addingTimeInterval(-3 * 86_400))
        let row = PlannerRow(usage: old, assessment: .unknown, advice: .none)
        let card = DialsCard.of(rows: [row], bestMove: nil, now: now)
        XCTAssertNotEqual(card.title, "ALL GOOD")
        XCTAssertTrue(card.sentence.contains("out of date"), card.sentence)
    }
}

final class UnknownPaceCopyTests: XCTestCase {
    func testUnknownPaceIsNotReportedAsOnTrack() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = ProviderUsage(provider: .grok, source: "Grok Bot", plan: nil,
                                  weekly: UsageWindow(utilization: 40, resetsAt: nil), readAt: now)
        let row = PlannerRow(usage: usage, assessment: .unknown, advice: .none)
        XCTAssertEqual(UsageSummary.headline([(usage, .unknown)], now: now), "Grok’s pace isn’t known yet.")
        let card = DialsCard.of(rows: [row], bestMove: nil, now: now)
        XCTAssertNotEqual(card.title, "ALL GOOD")
        XCTAssertTrue(card.sentence.contains("isn’t known yet"))
    }

    func testUnknownAndKnownPaceAreReportedSeparately() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(3 * 86_400)
        let known = ProviderUsage(provider: .claude, source: "Claude Code", plan: nil,
                                  weekly: UsageWindow(utilization: 20, resetsAt: reset), readAt: now)
        let unknown = ProviderUsage(provider: .grok, source: "Grok Bot", plan: nil,
                                    weekly: UsageWindow(utilization: 40, resetsAt: nil), readAt: now)
        let assessment = BurnAssessment(evenPacePercent: 50, runsOutAt: nil, recentRate: nil,
                                        usualRate: nil, isBurningHot: false)
        XCTAssertEqual(UsageSummary.headline([(known, assessment), (unknown, .unknown)], now: now),
                       "Claude is on track. Grok’s pace isn’t known yet.")
    }
}
