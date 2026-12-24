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
///   • Stores only parsed usage, reset names, dates, a reported holiday
///     multiplier and reading time in this app's preferences on this Mac.
///   • Never clicks, types or navigates: it only reads while you happen to
///     have Claude's Usage page open.
enum ClaudeUsagePage {
    static let bundleID = "com.anthropic.claudefordesktop"
    static let enabledKey = "readClaudeUsagePage"
    private static let storeKey = "claudeUsagePageResets"
    /// Bound the walk: a long chat can have tens of thousands of elements.
    static let maxElements = 6000
    static let maxDepth = 60
    static let maxInventoryAge: TimeInterval = 86_400

    /// Display only. Claude's percentage already reflects any extra allowance.
    struct HolidayBonus: Equatable, Sendable {
        let multiplier: Int
        /// Calendar day only. The page doesn't report a time of day.
        let endsOn: Date
    }

    struct Reading: Equatable {
        let freeResets: [FreeReset]
        let availableCount: Int
        /// "This week · 10% used", when the page shows it.
        var weeklyUsed: Double? = nil
        /// A weekday or calendar-date renewal shown on the page.
        var renews: Date? = nil
        /// A percentage-only read does not establish whether grants exist.
        var inventoryKnown: Bool = true
        var holidayBonus: HolidayBonus? = nil
    }

    // MARK: - Reading the screen (Accessibility)

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var isTrusted: Bool { AXIsProcessTrusted() }
    static var isClaudeInFront: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.isActive && !$0.isHidden }
    }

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
            case .pageNotOpen: return "Keep Claude's Settings → Usage in front. Night Conductor checks it automatically."
            case .read: return "Read from Claude's Usage page"
            }
        }
    }
    static let statusKey = "claudeUsagePageStatus"

    static var lastStatus: Status {
        Status(rawValue: UserDefaults.standard.string(forKey: statusKey) ?? "") ?? .off
    }

    static func record(_ status: Status) {
        guard lastStatus != status else { return }
        UserDefaults.standard.set(status.rawValue, forKey: statusKey)
    }

    static func readLines(attempts: Int = 3) -> [String]? {
        guard isEnabled else { record(.off); return nil }
        guard isTrusted else { record(.notAllowed); return nil }
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard !applications.isEmpty else { record(.claudeNotRunning); return nil }
        // Match the preflight when more than one Claude instance exists.
        guard let app = applications.first(where: { $0.isActive && !$0.isHidden })
        else { record(.pageNotOpen); return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        // Electron builds its accessibility tree only when asked, and the
        // first time it takes a moment: ask, and look again if it's empty.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var kept: [String] = []
        let attemptCount = min(3, max(1, attempts))
        for attempt in 0..<attemptCount {
            guard isEnabled, isTrusted, app.isActive, !app.isHidden else { return nil }
            var focused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &focused) == .success,
                  let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return [] }
            let window = unsafeBitCast(focused, to: AXUIElement.self)
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
            guard (minimized as? Bool) != true else { return [] }
            kept = []
            var visited = 0
            walk(window, depth: 0, deadline: ProcessInfo.processInfo.systemUptime + 2,
                 visited: &visited, kept: &kept)
            if kept.contains("Your usage") || attempt == attemptCount - 1 { break }
            Thread.sleep(forTimeInterval: 0.6)
        }
        return isEnabled && isTrusted && app.isActive && !app.isHidden ? kept : nil
    }

    private static func walk(_ element: AXUIElement, depth: Int, deadline: TimeInterval,
                             visited: inout Int, kept: inout [String]) {
        guard visited < maxElements, depth <= maxDepth,
              ProcessInfo.processInfo.systemUptime < deadline else { return }
        visited += 1
        AXUIElementSetMessagingTimeout(element, 0.25)
        kept.append(contentsOf: usageLines { attribute in
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            return value
        })
        guard depth < maxDepth, visited < maxElements,
              ProcessInfo.processInfo.systemUptime < deadline else { return }
        // Fetch only the number we can still visit. Copying the complete
        // children array first defeated the walk's memory/work bounds.
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success,
              count > 0 else { return }
        var children: CFArray?
        AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0,
                                      min(count, maxElements - visited), &children)
        for child in (children as? [AXUIElement]) ?? [] {
            guard visited < maxElements, ProcessInfo.processInfo.systemUptime < deadline else { break }
            walk(child, depth: depth + 1, deadline: deadline, visited: &visited, kept: &kept)
        }
    }

    /// Level indicators expose a numeric AXValue and human-readable usage
    /// in AXValueDescription. Emit structural headings before percentages
    /// regardless of which AX field supplies them. A numeric value is not a percent.
    static func usageLines(readAttribute: (String) -> Any?) -> [String] {
        let lines = ["AXTitle", "AXDescription", "AXValue", "AXValueDescription"].compactMap { attribute -> String? in
            guard let text = readAttribute(attribute) as? String else { return nil }
            return usageShaped(text)
        }
        func isHeading(_ line: String) -> Bool { line == "This week" || weeklySectionBoundaries.contains(line) }
        return lines.filter(isHeading) + lines.filter { !isHeading($0) }
    }

    /// The only text we keep: short lines that look like the Usage page.
    static func usageShaped(_ raw: String) -> String? {
        guard raw.utf16.count <= 160 else { return nil }
        // Claude writes dates with non-breaking and narrow spaces
        // ("Dec\u{a0}10, 7:00\u{a0}PM"); make them plain before matching.
        let line = raw.replacingOccurrences(of: #"[\u00A0\u202F\u2009]"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line.count <= 80 else { return nil }
        guard !line.hasPrefix("Reset for free ") else { return nil }
        if weeklySectionBoundaries.contains(line) { return line }
        // The badge may be part of the heading. It cannot establish a promotion by itself.
        if line == "This week 2x" || line == "This week 2×" { return "This week" }
        if line.hasPrefix("Resets "),
           String(line.dropFirst("Resets ".count)).range(of: datedRenewalPattern, options: .regularExpression) != nil {
            return line
        }
        let patterns = [#"^Your usage$"#, #"^Limit resets$"#, #"^\d{1,2} available$"#,
                        #"^This week$"#, #"^\d{1,3}%( used)?$"#,
                        weeklySummaryPattern, holidayEndPattern, holidayMultiplierPattern,
                        #"^Resets (Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday) \d{1,2}:\d{2} [AP]M$"#,
                        #"^[A-Za-z][A-Za-z0-9 ]{0,30} reset( · \d{1,2})?$"#,
                        #"^(All expire|Expires) [A-Z][a-z]{2} \d{1,2}, (\d{4}, )?\d{1,2}:\d{2} [AP]M GMT([+-]\d{1,2}(:\d{2})?)?$"#]
        return patterns.contains { line.range(of: $0, options: .regularExpression) != nil } ? line : nil
    }

    private static let weeklySectionBoundaries: Set<String> = [
        "Fable", "Sonnet", "Opus", "Haiku", "Claude Code", "Cowork", "Limit resets", "Usage credits",
        "Usage we’re covering for you", "Usage we're covering for you", "Holiday usage",
    ]
    private static let weeklySummaryPattern = #"^[0-9]{1,3}% of your weekly limit used\.?$"#
    private static let holidayEndPattern = #"^Ends (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) [0-9]{1,2}$"#
    private static let holidayMultiplierPattern = #"^[2-9][x×] as far$"#
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let datedRenewalPattern = #"^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) ([0-9]{1,2}), (?:([0-9]{4}), )?([0-9]{1,2}):([0-9]{2}) (AM|PM)(?: GMT([+-][0-9]{1,2}(?::[0-9]{2})?))?$"#

    // MARK: - Parsing (pure)

    /// The page's free resets, or nil when this isn't the Usage page or the
    /// parse doesn't add up (we'd rather show nothing than something wrong).
    static func parse(_ lines: [String], now: Date, calendar: Calendar = .current) -> Reading? {
        guard let heading = lines.firstIndex(of: "Your usage") else { return nil }

        // Only values within the weekly section may establish this week's
        // usage. A missing weekly value must not borrow a model's percentage.
        var weeklyUsed: Double?, renews: Date?
        if let start = lines[heading...].firstIndex(of: "This week") {
            // Some level indicators only expose a bare number. In that case
            // the explicit weekly summary above the meter is still evidence.
            let summaries = Set(lines[heading..<start].compactMap { line -> Double? in
                guard line.range(of: weeklySummaryPattern, options: .regularExpression) != nil,
                      let n = Double(line.prefix(while: \.isNumber)), (0...100).contains(n) else { return nil }
                return n
            })
            var invalidRenewal = false
            for line in lines[start...] {
                if weeklySectionBoundaries.contains(line) { break }
                let suffix = line.hasSuffix("% used") ? "% used" : "%"
                if weeklyUsed == nil, line.hasSuffix(suffix),
                   let n = Double(line.dropLast(suffix.count)), (0...100).contains(n) { weeklyUsed = n }
                if renews == nil, line.hasPrefix("Resets ") {
                    guard let date = renewalDate(String(line.dropFirst("Resets ".count)), now: now, calendar: calendar) else {
                        // A displayed past/invalid renewal cannot become a
                        // fresh percentage with an apparently unknown window.
                        invalidRenewal = true
                        break
                    }
                    renews = date
                }
                if weeklyUsed != nil && renews != nil { break }
            }
            if let weeklyUsed, !summaries.isEmpty && !summaries.contains(weeklyUsed) {
                // Do not combine values from different page refreshes.
                return nil
            }
            if summaries.count > 1 { return nil }
            weeklyUsed = invalidRenewal ? nil : weeklyUsed ?? summaries.first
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
        guard weeklyUsed != nil || lines.contains("Limit resets") else { return nil }
        return Reading(freeResets: resets, availableCount: available, weeklyUsed: weeklyUsed, renews: renews,
                       inventoryKnown: lines.contains("Limit resets"),
                       holidayBonus: parseHolidayBonus(lines[heading...], now: now, calendar: calendar))
    }

    /// Only accept a labelled offer with its own multiplier and end date.
    /// Never use a plan badge, a weekly renewal or a grant expiry as a proxy.
    private static func parseHolidayBonus(_ lines: ArraySlice<String>, now: Date, calendar: Calendar) -> HolidayBonus? {
        guard now.timeIntervalSinceReferenceDate.isFinite,
              let start = lines.firstIndex(of: "Holiday usage") else { return nil }
        let section = lines[start...].prefix { $0 == "Holiday usage" || !weeklySectionBoundaries.contains($0) }
        let ends = Set(section.filter { $0.range(of: holidayEndPattern, options: .regularExpression) != nil })
        let multipliers = Set(section.compactMap { line -> Int? in
            guard line.range(of: holidayMultiplierPattern, options: .regularExpression) != nil else { return nil }
            return Int(line.prefix(1))
        })
        guard ends.count == 1, let end = ends.first, multipliers.count == 1, let multiplier = multipliers.first else { return nil }
        let parts = end.split(separator: " ")
        guard parts.count == 3, let index = months.firstIndex(of: String(parts[1])),
              let day = Int(parts[2]) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = calendar.timeZone
        let year = cal.component(.year, from: now)
        for candidate in [year, year + 1] {
            let components = DateComponents(year: candidate, month: index + 1, day: day)
            guard let date = cal.date(from: components), cal.dateComponents([.year, .month, .day], from: date) == components,
                  date >= cal.startOfDay(for: now), date.timeIntervalSince(now) <= 31 * 86_400 else { continue }
            return HolidayBonus(multiplier: multiplier, endsOn: date)
        }
        return nil
    }

    /// A near-future weekly renewal, including a dated label after the week
    /// has renewed. Missing years roll across December; invalid dates never
    /// normalize into a different day. This is separate from grant expiries,
    /// which can legitimately be months away.
    static func renewalDate(_ text: String, now: Date, calendar: Calendar = .current) -> Date? {
        guard now.timeIntervalSinceReferenceDate.isFinite else { return nil }
        func isUpcoming(_ date: Date) -> Bool {
            date > now && date.timeIntervalSince(now) <= 8 * 86_400
        }
        guard let expression = try? NSRegularExpression(pattern: datedRenewalPattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nextWeekday(text, now: now, calendar: calendar).flatMap { isUpcoming($0) ? $0 : nil }
        }
        func part(_ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        guard let monthName = part(1), let month = months.firstIndex(of: monthName).map({ $0 + 1 }),
              let day = part(2).flatMap(Int.init), (1...31).contains(day),
              let hour = part(4).flatMap(Int.init), (1...12).contains(hour),
              let minute = part(5).flatMap(Int.init), (0...59).contains(minute) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = calendar.timeZone
        if let offset = part(7) {
            let values = offset.dropFirst().split(separator: ":").compactMap { Int($0) }
            guard let hours = values.first, hours <= 23,
                  values.count == 1 || (0...59).contains(values[1]),
                  let zone = timeZone(in: "GMT" + offset) else { return nil }
            cal.timeZone = zone
        }
        let explicitYear = part(3).flatMap(Int.init)
        let year = explicitYear ?? cal.component(.year, from: now)
        let years = explicitYear == nil ? [year, year + 1] : [year]
        for candidateYear in years {
            let components = DateComponents(year: candidateYear, month: month, day: day,
                                            hour: hour % 12 + (part(6) == "PM" ? 12 : 0), minute: minute, second: 0)
            guard let date = cal.date(from: components),
                  cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date) == components,
                  isUpcoming(date) else { continue }
            return date
        }
        return nil
    }

    private static func parseResets(_ lines: [String], now: Date) -> [FreeReset]? {
        var resets: [FreeReset] = []
        var pending: (title: String, count: Int)?
        for line in lines {
            if line == "Limit resets" { continue }
            if line.hasPrefix("Reset for free ") { continue }
            if line.range(of: #"^[A-Za-z][A-Za-z0-9 ]{0,30} reset( · \d{1,2})?$"#, options: .regularExpression) != nil {
                let parts = line.components(separatedBy: " · ")
                let title = parts[0]
                let count = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
                guard count > 0, count <= 20 else { return nil }
                if let pending, pending.title != title || pending.count != count { return nil }
                pending = (title, count)
                continue
            }
            if let p = pending, line.hasPrefix("All expire ") || line.hasPrefix("Expires ") {
                let dateText = line.replacingOccurrences(of: #"^(All expire|Expires) "#, with: "", options: .regularExpression)
                guard let expires = parseDate(dateText, now: now),
                      expires >= now.addingTimeInterval(-86_400),
                      expires <= now.addingTimeInterval(400 * 86_400) else { return nil }
                for i in 0..<min(p.count, 20) {
                    resets.append(FreeReset(id: "claude-\(p.title)-\(Int(expires.timeIntervalSince1970))-\(i)",
                                            title: p.title, expiresAt: expires))
                }
                pending = nil
            }
        }
        return pending == nil ? resets : nil
    }

    /// "Friday 2:00 AM" as the next such moment after now (local time).
    static func nextWeekday(_ text: String, now: Date, calendar: Calendar = .current) -> Date? {
        guard text.range(of: #"^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday) \d{1,2}:\d{2} [AP]M$"#,
                         options: .regularExpression) != nil else { return nil }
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
        var blob: [String: Any] = ["readAt": readAt.timeIntervalSince1970, "items": items,
                                   "inventoryKnown": reading.inventoryKnown]
        if let used = reading.weeklyUsed { blob["weeklyUsed"] = used }
        if let renews = reading.renews { blob["renews"] = renews.timeIntervalSince1970 }
        if let bonus = reading.holidayBonus {
            blob["holidayMultiplier"] = bonus.multiplier
            blob["holidayEndsOn"] = bonus.endsOn.timeIntervalSince1970
        }
        defaults.set(blob, forKey: storeKey)
    }

    struct Stored {
        let resets: [FreeReset]
        let readAt: Date
        let weeklyUsed: Double?
        let renews: Date?
        /// False means the inventory is unknown, rather than known empty.
        let inventoryIsFresh: Bool
        let holidayBonus: HolidayBonus?
    }

    static func stored(now: Date, defaults: UserDefaults = .standard, calendar: Calendar = .current) -> Stored? {
        guard let blob = defaults.dictionary(forKey: storeKey),
              let readAtSeconds = SafeFile.finiteNumber(blob["readAt"]),
              let readAt = SafeFile.validatedReadAt(Date(timeIntervalSince1970: readAtSeconds), now: now),
              let items = blob["items"] as? [[String: Any]] else { return nil }
        let inventoryKnown = (blob["inventoryKnown"] as? Bool) ?? !items.isEmpty
        let renews = SafeFile.finiteNumber(blob["renews"])
            .flatMap { SafeFile.plausibleReset(Date(timeIntervalSince1970: $0), now: readAt) }
        let inventoryIsFresh = inventoryKnown && now.timeIntervalSince(readAt) <= maxInventoryAge
            && (renews.map { $0 > now } ?? true)
        let resets = (inventoryIsFresh ? Array(items.prefix(40)) : []).compactMap { item -> FreeReset? in
            guard let id = item["id"] as? String, let title = item["title"] as? String,
                  let e = SafeFile.finiteNumber(item["expires"]), e > 0,
                  e <= now.addingTimeInterval(400 * 86_400).timeIntervalSince1970 else { return nil }
            let expires = Date(timeIntervalSince1970: e)
            return expires > now ? FreeReset(id: String(id.prefix(80)), title: String(title.prefix(40)), expiresAt: expires) : nil
        }
        let used = SafeFile.finiteNumber(blob["weeklyUsed"])
        var bonus: HolidayBonus?
        if now.timeIntervalSince(readAt) <= maxInventoryAge,
           let n = SafeFile.finiteNumber(blob["holidayMultiplier"]), (2...9).contains(n), n.rounded() == n,
           let seconds = SafeFile.finiteNumber(blob["holidayEndsOn"]),
           let day = SafeFile.plausibleReset(Date(timeIntervalSince1970: seconds), now: readAt),
           day >= calendar.startOfDay(for: now), calendar.startOfDay(for: day) == day {
            bonus = HolidayBonus(multiplier: Int(n), endsOn: day)
        }
        return Stored(resets: resets, readAt: readAt,
                      weeklyUsed: used.flatMap { (0...100).contains($0) ? $0 : nil }, renews: renews,
                      inventoryIsFresh: inventoryIsFresh, holidayBonus: bonus)
    }

    /// The account API confirms a weekly meter, never a reset balance. A
    /// rollover or drop may mean a grant was spent. Forget the superseded
    /// page so a later rise in usage cannot bring that grant back.
    static func mergedUsage(account: ProviderUsage?, previous: UsageSample?, now: Date,
                            defaults: UserDefaults = .standard) -> ProviderUsage? {
        guard let page = stored(now: now, defaults: defaults),
              page.inventoryIsFresh || page.weeklyUsed != nil else { return account }
        if let account, account.readAt > page.readAt, account.canUseForPlanning(now: now) {
            let weekly = account.weekly
            // The page rounds percentages and renewal times to whole units.
            let afterPage = previous.flatMap { sample in
                sample.at > page.readAt && sample.at < account.readAt && (0...100).contains(sample.percent)
                    ? sample : nil
            }
            let changedWindow = [page.renews, afterPage?.resetsAt].compactMap { $0 }.contains { renewal in
                renewal <= account.readAt || (weekly.resetsAt.map { abs($0.timeIntervalSince(renewal)) > 60 } ?? false)
            }
            let newWeek = account.windowStart.map { $0.timeIntervalSince(page.readAt) > 60 } ?? false
            let dropped = [page.weeklyUsed, afterPage?.percent].compactMap { $0 }
                .contains { $0 - weekly.utilization >= 1 }
            if changedWindow || newWeek || dropped {
                store(Reading(freeResets: [], availableCount: 0, inventoryKnown: false),
                      readAt: page.readAt, defaults: defaults)
                return account
            }
        }
        var merged = account
        if let used = page.weeklyUsed, page.readAt > (account?.readAt ?? .distantPast) {
            merged = ProviderUsage(provider: .claude, source: "Claude app", plan: account?.plan,
                                   weekly: UsageWindow(utilization: used, resetsAt: page.renews), readAt: page.readAt)
        } else if merged == nil && page.inventoryIsFresh {
            // A visible inventory alone must not manufacture a 0% reading.
            merged = ProviderUsage(provider: .claude, source: "Claude app", plan: nil,
                                   weekly: UsageWindow(utilization: 0, resetsAt: page.renews), readAt: page.readAt,
                                   isResetSinceReading: true)
        }
        merged?.freeResets = page.resets
        merged?.resetInventoryReadAt = page.inventoryIsFresh ? page.readAt : nil
        merged?.holidayBonus = page.holidayBonus
        return merged
    }

    static func forget(defaults: UserDefaults = .standard) { defaults.removeObject(forKey: storeKey) }
}

extension FreeReset {
    /// Gives back the whole week ("Weekly reset", ChatGPT's "Full reset"),
    /// as opposed to one model's allowance ("Fable reset").
    var isWholeWeek: Bool {
        let t = title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        if ["weekly reset", "full reset", "rate limit reset"].contains(t) { return true }
        // An unrecognized label is not evidence of a whole-week refill.
        return false
    }
}
