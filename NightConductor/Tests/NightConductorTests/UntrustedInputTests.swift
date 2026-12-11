import XCTest

@testable import NightConductor

/// Second security pass: numbers, files and links from outside the app must
/// never crash it or send it somewhere unexpected.
final class UntrustedInputTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: M3: absurd numbers can't reach a trapping Int(...)

    func testClampPercentDropsDenormalsAndRoundsToHundredths() {
        XCTAssertEqual(SafeFile.clampPercent(1e-300), 0)
        XCTAssertEqual(SafeFile.clampPercent(0.004), 0)
        XCTAssertEqual(SafeFile.clampPercent(12.345_6), 12.35)
        XCTAssertEqual(SafeFile.clampPercent(1e308), 100)
        XCTAssertEqual(SafeFile.clampPercent(-5), 0)
        XCTAssertEqual(SafeFile.clampPercent(.nan), 0)
        XCTAssertEqual(SafeFile.clampPercent(-.infinity), 0)
    }

    func testSafeIntNeverTraps() {
        XCTAssertEqual(SafeNumber.int(.nan), 0)
        XCTAssertEqual(SafeNumber.int(.infinity), 0)
        XCTAssertEqual(SafeNumber.int(1e300), Int(SafeNumber.limit))
        XCTAssertEqual(SafeNumber.int(-1e300), -Int(SafeNumber.limit))
        XCTAssertEqual(SafeNumber.int(2.5), 3)
        XCTAssertEqual(SafeNumber.int(2.9, .towardZero), 2)
    }

    func testMultipleIsCappedAndNeedsABaseline() {
        XCTAssertEqual(SafeNumber.multiple(10, over: 1e-300), Int(SafeNumber.maxMultiple))
        XCTAssertEqual(SafeNumber.multiple(.infinity, over: 1), nil)
        XCTAssertEqual(SafeNumber.multiple(10, over: 0), nil)
        XCTAssertEqual(SafeNumber.multiple(9, over: 3), 3)
    }

    /// A Grok Bot cache alternating 0 and 1e-300 used to give a usual rate of
    /// ~1e-300 and a "1e300x your usual" Int(...) crash.
    func testAlternatingDenormalReadingsDoNotCrashAlertsOrCopy() {
        let usage = sampleUsage(percent: 50)
        var log = UsageSampleLog()
        // Eight busy-looking hours of 0 / 1e-300 flips, then a real burn.
        for i in 0..<(8 * 12) {
            let at = now.addingTimeInterval(TimeInterval(-9 * 3600 + i * 5 * 60))
            let percent = i.isMultiple(of: 2) ? 0 : 1e-300
            log = log.appending(UsageSample(at: at, percent: percent, resetsAt: usage.weekly.resetsAt),
                                for: .grok, now: now)
        }
        for i in 0...12 {
            let at = now.addingTimeInterval(TimeInterval(-3600 + i * 5 * 60))
            log = log.appending(UsageSample(at: at, percent: Double(i * 2), resetsAt: usage.weekly.resetsAt),
                                for: .grok, now: now)
        }
        XCTAssertTrue(log.samples(for: .grok).allSatisfy { $0.percent == 0 || $0.percent >= 0.01 })
        assertRendersWithoutCrashing(usage: usage, samples: log.samples(for: .grok))
    }

    /// A hand-built assessment with the worst values the types allow.
    func testExtremeAssessmentRendersWithoutCrashing() {
        let usage = sampleUsage(percent: 50)
        for (recent, usual) in [(1e308, 1e-300), (Double.infinity, 1.0), (Double.nan, 1.0), (5.0, .nan)] {
            let assessment = BurnAssessment(evenPacePercent: 1e300, runsOutAt: nil,
                                            recentRate: recent, usualRate: usual, isBurningHot: true)
            let alerts = UsageAlerts.candidates(usage: usage, assessment: assessment,
                                                settings: AlertSettings(burnHot: true, runOut: true), now: now)
            XCTAssertEqual(alerts.count, 1)
            _ = PaceStatus.burningHot.sentence(usage: usage, assessment: assessment, now: now)
        }
        XCTAssertEqual(UsageWording.used(.infinity), "0% used")
    }

    /// Damaged readings cannot become a fabricated increase on load.
    func testLoadedSamplesKeepInvalidContinuityBarriers() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("samples-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let base = now.timeIntervalSinceReferenceDate
        let samples = (0...12).map { i -> String in
            let percent = i.isMultiple(of: 2) ? "0" : "1.7e308"
            return #"{"at":\#(base - 3600 + Double(i) * 300),"percent":\#(percent)}"#
        }
        let json = #"{"byProvider":{"claude":[\#(samples.joined(separator: ","))],"bogus":[]}}"#
        try Data(json.utf8).write(to: url)

        let log = UsageSampleLog.load(from: url, now: now)
        XCTAssertTrue(log.samples(for: .claude).allSatisfy {
            (0...100).contains($0.percent) || $0.percent == UsageSampleLog.invalidPercent
        })
        XCTAssertEqual(log.samples(for: .claude).count, 13)
        XCTAssertNil(log.byProvider["bogus"])
        let rate = try XCTUnwrap(BurnForecast.recentRate(samples: log.samples(for: .claude), now: now))
        XCTAssertEqual(rate, 0)
        assertRendersWithoutCrashing(usage: sampleUsage(percent: 100), samples: log.samples(for: .claude))
    }

    func testGrokCacheWithDenormalPercentReadsAsZero() throws {
        let json = #"{"value":{"kind":"present","reading":{"usage":{"percentUsed":1e-300},"readAtMs":1794604970820}}}"#
        let usage = try XCTUnwrap(GrokBotUsageReader.parse(Data(json.utf8)))
        XCTAssertEqual(usage.weekly.utilization, 0)
    }

    // MARK: L2: reads open the file once, refusing symlinks and FIFOs

    func testReadAllRefusesSymlinkFifoAndOversize() throws {
        let dir = try tempDir()
        let real = dir.appendingPathComponent("real.json")
        try Data("hello".utf8).write(to: real)
        XCTAssertEqual(SafeFile.readAll(real, maxBytes: 5), Data("hello".utf8))
        XCTAssertNil(SafeFile.readAll(real, maxBytes: 4))
        XCTAssertEqual(SafeFile.readTail(real, maxBytes: 3), Data("llo".utf8))

        let link = dir.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertNil(SafeFile.readAll(link, maxBytes: 1024))
        XCTAssertNil(SafeFile.readTail(link, maxBytes: 1024))

        // A FIFO with no writer would block a plain read forever.
        let fifo = dir.appendingPathComponent("fifo.json")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        XCTAssertNil(SafeFile.readAll(fifo, maxBytes: 1024))
        XCTAssertNil(SafeFile.readTail(fifo, maxBytes: 1024))

        XCTAssertNil(SafeFile.readAll(dir, maxBytes: 1024))
        XCTAssertNil(SafeFile.readAll(dir.appendingPathComponent("missing"), maxBytes: 1024))
    }

    // MARK: L1: the share image never writes through a planted symlink

    @MainActor
    func testShareDestinationSkipsExistingNamesAndSymlinks() throws {
        let dir = try tempDir()
        let first = try XCTUnwrap(StatCardExporter.uniqueDestination(in: dir, now: now))
        // A dangling symlink at the expected name must not be reused.
        try FileManager.default.createSymbolicLink(at: first,
                                                   withDestinationURL: dir.appendingPathComponent("elsewhere"))
        let second = try XCTUnwrap(StatCardExporter.uniqueDestination(in: dir, now: now))
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(second.lastPathComponent.hasPrefix("NightConductor-my-ai-week-"))
        XCTAssertEqual(second.pathExtension, "png")
    }

    // MARK: L5: release links and tags from GitHub's response

    func testReleaseURLRejectsTraversal() {
        let fallback = UpdateChecker.releasesPage
        XCTAssertEqual(UpdateChecker.safeReleaseURL(
            "https://github.com/jkkorn/Night-Conductor/releases/../../evil/x"), fallback)
        XCTAssertEqual(UpdateChecker.safeReleaseURL(
            "https://github.com/jkkorn/Night-Conductor/releases/%2e%2e/%2E%2E/evil/x"), fallback)
        XCTAssertEqual(UpdateChecker.safeReleaseURL(
            "https://github.com/jkkorn/Night-Conductor/releases/tag/v1.2.0"),
                       "https://github.com/jkkorn/Night-Conductor/releases/tag/v1.2.0")
    }

    func testReleaseBuiltFromValidatedTagAndTruncated() {
        let good = UpdateChecker.release(tag: "v1.3.0", htmlURL: "https://evil.example/x")
        XCTAssertEqual(good, UpdateChecker.Release(
            version: "1.3.0", url: "https://github.com/jkkorn/Night-Conductor/releases/tag/v1.3.0"))

        let odd = UpdateChecker.release(tag: "v1.3.0/../../" + String(repeating: "x", count: 200), htmlURL: nil)
        XCTAssertEqual(odd.url, UpdateChecker.releasesPage)
        XCTAssertLessThanOrEqual(odd.version.count, UpdateChecker.maxShownVersion)

        XCTAssertTrue(UpdateChecker.isValidTag("1.2"))
        XCTAssertTrue(UpdateChecker.isValidTag("v1.2.3.4"))
        XCTAssertFalse(UpdateChecker.isValidTag("v1"))
        XCTAssertFalse(UpdateChecker.isValidTag("v1.2.3-beta"))
    }

    // MARK: L6: old auto-resume keys are removed once, on launch

    func testLegacyKeysRemovedOnce() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "nc.tests.legacy.\(UUID())"))
        LocalHistory.legacyKeys.forEach { defaults.set("session title", forKey: $0) }
        defaults.set(true, forKey: AlertSettings.burnHotKey)

        XCTAssertTrue(LocalHistory.removeLegacyKeysOnce(defaults: defaults))
        LocalHistory.legacyKeys.forEach { XCTAssertNil(defaults.object(forKey: $0)) }
        XCTAssertTrue(defaults.bool(forKey: AlertSettings.burnHotKey), "settings are left alone")

        defaults.set("again", forKey: "resumeHistory")
        XCTAssertFalse(LocalHistory.removeLegacyKeysOnce(defaults: defaults))
        XCTAssertEqual(defaults.string(forKey: "resumeHistory"), "again")
    }

    // MARK: helpers

    private func sampleUsage(percent: Double) -> ProviderUsage {
        ProviderUsage(provider: .grok, source: "Grok Bot", plan: nil,
                      weekly: UsageWindow(utilization: percent, resetsAt: now.addingTimeInterval(3 * 86_400)),
                      readAt: now)
    }

    private func assertRendersWithoutCrashing(usage: ProviderUsage, samples: [UsageSample],
                                              file: StaticString = #filePath, line: UInt = #line) {
        let assessment = BurnForecast.assess(usage: usage, samples: samples, now: now)
        if let usual = assessment.usualRate { XCTAssertTrue(usual.isFinite, file: file, line: line) }
        let settings = AlertSettings(burnHot: true, runOut: true)
        _ = UsageAlerts.candidates(usage: usage, assessment: assessment, settings: settings, now: now)
        _ = PaceStatus.of(usage, assessment, now: now).sentence(usage: usage, assessment: assessment, now: now)
        _ = PaceStatus.burningHot.sentence(usage: usage, assessment: assessment, now: now)
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nc-untrusted-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
}
