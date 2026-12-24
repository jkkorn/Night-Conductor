import Foundation

/// Bounded, symlink-aware reads for files other apps wrote. Everything read
/// through here is untrusted: callers take numbers and display strings out of
/// it, never paths or arguments.
enum SafeFile {
    /// True when `url` (symlinks resolved) sits strictly under `root`.
    static func isInside(_ url: URL, root: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        return resolved.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    static func isRegularNonSymlink(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true
    }

    /// The last `maxBytes` of a file (whole file if smaller). Nil for a
    /// symlink, FIFO, device or anything else that isn't a regular file.
    static func readTail(_ url: URL, maxBytes: Int) -> Data? {
        guard maxBytes >= 0, maxBytes < Int.max, let (handle, size) = openRegular(url) else { return nil }
        defer { try? handle.close() }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil else { return nil }
        return try? handle.read(upToCount: maxBytes) ?? Data()
    }

    /// A whole file, refusing anything larger than `maxBytes`, a symlink, or
    /// anything that isn't a regular file. The checks run on the opened
    /// descriptor, so the file can't be swapped between check and read.
    static func readAll(_ url: URL, maxBytes: Int) -> Data? {
        guard maxBytes >= 0, maxBytes < Int.max, let (handle, size) = openRegular(url) else { return nil }
        defer { try? handle.close() }
        guard size <= UInt64(maxBytes),
              let data = try? handle.read(upToCount: maxBytes + 1) ?? Data(),
              data.count <= maxBytes   // grew since fstat: refuse rather than truncate
        else { return nil }
        return data
    }

    /// Opens without following a final symlink and without blocking on a
    /// FIFO, then confirms through `fstat` that it's a regular file.
    private static func openRegular(_ url: URL) -> (FileHandle, UInt64)? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            close(fd)
            return nil
        }
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), UInt64(info.st_size))
    }

    /// A reset time someone else wrote, kept only if it's plausible: not in
    /// the past by more than a day, not further out than `horizon`. Anything
    /// else (including 1e300) is dropped before it can reach an `Int(...)`.
    static func plausibleReset(_ date: Date?, now: Date = Date(),
                               horizon: TimeInterval = 31 * 86_400) -> Date? {
        guard let date, date.timeIntervalSince1970.isFinite,
              date >= now.addingTimeInterval(-86_400),
              date <= now.addingTimeInterval(horizon) else { return nil }
        return date
    }

    /// A reading time from another app: never in the future (that would
    /// freeze the sample log, which rejects anything older than its last).
    static func plausibleReadAt(_ date: Date?, now: Date = Date()) -> Date {
        guard let date, date.timeIntervalSince1970.isFinite else { return now }
        return min(date, now)
    }

    /// A cached reading needs a real timestamp. Inventing "now" for missing
    /// or corrupt dates would make an old allowance look freshly checked.
    static func validatedReadAt(_ date: Date?, now: Date = Date()) -> Date? {
        guard let date, date.timeIntervalSince1970.isFinite,
              date.timeIntervalSince1970 > 0,
              date <= now.addingTimeInterval(5 * 60) else { return nil }
        return min(date, now)
    }

    /// JSON booleans bridge to NSNumber too, but are never usage numbers.
    static func finiteNumber(_ raw: Any?) -> Double? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    /// 0...100 at 0.01 resolution. Rounding matters: a denormal like 1e-300
    /// would otherwise survive as a "usual rate" and blow a ratio up to 1e300.
    static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return (min(100, max(0, value)) * 100).rounded() / 100
    }
}

/// Double to Int for display text and keys, without trapping. `Int(_:)`
/// crashes on NaN, infinity and anything past Int's range; numbers here come
/// from other apps' files and network responses, so none of those can be ruled out.
enum SafeNumber {
    /// Comfortably inside Int's range, and far past any real value shown.
    static let limit = 1e15

    static func int(_ value: Double, _ rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(limit, max(-limit, value)).rounded(rule))
    }

    /// "about 3x your usual": nil when there's no usable baseline, capped so
    /// a near-zero baseline can't produce an absurd multiple.
    static let maxMultiple = 999.0

    static func multiple(_ recent: Double, over usual: Double) -> Int? {
        guard recent.isFinite, usual.isFinite, usual > 0 else { return nil }
        let ratio = recent / usual
        return int(ratio.isFinite ? min(ratio, maxMultiple) : maxMultiple)
    }
}
