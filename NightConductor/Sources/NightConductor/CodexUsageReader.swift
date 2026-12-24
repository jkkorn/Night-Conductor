import Foundation

/// ChatGPT's Codex limits, read from the Codex CLI's own session logs.
///
/// Every Codex turn appends a `token_count` event carrying the live
/// `rate_limits` the server returned (the same numbers Codex's `/status`
/// shows). Reading them from disk needs no credential and no network call.
/// Untrusted input: we only take numbers out of these files, clamp them, and
/// never let them influence a path, an argument or a resume.
enum CodexUsageReader {
    static let tailBytes = 256 * 1024          // a turn's rate_limits is always near the end
    static let maxFileAge: TimeInterval = 8 * 86_400
    static let maxLogsToRead = 32
    static let maxDirectoryEntries = 20_000

    static var defaultSessionsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: defaultSessionsDir.path)
    }

    /// The newest reading across recent session logs, or nil.
    static func read(sessionsDir: URL = defaultSessionsDir, now: Date = Date()) -> ProviderUsage? {
        // A newly opened session may not have a token_count yet. Its fresh
        // mtime must not hide the most recent reading in another session.
        return recentLogs(in: sessionsDir, now: now)
            .compactMap { url in
                SafeFile.readTail(url, maxBytes: tailBytes)
                    .flatMap { latestUsage(inTail: $0, now: now) }
            }
            .max { $0.readAt < $1.readAt }
    }

    /// Newest `.jsonl` by modification time, skipping symlinks and anything
    /// that resolves outside `root`, and files older than `maxFileAge`.
    static func newestLog(in root: URL, now: Date) -> URL? {
        recentLogs(in: root, now: now).first
    }

    private static func recentLogs(in root: URL, now: Date) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return [] }
        var recent: [(url: URL, date: Date)] = []
        var visited = 0
        for case let url as URL in walker {
            visited += 1
            guard visited <= maxDirectoryEntries else { break }
            guard url.pathExtension == "jsonl" else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) <= maxFileAge,
                  modified <= now.addingTimeInterval(5 * 60),
                  SafeFile.isInside(url, root: root)
            else { continue }
            recent.append((url, modified))
            recent.sort { $0.date > $1.date }
            if recent.count > maxLogsToRead { recent.removeLast() }
        }
        return recent.map(\.url)
    }

    /// Scan a log tail from the end for the last line carrying rate limits.
    static func latestUsage(inTail data: Data, now: Date = Date()) -> ProviderUsage? {
        // Lossy decode: a tail can start mid-codepoint; only the first
        // (partial) line is affected and it's skipped by the JSON parse.
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            if let usage = parseLine(String(line), now: now) { return usage }
        }
        return nil
    }

    static func parseLine(_ line: String, now: Date = Date()) -> ProviderUsage? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let payload = object["payload"] as? [String: Any],
              (payload["type"] as? String) == "token_count",
              let limits = payload["rate_limits"] as? [String: Any],
              (limits["limit_id"] as? String ?? "codex") == "codex"
        else { return nil }
        guard let weekly = weeklyWindow(in: limits, durationKey: "window_minutes"),
              let used = SafeFile.finiteNumber(weekly["used_percent"]),
              let readAt = SafeFile.validatedReadAt((object["timestamp"] as? String).flatMap(ISO.parse), now: now)
        else { return nil }
        // Judged against when the reading was taken: an old log's reset may
        // already be past, but never decades off.
        let resets = SafeFile.plausibleReset(
            (weekly["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) },
            now: readAt)
        let plan = (limits["plan_type"] as? String).map { $0.prefix(24).capitalized }
        return ProviderUsage(
            provider: .chatgpt, source: "Codex", plan: plan,
            weekly: UsageWindow(utilization: SafeFile.clampPercent(used), resetsAt: resets),
            readAt: readAt
        )
    }

    /// Both wire formats have primary and secondary windows. A five-hour
    /// limit can be the only one reported, or a longer period can follow
    /// the week. Neither is evidence of weekly utilization.
    static func weeklyWindow(in limits: [String: Any], durationKey: String) -> [String: Any]? {
        let windows = ["primary", "secondary"].compactMap { limits[$0] as? [String: Any] }
        if let weekly = windows.first(where: {
            SafeFile.finiteNumber($0[durationKey]) == ProviderUsage.week / 60
        }) { return weekly }
        // Preserve legacy single readings with no usable duration. Don't
        // guess between multiple windows or relabel an explicit short one.
        guard windows.count == 1, let only = windows.first else { return nil }
        if let minutes = SafeFile.finiteNumber(only[durationKey]), minutes > 0, minutes <= 31 * 24 * 60 {
            return nil
        }
        return only
    }
}
