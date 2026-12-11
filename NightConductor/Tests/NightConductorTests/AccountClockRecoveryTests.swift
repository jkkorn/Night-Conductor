import XCTest
@testable import NightConductor

final class AccountClockRecoveryTests: XCTestCase {
    func testSuccessfulAttemptReplacesFutureCachedReadingAfterClockRollback() {
        let cache = ReadingCache()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func usage(at date: Date, used: Double) -> ProviderUsage {
            ProviderUsage(provider: .chatgpt, source: "test", plan: nil,
                          weekly: UsageWindow(utilization: used, resetsAt: date.addingTimeInterval(86_400)), readAt: date)
        }
        let future = now.addingTimeInterval(3600)
        let first = cache.beginAttempt(now: future, within: 300)!
        cache.completeAttempt(first, usage: usage(at: future, used: 60))
        let second = cache.beginAttempt(now: now, within: 300)!
        cache.completeAttempt(second, usage: usage(at: now, used: 61))
        XCTAssertEqual(cache.reusable(now: now, within: 300)?.weekly.utilization, 61)
        cache.completeAttempt(first, usage: usage(at: future, used: 99))
        XCTAssertEqual(cache.reusable(now: now, within: 300)?.weekly.utilization, 61,
                       "A late response from an already completed attempt cannot replace the new one")
    }
}
