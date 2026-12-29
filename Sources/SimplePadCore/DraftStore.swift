import CryptoKit
import Foundation

/// Unsaved text of one document.
///
/// On disk: a mark, the length of the header, the header (a property list) and then the text itself,
/// so that a large text is written straight from one copy of it.
public struct Draft: Sendable {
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

    public init(id: UUID, path: String?, baseDigest: Data?, format: TextFormat, text: NSString) {
        self.id = id
        self.path = path
        self.baseDigest = baseDigest
        self.format = format
        units = Self.copy(text)
    }

    public static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    /// A large copy is taken from the system and not from `malloc`, which keeps freed memory for later.
    private static func copy(_ text: NSString) -> Data {
        let all = NSRange(location: 0, length: text.length), size = text.length * 2
        if size >= 1 << 20, let memory = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), memory != MAP_FAILED {
            text.getCharacters(memory.assumingMemoryBound(to: unichar.self), range: all)
            return Data(bytesNoCopy: memory, count: size, deallocator: .unmap)
        }
        var units = [unichar](repeating: 0, count: text.length)
        text.getCharacters(&units, range: all)
        return units.withUnsafeBytes { Data($0) }
    }

    // MARK: - File

    private struct Header: Codable {
        var id: UUID
        var path: String?
        var baseDigest: Data?
        var format: TextFormat
        var textSize: Int
    }

    /// The format of version 1.0 before the header: one property list with everything in it.
    private struct Old: Codable {
        var id: UUID
        var path: String?
        var baseDigest: Data?
        var format: TextFormat
        var units: Data
    }

    private static let mark = Data("SimplePad draft 2\n".utf8)

    /// Replaces the file only when the new one is complete.
    func write(to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let header = try encoder.encode(Header(id: id, path: path, baseDigest: baseDigest, format: format, textSize: units.count))
        let new = url.appendingPathExtension("new")
        do {
            try (Self.mark + withUnsafeBytes(of: UInt32(header.count).littleEndian) { Data($0) } + header).write(to: new)
            let file = try FileHandle(forWritingTo: new)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: units)
            // The text must reach the disk before the new name does, or a power cut could leave neither draft.
            if fcntl(file.fileDescriptor, F_BARRIERFSYNC) == -1 { try file.synchronize() }
            guard rename(new.path(percentEncoded: false), url.path(percentEncoded: false)) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            try? FileManager.default.removeItem(at: new)
            throw error
        }
    }

    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.starts(with: Self.mark) else {
            let old = try PropertyListDecoder().decode(Old.self, from: data)
            (id, path, baseDigest, format, units) = (old.id, old.path, old.baseDigest, old.format, old.units)
            return
        }
        let start = Self.mark.count + 4
        guard data.count >= start else { throw CocoaError(.fileReadCorruptFile) }
        let size = data[Self.mark.count..<start].reversed().reduce(0) { $0 << 8 | Int($1) }
        guard data.count >= start + size else { throw CocoaError(.fileReadCorruptFile) }
        let header = try PropertyListDecoder().decode(Header.self, from: Data(data[start..<start + size]))
        guard data.count == start + size + header.textSize else { throw CocoaError(.fileReadCorruptFile) }
        (id, path, baseDigest, format) = (header.id, header.path, header.baseDigest, header.format)
        units = data[(start + size)...]
    }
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

    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func write(_ session: Session) throws {
        try makeFolder()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(session).write(to: sessionURL, options: .atomic)
    }

    private func write(_ draft: Draft) throws {
        try makeFolder()
        try draft.write(to: url(draft.id))
    }

    public func save(_ session: Session) {
        queue.async { try? self.write(session) }
    }

    /// Returns only after the session, and every write before it, is on disk.
    public func saveNow(_ session: Session) { queue.sync { try? write(session) } }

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
            let result = Result { try self.write(draft) }
            DispatchQueue.main.async {
                if case .failure(let error) = result { completion(error) } else { completion(nil) }
            }
        }
    }

    /// Returns only after the draft is on disk.
    public func saveNow(_ draft: Draft) throws { try queue.sync { try write(draft) } }

    public func remove(_ id: UUID) {
        queue.sync { try? FileManager.default.removeItem(at: url(id)) }
    }

    /// Drafts from the oldest to the newest. Unreadable files are reported and stay on disk.
    public func load() -> (drafts: [Draft], unreadable: [URL]) {
        queue.sync {
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else {
                let exists = FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
                return ([], exists ? [folder] : [])
            }
            func date(_ url: URL) -> Date {
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            }
            // A crash in the middle of a write leaves an incomplete copy next to the previous draft.
            for file in files where file.pathExtension == "new" { try? FileManager.default.removeItem(at: file) }
            var drafts: [Draft] = [], unreadable: [URL] = []
            for file in files.filter({ $0.pathExtension == "draft" }).sorted(by: { date($0) < date($1) }) {
                if let draft = try? Draft(contentsOf: file) {
                    drafts.append(draft)
                } else {
                    unreadable.append(file)
                }
            }
            return (drafts, unreadable)
        }
    }
}
