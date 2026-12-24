import AppKit
import SwiftUI

/// Hidden CLI mode that renders the popover to a PNG for docs/marketing:
///   NightConductor --render-screenshot out.png [--settings]
/// Uses representative demo data so real session titles never ship.
@MainActor
enum Screenshotter {
    /// `light` renders the way a Mac in Light mode sees the popover, so a
    /// dark-only assumption can't hide behind dark-only docs.
    static func render(to path: String, showSettings: Bool, state stateName: String = "default",
                       hour: Double = 23, light: Bool = false, look: String? = nil) {
        // ImageRenderer can't draw NSView-backed controls (Toggle, Stepper,
        // Slider), so render in a real off-to-the-side window and snapshot
        // the view hierarchy instead — that draws everything.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        app.finishLaunching()

        NightSkyView.hourOverride = hour // docs default to night (23)
        // A process-local override lets @AppStorage see the demo look without
        // ever changing the running app's preferences, even if rendering fails.
        let defaults = UserDefaults.standard
        let previousArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = previousArguments
        if let look { arguments[Look.key] = look }
        arguments[ClaudeUsagePage.enabledKey] = false
        arguments[WorkScheduleSettings.enabledKey] = false
        if showSettings && stateName == "workHours" {
            arguments[WorkScheduleSettings.enabledKey] = true
            arguments[WorkScheduleSettings.startHourKey] = 9
            arguments[WorkScheduleSettings.endHourKey] = 17
            arguments[WorkScheduleSettings.weekdaysKey] = WorkScheduleSettings.defaultDays
            arguments[WorkScheduleSettings.sourceKey] = "assumed"
        }
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain) }
        let state = demoState(stateName)
        let root = MenuView(showSettings: showSettings)
            .environmentObject(state)
            .frame(width: 340)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.colorScheme, light ? .light : .dark)
            .environment(\.isStillRender, true)
        renderHosting(AnyView(root.environment(\.showBlockPreview, stateName == "block")), to: path)
    }

    /// Render the menu-bar label at a few usage levels on a dark strip, to
    /// verify it reads as a consumption gauge.
    static func renderMenuBar(to path: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        app.finishLaunching()
        let strip = HStack(spacing: 22) {
            ForEach([18.0, 52.0, 91.0], id: \.self) { v in
                HStack(spacing: 3) {
                    UsageRing(value: v)
                    Text("\(Int(v))%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 24)
        .background(Color(red: 0.13, green: 0.13, blue: 0.15))
        .environment(\.colorScheme, .dark)
        renderHosting(strip.fixedSize(), to: path)
    }

    private static func renderHosting(_ rootView: some View, to path: String) {
        let hosting = NSHostingView(rootView: rootView)
        hosting.appearance = NSApplication.shared.appearance
        hosting.frame = NSRect(x: 0, y: 0, width: 340, height: 900)

        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.appearance = NSApplication.shared.appearance
        window.isOpaque = true
        window.backgroundColor = NSColor.windowBackgroundColor
        window.orderFrontRegardless()

        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let fitting = hosting.fittingSize
        window.setContentSize(fitting)
        hosting.frame = NSRect(origin: .zero, size: fitting)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        // Render at 2x so docs/marketing images are retina-crisp. An offscreen
        // window has a 1.0 backing scale, so bitmapImageRepForCachingDisplay
        // would give soft 1x output; allocate an explicit 2x rep instead.
        let scale = 2
        let bounds = hosting.bounds
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(bounds.width) * scale,
            pixelsHigh: Int(bounds.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            FileHandle.standardError.write(Data("snapshot failed\n".utf8))
            exit(1)
        }
        rep.size = bounds.size // points; 2x pixels gives a retina-scale image
        hosting.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("encode failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            FileHandle.standardError.write(Data("write failed: \(error)\n".utf8))
            exit(1)
        }
        window.orderOut(nil)
        print("Wrote \(path)")
    }

    /// Demo readings for the share card render (never real account data).
    static func demoProviders(now: Date = Date()) -> [ProviderUsage] {
        [
            ProviderUsage(provider: .claude, source: "Claude Code", plan: "Ultra",
                          weekly: UsageWindow(utilization: 69, resetsAt: now.addingTimeInterval(86_400)), readAt: now),
            ProviderUsage(provider: .chatgpt, source: "ChatGPT account", plan: "Pro",
                          weekly: UsageWindow(utilization: 77, resetsAt: now.addingTimeInterval(4 * 86_400)), readAt: now),
            ProviderUsage(provider: .grok, source: "Grok Bot", plan: "Grok Bot Plan",
                          weekly: UsageWindow(utilization: 16, resetsAt: now.addingTimeInterval(5 * 86_400)), readAt: now),
        ]
    }

    private static func demoState(_ name: String = "default") -> AppState {
        // Per-state knobs so we can audit every visual state as a still.
        let weekly = name == "high" ? 76.0 : (name == "waiting" ? 100.0 : 29.0)

        let state = AppState(forScreenshots: true)
        let now = Date()
        state.usage = UsageSnapshot(
            fiveHour: nil, // Claude is weekly-only now
            sevenDay: UsageWindow(utilization: weekly, resetsAt: now.addingTimeInterval(1.6 * 86_400)),
            scopedWeekly: ScopedWeekly(
                modelName: "Fable",
                window: UsageWindow(utilization: 41, resetsAt: now.addingTimeInterval(3.4 * 86_400))
            ),
            plan: "Ultra",
            fetchedAt: now
        )
        let claude = ProviderUsage.claude(from: state.usage!)
        var chatgpt = ProviderUsage(provider: .chatgpt, source: "Codex", plan: "Pro",
                                    weekly: UsageWindow(utilization: name == "high" ? 71 : 26,
                                                        resetsAt: now.addingTimeInterval(5.1 * 86_400)),
                                    readAt: now.addingTimeInterval(-120))
        chatgpt.freeResets = [
            FreeReset(id: "demo-c1", title: "Full reset", expiresAt: now.addingTimeInterval(2.2 * 86_400)),
            FreeReset(id: "demo-c2", title: "Full reset", expiresAt: now.addingTimeInterval(23 * 86_400)),
        ]
        let grok = ProviderUsage(provider: .grok, source: "Grok Bot", plan: "Grok Bot Plan",
                                 weekly: UsageWindow(utilization: 52, resetsAt: now.addingTimeInterval(1.8 * 86_400)),
                                 readAt: now.addingTimeInterval(-2 * 86_400))
        // "reset": the Codex reading predates its weekly reset (the case a
        // real Mac hit when Codex hadn't run since the reset).
        state.providers = name == "reset"
            ? [claude, ProviderUsage(provider: .chatgpt, source: "Codex", plan: "Pro",
                                     weekly: UsageWindow(utilization: 94, resetsAt: now.addingTimeInterval(-4 * 86_400)),
                                     readAt: now.addingTimeInterval(-5 * 86_400)).normalized(now: now), grok]
            : [claude, chatgpt, grok]
        state.assessments = [
            .claude: BurnAssessment(evenPacePercent: 77, runsOutAt: nil, recentRate: name == "high" ? 9 : 2, usualRate: 3,
                                    isBurningHot: name == "high"),
            .chatgpt: BurnAssessment(evenPacePercent: 27,
                                     runsOutAt: name == "high" ? now.addingTimeInterval(2.2 * 86_400) : nil,
                                     recentRate: 1, usualRate: 2, isBurningHot: false),
            .grok: BurnAssessment(evenPacePercent: 74, runsOutAt: nil, recentRate: nil, usualRate: nil,
                                  isBurningHot: false),
        ]
        // Edge states, so every look can be checked where real users land.
        switch name {
        case "paired":
            let cal = Calendar.current
            let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
            let early = cal.date(bySettingHour: 2, minute: 0, second: 0, of: next)!
            var first = ProviderUsage(provider: .claude, source: "Demo", plan: "Ultra",
                weekly: UsageWindow(utilization: 42, resetsAt: early), readAt: now)
            first.holidayBonus = .init(multiplier: 2, endsOn: cal.date(byAdding: .day, value: 10, to: next)!)
            first.freeResets = (1...3).map {
                FreeReset(id: "model-\($0)", title: "Fable reset", expiresAt: early.addingTimeInterval(75 * 86_400))
            }
            var second = ProviderUsage(provider: .chatgpt, source: "Demo", plan: "Pro",
                weekly: UsageWindow(utilization: 95, resetsAt: now.addingTimeInterval(4 * 86_400)), readAt: now)
            second.freeResets = [FreeReset(id: "full", title: "Full reset", expiresAt: early.addingTimeInterval(90_000))]
            state.providers = [first, second]
            state.usage = UsageSnapshot(fiveHour: nil, sevenDay: first.weekly, plan: "Ultra", fetchedAt: now)
            state.workSchedule = WorkSchedule(startHour: 9, endHour: 18, weekdays: Set(1...7))
            state.assessments = [
                .claude: BurnAssessment(evenPacePercent: 80, runsOutAt: nil, recentRate: 5, usualRate: 2, isBurningHot: true),
                .chatgpt: BurnAssessment(evenPacePercent: 35, runsOutAt: now.addingTimeInterval(9 * 3600),
                                         recentRate: 3, usualRate: 4, isBurningHot: false)
            ]
        case "freshWeek":
            let renewal = now.addingTimeInterval(7 * 86_400)
            var claude = ProviderUsage(provider: .claude, source: "Demo", plan: "Ultra",
                                      weekly: UsageWindow(utilization: 0, resetsAt: renewal), readAt: now)
            claude.freeResets = (1...3).map {
                FreeReset(id: "demo-fable-\($0)", title: "Fable reset", expiresAt: now.addingTimeInterval(88 * 86_400))
            }
            state.usage = UsageSnapshot(fiveHour: nil, sevenDay: claude.weekly,
                                       scopedWeekly: ScopedWeekly(modelName: "Fable", window: claude.weekly),
                                       plan: "Ultra", fetchedAt: now)
            state.providers = [claude, ProviderUsage(provider: .chatgpt, source: "Demo", plan: "Pro",
                                                   weekly: UsageWindow(utilization: 30, resetsAt: now.addingTimeInterval(6 * 86_400 + 5 * 3600)),
                                                   readAt: now)]
            state.assessments = [.claude: .unknown, .chatgpt: .unknown]
        case "overnightClose":
            let renewal = now.addingTimeInterval(10 * 3600)
            state.workSchedule = WorkSchedule(startHour: 9, endHour: 20, weekdays: Set(2...6))
            let claude = ProviderUsage(provider: .claude, source: "Demo", plan: "Ultra",
                                      weekly: UsageWindow(utilization: 94, resetsAt: renewal), readAt: now)
            var scoped = claude
            scoped.freeResets = (1...3).map {
                FreeReset(id: "demo-fable-\($0)", title: "Fable reset", expiresAt: now.addingTimeInterval(89 * 86_400))
            }
            state.providers = [scoped, chatgpt]
            state.usage = UsageSnapshot(fiveHour: nil, sevenDay: claude.weekly, plan: "Ultra", fetchedAt: now)
            state.assessments[.claude] = BurnAssessment(evenPacePercent: 98, runsOutAt: nil, recentRate: nil,
                                                      usualRate: nil, isBurningHot: false)
        case "workHours", "freeReset":
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)!
            let overnight = Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: tomorrow)!
            state.workSchedule = WorkSchedule(startHour: 8, endHour: 20, weekdays: Set(2...6))
            var claude = ProviderUsage(provider: .claude, source: "Demo", plan: "Ultra",
                                      weekly: UsageWindow(utilization: name == "freeReset" ? 93 : 81,
                                                          resetsAt: now.addingTimeInterval(4 * 86_400)), readAt: now)
            if name == "freeReset" {
                claude.freeResets = [FreeReset(id: "demo-expiring", title: "Weekly reset", expiresAt: overnight)]
            }
            state.providers = [claude,
                ProviderUsage(provider: .chatgpt, source: "Demo", plan: "Pro",
                              weekly: UsageWindow(utilization: 24, resetsAt: overnight), readAt: now)]
            state.usage = UsageSnapshot(fiveHour: nil, sevenDay: claude.weekly, plan: "Ultra", fetchedAt: now)
            state.assessments = Dictionary(uniqueKeysWithValues: state.providers.map {
                let base = BurnForecast.assess(usage: $0, samples: [], now: now)
                return ($0.provider, WorkingPace.assess(usage: $0, base: base, schedule: state.workSchedule,
                                                       now: now, calendar: .current))
            })
        case "block", "blocked", "pace":
            if name == "block" {
                for id in [ProviderID.claude, .chatgpt] {
                    var percent = 0.0
                    let reset = now.addingTimeInterval(86_400)
                    for step in 0...32 {
                        if step > 0, step.isMultiple(of: 4) {
                            percent += [1, 2, 3, 1, 4, 2, 6, 3][step / 4 - 1]
                        }
                        let at = now.addingTimeInterval(TimeInterval(step - 32) * 900)
                        state.sampleLog = state.sampleLog.appending(
                            UsageSample(at: at, percent: percent, resetsAt: reset), for: id, now: now)
                    }
                }
            }
            let blocked = name == "blocked"
            let noAlternative = name == "pace"
            let fast = now.addingTimeInterval(3 * 3600)
            let renewal = now.addingTimeInterval(54 * 3600)
            let claude = ProviderUsage(provider: .claude, source: "Demo", plan: "Ultra",
                weekly: UsageWindow(utilization: blocked ? 100 : 92, resetsAt: renewal), readAt: now)
            state.providers = [claude, ProviderUsage(provider: .chatgpt, source: "Demo", plan: "Pro",
                weekly: UsageWindow(utilization: blocked ? 15 : (noAlternative ? 68 : 30),
                                    resetsAt: now.addingTimeInterval(4 * 86_400)), readAt: now)]
            state.usage = UsageSnapshot(fiveHour: nil, sevenDay: claude.weekly, plan: "Ultra", fetchedAt: now)
            state.workSchedule = WorkSchedule(startHour: 9, endHour: 17, weekdays: Set(2...6))
            state.assessments = [
                .claude: BurnAssessment(evenPacePercent: 65, runsOutAt: nil, recentRate: 9, usualRate: 4, isBurningHot: !blocked),
                .chatgpt: BurnAssessment(evenPacePercent: 46, runsOutAt: noAlternative ? fast : nil,
                                         recentRate: 2, usualRate: 5, isBurningHot: false)
            ]
        case "switchWork":
            state.providers = [
                ProviderUsage(provider: .claude, source: "Demo", plan: "Ultra",
                              weekly: UsageWindow(utilization: 81, resetsAt: now.addingTimeInterval(18 * 3600)), readAt: now),
                ProviderUsage(provider: .chatgpt, source: "Demo", plan: "Pro",
                              weekly: UsageWindow(utilization: 24, resetsAt: now.addingTimeInterval(3600)), readAt: now),
            ]
            state.assessments = Dictionary(uniqueKeysWithValues: state.providers.map {
                ($0.provider, BurnForecast.assess(usage: $0, samples: [], now: now))
            })
        case "nothing":    // read everything, found nothing installed
            state.usage = nil
            state.providers = []
            state.assessments = [:]
            state.hasReadOnce = true
        case "none":       // first launch: nothing read yet
            state.usage = nil
            state.providers = []
            state.assessments = [:]
        case "expired":    // Claude Code's sign-in lapsed
            state.signInExpired = true
            if let i = state.providers.firstIndex(where: { $0.provider == .claude }) {
                state.providers[i].cannotRefresh = true   // as refreshBudgets does live
            }
        case "one":        // only Claude is readable
            state.providers = [claude]
        default: break
        }
        state.lastTick = now
        return state
    }
}
