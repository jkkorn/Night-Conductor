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
        XCTAssertTrue(s.contains("in 2d"), s)
        XCTAssertFalse(s.contains("% a day"), s)
        XCTAssertFalse(s.contains("\u{2014}"), "no em dashes")
    }

    func testOvernightRedeemByCopyKeepsExpiryDistinctAndAvoidsDailyTarget() {
        let renewal = now.addingTimeInterval(10 * 3600)
        let r = reset("overnight", expiresIn: 24 * 3600)
        let advice = advise(usage(77, resetsIn: 10 * 3600, resets: [r]))
        XCTAssertEqual(advice, .spendThenRedeem(reset: r, deadline: renewal, roomLeft: 23))
        let copy = ResetPlanner.sentence(advice, provider: .chatgpt, now: now)
        XCTAssertTrue(copy.contains("in 10h"), copy)
        XCTAssertTrue(copy.contains(renewal.formatted(.dateTime.weekday(.abbreviated).hour().minute())), copy)
        XCTAssertTrue(copy.contains("expires \(r.expiresAt!.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"), copy)
        XCTAssertFalse(copy.contains("% a day"), copy)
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

/// Regression tests for the independent review of the overhaul.
final class PlannerReviewFixTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    private func usage(_ used: Double, resetsIn: TimeInterval?, resets: [FreeReset]) -> ProviderUsage {
        var u = ProviderUsage(provider: .chatgpt, source: "ChatGPT account", plan: nil,
                              weekly: UsageWindow(utilization: used, resetsAt: resetsIn.map { now.addingTimeInterval($0) }),
                              readAt: now)
        u.freeResets = resets
        return u
    }

    // #1: a credit with no id gets the same id on every read.
    func testFallbackIdIsStableAcrossReads() {
        let block: [String: Any] = ["credits": [["status": "available", "expiresAt": NSNumber(value: 1_800_500_000)]]]
        let a = CodexAccountReader.freeResets(block, now: now).first?.id
        let b = CodexAccountReader.freeResets(block, now: now).first?.id
        XCTAssertNotNil(a)
        XCTAssertEqual(a, b)
    }

    // #2: in the carry window the sentence names the REAL expiry, not the renewal.
    func testCarryWindowSentenceNamesTheRealExpiry() {
        let expires = now.addingTimeInterval(4 * day)
        let r = FreeReset(id: "a", title: "Full reset", expiresAt: expires)
        let a = ResetPlanner.advice(for: usage(95, resetsIn: 3 * day, resets: [r]), runsOutAt: nil, now: now)
        let s = ResetPlanner.sentence(a, provider: .chatgpt, now: now)
        let expiryText = expires.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        XCTAssertTrue(s.contains("expires \(expiryText)"), s)
        XCTAssertTrue(s.contains("just after your week renews"), s)
    }

    // #3: no known renewal (old cached reading): a far-off reset isn't urgent.
    func testUnknownRenewalOnlyFlagsResetsExpiringSoon() {
        let far = FreeReset(id: "far", title: "Full reset", expiresAt: now.addingTimeInterval(40 * day))
        XCTAssertEqual(ResetPlanner.advice(for: usage(20, resetsIn: nil, resets: [far]), runsOutAt: nil, now: now),
                       .keep(count: 1, nextExpiry: far.expiresAt))
        let soon = FreeReset(id: "soon", title: "Full reset", expiresAt: now.addingTimeInterval(2 * day))
        guard case .spendThenRedeem = ResetPlanner.advice(for: usage(20, resetsIn: nil, resets: [soon]), runsOutAt: nil, now: now)
        else { return XCTFail("a reset expiring in 2 days is at risk") }
    }

    // #4: an expired reset is not counted.
    func testExpiredResetsAreNotCounted() {
        let gone = FreeReset(id: "gone", title: "Full reset", expiresAt: now.addingTimeInterval(-60))
        let live = FreeReset(id: "live", title: "Full reset", expiresAt: now.addingTimeInterval(30 * day))
        XCTAssertEqual(ResetPlanner.advice(for: usage(20, resetsIn: 3 * day, resets: [gone, live]), runsOutAt: nil, now: now),
                       .keep(count: 1, nextExpiry: live.expiresAt))
        let block: [String: Any] = ["credits": [["id": "x", "status": "available", "expiresAt": NSNumber(value: now.timeIntervalSince1970 - 60)]]]
        XCTAssertTrue(CodexAccountReader.freeResets(block, now: now).isEmpty)
    }

    // #6: two resets expiring at the same second have distinct agenda ids.
    func testAgendaIdsAreUniquePerReset() {
        let t = now.addingTimeInterval(30 * day)
        let u = usage(20, resetsIn: 3 * day, resets: [FreeReset(id: "a", title: "x", expiresAt: t),
                                                     FreeReset(id: "b", title: "x", expiresAt: t)])
        let ids = ResetPlanner.agenda(rows: [(u, nil)], now: now).map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count)
    }

    // #7: at the limit with no known renewal is not "nothing to do".
    func testAtLimitWithUnknownRenewal() {
        let r = FreeReset(id: "a", title: "Full reset", expiresAt: now.addingTimeInterval(30 * day))
        let a = ResetPlanner.advice(for: usage(100, resetsIn: nil, resets: [r]), runsOutAt: nil, now: now)
        XCTAssertEqual(a, .atLimit(wait: nil, count: 1))
        XCTAssertEqual(ResetPlanner.sentence(a, provider: .chatgpt, now: now), "At the limit. A free reset would get you going now.")
    }

    // #7: a run-out time already in the past (after sleep) is ignored.
    func testPastRunOutIsIgnored() {
        let r = FreeReset(id: "a", title: "x", expiresAt: now.addingTimeInterval(30 * day))
        let a = ResetPlanner.advice(for: usage(80, resetsIn: 3 * day, resets: [r]), runsOutAt: now.addingTimeInterval(-3600), now: now)
        XCTAssertEqual(a, .keep(count: 1, nextExpiry: r.expiresAt))
    }

    // #7: "1 of 1" never appears.
    func testSingleResetWording() {
        let s = ResetPlanner.sentence(.coverShortfall(runsOutAt: now.addingTimeInterval(day), count: 1), provider: .chatgpt, now: now)
        XCTAssertFalse(s.contains("1 of"), s)
    }

    // Every sentence: no em or en dashes, never claims to redeem.
    func testNoSentenceHasDashesOrClaimsToRedeem() {
        let r = FreeReset(id: "a", title: "x", expiresAt: now.addingTimeInterval(day))
        let all: [ResetAdvice] = [.none, .keep(count: 2, nextExpiry: nil),
                                  .spendThenRedeem(reset: r, deadline: now.addingTimeInterval(day), roomLeft: 30),
                                  .redeemWhenOut(reset: r, runsOutAt: now.addingTimeInterval(3600), deadline: now.addingTimeInterval(day)),
                                  .redeemNow(reset: r, deadline: now.addingTimeInterval(day)),
                                  .coverShortfall(runsOutAt: now.addingTimeInterval(day), count: 3),
                                  .atLimit(wait: day, count: 2), .atLimit(wait: nil, count: 1)]
        for a in all {
            let s = ResetPlanner.sentence(a, provider: .chatgpt, now: now)
            XCTAssertFalse(s.contains("\u{2014}") || s.contains("\u{2013}"), s)
            XCTAssertFalse(s.lowercased().contains("redeemed") || s.lowercased().contains("i'll use"), s)
        }
    }
}

final class MenuBarGiftTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let r = FreeReset(id: "a", title: "x", expiresAt: nil)

    func testGiftShowsOnlyWhenAResetNeedsUsingWithinTwoDays() {
        let soon = ResetAdvice.spendThenRedeem(reset: r, deadline: now.addingTimeInterval(36 * 3600), roomLeft: 40)
        let later = ResetAdvice.spendThenRedeem(reset: r, deadline: now.addingTimeInterval(4 * 86_400), roomLeft: 40)
        XCTAssertTrue(ResetPlanner.needsAttentionSoon(soon, now: now))
        XCTAssertFalse(ResetPlanner.needsAttentionSoon(later, now: now))
        XCTAssertTrue(ResetPlanner.needsAttentionSoon(.redeemNow(reset: r, deadline: now.addingTimeInterval(3600)), now: now))
        XCTAssertFalse(ResetPlanner.needsAttentionSoon(.keep(count: 2, nextExpiry: nil), now: now))
        XCTAssertFalse(ResetPlanner.needsAttentionSoon(.coverShortfall(runsOutAt: now.addingTimeInterval(3600), count: 1), now: now))
    }
}

/// The menu bar must never show a number that is no longer true.
final class MenuBarReadingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func claude(_ pct: Double, resetsIn: TimeInterval, readAgo: TimeInterval = 60) -> ProviderUsage {
        ProviderUsage(provider: .claude, source: "Claude Code", plan: nil,
                      weekly: UsageWindow(utilization: pct, resetsAt: now.addingTimeInterval(resetsIn)),
                      readAt: now.addingTimeInterval(-readAgo)).normalized(now: now)
    }

    // The screenshot bug: the week reset after the last reading, but the
    // menu bar kept saying 100%.
    func testAWeekThatResetSinceTheReadingShowsAQuestionMark() {
        let r = MenuBarReading.of(claude(100, resetsIn: -3600, readAgo: 2 * 86_400), signInExpired: true, now: now)
        XCTAssertNil(r.percent)
        XCTAssertEqual(r.text, "?")
        XCTAssertTrue(r.help.contains("reset"), r.help)
    }

    func testFreshReadingShowsTheNumber() {
        let r = MenuBarReading.of(claude(42, resetsIn: 86_400), signInExpired: false, now: now)
        XCTAssertEqual(r.percent, 42)
        XCTAssertEqual(r.text, "42%")
        XCTAssertFalse(r.isDimmed)
    }

    func testExpiredSignInDimsTheNumber() {
        let r = MenuBarReading.of(claude(42, resetsIn: 86_400), signInExpired: true, now: now)
        XCTAssertTrue(r.isDimmed)
        XCTAssertTrue(r.help.contains("sign-in"), r.help)
    }

    func testDayOldReadingIsDimmed() {
        XCTAssertTrue(MenuBarReading.of(claude(42, resetsIn: 3 * 86_400, readAgo: 2 * 86_400), signInExpired: false, now: now).isDimmed)
    }
}

/// design-review FINDING-002: advice must fit the user's real pace.
final class RealisticAdviceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    // The live case: 23% used 5.3 days in (about 4% a day); 77% left with 1.7
    // days to go would need 46% a day. Say it will likely go unused.
    func testUnreachableSpendSaysLikelyUnused() {
        let renews = now.addingTimeInterval(1.7 * day)
        var u = ProviderUsage(provider: .chatgpt, source: "ChatGPT account", plan: nil,
                              weekly: UsageWindow(utilization: 23, resetsAt: renews), readAt: now)
        let r = FreeReset(id: "a", title: "Full reset", expiresAt: renews.addingTimeInterval(2.4 * day))
        u.freeResets = [r]
        let advice = ResetPlanner.advice(for: u, runsOutAt: nil, now: now)
        let s = ResetPlanner.sentence(advice, provider: .chatgpt, now: now, usage: u)
        XCTAssertTrue(s.contains("likely go unused"), s)
        XCTAssertTrue(s.contains("4% a day"), s)
        XCTAssertFalse(s.contains("46% a day"), s)
    }

    // A reachable target keeps the plain spend-then-redeem advice.
    func testReachableSpendKeepsThePlan() {
        let renews = now.addingTimeInterval(3 * day)
        var u = ProviderUsage(provider: .chatgpt, source: "ChatGPT account", plan: nil,
                              weekly: UsageWindow(utilization: 70, resetsAt: renews), readAt: now)
        u.freeResets = [FreeReset(id: "a", title: "Full reset", expiresAt: renews)]
        let advice = ResetPlanner.advice(for: u, runsOutAt: nil, now: now)
        let s = ResetPlanner.sentence(advice, provider: .chatgpt, now: now, usage: u)
        XCTAssertTrue(s.contains("30% available"), s)
        XCTAssertFalse(s.contains("unused"), s)
    }
}
