import Foundation

public struct ConnectedFolders: Sendable {
    public let roots: [URL]
    public let userAlias: String

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                alias: String? = ProcessInfo.processInfo.environment["GEMINIRIDER_USER_ALIAS"]) throws {
        let config = home.appending(path: "Library/Application Support/com.google.GeminiMacOS/account_config")
        let active = try alias ?? Self.activeAlias(Data(contentsOf: config))
        guard !active.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        userAlias = active
        let plist = home.appending(path: "Library/Preferences/com.google.GeminiMacOS.plist")
        let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
        let key = active + "_connected_folders_bookmarks"
        let bookmarks = (values as? [String: Any])?[key] as? [String: Data] ?? [:]
        roots = bookmarks.values.compactMap { bookmark in
            guard let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path,
                  path.hasPrefix("/"), let directory = Self.canonical(path), directory.path != "/"
            else { return nil }
            return directory
        }
    }

    private static func canonical(_ path: String) -> URL? {
        guard !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        var directory: ObjCBool = false
        let path = String(cString: resolved)
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory),
              directory.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public func root(for project: URL) -> URL? {
        guard project.isFileURL, let target = Self.canonical(project.path) else { return nil }
        return roots.filter { target.pathComponents.starts(with: $0.pathComponents) }
            .max { $0.pathComponents.count < $1.pathComponents.count }
    }

    static func activeAlias(_ data: Data) throws -> String {
        let invalid = CocoaError(.fileReadCorruptFile)
        var bytes = data[...]
        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard let byte = bytes.popFirst(), shift < 63 || byte <= 1 else { throw invalid }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            throw invalid
        }

        var alias: String?
        while !bytes.isEmpty {
            let tag = try varint()
            guard tag >= 8, tag <= UInt32.max, tag >> 3 != 4 || tag == 34 else { throw invalid }
            let count: Int
            switch tag & 7 {
            case 0: _ = try varint(); continue
            case 1: count = 8
            case 2:
                guard let length = Int(exactly: try varint()) else { throw invalid }
                count = length
            case 5: count = 4
            default: throw invalid
            }
            guard count <= bytes.count else { throw invalid }
            if tag == 34 { alias = String(data: bytes.prefix(count), encoding: .utf8) }
            bytes = bytes.dropFirst(count)
        }
        guard let alias, !alias.isEmpty else { throw invalid }
        return alias
    }
}
