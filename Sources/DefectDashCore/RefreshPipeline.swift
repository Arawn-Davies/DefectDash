import Foundation

public struct RefreshResult: Sendable {
    public let items: [WorkItem]
    public let otherWorktrees: [Worktree]
    public let me: AsanaUserRef
    public let timings: [(phase: String, seconds: TimeInterval)]

    public init(items: [WorkItem], otherWorktrees: [Worktree], me: AsanaUserRef,
                timings: [(phase: String, seconds: TimeInterval)]) {
        self.items = items
        self.otherWorktrees = otherWorktrees
        self.me = me
        self.timings = timings
    }
}

/// One full refresh: Asana → defects → worktrees → ranking. Shared by the macOS app and the terminal UI.
public struct RefreshPipeline: Sendable {
    public typealias APIFactory = @Sendable (_ token: String) -> any AsanaAPI

    private let api: APIFactory
    private let git: GitRunning
    private let calendar: Calendar
    private let maxConcurrent: Int

    public init(api: @escaping APIFactory = { AsanaClient(pat: $0) }, git: GitRunning = ProcessGitRunner(),
                calendar: Calendar = .current, maxConcurrent: Int = 8) {
        self.api = api
        self.git = git
        self.calendar = calendar
        self.maxConcurrent = maxConcurrent
    }

    /// `sectionGid` may be empty when only support boards are configured. A task listed by the defects section
    /// and a support project, or by several support projects, appears once (defects section first).
    public func run(token: String, sectionGid: String, worktreesRoot: URL, matchSystems: Set<String>,
                    board: BoardConfig, support: SupportConfig = .default) async throws -> RefreshResult {
        var timings: [(phase: String, seconds: TimeInterval)] = []
        var mark = Date()
        func lap(_ phase: String) {
            timings.append((phase, Date().timeIntervalSince(mark)))
            mark = Date()
        }

        let client = api(token)
        let me = try await client.me()
        let tasks = sectionGid.isEmpty ? [] : try await client.openTasks(inSection: sectionGid)
        let projectTasks = try await Concurrent.map(support.projectGids, limit: maxConcurrent) {
            try await client.openTasks(inProject: $0)
        }
        var seen = Set(tasks.map(\.gid))
        let supportTasks = projectTasks.flatMap { $0 }.filter { seen.insert($0.gid).inserted }

        let calendar = self.calendar
        let defects = try await Concurrent.map(tasks, limit: maxConcurrent) { task -> Defect in
            async let stories = client.stories(forTask: task.gid)
            var sourceTitle: String? = nil
            if let source = task.dependents?.first?.gid {
                sourceTitle = try? await client.taskName(gid: source)
            }
            return Defect(task: task, stories: try await stories, sourceTitle: sourceTitle, myGid: me.gid,
                          board: board, calendar: calendar)
        }
        let tickets = try await Concurrent.map(supportTasks, limit: maxConcurrent) { task -> Defect in
            Defect(supportTask: task, stories: try await client.stories(forTask: task.gid), myGid: me.gid,
                   config: support, calendar: calendar)
        }
        let all = defects + tickets
        lap("asana")

        let scanner = WorktreeScanner(git: git, maxConcurrent: maxConcurrent, bugPrefix: board.bugPrefix)
        let hosts = await scanner.scanHosts(root: worktreesRoot)
        lap("git hosts (\(hosts.count))")
        let matcher = SupportMatcher(tickets: all, config: support, systems: Set(hosts.map(\.system)))
        let worktrees = await scanner.enrich(hosts) { wt in
            (wt.bugNumber != nil && (matchSystems.isEmpty || matchSystems.contains(wt.system)) && !matcher.isSupportWork(wt))
                || matcher.matchesAny(wt) || wt.host.dirty || (wt.host.ahead ?? 0) > 0
        }
        lap("git submodules (\(worktrees.filter { !$0.submodules.isEmpty }.count) worktrees)")

        let context = RankingContext(myGid: me.gid, matchSystems: matchSystems, board: board, support: support,
                                     calendar: calendar)
        let ranked = Ranking.rank(defects: all, worktrees: worktrees, context: context)
        let matched = Set(ranked.flatMap { $0.worktrees.map(\.id) })
        return RefreshResult(items: ranked, otherWorktrees: Ranking.otherWorktrees(worktrees, matched: matched),
                             me: me, timings: timings)
    }
}
