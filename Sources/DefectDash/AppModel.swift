import AppKit
import Foundation
import Observation
import DefectDashCore

@MainActor @Observable
final class AppModel {
    var items: [WorkItem] = []
    var otherWorktrees: [Worktree] = []
    var lastRefreshed: Date?
    var isRefreshing = false
    var banner: String?
    var needsSettings = false   // set on 401 or missing PAT
    var settingsRequests = 0    // bumped by the menu bar "Settings…" item; the window opens the sheet on change
    var me: AsanaUserRef?
    /// True while the window shows the persisted result of a previous launch rather than live data.
    var isShowingCache = false
    /// Wall-clock seconds per phase of the last refresh, for the `--once` diagnostic.
    var lastTimings: [(phase: String, seconds: TimeInterval)] = []

    let settings: Settings
    let tokenStore: TokenFileStore
    private let pipeline: RefreshPipeline
    private var timer: Task<Void, Never>?

    /// Boards with a source configured; re-read on every refresh, so a Settings change shows up straight away.
    var availableBoards: [BoardView]
    /// The board on screen. Persisted, so the app (and the terminal UI) reopen on it.
    var board: BoardView {
        didSet { settings.boardView = board }
    }

    init(settings: Settings = .shared, tokenStore: TokenFileStore = TokenFileStore(), git: GitRunning = ProcessGitRunner()) {
        self.settings = settings
        self.tokenStore = tokenStore
        self.pipeline = RefreshPipeline(git: git)
        self.availableBoards = settings.availableBoards
        self.board = settings.boardView
    }

    /// The items of the board on screen.
    var boardItems: [WorkItem] { board.items(items) }

    /// Needs-you count across every board: the menu-bar badge must not hide the board you are not looking at.
    var needsYouCount: Int { items.filter(\.needsYou).count }

    func needsYouCount(on board: BoardView) -> Int { board.items(items).filter(\.needsYou).count }

    private func reloadBoards() {
        availableBoards = settings.availableBoards
        let resolved = BoardView.resolve(board, available: availableBoards)
        if resolved != board { board = resolved }
    }

    /// First refresh now, then one every `settings.refreshMinutes`. Calling it again restarts the timer.
    func start() {
        if items.isEmpty, let cached = RefreshCache.load() {
            items = cached.items
            otherWorktrees = cached.otherWorktrees
            me = cached.me
            lastRefreshed = cached.savedAt
            isShowingCache = true
        }
        timer?.cancel()
        timer = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.refresh()
                let minutes = self.settings.refreshMinutes
                try? await Task.sleep(for: .seconds(minutes * 60))
            }
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        needsSettings = false   // re-raised below if the token or section is still missing/rejected
        defer { isRefreshing = false }
        reloadBoards()

        let token: String?
        do {
            token = try tokenStore.load()
        } catch {
            banner = "\(error)"
            needsSettings = true
            return
        }
        guard let token, !token.isEmpty else {
            banner = "No Asana token stored. Add one in Settings."
            needsSettings = true
            return
        }
        guard settings.hasTicketSource else {
            banner = "Nothing to list. Set a defects section gid or support project gids in Settings."
            needsSettings = true
            return
        }

        do {
            let result = try await pipeline.run(token: token, sectionGid: settings.sectionGid, worktreesRoot: settings.worktreesRoot,
                                                matchSystems: Set(settings.matchSystems), board: settings.board,
                                                support: settings.support)
            me = result.me
            items = result.items
            otherWorktrees = result.otherWorktrees
            lastTimings = result.timings
            lastRefreshed = Date()
            isShowingCache = false
            banner = nil
            needsSettings = false
            try? RefreshCache.save(result)
        } catch AsanaError.unauthorized {
            needsSettings = true
            banner = "Asana rejected the token (401)"
        } catch let error as AsanaError {
            banner = Self.describe(error)
        } catch {
            banner = error.localizedDescription
        }
    }

    static func describe(_ error: AsanaError) -> String {
        switch error {
        case .unauthorized: "Asana rejected the token (401)"
        case let .rateLimited(retryAfter): "Asana rate limit (429), retry after \(retryAfter)s"
        case let .http(status, message): "Asana error \(status): \(message)"
        case let .transport(message): "Network: \(message)"
        }
    }

    // MARK: - Worktree actions

    func openInFinder(_ wt: Worktree) {
        NSWorkspace.shared.activateFileViewerSelecting([wt.path])
    }

    func openInTerminal(_ wt: Worktree) {
        let terminal = TerminalApp.resolve(bundleID: settings.terminalBundleID)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([wt.path], withApplicationAt: terminal, configuration: configuration) { _, error in
            if let error {
                Task { @MainActor in self.banner = "Terminal: \(error.localizedDescription)" }
            }
        }
    }

    func copyPath(_ wt: Worktree) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(wt.path.path, forType: .string)
    }
}
