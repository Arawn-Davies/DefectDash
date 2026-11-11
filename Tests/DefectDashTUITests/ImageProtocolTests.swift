import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import DefectDashTUI

final class ImageProtocolTests: XCTestCase {
    func testDetection() {
        XCTAssertEqual(ImageProtocol.detect(environment: ["KITTY_WINDOW_ID": "1"]), .kitty)
        XCTAssertEqual(ImageProtocol.detect(environment: ["TERM": "xterm-kitty"]), .kitty)
        XCTAssertEqual(ImageProtocol.detect(environment: ["TERM_PROGRAM": "iTerm.app"]), .iterm2)
        XCTAssertEqual(ImageProtocol.detect(environment: ["LC_TERMINAL": "iTerm2", "TERM": "xterm-256color"]), .iterm2)
        XCTAssertEqual(ImageProtocol.detect(environment: ["TERM_PROGRAM": "Apple_Terminal"]), .none)
        XCTAssertEqual(ImageProtocol.detect(environment: [:]), .none)
        XCTAssertEqual(ImageProtocol.detect(environment: ["KITTY_WINDOW_ID": "1", "DEFECTDASH_IMAGES": "none"]), .none)
        XCTAssertEqual(ImageProtocol.detect(environment: ["DEFECTDASH_IMAGES": "iterm2"]), .iterm2)
        XCTAssertEqual(ImageProtocol.detect(environment: ["TERM_PROGRAM": "iTerm.app", "DEFECTDASH_IMAGES": "kitty"]), .kitty)
    }

    func testFitKeepsAspectAndNeverUpscales() {
        let area = CellRect(x: 3, y: 2, width: 60, height: 20)
        // 1200x600 px in 10x20 cells = 120x30 cells; limited by width → 60x15.
        XCTAssertEqual(ImageProtocol.fit(imageWidth: 1200, imageHeight: 600, area: area, cellWidth: 10, cellHeight: 20),
                       CellRect(x: 3, y: 2, width: 60, height: 15))
        // Tall: 400x2000 px = 40x100 cells; limited by height → 8x20.
        XCTAssertEqual(ImageProtocol.fit(imageWidth: 400, imageHeight: 2000, area: area, cellWidth: 10, cellHeight: 20),
                       CellRect(x: 3, y: 2, width: 8, height: 20))
        // Small image: 100x40 px = 10x2 cells; not upscaled.
        XCTAssertEqual(ImageProtocol.fit(imageWidth: 100, imageHeight: 40, area: area, cellWidth: 10, cellHeight: 20),
                       CellRect(x: 3, y: 2, width: 10, height: 2))
        // Unknown cell size falls back to 1:2.
        XCTAssertEqual(ImageProtocol.fit(imageWidth: 1200, imageHeight: 600, area: area, cellWidth: 0, cellHeight: 0),
                       CellRect(x: 3, y: 2, width: 60, height: 15))
        XCTAssertEqual(ImageProtocol.fit(imageWidth: 0, imageHeight: 0, area: area, cellWidth: 10, cellHeight: 20).width, 0)
    }

    func testKittyTransmitChunksAndPlaces() {
        let png = Data(repeating: 0xAB, count: 5000)   // base64 → 6668 chars → two chunks
        let image = LoadedImage(png: png, width: 10, height: 10)
        let out = ImageProtocol.kitty.show(image: image, in: CellRect(x: 4, y: 6, width: 30, height: 10), kittyID: 7, transmit: true)
        let chunks = out.components(separatedBy: "\u{1B}_G").dropFirst()
        XCTAssertEqual(chunks.count, 3, "two transmit chunks and one placement")
        XCTAssertTrue(chunks[chunks.startIndex].hasPrefix("a=t,f=100,t=d,i=7,q=2,m=1;"), String(chunks[chunks.startIndex].prefix(40)))
        XCTAssertTrue(chunks[chunks.startIndex + 1].hasPrefix("m=0;"))
        let payload = chunks[chunks.startIndex].dropFirst("a=t,f=100,t=d,i=7,q=2,m=1;".count).components(separatedBy: "\u{1B}\\")[0]
        XCTAssertEqual(payload.count, ImageProtocol.kittyChunk)
        let placement = chunks[chunks.startIndex + 2]
        XCTAssertTrue(out.contains("\u{1B}[7;5H"), "cursor moved to row 7, col 5 before placing")
        XCTAssertTrue(placement.hasPrefix("a=p,i=7,c=30,r=10,C=1,q=2\u{1B}\\"), placement)
        // Later frames only place.
        let again = ImageProtocol.kitty.show(image: image, in: CellRect(x: 4, y: 6, width: 30, height: 10), kittyID: 7, transmit: false)
        XCTAssertFalse(again.contains("a=t,"))
        XCTAssertTrue(again.contains("a=p,i=7,"))
        XCTAssertEqual(ImageProtocol.kitty.clear(), "\u{1B}_Ga=d,d=a,q=2\u{1B}\\")
        XCTAssertEqual(ImageProtocol.kitty.clear(freeData: true), "\u{1B}_Ga=d,d=A,q=2\u{1B}\\")
    }

    func testITerm2InlineSequence() {
        let png = Data([1, 2, 3])
        let out = ImageProtocol.iterm2.show(image: LoadedImage(png: png, width: 1, height: 1),
                                            in: CellRect(x: 0, y: 2, width: 12, height: 4), kittyID: 1, transmit: true)
        XCTAssertEqual(out, "\u{1B}[3;1H\u{1B}]1337;File=inline=1;width=12;height=4;preserveAspectRatio=1;size=3:AQID\u{07}")
        XCTAssertEqual(ImageProtocol.iterm2.clear(), "")
        XCTAssertEqual(ImageProtocol.none.show(image: LoadedImage(png: png, width: 1, height: 1),
                                               in: CellRect(x: 0, y: 0, width: 1, height: 1), kittyID: 1, transmit: true), "")
    }
}

final class ImageTranscoderTests: XCTestCase {
    /// A solid JPEG of the given size, made with ImageIO so the test needs no fixture file.
    func jpeg(width: Int, height: Int) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    func testJPEGBecomesPNGAtNativeSize() throws {
        let loaded = try ImageTranscoder.png(from: try jpeg(width: 40, height: 20))
        XCTAssertEqual(loaded.width, 40)
        XCTAssertEqual(loaded.height, 20)
        XCTAssertEqual(Array(loaded.png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "PNG signature")
    }

    func testLargeImageIsBoundedByMaxSide() throws {
        let loaded = try ImageTranscoder.png(from: try jpeg(width: 800, height: 200), maxSide: 400)
        XCTAssertEqual(loaded.width, 400)
        XCTAssertEqual(loaded.height, 100)
    }

    func testNonImageThrows() {
        XCTAssertThrowsError(try ImageTranscoder.png(from: Data("not an image".utf8))) { error in
            XCTAssertEqual(error as? ImageTranscoder.Failure, .notAnImage)
        }
    }
}
