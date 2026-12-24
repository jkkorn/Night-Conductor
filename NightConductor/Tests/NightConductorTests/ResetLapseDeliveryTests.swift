import XCTest
@testable import NightConductor

final class ResetLapseDeliveryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sentKey = "sentLapseReminders"

    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "ResetLapseDeliveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ClaudeUsagePage.enabledKey)
        defaults.set(true, forKey: AlertSettings.resetLapseKey)
        return defaults
    }

    @MainActor
    private func state(_ providers: [ProviderID] = [.chatgpt]) -> AppState {
        let state = AppState(startAutomatically: false)
        state.historyClearedAt = nil
        state.workSchedule = nil
        state.providers = providers.map { provider in
            ProviderUsage(provider: provider, source: "Fixture", plan: nil,
                          weekly: .init(utilization: 96, resetsAt: now.addingTimeInterval(3 * 86_400)),
                          readAt: now, freeResets: [.init(id: "one", title: "Full reset",
                                                        expiresAt: now.addingTimeInterval(7200))])
        }
        return state
    }

    @MainActor
    func testDeniedOrRejectedReminderCanRetryWithoutFalseSuccess() async throws {
        let defaults = try isolatedDefaults()
        let state = state()
        await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { false }) { _, _ in
            XCTFail("Denied or undecided permission must never submit an alert")
        }
        XCTAssertTrue(state.pendingLapseReminders.isEmpty)
        XCTAssertNil(defaults.object(forKey: sentKey))
        await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { true }) { _, _ in
            throw CancellationError()
        }
        XCTAssertTrue(state.activity.isEmpty)
        XCTAssertTrue(state.pendingLapseReminders.isEmpty)
        XCTAssertNil(defaults.object(forKey: sentKey))
        await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { true }) { id, _ in
            XCTAssertEqual(id, .chatgpt)
            XCTAssertNil(defaults.object(forKey: self.sentKey))
        }
        XCTAssertEqual(defaults.dictionary(forKey: sentKey) as? [String: Date], ["chatgpt-one": now])
        XCTAssertEqual(state.activity.count, 1)
        XCTAssertTrue(state.pendingLapseReminders.isEmpty)
        await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { true }) { _, _ in
            XCTFail("An accepted reminder must not repeat")
        }
    }

    @MainActor
    func testAnotherRefreshCannotDuplicateAnInFlightGrantOrOverwriteAnotherReceipt() async throws {
        let defaults = try isolatedDefaults()
        let state = state([.chatgpt, .claude])
        var posted: [ProviderID] = []
        await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { true }) { first, _ in
            posted.append(first)
            XCTAssertEqual(first, .chatgpt)
            XCTAssertNotNil(state.pendingLapseReminders["chatgpt-one"])
            await state.remindBeforeLapse(now: self.now, defaults: defaults, isAllowed: { true }) { next, _ in
                posted.append(next)
                XCTAssertEqual(next, .claude)
            }
            XCTAssertEqual(defaults.dictionary(forKey: self.sentKey) as? [String: Date], ["claude-one": self.now])
        }
        XCTAssertEqual(posted, [.chatgpt, .claude])
        XCTAssertEqual(defaults.dictionary(forKey: sentKey) as? [String: Date],
                       ["chatgpt-one": now, "claude-one": now])
        XCTAssertTrue(state.pendingLapseReminders.isEmpty)
    }

    @MainActor
    func testClearingHistoryInvalidatesPendingPermissionAndDelivery() async throws {
        for duringPermission in [true, false] {
            let defaults = try isolatedDefaults()
            let state = state()
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: {
                if duringPermission { state.clearLocalHistory(defaults: defaults, samplesURL: url, now: self.now) }
                return true
            }) { _, _ in
                XCTAssertFalse(duringPermission)
                state.clearLocalHistory(defaults: defaults, samplesURL: url, now: self.now)
            }
            XCTAssertEqual(state.historyClearedAt, now)
            XCTAssertTrue(state.pendingLapseReminders.isEmpty)
            XCTAssertTrue(state.activity.isEmpty)
            XCTAssertNil(defaults.object(forKey: sentKey))
            await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { true }) { _, _ in
                XCTFail("A cached reading predating Clear history cannot recreate a reminder")
            }
        }
    }

    @MainActor
    func testOptOutDiscardsPendingClaudeOrReminderState() async throws {
        for key in [ClaudeUsagePage.enabledKey, AlertSettings.resetLapseKey] {
            let defaults = try isolatedDefaults()
            let state = state([.claude])
            await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { true }) { _, _ in
                defaults.set(false, forKey: key)
            }
            XCTAssertTrue(state.pendingLapseReminders.isEmpty)
            XCTAssertTrue(state.activity.isEmpty)
            XCTAssertNil(defaults.object(forKey: sentKey))
            await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { true }) { _, _ in
                XCTFail("Disabled reminders must not be submitted")
            }
        }
    }

    @MainActor
    func testRemovingClaudeAccessErasesOnlyClaudeKeysAndInvalidatesTheOldRequest() async throws {
        let defaults = try isolatedDefaults()
        defaults.set(["chatgpt-old": now, "claude-old": now], forKey: sentKey)
        let state = state([.claude])
        await state.remindBeforeLapse(now: now, defaults: defaults, isAllowed: { true }) { _, _ in
            state.forgetClaudeLapseReminders(defaults: defaults)
            // Even a rapid re-enable must not let an old completion restore the grant.
        }
        XCTAssertTrue(state.pendingLapseReminders.isEmpty)
        XCTAssertTrue(state.activity.isEmpty)
        XCTAssertEqual(defaults.dictionary(forKey: sentKey) as? [String: Date], ["chatgpt-old": now])
    }
}
