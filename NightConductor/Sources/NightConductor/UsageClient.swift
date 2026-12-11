import Foundation

enum UsageError: LocalizedError {
    case keychain(String)
    case network(String)
    case rateLimited
    case signInExpired
    case badPayload

    var errorDescription: String? {
        switch self {
        case .keychain(let m): return "Keychain: \(m)"
        case .network(let m): return "Network: \(m)"
        case .rateLimited: return "Usage endpoint rate-limited (429)"
        case .signInExpired: return "Claude sign-in expired"
        case .badPayload: return "Unexpected usage API payload"
        }
    }

    var isRateLimited: Bool { if case .rateLimited = self { return true }; return false }
    var isSignInExpired: Bool { if case .signInExpired = self { return true }; return false }
}

/// Reads the OAuth token Claude Code stores in the macOS Keychain and asks
/// the official usage endpoint for live 5-hour / weekly utilization — the
/// same numbers `/usage` shows. Strictly read-only: it never writes the
/// credential back, so it can't disturb Claude Code's own sign-in.
enum UsageClient {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    struct OAuthCredential {
        let token: String
        let expiresAt: Date?
        var plan: String? = nil
    }

    /// The plan name as Claude shows it, from the credential's
    /// `subscriptionType` / `rateLimitTier`. Display only. Claude's own usage
    /// page now calls the 20x tier "Ultra"; other tiers keep the name we can
    /// derive ("Max 5x", "Pro") until we've seen what Claude calls them.
    static func planLabel(subscriptionType: String?, rateLimitTier: String?) -> String? {
        guard let type = subscriptionType?.prefix(24), !type.isEmpty else { return nil }
        if type == "max", rateLimitTier?.hasSuffix("max_20x") == true { return "Ultra" }
        if let tier = rateLimitTier,
           let range = tier.range(of: #"\d+x$"#, options: .regularExpression) {
            return displayText("\(type.capitalized) \(tier[range])")
        }
        return displayText(type.capitalized)
    }

    /// Longest server-supplied text we put on screen.
    static let maxDisplayLength = 40

    /// A server string made safe to show: no control characters, bounded.
    static func displayText(_ raw: String, limit: Int = maxDisplayLength) -> String {
        let visible = String(String.UnicodeScalarView(
            raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        return String(visible.prefix(limit))
    }

    /// A token is treated as expired a little early (clock-skew buffer) so we
    /// skip a call that's just going to 401, which also spares a needless
    /// request. A nil expiry means "unknown" — let the call itself decide.
    static func isExpired(_ expiresAt: Date?, now: Date = Date(), skew: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt.addingTimeInterval(-skew)
    }

    static let keychainTimeout: TimeInterval = 20
    static let keychainOutputLimit = 262_144

    static func readOAuthCredential() throws -> OAuthCredential {
        let output: CapturedOutput
        do {
            output = try runCapturingStdout(
                executable: "/usr/bin/security",
                arguments: ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
                timeout: keychainTimeout, limit: keychainOutputLimit)
        } catch BoundedRunError.timedOut {
            throw UsageError.keychain("no answer in time (is a Keychain prompt waiting?)")
        } catch BoundedRunError.tooLarge {
            throw UsageError.keychain("unexpected credential format")
        } catch {
            throw UsageError.keychain("cannot run security: \(error.localizedDescription)")
        }
        guard output.status == 0 else {
            throw UsageError.keychain("no Claude Code credentials found (is Claude Code logged in?)")
        }
        let data = output.data
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let oauth = object["claudeAiOauth"] as? [String: Any],
            let token = oauth["accessToken"] as? String
        else {
            throw UsageError.keychain("unexpected credential format")
        }
        // `expiresAt` is epoch milliseconds (values now are ~1.7e12).
        var expiresAt: Date?
        if let raw = (oauth["expiresAt"] as? NSNumber)?.doubleValue, raw.isFinite, raw > 0 {
            let seconds = raw > 1e11 ? raw / 1000 : raw
            expiresAt = Date(timeIntervalSince1970: seconds)
        }
        return OAuthCredential(token: token, expiresAt: expiresAt,
                               plan: planLabel(subscriptionType: oauth["subscriptionType"] as? String,
                                               rateLimitTier: oauth["rateLimitTier"] as? String))
    }

    /// Back-compat: just the access token.
    static func readOAuthToken() throws -> String { try readOAuthCredential().token }

    static func parseWindow(_ raw: Any?) -> UsageWindow {
        guard let dict = raw as? [String: Any] else {
            return UsageWindow(utilization: 0, resetsAt: nil)
        }
        let utilization = SafeFile.clampPercent((dict["utilization"] as? NSNumber)?.doubleValue ?? 0)
        let resetsAt = (dict["resets_at"] as? String).flatMap(ISO.parse)
        return UsageWindow(utilization: utilization, resetsAt: resetsAt)
    }

    /// A window the API may send as `null` (Claude's retired 5-hour window).
    static func parseOptionalWindow(_ raw: Any?) -> UsageWindow? {
        guard let dict = raw as? [String: Any], SafeFile.finiteNumber(dict["utilization"]) != nil else { return nil }
        return parseWindow(raw)
    }

    /// `seven_day_breakdown.window_started_at`: when this weekly window opened.
    static func parseWindowStart(_ raw: Any?) -> Date? {
        guard let dict = raw as? [String: Any] else { return nil }
        return (dict["window_started_at"] as? String).flatMap(ISO.parse)
    }

    static func fetchUsage(now: Date = Date()) async throws -> UsageSnapshot {
        let cred = try readOAuthCredential()
        // If the sign-in is already expired, don't fire a call that will just
        // 401. Surface it so the UI can tell the user to refresh, instead of
        // silently holding (and without hammering the endpoint).
        if isExpired(cred.expiresAt, now: now) { throw UsageError.signInExpired }

        var request = URLRequest(url: usageURL)
        request.setValue("Bearer \(cred.token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.timeoutInterval = 30

        let data: Data
        do {
            data = try await responseData(for: request)
        } catch let error as UsageError {
            throw error
        } catch {
            throw UsageError.network(error.localizedDescription)
        }
        return try parseSnapshot(data, now: now, plan: cred.plan)
    }

    static let maxResponseBytes = 262_144

    /// Stream into a bounded buffer: a malformed endpoint response cannot
    /// grow memory indefinitely before the JSON parser gets to reject it.
    static func responseData(for request: URLRequest, session: URLSession = tokenSession) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        if code == 429 { throw UsageError.rateLimited }
        if code == 401 || code == 403 { throw UsageError.signInExpired } // revoked / clock skew
        guard code == 200 else {
            throw UsageError.network("usage endpoint returned \(code)")
        }
        guard response.expectedContentLength <= Int64(maxResponseBytes) else { throw UsageError.badPayload }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maxResponseBytes else { throw UsageError.badPayload }
            data.append(byte)
        }
        return data
    }

    static func parseSnapshot(_ data: Data, now: Date, plan: String?) throws -> UsageSnapshot {
        guard data.count <= maxResponseBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sevenDay = parseOptionalWindow(object["seven_day"]) else {
            throw UsageError.badPayload
        }
        return UsageSnapshot(
            fiveHour: parseOptionalWindow(object["five_hour"]),
            sevenDay: sevenDay,
            scopedWeekly: parseScopedWeekly(object["limits"]),
            weeklyStartedAt: parseWindowStart(object["seven_day_breakdown"]),
            plan: plan,
            fetchedAt: now
        )
    }

    /// The usage API reports a per-model weekly cap (e.g. Fable's own allowance)
    /// as a `weekly_scoped` entry in the `limits` array, the model under
    /// `scope.model.display_name`. Return the first one with a model; nil if none.
    static func parseScopedWeekly(_ raw: Any?) -> ScopedWeekly? {
        guard let limits = raw as? [[String: Any]] else { return nil }
        for limit in limits {
            guard (limit["kind"] as? String) == "weekly_scoped",
                  let scope = limit["scope"] as? [String: Any],
                  let model = scope["model"] as? [String: Any],
                  let rawName = model["display_name"] as? String
            else { continue }
            let name = displayText(rawName)
            guard !name.isEmpty else { continue }
            guard let percent = SafeFile.finiteNumber(limit["percent"]) else { continue }
            let pct = SafeFile.clampPercent(percent)
            let resets = (limit["resets_at"] as? String).flatMap(ISO.parse)
            return ScopedWeekly(modelName: name,
                                window: UsageWindow(utilization: pct, resetsAt: resets))
        }
        return nil
    }
}

// MARK: - Bounded child process

struct CapturedOutput {
    let status: Int32
    let data: Data
}

enum BoundedRunError: Error, Equatable {
    case timedOut
    case tooLarge
}

extension UsageClient {
    /// Runs a tool and collects its stdout, reading WHILE it runs (a full
    /// 64 KB pipe can't stall it) and never waiting past `timeout` (an
    /// unanswered Keychain prompt can't hang us). Past either bound the
    /// process is stopped. stderr is discarded.
    static func runCapturingStdout(executable: String, arguments: [String],
                                   timeout: TimeInterval, limit: Int) throws -> CapturedOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let stdout = Pipe()
        process.standardOutput = stdout

        let buffer = BoundedBuffer(limit: limit)
        let drained = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty || !buffer.append(chunk) {
                handle.readabilityHandler = nil
                drained.signal()
            }
        }
        do { try process.run() } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            throw error
        }

        let finished = drained.wait(timeout: .now() + timeout) == .success
        stdout.fileHandleForReading.readabilityHandler = nil
        let exitedCleanly = finished && !buffer.overflowed && exited.wait(timeout: .now() + 2) == .success
        if !exitedCleanly { stop(process, exited: exited) }

        if buffer.overflowed { throw BoundedRunError.tooLarge }
        guard finished, !process.isRunning else { throw BoundedRunError.timedOut }
        return CapturedOutput(status: process.terminationStatus, data: buffer.data)
    }

    /// SIGTERM, then SIGKILL if it's still there after a short grace.
    static func stop(_ process: Process, exited: DispatchSemaphore) {
        guard process.isRunning else { return }
        process.terminate()
        if exited.wait(timeout: .now() + 2) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + 2)
        }
    }
}

/// Thread-safe output buffer that refuses to grow past its limit.
private final class BoundedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var storage = Data()
    private var exceeded = false

    init(limit: Int) { self.limit = limit }

    var data: Data { lock.withLock { storage } }
    var overflowed: Bool { lock.withLock { exceeded } }

    /// Returns false once the limit is passed (the chunk is not kept).
    func append(_ chunk: Data) -> Bool {
        lock.withLock {
            guard storage.count + chunk.count <= limit else { exceeded = true; return false }
            storage.append(chunk)
            return true
        }
    }
}

/// The session that carries the OAuth token: no cache or cookies on disk, and
/// it refuses to follow redirects, so the Authorization header can only ever
/// go to the one host we addressed.
private let tokenSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    // The request timeout is an idle timer. Bound total time too, so a
    // response that drips bytes cannot hold the refresh gate indefinitely.
    configuration.timeoutIntervalForResource = 30
    return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
}()

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
