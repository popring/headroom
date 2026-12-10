import Foundation

/// Budget balance for a LiteLLM gateway (self-hosted, OpenAI-compatible AI gateway).
///
/// Data comes from LiteLLM's `GET /key/info`, which returns `spend` / `max_budget` /
/// `budget_duration` / `budget_reset_at`. This is the gateway's public API, not a
/// private endpoint.
///
/// Unlike the Claude Code provider, **reading here is a network request**, so
/// `refresh()` fetches once and writes a local cache while `readAccounts()` only reads
/// the cache — opening the menu never blocks on the network.
struct LiteLLMProvider: UsageProvider {
    let id = "litellm"
    let displayName = "LiteLLM"

    /// One cache file per key: keys refresh in parallel, so each writes only its own file.
    private static let cacheDir = AppHome.url
        .appendingPathComponent(".cache/headroom/litellm")

    private static func cacheFile(for key: GatewayKey) -> URL {
        cacheDir.appendingPathComponent("\(key.id).json")
    }

    /// Pre-multi-key flat cache; no longer read. Only diagnostics mention it.
    private static let legacyCacheFile = AppHome.url
        .appendingPathComponent(".cache/headroom/litellm.json")

    // MARK: - Configuration

    /// One key on the gateway; each becomes its own account row.
    struct GatewayKey {
        /// Stable id derived from the key itself (last 4 chars, `-2`/`-3` on collision),
        /// so account keys `litellm:<id>` used by aliases and pinning survive a rename.
        let id: String
        let name: String?
        let apiKey: String
        var masked: String { "…" + apiKey.suffix(4) }
    }

    /// The gateway URL plus its keys (never empty).
    ///
    /// An .app launched from Finder **gets no shell environment variables**, so we must
    /// be able to fish the two exports out of `~/.zshrc` — otherwise the packaged app
    /// would show no data.
    struct Config {
        let baseURL: String
        let keys: [GatewayKey]
        /// Where the values came from — the settings panel surfaces this to the user.
        let source: Source

        enum Source {
            case configKeys, configLegacyKey, environment, zshrc
            var label: String {
                switch self {
                case .configKeys: return L("配置文件 keys", "config keys")
                case .configLegacyKey: return L("配置文件 apiKey（旧写法）", "config apiKey (legacy)")
                case .environment: return L("环境变量", "environment variable")
                case .zshrc: return "~/.zshrc"
                }
            }
        }
    }

    /// Keys written in the config file: `keys: [{name, apiKey}]`, else the legacy single
    /// `apiKey`. Entries with a blank key are skipped.
    static func configuredKeys() -> (keys: [GatewayKey], source: Config.Source) {
        let settings = Settings.shared.forProvider("litellm")
        let entries: [(name: String?, apiKey: String)] = settings.list("keys").compactMap {
            let key = ($0["apiKey"] ?? "").trimmingCharacters(in: .whitespaces)
            let name = ($0["name"] ?? "").trimmingCharacters(in: .whitespaces)
            return key.isEmpty ? nil : (name.isEmpty ? nil : name, key)
        }
        if entries.isEmpty, let legacy = settings.string("apiKey") {
            return (identify([(nil, legacy)]), .configLegacyKey)
        }
        return (identify(entries), .configKeys)
    }

    /// Every accepted shape normalizes here: the config file's keys, or (only when it has
    /// none) env vars, then `~/.zshrc` exports — each as a one-element list.
    static func resolveConfig() -> Config? {
        let (keys, source) = configuredKeys()
        if !keys.isEmpty {
            guard let base = Settings.shared.forProvider("litellm").string("baseURL") else { return nil }
            return Config(baseURL: base, keys: keys, source: source)
        }

        let env = ProcessInfo.processInfo.environment
        if let base = env["LITELLM_BASE_URL"], let key = env["LITELLM_API_KEY"],
           !base.isEmpty, !key.isEmpty {
            return Config(baseURL: base, keys: identify([(nil, key)]), source: .environment)
        }

        let zshrc = AppHome.url
            .appendingPathComponent(".zshrc")
        guard let text = try? String(contentsOf: zshrc, encoding: .utf8) else { return nil }

        var found: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard !s.hasPrefix("#") else { continue }          // skip commented-out lines
            for name in ["LITELLM_BASE_URL", "LITELLM_API_KEY"] where found[name] == nil {
                guard let r = s.range(of: "\(name)=") else { continue }
                var value = String(s[r.upperBound...])
                if let hash = value.firstIndex(of: "#") { value = String(value[..<hash]) }
                value = value.trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if !value.isEmpty { found[name] = value }
            }
        }
        guard let base = found["LITELLM_BASE_URL"], let key = found["LITELLM_API_KEY"] else {
            return nil
        }
        return Config(baseURL: base, keys: identify([(nil, key)]), source: .zshrc)
    }

    private static func identify(_ entries: [(name: String?, apiKey: String)]) -> [GatewayKey] {
        var seen: [String: Int] = [:]
        return entries.map { entry in
            let tail = String(entry.apiKey.suffix(4))
            seen[tail, default: 0] += 1
            let n = seen[tail]!
            return GatewayKey(id: n == 1 ? tail : "\(tail)-\(n)", name: entry.name, apiKey: entry.apiKey)
        }
    }

    // MARK: - Diagnostics

    /// How the config resolved (source, gateway, each key masked to its last 4) and what's
    /// wrong with it. `accounts` supplies display names that come from the cache.
    static func diagnose(accounts: [Account]) -> (resolution: [String], findings: [ConfigCheck.Finding]) {
        let settings = Settings.shared.forProvider("litellm")
        var findings: [ConfigCheck.Finding] = []
        func error(_ text: String) { findings.append(.init(isError: true, text: text)) }
        func warning(_ text: String) { findings.append(.init(isError: false, text: text)) }

        if let keys = settings.raw["keys"], !(keys is [Any]) {
            error(L("providers.litellm.keys 要是 [{\"name\", \"apiKey\"}] 列表",
                    "providers.litellm.keys must be a list of {\"name\", \"apiKey\"} objects"))
        }
        var firstIndex: [String: Int] = [:]
        for (i, entry) in settings.list("keys").enumerated() {
            let key = (entry["apiKey"] ?? "").trimmingCharacters(in: .whitespaces)
            let entryName = "providers.litellm.keys[\(i)]" + (entry["name"].map { " (\"\($0)\")" } ?? "")
            if key.isEmpty {
                error(L("\(entryName) 没有 apiKey，已跳过", "\(entryName) has no apiKey; skipped"))
            } else if let first = firstIndex[key] {
                warning(L("\(entryName) 和 keys[\(first)] 是同一个 key，会显示成两行",
                          "\(entryName) is the same key as keys[\(first)]; it shows as a second row"))
            } else {
                firstIndex[key] = i
            }
        }

        let configured = configuredKeys()
        if !configured.keys.isEmpty, settings.string("baseURL") == nil {
            error(L("providers.litellm.baseURL 是空的，所以 LiteLLM 一个 key 都不显示",
                    "providers.litellm.baseURL is empty, so no LiteLLM key is shown"))
        }
        if configured.source == .configLegacyKey, !configured.keys.isEmpty {
            warning(L("providers.litellm.apiKey 是旧的单 key 写法：仍然有效，但设置面板保存时会改写成 keys: [{\"apiKey\": …}]",
                      "providers.litellm.apiKey is the legacy single-key field: it still works, but Settings → Save rewrites it as keys: [{\"apiKey\": …}]"))
        }
        if FileManager.default.fileExists(atPath: legacyCacheFile.path) {
            warning(L("~/.cache/headroom/litellm.json 是旧缓存，已不再读取（现在每个 key 一个文件，在 ~/.cache/headroom/litellm/）；跑 --dump --refresh 重新拉取后可删掉旧文件",
                      "~/.cache/headroom/litellm.json is the old cache and is no longer read (now one file per key in ~/.cache/headroom/litellm/); run --dump --refresh to refetch, then the old file can be deleted"))
        }

        guard let cfg = resolveConfig() else {
            if configured.keys.isEmpty, settings.raw["enabled"] as? Bool == true {
                warning(L("LiteLLM 已启用，但配置 keys、环境变量 LITELLM_API_KEY、~/.zshrc 里都没找到 key",
                          "LiteLLM is enabled, but no key was found in config keys, env LITELLM_API_KEY, or ~/.zshrc"))
            }
            return ([L("LiteLLM：没有生效的配置", "LiteLLM: nothing configured")], findings)
        }
        if !isHTTPURL(cfg.baseURL) {
            error(L("LiteLLM 网关地址 \"\(cfg.baseURL)\"（来自\(cfg.source.label)）不是 http(s) URL",
                    "LiteLLM gateway \"\(cfg.baseURL)\" (from \(cfg.source.label)) is not an http(s) URL"))
        }
        let resolution = [L("LiteLLM：来源 \(cfg.source.label) · 网关 \(cfg.baseURL)",
                            "LiteLLM: source \(cfg.source.label) · gateway \(cfg.baseURL)")]
            + cfg.keys.map { key in
                let shown = accounts.first { $0.key == "litellm:\(key.id)" }?.displayName
                    ?? key.name ?? key.masked
                return "  [litellm:\(key.id)]  \(shown)  \(key.masked)"
            }
        return (resolution, findings)
    }

    private static func isHTTPURL(_ string: String) -> Bool {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https"].contains(scheme) && !(url.host ?? "").isEmpty
    }

    // MARK: - UsageProvider

    func readAccounts() -> [Account] {
        Self.resolveConfig()?.keys.map(readAccount) ?? []   // unconfigured: hide entirely
    }

    private func readAccount(_ key: GatewayKey) -> Account {
        var account = Account(providerID: id, localID: key.id, label: key.masked)
        account.isLoggedIn = true
        account.org = key.name

        guard let data = try? Data(contentsOf: Self.cacheFile(for: key)),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            account.error = L("还没取过，点「立即刷新」", "Not fetched yet — click \"Refresh Now\"")
            return account
        }

        if account.org == nil { account.org = root["alias"] as? String }
        account.fetchedAt = (root["fetchedAt"] as? Double).map { Date(timeIntervalSince1970: $0) }

        let spend = root["spend"] as? Double ?? 0
        let duration = root["duration"] as? String
        let resets = (root["resetAt"] as? String).flatMap { iso -> Date? in
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: iso) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: iso)
        }

        if let maxBudget = root["maxBudget"] as? Double, maxBudget > 0 {
            account.extraUsage = ExtraUsage(
                usedMinor: Int((spend * 100).rounded()),
                limitMinor: Int((maxBudget * 100).rounded()))
            account.windows = [LimitWindow(
                kind: "budget",
                label: duration ?? "",
                percent: spend / maxBudget * 100,
                resetsAt: resets,
                isActive: true)]
        } else {
            // With no budget cap there's only spend — no percentage to compute.
            account.spend = Spend(amount: spend, period: duration, resetsAt: resets)
        }

        return account
    }

    func refresh(_ account: Account) -> RefreshResult {
        guard let cfg = Self.resolveConfig() else {
            return .failed(L("没配 LITELLM_BASE_URL / LITELLM_API_KEY",
                             "LITELLM_BASE_URL / LITELLM_API_KEY not set"))
        }
        guard let key = cfg.keys.first(where: { $0.id == account.localID }) else {
            return .failed(L("配置里已没有这个 key", "this key is no longer in the config"))
        }
        let base = cfg.baseURL.hasSuffix("/") ? String(cfg.baseURL.dropLast()) : cfg.baseURL
        guard let url = URL(string: "\(base)/key/info") else {
            return .failed(L("LITELLM_BASE_URL 不是合法 URL", "LITELLM_BASE_URL is not a valid URL"))
        }

        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(key.apiKey)", forHTTPHeaderField: "Authorization")

        var payload: Data?
        var status = 0
        var failure: String?
        let semaphore = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            payload = data
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            failure = error?.localizedDescription
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + 25) == .success else {
            return .failed(L("网关超时", "gateway timed out"))
        }
        if let failure { return .failed(failure) }
        if status == 401 || status == 403 {
            return .failed(L("网关拒绝了这个 key（HTTP \(status)）", "gateway rejected this key (HTTP \(status))"))
        }
        guard status == 200 else {
            return .failed(L("网关返回 HTTP \(status)", "gateway returned HTTP \(status)"))
        }
        guard let payload,
              let root = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let info = root["info"] as? [String: Any]
        else { return .failed(L("网关返回看不懂", "unrecognized gateway response")) }

        // Persist only the fields we use — not the whole response (permissions, internal ids).
        let slim: [String: Any] = [
            "fetchedAt": Date().timeIntervalSince1970,
            "alias": info["key_alias"] as? String as Any,
            "spend": info["spend"] as? Double ?? 0,
            "maxBudget": info["max_budget"] as? Double as Any,
            "duration": info["budget_duration"] as? String as Any,
            "resetAt": info["budget_reset_at"] as? String as Any,
        ].compactMapValues { $0 is NSNull ? nil : $0 }

        do {
            try FileManager.default.createDirectory(at: Self.cacheDir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: slim).write(to: Self.cacheFile(for: key))
        } catch {
            return .failed(L("缓存写不进去：\(error.localizedDescription)",
                             "can't write cache: \(error.localizedDescription)"))
        }
        return .updated
    }
}
