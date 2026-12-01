import Foundation

/// A model choice or a reply in a DeepSeek Harness conversation, with the
/// route it used.
nonisolated struct DeepSeekRouteEvent: Equatable, Codable, Sendable {
    var route: String
    var time: Date
    /// A reply, which spends balance; otherwise a model was chosen.
    var reply: Bool
}

/// DSH's conversation logs (docs/usage-sources.md「4.4 调度」): each
/// conversation appends zstd frames of JSON lines to its
/// `session.v4.jsonl.zstd`. Only model choices and replies are read, and each
/// log only from where the last read ended.
final class DeepSeekSessionLogs {
    static let fileName = "session.v4.jsonl.zstd"

    private var offsets: [String: UInt64] = [:]

    /// Marks every log as read to its end.
    /// - Returns: the logs written after `date`, newest first.
    func markAllRead(writtenAfter date: Date) -> [String] {
        var recent: [(path: String, modified: Date)] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = FileManager.default.enumerator(at: DeepSeekProvider.sessionsFolder, includingPropertiesForKeys: keys,
                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let url = files?.nextObject() as? URL {
            guard url.lastPathComponent == Self.fileName, let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            offsets[url.path] = UInt64(values.fileSize ?? 0)
            if let modified = values.contentModificationDate, modified > date { recent.append((url.path, modified)) }
        }
        return recent.sorted { $0.modified > $1.modified }.map(\.path)
    }

    /// The events in what `path` appended since its last read. A frame still
    /// being written waits for the next call.
    func appended(_ path: String) -> [DeepSeekRouteEvent] {
        guard let file = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return [] }
        var offset = offsets[path] ?? 0
        if size < offset { offset = 0 }
        guard size > offset, (try? file.seek(toOffset: offset)) != nil,
              let data = try? file.readToEnd() else { return [] }
        var scanner = Scanner()
        guard let used = Zstd.decodeFrames(data, into: { scanner.consume($0) }) else {
            // Not a log this reader understands: skip what is there.
            offsets[path] = size
            return []
        }
        offsets[path] = offset + UInt64(used)
        return scanner.finish()
    }

    /// Every event in whole logs, for the latest one at launch.
    @concurrent nonisolated static func events(in paths: [String]) async -> [DeepSeekRouteEvent] {
        var events: [DeepSeekRouteEvent] = []
        for path in paths {
            guard let data = FileManager.default.contents(atPath: path) else { continue }
            var scanner = Scanner()
            _ = Zstd.decodeFrames(data, into: { scanner.consume($0) })
            events += scanner.finish()
        }
        return events
    }

    // MARK: - Lines

    /// Picks the event lines out of decoded text that arrives in pieces,
    /// keeping only lines that start like one.
    private nonisolated struct Scanner {
        private static let selection = Array(#"{"type":"model/selection","#.utf8)
        private static let reply = Array(#"{"type":"assistant/message","#.utf8)
        private static let prefixLength = max(selection.count, reply.count)

        private var line: [UInt8] = []
        private var skipping = false
        private var events: [DeepSeekRouteEvent] = []

        mutating func consume(_ chunk: UnsafeRawBufferPointer) {
            guard let base = chunk.baseAddress else { return }
            var start = 0
            while start < chunk.count {
                let rest = chunk.count - start
                if let newline = memchr(base + start, 0x0A, rest) {
                    let end = base.distance(to: UnsafeRawPointer(newline))
                    append(UnsafeRawBufferPointer(start: base + start, count: end - start))
                    endLine()
                    start = end + 1
                } else {
                    append(UnsafeRawBufferPointer(start: base + start, count: rest))
                    start = chunk.count
                }
            }
        }

        mutating func finish() -> [DeepSeekRouteEvent] {
            endLine()
            return events
        }

        private mutating func append(_ bytes: UnsafeRawBufferPointer) {
            guard !skipping, !bytes.isEmpty else { return }
            line.append(contentsOf: bytes)
            if line.count >= Self.prefixLength, !line.starts(with: Self.selection), !line.starts(with: Self.reply) {
                skipping = true
                line.removeAll(keepingCapacity: true)
            }
        }

        private mutating func endLine() {
            if !skipping, let event = Self.event(in: line) { events.append(event) }
            line.removeAll(keepingCapacity: true)
            skipping = false
        }

        /// `{"type":"model/selection","seq":3,"time":…,"data":{"provider":"…",…}}`, or
        /// `{"type":"assistant/message",…,"time":…,"data":{…,"message":{…,"source":{"kind":"…","provider":"…",…}}}}`.
        private static func event(in line: [UInt8]) -> DeepSeekRouteEvent? {
            let reply: Bool
            if line.starts(with: selection) { reply = false } else if line.starts(with: Self.reply) { reply = true } else { return nil }
            guard let time = number(after: #""time":"#, in: line) else { return nil }
            let route = reply ? string(after: #""source":{"kind":""#, skipping: #"","provider":""#, in: line, last: true)
                              : string(after: #""data":{"provider":""#, in: line, last: false)
            guard let route, !route.isEmpty else { return nil }
            return DeepSeekRouteEvent(route: route, time: Date(timeIntervalSince1970: time / 1000), reply: reply)
        }

        private static func number(after marker: String, in line: [UInt8]) -> Double? {
            guard let start = find(marker, in: line, from: 0, last: false) else { return nil }
            let digits = line[start...].prefix { (0x30...0x39).contains($0) }
            return Double(String(decoding: digits, as: UTF8.self))
        }

        /// The JSON string after `marker`; with `skipping`, after the string
        /// that follows the marker and then `skipping`.
        private static func string(after marker: String, skipping: String? = nil, in line: [UInt8], last: Bool) -> String? {
            guard var start = find(marker, in: line, from: 0, last: last) else { return nil }
            if let skipping {
                guard let quote = line[start...].firstIndex(of: 0x22) else { return nil }
                let next = Array(skipping.utf8)
                guard line[quote...].starts(with: next) else { return nil }
                start = quote + next.count
            }
            guard let end = line[start...].firstIndex(of: 0x22) else { return nil }
            return String(decoding: line[start..<end], as: UTF8.self)
        }

        /// The index just past the first, or last, occurrence of `marker`.
        private static func find(_ marker: String, in line: [UInt8], from: Int, last: Bool) -> Int? {
            let needle = Array(marker.utf8)
            var found: Int?
            line.withUnsafeBytes { haystack in
                guard let base = haystack.baseAddress else { return }
                var position = from
                while position < haystack.count,
                      let hit = memmem(base + position, haystack.count - position, needle, needle.count) {
                    found = base.distance(to: UnsafeRawPointer(hit)) + needle.count
                    guard last else { return }
                    position = found!
                }
            }
            return found
        }
    }
}

/// Zstandard frames that do not declare their decoded size.
nonisolated enum Zstd {
    /// Decodes the complete frames at the start of `data`, handing the
    /// output over in pieces; a frame cut short ends it.
    /// - Returns: the bytes those frames take, or nil when `data` does not
    ///   start with a frame or a frame is corrupt.
    static func decodeFrames(_ data: Data, into output: (UnsafeRawBufferPointer) -> Void) -> Int? {
        data.withUnsafeBytes { source -> Int? in
            guard let base = source.baseAddress else { return 0 }
            var complete = 0
            while complete < source.count {
                let size = ZSTD_findFrameCompressedSize(base + complete, source.count - complete)
                guard ZSTD_isError(size) == 0 else { break }
                complete += size
            }
            if complete == 0 {
                // A frame being written starts with the magic number.
                let magic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]
                return source.prefix(4).elementsEqual(magic.prefix(min(4, source.count))) ? 0 : nil
            }
            guard let context = ZSTD_createDCtx() else { return nil }
            defer { ZSTD_freeDCtx(context) }
            var buffer = [UInt8](repeating: 0, count: 256 * 1024)
            var input = ZSTD_inBuffer(src: base, size: complete, pos: 0)
            var flushing = true
            while input.pos < input.size || flushing {
                let consumed = input.pos
                let produced = buffer.withUnsafeMutableBytes { destination -> Int? in
                    var out = ZSTD_outBuffer(dst: destination.baseAddress, size: destination.count, pos: 0)
                    let result = ZSTD_decompressStream(context, &out, &input)
                    guard ZSTD_isError(result) == 0 else { return nil }
                    output(UnsafeRawBufferPointer(start: destination.baseAddress, count: out.pos))
                    return out.pos
                }
                guard let produced else { return nil }
                if produced == 0, input.pos == consumed { break }
                // A full buffer may hold back more output for the same input.
                flushing = produced == buffer.count
            }
            return complete
        }
    }
}
