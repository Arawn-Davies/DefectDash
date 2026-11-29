import Foundation

/// Which side of the engagement a defect is waiting on.
public enum Awaiting: String, Sendable, Codable {
    case ours
    case theirs
}

/// The two option labels of the board's "Awaiting" custom field, as configured by the user.
/// Comparison is case-insensitive; an empty label never matches.
public struct AwaitingLabels: Sendable, Equatable {
    public let ours: String
    public let theirs: String

    public init(ours: String, theirs: String) {
        self.ours = ours.trimmingCharacters(in: .whitespaces)
        self.theirs = theirs.trimmingCharacters(in: .whitespaces)
    }

    public static let none = AwaitingLabels(ours: "", theirs: "")

    public func classify(_ label: String?) -> Awaiting? {
        guard let label = label?.trimmingCharacters(in: .whitespaces), !label.isEmpty else { return nil }
        if !theirs.isEmpty, label.caseInsensitiveCompare(theirs) == .orderedSame { return .theirs }
        if !ours.isEmpty, label.caseInsensitiveCompare(ours) == .orderedSame { return .ours }
        return nil
    }
}

/// Where a ticket was listed from.
public enum TicketSource: String, Sendable, Codable {
    case defect
    case support
}

public struct Defect: Sendable, Identifiable, Equatable, Codable {
    public let gid: String
    public var id: String { gid }
    public let bugNumber: Int?
    public let title: String
    public let workbenchName: String
    public let permalink: String?
    public let sourceGid: String?
    public let status: Int?            // Defect Status leading integer
    public let statusLabel: String?    // raw field value for display
    public let awaiting: Awaiting?     // nil when unset or unknown
    public let awaitingLabel: String?  // raw field value for display
    public let classification: String?
    public let sprint: String?
    public let assignee: AsanaUserRef?
    public let dueOn: Date?            // local-calendar midnight
    public let modifiedAt: Date
    public let notes: DefectNotes
    public let events: [ActivityEvent]

    // Support tickets only. All optional, so a cache written by an older build still decodes.
    /// nil means a defect from the defects section.
    public let source: TicketSource?
    public let reference: SupportReference?
    /// Raw environment value naming the customer system ("acme-staging").
    public let environment: String?
    /// Set from the named status; nil for defects, whose closed state comes from the status number.
    public let closedOnBoard: Bool?
    /// The status says the customer has replied.
    public let customerResponded: Bool?
    public let priority: String?

    public init(gid: String, bugNumber: Int?, title: String, workbenchName: String, permalink: String?, sourceGid: String?,
                status: Int?, statusLabel: String? = nil, awaiting: Awaiting?, awaitingLabel: String? = nil,
                classification: String?, sprint: String?, assignee: AsanaUserRef?, dueOn: Date?, modifiedAt: Date,
                notes: DefectNotes, events: [ActivityEvent], source: TicketSource? = nil,
                reference: SupportReference? = nil, environment: String? = nil, closedOnBoard: Bool? = nil,
                customerResponded: Bool? = nil, priority: String? = nil) {
        self.gid = gid
        self.bugNumber = bugNumber
        self.title = title
        self.workbenchName = workbenchName
        self.permalink = permalink
        self.sourceGid = sourceGid
        self.status = status
        self.statusLabel = statusLabel
        self.awaiting = awaiting
        self.awaitingLabel = awaitingLabel
        self.classification = classification
        self.sprint = sprint
        self.assignee = assignee
        self.dueOn = dueOn
        self.modifiedAt = modifiedAt
        self.notes = notes
        self.events = events
        self.source = source
        self.reference = reference
        self.environment = environment
        self.closedOnBoard = closedOnBoard
        self.customerResponded = customerResponded
        self.priority = priority
    }

    /// A support ticket. Its side comes from the named status (unknown statuses count as ours), the
    /// reference from `referenceField` or a leading "[REF] " in the name, and the environment from the
    /// first non-empty `systemFields` value. `awaitingLabel` carries the environment for display.
    public init(supportTask task: AsanaTask, stories: [AsanaStory], myGid: String, config: SupportConfig,
                calendar: Calendar = .current) {
        func field(_ name: String) -> String? {
            guard !name.isEmpty else { return nil }
            let value = task.customFields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.displayValue
            let trimmed = value?.trimmingCharacters(in: .whitespaces)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        let fromName = SupportReference.fromTaskName(task.name)
        let reference = SupportReference.parse(field(config.referenceField)) ?? fromName?.reference
        let title = fromName?.rest.trimmingCharacters(in: .whitespaces) ?? task.name
        let status = field(config.statusField)
        let environment = config.systemFields.lazy.compactMap { field($0) }.first
        let theirs = SupportConfig.contains(config.theirStatuses, status)
        self.init(
            gid: task.gid,
            bugNumber: nil,
            title: title.isEmpty ? task.name : title,
            workbenchName: task.name,
            permalink: task.permalinkUrl,
            sourceGid: nil,
            status: nil,
            statusLabel: status,
            awaiting: theirs ? .theirs : .ours,
            awaitingLabel: environment,
            classification: field(config.typeField),
            sprint: nil,
            assignee: task.assignee,
            dueOn: task.dueOn.flatMap { Defect.parseDay($0, calendar: calendar) },
            modifiedAt: task.modifiedAt,
            notes: DefectNotes.parse(task.notes ?? ""),
            events: Activity.events(from: stories, myGid: myGid, board: config.activityBoard),
            source: .support,
            reference: reference,
            environment: environment,
            closedOnBoard: SupportConfig.contains(config.closedStatuses, status),
            customerResponded: SupportConfig.contains(config.respondedStatuses, status),
            priority: field(config.priorityField)
        )
    }

    public var isSupport: Bool { source == .support }

    /// "CR-00004" for a support ticket, "BUG-210" for a defect, "—" when neither is known.
    public var displayReference: String {
        if let reference { return reference.text }
        return bugNumber.map { "BUG-\($0)" } ?? "—"
    }

    public init(task: AsanaTask, stories: [AsanaStory], sourceTitle: String?, myGid: String,
                board: BoardConfig, calendar: Calendar = .current) {
        func field(_ name: String) -> String? {
            task.customFields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.displayValue
        }
        let awaitingLabel = field(board.awaitingField)
        let awaiting = board.awaitingLabels.classify(awaitingLabel)
        if let awaitingLabel, !awaitingLabel.isEmpty, awaiting == nil {
            Defect.log("unknown \(board.awaitingField) value \"\(awaitingLabel)\" on task \(task.gid)")
        }
        let statusLabel = field(board.statusField)
        let status = Activity.parseStatusNumber(statusLabel)
        if let statusLabel, !statusLabel.isEmpty, status == nil {
            Defect.log("unknown \(board.statusField) value \"\(statusLabel)\" on task \(task.gid)")
        }
        // Any custom field whose name ends in the sprint field name (e.g. "Client - SPRINT").
        let sprintSuffix = board.sprintField.uppercased()
        let sprint = sprintSuffix.isEmpty ? nil
            : task.customFields.first { $0.name.uppercased().hasSuffix(sprintSuffix) }?.displayValue
        self.init(
            gid: task.gid,
            bugNumber: BugNumber.fromTaskName(task.name, prefix: board.bugPrefix),
            title: sourceTitle ?? task.name,
            workbenchName: task.name,
            permalink: task.permalinkUrl,
            sourceGid: task.dependents?.first?.gid,
            status: status,
            statusLabel: statusLabel,
            awaiting: awaiting,
            awaitingLabel: awaitingLabel,
            classification: field(board.classificationField),
            sprint: sprint,
            assignee: task.assignee,
            dueOn: task.dueOn.flatMap { Defect.parseDay($0, calendar: calendar) },
            modifiedAt: task.modifiedAt,
            notes: DefectNotes.parse(task.notes ?? ""),
            events: Activity.events(from: stories, myGid: myGid, board: board)
        )
    }

    /// `title`, unless it is nothing more than the ticket id (some boards name the source task "BUG-101");
    /// then the first line of the report's actual or expected result, cut to 120 characters, else the workbench name.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        let bareID = trimmed.firstMatch(of: /^\[?[A-Za-z]+-?0*\d+\]?$/) != nil
        guard bareID else { return trimmed }
        for candidate in [notes.actual, notes.expected] {
            if let text = candidate?.split(separator: "\n").first.map({ $0.trimmingCharacters(in: .whitespaces) }), !text.isEmpty {
                return text.count > 120 ? String(text.prefix(119)) + "…" : text
            }
        }
        return workbenchName
    }

    /// "yyyy-MM-dd" -> midnight in the calendar's time zone.
    static func parseDay(_ string: String, calendar: Calendar) -> Date? {
        let parts = string.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func log(_ message: String) {
        #if DEBUG
        FileHandle.standardError.write(Data("DefectDash: \(message)\n".utf8))
        #endif
    }
}
