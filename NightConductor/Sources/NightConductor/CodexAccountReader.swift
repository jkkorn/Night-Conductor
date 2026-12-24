import Foundation
import Security

/// ChatGPT's weekly allowance, read from the account itself by asking the
/// official Codex program (`codex app-server`, the same channel the ChatGPT
/// app and Conductor use) for `account/rateLimits/read`.
///
/// Why not just Codex's log files: those only exist for runs on THIS Mac.
/// Runs in the cloud (Conductor Build, Codex web) spend the same allowance
/// but leave nothing here, so the logs can say "reset, nothing since" while
/// the week is half gone. The account knows the truth.
///
/// We never touch the ChatGPT sign-in ourselves: Codex uses its own login.
enum CodexAccountReader {
    /// Official Codex binaries, in order of preference. Fixed paths only:
    /// nothing from the environment decides what we launch. Signed app
    /// bundles in /Applications come first; the copy inside Conductor's
    /// user-writable support folder is the last resort.
    static var candidateBinaries: [String] {
        let home = NSHomeDirectory()
        return [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            home + "/Library/Application Support/com.conductor.app/bin/codex",
        ]
    }

    static let timeout: TimeInterval = 15
    static let maxOutputBytes = 1_048_576

    /// A fresh reading, or nil if no Codex is installed, it isn't signed in,
    /// or it didn't answer in time. Blocking: call off the main thread.
    static func read(now: Date = Date()) -> ProviderUsage? {
        guard let binary = trustedBinary(), let output = run(binary: binary) else { return nil }
        return parse(output, now: now)
    }

    /// The first candidate that is executable AND carries OpenAI's Developer
    /// ID signature. Symlinks are resolved first so the file we check is the
    /// file we launch. A fake planted in a user-writable folder is skipped.
    static func trustedBinary(candidates: [String] = candidateBinaries,
                              isTrusted: (String) -> Bool = CodexSignature.isTrusted) -> String? {
        candidates.lazy
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            .first { FileManager.default.isExecutableFile(atPath: $0) && isTrusted($0) }
    }

    /// Only what Codex needs to find its login: no DYLD_*, proxies, tokens
    /// or anything else from our own environment reaches the child.
    static let passthroughEnvironmentKeys: Set<String> = ["LANG", "LC_ALL"]
    static let childPath = "/usr/bin:/bin"

    static func childEnvironment(from environment: [String: String], home: String) -> [String: String] {
        ["HOME": home, "PATH": childPath]
            .merging(environment.filter { passthroughEnvironmentKeys.contains($0.key) }) { fixed, _ in fixed }
    }

    /// A server number as an Int, or nil when it isn't a whole, finite,
    /// in-range number (`Int(1e300)` would crash the app).
    static func exactInt(_ value: Any?) -> Int? {
        guard let double = SafeFile.finiteNumber(value) else { return nil }
        return Int(exactly: double)
    }

    /// At most one account check every 10 minutes (it starts a process and
    /// makes a network call). A good reading is reused for up to 60 minutes
    /// if a later check fails, then we fall back to the local logs.
    static let minInterval: TimeInterval = 600
    static let maxReuse: TimeInterval = 3600
    private static let cache = ReadingCache()

    static func cachedRead(now: Date = Date()) -> ProviderUsage? {
        guard let attempt = cache.beginAttempt(now: now, within: minInterval) else {
            return cache.reusable(now: now, within: maxReuse)
        }
        cache.completeAttempt(attempt, usage: read(now: now))
        return cache.reusable(now: now, within: maxReuse)
    }

    // MARK: - Process

    static func run(binary: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["app-server"]
        process.environment = childEnvironment(from: ProcessInfo.processInfo.environment,
                                               home: NSHomeDirectory())
        let input = Pipe(), output = Pipe()
        let writer = input.fileHandleForWriting
        // If Codex exits early, writing must fail with EPIPE, not kill us.
        BrokenPipeGuard.protect(writer)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let collected = OutputCollector()
        let answered = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty || collected.append(chunk, limit: maxOutputBytes) {
                handle.readabilityHandler = nil
                answered.signal()
            }
        }
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            try? writer.close()
            UsageClient.stop(process, exited: exited)
        }
        do { try process.run() } catch { return nil }

        let requests = [
            #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"night-conductor","version":"1"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"id":2,"method":"account/rateLimits/read"}"#,
        ].joined(separator: "\n") + "\n"
        do { try writer.write(contentsOf: Data(requests.utf8)) } catch { return nil }

        let finished = answered.wait(timeout: .now() + timeout) == .success
        output.fileHandleForReading.readabilityHandler = nil
        return finished && collected.hasAnswer && !collected.overflowed ? collected.data : nil
    }

    // MARK: - Parsing

    /// Find the reply to request 2 and keep weekly usage separate from
    /// reset inventory. A full reset can still be visible without a meter.
    static func parse(_ data: Data, now: Date) -> ProviderUsage? {
        guard data.count <= maxOutputBytes else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  exactInt(object["id"]) == 2,
                  let result = object["result"] as? [String: Any]
            else { continue }
            let buckets = result["rateLimitsByLimitId"] as? [String: Any]
            let legacy = result["rateLimits"] as? [String: Any]
            let limits = buckets?["codex"] as? [String: Any] ?? legacy ?? [:]
            guard (limits["limitId"] as? String ?? "codex") == "codex" else { return nil }
            let plan = (limits["planType"] as? String).map { String($0.prefix(24)).capitalized }
            let block = result["rateLimitResetCredits"] as? [String: Any]
            let available = freeResets(block, now: now)
            let knownCount = (exactInt(block?["availableCount"]) ?? -1) >= 0
            let confirmedEmpty = (block?["credits"] as? [Any])?.isEmpty == true
            let inventoryReadAt = knownCount || confirmedEmpty || !available.isEmpty ? now : nil
            guard let weekly = CodexUsageReader.weeklyWindow(in: limits, durationKey: "windowDurationMins"),
                  let used = SafeFile.finiteNumber(weekly["usedPercent"]) else {
                guard !available.isEmpty else { return nil }
                return ProviderUsage(provider: .chatgpt, source: "ChatGPT account", plan: plan,
                                     weekly: UsageWindow(utilization: 0, resetsAt: nil), readAt: now,
                                     isResetSinceReading: true, freeResets: available, resetInventoryReadAt: inventoryReadAt)
            }
            let resets = SafeFile.plausibleReset(
                SafeFile.finiteNumber(weekly["resetsAt"]).map { Date(timeIntervalSince1970: $0) }, now: now)
            return ProviderUsage(
                provider: .chatgpt, source: "ChatGPT account", plan: plan,
                weekly: UsageWindow(utilization: SafeFile.clampPercent(used), resetsAt: resets),
                readAt: now, freeResets: available, resetInventoryReadAt: inventoryReadAt
            )
        }
        return nil
    }

    /// A count may include grants beyond the detail rows. Only a recognized
    /// title identifies a weekly reset. A count or generic Codex reset type
    /// alone says nothing about the windows covered.
    static func freeResets(_ block: [String: Any]?, now: Date) -> [FreeReset] {
        guard let block else { return [] }
        let count = exactInt(block["availableCount"]).map { min(max($0, 0), 50) }
        let credits = block["credits"] as? [Any] ?? []
        var available: [FreeReset] = []
        for (index, raw) in credits.enumerated() {
            // Redeemed history may precede the only available grant.
            if available.count >= (count ?? 50) { break }
            guard let c = raw as? [String: Any], c["status"] as? String == "available" else { continue }
            let expires = SafeFile.finiteNumber(c["expiresAt"]).map { Date(timeIntervalSince1970: $0) }
            if let expires, expires <= now { continue }
            let plausible = expires.flatMap { $0 < now.addingTimeInterval(400 * 86_400) ? $0 : nil }
            let id = String((c["id"] as? String ?? fallbackResetID(index: index, expiresAt: plausible)).prefix(80))
            let title = String((c["title"] as? String ?? "Reset").prefix(40))
            available.append(FreeReset(id: id, title: title, expiresAt: plausible))
        }
        // Only fill missing rows. Never resurrect an explicitly expired or
        // redeemed grant as an undated credit.
        if let count, count > credits.count {
            for index in credits.count..<count {
                available.append(FreeReset(id: "codex-\(index)", title: "Reset", expiresAt: nil))
            }
        }
        return available
    }

    /// A stable id even when the server omits one, so a reminder keyed on it
    /// is sent once, not on every read. Built from the already-plausible
    /// expiry only: an absurd one (1e300) must not reach an Int conversion.
    static func fallbackResetID(index: Int, expiresAt plausible: Date?) -> String {
        let seconds = plausible.flatMap { Int(exactly: $0.timeIntervalSince1970.rounded(.down)) } ?? 0
        return "codex-\(index)-\(seconds)"
    }
}

/// Thread-safe buffer for the app-server's output; reports once the reply
/// we asked for has arrived (or the cap is hit) so we can stop waiting.
final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var answered = false
    private var exceeded = false
    private var scannedBytes = 0

    var data: Data { lock.withLock { buffer } }
    var hasAnswer: Bool { lock.withLock { answered } }
    var overflowed: Bool { lock.withLock { exceeded } }

    /// Returns true when it's time to stop reading.
    func append(_ chunk: Data, limit: Int) -> Bool {
        lock.withLock {
            guard !answered, !exceeded else { return true }
            guard limit >= 0, chunk.count <= limit - min(buffer.count, limit) else {
                exceeded = true
                return true
            }
            buffer.append(chunk)
            // JSON-RPC whitespace and notification text are legal. Only a
            // complete reply for request 2 can end the wait; a substring in
            // another message must never hide the real account response.
            while let end = buffer[scannedBytes...].firstIndex(of: UInt8(ascii: "\n")) {
                let line = buffer[scannedBytes..<end]
                scannedBytes = end + 1
                if let message = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                   CodexAccountReader.exactInt(message["id"]) == 2,
                   message["result"] != nil || message["error"] != nil {
                    answered = true
                    return true
                }
            }
            if buffer.count == limit { exceeded = true }
            return exceeded
        }
    }
}

final class ReadingCache: @unchecked Sendable {
    private let lock = NSLock()
    private var lastAttempt: Date?
    private var lastGood: ProviderUsage?
    private var inFlight: UUID?

    /// Checking and reserving the attempt share one lock: simultaneous app
    /// startup and UI refreshes cannot launch duplicate account processes.
    func beginAttempt(now: Date, within interval: TimeInterval) -> UUID? {
        lock.withLock {
            guard inFlight == nil,
                  lastAttempt.map({ now.timeIntervalSince($0) >= interval || now < $0 }) ?? true
            else { return nil }
            let id = UUID()
            lastAttempt = now
            inFlight = id
            return id
        }
    }

    func completeAttempt(_ id: UUID, usage: ProviderUsage?) {
        lock.withLock {
            guard inFlight == id else { return }
            inFlight = nil
            // Attempts are serialized and identified, so this is the newest
            // response even if the system clock moved back since the last one.
            if let usage { lastGood = usage }
        }
    }

    func reusable(now: Date, within interval: TimeInterval) -> ProviderUsage? {
        lock.withLock {
            lastGood.flatMap { (0..<interval).contains(now.timeIntervalSince($0.readAt)) ? $0 : nil }
        }
    }
}

// MARK: - Code signature

/// Only OpenAI-signed Codex may run: whatever we launch inherits this app's
/// privacy permissions, so a planted `codex` must never start.
enum CodexSignature {
    /// OpenAI OpCo, LLC's Developer ID team, chained to Apple's root.
    static let requirementText = #"anchor apple generic and certificate leaf[subject.OU] = "2DC432GLL2""#

    static let validityFlags = SecCSFlags(
        rawValue: SecCSFlags.RawValue(kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode))

    static func requirement() -> SecRequirement? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess
        else { return nil }
        return requirement
    }

    /// Full check, no cache: valid, untampered signature meeting the requirement.
    static func verify(path: String) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code, let requirement = requirement()
        else { return false }
        return SecStaticCodeCheckValidity(code, validityFlags, requirement) == errSecSuccess
    }

    private static let cache = SignatureVerdictCache(verify: verify)

    static func isTrusted(_ path: String) -> Bool { cache.isTrusted(path) }
}

/// Which file, exactly: a replaced or edited file gets a new identity (inode
/// and change time can't be set back by the user), so it is checked again.
struct FileIdentity: Hashable {
    let path: String
    let device: Int64, inode: UInt64, size: Int64
    let modified: [Int], changed: [Int]

    static func of(_ path: String) -> FileIdentity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileIdentity(
            path: path, device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: Int64(info.st_size),
            modified: [Int(info.st_mtimespec.tv_sec), Int(info.st_mtimespec.tv_nsec)],
            changed: [Int(info.st_ctimespec.tv_sec), Int(info.st_ctimespec.tv_nsec)])
    }
}

/// Remembers one verdict per path, valid while the file stays the same.
final class SignatureVerdictCache: @unchecked Sendable {
    private let lock = NSLock()
    private var verdicts: [String: (identity: FileIdentity, trusted: Bool)] = [:]
    private let verify: (String) -> Bool

    init(verify: @escaping (String) -> Bool) { self.verify = verify }

    func isTrusted(_ path: String) -> Bool {
        guard let identity = FileIdentity.of(path) else { return false }
        if let known = lock.withLock({ verdicts[path] }), known.identity == identity { return known.trusted }
        let trusted = verify(path)
        // Changed while we checked: trust nothing and remember nothing.
        guard FileIdentity.of(path) == identity else { return false }
        lock.withLock { verdicts = verdicts.merging([path: (identity, trusted)]) { $1 } }
        return trusted
    }
}

// MARK: - Broken pipes

/// Writing to a child that already exited raises SIGPIPE, which by default
/// kills the whole app. Mark the descriptor so the write fails with EPIPE
/// instead; if that's refused, ignore SIGPIPE process-wide (once).
enum BrokenPipeGuard {
    private static let ignoreProcessWide: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

    static func protect(_ handle: FileHandle) {
        if fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1) != 0 { ignoreProcessWide }
    }
}
