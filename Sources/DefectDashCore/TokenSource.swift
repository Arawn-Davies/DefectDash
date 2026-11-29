import Foundation

/// Where the Asana token comes from. An explicit source wins: a `--token-file` first, then `ASANA_PAT` in the
/// environment; the stored token (`TokenFileStore`) is consulted only when neither is given, so a user who
/// named a source is never routed through it. Store failures yield nil rather than throwing.
public enum TokenSource {
    public static let environmentKey = "ASANA_PAT"

    public static func resolve(stored: () throws -> String?, environment: [String: String], tokenFile: String?) throws -> String? {
        if let tokenFile {
            let path = (tokenFile as NSString).expandingTildeInPath
            let contents = try String(contentsOfFile: path, encoding: .utf8)
            return nonEmpty(contents)
        }
        if let token = nonEmpty(environment[environmentKey]) { return token }
        if let value = try? stored(), let token = nonEmpty(value) { return token }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
