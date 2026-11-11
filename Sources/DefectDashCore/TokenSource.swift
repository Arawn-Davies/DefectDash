import Foundation

/// Where the Asana token comes from. An explicit source wins: a `--token-file` first, then `ASANA_PAT` in the
/// environment; the Keychain is consulted only when neither is given. Reading the Keychain can put up an
/// access prompt for a binary the item does not yet trust (every fresh build has a new code hash), and over
/// SSH that prompt cannot be shown at all, so a user who named a source must never be routed through it.
/// Keychain failures (locked keychain, denied prompt) yield nil rather than throwing.
public enum TokenSource {
    public static let environmentKey = "ASANA_PAT"

    public static func resolve(keychain: () throws -> String?, environment: [String: String], tokenFile: String?) throws -> String? {
        if let tokenFile {
            let path = (tokenFile as NSString).expandingTildeInPath
            let contents = try String(contentsOfFile: path, encoding: .utf8)
            return nonEmpty(contents)
        }
        if let token = nonEmpty(environment[environmentKey]) { return token }
        if let stored = try? keychain(), let token = nonEmpty(stored) { return token }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
