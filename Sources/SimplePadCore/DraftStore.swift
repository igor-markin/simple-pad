import CryptoKit
import Foundation

/// Unsaved text of one document.
public struct Draft: Codable, Sendable {
    public var id: UUID
    /// Path of the file on disk; nil for a document that was never saved.
    public var path: String?
    /// Digest of the file the edits are based on, to notice changes by other programs.
    public var baseDigest: Data?
    public var format: TextFormat
    /// UTF-16 units, so that any text survives, even a broken surrogate pair.
    private var units: Data

    public var text: String {
        units.withUnsafeBytes { bytes in
            NSString(bytes: bytes.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, length: bytes.count,
                     encoding: String.Encoding.utf16LittleEndian.rawValue)! as String
        }
    }

    public init(id: UUID, path: String?, baseDigest: Data?, format: TextFormat, text: [UInt16]) {
        self.id = id
        self.path = path
        self.baseDigest = baseDigest
        self.format = format
        units = text.withUnsafeBytes { Data($0) }
    }

    public static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
}

/// Files that were open, in the order of the list.
public struct Session: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        public var id: UUID
        /// nil for a document that was never saved: it lives only in its draft.
        public var path: String?
        public init(id: UUID, path: String?) {
            self.id = id
            self.path = path
        }
    }

    public var files: [File]
    public var selected: UUID?
    public init(files: [File] = [], selected: UUID? = nil) {
        self.files = files
        self.selected = selected
    }
}

/// Keeps one file per draft. Writes and removals run in order on one queue, and every write
/// replaces the file atomically, so a crash leaves either the old draft or the new one.
public final class DraftStore: Sendable {
    public let folder: URL
    private let queue = DispatchQueue(label: "SimplePad.drafts", qos: .utility)

    public init(folder: URL) { self.folder = folder }

    private func url(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).draft") }

    private var sessionURL: URL { folder.appending(path: "session.plist") }

    private func write(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    public func save(_ session: Session) {
        queue.async { try? self.write(session, to: self.sessionURL) }
    }

    /// Returns only after the session, and every write before it, is on disk.
    public func saveNow(_ session: Session) { queue.sync { try? write(session, to: sessionURL) } }

    /// An unreadable session is only a lost list of files; drafts do not depend on it.
    public func loadSession() -> Session {
        queue.sync {
            guard let data = try? Data(contentsOf: sessionURL) else { return Session() }
            return (try? PropertyListDecoder().decode(Session.self, from: data)) ?? Session()
        }
    }

    /// Writes in the background. The completion gets the error, if any, on the main queue.
    public func save(_ draft: Draft, completion: @escaping @MainActor @Sendable ((any Error)?) -> Void) {
        queue.async {
            let result = Result { try self.write(draft, to: self.url(draft.id)) }
            DispatchQueue.main.async {
                if case .failure(let error) = result { completion(error) } else { completion(nil) }
            }
        }
    }

    /// Returns only after the draft is on disk.
    public func saveNow(_ draft: Draft) throws { try queue.sync { try write(draft, to: url(draft.id)) } }

    public func remove(_ id: UUID) {
        queue.sync { try? FileManager.default.removeItem(at: url(id)) }
    }

    /// Drafts from the oldest to the newest. Unreadable files are reported and stay on disk.
    public func load() -> (drafts: [Draft], unreadable: [URL]) {
        queue.sync {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            func date(_ url: URL) -> Date {
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            }
            var drafts: [Draft] = [], unreadable: [URL] = []
            for file in files.filter({ $0.pathExtension == "draft" }).sorted(by: { date($0) < date($1) }) {
                if let data = try? Data(contentsOf: file), let draft = try? PropertyListDecoder().decode(Draft.self, from: data) {
                    drafts.append(draft)
                } else {
                    unreadable.append(file)
                }
            }
            return (drafts, unreadable)
        }
    }
}
