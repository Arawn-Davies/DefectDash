import Foundation
import XCTest
@testable import DefectDashCore

/// Support boards: tickets with a padded reference, a named status and a customer environment.
/// All data is invented: systems Alpha/Beta/Gamma, a recipe-app style product, people "Dev One" and "Agent".
final class SupportBoardTests: XCTestCase {
    static let me = "100"
    static let other = "200"
    let T = Date(timeIntervalSince1970: 1_767_261_600)   // 2026-01-01 10:00 UTC
    let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    let config = SupportConfig(projectGids: ["P1", "P2"], referenceField: "Ref", statusField: "State",
                               systemFields: ["Env", "Instance"], typeField: "Kind", priorityField: "Urgency",
                               respondedStatuses: ["Replied"], theirStatuses: ["Waiting", "Parked"],
                               closedStatuses: ["Done"], systemAliases: ["gamma": "AlphaSystem"],
                               referenceAliases: ["change": "CR"], queueAssignees: ["Intake Bot"])

    // MARK: builders

    func task(_ gid: String, _ name: String, ref: String? = nil, state: String? = "In Progress", env: String? = "beta",
              instance: String? = nil, assignee: AsanaUserRef? = AsanaUserRef(gid: SupportBoardTests.me, name: "Dev One"),
              due: String? = nil) -> AsanaTask {
        AsanaTask(gid: gid, name: name, notes: "", assignee: assignee, dueOn: due, modifiedAt: T, permalinkUrl: nil,
                  customFields: [AsanaCustomField(name: "Ref", displayValue: ref),
                                 AsanaCustomField(name: "State", displayValue: state),
                                 AsanaCustomField(name: "Env", displayValue: env),
                                 AsanaCustomField(name: "Instance", displayValue: instance),
                                 AsanaCustomField(name: "Kind", displayValue: "Bug"),
                                 AsanaCustomField(name: "Urgency", displayValue: "High")],
                  dependents: nil)
    }

    func ticket(_ task: AsanaTask, stories: [AsanaStory] = []) -> Defect {
        Defect(supportTask: task, stories: stories, myGid: Self.me, config: config, calendar: utc)
    }

    func story(_ gid: String, at: Date, by: String?, subtype: String = "comment_added", text: String = "any news?") -> AsanaStory {
        AsanaStory(gid: gid, createdAt: at, createdBy: by.map { AsanaUserRef(gid: $0, name: $0 == Self.me ? "Dev One" : "Agent") },
                   type: subtype == "comment_added" ? "comment" : "system", resourceSubtype: subtype, text: text)
    }

    func worktree(_ system: String, _ path: String, myLast: Date? = nil) -> Worktree {
        let url = URL(fileURLWithPath: "/tmp/wt/\(system)/\(path)")
        let host = RepoState(path: url, label: "host", branch: path, dirty: false, ahead: 0, behind: 0,
                             lastCommitAt: myLast, lastCommitAuthorEmail: nil, lastCommitSubject: nil,
                             myLastCommitAt: myLast, error: nil)
        return Worktree(path: url, system: system, relativePath: path, host: host)
    }

    func rank(_ defects: [Defect], _ worktrees: [Worktree] = [], matchSystems: Set<String> = ["AlphaSystem"]) -> [WorkItem] {
        Ranking.rank(defects: defects, worktrees: worktrees,
                     context: RankingContext(myGid: Self.me, matchSystems: matchSystems, support: config,
                                             now: T.addingTimeInterval(3600), calendar: utc))
    }

    // MARK: references

    func testReferenceParsingKeepsPadding() {
        XCTAssertEqual(SupportReference.parse(" cr-00004 ")?.text, "CR-00004")
        XCTAssertEqual(SupportReference.parse("[BUG-00010]")?.digits, "00010")
        XCTAssertNil(SupportReference.parse("BUG 10"))
        XCTAssertNil(SupportReference.parse(nil))
        let named = SupportReference.fromTaskName("[RPT-00011] Totals column missing")
        XCTAssertEqual(named?.reference.text, "RPT-00011")
        XCTAssertEqual(named?.rest, "Totals column missing")
        XCTAssertNil(SupportReference.fromTaskName("Totals column missing [RPT-00011]"))
    }

    func testWorktreeReferenceUsesKnownPrefixesAndAliases() {
        func ref(_ path: String, branch: String? = nil) -> String? {
            SupportReference.fromWorktree(relativePath: path, branch: branch, prefixes: ["BUG", "CR"],
                                          aliases: ["change": "CR"])?.text
        }
        XCTAssertEqual(ref("fix/bug-00003"), "BUG-00003")
        XCTAssertEqual(ref("hotfix/bug-00008"), "BUG-00008")
        XCTAssertEqual(ref("fix/cr-00003-bulk-delete"), "CR-00003")
        XCTAssertEqual(ref("change/00004-shopping-list"), "CR-00004")
        XCTAssertEqual(ref("misc/tidy", branch: "fix/bug-00012-oven"), "BUG-00012")
        XCTAssertNil(ref("fix/rpt-00011"), "RPT is not a prefix of any open ticket")
        XCTAssertNil(ref("feature/menu-2"))
    }

    func testEnvironmentNamesTheSystem() {
        let systems: Set = ["AlphaSystem", "BetaSystem", "Delta"]
        XCTAssertEqual(config.system(for: "beta", among: systems), "BetaSystem")
        XCTAssertEqual(config.system(for: "beta-staging", among: systems), "BetaSystem")
        XCTAssertEqual(config.system(for: "Beta (Live)", among: systems), "BetaSystem")
        XCTAssertEqual(config.system(for: "delta", among: systems), "Delta")
        XCTAssertEqual(config.system(for: "gamma-staging", among: systems), "AlphaSystem", "alias")
        XCTAssertNil(config.system(for: "omega", among: systems))
        XCTAssertNil(config.system(for: nil, among: systems))
    }

    // MARK: tickets

    func testTicketFieldsFromTheTask() {
        let t = ticket(task("t1", "[BUG-00003] Wrong oven temperature", ref: "BUG-00003", state: "Waiting",
                            env: nil, instance: "Beta (Live)"))
        XCTAssertTrue(t.isSupport)
        XCTAssertEqual(t.displayReference, "BUG-00003")
        XCTAssertEqual(t.title, "Wrong oven temperature")
        XCTAssertEqual(t.displayTitle, "Wrong oven temperature")
        XCTAssertEqual(t.statusLabel, "Waiting")
        XCTAssertEqual(t.awaiting, .theirs)
        XCTAssertEqual(t.environment, "Beta (Live)", "second environment field used when the first is empty")
        XCTAssertEqual(t.awaitingLabel, "Beta (Live)")
        XCTAssertEqual(t.classification, "Bug")
        XCTAssertEqual(t.priority, "High")
        XCTAssertEqual(t.closedOnBoard, false)
        XCTAssertEqual(t.customerResponded, false)
        XCTAssertNil(t.bugNumber)
    }

    func testReferenceFallsBackToTaskNameAndStatusesClassify() {
        let fromName = ticket(task("t1", "[CR-00004] Shopping list export", ref: nil, state: "Replied"))
        XCTAssertEqual(fromName.reference?.text, "CR-00004")
        XCTAssertEqual(fromName.customerResponded, true)
        XCTAssertEqual(fromName.awaiting, .ours)
        XCTAssertEqual(ticket(task("t2", "x", ref: "BUG-1", state: "done")).closedOnBoard, true, "case-insensitive")
        XCTAssertEqual(ticket(task("t3", "x", ref: "BUG-1", state: "Something new")).awaiting, .ours, "unknown is ours")
    }

    // MARK: ranking

    func testTicketMatchesOnlyItsOwnSystemAndExactReference() {
        let beta = ticket(task("t1", "[BUG-00003] Oven", ref: "BUG-00003", env: "beta"))
        let gamma = ticket(task("t2", "[BUG-00003] Fridge", ref: "BUG-00003", env: "gamma"))
        let worktrees = [worktree("BetaSystem", "fix/bug-00003"), worktree("AlphaSystem", "fix/bug-00003-fridge"),
                         worktree("BetaSystem", "fix/bug-003"), worktree("BetaSystem", "fix/bug-00030")]
        let items = rank([beta, gamma], worktrees)
        XCTAssertEqual(items.first { $0.id == "t1" }?.worktrees.map(\.relativePath), ["fix/bug-00003"])
        XCTAssertEqual(items.first { $0.id == "t2" }?.worktrees.map(\.relativePath), ["fix/bug-00003-fridge"],
                       "gamma is aliased to AlphaSystem")
    }

    func testUnknownSystemMatchesNothing() {
        let lost = ticket(task("t1", "[BUG-00003] Oven", ref: "BUG-00003", env: "omega"))
        XCTAssertTrue(rank([lost], [worktree("BetaSystem", "fix/bug-00003")])[0].worktrees.isEmpty)
    }

    func testSupportWorktreeNeverJoinsADefect() {
        let defect = Defect(gid: "d2", bugNumber: 2, title: "[BUG-002] Save fails", workbenchName: "BUG-002",
                            permalink: nil, sourceGid: nil, status: 3, awaiting: .ours, classification: nil, sprint: nil,
                            assignee: AsanaUserRef(gid: Self.me, name: "Dev One"), dueOn: nil, modifiedAt: T,
                            notes: DefectNotes.parse(""), events: [])
        let support = ticket(task("t1", "[BUG-00002] Login email twice", ref: "BUG-00002", env: "gamma"))
        let worktrees = [worktree("AlphaSystem", "fix/bug-00002-login-email"), worktree("AlphaSystem", "fix/bug-002")]
        let items = rank([defect, support], worktrees)
        XCTAssertEqual(items.first { $0.id == "d2" }?.worktrees.map(\.relativePath), ["fix/bug-002"])
        XCTAssertEqual(items.first { $0.id == "t1" }?.worktrees.map(\.relativePath), ["fix/bug-00002-login-email"])

        // Without any support ticket open, the defect matcher behaves exactly as before.
        XCTAssertEqual(Set(rank([defect], worktrees)[0].worktrees.map(\.relativePath)),
                       ["fix/bug-00002-login-email", "fix/bug-002"])
    }

    func testGroupsFromStatusAssigneeAndComments() {
        let waiting = ticket(task("w", "[BUG-00001] a", ref: "BUG-00001", state: "Waiting"),
                             stories: [story("s1", at: T, by: Self.other)])
        let replied = ticket(task("r", "[BUG-00002] b", ref: "BUG-00002", state: "Replied"))
        let queued = ticket(task("q", "[BUG-00003] c", ref: "BUG-00003", state: "New",
                                 assignee: AsanaUserRef(gid: "900", name: "Intake Bot")))
        let commented = ticket(task("c", "[BUG-00004] d", ref: "BUG-00004"),
                               stories: [story("s2", at: T, by: Self.me), story("s3", at: T.addingTimeInterval(60), by: Self.other)])
        let closed = ticket(task("x", "[BUG-00005] e", ref: "BUG-00005", state: "Done"))
        let items = Dictionary(uniqueKeysWithValues: rank([waiting, replied, queued, commented, closed]).map { ($0.id, $0) })
        XCTAssertEqual(items["w"]?.group, .withThem)
        XCTAssertEqual(items["r"]?.group, .needsYou, "customer replied, no comment needed")
        XCTAssertEqual(items["q"]?.group, .unassigned, "a queue assignee is nobody")
        XCTAssertEqual(items["c"]?.group, .needsYou)
        XCTAssertEqual(items["c"]?.lastOtherActivity?.id, "s3")
        XCTAssertEqual(items["x"]?.group, .closedOnBoard)
    }

    func testAutomationIsNotNews() {
        // After my reply: a rule moves the due date, Asana posts an authorless SLA notice. Neither needs me.
        let t = ticket(task("t", "[BUG-00001] a", ref: "BUG-00001"), stories: [
            story("mine", at: T, by: Self.me),
            story("rule", at: T.addingTimeInterval(60), by: Self.other, subtype: "due_date_changed", text: "changed the due date"),
            story("sla", at: T.addingTimeInterval(120), by: nil, text: "SLA deadline approaching"),
        ])
        let item = rank([t])[0]
        XCTAssertFalse(item.needsYou)
        XCTAssertEqual(item.group, .yoursInHand)
    }

    // MARK: pipeline and settings

    func testPipelineDedupesAcrossProjectsAndSkipsAnEmptySection() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "defectdash-support-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "BetaSystem/fix/bug-00003/.git"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = task("t1", "[BUG-00003] Oven", ref: "BUG-00003")
        let asana = FakeAsana(tasks: [], projects: ["P1": [shared], "P2": [shared, task("t2", "[CR-00001] Menu", ref: "CR-00001")]])
        let pipeline = RefreshPipeline(api: { _ in asana }, git: FakeGit())
        let result = try await pipeline.run(token: "tok", sectionGid: "", worktreesRoot: root, matchSystems: [],
                                            board: .default, support: config)
        XCTAssertEqual(result.items.map(\.id).sorted(), ["t1", "t2"])
        XCTAssertEqual(asana.sectionRequests, 0)
        XCTAssertEqual(Set(asana.storyRequests), ["t1", "t2"])
        XCTAssertEqual(result.items.first { $0.id == "t1" }?.worktrees.map(\.relativePath), ["fix/bug-00003"])
    }

    func testSettingsRoundTrip() throws {
        let suite = "defectdash-support-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = Settings(defaults: defaults)
        XCTAssertEqual(settings.support, .default)
        XCTAssertFalse(settings.hasTicketSource)
        settings.support = config
        XCTAssertEqual(settings.support, config)
        XCTAssertTrue(settings.hasTicketSource)
        XCTAssertEqual(Settings.parsePairs(" gamma = AlphaSystem, bad, =x, change=CR "), ["gamma": "AlphaSystem", "change": "CR"])
        XCTAssertEqual(Settings.formatPairs(["b": "2", "a": "1"]), "a=1, b=2")
    }
}
