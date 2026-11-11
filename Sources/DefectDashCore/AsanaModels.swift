import Foundation

public struct AsanaUserRef: Codable, Sendable, Equatable {
    public let gid: String
    public let name: String?
    public init(gid: String, name: String?) {
        self.gid = gid
        self.name = name
    }
}

public struct AsanaCustomField: Codable, Sendable {
    public let name: String
    public let displayValue: String?   // display_value
    public init(name: String, displayValue: String?) {
        self.name = name
        self.displayValue = displayValue
    }
}

public struct AsanaDependentRef: Codable, Sendable {
    public let gid: String
    public init(gid: String) { self.gid = gid }
}

public struct AsanaTask: Codable, Sendable, Identifiable {
    public let gid: String
    public var id: String { gid }
    public let name: String
    public let notes: String?
    public let assignee: AsanaUserRef?
    public let dueOn: String?          // due_on "yyyy-MM-dd"
    public let modifiedAt: Date
    public let permalinkUrl: String?
    public let customFields: [AsanaCustomField]
    public let dependents: [AsanaDependentRef]?

    public init(gid: String, name: String, notes: String?, assignee: AsanaUserRef?, dueOn: String?,
                modifiedAt: Date, permalinkUrl: String?, customFields: [AsanaCustomField],
                dependents: [AsanaDependentRef]?) {
        self.gid = gid
        self.name = name
        self.notes = notes
        self.assignee = assignee
        self.dueOn = dueOn
        self.modifiedAt = modifiedAt
        self.permalinkUrl = permalinkUrl
        self.customFields = customFields
        self.dependents = dependents
    }
}

public struct AsanaEnumRef: Codable, Sendable {
    public let name: String
    public init(name: String) { self.name = name }
}

public struct AsanaCustomFieldRef: Codable, Sendable {
    public let name: String
    public init(name: String) { self.name = name }
}

public struct AsanaStory: Codable, Sendable, Identifiable {
    public let gid: String
    public var id: String { gid }
    public let createdAt: Date
    public let createdBy: AsanaUserRef?
    public let type: String            // "comment" | "system"
    public let resourceSubtype: String // "comment_added", "enum_custom_field_changed", ...
    public let text: String?
    public let customField: AsanaCustomFieldRef?
    public let newEnumValue: AsanaEnumRef?
    public let oldEnumValue: AsanaEnumRef?

    public init(gid: String, createdAt: Date, createdBy: AsanaUserRef?, type: String, resourceSubtype: String,
                text: String?, customField: AsanaCustomFieldRef? = nil, newEnumValue: AsanaEnumRef? = nil,
                oldEnumValue: AsanaEnumRef? = nil) {
        self.gid = gid
        self.createdAt = createdAt
        self.createdBy = createdBy
        self.type = type
        self.resourceSubtype = resourceSubtype
        self.text = text
        self.customField = customField
        self.newEnumValue = newEnumValue
        self.oldEnumValue = oldEnumValue
    }
}

/// A file attached to a task: form uploads, drag-and-drop files, and pictures pasted into the description
/// or a comment all appear here. `downloadUrl` is a signed, expiring link on Asana's asset host.
public struct AsanaAttachment: Codable, Sendable, Identifiable, Equatable {
    public let gid: String
    public var id: String { gid }
    public let name: String
    public let downloadUrl: String?
    public let viewUrl: String?
    public let resourceSubtype: String?   // "asana", "dropbox", "gdrive", "external", ...
    public let size: Int?

    public init(gid: String, name: String, downloadUrl: String?, viewUrl: String?, resourceSubtype: String?, size: Int?) {
        self.gid = gid
        self.name = name
        self.downloadUrl = downloadUrl
        self.viewUrl = viewUrl
        self.resourceSubtype = resourceSubtype
        self.size = size
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp"]

    /// Judged by file extension; the viewer still copes when the bytes turn out not to be an image.
    public var looksLikeImage: Bool {
        Self.imageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// One list from several tasks' attachments (a defect's own task and the report it follows up), in the
    /// order given. A task that references another task's upload gets an `external` entry with the same name
    /// and no download link; such an entry is dropped when any entry of that name is downloadable. Duplicate
    /// gids are kept once.
    public static func merged(_ lists: [[AsanaAttachment]]) -> [AsanaAttachment] {
        let all = lists.flatMap { $0 }
        let downloadableNames = Set(all.filter { $0.downloadUrl != nil }.map(\.name))
        var seen = Set<String>()
        return all.filter { attachment in
            guard seen.insert(attachment.gid).inserted else { return false }
            return attachment.downloadUrl != nil || !downloadableNames.contains(attachment.name)
        }
    }
}

public enum AsanaError: Error, Equatable {
    case unauthorized
    case rateLimited(retryAfter: Int)
    case http(Int, String)
    case transport(String)
}

// MARK: - Wire envelopes (internal)

struct AsanaNextPage: Decodable, Sendable {
    let offset: String
}

struct AsanaEnvelope<T: Decodable & Sendable>: Decodable, Sendable {
    let data: T
    let nextPage: AsanaNextPage?
}

struct AsanaErrorEnvelope: Decodable {
    struct Item: Decodable { let message: String? }
    let errors: [Item]
}

enum AsanaDecoding {
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(string) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognised date: \(string)")
        }
        return decoder
    }
}
