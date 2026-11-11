import Foundation

/// A decoded, bounded image ready for a terminal: always PNG, longer side at most `ImageTranscoder.maxSide`.
struct LoadedImage: Equatable, Sendable {
    let png: Data
    let width: Int
    let height: Int
}

/// A rectangle of terminal cells.
struct CellRect: Equatable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}

/// Which inline-image escape sequences the terminal understands. The terminal decodes and composites;
/// the TUI only ships bytes, so there is no GPU work in this process and SSH is fine.
enum ImageProtocol: Equatable, Sendable {
    case kitty
    case iterm2
    case none

    static let overrideKey = "DEFECTDASH_IMAGES"

    static func detect(environment env: [String: String] = ProcessInfo.processInfo.environment) -> ImageProtocol {
        switch env[overrideKey]?.lowercased() {
        case "kitty": return .kitty
        case "iterm2", "iterm": return .iterm2
        case "none", "off", "0": return .none
        default: break
        }
        if env["KITTY_WINDOW_ID"] != nil || env["KITTY_PID"] != nil { return .kitty }
        if env["TERM"]?.lowercased().contains("kitty") == true { return .kitty }
        if env["TERM_PROGRAM"] == "iTerm.app" || env["LC_TERMINAL"] == "iTerm2" { return .iterm2 }
        return .none
    }

    var name: String {
        switch self {
        case .kitty: "kitty graphics"
        case .iterm2: "iTerm2 inline images"
        case .none: "none"
        }
    }

    // MARK: Fitting

    /// The largest box inside `area` (in cells) that keeps the image's aspect, given the cell size in pixels.
    /// Never upscales past the image's native size. Zero cell sizes fall back to 1:2 cells.
    static func fit(imageWidth: Int, imageHeight: Int, area: CellRect, cellWidth: Int, cellHeight: Int) -> CellRect {
        guard imageWidth > 0, imageHeight > 0, area.width > 0, area.height > 0 else {
            return CellRect(x: area.x, y: area.y, width: 0, height: 0)
        }
        let cw = Double(cellWidth > 0 ? cellWidth : 10)
        let ch = Double(cellHeight > 0 ? cellHeight : 20)
        let wCells = Double(imageWidth) / cw
        let hCells = Double(imageHeight) / ch
        let scale = min(Double(area.width) / wCells, Double(area.height) / hCells, 1.0)
        let cols = max(1, min(area.width, Int((wCells * scale).rounded(.down))))
        let rows = max(1, min(area.height, Int((hCells * scale).rounded(.down))))
        return CellRect(x: area.x, y: area.y, width: cols, height: rows)
    }

    // MARK: Encoding

    /// Everything to write after the text frame to show `image` in `box` (cells, 0-based). For kitty the image
    /// data is sent only on the first call per id (`transmit`), later frames only place it.
    func show(image: LoadedImage, in box: CellRect, kittyID: UInt32, transmit: Bool) -> String {
        let moveCursor = "\u{1B}[\(box.y + 1);\(box.x + 1)H"
        switch self {
        case .kitty:
            var out = ""
            if transmit { out += Self.kittyTransmit(png: image.png, id: kittyID) }
            out += moveCursor
            out += "\u{1B}_Ga=p,i=\(kittyID),c=\(box.width),r=\(box.height),C=1,q=2\u{1B}\\"
            return out
        case .iterm2:
            let b64 = image.png.base64EncodedString()
            return moveCursor
                + "\u{1B}]1337;File=inline=1;width=\(box.width);height=\(box.height);preserveAspectRatio=1;size=\(image.png.count):"
                + b64 + "\u{07}"
        case .none:
            return ""
        }
    }

    /// Removes every placement; kitty keeps the transmitted data unless `freeData`.
    func clear(freeData: Bool = false) -> String {
        switch self {
        case .kitty: "\u{1B}_Ga=d,d=\(freeData ? "A" : "a"),q=2\u{1B}\\"
        case .iterm2, .none: ""
        }
    }

    static let kittyChunk = 4096

    /// `a=t` transmit-only, PNG (`f=100`), direct (`t=d`), base64 in 4096-byte chunks with `m=1` continuation.
    static func kittyTransmit(png: Data, id: UInt32) -> String {
        let b64 = Array(png.base64EncodedString().utf8)
        var out = ""
        var offset = 0
        var first = true
        repeat {
            let end = min(b64.count, offset + kittyChunk)
            let chunk = String(decoding: b64[offset..<end], as: UTF8.self)
            let more = end < b64.count ? 1 : 0
            let control = first ? "a=t,f=100,t=d,i=\(id),q=2,m=\(more)" : "m=\(more)"
            out += "\u{1B}_G\(control);\(chunk)\u{1B}\\"
            first = false
            offset = end
        } while offset < b64.count
        return out
    }
}
