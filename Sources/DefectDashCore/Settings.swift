import Foundation

/// UserDefaults-backed settings. Every property is a computed accessor over the defaults store,
/// so the class holds no mutable state of its own. UserDefaults is thread-safe.
///
/// Nothing board-specific is defaulted here: project/section gids and the two "Awaiting" labels
/// are entered once in the Settings sheet and live only in this user's defaults.
public final class Settings: @unchecked Sendable {
    public static let shared = Settings(defaults: .standard)

    /// The app's bundle identifier, which is also its UserDefaults domain. A non-bundled process (the terminal
    /// UI) reads the same domain through `Settings.sharedDomain`.
    public static let bundleIdentifier = "io.github.arawn-davies.defectdash"
    public static let sharedDomain = Settings(defaults: UserDefaults(suiteName: bundleIdentifier) ?? .standard)

    public static let defaultRefreshMinutes = 5
    public static let refreshRange = 1...30
    public static var defaultWorktreesRoot: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appending(path: "src/wtrees", directoryHint: .isDirectory)
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private enum Key {
        static let projectGid = "dd.projectGid"
        static let sectionGid = "dd.sectionGid"
        static let worktreesRoot = "dd.worktreesRoot"
        static let matchSystems = "dd.matchSystems"
        static let refreshMinutes = "dd.refreshMinutes"
        static let hideDimmed = "dd.hideDimmed"
        static let ourSideLabel = "dd.ourSideLabel"
        static let theirSideLabel = "dd.theirSideLabel"
        static let bugPrefix = "dd.bugPrefix"
        static let statusField = "dd.statusField"
        static let awaitingField = "dd.awaitingField"
        static let classificationField = "dd.classificationField"
        static let sprintField = "dd.sprintField"
        static let closedFromStatus = "dd.closedFromStatus"
        static let retestStatus = "dd.retestStatus"
        static let relayPattern = "dd.relayPattern"
        static let terminalBundleID = "dd.terminalBundleID"
        static let supportProjectGids = "dd.supportProjectGids"
        static let supportReferenceField = "dd.supportReferenceField"
        static let supportStatusField = "dd.supportStatusField"
        static let supportSystemFields = "dd.supportSystemFields"
        static let supportTypeField = "dd.supportTypeField"
        static let supportPriorityField = "dd.supportPriorityField"
        static let supportRespondedStatuses = "dd.supportRespondedStatuses"
        static let supportTheirStatuses = "dd.supportTheirStatuses"
        static let supportClosedStatuses = "dd.supportClosedStatuses"
        static let supportSystemAliases = "dd.supportSystemAliases"
        static let supportReferenceAliases = "dd.supportReferenceAliases"
        static let supportQueueAssignees = "dd.supportQueueAssignees"
        static let boardView = "dd.boardView"
    }

    /// The support boards' vocabulary. Unset keys fall back to `SupportConfig.default`; an unset project list
    /// means no support boards.
    public var support: SupportConfig {
        get {
            let d = SupportConfig.default
            func string(_ key: String, _ fallback: String) -> String {
                let value = trimmed(defaults.string(forKey: key))
                return value.isEmpty ? fallback : value
            }
            func list(_ key: String, _ fallback: [String]) -> [String] {
                guard defaults.object(forKey: key) != nil else { return fallback }
                return Self.cleaned(defaults.stringArray(forKey: key) ?? [])
            }
            func map(_ key: String) -> [String: String] {
                (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
            }
            return SupportConfig(
                projectGids: list(Key.supportProjectGids, d.projectGids),
                referenceField: string(Key.supportReferenceField, d.referenceField),
                statusField: string(Key.supportStatusField, d.statusField),
                systemFields: list(Key.supportSystemFields, d.systemFields),
                typeField: string(Key.supportTypeField, d.typeField),
                priorityField: string(Key.supportPriorityField, d.priorityField),
                respondedStatuses: list(Key.supportRespondedStatuses, d.respondedStatuses),
                theirStatuses: list(Key.supportTheirStatuses, d.theirStatuses),
                closedStatuses: list(Key.supportClosedStatuses, d.closedStatuses),
                systemAliases: map(Key.supportSystemAliases),
                referenceAliases: map(Key.supportReferenceAliases),
                queueAssignees: list(Key.supportQueueAssignees, d.queueAssignees)
            )
        }
        set {
            defaults.set(Self.cleaned(newValue.projectGids), forKey: Key.supportProjectGids)
            defaults.set(newValue.referenceField.trimmingCharacters(in: .whitespaces), forKey: Key.supportReferenceField)
            defaults.set(newValue.statusField.trimmingCharacters(in: .whitespaces), forKey: Key.supportStatusField)
            defaults.set(Self.cleaned(newValue.systemFields), forKey: Key.supportSystemFields)
            defaults.set(newValue.typeField.trimmingCharacters(in: .whitespaces), forKey: Key.supportTypeField)
            defaults.set(newValue.priorityField.trimmingCharacters(in: .whitespaces), forKey: Key.supportPriorityField)
            defaults.set(Self.cleaned(newValue.respondedStatuses), forKey: Key.supportRespondedStatuses)
            defaults.set(Self.cleaned(newValue.theirStatuses), forKey: Key.supportTheirStatuses)
            defaults.set(Self.cleaned(newValue.closedStatuses), forKey: Key.supportClosedStatuses)
            defaults.set(newValue.systemAliases, forKey: Key.supportSystemAliases)
            defaults.set(newValue.referenceAliases, forKey: Key.supportReferenceAliases)
            defaults.set(Self.cleaned(newValue.queueAssignees), forKey: Key.supportQueueAssignees)
        }
    }

    /// Something to list: a defects section, support projects, or both.
    public var hasTicketSource: Bool { !sectionGid.isEmpty || !support.projectGids.isEmpty }

    /// Boards with a source configured.
    public var availableBoards: [BoardView] {
        BoardView.available(sectionGid: sectionGid, supportProjects: support.projectGids)
    }

    /// The board last shown, resolved against what is configured now.
    public var boardView: BoardView {
        get { BoardView.resolve(defaults.string(forKey: Key.boardView).flatMap(BoardView.init(rawValue:)), available: availableBoards) }
        set { defaults.set(newValue.rawValue, forKey: Key.boardView) }
    }

    static func cleaned(_ values: [String]) -> [String] {
        values.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// "a=B, c = D" -> ["a": "B", "c": "D"]; entries without "=" or with an empty side are dropped.
    public static func parsePairs(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for entry in text.split(separator: ",") {
            let parts = entry.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { out[parts[0]] = parts[1] }
        }
        return out
    }

    public static func formatPairs(_ pairs: [String: String]) -> String {
        pairs.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
    }

    public static let defaultTerminalBundleID = "com.apple.Terminal"

    /// Bundle identifier of the terminal app used by "Open in Terminal".
    public var terminalBundleID: String {
        get {
            let value = trimmed(defaults.string(forKey: Key.terminalBundleID))
            return value.isEmpty ? Self.defaultTerminalBundleID : value
        }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: Key.terminalBundleID) }
    }

    /// Asana project gid (informational; the section gid drives the query).
    public var projectGid: String {
        get { trimmed(defaults.string(forKey: Key.projectGid)) }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: Key.projectGid) }
    }

    /// Asana section gid whose open tasks are the defects. Empty when unused (support boards only).
    public var sectionGid: String {
        get { trimmed(defaults.string(forKey: Key.sectionGid)) }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: Key.sectionGid) }
    }

    public var worktreesRoot: URL {
        get {
            let path = trimmed(defaults.string(forKey: Key.worktreesRoot))
            guard !path.isEmpty else { return Self.defaultWorktreesRoot }
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        set { defaults.set(newValue.path, forKey: Key.worktreesRoot) }
    }

    /// Systems (top-level directories under the root) whose worktrees may match defects. Empty = all.
    public var matchSystems: [String] {
        get { defaults.stringArray(forKey: Key.matchSystems) ?? [] }
        set {
            let cleaned = newValue.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            defaults.set(cleaned, forKey: Key.matchSystems)
        }
    }

    public var refreshMinutes: Int {
        get {
            guard defaults.object(forKey: Key.refreshMinutes) != nil else { return Self.defaultRefreshMinutes }
            return clamp(defaults.integer(forKey: Key.refreshMinutes))
        }
        set { defaults.set(clamp(newValue), forKey: Key.refreshMinutes) }
    }

    public var hideDimmed: Bool {
        get { defaults.bool(forKey: Key.hideDimmed) }
        set { defaults.set(newValue, forKey: Key.hideDimmed) }
    }

    /// The "Awaiting" option that means the ball is with us.
    public var ourSideLabel: String {
        get { trimmed(defaults.string(forKey: Key.ourSideLabel)) }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: Key.ourSideLabel) }
    }

    /// The "Awaiting" option that means the ball is with the other side.
    public var theirSideLabel: String {
        get { trimmed(defaults.string(forKey: Key.theirSideLabel)) }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespaces), forKey: Key.theirSideLabel) }
    }

    public var awaitingLabels: AwaitingLabels { AwaitingLabels(ours: ourSideLabel, theirs: theirSideLabel) }

    /// The board vocabulary. Unset keys fall back to `BoardConfig.default`.
    public var board: BoardConfig {
        get {
            let d = BoardConfig.default
            func string(_ key: String, _ fallback: String) -> String {
                let value = trimmed(defaults.string(forKey: key))
                return value.isEmpty ? fallback : value
            }
            func int(_ key: String, _ fallback: Int) -> Int {
                defaults.object(forKey: key) == nil ? fallback : max(0, defaults.integer(forKey: key))
            }
            return BoardConfig(
                bugPrefix: string(Key.bugPrefix, d.bugPrefix),
                statusField: string(Key.statusField, d.statusField),
                awaitingField: string(Key.awaitingField, d.awaitingField),
                classificationField: string(Key.classificationField, d.classificationField),
                sprintField: string(Key.sprintField, d.sprintField),
                awaitingLabels: awaitingLabels,
                closedFromStatus: int(Key.closedFromStatus, d.closedFromStatus),
                retestStatus: int(Key.retestStatus, d.retestStatus),
                relayPattern: trimmed(defaults.string(forKey: Key.relayPattern))
            )
        }
        set {
            defaults.set(newValue.bugPrefix.trimmingCharacters(in: .whitespaces), forKey: Key.bugPrefix)
            defaults.set(newValue.statusField.trimmingCharacters(in: .whitespaces), forKey: Key.statusField)
            defaults.set(newValue.awaitingField.trimmingCharacters(in: .whitespaces), forKey: Key.awaitingField)
            defaults.set(newValue.classificationField.trimmingCharacters(in: .whitespaces), forKey: Key.classificationField)
            defaults.set(newValue.sprintField.trimmingCharacters(in: .whitespaces), forKey: Key.sprintField)
            defaults.set(newValue.closedFromStatus, forKey: Key.closedFromStatus)
            defaults.set(newValue.retestStatus, forKey: Key.retestStatus)
            defaults.set(newValue.relayPattern.trimmingCharacters(in: .whitespaces), forKey: Key.relayPattern)
            ourSideLabel = newValue.awaitingLabels.ours
            theirSideLabel = newValue.awaitingLabels.theirs
        }
    }

    private func clamp(_ minutes: Int) -> Int {
        min(max(minutes, Self.refreshRange.lowerBound), Self.refreshRange.upperBound)
    }

    private func trimmed(_ string: String?) -> String {
        (string ?? "").trimmingCharacters(in: .whitespaces)
    }
}
