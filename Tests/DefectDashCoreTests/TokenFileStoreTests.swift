import Foundation
import XCTest
@testable import DefectDashCore

final class TokenFileStoreTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "defectdash-token-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func permissions(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    func testRoundTripCreatesPrivateDirectoryAndFile() throws {
        let store = TokenFileStore(url: dir.appending(path: "nested/asana-pat"))
        XCTAssertNil(try store.load())
        try store.save("  tok-123\n")
        XCTAssertEqual(try store.load(), "tok-123")
        XCTAssertEqual(try permissions(store.url), 0o600)
        XCTAssertEqual(try permissions(store.url.deletingLastPathComponent()), 0o700)
    }

    func testOverwriteReplacesAndLeavesNoTempFile() throws {
        let store = TokenFileStore(url: dir.appending(path: "asana-pat"))
        try store.save("first")
        try store.save("second")
        XCTAssertEqual(try store.load(), "second")
        let listing = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(listing, ["asana-pat"])
        XCTAssertEqual(try permissions(store.url), 0o600)
    }

    func testBlankFileLoadsNilAndDeleteIsIdempotent() throws {
        let store = TokenFileStore(url: dir.appending(path: "asana-pat"))
        try store.save("   \n")
        XCTAssertNil(try store.load())
        try store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        try store.delete()
    }

    func testDefaultLocationIsUnderApplicationSupport() {
        let path = TokenFileStore.defaultURL.path
        XCTAssertTrue(path.hasSuffix("/Library/Application Support/\(Settings.bundleIdentifier)/asana-pat"), path)
    }
}
