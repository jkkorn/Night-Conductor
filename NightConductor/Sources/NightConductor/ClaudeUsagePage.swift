import AppKit
import ApplicationServices
import Foundation

/// Claude's free resets, read from the Claude app's own Usage page through
/// macOS Accessibility: what Claude already shows you on your screen, read
/// on your Mac. Anthropic doesn't share these with other apps, and we don't
/// pretend to be one of theirs.
///
/// Privacy, by construction:
///   • Off until you turn it on in Settings, and it needs your Accessibility
///     grant. Nothing happens without both.
///   • Looks only at the Claude app (by bundle id), never any other window.
///   • Keeps only short lines shaped like usage ("Weekly reset", "Expires
///     Dec 10…", "4 available"). Every other piece of text is dropped the
///     moment it's seen: never stored, logged or sent anywhere.
///   • Stores only the parsed result (titles and expiry dates), in this
///     app's preferences on this Mac. No network involved.
///   • Never clicks, types or navigates: it only reads while you happen to
///     have Claude's Usage page open.
enum ClaudeUsagePage {
    static let bundleID = "com.anthropic.claudefordesktop"
    static let enabledKey = "readClaudeUsagePage"
    private static let storeKey = "claudeUsagePageResets"
    /// Bound the walk: a long chat can have tens of thousands of elements.
    static let maxElements = 6000
    static let maxDepth = 60

    struct Reading: Equatable {
        let freeResets: [FreeReset]
        let availableCount: Int
        /// "This week · 10% used", when the page shows it.
        var weeklyUsed: Double? = nil
        /// "Resets Friday 2:00 AM", as the next such moment.
        var renews: Date? = nil
    }

    // MARK: - Reading the screen (Accessibility)

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Show macOS's own Accessibility prompt (the user grants it in System
    /// Settings; we can't and don't grant it ourselves).
    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Usage-shaped lines from the Claude app's window, or nil when it's off,
    /// not allowed, or Claude isn't running. Blocking: call off the main thread.
    /// Why the last attempt did or didn't read anything, shown in Settings
    /// so a silent failure is never a mystery.
    enum Status: String {
        case off, notAllowed, claudeNotRunning, pageNotOpen, read
        var sentence: String {
            switch self {
            case .off: return "Off."
            case .notAllowed: return "macOS hasn't allowed Accessibility for Night Conductor yet."
            case .claudeNotRunning: return "Waiting for the Claude app to be open."
            case .pageNotOpen: return "Open Claude's Settings, then Usage. It's read within a few seconds."
            case .read: return "Read from Claude's Usage page"
            }
        }
    }
    static let statusKey = "claudeUsagePageStatus"

    static var lastStatus: Status {
        Status(rawValue: UserDefaults.standard.string(forKey: statusKey) ?? "") ?? .off
    }

    static func record(_ status: Status) { UserDefaults.standard.set(status.rawValue, forKey: statusKey) }

    static func readLines() -> [String]? {
        guard isEnabled else { record(.off); return nil }
        guard isTrusted else { record(.notAllowed); return nil }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { record(.claudeNotRunning); return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // Electron builds its accessibility tree only when asked, and the
        // first time it takes a moment: ask, and look again if it's empty.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var kept: [String] = []
        for attempt in 0..<3 {
            kept = []
            var visited = 0
            walk(root, depth: 0, visited: &visited, kept: &kept)
            if kept.contains("Your usage") || attempt == 2 { break }
            Thread.sleep(forTimeInterval: 0.6)
        }
        return kept
    }

    private static func walk(_ element: AXUIElement, depth: Int, visited: inout Int, kept: inout [String]) {
        visited += 1
        guard visited <= maxElements, depth <= maxDepth else { return }
        for attribute in ["AXValue", "AXTitle", "AXDescription"] {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            if let text = value as? String, let line = usageShaped(text) { kept.append(line) }
            // Anything else is dropped here, unexamined beyond this check.
        }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
        for child in (children as? [AXUIElement]) ?? [] {
            walk(child, depth: depth + 1, visited: &visited, kept: &kept)
        }
    }

    /// The only text we keep: short lines that look like the Usage page.
    static func usageShaped(_ raw: String) -> String? {
        // Claude writes dates with non-breaking and narrow spaces
        // ("Dec\u{a0}10, 7:00\u{a0}PM"); make them plain before matching.
        let line = raw.replacingOccurrences(of: #"[\u00A0\u202F\u2009]"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line.count <= 80 else { return nil }
        let patterns = [#"^Your usage$"#, #"^Limit resets$"#, #"^\d{1,2} available$"#,
                        #"^This week$"#, #"^\d{1,3}% used$"#, #"^Resets [A-Z][a-z]+ \d{1,2}:\d{2} [AP]M$"#,
                        #"^[A-Za-z][A-Za-z0-9 ]{0,30} reset( · \d{1,2})?$"#,
                        #"^(All expire|Expires) [A-Z][a-z]{2} \d{1,2}"#]
        return patterns.contains { line.range(of: $0, options: .regularExpression) != nil } ? line : nil
    }

    // MARK: - Parsing (pure)

    /// The page's free resets, or nil when this isn't the Usage page or the
    /// parse doesn't add up (we'd rather show nothing than something wrong).
    static func parse(_ lines: [String], now: Date, calendar: Calendar = .current) -> Reading? {
        guard lines.contains("Your usage") else { return nil }

        // This week's percent and renewal: the first "% used" and "Resets …"
        // after "This week".
        var weeklyUsed: Double?, renews: Date?
        if let start = lines.firstIndex(of: "This week") {
            for line in lines[start...] {
                if weeklyUsed == nil, line.hasSuffix("% used"),
                   let n = Double(line.dropLast("% used".count)), (0...100).contains(n) { weeklyUsed = n }
                if renews == nil, line.hasPrefix("Resets ") {
                    renews = nextWeekday(String(line.dropFirst("Resets ".count)), now: now, calendar: calendar)
                }
            }
        }

        let resets: [FreeReset]
        let available: Int
        if lines.contains("Limit resets") {
            guard let countLine = lines.first(where: { $0.hasSuffix(" available") }),
                  let count = Int(countLine.split(separator: " ").first ?? ""),
                  let parsed = parseResets(lines, now: now), parsed.count == count
            else { return nil } // the page says N, we found a different number: don't trust it
            resets = parsed; available = count
        } else {
            resets = []; available = 0
        }
        guard weeklyUsed != nil || !resets.isEmpty else { return nil }
        return Reading(freeResets: resets, availableCount: available, weeklyUsed: weeklyUsed, renews: renews)
    }

    private static func parseResets(_ lines: [String], now: Date) -> [FreeReset]? {
        var resets: [FreeReset] = []
        var pending: (title: String, count: Int)?
        for line in lines {
            if line == "Limit resets" { continue }
            if line.range(of: #"^[A-Za-z][A-Za-z0-9 ]{0,30} reset( · \d{1,2})?$"#, options: .regularExpression) != nil {
                let parts = line.components(separatedBy: " · ")
                let title = parts[0]
                let count = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
                if pending?.title != title { pending = (title, count) }
                continue
            }
            if let p = pending, line.hasPrefix("All expire ") || line.hasPrefix("Expires ") {
                let dateText = line.replacingOccurrences(of: #"^(All expire|Expires) "#, with: "", options: .regularExpression)
                guard let expires = parseDate(dateText, now: now) else { return nil }
                for i in 0..<min(p.count, 20) {
                    resets.append(FreeReset(id: "claude-\(p.title)-\(Int(expires.timeIntervalSince1970))-\(i)",
                                            title: p.title, expiresAt: expires))
                }
                pending = nil
            }
        }
        return resets.isEmpty ? nil : resets
    }

    /// "Friday 2:00 AM" as the next such moment after now (local time).
    static func nextWeekday(_ text: String, now: Date, calendar: Calendar = .current) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "EEEE h:mm a"
        guard let parsed = f.date(from: text) else { return nil }
        var parts = calendar.dateComponents([.weekday, .hour, .minute], from: parsed)
        parts.second = 0
        return calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime)
    }

    /// "Mar 9, 2027, 4:59 AM GMT-3" or "Dec 10, 7:00 PM GMT-3" (no year:
    /// the next such date, so a December read of "Jan 2" means next year).
    static func parseDate(_ text: String, now: Date) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["MMM d, yyyy, h:mm a O", "MMM d, yyyy, h:mm a z"] {
            f.dateFormat = format
            if let d = f.date(from: text) { return d }
        }
        for format in ["MMM d, h:mm a O", "MMM d, h:mm a z"] {
            f.dateFormat = format
            f.defaultDate = nil
            guard let partial = f.date(from: text), let tz = f.timeZone else { continue }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone(in: text) ?? tz
            var c = cal.dateComponents([.month, .day, .hour, .minute], from: partial)
            c.year = cal.component(.year, from: now)
            guard var d = cal.date(from: c) else { continue }
            if d < now.addingTimeInterval(-86_400) { c.year! += 1; d = cal.date(from: c) ?? d }
            return d
        }
        return nil
    }

    /// "GMT-3" from the end of the text, so a yearless date is built in the
    /// page's own time zone.
    private static func timeZone(in text: String) -> TimeZone? {
        guard let r = text.range(of: #"GMT[+-]\d{1,2}(:\d{2})?$"#, options: .regularExpression) else { return nil }
        let s = text[r].dropFirst(3)
        let sign: Int = s.first == "-" ? -1 : 1
        let parts = s.dropFirst().split(separator: ":").compactMap { Int($0) }
        guard let h = parts.first else { return nil }
        return TimeZone(secondsFromGMT: sign * (h * 3600 + (parts.count > 1 ? parts[1] * 60 : 0)))
    }

    // MARK: - Remembering the last good reading

    /// The page is open only now and then, so the last good reading is kept
    /// (titles and expiry dates only) until a new one replaces it.
    static func store(_ reading: Reading, readAt: Date, defaults: UserDefaults = .standard) {
        let items = reading.freeResets.map { ["id": $0.id, "title": $0.title,
                                              "expires": $0.expiresAt?.timeIntervalSince1970 ?? 0] as [String: Any] }
        var blob: [String: Any] = ["readAt": readAt.timeIntervalSince1970, "items": items]
        if let used = reading.weeklyUsed { blob["weeklyUsed"] = used }
        if let renews = reading.renews { blob["renews"] = renews.timeIntervalSince1970 }
        defaults.set(blob, forKey: storeKey)
    }

    struct Stored { let resets: [FreeReset]; let readAt: Date; let weeklyUsed: Double?; let renews: Date? }

    static func stored(now: Date, defaults: UserDefaults = .standard) -> Stored? {
        guard let blob = defaults.dictionary(forKey: storeKey),
              let readAt = (blob["readAt"] as? NSNumber).map({ Date(timeIntervalSince1970: $0.doubleValue) }),
              let items = blob["items"] as? [[String: Any]] else { return nil }
        let resets = items.prefix(40).compactMap { item -> FreeReset? in
            guard let id = item["id"] as? String, let title = item["title"] as? String,
                  let e = (item["expires"] as? NSNumber)?.doubleValue, e > 0 else { return nil }
            let expires = Date(timeIntervalSince1970: e)
            return expires > now ? FreeReset(id: String(id.prefix(80)), title: String(title.prefix(40)), expiresAt: expires) : nil
        }
        let used = (blob["weeklyUsed"] as? NSNumber)?.doubleValue
        let renews = (blob["renews"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        return Stored(resets: resets, readAt: readAt,
                      weeklyUsed: used.flatMap { (0...100).contains($0) ? $0 : nil }, renews: renews)
    }

    static func forget(defaults: UserDefaults = .standard) { defaults.removeObject(forKey: storeKey) }
}

extension FreeReset {
    /// Gives back the whole week ("Weekly reset", ChatGPT's "Full reset"),
    /// as opposed to one model's allowance ("Fable reset").
    var isWholeWeek: Bool {
        let t = title.lowercased()
        if t.hasPrefix("weekly") || t.hasPrefix("full") || t.hasPrefix("rate limit") { return true }
        // "<Model> reset" refills one model only (Claude: "doesn't reset
        // your whole week"). Anything else we assume is a full reset.
        return !t.hasSuffix(" reset")
    }
}
