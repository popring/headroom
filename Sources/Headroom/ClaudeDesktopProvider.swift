import Foundation

/// Claude Desktop's teams and their usage, read with Desktop's own claude.ai sign-in
/// (`DesktopCookie`): the team list is the one Desktop switches between, and every
/// team's numbers come from claude.ai — the same place Desktop's Settings → Usage
/// reads — with no cswap slot or per-team login to keep alive.
///
/// Only shown with the Desktop client; the CLI keeps reading cswap / its config dirs,
/// whose logins are the ones it actually uses.
///
/// `claude.ai/api/organizations[/<org>/usage]` are claude.ai's own web endpoints, not a
/// published API; a change shows up as an error on these rows, never as a guess.
struct ClaudeDesktopProvider: UsageProvider {
    let id = "claude-desktop"
    let displayName = "Claude Desktop"

    private static let base = URL(string: "https://claude.ai/api/")!
    /// Teams rarely change; list them at most this often.
    private static let orgsMaxAge: TimeInterval = 60 * 60
    /// Placeholder row while no team has been listed yet, so the first refresh runs.
    static let discoverID = "_teams"

    // MARK: - Local state (no network)

    func readAccounts() -> [Account] {
        guard ClaudeClient.current == .desktop, DesktopApp.state() != nil else { return [] }
        let cache = Cache.read()
        guard !cache.orgs.isEmpty else {
            var placeholder = Account(providerID: id, localID: Self.discoverID, label: "Claude Desktop")
            placeholder.isLoggedIn = true
            placeholder.error = cache.error ?? L("还没取过用量", "usage not fetched yet")
            return [placeholder]
        }
        return cache.orgs.map { org in
            var account = Account(providerID: id, localID: org.uuid, label: org.name)
            account.isLoggedIn = true
            account.org = org.name
            account.orgUuid = org.uuid
            account.email = cache.email
            if let usage = cache.usage[org.uuid] {
                account.fetchedAt = usage.fetchedAt
                account.windows = Self.windows(usage.utilization)
                account.extraUsage = UsageReader.parseExtra(usage.utilization)
            }
            account.error = cache.errors[org.uuid] ?? (account.fetchedAt == nil ? cache.error : nil)
            return account
        }
    }

    // MARK: - Refresh

    func refresh(_ account: Account) -> RefreshResult {
        let key: String
        switch DesktopCookie.sessionKey() {
        case .success(let value): key = value
        case .failure(let failure):
            Cache.update { $0.error = failure.message }
            return failure == .notSignedIn ? .needsLogin(failure.message) : .failed(failure.message)
        }

        var cache = Cache.read()
        if cache.orgs.isEmpty || Date().timeIntervalSince(cache.orgsFetchedAt) > Self.orgsMaxAge {
            switch Self.get("organizations", key: key) {
            case .success(let json):
                guard let list = json as? [[String: Any]] else { return fail(L("团队列表格式不对", "unexpected team list")) }
                let orgs = list.compactMap { item -> Cache.Org? in
                    guard let uuid = item["uuid"] as? String, let name = item["name"] as? String else { return nil }
                    // Desktop only switches to teams that can chat (its own filter).
                    let caps = item["capabilities"] as? [String] ?? ["chat"]
                    return caps.contains("chat") ? Cache.Org(uuid: uuid.lowercased(), name: name) : nil
                }
                Cache.update { $0.orgs = orgs; $0.orgsFetchedAt = Date(); $0.error = nil }
                cache = Cache.read()
            case .failure(let failure):
                let result = failure.result
                if case .failed(let why) = result { Cache.update { $0.error = why } }
                if case .needsLogin(let why) = result { Cache.update { $0.error = why } }
                return result
            }
        }

        let targets = account.localID == Self.discoverID ? cache.orgs.map(\.uuid) : [account.localID]
        var last: RefreshResult = .updated
        for org in targets {
            switch Self.get("organizations/\(org)/usage", key: key) {
            case .success(let json):
                guard let util = json as? [String: Any] else {
                    Cache.update { $0.errors[org] = L("用量格式不对", "unexpected usage format") }
                    last = .failed(L("用量格式不对", "unexpected usage format"))
                    continue
                }
                Cache.update {
                    $0.usage[org] = Cache.Usage(fetchedAt: Date(), utilization: util)
                    $0.errors[org] = nil
                }
            case .failure(let failure):
                let result = failure.result
                if case .failed(let why) = result { Cache.update { $0.errors[org] = why } }
                if case .needsLogin(let why) = result { Cache.update { $0.errors[org] = why } }
                last = result
            }
        }
        return last
    }

    private func fail(_ why: String) -> RefreshResult {
        Cache.update { $0.error = why }
        return .failed(why)
    }

    /// Like `cswap auto --model all`: per-model weekly windows count as their own rows.
    /// claude.ai names them `seven_day_<model>`; `limits[]`, when present, wins.
    static func windows(_ util: [String: Any]) -> [LimitWindow] {
        var windows = UsageReader.parseWindows(util)
        guard util["limits"] == nil else { return windows }
        for (key, value) in util where key.hasPrefix("seven_day_") {
            guard let w = value as? [String: Any], let pct = (w["utilization"] as? NSNumber)?.doubleValue else { continue }
            let model = key.dropFirst("seven_day_".count).split(separator: "_").map { $0.capitalized }.joined(separator: " ")
            windows.append(LimitWindow(kind: "weekly_scoped", label: model, percent: pct,
                                       resetsAt: (w["resets_at"] as? String).flatMap(isoDate), isActive: false))
        }
        return windows
    }

    private static func isoDate(_ raw: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: raw) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: raw.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }

    // MARK: - claude.ai

    private static func get(_ path: String, key: String, timeout: TimeInterval = 20) -> Result<Any, RefreshFailure> {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        request.setValue("sessionKey=\(key)", forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("headroom", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false

        var payload: Data?, status = 0, transport: String?
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            payload = data
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            transport = error?.localizedDescription
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + timeout + 5) == .success else {
            return .failure(RefreshFailure(.failed(L("超时", "timed out"))))
        }
        if let transport { return .failure(RefreshFailure(.failed(transport))) }
        switch status {
        case 200:
            guard let payload, let json = try? JSONSerialization.jsonObject(with: payload) else {
                return .failure(RefreshFailure(.failed(L("返回不是 JSON", "response is not JSON"))))
            }
            return .success(json)
        case 401, 403 where payload.flatMap({ String(data: $0, encoding: .utf8) })?.contains("<html") != true:
            return .failure(RefreshFailure(.needsLogin(L("桌面端的 claude.ai 登录失效了，在桌面端里重新登录", "Desktop's claude.ai sign-in expired; sign in again in Desktop"))))
        default:
            let snippet = payload.flatMap { String(data: $0, encoding: .utf8) }?.prefix(80) ?? ""
            return .failure(RefreshFailure(.failed("claude.ai HTTP \(status) \(snippet)")))
        }
    }

    /// `RefreshResult` isn't an `Error`; this carries one through `Result`.
    struct RefreshFailure: Error {
        let result: RefreshResult
        init(_ result: RefreshResult) { self.result = result }
    }

    // MARK: - Cache (numbers only; never the cookie)

    struct Cache {
        struct Org { let uuid: String; let name: String }
        struct Usage { let fetchedAt: Date; let utilization: [String: Any] }

        var orgs: [Org] = []
        var orgsFetchedAt = Date.distantPast
        var email: String?
        var usage: [String: Usage] = [:]
        var errors: [String: String] = [:]
        var error: String?

        static let file = UsageReader.home.appendingPathComponent(".cache/headroom/desktop.json")
        private static let lock = NSLock()

        static func read() -> Cache {
            var cache = Cache()
            guard let data = try? Data(contentsOf: file),
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return cache }
            cache.orgs = (root["orgs"] as? [[String: String]] ?? []).compactMap {
                guard let uuid = $0["uuid"], let name = $0["name"] else { return nil }
                return Org(uuid: uuid, name: name)
            }
            cache.orgsFetchedAt = Date(timeIntervalSince1970: (root["orgsFetchedAtMs"] as? Double ?? 0) / 1000)
            cache.email = root["email"] as? String
            for (org, value) in root["usage"] as? [String: [String: Any]] ?? [:] {
                guard let ms = value["fetchedAtMs"] as? Double, let util = value["utilization"] as? [String: Any] else { continue }
                cache.usage[org] = Usage(fetchedAt: Date(timeIntervalSince1970: ms / 1000), utilization: util)
            }
            cache.errors = root["errors"] as? [String: String] ?? [:]
            cache.error = root["error"] as? String
            return cache
        }

        static func update(_ change: (inout Cache) -> Void) {
            lock.lock(); defer { lock.unlock() }
            var cache = read()
            change(&cache)
            var root: [String: Any] = [
                "orgs": cache.orgs.map { ["uuid": $0.uuid, "name": $0.name] },
                "orgsFetchedAtMs": cache.orgsFetchedAt.timeIntervalSince1970 * 1000,
                "usage": cache.usage.mapValues { ["fetchedAtMs": $0.fetchedAt.timeIntervalSince1970 * 1000,
                                                  "utilization": $0.utilization] },
                "errors": cache.errors,
            ]
            if let email = cache.email { root["email"] = email }
            if let error = cache.error { root["error"] = error }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: root) { try? data.write(to: file, options: .atomic) }
        }
    }
}
