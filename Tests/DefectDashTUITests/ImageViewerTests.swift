import Foundation
import XCTest
import DefectDashCore
@testable import DefectDashTUI

final class ImageViewerTests: XCTestCase {
    static let shot = AsanaAttachment(gid: "a1", name: "screen.png", downloadUrl: "https://assets.test/a1", viewUrl: nil,
                                      resourceSubtype: "asana", size: 2048)
    static let shot2 = AsanaAttachment(gid: "a2", name: "second.jpeg", downloadUrl: "https://assets.test/a2", viewUrl: nil,
                                       resourceSubtype: "asana", size: 4096)
    static let csv = AsanaAttachment(gid: "a3", name: "data.csv", downloadUrl: "https://assets.test/a3", viewUrl: nil,
                                     resourceSubtype: "asana", size: 10)
    static let image = LoadedImage(png: Data([0x89, 0x50]), width: 800, height: 600)

    func makeState() -> UIState {
        var s = UIState()
        s.items = Fixtures.items()
        return s
    }

    func testOpeningFetchesAttachmentsThenImage() {
        var s = makeState()
        XCTAssertEqual(s.apply(.char("i")), .loadAttachments(gid: "g1", sourceGid: nil))
        XCTAssertEqual(s.viewer?.gid, "g1")
        XCTAssertEqual(s.viewer?.status, "Loading attachments…")

        XCTAssertEqual(s.applyAttachments(gid: "g1", result: .success([Self.csv, Self.shot, Self.shot2])), .loadImage(Self.shot))
        XCTAssertEqual(s.viewerAttachments?.map(\.gid), ["a1", "a2"], "non-images are skipped")
        XCTAssertEqual(s.viewer?.status, "Loading screen.png…")

        s.applyImage(attachmentGid: "a1", result: .success(Self.image))
        XCTAssertNil(s.viewer?.status)
        XCTAssertEqual(s.viewerImage, Self.image)
    }

    func testOpeningAsksForTheSourceReportToo() {
        var s = UIState()
        let ctx = RankingContext(myGid: "100", matchSystems: [], now: Fixtures.T)
        s.items = Ranking.rank(defects: [Fixtures.defect(7, sourceGid: "src7")], worktrees: [], context: ctx)
        XCTAssertEqual(s.apply(.char("i")), .loadAttachments(gid: "g7", sourceGid: "src7"))
        // Only downloadable images are viewable; an external pointer is listed but skipped.
        let external = AsanaAttachment(gid: "x", name: "pointer.png", downloadUrl: nil, viewUrl: "https://app.asana.test/x",
                                       resourceSubtype: "external", size: nil)
        XCTAssertEqual(s.applyAttachments(gid: "g7", result: .success([external, Self.shot])), .loadImage(Self.shot))
        XCTAssertEqual(s.viewerAttachments?.map(\.gid), ["a1"])
        XCTAssertEqual(s.attachments["g7"]?.count, 2)
    }

    func testCyclingWrapsAndReusesDecodedImages() {
        var s = makeState()
        _ = s.apply(.char("i"))
        _ = s.applyAttachments(gid: "g1", result: .success([Self.shot, Self.shot2]))
        s.applyImage(attachmentGid: "a1", result: .success(Self.image))
        XCTAssertEqual(s.apply(.char("n")), .loadImage(Self.shot2))
        XCTAssertEqual(s.viewer?.index, 1)
        s.applyImage(attachmentGid: "a2", result: .success(Self.image))
        XCTAssertEqual(s.apply(.char("i")), .none, "wrapped back to the first image, already decoded")
        XCTAssertEqual(s.viewer?.index, 0)
        XCTAssertEqual(s.apply(.char("p")), .none)
        XCTAssertEqual(s.viewer?.index, 1)
    }

    func testNoImagesShowsMessageInsteadOfFetching() {
        var s = makeState()
        _ = s.apply(.char("i"))
        XCTAssertEqual(s.applyAttachments(gid: "g1", result: .success([Self.csv])), .none)
        XCTAssertEqual(s.viewer?.status, "No downloadable image attachments (1 other file).")
        XCTAssertEqual(s.apply(.char("n")), .none)

        var empty = makeState()
        _ = empty.apply(.char("i"))
        _ = empty.applyAttachments(gid: "g1", result: .success([]))
        XCTAssertEqual(empty.viewer?.status, "No attachments on this defect.")
    }

    func testErrorsLandInStatus() {
        var s = makeState()
        _ = s.apply(.char("i"))
        _ = s.applyAttachments(gid: "g1", result: .failure(AsanaError.http(403, "forbidden")))
        XCTAssertEqual(s.viewer?.status, "Attachments: HTTP 403 forbidden")
        _ = s.applyAttachments(gid: "g1", result: .success([Self.shot]))
        s.applyImage(attachmentGid: "a1", result: .failure(ImageTranscoder.Failure.notAnImage))
        XCTAssertEqual(s.viewer?.status, "Image: not an image this machine can decode")
    }

    func testCloseKeysAndMovementCloseTheViewer() {
        var s = makeState()
        _ = s.apply(.char("i"))
        XCTAssertEqual(s.apply(.char("q")), .none, "q closes the viewer rather than quitting")
        XCTAssertNil(s.viewer)
        XCTAssertEqual(s.apply(.char("q")), .quit)

        _ = s.apply(.char("i"))
        XCTAssertEqual(s.apply(.escape), .none)
        XCTAssertNil(s.viewer)

        _ = s.apply(.char("i"))
        XCTAssertEqual(s.apply(.char("j")), .none)
        XCTAssertNil(s.viewer, "moving the selection closes it")
        XCTAssertEqual(s.selectedItem?.defect.bugNumber, 2)

        _ = s.apply(.char("i"))
        XCTAssertEqual(s.apply(.char("O")), .openImage)
        XCTAssertEqual(s.apply(.ctrlC), .quit)
    }

    func testSecondOpenUsesCachedAttachments() {
        var s = makeState()
        _ = s.apply(.char("i"))
        _ = s.applyAttachments(gid: "g1", result: .success([Self.shot]))
        s.applyImage(attachmentGid: "a1", result: .success(Self.image))
        _ = s.apply(.escape)
        XCTAssertEqual(s.apply(.char("i")), .none, "nothing to fetch the second time")
        XCTAssertEqual(s.viewerImage, Self.image)
        XCTAssertEqual(s.apply(.char("r")), .loadAttachments(gid: "g1", sourceGid: nil), "r re-fetches the list")
    }

    func testRefreshKeepsAttachmentsAndImages() {
        var s = makeState()
        _ = s.apply(.char("i"))
        _ = s.applyAttachments(gid: "g1", result: .success([Self.shot]))
        s.applyImage(attachmentGid: "a1", result: .success(Self.image))
        s.applyRefresh(RefreshResult(items: Fixtures.items(), otherWorktrees: [], me: AsanaUserRef(gid: "100", name: "Dev One"), timings: []))
        XCTAssertEqual(s.attachments["g1"]?.count, 1)
        XCTAssertEqual(s.images["a1"], Self.image)
    }

    // MARK: Rendering

    func testImageAreaOnlyWhenAnImageIsLoaded() {
        var s = makeState()
        XCTAssertNil(Render.imageArea(state: s, cols: 120, rows: 30))
        _ = s.apply(.char("i"))
        XCTAssertNil(Render.imageArea(state: s, cols: 120, rows: 30), "still loading")
        _ = s.applyAttachments(gid: "g1", result: .success([Self.shot]))
        s.applyImage(attachmentGid: "a1", result: .success(Self.image))
        let layout = Render.layout(state: s, cols: 120, rows: 30)!
        let detail = layout.detail!
        XCTAssertEqual(Render.imageArea(state: s, cols: 120, rows: 30),
                       CellRect(x: detail.x + 1, y: detail.y + Render.viewerHeaderRows, width: detail.width - 2,
                                height: detail.height - Render.viewerHeaderRows))
        s.zoom = true
        s.focus = .list
        XCTAssertNil(Render.imageArea(state: s, cols: 120, rows: 30), "detail pane hidden by zoom")
        s.focus = .detail
        XCTAssertEqual(Render.imageArea(state: s, cols: 120, rows: 30)?.width, 118)
        XCTAssertNil(Render.imageArea(state: s, cols: 50, rows: 10), "too small")
    }

    func testViewerFrameShowsHeaderAndFallback() {
        var s = makeState()
        s.imageProtocol = .none
        _ = s.apply(.char("i"))
        _ = s.applyAttachments(gid: "g1", result: .success([Self.shot, Self.shot2]))
        s.applyImage(attachmentGid: "a1", result: .success(Self.image))
        let screen = Render.frame(state: s, cols: 120, rows: 30, now: Fixtures.T)
        let text = (0..<30).map(screen.line).joined(separator: "\n")
        XCTAssertTrue(text.contains("1/2  screen.png  800×600  2 KB"), text)
        XCTAssertTrue(text.contains("no inline image support"), text)
        XCTAssertFalse(text.contains("Expected result"), "detail text replaced by the viewer")

        s.imageProtocol = .kitty
        let kitty = (0..<30).map(Render.frame(state: s, cols: 120, rows: 30, now: Fixtures.T).line).joined(separator: "\n")
        XCTAssertFalse(kitty.contains("no inline image support"))
    }

    func testDetailListsAttachmentsOnceFetched() {
        let item = Fixtures.items().first!
        let without = DetailText.lines(for: item, width: 80).map(\.text)
        XCTAssertFalse(without.contains { $0.hasPrefix("Attachments") })
        let with = DetailText.lines(for: item, attachments: [Self.shot, Self.csv], width: 80).map(\.text)
        XCTAssertTrue(with.contains("Attachments (2)"), with.joined(separator: "\n"))
        XCTAssertTrue(with.contains("  screen.png · 2 KB · image · i to view"), with.joined(separator: "\n"))
        XCTAssertTrue(with.contains("  data.csv · 10 B"), with.joined(separator: "\n"))
    }
}
