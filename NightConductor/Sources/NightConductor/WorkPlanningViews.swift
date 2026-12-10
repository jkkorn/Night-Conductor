import SwiftUI

/// A single recommendation, styled to fit each look while keeping the same wording.
struct WorkRecommendationPanel: View {
    enum Style { case nightSky, ledger, dials, agenda }
    let recommendation: WorkRecommendation
    let style: Style

    var body: some View {
        switch style {
        case .nightSky:
            content
                .glassCard(tint: .indigo)
        case .ledger:
            content
                .padding(Design.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 9))
        case .dials:
            content
                .foregroundStyle(DialsLook.cream)
                .padding(Design.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DialsLook.teal, in: .rect(cornerRadius: 14))
        case .agenda:
            content
                .foregroundStyle(AgendaLook.paper)
                .padding(Design.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AgendaLook.paper.opacity(0.08), in: .rect(cornerRadius: 6))
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Design.s) {
            Label(recommendation.headline, systemImage: recommendation.kind == .shiftWork ? "arrow.triangle.branch" : "gift")
                .font(.callout).bold()
            Text(recommendation.detail)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// If no shift is recommended, a configured schedule can still make an
/// overnight renewal easier to plan for. Both times are explicitly named.
struct WorkPlanningPanel: View {
    @EnvironmentObject private var state: AppState
    let style: WorkRecommendationPanel.Style

    var body: some View {
        if let recommendation = state.workRecommendation {
            WorkRecommendationPanel(recommendation: recommendation, style: style)
        } else if let hint {
            VStack(alignment: .leading, spacing: Design.s) {
                Label("Last scheduled work before renewal", systemImage: "calendar")
                    .font(.caption).bold()
                Text(hint).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(style == .dials ? DialsLook.charcoal : (style == .agenda ? AgendaLook.paper : Color.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var hint: String? {
        WorkDeadlineHint.text(usages: state.providers, schedule: state.workSchedule, now: Date(), calendar: .current)
    }
}

enum WorkDeadlineHint {
    static func text(usages: [ProviderUsage], schedule: WorkSchedule?, now: Date, calendar: Calendar) -> String? {
        guard let schedule, schedule.isValid else { return nil }
        let candidates = usages.compactMap { usage -> (ProviderUsage, Date, Date)? in
            guard usage.canUseForPlanning(now: now), let renewal = usage.weekly.resetsAt,
                  renewal > now, let deadline = schedule.practicalDeadline(before: renewal, calendar: calendar),
                  deadline > now, deadline < renewal else { return nil }
            return (usage, deadline, renewal)
        }
        guard let (usage, deadline, renewal) = candidates.min(by: { $0.1 < $1.1 }) else { return nil }
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar,
                                     timeZone: calendar.timeZone).weekday(.wide).hour().minute()
        let end = deadline.formatted(style)
        let minutes = SafeNumber.int(schedule.workSeconds(from: now, to: deadline, calendar: calendar) / 60)
        let workLeft = minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m")
        let opportunity = minutes > 0 ? "About \(workLeft) of scheduled work left. " : ""
        return opportunity + "Work ends \(end); \(usage.provider.displayName) renews \(ResetWatch.deadline(renewal, now: now, calendar: calendar))."
    }
}

/// Local planning preferences; disabled until the user opts in.
enum WorkScheduleSettings {
    static let enabledKey = "workingHoursEnabled"
    static let startHourKey = "workingHoursStartHour"
    static let endHourKey = "workingHoursEndHour"
    static let weekdaysKey = "workingHoursWeekdays"
    static let sourceKey = "workingHoursSource"
    static let defaultStart = 9
    static let defaultEnd = 17
    // Calendar uses Sunday=1 through Saturday=7.
    static let defaultDays = (2...6).reduce(0) { $0 | (1 << $1) }

    static func load(defaults: UserDefaults = .standard) -> WorkSchedule? {
        guard defaults.bool(forKey: enabledKey) else { return nil }
        let start = defaults.object(forKey: startHourKey) == nil ? defaultStart : defaults.integer(forKey: startHourKey)
        let end = defaults.object(forKey: endHourKey) == nil ? defaultEnd : defaults.integer(forKey: endHourKey)
        let mask = defaults.object(forKey: weekdaysKey) == nil ? defaultDays : defaults.integer(forKey: weekdaysKey)
        let schedule = WorkSchedule(startHour: start, endHour: end,
                                    weekdays: Set((1...7).filter { mask & (1 << $0) != 0 }))
        return schedule.isValid ? schedule : nil
    }
}

struct WorkingHoursSettings: View {
    @EnvironmentObject private var state: AppState
    @AppStorage(WorkScheduleSettings.enabledKey) private var enabled = false
    @AppStorage(WorkScheduleSettings.startHourKey) private var startHour = WorkScheduleSettings.defaultStart
    @AppStorage(WorkScheduleSettings.endHourKey) private var endHour = WorkScheduleSettings.defaultEnd
    @AppStorage(WorkScheduleSettings.weekdaysKey) private var weekdays = WorkScheduleSettings.defaultDays
    @AppStorage(WorkScheduleSettings.sourceKey) private var source = "custom"

    private var valid: Bool {
        WorkSchedule(startHour: startHour, endHour: endHour,
                     weekdays: Set((1...7).filter { weekdays & (1 << $0) != 0 })).isValid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.s) {
            Toggle("Use working hours for recommendations", isOn: $enabled)
                .font(.caption).toggleStyle(.checkbox)
            Text("Optional. Uses your working hours for pace estimates and practical renewal deadlines. These are hours you choose, not computer-activity tracking.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if enabled {
                if source == "assumed" {
                    Text("Starting with normal working hours: Monday–Friday, 09:00–17:00. Change them below if needed.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if source == "estimated" {
                    Text("Estimated from recent local display activity. This is an availability window, not a record of hours worked. Adjust it below.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { startPicker; endPicker }
                    VStack(alignment: .leading) { startPicker; endPicker }
                }
                .font(.caption).controlSize(.small)
                Text("Working days").font(.caption)
                HStack(spacing: Design.s) {
                    ForEach(orderedDays, id: \.self) { day in
                        let selected = weekdays & (1 << day) != 0
                        Button {
                            weekdays ^= 1 << day
                        } label: {
                            VStack(spacing: 2) {
                                Text(dayName(day, abbreviated: true)).lineLimit(1).minimumScaleFactor(0.7)
                                Image(systemName: selected ? "checkmark" : "circle")
                                    .font(.system(size: 8)).accessibilityHidden(true)
                            }
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Design.s)
                            .background(selected ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.1),
                                        in: .rect(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(dayName(day, abbreviated: false))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                if !valid {
                    Text("Choose at least one day and different start and end times. Until then, recommendations use the exact renewal time.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if endHour < startHour {
                    Text("The end time is on the following day.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: enabled) { _, _ in state.workingHoursChanged() }
        .onChange(of: startHour) { _, _ in state.workingHoursChanged() }
        .onChange(of: endHour) { _, _ in state.workingHoursChanged() }
        .onChange(of: weekdays) { _, _ in state.workingHoursChanged() }
    }

    private var startPicker: some View {
        Picker("Start", selection: $startHour) {
            ForEach(0..<24, id: \.self) { hour in Text(hourText(hour)).tag(hour) }
        }
    }

    private var endPicker: some View {
        Picker("End", selection: $endHour) {
            ForEach(0...24, id: \.self) { hour in Text(hourText(hour)).tag(hour) }
        }
    }

    private var orderedDays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    private func dayName(_ day: Int, abbreviated: Bool) -> String {
        let names = abbreviated ? Calendar.current.shortWeekdaySymbols : Calendar.current.weekdaySymbols
        return names[day - 1]
    }

    private func hourText(_ hour: Int) -> String { String(format: "%02d:00", hour) }
}
