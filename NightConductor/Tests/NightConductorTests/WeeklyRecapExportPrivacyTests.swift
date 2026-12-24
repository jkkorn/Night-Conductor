import Foundation
import XCTest
@testable import NightConductor

final class WeeklyRecapExportPrivacyTests: XCTestCase {
    @MainActor
    func testReplacingAStoryRejectsThePreviousSave() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let obsolete = WeeklyRecapExporter.pendingWrite(Data("weekly".utf8))
        WeeklyRecapExporter.invalidatePendingSave()
        let profile = Data("profile".utf8)
        XCTAssertEqual(WeeklyRecapExporter.pendingWrite(profile)(url), true)
        XCTAssertNil(obsolete(url))
        XCTAssertEqual(try Data(contentsOf: url), profile)
    }

    @MainActor
    func testForgettingPreviewInvalidatesPendingSaveWithoutDeletingEarlierExport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let saved = directory.appendingPathComponent("chosen.png")
        let pending = directory.appendingPathComponent("pending.png")
        let data = Data("synthetic recap".utf8)
        let write = WeeklyRecapExporter.pendingWrite(data)
        XCTAssertEqual(write(saved), true)

        WeeklyRecapExporter.discardPreview()

        XCTAssertNil(write(pending), "A forgotten preview must not write after a delayed dialog response")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
        XCTAssertEqual(try Data(contentsOf: saved), data, "Previously chosen exports belong to the user")
        XCTAssertEqual(WeeklyRecapExporter.pendingWrite(data)(pending), true,
                       "A newly requested export still works after clearing history")
    }
}
