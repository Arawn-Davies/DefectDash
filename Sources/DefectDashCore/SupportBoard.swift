import Foundation

/// Vocabulary of support boards: whole Asana projects whose open tasks are customer tickets, each carrying a
/// reference ("BUG-00003", "CR-00004"), a named status and the customer environment it was raised on.
///
/// Unlike the defects section, a ticket's number is only unique per customer, so a worktree matches a ticket
/// on reference *and* system. Nothing board-specific is defaulted here; the user's own field names, aliases
/// and project gids live in Settings.
public struct SupportConfig: Sendable, Equatable {
    /// Projects whose open tasks are listed. A task in several of them is listed once.
    public var projectGids: [String]
    /// Text field holding the reference. When empty, a leading "[REF] " in the task name is used.
    public var referenceField: String
    /// Enum field holding the named status.
    public var statusField: String
    /// Fields naming the customer environment, tried in order; the first non-empty value wins. Its leading
    /// word ("acme" in "acme-staging" or "Acme (Live)") names the worktree system, see `system(for:among:)`.
    public var systemFields: [String]
    /// Shown as the ticket's type.
    public var typeField: String
    public var priorityField: String
    /// Statuses meaning the customer has replied: the ticket needs you whatever the comment history says.
    public var respondedStatuses: [String]
    /// Statuses meaning the ball is with the customer, or the ticket is parked.
    public var theirStatuses: [String]
    public var closedStatuses: [String]
    /// Environment word -> worktree system directory, for systems not named "<word>" or "<word>System".
    public var systemAliases: [String: String]
    /// Word used in worktree names -> reference prefix ("change" -> "CR" for "change/00004-…").
    public var referenceAliases: [String: String]
    /// Assignees that stand for a triage queue rather than a person; their tickets count as unassigned.
    public var queueAssignees: [String]

    public init(projectGids: [String] = [], referenceField: String = "Reference", statusField: String = "Status",
                systemFields: [String] = ["Environment"], typeField: String = "Type", priorityField: String = "Priority",
                respondedStatuses: [String] = ["Responded"], theirStatuses: [String] = ["Waiting", "On Hold"],
                closedStatuses: [String] = ["Closed"], systemAliases: [String: String] = [:],
                referenceAliases: [String: String] = [:], queueAssignees: [String] = []) {
        self.projectGids = projectGids
        self.referenceField = referenceField
        self.statusField = statusField
        self.systemFields = systemFields
        self.typeField = typeField
        self.priorityField = priorityField
        self.respondedStatuses = respondedStatuses
        self.theirStatuses = theirStatuses
        self.closedStatuses = closedStatuses
        self.systemAliases = systemAliases
        self.referenceAliases = referenceAliases
        self.queueAssignees = queueAssignees
    }

    public static let `default` = SupportConfig()

    public var isEnabled: Bool { !projectGids.isEmpty }

    /// The board vocabulary used to read a support ticket's activity: its status field, no awaiting field,
    /// no relay parsing.
    var activityBoard: BoardConfig {
        BoardConfig(statusField: statusField, awaitingField: "", classificationField: typeField, sprintField: "")
    }

    /// Worktree system for an environment value, among the system directories that exist. nil when the value
    /// is empty or names no known system.
    public func system(for environment: String?, among systems: Set<String>) -> String? {
        guard let word = Self.leadingWord(environment) else { return nil }
        if let alias = systemAliases.first(where: { $0.key.caseInsensitiveCompare(word) == .orderedSame })?.value {
            return alias
        }
        return systems.sorted().first {
            let name = $0.lowercased()
            return name == word || name == word + "system"
        }
    }

    static func contains(_ list: [String], _ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return false }
        return list.contains { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(value) == .orderedSame }
    }

    /// "acme-staging" -> "acme", "Acme (Live)" -> "acme".
    static func leadingWord(_ value: String?) -> String? {
        guard let value, let match = value.firstMatch(of: /[A-Za-z0-9]+/) else { return nil }
        return String(match.output).lowercased()
    }
}

/// A support ticket reference: an alphabetic prefix and its digits exactly as written ("CR-00004").
/// The zero padding is significant: it keeps "bug-00006" apart from a defect "BUG-006".
public struct SupportReference: Sendable, Hashable, Codable {
    public let prefix: String   // uppercased
    public let digits: String

    public init(prefix: String, digits: String) {
        self.prefix = prefix.uppercased()
        self.digits = digits
    }

    public var text: String { "\(prefix)-\(digits)" }

    /// "CR-00004", "[CR-00004]", " cr-00004 " -> CR-00004.
    public static func parse(_ value: String?) -> SupportReference? {
        guard let value, let match = value.firstMatch(of: /^\s*\[?([A-Za-z]+)-(\d+)\]?\s*$/) else { return nil }
        return SupportReference(prefix: String(match.1), digits: String(match.2))
    }

    /// The leading "[CR-00004]" of a task name, and the rest of the name with it removed.
    public static func fromTaskName(_ name: String) -> (reference: SupportReference, rest: String)? {
        guard let match = name.firstMatch(of: /^\s*\[([A-Za-z]+)-(\d+)\]\s*/) else { return nil }
        return (SupportReference(prefix: String(match.1), digits: String(match.2)), String(name[match.range.upperBound...]))
    }

    /// The first "<word>[-_/]<digits>" in the worktree path, then its branch, whose word is one of `prefixes`
    /// (case-insensitive) or a key of `aliases`. "fix/cr-00003-bulk" -> CR-00003, "change/00004-x" with
    /// aliases ["change": "CR"] -> CR-00004.
    public static func fromWorktree(relativePath: String, branch: String?, prefixes: Set<String>,
                                    aliases: [String: String]) -> SupportReference? {
        let upperPrefixes = Set(prefixes.map { $0.uppercased() })
        for candidate in [relativePath, branch].compactMap({ $0 }) {
            for match in candidate.matches(of: /(?:^|[^A-Za-z0-9])([A-Za-z]+)[-_\/]?(\d+)(?![0-9])/) {
                let word = String(match.1)
                if let alias = aliases.first(where: { $0.key.caseInsensitiveCompare(word) == .orderedSame })?.value {
                    return SupportReference(prefix: alias, digits: String(match.2))
                }
                if upperPrefixes.contains(word.uppercased()) {
                    return SupportReference(prefix: word, digits: String(match.2))
                }
            }
        }
        return nil
    }
}

/// Joins support tickets to worktrees, and tells the defects matcher which worktrees are support work.
public struct SupportMatcher: Sendable {
    let config: SupportConfig
    let prefixes: Set<String>
    /// Shortest digit run among the tickets' references. A worktree whose support-shaped reference is at
    /// least this long is support work and never joins a defect ("fix/bug-00002" is not defect BUG-2).
    let minDigits: Int?
    /// ticket gid -> (reference, resolved system)
    let keys: [String: (SupportReference, String?)]

    public init(tickets: [Defect], config: SupportConfig, systems: Set<String>) {
        self.config = config
        let support = tickets.filter { $0.source == .support }
        var keys: [String: (SupportReference, String?)] = [:]
        for ticket in support {
            if let reference = ticket.reference {
                keys[ticket.gid] = (reference, config.system(for: ticket.environment, among: systems))
            }
        }
        self.keys = keys
        prefixes = Set(keys.values.map(\.0.prefix))
        minDigits = keys.values.map(\.0.digits.count).min()
    }

    public func reference(of worktree: Worktree) -> SupportReference? {
        guard !prefixes.isEmpty || !config.referenceAliases.isEmpty else { return nil }
        return SupportReference.fromWorktree(relativePath: worktree.relativePath, branch: worktree.branch,
                                             prefixes: prefixes, aliases: config.referenceAliases)
    }

    /// A worktree named after a support reference cannot be a defect worktree.
    public func isSupportWork(_ worktree: Worktree) -> Bool {
        guard let minDigits, let reference = reference(of: worktree) else { return false }
        return reference.digits.count >= minDigits
    }

    /// Same reference and the ticket's own system. A ticket whose system is unknown matches nothing: its
    /// number is not unique across customers.
    public func matches(_ ticket: Defect, _ worktree: Worktree) -> Bool {
        guard let (reference, system) = keys[ticket.gid], let system, worktree.system == system else { return false }
        return self.reference(of: worktree) == reference
    }

    public func matchesAny(_ worktree: Worktree) -> Bool {
        guard let reference = reference(of: worktree) else { return false }
        return keys.values.contains { $0.0 == reference && $0.1 == worktree.system }
    }
}
