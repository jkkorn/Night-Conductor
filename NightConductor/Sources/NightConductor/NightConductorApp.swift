import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar-only app: no Dock icon, no app switcher entry.
        NSApp.setActivationPolicy(.accessory)
    }
}

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        #if DEBUG
        // Isolated UI QA: no AppState, account readers, defaults or real history.
        if args.contains("--preview-weekly-recap") {
            MainActor.assumeIsolated {
                let app = NSApplication.shared
                app.setActivationPolicy(.regular)
                app.finishLaunching()
                guard WeeklyRecapExporter.preview(recap: WeeklyRecapDemo.make(variant: "comparison"),
                                                  profile: WeeklyRecapDemo.profile(), showProfile: args.contains("--profile"), isDemo: true)
                else { exit(1) }
                app.run()
            }
            return
        }
        #endif
        if let flagIndex = args.firstIndex(of: "--render-weekly-recap"), args.count > flagIndex + 1 {
            let variant = args.firstIndex(of: "--state").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } ?? "comparison"
            MainActor.assumeIsolated {
                let app = NSApplication.shared
                app.setActivationPolicy(.accessory)
                app.finishLaunching()
                if variant == "profile" || variant == "profile-empty" {
                    guard let data = WeeklyRecapExporter.pngData(profile: WeeklyRecapDemo.profile(empty: variant == "profile-empty"), isDemo: true),
                          (try? data.write(to: URL(fileURLWithPath: args[flagIndex + 1]), options: .atomic)) != nil else { exit(1) }
                    return
                }
                let success = WeeklyRecapExporter.render(recap: WeeklyRecapDemo.make(variant: variant),
                                                        to: URL(fileURLWithPath: args[flagIndex + 1]), isDemo: true)
                if !success {
                    FileHandle.standardError.write(Data("Couldn't render weekly recap.\n".utf8))
                    exit(1)
                }
                print("Wrote \(args[flagIndex + 1])")
            }
            return
        }
        if let flagIndex = args.firstIndex(of: "--render-screenshot"), args.count > flagIndex + 1 {
            var stateName = "default"
            if let s = args.firstIndex(of: "--state"), args.count > s + 1 { stateName = args[s + 1] }
            var hour = 23.0
            if let h = args.firstIndex(of: "--hour"), args.count > h + 1 { hour = Double(args[h + 1]) ?? 23 }
            MainActor.assumeIsolated {
                Screenshotter.render(
                    to: args[flagIndex + 1],
                    showSettings: args.contains("--settings"),
                    state: stateName,
                    hour: hour,
                    light: args.contains("--light"),
                    look: args.firstIndex(of: "--look").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil }
                )
            }
            return
        }
        if let flagIndex = args.firstIndex(of: "--render-menubar"), args.count > flagIndex + 1 {
            MainActor.assumeIsolated { Screenshotter.renderMenuBar(to: args[flagIndex + 1]) }
            return
        }
        if let flagIndex = args.firstIndex(of: "--render-statcard"), args.count > flagIndex + 1 {
            // Demo numbers only, for docs: NightConductor --render-statcard out.png
            MainActor.assumeIsolated {
                NightSkyView.hourOverride = 23
                _ = StatCardExporter.render(providers: Screenshotter.demoProviders(),
                                            to: URL(fileURLWithPath: args[flagIndex + 1]))
            }
            return
        }
        if args.contains("--claude-page") {
            // Proof of the opt-in reader: prints only what it would keep.
            let defaults = UserDefaults.standard
            let previousArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            var arguments = previousArguments
            arguments[ClaudeUsagePage.enabledKey] = true
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            defer { defaults.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain) }
            guard let lines = ClaudeUsagePage.readLines() else {
                print("Not readable: needs Accessibility and the Claude app running"); return
            }
            print("kept \(lines.count) usage-shaped lines")
            if let page = ClaudeUsagePage.parse(lines, now: Date()) {
                for r in page.freeResets { print("  \(r.title), expires \(r.expiresAt.map { "\($0)" } ?? "?")") }
            } else {
                print("  not the Usage page (or it didn't add up)")
            }
            return
        }
        if args.contains("--usage") {
            // Local readers only (no network, no credentials): proof of what
            // the budgets section will show for ChatGPT and Grok.
            let now = Date()
            let log = UsageSampleLog.load()
            for reading in [CodexAccountReader.cachedRead() ?? CodexUsageReader.read(), GrokBotUsageReader.read()].compactMap({ $0 }) {
                let shown = reading.normalized(now: now)
                let a = BurnForecast.assess(usage: shown, samples: log.samples(for: shown.provider), now: now)
                print("\(shown.provider.displayName) [\(shown.source)\(shown.plan.map { ", \($0)" } ?? "")]: "
                      + "\(UsageWording.used(shown.weekly.utilization)) this week, resets \(shown.weekly.resetsAt.map { "\($0)" } ?? "n/a"), "
                      + "read \(reading.readAt), status: \(PaceStatus.of(shown, a).sentence(usage: shown, assessment: a))")
                for r in shown.freeResets {
                    print("  free reset \(r.title), expires \(r.expiresAt.map { "\($0)" } ?? "unknown")")
                }
                print("  plan: " + ResetPlanner.sentence(ResetPlanner.advice(for: shown, runsOutAt: a.runsOutAt, now: now),
                                                         provider: shown.provider, now: now, usage: shown))
            }
            print("Other AI tools without usage data: \(InstalledAITools.detectWithoutUsage())")
            return
        }
        NightConductorApp.main()
    }
}

struct NightConductorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(state)
        } label: {
            MenuBarLabel(state: state)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu bar item: a ring gauge that fills with your live Claude usage
/// (the weekly budget now that the 5-hour window is gone; the 5-hour one if a
/// plan still has it), so it reads as a consumption meter, not a weather glyph.
/// Falls back to the moon when usage display is turned off.
struct MenuBarLabel: View {
    @ObservedObject var state: AppState
    @AppStorage("menuBarUsage") private var menuBarUsage = true

    var body: some View {
        if menuBarUsage, let claude = state.providers.first(where: { $0.provider == .claude }) ?? state.providers.first {
            // Show Claude, unless another account needs attention right now:
            // the menu bar is what you see all day, so it must not hide a problem.
            // Uses the corrected readings (never a number from before a reset).
            let rows = state.providers.map { ($0, state.assessments[$0.provider] ?? .unknown) }
            let urgent = UsageSummary.mostUrgent(rows)
            let recommendation = state.workRecommendation
            let suggested = recommendation.flatMap { advice in state.providers.first { $0.provider == advice.provider } }
            let shown = suggested ?? urgent ?? claude
            let reading = MenuBarReading.of(shown, signInExpired: state.claudeReadingIsStale)
            let warning = PaceStatus.of(shown, state.assessments[shown.provider] ?? .unknown).warningTint != nil
            let help = recommendation.map { "\($0.headline). \($0.detail)" } ?? reading.help
            HStack(spacing: 4) {
                // The menu bar ignores frames, so the icon is resized as an image.
                if shown.provider != .claude, let icon = MenuBarRing.icon(shown.provider) {
                    Image(nsImage: icon)
                }
                // A menu bar label only draws images and text, so the ring is
                // drawn into an image (a SwiftUI shape here is silently dropped).
                Image(nsImage: MenuBarRing.image(percent: reading.percent, warning: warning, dimmed: reading.isDimmed))
                Text(reading.text)
                    .monospacedDigit()
            }
            .help(help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(help)
        } else {
            Image(systemName: "moon.stars.fill")
        }
    }
}

@MainActor
extension MenuBarRing {
    /// An account's app icon at menu bar size (16pt), or nil.
    static func icon(_ provider: ProviderID) -> NSImage? {
        guard let source = ProviderBrand.icon(provider), let copy = source.copy() as? NSImage else { return nil }
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

/// The menu bar ring as an image. Template (follows the menu bar's light or
/// dark look) unless it carries a warning, which is drawn in orange.
enum MenuBarRing {
    static func image(percent: Double?, warning: Bool, dimmed: Bool) -> NSImage {
        let size = NSSize(width: 14, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            let lineWidth: CGFloat = 2.2
            let inset = rect.insetBy(dx: lineWidth / 2 + 0.5, dy: lineWidth / 2 + 0.5)
            let alpha: CGFloat = dimmed ? 0.45 : 1
            let track = NSBezierPath(ovalIn: inset)
            track.lineWidth = lineWidth
            NSColor.black.withAlphaComponent(0.3 * alpha).setStroke()
            if percent == nil { track.setLineDash([2, 2], count: 2, phase: 0) }
            track.stroke()
            guard let percent, percent > 0 else { return true }
            let fraction = min(percent, 100) / 100
            let arc = NSBezierPath()
            let center = NSPoint(x: rect.midX, y: rect.midY)
            arc.appendArc(withCenter: center, radius: inset.width / 2,
                          startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
            arc.lineWidth = lineWidth
            arc.lineCapStyle = .round
            (warning ? NSColor.systemOrange : NSColor.black).withAlphaComponent(alpha).setStroke()
            arc.stroke()
            return true
        }
        image.isTemplate = !warning
        image.accessibilityDescription = percent.map { "\(Int($0.rounded()))% used" } ?? "No reading yet"
        return image
    }
}
