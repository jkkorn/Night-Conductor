import XCTest
@testable import NightConductor

@MainActor
final class ClaudePageStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPercentageOnlyReadDoesNotClaimZeroFreeResets() throws {
        let reading = try XCTUnwrap(ClaudeUsagePage.parse(["Your usage", "This week", "82% used"], now: now))
        let text = try storedStatus(reading, readAt: now)
        XCTAssertTrue(text.contains("inventory is unknown"), text)
        XCTAssertFalse(text.contains("0 free resets"), text)
    }

    func testExpiredInventoryDoesNotClaimZeroFreeResets() throws {
        let reset = FreeReset(id: "test", title: "Weekly reset", expiresAt: now.addingTimeInterval(86_400))
        let reading = ClaudeUsagePage.Reading(freeResets: [reset], availableCount: 1, weeklyUsed: 82)
        let text = try storedStatus(reading, readAt: now.addingTimeInterval(-ClaudeUsagePage.maxInventoryAge - 1))
        XCTAssertTrue(text.contains("inventory is unknown"), text)
        XCTAssertFalse(text.contains("0 free resets"), text)
    }

    func testConfirmedEmptyInventoryStillReportsZero() throws {
        let reading = try XCTUnwrap(ClaudeUsagePage.parse(["Your usage", "Limit resets", "0 available"], now: now))
        let text = try storedStatus(reading, readAt: now)
        XCTAssertTrue(text.contains("0 free resets"), text)
        XCTAssertFalse(text.contains("inventory is unknown"), text)
    }

    private func storedStatus(_ reading: ClaudeUsagePage.Reading, readAt: Date) throws -> String {
        let name = "ClaudePageStatusTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        ClaudeUsagePage.store(reading, readAt: readAt, defaults: defaults)
        let page = try XCTUnwrap(ClaudeUsagePage.stored(now: now, defaults: defaults))
        return ClaudePageSetting.statusText(status: .read, page: page)
    }
}
