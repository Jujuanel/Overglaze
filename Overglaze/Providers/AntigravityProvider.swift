import Darwin
import Foundation

/// Reads Antigravity quota from the running app's local service
/// (docs/usage-sources.md「五、Antigravity」): its `language_server` child
/// process, which listens on 127.0.0.1 and answers Connect RPCs guarded by
/// the CSRF token in its `ANTIGRAVITY_SERVER_CSRF_TOKEN` environment
/// variable. The service gets the quota from Google.
nonisolated struct AntigravityProvider: Sendable {
    static let geminiPoolID = "gemini"

    private struct Service: Equatable { var pid: pid_t; var port: Int; var csrfToken: String }

    /// Last service port that answered, tried first next time.
    nonisolated(unsafe) private static var service: Service?
    private static let serviceLock = NSLock()

    /// `app` is the running Antigravity app's process ID. Runs off the main
    /// actor: it reads process information and waits on the network.
    @concurrent func fetch(app: pid_t) async -> ProviderStatus {
        for candidate in Self.services(of: app) {
            do {
                let summary = try await Self.call("RetrieveUserQuotaSummary", on: candidate)
                Self.serviceLock.withLock { Self.service = candidate }
                let pools = Self.pools(from: summary)
                guard !pools.isEmpty else { return .needsAction(.signIn) }
                return .ready(UsageSnapshot(pools: pools, fetchedAt: .now))
            } catch {
                continue
            }
        }
        Self.serviceLock.withLock { Self.service = nil }
        return .failed("Antigravity 的本地服务没有应答。")
    }

    // MARK: - Quota summary

    static func pools(from summary: [String: Any]) -> [UsagePool] {
        let groups = (summary["response"] as? [String: Any])?["groups"] as? [[String: Any]] ?? []
        return groups.compactMap { group in
            let buckets = group["buckets"] as? [[String: Any]] ?? []
            guard let firstID = buckets.first?["bucketId"] as? String else { return nil }
            // "gemini-5h" / "gemini-weekly" → pool "gemini"; "3p-5h" → "3p".
            let id = String(firstID.split(separator: "-").first ?? Substring(firstID))
            var pool = UsagePool(id: id, name: poolName(id: id, fallback: group["displayName"] as? String ?? id))
            for bucket in buckets {
                // Proto3 JSON leaves out zero values: a missing fraction means none left.
                let remaining = (bucket["remainingFraction"] as? NSNumber)?.doubleValue ?? 0
                let resetsAt = (bucket["resetTime"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
                switch bucket["window"] as? String {
                case "5h": pool.fiveHour = UsageWindow(kind: .fiveHour, usedPercent: (1 - remaining) * 100, resetsAt: resetsAt)
                case "weekly": pool.weekly = UsageWindow(kind: .weekly, usedPercent: (1 - remaining) * 100, resetsAt: resetsAt)
                default: continue
                }
            }
            return pool.windows.isEmpty ? nil : pool
        }
    }

    private static func poolName(id: String, fallback: String) -> String {
        switch id {
        case "gemini": "Gemini 模型"
        case "3p": "Claude 与 GPT 模型"
        default: fallback
        }
    }

    // MARK: - Local RPC

    private struct RPCError: Error {}

    private static func call(_ method: String, on service: Service) async throws -> [String: Any] {
        let url = URL(string: "http://127.0.0.1:\(service.port)/exa.language_server_pb.LanguageServerService/\(method)")!
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(service.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw RPCError() }
        return object
    }

    // MARK: - Service discovery

    /// Every port the app's `language_server` listens on, the last one that
    /// answered first.
    private static func services(of app: pid_t) -> [Service] {
        var found: [Service] = []
        for pid in childIDs(of: app) where name(of: pid) == "language_server" {
            guard let token = environment(of: pid)?["ANTIGRAVITY_SERVER_CSRF_TOKEN"] else { continue }
            found += listeningPorts(of: pid).map { Service(pid: pid, port: $0, csrfToken: token) }
        }
        if let cached = serviceLock.withLock({ service }), let index = found.firstIndex(of: cached) {
            found.insert(found.remove(at: index), at: 0)
        }
        return found
    }

    private static func childIDs(of parent: pid_t) -> [pid_t] {
        // Called with no buffer, it returns the size the buffer may need.
        let capacity = proc_listchildpids(parent, nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(capacity))
        let filled = proc_listchildpids(parent, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(filled, 0))).filter { $0 > 0 }
    }

    private static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// TCP ports a process listens on (libproc socket info).
    private static func listeningPorts(of pid: pid_t) -> [Int] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, size)
        guard filled > 0 else { return [] }
        var ports: [Int] = []
        for fd in fds.prefix(Int(filled) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let read = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
            guard read == MemoryLayout<socket_fdinfo>.size, info.psi.soi_kind == SOCKINFO_TCP,
                  info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            ports.append(Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))))
        }
        return ports.sorted()
    }

    /// The environment of another process of the same user (KERN_PROCARGS2).
    private static func environment(of pid: pid_t) -> [String: String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        // Skip the executable path and its padding.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var argumentsLeft = Int(argc)
        var environment: [String: String] = [:]
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            let string = String(decoding: buffer[start..<index], as: UTF8.self)
            index += 1
            if argumentsLeft > 0 {
                argumentsLeft -= 1
            } else if string.isEmpty {
                break
            } else if let equals = string.firstIndex(of: "=") {
                environment[String(string[..<equals])] = String(string[string.index(after: equals)...])
            }
        }
        return environment
    }
}
