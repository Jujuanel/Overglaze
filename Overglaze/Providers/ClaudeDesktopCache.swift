import CryptoKit
import Darwin
import Foundation
import os

/// Reads the `/usage` responses Claude Desktop keeps in its Chromium HTTP
/// cache (docs/usage-sources.md「3.2 定位条目」「3.3 读取条目」). Every
/// check `stat`s the candidate entries; they are read again only when one
/// of them changed.
nonisolated final class ClaudeDesktopCache: @unchecked Sendable {
    enum Result: Equatable, Sendable {
        /// The cached response with the newest `date`.
        case reading(UsageSnapshot)
        /// Claude Desktop has not fetched usage yet.
        case none
        /// Claude Desktop fetched usage that no cache entry holds in a form
        /// Overglaze reads: the way it caches responses has changed.
        case unreadable
    }

    private struct Fingerprint: Equatable {
        var seconds: Int
        var nanoseconds: Int
        var size: off_t
    }

    private struct Candidate {
        var organization: String
        var key: String
        var path: String
    }

    private struct Entry {
        var organization: String
        var snapshot: UsageSnapshot
    }

    /// Claude Desktop's own record of its last usage fetch, the last sample
    /// in `plan-usage-history.json`. The response it got is cached too.
    private struct Fetch: Equatable {
        var organization: String
        var date: Date
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path
    private static let supportDirectory = home + "/Library/Application Support/Claude"
    private static let cacheDirectory = supportDirectory + "/Cache/Cache_Data"
    private static let historyPath = supportDirectory + "/plan-usage-history.json"
    private static let sessionsDirectory = supportDirectory + "/claude-code-sessions"

    private static let queries = ["?via=plan", "", "?skip_spend=1", "?cedar_ember=1&skip_spend=1"]
    /// The cached response's `date` comes from the server and the fetch's
    /// time from this Mac, so they are compared with this much slack.
    private static let fetchSlack: TimeInterval = 120

    private static let entryMagic: UInt64 = 0xfcfb_6d1b_a772_5c30
    private static let zstdMagic: [UInt8] = [0x28, 0xb5, 0x2f, 0xfd]
    private static let headerBytes = 24
    private static let maxEntryBytes = 512 * 1024
    private static let maxBodyBytes = 512 * 1024

    private static let log = Logger(subsystem: "dev.jujuanel.overglaze", category: "claude-cache")

    private let lock = NSLock()
    /// The history file, the sessions folder and each account folder in it.
    private var sourcePaths: [String] = []
    private var sourceFingerprints: [Fingerprint?]?
    private var lastFetch: Fetch?
    private var organizations: [String] = []
    private var candidates: [Candidate] = []
    private var entryFingerprints: [String: Fingerprint]?
    private var entries: [Entry] = []
    private var unreadableCount = 0
    private var reportedProblem: String?

    func read() -> Result {
        lock.withLock {
            loadSources()
            let found = statCandidates()
            if found != entryFingerprints {
                entryFingerprints = found
                entries = candidates.filter { found[$0.path] != nil }.compactMap(Self.entry)
                unreadableCount = found.count - entries.count
            }
            let (result, problem) = evaluate()
            if problem != reportedProblem {
                reportedProblem = problem
                if let problem { Self.log.error("\(problem, privacy: .public)") }
            }
            return result
        }
    }

    /// The newest reading, unless Claude Desktop's last fetch is missing from
    /// the cache or no candidate entry can be read.
    private func evaluate() -> (Result, problem: String?) {
        if let lastFetch {
            let held = entries.filter { $0.organization == lastFetch.organization }.map(\.snapshot.fetchedAt).max()
            if held.map({ $0 < lastFetch.date.addingTimeInterval(-Self.fetchSlack) }) ?? true {
                return (.unreadable, "Claude Desktop fetched usage at \(lastFetch.date.formatted(.iso8601)), "
                        + "but the newest readable entry for that organization is "
                        + "\(held.map { $0.formatted(.iso8601) } ?? "none"); "
                        + "\(entryFingerprints?.count ?? 0) candidate files exist, \(unreadableCount) unreadable")
            }
        }
        guard let newest = entries.max(by: { $0.snapshot.fetchedAt < $1.snapshot.fetchedAt }) else {
            guard unreadableCount == 0 else {
                return (.unreadable, "none of the \(unreadableCount) candidate cache files can be read")
            }
            return (.none, nil)
        }
        return (.reading(newest.snapshot), nil)
    }

    private func statCandidates() -> [String: Fingerprint] {
        var found: [String: Fingerprint] = [:]
        for candidate in candidates {
            found[candidate.path] = Self.fingerprint(candidate.path)
        }
        return found
    }

    // MARK: - Locating entries

    /// Collects `orgUuid` candidates and Claude Desktop's last fetch, again
    /// only when the history file or a sessions folder changed. Claude Desktop
    /// creates `claude-code-sessions/<account>/<org>/` the moment an account
    /// or organization is signed in, before it fetches that organization's
    /// usage, so a switch adds the new organization in time.
    private func loadSources() {
        guard sourcePaths.map(Self.fingerprint) != sourceFingerprints else { return }

        var found: [String] = []
        func add(_ value: String) {
            guard UUID(uuidString: value) != nil, !found.contains(value) else { return }
            found.append(value)
        }

        // Each folder is fingerprinted before it is listed, so a change made
        // while listing shows up on the next check.
        var paths = [Self.historyPath, Self.sessionsDirectory]
        var fingerprints = paths.map(Self.fingerprint)
        for account in Self.uuidNames(in: Self.sessionsDirectory) {
            let directory = Self.sessionsDirectory + "/" + account
            paths.append(directory)
            fingerprints.append(Self.fingerprint(directory))
            Self.uuidNames(in: directory).forEach(add)
        }
        sourcePaths = paths
        sourceFingerprints = fingerprints

        lastFetch = nil
        let samples = Self.jsonObject(at: Self.historyPath)?["samples"] as? [[String: Any]] ?? []
        for sample in samples {
            if let organization = sample["org"] as? String { add(organization) }
        }
        if let sample = samples.last, let organization = sample["org"] as? String,
           let milliseconds = sample["t"] as? Double {
            lastFetch = Fetch(organization: organization, date: Date(timeIntervalSince1970: milliseconds / 1000))
        }

        if found != organizations {
            organizations = found
            candidates = found.flatMap { organization in
                Self.queries.map { query in
                    let key = "1/0/https://claude.ai/api/organizations/\(organization)/usage\(query)"
                    return Candidate(organization: organization, key: key,
                                     path: Self.cacheDirectory + "/" + Self.filename(forKey: key))
                }
            }
        }
    }

    /// Chromium Simple Cache: the first 8 bytes of SHA-1(key) as a
    /// little-endian UInt64 in hex, then `_0`.
    static func filename(forKey key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(key.utf8))
        let hash = digest.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        return String(format: "%016llx_0", UInt64(littleEndian: hash))
    }

    // MARK: - Reading an entry

    /// Any failure means the entry does not exist.
    private static func entry(_ candidate: Candidate) -> Entry? {
        guard let file = readFile(candidate.path),
              key(in: file.bytes) == candidate.key else { return nil }
        let body = file.bytes[(headerBytes + candidate.key.utf8.count)...]
        guard body.starts(with: zstdMagic),
              let (json, frameSize) = decompress(body),
              let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        let pools = ClaudeProvider.pools(from: object)
        guard !pools.isEmpty else { return nil }
        let headers = body[(body.startIndex + frameSize)...]
        let snapshot = UsageSnapshot(pools: pools, fetchedAt: responseDate(in: headers) ?? file.modified,
                                     account: UsageSnapshot.accountID(candidate.organization))
        return Entry(organization: candidate.organization, snapshot: snapshot)
    }

    /// The key after the 24-byte header: magic (UInt64), version (UInt32),
    /// key length (UInt32), key hash (UInt32), padding.
    private static func key(in bytes: [UInt8]) -> String? {
        guard bytes.count >= headerBytes, load(UInt64.self, bytes, at: 0) == entryMagic else { return nil }
        let length = Int(load(UInt32.self, bytes, at: 12))
        guard length > 0, headerBytes + length <= bytes.count else { return nil }
        return String(bytes: bytes[headerBytes..<(headerBytes + length)], encoding: .utf8)
    }

    /// The decompressed body and the compressed frame's length.
    private static func decompress(_ frame: ArraySlice<UInt8>) -> (Data, Int)? {
        frame.withUnsafeBytes { source -> (Data, Int)? in
            let frameSize = ZSTD_findFrameCompressedSize(source.baseAddress, source.count)
            guard ZSTD_isError(frameSize) == 0 else { return nil }
            let declared = ZSTD_getFrameContentSize(source.baseAddress, frameSize)
            guard declared != ZSTD_CONTENTSIZE_ERROR else { return nil }
            let capacity = declared == ZSTD_CONTENTSIZE_UNKNOWN ? maxBodyBytes : Int(min(declared, UInt64(maxBodyBytes + 1)))
            guard capacity <= maxBodyBytes else { return nil }
            var output = Data(count: capacity)
            let written = output.withUnsafeMutableBytes { destination in
                ZSTD_decompress(destination.baseAddress, capacity, source.baseAddress, frameSize)
            }
            guard ZSTD_isError(written) == 0 else { return nil }
            return (output.prefix(written), frameSize)
        }
    }

    /// The response's `date:` header, which follows the body.
    private static func responseDate(in headers: ArraySlice<UInt8>) -> Date? {
        let name = Array("\0date:".utf8)
        guard let start = firstIndex(of: name, in: headers) else { return nil }
        let value = headers[(start + name.count)...]
        let end = value.firstIndex(of: 0) ?? value.endIndex
        guard let text = String(bytes: value[..<end], encoding: .utf8) else { return nil }
        return HTTPDate.parse(text)
    }

    // MARK: - Files

    /// A file's or a folder's modification time and size.
    private static func fingerprint(_ path: String) -> Fingerprint? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Fingerprint(seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec, size: info.st_size)
    }

    /// Reads with plain `read`, never `mmap`: Chromium rewrites and truncates
    /// entries in place. A file larger than `maxEntryBytes` is not read.
    private static func readFile(_ path: String) -> (bytes: [UInt8], modified: Date)? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= maxEntryBytes else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        var filled = 0
        while filled < bytes.count {
            let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + filled, $0.count - filled) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            filled += count
        }
        let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                            + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        return (Array(bytes.prefix(filled)), modified)
    }

    private static func uuidNames(in directory: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return names.filter { UUID(uuidString: $0) != nil }.sorted()
    }

    private static func jsonObject(at path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func load<T: FixedWidthInteger>(_: T.Type, _ bytes: [UInt8], at offset: Int) -> T {
        bytes.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }

    private static func firstIndex(of needle: [UInt8], in haystack: ArraySlice<UInt8>) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        return (haystack.startIndex...(haystack.endIndex - needle.count)).first {
            haystack[$0..<($0 + needle.count)].elementsEqual(needle)
        }
    }
}
