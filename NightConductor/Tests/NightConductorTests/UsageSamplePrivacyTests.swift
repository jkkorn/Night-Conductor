import Foundation
import XCTest
@testable import NightConductor

final class UsageSamplePrivacyTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func permissions(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testSaveCreatesOwnerOnlyFileAndPrivateNewDirectory() throws {
        let root = try temporaryDirectory()
        let file = root.appendingPathComponent("private/samples.json")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let log = UsageSampleLog().appending(UsageSample(at: now, percent: 25,
                                                        resetsAt: now.addingTimeInterval(3600)),
                                            for: .chatgpt, now: now)
        try log.save(to: file)
        XCTAssertEqual(try permissions(file), 0o600)
        XCTAssertEqual(try permissions(file.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(UsageSampleLog.load(from: file, now: now), log)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path),
                       ["samples.json"])
    }

    func testSaveReplacesPermissiveFileWithoutChangingExistingDirectoryPermissions() throws {
        let root = try temporaryDirectory()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        let file = root.appendingPathComponent("samples.json")
        try Data("old".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try UsageSampleLog().save(to: file)
        XCTAssertEqual(try permissions(file), 0o600)
        XCTAssertEqual(try permissions(root), 0o755)
    }

    func testSaveReplacesFinalSymlinkWithoutTouchingItsTarget() throws {
        let root = try temporaryDirectory()
        let target = root.appendingPathComponent("unrelated.txt")
        let file = root.appendingPathComponent("samples.json")
        let original = Data("unrelated private data".utf8)
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        try UsageSampleLog().save(to: file)
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertTrue(SafeFile.isRegularNonSymlink(file))
        XCTAssertEqual(try permissions(file), 0o600)
    }

    func testSaveRejectsSymlinkDirectoryAndCleansTemporaryFileOnFailure() throws {
        let root = try temporaryDirectory()
        let directory = root.appendingPathComponent("real")
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
        XCTAssertThrowsError(try UsageSampleLog().save(to: alias.appendingPathComponent("samples.json")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        let blocked = directory.appendingPathComponent("samples.json")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        XCTAssertThrowsError(try UsageSampleLog().save(to: blocked))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["samples.json"])
    }
}
