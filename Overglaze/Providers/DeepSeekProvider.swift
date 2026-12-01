import Foundation
import os

/// DeepSeek balances for DeepSeek Harness (docs/usage-sources.md「四、DeepSeek
/// Harness」): the DeepSeek credentials DSH holds, which of its routes spends
/// each one, and DeepSeek's own balance endpoints.
nonisolated struct DeepSeekProvider: Sendable {
    /// One credential DSH spends DeepSeek balance with.
    struct Credential: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// The DeepSeek account signed in to DSH; the token's issuer answers balance queries.
            case signIn(issuer: URL)
            case apiKey
        }

        var kind: Kind
        var secret: String

        var account: String {
            switch kind {
            case .signIn: UsageSnapshot.accountID("deepseek-account\n" + secret)
            case .apiKey: UsageSnapshot.accountID("api-key\n" + secret)
            }
        }
    }

    /// What DSH's files say about its DeepSeek balance pools. A pool is one
    /// credential: the signed-in account, or the API key behind one reference.
    struct Setup: Equatable, Sendable {
        /// The credential each pool holds now, by pool ID.
        var credentials: [String: Credential] = [:]
        /// The pool each route that bills DeepSeek spends, by route.
        var routes: [String: String] = [:]
        /// The route of new conversations.
        var defaultRoute = "deepseek-official"

        /// API-key pools of the signed-in account become part of its pool:
        /// their routes spend it, and they are not queried on their own.
        func folding(_ ids: Set<String>) -> Setup {
            var setup = self
            for id in ids {
                setup.credentials[id] = nil
                for (route, pool) in routes where pool == id { setup.routes[route] = signInPoolID }
            }
            return setup
        }
    }

    enum Result: Equatable, Sendable {
        case balance(Balance, fetchedAt: Date)
        /// The credential was refused: DSH has to sign in again or take another key.
        case rejected
        /// HTTP 429, with the server's `Retry-After` when it gave one.
        case rateLimited(retryAfter: TimeInterval?)
        /// `transient`: no response, or a server error; likely gone by the next try.
        case failed(String, transient: Bool)
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".dsh", directoryHint: .isDirectory)
    static let sessionsFolder = home.appending(path: "sessions", directoryHint: .isDirectory)
    static let credentialsFile = home.appending(path: ".credentials.yaml")
    static let profilePatchFile = home.appending(path: "profiles/desktop/cordis.patch.yml")

    private static let log = Logger(subsystem: "dev.jujuanel.overglaze", category: "deepseek")

    // MARK: - Pools

    static let signInPoolID = "account"
    static let defaultKeyReference = "DEEPSEEK_API_KEY"

    static func keyPoolID(_ reference: String) -> String { "key." + reference }

    static func isKeyPool(_ id: String?) -> Bool { id.map { $0 != signInPoolID } ?? false }

    static func poolName(_ id: String) -> String {
        if id == signInPoolID { return "DeepSeek 账号" }
        let reference = String(id.dropFirst("key.".count))
        return reference == defaultKeyReference ? "API Key" : "API Key（\(reference)）"
    }

    /// The signed-in account first, then API keys by reference.
    static func poolOrder(_ lhs: String, _ rhs: String) -> Bool {
        (lhs == signInPoolID ? 0 : 1, lhs) < (rhs == signInPoolID ? 0 : 1, rhs)
    }

    /// Reads DSH's credentials and its desktop profile: two small local files.
    static func setup() -> Setup {
        var setup = Setup()
        let patch = yaml(at: profilePatchFile)?.items ?? []
        func config(_ id: String) -> BlockYAML? { patch.first { $0["id"]?.string == id }?["config"] }

        setup.routes["deepseek-account"] = signInPoolID
        // deepseek-official: DSH's own API-key route.
        let official = config("llm-deepseek")
        if billsDeepSeek(official?["baseURL"]?.string ?? "https://api.deepseek.com/anthropic") {
            setup.routes["deepseek-official"] = keyPoolID(official?["apiKeyEnv"]?.string ?? defaultKeyReference)
        }
        // Routes added on DSH's Models page; the one named `deepseek` defaults to DeepSeek's API.
        if case .mapping(let providers)? = config("llm-pi-ai")?["providers"] {
            for (route, profile) in providers {
                let builtIn = route == "deepseek"
                guard let endpoint = profile["baseURL"]?.string ?? (builtIn ? "https://api.deepseek.com" : nil),
                      billsDeepSeek(endpoint),
                      let reference = profile["apiKeyEnv"]?.string ?? (builtIn ? defaultKeyReference : nil) else { continue }
                setup.routes[route] = keyPoolID(reference)
            }
        }
        if let route = config("agent-default-model")?["provider"]?.string { setup.defaultRoute = route }

        let credentials = yaml(at: credentialsFile)
        let grant = credentials?["records"]?["deepseek-account-platform/default"]?["payload"]
        if let token = grant?["token"]?.string, !token.isEmpty,
           let issuer = grant?["issuer"]?.string.flatMap(URL.init(string:)), issuer.scheme == "https", issuer.host() != nil {
            setup.credentials[signInPoolID] = Credential(kind: .signIn(issuer: issuer), secret: token)
        }
        for id in Set(setup.routes.values) where id != signInPoolID {
            let reference = String(id.dropFirst("key.".count))
            if let key = credentials?["refs"]?[reference]?.string, !key.isEmpty {
                setup.credentials[id] = Credential(kind: .apiKey, secret: key)
            }
        }
        return setup
    }

    private static func billsDeepSeek(_ endpoint: String) -> Bool {
        URL(string: endpoint)?.host()?.lowercased() == "api.deepseek.com"
    }

    private static func yaml(at url: URL) -> BlockYAML? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return BlockYAML.parse(text)
    }

    // MARK: - Balance query

    @concurrent func fetch(_ credential: Credential) async -> Result {
        let request: URLRequest
        let kind: String
        switch credential.kind {
        case .signIn(let issuer):
            kind = "sign-in"
            request = Self.platformRequest(issuer: issuer, path: "api/v0/users/get_user_summary", token: credential.secret)
        case .apiKey:
            kind = "api-key"
            var apiRequest = URLRequest(url: URL(string: "https://api.deepseek.com/user/balance")!)
            apiRequest.setValue("Bearer \(credential.secret)", forHTTPHeaderField: "Authorization")
            request = Self.prepared(apiRequest)
        }

        guard let (data, response) = await Self.send(request, kind: kind) else {
            return .failed("连不上 DeepSeek，可能是 DeepSeek 的服务器出了问题，也可能是网络不通。每 3 分钟自动重试。", transient: true)
        }

        switch response.statusCode {
        case 200: break
        case 401:
            Self.log.notice("\(kind, privacy: .public): credential rejected")
            return .rejected
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init).flatMap { $0 > 0 ? $0 : nil }
            Self.log.error("\(kind, privacy: .public): HTTP 429, retry after \(retryAfter ?? 0, privacy: .public) s")
            return .rateLimited(retryAfter: retryAfter)
        case 500...599:
            Self.log.error("\(kind, privacy: .public): HTTP \(response.statusCode, privacy: .public)")
            return .failed("DeepSeek 的服务器出了问题（HTTP \(response.statusCode)），每 3 分钟自动重试。", transient: true)
        default:
            Self.log.error("\(kind, privacy: .public): HTTP \(response.statusCode, privacy: .public)")
            return .failed("DeepSeek 返回了错误（HTTP \(response.statusCode)）。", transient: false)
        }

        guard data.count <= 64 * 1024, let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Self.log.error("\(kind, privacy: .public): body is not a JSON object (\(data.count, privacy: .public) bytes)")
            return .failed(Self.formatChanged, transient: false)
        }
        let fetchedAt = response.value(forHTTPHeaderField: "Date").flatMap(HTTPDate.parse) ?? .now
        switch credential.kind {
        case .signIn: return Self.platformBalance(body, fetchedAt: fetchedAt)
        case .apiKey: return Self.apiKeyBalance(body, fetchedAt: fetchedAt)
        }
    }

    private static let formatChanged = "DeepSeek 返回的余额格式变了，需要更新 Overglaze 才能读取。"

    // MARK: - Same account

    /// The API keys of the signed-in account as the platform lists them,
    /// masked like `sk-d2089***…***44fc`; nil when it gave no list.
    @concurrent func apiKeys(of credential: Credential) async -> [String]? {
        guard case .signIn(let issuer) = credential.kind else { return nil }
        let request = Self.platformRequest(issuer: issuer, path: "api/v0/users/get_api_keys", token: credential.secret)
        guard let (data, response) = await Self.send(request, kind: "sign-in keys") else { return nil }
        guard response.statusCode == 200, data.count <= 64 * 1024,
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (body["code"] as? NSNumber)?.intValue == 0 else {
            Self.log.error("sign-in keys: HTTP \(response.statusCode, privacy: .public), no list")
            return nil
        }
        let result = body["data"] as? [String: Any]
        guard (result?["biz_code"] as? NSNumber)?.intValue == 0,
              let keys = (result?["biz_data"] as? [String: Any])?["api_keys"] as? [[String: Any]] else {
            Self.log.error("sign-in keys: unexpected list")
            return nil
        }
        return keys.compactMap { $0["sensitive_id"] as? String }.filter { !$0.isEmpty }
    }

    /// Whether `masked` (`sk-d2089***…***44fc`) shows `key`: the same length,
    /// prefix and suffix.
    static func key(_ key: String, matches masked: String) -> Bool {
        guard let stars = masked.firstIndex(of: "*"), let lastStar = masked.lastIndex(of: "*") else { return false }
        return masked.count == key.count
            && key.hasPrefix(masked[..<stars])
            && key.hasSuffix(masked[masked.index(after: lastStar)...])
    }

    // MARK: - Requests

    /// What DSH sends to the platform with its sign-in token.
    private static func platformRequest(issuer: URL, path: String, token: String) -> URLRequest {
        var request = URLRequest(url: issuer.appending(path: path))
        request.setValue(token, forHTTPHeaderField: "x-dsh-auth-token")
        request.setValue("node", forHTTPHeaderField: "User-Agent")
        return prepared(request)
    }

    private static func prepared(_ request: URLRequest) -> URLRequest {
        var request = request
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// The response, or nil when none came (offline, timed out).
    private static func send(_ request: URLRequest, kind: String) async -> (Data, HTTPURLResponse)? {
        do {
            let (body, reply) = try await session.data(for: request, delegate: NoRedirects())
            guard let reply = reply as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (body, reply)
        } catch {
            log.error("\(kind, privacy: .public): no response (\((error as? URLError)?.code.rawValue ?? 0, privacy: .public))")
            return nil
        }
    }

    /// An ephemeral session: no cookies or cache kept between queries.
    private static let session = URLSession(configuration: .ephemeral)

    private nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    // MARK: - Parsing

    /// `get_user_summary`: `{code, data: {biz_code, biz_data: {normal_wallets, bonus_wallets}}}`.
    static func platformBalance(_ body: [String: Any], fetchedAt: Date) -> Result {
        let code = (body["code"] as? NSNumber)?.intValue
        if code == 40003 {
            log.notice("sign-in: token expired (40003)")
            return .rejected
        }
        let data = body["data"] as? [String: Any]
        let bizCode = (data?["biz_code"] as? NSNumber)?.intValue
        guard code == 0, bizCode == 0 else {
            log.error("sign-in: code \(code ?? -1, privacy: .public), biz_code \(bizCode ?? -1, privacy: .public)")
            return .failed("DeepSeek 返回了错误（代码 \(code ?? -1)/\(bizCode ?? -1)）。", transient: false)
        }
        let wallets = data?["biz_data"] as? [String: Any]
        guard let normal = wallets?["normal_wallets"] as? [[String: Any]],
              let bonus = wallets?["bonus_wallets"] as? [[String: Any]],
              let toppedUp = amounts(normal, field: "balance"), let granted = amounts(bonus, field: "balance") else {
            log.error("sign-in: unexpected wallets")
            return .failed(formatChanged, transient: false)
        }
        return .balance(balance(toppedUp, granted), fetchedAt: fetchedAt)
    }

    /// `/user/balance`: `{balance_infos: [{currency, topped_up_balance, granted_balance}]}`.
    static func apiKeyBalance(_ body: [String: Any], fetchedAt: Date) -> Result {
        guard let infos = body["balance_infos"] as? [[String: Any]],
              let toppedUp = amounts(infos, field: "topped_up_balance"),
              let granted = amounts(infos, field: "granted_balance") else {
            log.error("api-key: unexpected balance_infos")
            return .failed(formatChanged, transient: false)
        }
        return .balance(balance(toppedUp, granted), fetchedAt: fetchedAt)
    }

    private typealias Amounts = [(currency: String, amount: Decimal)]

    /// Amount per currency, in the response's order; nil if any entry is malformed.
    private static func amounts(_ entries: [[String: Any]], field: String) -> Amounts? {
        var result: Amounts = []
        for entry in entries {
            guard let currency = entry["currency"] as? String, !currency.isEmpty,
                  let text = entry[field] as? String, let amount = decimal(text) else { return nil }
            result.append((currency, amount))
        }
        return result
    }

    /// In CNY when there is any, else in the first currency listed. An
    /// account without any wallet has nothing in CNY.
    private static func balance(_ toppedUp: Amounts, _ granted: Amounts) -> Balance {
        let currencies = (toppedUp + granted).map(\.currency)
        let currency = currencies.contains("CNY") ? "CNY" : currencies.first ?? "CNY"
        func sum(_ amounts: Amounts) -> Decimal {
            amounts.filter { $0.currency == currency }.reduce(0) { $0 + $1.amount }
        }
        return Balance(currency: currency, toppedUp: sum(toppedUp), granted: sum(granted))
    }

    /// Decimal strings as the platform's web client reads them, including
    /// exponents such as `0E-16`.
    static func decimal(_ text: String) -> Decimal? {
        guard text.wholeMatch(of: /-?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?/) != nil else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }
}
