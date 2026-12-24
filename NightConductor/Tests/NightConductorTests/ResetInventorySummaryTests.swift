import XCTest
@testable import NightConductor

final class ResetInventorySummaryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func grant(_ title: String, id: String = UUID().uuidString, expires: Date? = nil) -> FreeReset {
        FreeReset(id: id, title: title, expiresAt: expires)
    }

    func testFableInventoryDoesNotPromiseAWholeWeekReset() {
        let summary = ResetInventorySummary(resets: (1...3).map { grant("Fable reset", id: "\($0)") }, now: now)
        XCTAssertEqual(summary.count, 3)
        XCTAssertEqual(summary.label, "3 Fable resets")
        XCTAssertEqual(summary.accessibilityLabel, "3 Fable resets")
        XCTAssertEqual(summary.scopeNote, "A Fable reset gives back only the weekly usage spent on Fable.")
    }

    func testWeeklyAndModelScopesRemainSeparate() {
        let summary = ResetInventorySummary(resets: [grant("Fable reset"), grant("Weekly reset"),
                                                     grant("Fable reset"), grant("Fable reset")], now: now)
        XCTAssertEqual(summary.label, "1 weekly · 3 Fable")
        XCTAssertEqual(summary.accessibilityLabel, "1 weekly reset. 3 Fable resets")
        XCTAssertEqual(summary.scopeNote, "A Fable reset gives back only the weekly usage spent on Fable.")
    }

    func testFullAndWeeklyNamesArePreservedDespiteBothReplenishingTheWeek() {
        let summary = ResetInventorySummary(resets: [grant(" Full RESET "), grant("Weekly reset"),
                                                     grant("Rate limit reset")], now: now)
        XCTAssertEqual(summary.label, "1 full · 2 weekly")
        XCTAssertEqual(summary.accessibilityLabel, "1 full reset. 2 weekly resets")
        XCTAssertNil(summary.scopeNote)
        XCTAssertEqual(ResetInventorySummary(resets: [grant("Full reset")], now: now).label, "1 full reset")
        XCTAssertEqual(ResetInventorySummary.expiryLabel(for: grant("Full reset")), "full reset expires")
    }

    func testDifferentModelsRemainDistinctAndSorted() {
        let summary = ResetInventorySummary(resets: [grant("Sonnet reset"), grant("Fable reset"),
                                                     grant("Haiku reset"), grant("Opus reset")], now: now)
        XCTAssertEqual(summary.label, "1 Fable · 1 Haiku · 1 Opus · 1 Sonnet")
        XCTAssertEqual(summary.accessibilityLabel, "1 Fable reset. 1 Haiku reset. 1 Opus reset. 1 Sonnet reset")
    }

    func testUnknownTitlesNeverClaimWeeklyOrModelScope() {
        for title in ["", "Bonus credit", "Mystery reset", "Full discount", "Weekly gift"] {
            let summary = ResetInventorySummary(resets: [grant(title)], now: now)
            XCTAssertEqual(summary.label, "1 reset, scope unknown", title)
            XCTAssertEqual(summary.scopeNote, "Some reset scopes are unknown. Check the provider before using one.", title)
        }
        let mixed = ResetInventorySummary(resets: [grant("Full reset"), grant("Unknown")], now: now)
        XCTAssertEqual(mixed.label, "1 full · 1 unknown scope")
        XCTAssertEqual(mixed.accessibilityLabel, "1 full reset. 1 reset, scope unknown")
    }

    func testEmptyAndExpiredInventoriesDoNotInventAvailability() {
        let empty = ResetInventorySummary(resets: [], now: now)
        XCTAssertEqual(empty.count, 0)
        XCTAssertEqual(empty.label, "No free resets reported")
        XCTAssertNil(empty.scopeNote)
        let summary = ResetInventorySummary(resets: [grant("Full reset", expires: now),
                                                     grant("Fable reset", expires: now.addingTimeInterval(-1)),
                                                     grant("Opus reset", expires: Date(timeIntervalSince1970: .nan))], now: now)
        XCTAssertEqual(summary, empty)
        let live = ResetInventorySummary(resets: [grant("Fable reset", expires: now.addingTimeInterval(1))], now: now)
        XCTAssertEqual(live.label, "1 Fable reset")
    }

    private func row(_ usage: ProviderUsage) -> PlannerRow {
        PlannerRow(usage: usage, assessment: .unknown, advice: ResetPlanner.advice(for: usage, runsOutAt: nil, now: now))
    }

    func testChatGPTWithoutAnInventoryIsDistinctFromExplicitZero() {
        var usage = ProviderUsage(provider: .chatgpt, source: "Fixture", plan: nil,
                                  weekly: .init(utilization: 10, resetsAt: now.addingTimeInterval(86_400)), readAt: now)
        XCTAssertTrue(FreeResetLine.shown(row(usage)))
        XCTAssertTrue(FreeResetLine.text(row(usage), now: now).contains("unknown"))
        usage.resetInventoryReadAt = now
        XCTAssertTrue(FreeResetLine.text(row(usage), now: now).hasPrefix("No free resets reported"))
        usage.resetInventoryReadAt = now.addingTimeInterval(-86_401)
        XCTAssertTrue(FreeResetLine.text(row(usage), now: now).contains("unknown"))
    }

    func testClaudeDemoDoesNotDependOnLocalReaderPreferences() {
        let usage = ProviderUsage(provider: .claude, source: "Fixture", plan: nil,
                                  weekly: .init(utilization: 10, resetsAt: now.addingTimeInterval(86_400)), readAt: now)
        XCTAssertEqual(FreeResetLine.text(row(usage), now: now, isScreenshot: true),
                       ResetWatch.freeResetNote(provider: .claude, available: 0))
        let bonus = ClaudeUsagePage.HolidayBonus(multiplier: 2, endsOn: now.addingTimeInterval(10 * 86_400))
        XCTAssertTrue(FreeResetLine.holiday(bonus, now: now)?.hasPrefix("2× holiday usage ends") == true)
        XCTAssertNil(FreeResetLine.holiday(bonus, now: now.addingTimeInterval(12 * 86_400)))
    }

    func testGroupDistantFableExpiriesForDisplayWithoutLosingGrantIdentity() throws {
        let expiry = now.addingTimeInterval(76 * 86_400)
        var usage = ProviderUsage(provider: .claude, source: "Fixture", plan: nil,
                                  weekly: .init(utilization: 48, resetsAt: now.addingTimeInterval(86_400)), readAt: now)
        usage.freeResets = (1...3).map { grant("Fable reset", id: "\($0)", expires: expiry) }
        let text = FreeResetLine.text(row(usage), now: now)
        XCTAssertTrue(text.hasPrefix("All expire"), text)
        XCTAssertTrue(text.contains(expiry.formatted(.dateTime.month(.abbreviated).day().year().hour().minute())), text)
        usage.freeResets.append(grant("Sonnet reset", expires: expiry))
        usage.freeResets.append(grant("Fable reset", expires: expiry.addingTimeInterval(60)))
        let events = ResetPlanner.agenda(rows: [(usage, nil)], now: now)
        let shown = AgendaLook.displayEvents(events, usages: [usage])
        XCTAssertEqual(events.count, 6)
        XCTAssertEqual(shown.count, 4)
        XCTAssertTrue(shown.contains { $0.text == "Claude · 3 Fable resets expire" && $0.date == expiry })
        XCTAssertTrue(shown.contains { $0.text == "Claude Sonnet reset expires" })
        XCTAssertTrue(shown.contains { $0.text == "Claude Fable reset expires" })
    }
}
