import Darwin
import Foundation

/// Opt-in storage for GitHub credentials on Macs running without Keychain access.
nonisolated struct RememberedConnection: Sendable {
    private let directory: URL
    private var file: URL { directory.appending(path: "github-session.json") }

    init(directory: URL = URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "PRime")
        .appending(path: "Connection")) {
        self.directory = directory
    }

    func load() throws -> Credential? {
        guard let attributes = try attributes(at: file) else { return nil }
        guard try isPrivate(directory, type: .typeDirectory),
              attributes[.type] as? FileAttributeType == .typeRegular,
              attributes[.posixPermissions] as? Int == 0o600,
              attributes[.ownerAccountID] as? UInt32 == getuid() else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try JSONDecoder().decode(Credential.self, from: Data(contentsOf: file))
    }

    func save(_ credential: Credential) throws {
        if try attributes(at: directory) == nil {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        guard try isPrivate(directory, type: .typeDirectory) else {
            throw CocoaError(.fileWriteNoPermission)
        }

        let temporary = directory.appending(path: UUID().uuidString)
        let data = try JSONEncoder().encode(credential)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary)
        if try attributes(at: file) == nil {
            try FileManager.default.moveItem(at: temporary, to: file)
        } else {
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary, options: .usingNewMetadataOnly)
        }
    }

    func clear() throws {
        guard try attributes(at: directory) != nil else { return }
        guard try isPrivate(directory, type: .typeDirectory) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        guard try attributes(at: file) != nil else { return }
        try FileManager.default.removeItem(at: file)
    }

    private func isPrivate(_ url: URL, type: FileAttributeType) throws -> Bool {
        let info = try attributes(at: url)
        return info?[.type] as? FileAttributeType == type
            && info?[.posixPermissions] as? Int == 0o700
            && info?[.ownerAccountID] as? UInt32 == getuid()
    }

    private func attributes(at url: URL) throws -> [FileAttributeKey: Any]? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }
}
