import XCTest
@testable import NightConductor

final class ResetPlannerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func usage(_ used: Double, resetsIn: TimeInterval, resets: [FreeReset] = []) -> ProviderUsage {
        var u = ProviderUsage(provider: .chatgpt, source: "ChatGPT account", plan: "Pro",
                              weekly: UsageWindow(utilization: used, resetsAt: now.addingTimeInterval(resetsIn)),
                              readAt: now)
        u.freeResets = resets
        return u
    }

    private func reset(_ id: String, expiresIn: TimeInterval?) -> FreeReset {
        FreeReset(id: id, title: "Full reset", expiresAt: expiresIn.map { now.addingTimeInterval($0) })
    }

    private func advise(_ u: ProviderUsage, runsOutAt: Date? = nil) -> ResetAdvice {
        ResetPlanner.advice(for: u, runsOutAt: runsOutAt, now: now)
    }

    func testNoFreeResetsNoAdvice() {
        XCTAssertEqual(advise(usage(40, resetsIn: 3 * day)), .none)
    }

    // Outlives this week by plenty: nothing to do.
    func testAResetThatOutlivesTheWeekIsKept() {
        let r = reset("a", expiresIn: 9 * day)
        XCTAssertEqual(advise(usage(40, resetsIn: 3 * day, resets: [r])), .keep(count: 1, nextExpiry: r.expiresAt))
    }

    // Expires before the week renews: spend what's left, then redeem before it lapses.
    func testExpiringBeforeTheWeekRenewsMeansSpendThenRedeem() {
        let r = reset("a", expiresIn: 2 * day)
        let a = advise(usage(60, resetsIn: 5 * day, resets: [r]))
        XCTAssertEqual(a, .spendThenRedeem(reset: r, deadline: r.expiresAt!, roomLeft: 40))
    }

    // Expires shortly AFTER the natural reset: by then the new week is barely
    // used, so the reset would be wasted. Redeem it before the natural reset.
    func testExpiringJustAfterTheNaturalResetUsesTheNaturalResetAsDeadline() {
        let r = reset("a", expiresIn: 4 * day)
        let a = advise(usage(50, resetsIn: 3 * day, resets: [r]))
        XCTAssertEqual(a, .spendThenRedeem(reset: r, deadline: now.addingTimeInterval(3 * day), roomLeft: 50))
    }

    // At risk, and you'll run out before the deadline anyway: use it then.
    // (The real account on 2026-12-03: 10% used, runs out Tue, reset lapses
    // 2.5 days into next week.)
    func testRunningOutBeforeTheDeadlineSaysUseItThen() {
        let r = reset("a", expiresIn: 9 * day)
        let out = now.addingTimeInterval(4 * day)
        XCTAssertEqual(advise(usage(10, resetsIn: 6.5 * day, resets: [r]), runsOutAt: out),
                       .redeemWhenOut(reset: r, runsOutAt: out, deadline: now.addingTimeInterval(6.5 * day)))
    }

    // Near the limit with an at-risk reset: use it now.
    func testNearTheLimitWithAnExpiringResetRedeemsNow() {
        let r = reset("a", expiresIn: 1 * day)
        XCTAssertEqual(advise(usage(93, resetsIn: 4 * day, resets: [r])), .redeemNow(reset: r, deadline: r.expiresAt!))
    }

    // The earliest deadline wins when several are at risk.
    func testEarliestDeadlineWins() {
        let late = reset("late", expiresIn: 2.5 * day), soon = reset("soon", expiresIn: 1 * day)
        guard case .spendThenRedeem(let picked, _, _) = advise(usage(30, resetsIn: 6 * day, resets: [late, soon]))
        else { return XCTFail("expected spendThenRedeem") }
        XCTAssertEqual(picked.id, "soon")
    }

    // Running out before the reset, with a reset to spare: use one then.
    func testShortfallSuggestsUsingAResetWhenYouRunOut() {
        let r = reset("a", expiresIn: 20 * day)
        let out = now.addingTimeInterval(1 * day)
        XCTAssertEqual(advise(usage(80, resetsIn: 4 * day, resets: [r]), runsOutAt: out),
                       .coverShortfall(runsOutAt: out, count: 1))
    }

    // Already at the limit with days to wait and a reset to spare.
    func testAtTheLimitWithDaysToWaitSuggestsUsingOne() {
        let r = reset("a", expiresIn: 20 * day)
        XCTAssertEqual(advise(usage(100, resetsIn: 2 * day, resets: [r])), .atLimit(wait: 2 * day, count: 1))
    }

    // At the limit but the week renews within a few hours: just wait.
    func testAtTheLimitNearTheResetSaysWait() {
        let r = reset("a", expiresIn: 20 * day)
        XCTAssertEqual(advise(usage(100, resetsIn: 3 * 3600, resets: [r])), .keep(count: 1, nextExpiry: r.expiresAt))
    }

    // A reset with no known expiry is never treated as at risk.
    func testUnknownExpiryIsKept() {
        XCTAssertEqual(advise(usage(60, resetsIn: 3 * day, resets: [reset("a", expiresIn: nil)])),
                       .keep(count: 1, nextExpiry: nil))
    }

    func testSpendSentenceSaysHowMuchAndBy() {
        let r = reset("a", expiresIn: 2 * day)
        let s = ResetPlanner.sentence(.spendThenRedeem(reset: r, deadline: r.expiresAt!, roomLeft: 40), provider: .chatgpt, now: now)
        XCTAssertTrue(s.contains("40%"), s)
        XCTAssertTrue(s.contains("20% a day"), s)
        XCTAssertFalse(s.contains("\u{2014}"), "no em dashes")
    }

    func testAgendaIsSortedAndIncludesExpiries() {
        let r = reset("a", expiresIn: 2 * day)
        let u = usage(60, resetsIn: 5 * day, resets: [r])
        let events = ResetPlanner.agenda(rows: [(u, nil)], now: now)
        XCTAssertEqual(events.map(\.date), events.map(\.date).sorted())
        XCTAssertTrue(events.contains { $0.kind == .redeemBy })
        XCTAssertTrue(events.contains { $0.kind == .weekResets })
    }
}

final class LapseAlertTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAlertsOnlyInsideTheLastDayAndOncePerReset() {
        let r = FreeReset(id: "a", title: "Full reset", expiresAt: nil)
        let soon = ResetAdvice.spendThenRedeem(reset: r, deadline: now.addingTimeInterval(20 * 3600), roomLeft: 30)
        let later = ResetAdvice.spendThenRedeem(reset: r, deadline: now.addingTimeInterval(40 * 3600), roomLeft: 30)
        XCTAssertEqual(ResetPlanner.lapseAlertKey(soon, provider: .chatgpt, sent: [], now: now), "chatgpt-a")
        XCTAssertNil(ResetPlanner.lapseAlertKey(later, provider: .chatgpt, sent: [], now: now))
        XCTAssertNil(ResetPlanner.lapseAlertKey(soon, provider: .chatgpt, sent: ["chatgpt-a"], now: now))
        XCTAssertNil(ResetPlanner.lapseAlertKey(.keep(count: 1, nextExpiry: nil), provider: .chatgpt, sent: [], now: now))
    }
}
