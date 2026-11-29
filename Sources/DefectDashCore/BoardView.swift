import Foundation

/// Which list is on screen. The defects section and the support boards are separate lists: one refresh loads
/// both, and the user switches between them rather than seeing them mixed.
public enum BoardView: String, CaseIterable, Sendable, Codable {
    case defects
    case support

    public var title: String {
        switch self {
        case .defects: "Defects"
        case .support: "Support"
        }
    }

    /// Plural noun for counts ("12 tickets shown").
    public var noun: String {
        switch self {
        case .defects: "defects"
        case .support: "tickets"
        }
    }

    public func contains(_ item: WorkItem) -> Bool {
        item.defect.isSupport == (self == .support)
    }

    public func items(_ items: [WorkItem]) -> [WorkItem] {
        items.filter(contains)
    }

    /// The boards that have a source configured, in display order.
    public static func available(sectionGid: String, supportProjects: [String]) -> [BoardView] {
        var out: [BoardView] = []
        if !sectionGid.trimmingCharacters(in: .whitespaces).isEmpty { out.append(.defects) }
        if !supportProjects.isEmpty { out.append(.support) }
        return out
    }

    /// `preferred` when it is available, else the first available board, else defects.
    public static func resolve(_ preferred: BoardView?, available: [BoardView]) -> BoardView {
        if let preferred, available.contains(preferred) { return preferred }
        return available.first ?? .defects
    }

    /// The next available board after this one, wrapping; itself when it is the only one.
    public func next(in available: [BoardView]) -> BoardView {
        guard let index = available.firstIndex(of: self), available.count > 1 else { return available.first ?? self }
        return available[(index + 1) % available.count]
    }
}
