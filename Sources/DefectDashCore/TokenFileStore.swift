import Foundation

public enum TokenStoreError: Error, CustomStringConvertible {
    case io(String)
    case encoding

    public var description: String {
        switch self {
        case let .io(message): "Token file: \(message)"
        case .encoding: "Token file is not valid UTF-8"
        }
    }
}

/// The Asana token, in a file only this user can read:
/// `~/Library/Application Support/io.github.arawn-davies.defectdash/asana-pat` (directory 0700, file 0600).
///
/// Deliberately not the login Keychain. A legacy Keychain item is gated by an access list keyed on the
/// reading binary's code hash (and, since macOS 10.12, a partition list of code hashes), so every rebuild,
/// every upgrade and every second binary (the terminal UI) is a stranger that triggers an "allow access"
/// dialog with a password field, "Always Allow" only ever covers one build, and over SSH the dialog cannot
/// be shown at all and the read blocks. The Data Protection keychain, which has none of those problems,
/// needs an Apple-issued signing certificate. A 0600 file is readable by exactly the processes that could
/// already read the user's shell history, SSH keys and the `--token-file` they pass on the command line.
public struct TokenFileStore: Sendable {
    public let url: URL

    public init(url: URL = TokenFileStore.defaultURL) {
        self.url = url
    }

    public static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return support.appending(path: Settings.bundleIdentifier).appending(path: "asana-pat")
    }

    /// Creates the directory (0700) if needed and replaces the file atomically with mode 0600.
    public func save(_ secret: String) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            throw TokenStoreError.io("cannot create \(directory.path): \(error.localizedDescription)")
        }
        let temp = directory.appending(path: ".\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier)")
        guard fm.createFile(atPath: temp.path, contents: Data(secret.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw TokenStoreError.io("cannot write \(temp.path)")
        }
        guard rename(temp.path, url.path) == 0 else {
            let reason = String(cString: strerror(errno))
            try? fm.removeItem(at: temp)
            throw TokenStoreError.io("cannot replace \(url.path): \(reason)")
        }
    }

    /// nil when no token has been stored. Surrounding whitespace and a trailing newline are dropped.
    public func load() throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw TokenStoreError.io("cannot read \(url.path): \(error.localizedDescription)")
        }
        guard let text = String(data: data, encoding: .utf8) else { throw TokenStoreError.encoding }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func delete() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw TokenStoreError.io("cannot remove \(url.path): \(error.localizedDescription)")
        }
    }
}
