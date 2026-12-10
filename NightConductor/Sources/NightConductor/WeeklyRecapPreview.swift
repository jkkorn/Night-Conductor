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
        let renderer = ImageRenderer(content: WeeklyRecapCard(recap: recap, isDemo: isDemo))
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
    static func preview(recap: WeeklyRecap, isDemo: Bool = false) -> Bool {
        guard let data = pngData(recap: recap, isDemo: isDemo), let image = NSImage(data: data) else { return false }
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
        let height = min(760, max(360, visible.height - 80))
        let width = min(440, max(300, visible.width - 60))
        let window: NSWindow
        if let existing = previewWindow {
            window = existing
        } else {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
            window.title = "My AI week"
            window.isReleasedWhenClosed = false
            window.contentMinSize = CGSize(width: 300, height: 360)
            previewWindow = window
        }
        window.contentView = NSHostingView(rootView: WeeklyRecapPreview(recap: recap, data: data, image: image))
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
        exportGeneration = UUID()
        let panel = activeSavePanel
        activeSavePanel = nil
        panel?.cancel(nil)
        previewWindow?.close()
        previewWindow?.contentView = nil
        previewWindow = nil
    }

    static func pendingWrite(_ data: Data) -> (URL) -> Bool? {
        let generation = exportGeneration
        return { url in
            guard generation == exportGeneration else { return nil }
            return (try? data.write(to: url, options: [.atomic])) != nil
        }
    }

    static func save(_ data: Data, date: Date, completion: @escaping (String) -> Void) {
        let panel = NSSavePanel()
        activeSavePanel?.cancel(nil)
        activeSavePanel = panel
        let write = pendingWrite(data)
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.title = "Save your AI week"
        panel.prompt = "Save image"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "NightConductor-my-ai-week-\(formatter.string(from: date)).png"
        let finished: (NSApplication.ModalResponse) -> Void = { result in
            if activeSavePanel === panel { activeSavePanel = nil }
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

private struct WeeklyRecapPreview: View {
    let recap: WeeklyRecap
    let data: Data
    let image: NSImage
    @State private var status: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Your Story").font(.headline)
                Spacer()
                Button("Done") { WeeklyRecapExporter.closePreview() }
                    .keyboardShortcut("w", modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Image(nsImage: image)
                        .resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(WeeklyRecapStoryCopy(recap: recap).accessibilitySummary)
                    Text("Story · 1080 × 1920")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(recap.coverageNote)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Only measured allowance changes and dates appear on the image. No prompts, account details, or token estimates.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button("Copy image", systemImage: "doc.on.doc") {
                        status = WeeklyRecapExporter.copy(image)
                            ? "Copied. Paste it wherever you want to share."
                            : "Couldn't copy the image. Try saving it instead."
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    Spacer(minLength: 8)
                    Button("Save image…", systemImage: "square.and.arrow.down") {
                        WeeklyRecapExporter.save(data, date: recap.currentPeriod.end) { status = $0 }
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
}
