import XCTest
@testable import NightConductor

final class SharingFreshnessTests: XCTestCase {
    func testShareExcludesExpiredStaleAndUnrefreshableReadings() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func row(_ provider: ProviderID, age: Double = 0, renewal: Double = 86_400) -> ProviderUsage {
            ProviderUsage(provider: provider, source: "test", plan: nil,
                          weekly: UsageWindow(utilization: 80, resetsAt: now.addingTimeInterval(renewal)),
                          readAt: now.addingTimeInterval(-age))
        }
        let current = row(.chatgpt)
        var unrefreshable = row(.claude)
        unrefreshable.cannotRefresh = true
        let rows = [current, unrefreshable, row(.grok, age: 90_000), row(.claude, renewal: -1)]
        XCTAssertEqual(StatCard.currentReadings(rows, now: now), [current])
        XCTAssertTrue(StatCard.currentReadings([row(.grok, age: -3_600)], now: now).isEmpty)
    }

    func testNormalizationDropsExpiredResetsWithoutLosingSourceFlags() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var row = ProviderUsage(provider: .claude, source: "test", plan: nil,
                                weekly: UsageWindow(utilization: 100, resetsAt: now), readAt: now)
        row.cannotRefresh = true
        row.freeResets = [FreeReset(id: "expired", title: "Weekly reset", expiresAt: now),
                          FreeReset(id: "live", title: "Weekly reset", expiresAt: now.addingTimeInterval(100)),
                          FreeReset(id: "unknown", title: "Weekly reset", expiresAt: nil)]
        let normalized = row.normalized(now: now)
        XCTAssertTrue(normalized.isResetSinceReading)
        XCTAssertTrue(normalized.cannotRefresh)
        XCTAssertEqual(normalized.freeResets.map(\.id), ["live", "unknown"])
    }
}
