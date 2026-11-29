import Darwin
import Foundation
import DefectDashCore

// MARK: - Arguments

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    defectdash — ranked Asana defects × local worktrees, in the terminal

    usage: defectdash [--token-file <path>]

    Reads the same settings as the DefectDash app (defaults domain \(Settings.bundleIdentifier)) and the same
    stored token. Token lookup order: --token-file, $\(TokenSource.environmentKey), then the token the app
    stored in ~/Library/Application Support/\(Settings.bundleIdentifier)/asana-pat.
    Keys: j/k move · Enter detail · 1-6 group · b board · / filter · d dimmed · O other worktrees · z zoom pane
          i view attached images · y copy detail · r refresh · o asana · f finder · t terminal · c copy path
          ? help · q quit
    Images are drawn inline in kitty and iTerm2 (also over SSH); \(ImageProtocol.overrideKey)=kitty|iterm2|none overrides
    detection. Elsewhere O in the viewer opens the image in the default app.
    The last refresh is cached in ~/Library/Caches/\(Settings.bundleIdentifier)/ and shown at startup.
    """)
    exit(0)
}
var tokenFile: String? = nil
if let i = arguments.firstIndex(of: "--token-file") {
    guard i + 1 < arguments.count else { FileHandle.standardError.write(Data("--token-file needs a path\n".utf8)); exit(2) }
    tokenFile = arguments[i + 1]
}

let terminal = Terminal()
guard terminal.isTTY else {
    FileHandle.standardError.write(Data("defectdash needs an interactive terminal (stdin and stdout must be a tty)\n".utf8))
    exit(2)
}

let settings = Settings.sharedDomain
let token: String
do {
    guard let resolved = try TokenSource.resolve(stored: { try TokenFileStore().load() },
                                                 environment: ProcessInfo.processInfo.environment, tokenFile: tokenFile) else {
        FileHandle.standardError.write(Data("No Asana token: store one with the DefectDash app, set \(TokenSource.environmentKey), or pass --token-file.\n".utf8))
        exit(2)
    }
    token = resolved
} catch {
    FileHandle.standardError.write(Data("Token: \(error)\n".utf8))
    exit(2)
}
guard settings.hasTicketSource else {
    FileHandle.standardError.write(Data("Nothing to list. Set a defects section or support projects in the DefectDash app's Settings (or `defaults write \(Settings.bundleIdentifier) dd.sectionGid <gid>` / `dd.supportProjectGids -array <gid> …`).\n".utf8))
    exit(2)
}

// MARK: - Actions

/// Runs a command's side effect. Reads the global `state` directly: taking it `inout` here while
/// `startRefresh()` also touches it was a Swift exclusivity violation that aborted the process on `r`.
@MainActor
func perform(_ command: Command) -> Bool {
    switch command {
    case .none: break
    case .quit: return false
    case .refresh: startRefresh()
    case .toggleDimmed: settings.hideDimmed = state.hideDimmed
    case .switchBoard: settings.boardView = state.board
    case .openAsana:
        if let url = state.selectedItem?.defect.permalink { Shell.run(["/usr/bin/open", url]) }
    case .finder:
        if let wt = state.selectedItem?.primaryWorktree { Shell.run(["/usr/bin/open", "-R", wt.path.path]) }
    case .terminal:
        if let wt = state.selectedItem?.primaryWorktree { Shell.run(["/usr/bin/open", "-b", settings.terminalBundleID, wt.path.path]) }
    case .copyPath:
        if let wt = state.selectedItem?.primaryWorktree { Shell.run(["/usr/bin/pbcopy"], stdin: wt.path.path) }
    case .copyDetail:
        if let item = state.selectedItem {
            let text = DetailText.lines(for: item, attachments: state.attachments[item.id], width: 100).map(\.text).joined(separator: "\n")
            Shell.run(["/usr/bin/pbcopy"], stdin: text + "\n")
        }
    case let .loadAttachments(gid, sourceGid):
        // The report the defect follows up holds the original upload; the follow-up task holds only an
        // external pointer to it plus whatever was attached since. Both lists, report first.
        let cont = continuation
        Task.detached {
            do {
                async let own = asana.attachments(forTask: gid)
                var source: [AsanaAttachment] = []
                if let sourceGid { source = try await asana.attachments(forTask: sourceGid) }
                cont.yield(.attachments(gid: gid, .success(AsanaAttachment.merged([source, try await own]))))
            } catch {
                cont.yield(.attachments(gid: gid, .failure(error)))
            }
        }
    case let .loadImage(attachment):
        guard let url = attachment.downloadUrl.flatMap(URL.init(string:)) else { break }
        let cont = continuation
        Task.detached {
            do {
                let bytes = try await asana.download(url)
                cont.yield(.image(attachmentGid: attachment.gid, .success(try ImageTranscoder.png(from: bytes))))
            } catch {
                cont.yield(.image(attachmentGid: attachment.gid, .failure(error)))
            }
        }
    case .openImage:
        if let attachment = state.viewerAttachment, let image = state.viewerImage {
            let dir = RefreshCache.defaultURL.deletingLastPathComponent().appending(path: "images", directoryHint: .isDirectory)
            let file = dir.appending(path: "\(attachment.gid).png")
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try image.png.write(to: file, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                Shell.run(["/usr/bin/open", file.path])
            } catch {
                state.viewer?.status = "Could not write \(file.path): \(error.localizedDescription)"
            }
        }
    }
    return true
}

// MARK: - Main loop

let pipeline = RefreshPipeline()
let asana: any AsanaAPI = AsanaClient(pat: token)
let palette = Palette.detect()
let imageProtocol = ImageProtocol.detect()
var state = UIState()
state.hideDimmed = settings.hideDimmed
state.refreshMinutes = settings.refreshMinutes
state.availableBoards = settings.availableBoards
state.board = settings.boardView
state.imageProtocol = imageProtocol
if let cached = RefreshCache.load() { state.applyCache(cached) }   // something on screen before the first refresh
var lastRefreshStarted: Date? = nil

@MainActor
func startRefresh() {
    guard !state.isRefreshing else { return }
    state.isRefreshing = true
    lastRefreshStarted = Date()
    let sectionGid = settings.sectionGid
    let root = settings.worktreesRoot
    let systems = Set(settings.matchSystems)
    let board = settings.board
    let support = settings.support
    let cont = continuation
    Task.detached {
        do {
            let result = try await pipeline.run(token: token, sectionGid: sectionGid, worktreesRoot: root,
                                                matchSystems: systems, board: board, support: support)
            cont.yield(.refreshed(.success(result)))
        } catch {
            cont.yield(.refreshed(.failure(error)))
        }
    }
}

/// kitty image ids by attachment gid: the bytes go over once, later frames only place them.
var kittyIDs: [String: UInt32] = [:]
var nextKittyID: UInt32 = 1
var imageOnScreen = false

@MainActor
func draw() {
    let size = terminal.size
    var out = ""
    if imageOnScreen { out += imageProtocol.clear() }
    imageOnScreen = false
    out += Render.frame(state: state, cols: size.cols, rows: size.rows).render(palette: palette)
    if imageProtocol != .none, let image = state.viewerImage, let attachment = state.viewerAttachment,
       let area = Render.imageArea(state: state, cols: size.cols, rows: size.rows) {
        let cell = terminal.cellPixels
        let box = ImageProtocol.fit(imageWidth: image.width, imageHeight: image.height, area: area,
                                    cellWidth: cell.width, cellHeight: cell.height)
        var transmit = false
        if kittyIDs[attachment.gid] == nil {
            kittyIDs[attachment.gid] = nextKittyID
            nextKittyID += 1
            transmit = true
        }
        out += imageProtocol.show(image: image, in: box, kittyID: kittyIDs[attachment.gid]!, transmit: transmit)
        imageOnScreen = true
    }
    terminal.write(out)
}

terminal.enterRawMode()
defer { terminal.restore() }
let (events, continuation) = EventSources.start()
startRefresh()
draw()

loop: for await event in events {
    switch event {
    case let .keys(keys):
        for key in keys {
            let command = state.apply(key)
            if !perform(command) { break loop }
        }
    case .resize:
        break
    case .tick:
        if let started = lastRefreshStarted, !state.isRefreshing,
           Date().timeIntervalSince(started) >= TimeInterval(settings.refreshMinutes * 60) {
            startRefresh()
        }
    case let .refreshed(result):
        state.isRefreshing = false
        switch result {
        case let .success(r):
            state.applyRefresh(r)
            try? RefreshCache.save(r)
        case .failure(AsanaError.unauthorized): state.banner = "Asana rejected the token (401)"
        case let .failure(e as AsanaError): state.banner = "\(e)"
        case let .failure(e): state.banner = e.localizedDescription
        }
    case let .attachments(gid, result):
        _ = perform(state.applyAttachments(gid: gid, result: result))
    case let .image(attachmentGid, result):
        state.applyImage(attachmentGid: attachmentGid, result: result)
    }
    draw()
}

terminal.write(imageProtocol.clear(freeData: true))
terminal.restore()
exit(0)
