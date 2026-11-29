import Foundation
import DefectDashCore

enum Row {
    case header(Tier, Int)
    case item(WorkItem)
    case otherHeader(Int)
    case other(Worktree)
}

enum Focus: Equatable { case list, detail, filter, help }

enum Command: Equatable {
    case none, quit, refresh, openAsana, finder, terminal, copyPath, copyDetail, toggleDimmed, switchBoard
    /// Fetch the attachment lists for a defect and the report it follows up (the viewer was opened before they were known).
    case loadAttachments(gid: String, sourceGid: String?)
    /// Download and decode one image attachment.
    case loadImage(AsanaAttachment)
    /// Hand the current image to the OS default viewer (terminals without inline images).
    case openImage
}

/// The inline image viewer, shown in the detail pane in place of the text.
struct ImageViewer: Equatable {
    /// Defect whose attachments are shown.
    var gid: String
    /// Index into the defect's image attachments.
    var index = 0
    /// Progress or error text; nil when the image is on screen.
    var status: String? = "Loading attachments…"
}

/// All UI state; pure value type so it is easy to test. Rendering reads it, key handling mutates it.
struct UIState {
    var items: [WorkItem] = []
    var otherWorktrees: [Worktree] = []
    var me: AsanaUserRef?
    var lastRefreshed: Date?
    /// Set while the data on screen came from the on-disk cache rather than a live refresh.
    var cachedAt: Date?
    var isRefreshing = false
    var banner: String?
    var refreshMinutes = 5
    /// The list on screen; `b` cycles through `availableBoards`.
    var board: BoardView = .defects
    var availableBoards: [BoardView] = [.defects]

    var focus: Focus = .list
    /// Show only the focused pane, full width (lets a terminal's row-based selection copy one pane).
    var zoom = false
    var filter = ""
    var hideDimmed = false
    var showOtherWorktrees = false
    var detailScroll = 0
    var listScroll = 0
    /// Gid of the selected defect; nil = first item.
    var selectedGid: String?

    var viewer: ImageViewer?
    /// What the terminal can draw; set once at startup, read by the renderer for its fallback message.
    var imageProtocol: ImageProtocol = .none
    /// Attachment lists fetched this session, by defect gid. Kept across refreshes; `r` with the viewer open re-fetches.
    var attachments: [String: [AsanaAttachment]] = [:]
    /// Decoded images, by attachment gid.
    var images: [String: LoadedImage] = [:]

    // MARK: Derived

    /// Downloadable image attachments of the defect in the viewer, nil until the list has been fetched.
    var viewerAttachments: [AsanaAttachment]? {
        guard let viewer else { return nil }
        return attachments[viewer.gid]?.filter { $0.looksLikeImage && $0.downloadUrl != nil }
    }

    var viewerAttachment: AsanaAttachment? {
        guard let viewer, let list = viewerAttachments, list.indices.contains(viewer.index) else { return nil }
        return list[viewer.index]
    }

    var viewerImage: LoadedImage? {
        viewerAttachment.flatMap { images[$0.gid] }
    }

    var visibleItems: [WorkItem] {
        let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return items.filter { item in
            guard board.contains(item) else { return false }
            if hideDimmed && item.group.isDimmed { return false }
            guard !needle.isEmpty else { return true }
            let hay = "\(item.defect.displayReference) bug-\(item.defect.bugNumber ?? 0) \(item.defect.title) \(item.defect.displayTitle) \(item.defect.workbenchName)".lowercased()
            return hay.contains(needle)
        }
    }

    var rows: [Row] {
        var out: [Row] = []
        let visible = visibleItems
        for tier in Tier.allCases {
            let tierItems = visible.filter { $0.group == tier }
            guard !tierItems.isEmpty else { continue }
            out.append(.header(tier, tierItems.count))
            out.append(contentsOf: tierItems.map(Row.item))
        }
        out.append(.otherHeader(otherWorktrees.count))
        if showOtherWorktrees { out.append(contentsOf: otherWorktrees.map(Row.other)) }
        return out
    }

    var selectedItem: WorkItem? {
        let visible = visibleItems
        if let gid = selectedGid, let item = visible.first(where: { $0.id == gid }) { return item }
        return visible.first
    }

    /// Index of the selected item's row within `rows`, if any.
    var selectedRowIndex: Int? {
        guard let selected = selectedItem else { return nil }
        return rows.firstIndex { if case let .item(i) = $0 { return i.id == selected.id } else { return false } }
    }

    // MARK: Mutations

    mutating func move(by delta: Int) {
        viewer = nil
        let visible = visibleItems
        guard !visible.isEmpty else { return }
        let current = selectedItem.flatMap { s in visible.firstIndex { $0.id == s.id } } ?? 0
        let next = min(max(0, current + delta), visible.count - 1)
        selectedGid = visible[next].id
        detailScroll = 0
    }

    mutating func jump(to tier: Tier) {
        guard let first = visibleItems.first(where: { $0.group == tier }) else { return }
        viewer = nil
        selectedGid = first.id
        detailScroll = 0
    }

    mutating func selectFirst() {
        viewer = nil
        selectedGid = visibleItems.first?.id
        detailScroll = 0
    }

    mutating func selectLast() {
        viewer = nil
        selectedGid = visibleItems.last?.id
        detailScroll = 0
    }

    // MARK: Image viewer

    /// Opens the viewer on the selected defect, or steps `delta` images when it is already open (wrapping).
    /// Returns what still has to be fetched.
    mutating func stepViewer(by delta: Int) -> Command {
        if viewer == nil {
            guard let item = selectedItem else { return .none }
            viewer = ImageViewer(gid: item.id)
            if attachments[item.id] == nil { return .loadAttachments(gid: item.id, sourceGid: item.defect.sourceGid) }
        } else if let list = viewerAttachments, !list.isEmpty, delta != 0 {
            viewer!.index = ((viewer!.index + delta) % list.count + list.count) % list.count
        }
        return ensureViewerImage()
    }

    mutating func closeViewer() {
        viewer = nil
    }

    /// Sets the viewer's status from what is cached and returns the fetch still needed, if any.
    private mutating func ensureViewerImage() -> Command {
        guard viewer != nil else { return .none }
        guard let list = viewerAttachments else {
            viewer!.status = "Loading attachments…"
            return .none
        }
        guard !list.isEmpty else {
            let total = attachments[viewer!.gid]?.count ?? 0
            viewer!.status = total == 0 ? "No attachments on this defect." : "No downloadable image attachments (\(total) other file\(total == 1 ? "" : "s"))."
            return .none
        }
        viewer!.index = min(viewer!.index, list.count - 1)
        let attachment = list[viewer!.index]
        if images[attachment.gid] != nil {
            viewer!.status = nil
            return .none
        }
        viewer!.status = "Loading \(attachment.name)…"
        return .loadImage(attachment)
    }

    mutating func applyAttachments(gid: String, result: Result<[AsanaAttachment], any Error>) -> Command {
        switch result {
        case let .success(list):
            attachments[gid] = list
            return viewer?.gid == gid ? ensureViewerImage() : .none
        case let .failure(error):
            if viewer?.gid == gid { viewer!.status = "Attachments: \(describe(error))" }
            return .none
        }
    }

    mutating func applyImage(attachmentGid: String, result: Result<LoadedImage, any Error>) {
        switch result {
        case let .success(image):
            images[attachmentGid] = image
            if viewerAttachment?.gid == attachmentGid { viewer!.status = nil }
        case let .failure(error):
            if viewerAttachment?.gid == attachmentGid { viewer!.status = "Image: \(describe(error))" }
        }
    }

    private func describe(_ error: any Error) -> String {
        switch error {
        case AsanaError.unauthorized: "Asana rejected the token (401)"
        case let AsanaError.http(code, message): "HTTP \(code) \(message)"
        case let AsanaError.transport(message): message
        case ImageTranscoder.Failure.notAnImage: "not an image this machine can decode"
        case ImageTranscoder.Failure.encodeFailed: "could not re-encode as PNG"
        default: error.localizedDescription
        }
    }

    /// Keys while the viewer is open. nil means the key closed the viewer and should be handled normally.
    private mutating func applyInViewer(_ key: Key) -> Command? {
        switch key {
        case .char("i"), .char("n"), .char("]"), .right, .char("l"): return stepViewer(by: 1)
        case .char("I"), .char("p"), .char("["), .left: return stepViewer(by: -1)
        // `Command.none` spelled out: a bare `.none` here would be `Optional.none` and fall through to the list keys.
        case .escape, .char("h"), .char("q"): closeViewer(); return Command.none
        case .char("O"): return .openImage
        case .char("z"): zoom.toggle(); return Command.none
        case .char("r"):
            if let gid = viewer?.gid {
                attachments[gid] = nil
                viewer!.index = 0
                return .loadAttachments(gid: gid, sourceGid: items.first { $0.id == gid }?.defect.sourceGid)
            }
            return Command.none
        case .ctrlC: return .quit
        case .char("?"): closeViewer(); focus = .help; return Command.none
        default: closeViewer(); return nil
        }
    }

    /// Applies a key and returns the side-effecting command the loop must run.
    mutating func apply(_ key: Key) -> Command {
        if viewer != nil, focus == .list || focus == .detail, let command = applyInViewer(key) {
            return command
        }
        switch focus {
        case .filter:
            switch key {
            case .enter: focus = .list
            case .escape: filter = ""; focus = .list
            case .backspace: if !filter.isEmpty { filter.removeLast() }
            case let .char(c): filter.append(c)
            case .ctrlC: return .quit
            default: break
            }
            if selectedItem == nil { selectFirst() }
            return .none
        case .help:
            switch key {
            case .ctrlC: return .quit
            case .char("q"), .escape, .char("?"), .enter: focus = .list
            default: break
            }
            return .none
        case .list, .detail:
            break
        }

        switch key {
        case .char("q"), .ctrlC: return .quit
        case .char("r"): return .refresh
        case .char("o"): return .openAsana
        case .char("f"): return .finder
        case .char("t"): return .terminal
        case .char("c"): return .copyPath
        case .char("y"): return .copyDetail
        case .char("i"): return stepViewer(by: 0)
        case .char("z"): zoom.toggle()
        case .char("d"):
            hideDimmed.toggle()
            if selectedItem == nil { selectFirst() }
            return .toggleDimmed
        case .char("b"):
            let next = board.next(in: availableBoards)
            guard next != board else { return Command.none }
            board = next
            listScroll = 0
            selectFirst()
            return .switchBoard
        case .char("?"): focus = .help
        case .char("/"): focus = .filter
        case .char("j"), .down: if focus == .list { move(by: 1) } else { detailScroll += 1 }
        case .char("k"), .up: if focus == .list { move(by: -1) } else { detailScroll = max(0, detailScroll - 1) }
        case .char("g"), .home: if focus == .list { selectFirst() } else { detailScroll = 0 }
        case .char("G"), .end: if focus == .list { selectLast() } else { detailScroll = Int.max / 2 }
        case .char("J"), .pageDown, .char(" "): detailScroll += 10
        case .char("K"), .pageUp: detailScroll = max(0, detailScroll - 10)
        case .enter, .char("l"), .right, .tab: focus = .detail
        case .escape, .char("h"), .left:
            if focus == .detail { focus = .list } else if !filter.isEmpty { filter = "" }
        case .char("O"):
            showOtherWorktrees.toggle()
        case let .char(c) where c.isNumber:
            if let n = c.wholeNumberValue, let tier = Tier(rawValue: n) { jump(to: tier) }
        default: break
        }
        return .none
    }

    mutating func applyRefresh(_ result: RefreshResult, at date: Date = Date()) {
        items = result.items
        otherWorktrees = result.otherWorktrees
        me = result.me
        lastRefreshed = date
        cachedAt = nil
        banner = nil
        if selectedItem == nil { selectFirst() }
    }

    /// Shows the last persisted refresh immediately; `applyRefresh` replaces it when live data arrives.
    mutating func applyCache(_ cached: CachedRefresh) {
        items = cached.items
        otherWorktrees = cached.otherWorktrees
        me = cached.me
        lastRefreshed = cached.savedAt
        cachedAt = cached.savedAt
        if selectedItem == nil { selectFirst() }
    }
}
