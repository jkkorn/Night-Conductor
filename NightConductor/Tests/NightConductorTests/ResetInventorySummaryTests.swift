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
        XCTAssertEqual(summary.scopeNote, "Fable only; does not reset the whole week.")
    }

    func testWeeklyAndModelScopesRemainSeparate() {
        let summary = ResetInventorySummary(resets: [grant("Fable reset"), grant("Weekly reset"),
                                                     grant("Fable reset"), grant("Fable reset")], now: now)
        XCTAssertEqual(summary.label, "1 weekly · 3 Fable")
        XCTAssertEqual(summary.accessibilityLabel, "1 weekly reset. 3 Fable resets")
        XCTAssertEqual(summary.scopeNote, "Model resets do not reset the whole week.")
    }

    func testKnownWholeWeekTitlesAreGroupedAndNormalized() {
        let summary = ResetInventorySummary(resets: [grant(" Full RESET "), grant("Weekly reset"),
                                                     grant("Rate limit reset")], now: now)
        XCTAssertEqual(summary.label, "3 weekly resets")
        XCTAssertNil(summary.scopeNote)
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
        XCTAssertEqual(mixed.label, "1 weekly · 1 unknown scope")
        XCTAssertEqual(mixed.accessibilityLabel, "1 weekly reset. 1 reset, scope unknown")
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
}
