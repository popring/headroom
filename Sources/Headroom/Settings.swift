import Foundation

/// User configuration.
///
/// Location: `~/.config/headroom/config.json`. First run writes an annotated
/// template the user edits directly — no code changes, no recompiling.
///
/// Anything person- or company-specific (gateway URL, API keys, which sources to
/// show) lives only in this file and **never enters the repo**.
struct Settings {

    struct ProviderSettings {
        var enabled: Bool
        /// The provider's JSON object as written; accessors below read typed values from it.
        var raw: [String: Any] = [:]

        func string(_ key: String) -> String? {
            let v = raw[key] as? String
            return (v?.isEmpty ?? true) ? nil : v
        }

        /// An array of objects (e.g. LiteLLM `keys`), string values only. A non-object
        /// element reads as an empty entry so diagnostics can point at it.
        func list(_ key: String) -> [[String: String]] {
            (raw[key] as? [Any])?.map {
                ($0 as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]
            } ?? []
        }
    }

    var providers: [String: ProviderSettings]
    var pollMinutes: Int
    /// UI language: "auto" (follow system) / "zh" / "en".
    var language: String
    /// Display names keyed by account key (`--dump` prints each key), e.g. "codex:codex".
    var aliases: [String: String] = [:]
    /// `claudeClient` as written ("desktop" / "cli"); nil when unset. Kept raw so a typo
    /// can be reported instead of silently reading as unset.
    var claudeClientRaw: String?
    var claudeClient: ClaudeClient? { claudeClientRaw.flatMap(ClaudeClient.init(rawValue:)) }
    /// Mirror Claude Desktop's Code sessions into the other teams (see `DesktopSessionSync`).
    var syncDesktopSessions = false
    /// `followInUse` / `autoSwitch` as written; nil when unset.
    var followInUseRaw: Bool?
    var autoSwitchRaw: Bool?
    /// Look for a newer release on GitHub once a day (`Updater`); on unless turned off.
    var checkUpdates = true
    /// Top-level keys nothing reads (a typo looks exactly like this), and known keys whose
    /// value has the wrong type — both would otherwise be ignored without a word.
    var unknownKeys: [String] = []
    var wrongTypes: [(key: String, expected: String)] = []

    /// The menu bar follows the account in use; on unless turned off. Until 0.10.0 the
    /// menu kept this and auto-switch in UserDefaults, out of an agent's reach — those
    /// values still apply while config.json doesn't say, so an upgrade changes nothing.
    var followInUse: Bool {
        if let followInUseRaw { return followInUseRaw }
        let legacy = UserDefaults.standard
        return legacy.object(forKey: "followDesktopTeam") == nil || legacy.bool(forKey: "followDesktopTeam")
    }
    /// Switch away from a team near its limit: `cswap auto` for the cli client
    /// (`CswapAuto`), Desktop's own shortcut for the desktop client (`DesktopAutoSwitch`).
    var autoSwitch: Bool {
        autoSwitchRaw ?? UserDefaults.standard.bool(forKey: "cswapAutoEnabled")
    }
    /// Why config.json couldn't be used (unreadable / not JSON / not an object). The app
    /// then runs on defaults; `--dump` and the menu say so instead of looking unconfigured.
    var loadError: String?

    /// Respects XDG_CONFIG_HOME (default ~/.config). Note `homeDirectoryForCurrentUser`
    /// ignores the $HOME env var, so tests can only isolate config via XDG_CONFIG_HOME.
    static let path: URL = {
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? AppHome.url.appendingPathComponent(".config")
        return base.appendingPathComponent("headroom/config.json")
    }()

    // MARK: - Loading

    /// The active configuration. "Reload Config" in the menu recomputes it — no app restart needed.
    static private(set) var shared: Settings = load()

    @discardableResult
    static func reload() -> Settings {
        shared = load()
        L10n.reload()
        return shared
    }

    private static func load() -> Settings {
        // Done here rather than in the app-launch callback so UI-less paths like --dump are covered too.
        tightenPermissionsIfNeeded()

        guard FileManager.default.fileExists(atPath: path.path) else {
            writeTemplateIfMissing()
            return .defaults
        }
        func failed(_ reason: String) -> Settings {
            var settings = Settings.defaults
            settings.loadError = reason
            return settings
        }
        let root: [String: Any]
        do {
            let parsed = try JSONSerialization.jsonObject(with: try Data(contentsOf: path))
            guard let object = parsed as? [String: Any] else { return failed("top level is not a JSON object") }
            root = object
        } catch {
            let ns = error as NSError
            let reason = ns.userInfo[NSDebugDescriptionErrorKey] as? String ?? ns.localizedDescription
            return failed(reason.hasSuffix(".") ? String(reason.dropLast()) : reason)
        }

        var providers: [String: ProviderSettings] = [:]
        if let raw = root["providers"] as? [String: Any] {
            for (id, value) in raw {
                guard let dict = value as? [String: Any] else { continue }
                providers[id] = ProviderSettings(enabled: dict["enabled"] as? Bool ?? true, raw: dict)
            }
        }

        // What each top-level key must be. Keys starting with "_" are the user's notes.
        let shapes: [(key: String, expected: String, fits: (Any) -> Bool)] = [
            ("pollMinutes", "a whole number", { $0 is Int }),
            ("language", "a string", { $0 is String }),
            ("aliases", "an object of strings", { $0 is [String: String] }),
            ("providers", "an object", { $0 is [String: Any] }),
            ("claudeClient", "a string", { $0 is String }),
            ("syncDesktopSessions", "true or false", { $0 is Bool }),
            ("followInUse", "true or false", { $0 is Bool }),
            ("autoSwitch", "true or false", { $0 is Bool }),
            ("checkUpdates", "true or false", { $0 is Bool }),
        ]
        let known = Set(shapes.map(\.key))

        return Settings(
            providers: providers,
            pollMinutes: max(1, root["pollMinutes"] as? Int ?? defaults.pollMinutes),
            language: root["language"] as? String ?? defaults.language,
            aliases: (root["aliases"] as? [String: String] ?? [:]).filter { !$0.value.isEmpty },
            claudeClientRaw: root["claudeClient"] as? String,
            syncDesktopSessions: root["syncDesktopSessions"] as? Bool ?? false,
            followInUseRaw: root["followInUse"] as? Bool,
            autoSwitchRaw: root["autoSwitch"] as? Bool,
            checkUpdates: root["checkUpdates"] as? Bool ?? true,
            unknownKeys: root.keys.filter { !known.contains($0) && !$0.hasPrefix("_") }.sorted(),
            wrongTypes: shapes.compactMap { shape in
                root[shape.key].flatMap { shape.fits($0) ? nil : (shape.key, shape.expected) }
            })
    }

    /// Default poll: 20 min. Opening the menu refreshes anyway, so background polling is a
    /// fallback — but polling too rarely leaves the menu-bar number stale for long stretches.
    static let defaults = Settings(providers: [:], pollMinutes: 20,
                                   language: "auto")

    // MARK: - Saving (settings panel)

    /// Merge the panel's values back into config.json, then reload immediately.
    ///
    /// Merge rather than rewrite: the user's hand-written `_说明`/`_note` entries and
    /// fields the panel doesn't manage are preserved. Option values are JSON values;
    /// `NSNull()` removes the field (JSON Merge Patch semantics).
    static func save(providerEnabled: [String: Bool],
                     providerOptions: [String: [String: Any]],
                     pollMinutes: Int,
                     language: String) throws {
        try edit { root in
            // Floor of 5: /usage only re-fetches roughly every 5 minutes, so polling more often is wasted.
            root["pollMinutes"] = max(5, pollMinutes)
            root.removeValue(forKey: "menuBarPrefix")   // retired: the menu bar now names the account itself
            root["language"] = language

            var providers = root["providers"] as? [String: Any] ?? [:]
            for (id, enabled) in providerEnabled {
                var p = providers[id] as? [String: Any] ?? [:]
                p["enabled"] = enabled
                for (key, value) in providerOptions[id] ?? [:] { p[key] = value is NSNull ? nil : value }
                providers[id] = p
            }
            root["providers"] = providers
        }
    }

    /// Set one top-level value (the menu's own switches), then reload.
    static func set(_ key: String, to value: Any) throws {
        try edit { $0[key] = value }
    }

    private static func edit(_ change: (inout [String: Any]) -> Void) throws {
        // Merging into a file that doesn't parse would replace everything the user wrote.
        if let reason = load().loadError {
            throw CocoaError(.fileReadCorruptFile, userInfo: [
                NSLocalizedDescriptionKey: L("config.json 解析失败（\(reason)），先手动修好：\(path.path)",
                                             "config.json didn't parse (\(reason)); fix it by hand first: \(path.path)")])
        }
        var root = (try? Data(contentsOf: path))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        change(&root)

        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: path, options: .atomic)
        // The atomic write creates a new file, so permissions must be tightened again.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: path.path)

        reload()
    }

    /// Settings for one provider; unconfigured providers default to enabled with no options,
    /// so everything works out of the box.
    func forProvider(_ id: String) -> ProviderSettings {
        providers[id] ?? ProviderSettings(enabled: true)
    }

    // MARK: - Template

    /// Writes a template on first run for the user to fill in. No-op if the file exists.
    ///
    /// Must not use `L()`: the template is written during `load()`, before `Settings.shared`
    /// finishes initializing, so `L()` reading shared would re-enter static initialization.
    /// No config exists yet anyway — check the system language directly.
    static func writeTemplateIfMissing() {
        guard !FileManager.default.fileExists(atPath: path.path) else { return }
        let zh = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
        let template = zh ? """
        {
          "_说明": "保存即生效，不用重启。删掉某个来源的 enabled 或设为 false 即可隐藏它。language: auto=跟随系统, zh, en。",
          "pollMinutes": 20,
          "language": "auto",

          "providers": {
            "claude-code": {
              "enabled": true,
              "_说明": "自动发现 ~/.claude 和 ~/.claude-* 配置目录，无需额外配置。"
            },
            "claude-swap": {
              "enabled": true,
              "_说明": "读 claude-swap（cswap）的 ~/.claude-swap-backup 缓存，无需额外登录。和 Claude Code 目录同 org 时自动去重，用 cswap 这份（省接口额度）。"
            },
            "codex": {
              "enabled": true,
              "_说明": "读 ~/.codex/auth.json，无需额外配置。个人版看百分比窗口，business/team 看支出额度。"
            },
            "litellm": {
              "enabled": false,
              "baseURL": "",
              "keys": [],
              "_说明": "自建 LiteLLM 网关。填上 baseURL，在 keys 里每个 key 写一项 {\"name\": \"work\", \"apiKey\": \"sk-…\"}（name 可省，菜单里显示用），把 enabled 改成 true。没填 keys 时读环境变量 LITELLM_BASE_URL / LITELLM_API_KEY。"
            }
          }
        }

        """ : """
        {
          "_note": "Changes apply on save, no restart needed. Set a provider's enabled to false (or delete it) to hide it. language: auto = follow system, zh, en.",
          "pollMinutes": 20,
          "language": "auto",

          "providers": {
            "claude-code": {
              "enabled": true,
              "_note": "Auto-discovers ~/.claude and ~/.claude-* config directories; no setup needed."
            },
            "claude-swap": {
              "enabled": true,
              "_note": "Reads claude-swap (cswap)'s ~/.claude-swap-backup cache; no extra login. Deduplicated with Claude Code directories sharing an org — cswap's copy wins (saves usage-endpoint budget)."
            },
            "codex": {
              "enabled": true,
              "_note": "Reads ~/.codex/auth.json; no setup needed. Personal plans show percentage windows, business/team shows spend quota."
            },
            "litellm": {
              "enabled": false,
              "baseURL": "",
              "keys": [],
              "_note": "Self-hosted LiteLLM gateway. Fill in baseURL, add one entry per key under keys, e.g. {\"name\": \"work\", \"apiKey\": \"sk-…\"} (name is optional, shown in the menu), then set enabled to true. With no keys, env vars LITELLM_BASE_URL / LITELLM_API_KEY are used."
            }
          }
        }

        """
        do {
            try FileManager.default.createDirectory(
                at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try template.write(to: path, atomically: true, encoding: .utf8)
            // This file will hold API keys — keep it unreadable to other users on the machine.
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: path.path)
        } catch {
            // If the write fails, fall back to defaults; the app still works.
        }
    }

    /// The user may create the config by hand or copy it from elsewhere, so permissions
    /// may be wrong. It holds API keys — tighten once at startup.
    static func tightenPermissionsIfNeeded() {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path.path),
              let perms = attrs[.posixPermissions] as? NSNumber,
              perms.int16Value & 0o077 != 0            // group/other has any permission
        else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    /// One-time carry-over from the pre-rename "AI Usage Bar" (≤ v0.6.0): config/cache
    /// dirs and the UserDefaults the old bundle ID owned. Must run before anything reads them.
    /// ponytail: drop once nobody upgrades from ≤ v0.6.0.
    static func migrateFromLegacyName() {
        let fm = FileManager.default
        let configDir = path.deletingLastPathComponent()
        let cacheBase = AppHome.url.appendingPathComponent(".cache")
        let moves = [
            (configDir.deletingLastPathComponent().appendingPathComponent("ai-usage-bar"), configDir),
            (cacheBase.appendingPathComponent("ai-usage-bar"), cacheBase.appendingPathComponent("headroom")),
        ]
        for (old, new) in moves where fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: new.path) {
            try? fm.moveItem(at: old, to: new)
        }

        guard let old = UserDefaults(suiteName: "dev.popring.ai-usage-bar") else { return }
        for key in ["followDesktopTeam", "quotaAlertedKeys"]
        where UserDefaults.standard.object(forKey: key) == nil {
            if let value = old.object(forKey: key) { UserDefaults.standard.set(value, forKey: key) }
        }
    }
}
