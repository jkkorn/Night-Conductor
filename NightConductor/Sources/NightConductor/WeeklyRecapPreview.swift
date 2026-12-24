import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Preview is a separate resizable window, so a tall Story never stretches
/// the menu-bar popover. Nothing is copied or written until a user chooses it.
@MainActor
enum WeeklyRecapExporter {
    private static var previewWindow: NSWindow?
    private static var activeSavePanel: NSSavePanel?
    private static var exportGeneration = UUID()

    static func pngData(recap: WeeklyRecap, isDemo: Bool = false) -> Data? {
        png(for: WeeklyRecapCard(recap: recap, isDemo: isDemo))
    }

    static func pngData(profile: BuilderProfile, isDemo: Bool = false) -> Data? {
        png(for: BuilderProfileCard(profile: profile, isDemo: isDemo))
    }

    private static func png(for content: some View) -> Data? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.isOpaque = true
        guard let image = renderer.cgImage else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        return bitmap.representation(using: .png, properties: [:])
    }

    @discardableResult
    static func render(recap: WeeklyRecap, to url: URL, isDemo: Bool = false) -> Bool {
        guard let data = pngData(recap: recap, isDemo: isDemo) else { return false }
        return (try? data.write(to: url, options: [.atomic])) != nil
    }

    @discardableResult
    static func preview(log: UsageSampleLog, showProfile: Bool = false) -> Bool {
        let now = Date()
        return preview(recap: .make(log: log, now: now), profile: .make(log: log, now: now), showProfile: showProfile)
    }

    @discardableResult
    static func preview(recap: WeeklyRecap, profile: BuilderProfile, showProfile: Bool = false,
                        isDemo: Bool = false) -> Bool {
        guard let story = Story(data: pngData(recap: recap, isDemo: isDemo)),
              let portrait = Story(data: pngData(profile: profile, isDemo: isDemo)) else { return false }
        invalidatePendingSave()
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
        let height = min(760, max(360, visible.height - 80))
        let width = min(748, max(300, visible.width - 60))
        let window: NSWindow
        if let existing = previewWindow {
            window = existing
        } else {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
            window.title = "Night Conductor"
            window.isReleasedWhenClosed = false
            window.contentMinSize = CGSize(width: 300, height: 360)
            previewWindow = window
        }
        let preview = WeeklyRecapPreview(recap: recap, profile: profile, week: story, portrait: portrait,
                                         showProfile: showProfile)
        window.contentView = NSHostingView(rootView: preview)
        window.setContentSize(CGSize(width: width, height: height))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    static func copy(_ image: NSImage) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([image])
    }

    static func closePreview() {
        discardPreview()
    }

    /// Forget derived images too; a previously opened save sheet cannot revive them.
    static func discardPreview() {
        invalidatePendingSave()
        previewWindow?.close()
        previewWindow?.contentView = nil
        previewWindow = nil
    }

    static func invalidatePendingSave() {
        exportGeneration = UUID()
        let panel = activeSavePanel
        activeSavePanel = nil
        panel?.cancel(nil)
    }

    static func pendingWrite(_ data: Data) -> (URL) -> Bool? {
        let generation = exportGeneration
        return { url in
            guard generation == exportGeneration else { return nil }
            return (try? data.write(to: url, options: [.atomic])) != nil
        }
    }

    static func save(_ data: Data, date: Date, profile: Bool = false, completion: @escaping (String) -> Void) {
        let panel = NSSavePanel()
        invalidatePendingSave()
        activeSavePanel = panel
        let write = pendingWrite(data)
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.title = profile ? "Save builder profile" : "Save your AI week"
        panel.prompt = "Save image"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let name = profile ? "builder-profile" : "my-ai-week"
        panel.nameFieldStringValue = "NightConductor-\(name)-\(formatter.string(from: date)).png"
        let finished: (NSApplication.ModalResponse) -> Void = { result in
            guard activeSavePanel === panel else { return }
            activeSavePanel = nil
            guard result == .OK, let url = panel.url else { return }
            guard let saved = write(url) else { return }
            if saved {
                completion("Saved your Story image.")
            } else {
                completion("Couldn't save the image. Choose another folder and try again.")
            }
        }
        if let window = previewWindow, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: finished)
        } else {
            panel.begin(completionHandler: finished)
        }
    }
}

private struct Story {
    let data: Data
    let image: NSImage

    init?(data: Data?) {
        guard let data, let image = NSImage(data: data) else { return nil }
        self.data = data
        self.image = image
    }
}

private struct WeeklyRecapPreview: View {
    let recap: WeeklyRecap
    let profile: BuilderProfile
    let week: Story
    let portrait: Story
    @State var showProfile: Bool
    private var selected: Story { showProfile ? portrait : week }
    @State private var status: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Story", selection: $showProfile) {
                    Text("Builder profile").tag(true)
                    Text("My AI week").tag(false)
                }
                .labelsHidden().pickerStyle(.segmented)
                .onChange(of: showProfile) { _, _ in status = nil }
                Spacer()
                Button("Done") { WeeklyRecapExporter.closePreview() }
                    .keyboardShortcut("w", modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            GeometryReader { bounds in
                if bounds.size.width >= 620 {
                    HStack(spacing: 0) {
                        artwork
                            .frame(width: min(bounds.size.width * 0.53, bounds.size.height * 9 / 16))
                            .padding(16)
                        Divider()
                        ScrollView { notes.padding(20) }
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            artwork
                            notes
                        }
                        .padding(16)
                    }
                }
            }
            .id(showProfile)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button("Copy image", systemImage: "doc.on.doc") {
                        status = WeeklyRecapExporter.copy(selected.image)
                            ? "Copied. Paste it wherever you want to share."
                            : "Couldn't copy the image. Try saving it instead."
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    Spacer(minLength: 8)
                    Button("Save image…", systemImage: "square.and.arrow.down") {
                        let date = showProfile ? (profile.dates.last ?? recap.currentPeriod.end) : recap.currentPeriod.end
                        WeeklyRecapExporter.save(selected.data, date: date, profile: showProfile) { status = $0 }
                    }
                    .keyboardShortcut("s", modifiers: .command)
                }
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .padding(16)
        }
    }

    private var artwork: some View {
        Image(nsImage: selected.image)
            .resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityLabel(showProfile ? profile.accessibilitySummary : WeeklyRecapStoryCopy(recap: recap).accessibilitySummary)
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showProfile {
                Label("For you only", systemImage: "lock.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text("When a tool hits its limit")
                    .font(.title2.weight(.semibold))
                Text(profile.insight).lineSpacing(2)
                if !profile.isLearning && profile.activeDays > 0 {
                    Divider()
                    Text("Biggest day per account").font(.headline)
                    ForEach(profile.tracks) { row in
                        if let peak = row.peak {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(row.id.displayName).fontWeight(.medium)
                                    Spacer()
                                    Text("+\(WeeklyRecap.points(peak.points)) points").monospacedDigit()
                                }
                                let day = profile.dates[peak.index].formatted(.dateTime.month(.abbreviated).day())
                                Text("Peak \(day) · \(row.limitDays) \(row.limitDays == 1 ? "day" : "days") at 100%")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("One point is 1% of that account’s allowance. A refill can take a day above 100 points.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                DisclosureGroup("How it’s measured") {
                    Text("Each bar counts days with an increase recorded in that local hour. Gaps over 30 minutes are excluded from the bars and gaps over two hours from daily totals. A limit counts only when a meter rises to 100%. Activity on another account may be unrelated.")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
                Divider()
                Text("What you share").font(.headline)
                Text("Only the image is exported. It includes tool names, dates and activity patterns. Your limit history and biggest days stay here.")
            } else {
                Text("My AI week").font(.title2.weight(.semibold))
                Text(recap.coverageNote).lineSpacing(2)
                Divider()
                Text("What you share").font(.headline)
                Text("Only measured allowance changes, tool names and dates appear on the image. No prompts, account details or token estimates.")
            }
            Text("Story · 1080 × 1920").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
