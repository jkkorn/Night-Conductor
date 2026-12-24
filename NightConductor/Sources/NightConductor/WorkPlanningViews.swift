import SwiftUI

/// A what-if estimate never changes the real meter or notification policy.
struct WorkPlanningPanel: View {
    enum Style { case nightSky, ledger, dials, agenda }
    @EnvironmentObject private var state: AppState
    @State private var planning = false
    @Environment(\.showBlockPreview) private var showBlockPreview
    @State private var minutes = 60
    let style: Style

    var body: some View {
        let expanded = planning || (state.isScreenshot && showBlockPreview)
        let recommendation = expanded ? nil : state.workRecommendation
        let now = Date()
        let hint = !expanded && recommendation == nil ? WorkDeadlineHint.text(
            usages: state.providers, schedule: state.workSchedule, now: now, calendar: .current, assessments: state.assessments) : nil
        if !state.providers.isEmpty {
            VStack(alignment: .leading, spacing: Design.m) {
                if let recommendation {
                    VStack(alignment: .leading, spacing: Design.s) {
                        HStack(spacing: Design.m) {
                            ProviderIcon(provider: recommendation.provider, size: 20)
                            Text(recommendation.headline)
                                .font(.callout.bold())
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(recommendation.detail)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        if recommendation.provider == .chatgpt,
                           recommendation.kind == .useReset || recommendation.kind == .planReset {
                            Text("Review it in ChatGPT’s Usage & billing settings.")
                                .font(.caption.bold()).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                } else if let hint, !expanded {
                    Label(hint, systemImage: "calendar")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                if recommendation != nil || (hint != nil && !expanded) {
                    Rectangle().fill(.primary.opacity(0.12)).frame(height: 1)
                }
                Button {
                    planning.toggle()
                } label: {
                    HStack(spacing: Design.s) {
                        Image(systemName: "clock")
                        Text("Plan a work block").fontWeight(.medium)
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .accessibilityHidden(true)
                    }
                    .font(.callout)
                    .frame(minHeight: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("workBlockButton")
                if expanded { block(now: now) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(style == .nightSky ? Design.l : Design.m)
            .foregroundStyle(foreground)
            .background(background, in: .rect(cornerRadius: style == .dials ? 14 : Design.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: style == .dials ? 14 : Design.cardRadius)
                    .strokeBorder(foreground.opacity(0.12))
            }
        }
    }

    private var foreground: Color {
        switch style {
        case .nightSky, .ledger: return .primary
        case .dials: return DialsLook.cream
        case .agenda: return AgendaLook.paper
        }
    }

    private var background: Color {
        switch style {
        case .nightSky: return .indigo.opacity(0.18)
        case .ledger: return Color(nsColor: .controlBackgroundColor)
        case .dials: return DialsLook.teal
        case .agenda: return AgendaLook.paper.opacity(0.08)
        }
    }

    private func block(now: Date) -> some View {
        VStack(alignment: .leading, spacing: Design.m) {
            HStack(spacing: Design.s) {
                ForEach(WorkBlockEstimate.durations, id: \.self) { duration in
                    let selected = duration == minutes
                    Button {
                        minutes = duration
                    } label: {
                        Text(duration == 30 ? "30 min" : "\(duration / 60) hr")
                            .font(.caption.weight(selected ? .bold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background(foreground.opacity(selected ? 0.2 : 0.05), in: .rect(cornerRadius: 5))
                            .overlay {
                                RoundedRectangle(cornerRadius: 5).strokeBorder(foreground.opacity(selected ? 0.6 : 0))
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(duration == 30 ? "30 minutes" : (duration == 60 ? "1 hour" : "\(duration / 60) hours"))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Grid(alignment: .trailing, horizontalSpacing: Design.m, verticalSpacing: Design.m) {
                GridRow {
                    Text("By \(now.addingTimeInterval(Double(minutes) * 60).formatted(date: .omitted, time: .shortened))")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .gridColumnAlignment(.leading)
                    Text("Typical").frame(maxWidth: .infinity, alignment: .trailing)
                    Text("Busy").frame(maxWidth: .infinity, alignment: .trailing)
                }
                .fontWeight(.semibold)
                ForEach(state.providers) { usage in
                    let result = WorkBlockEstimate.evaluate(usage: usage, assessment: state.assessments[usage.id] ?? .unknown,
                                                            minutes: minutes, now: now,
                                                            samples: state.sampleLog.samples(for: usage.id))
                    GridRow {
                        HStack(spacing: Design.s) {
                            ProviderIcon(provider: usage.id, size: 14)
                            Text(usage.id.displayName).fontWeight(.medium)
                        }
                        if case .scenarios(let typical, let busy) = result {
                            Text(UsageWording.used(typical))
                            blockValue(busy)
                        } else if case .estimate(let used, _) = result, used < 100 {
                            Text("Learning").accessibilityLabel("Needs more history for a typical block")
                            blockValue(used)
                        } else {
                            Text(result.label)
                                .gridCellColumns(2)
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(usage.id.displayName). \(result.label)")
                }
            }
            .font(.caption.monospacedDigit())
            .frame(maxWidth: .infinity)
            Text("Typical is based on similar blocks. Busy accounts for heavier use and your latest pace. Both are estimates.")
                .font(.caption).foregroundStyle(foreground.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func blockValue(_ percent: Double) -> some View {
        HStack(spacing: Design.xs) {
            if percent >= ResetPlanner.nearLimit {
                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            }
            Text(percent >= 100 ? "May hit limit" : UsageWording.used(percent))
                .multilineTextAlignment(.trailing)
        }
    }
}

extension WorkBlockEstimate {
    var label: String {
        switch self {
        case .refresh: return "Needs a fresh reading"
        case .atLimit: return "Already at limit"
        case .renewsDuringBlock(let time): return "Renews at \(time.formatted(date: .omitted, time: .shortened))"
        case .limitBeforeRenewal(let time): return "May run out before the \(time.formatted(date: .omitted, time: .shortened)) renewal"
        case .learning: return "Needs more history"
        case .estimate(let used, _):
            return used >= 100 ? "May hit the limit" : "Busy block, about \(UsageWording.used(used)). Learning typical usage."
        case .scenarios(let typical, let busy):
            let high = busy >= 100 ? "may hit the limit" : UsageWording.used(busy)
            return "Typical block, \(UsageWording.used(typical)). Busy block, \(high)."
        }
    }
}

extension EnvironmentValues {
    @Entry var showBlockPreview = false
}

enum WorkDeadlineHint {
    static func text(usages: [ProviderUsage], schedule: WorkSchedule?, now: Date, calendar: Calendar,
                     assessments: [ProviderID: BurnAssessment] = [:]) -> String? {
        let current = usages.filter { $0.canAdvise(now: now) }
        if let soon = current.filter({ usage in
            let signal = assessments[usage.provider] ?? .unknown
            guard let renewal = usage.weekly.resetsAt else { return false }
            return renewal.timeIntervalSince(now) <= 2 * 3600 && usage.weekly.utilization <= 60
                && !signal.isBurningHot && signal.runsOutAt == nil
        }).min(by: { ($0.weekly.resetsAt ?? .distantFuture) < ($1.weekly.resetsAt ?? .distantFuture) }),
           let renewal = soon.weekly.resetsAt {
            return "\(soon.provider.displayName) is \(UsageWording.used(soon.weekly.utilization)) and renews \(ResetWatch.deadline(renewal, now: now, calendar: calendar)). A good window for a flexible task."
        }
        guard let schedule, schedule.isValid else { return nil }
        let candidates = current.compactMap { usage -> (ProviderUsage, Date, Date)? in
            guard let renewal = usage.weekly.resetsAt,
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
        return opportunity + "Work ends \(end). \(usage.provider.displayName) renews \(ResetWatch.deadline(renewal, now: now, calendar: calendar))."
    }
}

/// Default to a regular workweek only when there is no saved choice.
enum WorkScheduleSettings {
    static let enabledKey = "workingHoursEnabled"
    static let startHourKey = "workingHoursStartHour"
    static let endHourKey = "workingHoursEndHour"
    static let weekdaysKey = "workingHoursWeekdays"
    static let sourceKey = "workingHoursSource"
    static let skippedShiftKey = "workingHoursSkippedShiftDay"
    static let defaultStart = 9
    static let defaultEnd = 17
    // Calendar uses Sunday=1 through Saturday=7.
    static let defaultDays = (2...6).reduce(0) { $0 | (1 << $1) }

    static func load(defaults: UserDefaults = .standard, now: Date = Date(),
                     calendar: Calendar = .current) -> WorkSchedule? {
        let start = defaults.object(forKey: startHourKey) == nil ? defaultStart : defaults.integer(forKey: startHourKey)
        let end = defaults.object(forKey: endHourKey) == nil ? defaultEnd : defaults.integer(forKey: endHourKey)
        let mask = defaults.object(forKey: weekdaysKey) == nil ? defaultDays : defaults.integer(forKey: weekdaysKey)
        var schedule = WorkSchedule(startHour: start, endHour: end,
                                    weekdays: Set((1...7).filter { mask & (1 << $0) != 0 }))
        // Demo renders override the schedule in the argument domain. Never
        // apply a personal exception or prune it against those sample hours.
        if defaults.volatileDomain(forName: UserDefaults.argumentDomain)[enabledKey] == nil,
           let saved = defaults.object(forKey: skippedShiftKey) {
            schedule.skippedShiftDay = saved as? Date
            if schedule.pendingSkip(now: now, calendar: calendar) == nil {
                defaults.removeObject(forKey: skippedShiftKey)
                schedule.skippedShiftDay = nil
            }
        }
        guard defaults.object(forKey: enabledKey) == nil || defaults.bool(forKey: enabledKey) else { return nil }
        return schedule.isValid ? schedule : nil
    }

    static func skip(_ day: Date?, defaults: UserDefaults = .standard, now: Date = Date(),
                     calendar: Calendar = .current) {
        guard let day else {
            defaults.removeObject(forKey: skippedShiftKey)
            return
        }
        guard let schedule = load(defaults: defaults, now: now, calendar: calendar),
              schedule.shiftChoices(now: now, calendar: calendar).contains(day) else { return }
        defaults.set(day, forKey: skippedShiftKey)
    }
}

struct WorkingHoursSettings: View {
    @EnvironmentObject private var state: AppState
    @AppStorage(WorkScheduleSettings.enabledKey) private var enabled = true
    @AppStorage(WorkScheduleSettings.startHourKey) private var startHour = WorkScheduleSettings.defaultStart
    @AppStorage(WorkScheduleSettings.endHourKey) private var endHour = WorkScheduleSettings.defaultEnd
    @AppStorage(WorkScheduleSettings.weekdaysKey) private var weekdays = WorkScheduleSettings.defaultDays
    @AppStorage(WorkScheduleSettings.sourceKey) private var source = "assumed"

    private var valid: Bool {
        WorkSchedule(startHour: startHour, endHour: endHour,
                     weekdays: Set((1...7).filter { weekdays & (1 << $0) != 0 })).isValid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Design.s) {
            Toggle("Use working hours for recommendations", isOn: $enabled)
                .font(.caption).toggleStyle(.checkbox)
            Text("Estimates your pace and reminds you before work ends. You can change these hours anytime.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if enabled {
                if source == "assumed" {
                    Text("Assuming Monday to Friday, 09:00 to 17:00.")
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
                if valid, let schedule = state.workSchedule {
                    skipControls(schedule, now: Date())
                }
            }
        }
        .onChange(of: enabled) { _, _ in state.workingHoursChanged() }
        .onChange(of: startHour) { _, _ in state.workingHoursChanged() }
        .onChange(of: endHour) { _, _ in state.workingHoursChanged() }
        .onChange(of: weekdays) { _, _ in state.workingHoursChanged() }
    }

    @ViewBuilder
    private func skipControls(_ schedule: WorkSchedule, now: Date) -> some View {
        let style = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
        let choices = schedule.shiftChoices(now: now, calendar: .current)
        HStack(spacing: Design.s) {
            if !state.isScreenshot, let day = schedule.pendingSkip(now: now, calendar: .current) {
                Text("Skipping \(day.formatted(style)) only.")
                Button("Undo") { skip(nil) }
                    .accessibilityLabel("Restore the shift starting \(day.formatted(style))")
            } else {
                ForEach(choices, id: \.self) { day in
                    Button("Skip \(day.formatted(style))") { skip(day) }
                        .accessibilityLabel("Skip the shift starting \(day.formatted(style)) once")
                        .help("Leave this shift out of recommendations and reminders. Your usual week stays the same.")
                }
            }
        }
        .font(.caption)
        .controlSize(.small)
    }

    private func skip(_ day: Date?) {
        guard !state.isScreenshot else { return }
        WorkScheduleSettings.skip(day)
        state.workingHoursChanged(markCustom: false)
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
