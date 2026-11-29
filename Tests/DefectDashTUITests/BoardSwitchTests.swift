import Foundation
import XCTest
import DefectDashCore
@testable import DefectDashTUI

/// The defects list and the support boards are separate lists; `b` switches between them.
final class BoardSwitchTests: XCTestCase {
    static func ticket(_ n: Int) -> Defect {
        Defect(gid: "s\(n)", bugNumber: nil, title: "Ticket \(n)", workbenchName: "[BUG-0000\(n)] Ticket \(n)",
               permalink: nil, sourceGid: nil, status: nil, statusLabel: "New", awaiting: .ours, awaitingLabel: "acme",
               classification: "Bug", sprint: nil, assignee: AsanaUserRef(gid: "100", name: "Dev One"), dueOn: nil,
               modifiedAt: Fixtures.T, notes: DefectNotes.parse(""), events: [], source: .support,
               reference: SupportReference(prefix: "BUG", digits: "0000\(n)"), environment: "acme",
               closedOnBoard: false, customerResponded: n == 1)
    }

    func makeState(boards: [BoardView] = [.defects, .support], board: BoardView = .defects) -> UIState {
        var s = UIState()
        let ctx = RankingContext(myGid: "100", matchSystems: ["Sys"], now: Fixtures.T.addingTimeInterval(60))
        s.items = Fixtures.items() + Ranking.rank(defects: [Self.ticket(1), Self.ticket(2)], worktrees: [], context: ctx)
        s.availableBoards = boards
        s.board = board
        return s
    }

    func testEachBoardListsOnlyItsOwnItems() {
        var s = makeState()
        XCTAssertEqual(s.visibleItems.map(\.id).sorted(), ["g1", "g2", "g3"])
        s.board = .support
        XCTAssertEqual(s.visibleItems.map(\.id).sorted(), ["s1", "s2"])
        XCTAssertEqual(s.selectedItem?.id, "s1", "customer replied, so it heads Needs you")
    }

    func testBSwitchesBoardAndResetsSelection() {
        var s = makeState()
        s.move(by: 2)
        XCTAssertEqual(s.apply(.char("b")), .switchBoard)
        XCTAssertEqual(s.board, .support)
        XCTAssertEqual(s.selectedItem?.id, "s1")
        XCTAssertEqual(s.apply(.char("b")), .switchBoard)
        XCTAssertEqual(s.board, .defects, "wraps")
    }

    func testBDoesNothingWithOneBoard() {
        var s = makeState(boards: [.support], board: .support)
        XCTAssertEqual(s.apply(.char("b")), Command.none)
        XCTAssertEqual(s.board, .support)
    }

    func testTitleShowsBothBoardsWithCounts() {
        let screen = Render.frame(state: makeState(), cols: 160, rows: 30, now: Fixtures.T)
        let title = screen.line(0)
        XCTAssertTrue(title.contains("[Defects 1]"), title)
        XCTAssertTrue(title.contains("Support 1"), title)
    }

    func testBoardResolution() {
        XCTAssertEqual(BoardView.available(sectionGid: "S", supportProjects: ["P"]), [.defects, .support])
        XCTAssertEqual(BoardView.available(sectionGid: " ", supportProjects: ["P"]), [.support])
        XCTAssertEqual(BoardView.resolve(.defects, available: [.support]), .support)
        XCTAssertEqual(BoardView.resolve(nil, available: [.defects, .support]), .defects)
        XCTAssertEqual(BoardView.resolve(.support, available: [.defects, .support]), .support)
        XCTAssertEqual(BoardView.support.next(in: [.support]), .support)
    }
}
