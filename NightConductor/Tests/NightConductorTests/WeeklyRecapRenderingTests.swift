import AppKit
import XCTest
@testable import NightConductor

@MainActor
final class WeeklyRecapRenderingTests: XCTestCase {
    func testProfileArtworkWithAndWithoutObservationsFitsTheSameStoryMargins() throws {
        _ = NSApplication.shared
        for empty in [true, false] {
            let profile = WeeklyRecapDemo.profile(empty: empty)
            XCTAssertEqual(profile.isLearning, empty)
            let data = try XCTUnwrap(WeeklyRecapExporter.pngData(profile: profile, isDemo: true))
            let image = try XCTUnwrap(NSBitmapImageRep(data: data)?.cgImage)
            XCTAssertEqual(image.width, 1080)
            XCTAssertEqual(image.height, 1920)
            XCTAssertFalse(try hasBrightContentInOuterMargin(image))
        }
    }

    /// A fixed output size alone missed a real failure: an oversized
    /// decorative circle widened the layout and cropped both text edges.
    func testStoryRendersAtStorySizeWithoutCroppingIntoTheSafeMargin() throws {
        _ = NSApplication.shared
        for variant in ["comparison", "learning", "quiet", "empty"] {
            let data = try XCTUnwrap(WeeklyRecapExporter.pngData(recap: WeeklyRecapDemo.make(variant: variant), isDemo: true))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            let image = try XCTUnwrap(bitmap.cgImage)
            XCTAssertEqual(image.width, 1080, variant)
            XCTAssertEqual(image.height, 1920, variant)
            XCTAssertFalse(try hasBrightContentInOuterMargin(image), "\(variant) clips content into its outer margin")
        }
    }

    private func hasBrightContentInOuterMargin(_ image: CGImage) throws -> Bool {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                                                bitsPerComponent: 8, bytesPerRow: width * 4,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                                    | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let margin = 32
        for y in 0..<height {
            for x in 0..<width where x < margin || x >= width - margin || y < margin || y >= height - margin {
                let offset = (y * width + x) * 4
                if pixels[offset] > 96 || pixels[offset + 1] > 96 || pixels[offset + 2] > 96 { return true }
            }
        }
        return false
    }
}
