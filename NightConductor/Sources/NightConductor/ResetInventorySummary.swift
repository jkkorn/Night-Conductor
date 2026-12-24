import Foundation

/// Names only scopes reported by a recognizable reset title. An unknown
/// title cannot turn into a promise to refill the whole weekly allowance.
struct ResetInventorySummary: Equatable {
    let count: Int
    let label: String
    let accessibilityLabel: String
    let scopeNote: String?

    init(resets: [FreeReset], now: Date = Date()) {
        let available = resets.filter { reset in
            guard let expiry = reset.expiresAt else { return true }
            return expiry.timeIntervalSinceReferenceDate.isFinite && expiry > now
        }
        count = available.count
        let groups = Dictionary(grouping: available, by: { Scope(title: $0.title) })
            .map { (scope: $0.key, count: $0.value.count) }
            .sorted { $0.scope.order < $1.scope.order }
        if groups.isEmpty {
            label = "No free resets reported"
            accessibilityLabel = label
            scopeNote = nil
            return
        }
        label = groups.map { $0.scope.label(count: $0.count, compact: groups.count > 1) }
            .joined(separator: " · ")
        accessibilityLabel = groups.map { $0.scope.label(count: $0.count, compact: false) }
            .joined(separator: ". ")
        let models = groups.compactMap { group -> String? in
            guard case .model(let name) = group.scope else { return nil }
            return name
        }
        var notes: [String] = []
        if models == ["Fable"] {
            notes.append("A Fable reset gives back only the weekly usage spent on Fable.")
        } else if models.count == 1, groups.count == 1 {
            notes.append("Applies only to \(models[0]).")
        } else if !models.isEmpty {
            notes.append("Model resets do not reset the whole week.")
        }
        if groups.contains(where: { $0.scope == .unknown }) {
            notes.append("Some reset scopes are unknown. Check the provider before using one.")
        }
        scopeNote = notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    static func expiryLabel(for reset: FreeReset, count: Int = 1) -> String {
        let prefix = count > 1 ? "\(count) " : ""
        let ending = count > 1 ? "resets expire" : "reset expires"
        switch Scope(title: reset.title) {
        case .full: return "\(prefix)full \(ending)"
        case .weekly: return "\(prefix)weekly \(ending)"
        case .model(let name): return "\(prefix)\(name) \(ending)"
        case .unknown: return "\(prefix)\(ending) (scope unknown)"
        }
    }

    private enum Scope: Hashable {
        case full
        case weekly
        case model(String)
        case unknown

        init(title: String) {
            let normalized = title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            switch normalized {
            case "full reset": self = .full
            case "weekly reset", "rate limit reset": self = .weekly
            case "fable reset": self = .model("Fable")
            case "sonnet reset": self = .model("Sonnet")
            case "opus reset": self = .model("Opus")
            case "haiku reset": self = .model("Haiku")
            default: self = .unknown
            }
        }

        var order: String {
            switch self {
            case .full: return "0a"
            case .weekly: return "0b"
            case .model(let name): return "1" + name
            case .unknown: return "2"
            }
        }

        func label(count: Int, compact: Bool) -> String {
            let noun = count == 1 ? "reset" : "resets"
            switch self {
            case .full: return compact ? "\(count) full" : "\(count) full \(noun)"
            case .weekly: return compact ? "\(count) weekly" : "\(count) weekly \(noun)"
            case .model(let name): return compact ? "\(count) \(name)" : "\(count) \(name) \(noun)"
            case .unknown: return compact ? "\(count) unknown scope" : "\(count) \(noun), scope unknown"
            }
        }
    }
}
