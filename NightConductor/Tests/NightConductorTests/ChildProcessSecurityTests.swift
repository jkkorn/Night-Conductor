import Security
import XCTest

@testable import NightConductor

/// Pins the child-process findings: only OpenAI-signed Codex launches, with a
/// minimal environment; absurd server numbers can't crash; a dead child can't
/// SIGPIPE us; the Keychain read can't hang; server text shown is bounded.
final class ChildProcessSecurityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_600_000)

    // MARK: M1: signature gate

    func testRequirementNamesOpenAIsTeamAndCompiles() throws {
        XCTAssertEqual(CodexSignature.requirementText,
                       #"anchor apple generic and certificate leaf[subject.OU] = "2DC432GLL2""#)
        XCTAssertNotNil(CodexSignature.requirement())
    }

    func testUnsignedFileIsRejected() throws {
        let fake = try makeExecutable(script: "#!/bin/sh\necho pwned\n")
        XCTAssertFalse(CodexSignature.verify(path: fake.path))
    }

    func testAppleSignedButNotOpenAIIsRejected() {
        XCTAssertFalse(CodexSignature.verify(path: "/bin/ls"))
    }

    func testRealCodexPassesWhenInstalled() throws {
        let installed = CodexAccountReader.candidateBinaries
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            .filter { FileManager.default.isExecutableFile(atPath: $0) }
        try XCTSkipIf(installed.isEmpty, "no Codex on this Mac")
        XCTAssertTrue(installed.contains(where: CodexSignature.verify(path:)),
                      "no installed Codex carries OpenAI's signature: \(installed)")
    }

    func testUntrustedCandidatesAreSkippedForTheNextOne() throws {
        let fake = try makeExecutable(script: "#!/bin/sh\n")
        let real = try makeExecutable(script: "#!/bin/sh\n")
        let missing = "/nonexistent/codex"
        let chosen = CodexAccountReader.trustedBinary(
            candidates: [missing, fake.path, real.path], isTrusted: { $0 == real.resolvingSymlinksInPath().path })
        XCTAssertEqual(chosen, real.resolvingSymlinksInPath().path)
        XCTAssertNil(CodexAccountReader.trustedBinary(candidates: [fake.path], isTrusted: { _ in false }))
    }

    func testSymlinkIsResolvedBeforeChecking() throws {
        let target = try makeExecutable(script: "#!/bin/sh\n")
        let link = target.deletingLastPathComponent().appendingPathComponent("link-\(UUID())")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        var checked: [String] = []
        _ = CodexAccountReader.trustedBinary(candidates: [link.path], isTrusted: { checked.append($0); return true })
        XCTAssertEqual(checked, [target.resolvingSymlinksInPath().path])
    }

    func testVerdictIsCachedUntilTheFileChanges() throws {
        let file = try makeExecutable(script: "#!/bin/sh\n")
        var calls = 0
        let cache = SignatureVerdictCache(verify: { _ in calls += 1; return true })
        XCTAssertTrue(cache.isTrusted(file.path))
        XCTAssertTrue(cache.isTrusted(file.path))
        XCTAssertEqual(calls, 1)
        try Data("#!/bin/sh\necho changed\n".utf8).write(to: file)
        XCTAssertTrue(cache.isTrusted(file.path))
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(cache.isTrusted("/nonexistent/codex"))
    }

    func testChildGetsOnlyAMinimalEnvironment() {
        let parent = ["HOME": "/evil", "PATH": "/tmp/evil:/usr/bin", "LANG": "en_US.UTF-8",
                      "LC_ALL": "C", "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib",
                      "ANTHROPIC_API_KEY": "secret", "HTTPS_PROXY": "http://evil"]
        XCTAssertEqual(CodexAccountReader.childEnvironment(from: parent, home: "/Users/me"),
                       ["HOME": "/Users/me", "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "LC_ALL": "C"])
        XCTAssertEqual(CodexAccountReader.childEnvironment(from: [:], home: "/Users/me"),
                       ["HOME": "/Users/me", "PATH": "/usr/bin:/bin"])
    }

    // MARK: M2: absurd numbers can't crash

    func testFallbackIDFromAbsurdExpiryDoesNotCrash() throws {
        let block: [String: Any] = ["credits": [["status": "available", "expiresAt": NSNumber(value: 1e300)]]]
        let resets = CodexAccountReader.freeResets(block, now: now)
        XCTAssertEqual(resets, [FreeReset(id: "codex-0-0", title: "Full reset", expiresAt: nil)])
    }

    func testFallbackIDUsesThePlausibleExpiry() {
        let soon = now.addingTimeInterval(86_400)
        XCTAssertEqual(CodexAccountReader.fallbackResetID(index: 2, expiresAt: soon), "codex-2-1795686400")
        XCTAssertEqual(CodexAccountReader.fallbackResetID(index: 0, expiresAt: nil), "codex-0-0")
    }

    func testExactIntRejectsWhatWouldTrap() {
        XCTAssertEqual(CodexAccountReader.exactInt(NSNumber(value: 2)), 2)
        XCTAssertEqual(CodexAccountReader.exactInt(NSNumber(value: 3.0)), 3)
        XCTAssertNil(CodexAccountReader.exactInt(NSNumber(value: 1e300)))
        XCTAssertNil(CodexAccountReader.exactInt(NSNumber(value: 2.5)))
        XCTAssertNil(CodexAccountReader.exactInt(NSNumber(value: Double.infinity)))
        XCTAssertNil(CodexAccountReader.exactInt("2"))
        XCTAssertNil(CodexAccountReader.exactInt(nil))
    }

    func testAbsurdCountAndIDParseWithoutCrashing() {
        XCTAssertEqual(CodexAccountReader.freeResets(["availableCount": NSNumber(value: 1e300)], now: now), [])
        XCTAssertEqual(CodexAccountReader.freeResets(["availableCount": NSNumber(value: 1)], now: now).count, 1)
        let reply = Data(#"{"id":1e300,"result":{"rateLimits":{"primary":{"usedPercent":5}}}}"#.utf8)
        XCTAssertNil(CodexAccountReader.parse(reply, now: now))
    }

    // MARK: L4: a dead child can't SIGPIPE the app

    func testWriteToClosedPipeThrowsInsteadOfKilling() throws {
        let pipe = Pipe()
        try pipe.fileHandleForReading.close()
        BrokenPipeGuard.protect(pipe.fileHandleForWriting)
        XCTAssertThrowsError(try pipe.fileHandleForWriting.write(contentsOf: Data("x\n".utf8)))
    }

    // MARK: L3: Keychain read is bounded in time and size

    func testCapturesSmallOutput() throws {
        let out = try UsageClient.runCapturingStdout(executable: "/bin/echo", arguments: ["hello"],
                                                     timeout: 5, limit: 1024)
        XCTAssertEqual(out.status, 0)
        XCTAssertEqual(String(decoding: out.data, as: UTF8.self), "hello\n")
    }

    func testHangingToolTimesOutAndIsStopped() {
        let started = Date()
        XCTAssertThrowsError(try UsageClient.runCapturingStdout(
            executable: "/bin/sleep", arguments: ["30"], timeout: 0.5, limit: 1024)) {
            XCTAssertEqual($0 as? BoundedRunError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testEndlessOutputIsCutOff() {
        let started = Date()
        XCTAssertThrowsError(try UsageClient.runCapturingStdout(
            executable: "/usr/bin/yes", arguments: [], timeout: 5, limit: 100_000)) {
            XCTAssertEqual($0 as? BoundedRunError, .tooLarge)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    // MARK: L5: server text on screen is bounded

    func testScopedModelNameIsTruncatedAndCleaned() throws {
        let long = String(repeating: "F", count: 500) + "\n\u{7}"
        let limits: [[String: Any]] = [["kind": "weekly_scoped", "percent": 10,
                                        "scope": ["model": ["display_name": long]]]]
        let scoped = try XCTUnwrap(UsageClient.parseScopedWeekly(limits))
        XCTAssertEqual(scoped.modelName, String(repeating: "F", count: 40))
        XCTAssertNil(UsageClient.parseScopedWeekly(
            [["kind": "weekly_scoped", "scope": ["model": ["display_name": "\n\t"]]]]))
    }

    func testPlanLabelIsBounded() {
        let tier = "default_" + String(repeating: "9", count: 200) + "x"
        XCTAssertLessThanOrEqual(UsageClient.planLabel(subscriptionType: "pro", rateLimitTier: tier)?.count ?? 0, 40)
        XCTAssertEqual(UsageClient.planLabel(subscriptionType: "max", rateLimitTier: "default_claude_max_5x"), "Max 5x")
    }

    // MARK: Helpers

    private func makeExecutable(script: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nc-sec-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("codex")
        try Data(script.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }
}
