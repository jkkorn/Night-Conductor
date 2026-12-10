import AppKit
import SwiftUI

/// A shareable "My AI week" card: each subscription's share of its weekly
/// allowance, on the night sky. Rendered to an image the user can post.
/// Only numbers and plan names: no session titles, nothing from prompts.
struct StatCard: View {
    let providers: [ProviderUsage]
    var asOf: Date = Date()

    /// Readings we actually have. A window that reset since its last reading
    /// is unknown, so it's left off rather than shown as 0%.
    private var shown: [ProviderUsage] { Self.currentReadings(providers, now: asOf) }

    static func currentReadings(_ providers: [ProviderUsage], now: Date) -> [ProviderUsage] {
        providers.map { $0.normalized(now: now) }
            .filter { !$0.isResetSinceReading && !$0.isOld(now: now) }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            NightSkyView(animated: false)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "moon.stars.fill").foregroundStyle(.white)
                    Text("Night Conductor").font(.system(.headline, design: .serif))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(asOf.formatted(.dateTime.month(.abbreviated).day()))
                        .font(.callout).foregroundStyle(.white.opacity(0.6))
                }
                Text("My AI week")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.top, 14).padding(.bottom, 16)
                if shown.isEmpty {
                    Text("No current usage readings").font(.title3).foregroundStyle(.white.opacity(0.8))
                } else {
                    VStack(spacing: 16) {
                        ForEach(shown) { StatCardRow(usage: $0) }
                    }
                }
                Spacer(minLength: 12)
                Text("github.com/jkkorn/Night-Conductor")
                    .font(.callout).foregroundStyle(.white.opacity(0.5))
            }
            .padding(28)
        }
        .frame(width: 640, height: 360)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .environment(\.colorScheme, .dark)
        .environment(\.isStillRender, true)   // bars at their value, no entrance
    }
}

@MainActor
enum ShareProviderIcon {
    /// The app icon drawn into a plain bitmap first. Handing ImageRenderer the
    /// system's layered icon washes out the entire card.
    static func flatIcon(_ provider: ProviderID, points: CGFloat) -> CGImage? {
        guard let icon = ProviderBrand.icon(provider) else { return nil }
        let pixels = Int(points * 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

}

private struct StatCardRow: View {
    let usage: ProviderUsage

    var body: some View {
        HStack(spacing: 14) {
            if let icon = ShareProviderIcon.flatIcon(usage.provider, points: 30) {
                Image(decorative: icon, scale: 2).resizable().frame(width: 30, height: 30)
            } else {
                ProviderIcon(provider: usage.provider, size: 30)
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(usage.provider.displayName).font(.title3).bold().foregroundStyle(.white)
                    if let plan = usage.plan, plan != "Grok Bot Plan" {
                        Text(plan).font(.callout).foregroundStyle(.white.opacity(0.6))
                    }
                    Spacer()
                    Text("\(SafeNumber.int(usage.weekly.utilization))% used")
                        .font(.system(.title2, design: .rounded)).bold().monospacedDigit()
                        .foregroundStyle(.white)
                }
                StatCardBar(value: usage.weekly.utilization, tint: ProviderBrand.accent(usage.provider))
            }
        }
    }
}

/// A flat bar for the still image. (GlowBar's blur shadow washes out the
/// whole picture when ImageRenderer flattens it.)
private struct StatCardBar: View {
    let value: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.8), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(7, geo.size.width * min(max(value, 0), 100) / 100))
            }
        }
        .frame(height: 7)
    }
}

@MainActor
enum StatCardExporter {
    @discardableResult
    static func render(providers: [ProviderUsage], asOf: Date = Date(), to url: URL) -> Bool {
        let renderer = ImageRenderer(content: StatCard(providers: providers, asOf: asOf))
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { return false }
        // Atomic: written beside the target, then renamed over it, so a
        // symlink planted at the destination is replaced, never followed.
        return (try? png.write(to: url, options: [.atomic])) != nil
    }

    /// Render this week's real usage, copy the image to the clipboard, and
    /// open it in Preview (to save or share). Written to the app's own
    /// temporary folder: writing to Downloads needs a macOS permission a
    /// menu bar app can't reliably ask for, which made this silently fail.
    /// Returns what happened, for the button to say.
    @discardableResult
    static func share(providers: [ProviderUsage], now: Date = Date()) -> String {
        guard !StatCard.currentReadings(providers, now: now).isEmpty else {
            return "Nothing current to share. Refresh a usage reading first."
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NightConductor", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let url = uniqueDestination(in: folder, now: now),
              render(providers: providers, asOf: now, to: url),
              let image = NSImage(contentsOf: url)
        else { return "Couldn't make the image. Try again in a moment." }
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.writeObjects([image])
        let opened = NSWorkspace.shared.open(url)
        switch (copied, opened) {
        case (true, true): return "Copied to your clipboard and opened in your image viewer."
        case (true, false): return "Copied to your clipboard. Paste it into an image editor to save."
        case (false, true): return "Opened in your image viewer. The clipboard couldn't be updated."
        case (false, false): return "Image created, but couldn't open or copy it. Try again."
        }
    }

    /// A timestamped name nothing occupies yet, not even a dangling symlink
    /// (`attributesOfItem` looks at the link itself, not where it points).
    static func uniqueDestination(in folder: URL, now: Date,
                                  fileManager: FileManager = .default) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stem = "NightConductor-my-ai-week-\(formatter.string(from: now))"
        for attempt in 0..<100 {
            let name = attempt == 0 ? "\(stem).png" : "\(stem)-\(attempt + 1).png"
            let url = folder.appendingPathComponent(name)
            if (try? fileManager.attributesOfItem(atPath: url.path)) == nil { return url }
        }
        return nil
    }
}
