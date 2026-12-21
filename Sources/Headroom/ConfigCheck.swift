import Foundation

/// Config problems that would otherwise be silent: a config.json that doesn't parse,
/// LiteLLM entries that resolve to nothing, aliases that match no account, a leftover pin,
/// a client choice that isn't one or has nothing to follow.
/// `--dump` prints all of it and exits 1 on an error; the menu shows the first error.
enum ConfigCheck {
    struct Finding {
        let isError: Bool
        let text: String
        /// Prefixes stay English in both UI languages so an agent can grep for them.
        var line: String { (isError ? "error: " : "warning: ") + text }
    }

    static func run(accounts: [Account]) -> (resolution: [String], findings: [Finding]) {
        let settings = Settings.shared
        let path = Settings.path.path
        var findings: [Finding] = []
        var resolution: [String]

        if let reason = settings.loadError {
            resolution = [L("配置：\(path)（解析失败，按默认值运行）", "Config: \(path) (didn't parse; running on defaults)")]
            findings.append(Finding(isError: true, text: L(
                "config.json 解析失败：\(reason)。修好之前里面的设置都不生效",
                "config.json didn't parse: \(reason). Nothing in it applies until it's fixed")))
        } else if FileManager.default.fileExists(atPath: path) {
            resolution = [L("配置：\(path)（已解析）", "Config: \(path) (parsed)")]
        } else {
            resolution = [L("配置：\(path)（不存在，按默认值运行）", "Config: \(path) (not found; running on defaults)")]
        }

        if ProviderRegistry.provider(id: "litellm") != nil {
            let litellm = LiteLLMProvider.diagnose(accounts: accounts)
            resolution += litellm.resolution
            findings += litellm.findings
        } else {
            resolution.append(L("LiteLLM：已关闭", "LiteLLM: disabled"))
        }

        let client = ClaudeClient.current
        resolution.append(settings.claudeClient != nil
            ? L("Claude 客户端：\(client.rawValue)（config.json 的 claudeClient）",
                "Claude client: \(client.rawValue) (claudeClient in config.json)")
            : L("Claude 客户端：\(client.rawValue)（没有可用的 claudeClient，自动判断：装了 cswap 用 cli，否则桌面端登录过用 desktop）",
                "Claude client: \(client.rawValue) (no valid claudeClient; picked automatically: cli with cswap installed, otherwise desktop when Claude Desktop is signed in)"))
        if let raw = settings.claudeClientRaw, settings.claudeClient == nil {
            findings.append(Finding(isError: true, text: L(
                "claudeClient 写的是 \"\(raw)\"，只能是 \"desktop\" 或 \"cli\"；现在按自动判断的 \(client.rawValue) 运行",
                "claudeClient is \"\(raw)\"; it must be \"desktop\" or \"cli\". Running as \(client.rawValue), the automatic pick")))
        }
        if client == .desktop, DesktopApp.state() == nil {
            findings.append(Finding(isError: false, text: L(
                "claudeClient 是 desktop，但 \(DesktopApp.configFile.path) 里读不到当前 team（lastActiveOrgUuid）；跟随退回默认登录 ~/.claude.json。没装或没登录桌面端就改成 \"cli\"",
                "claudeClient is desktop, but \(DesktopApp.configFile.path) has no current team (lastActiveOrgUuid); following falls back to the default login in ~/.claude.json. Without Claude Desktop signed in, set it to \"cli\"")))
        }
        for wrong in settings.wrongTypes {
            findings.append(Finding(isError: true, text: L(
                "\(wrong.key) 的值类型不对，要的是 \(wrong.expected)；这一项现在按没写处理",
                "\(wrong.key) has the wrong type; it must be \(wrong.expected). It is being treated as unset")))
        }
        for key in settings.unknownKeys {
            findings.append(Finding(isError: false, text: L(
                "config.json 里的 \(key) 没有任何地方读它（拼错了？）。顶层可用的键：pollMinutes、language、aliases、providers、claudeClient、syncDesktopSessions、followInUse、autoSwitch、checkUpdates；自己的备注用 _ 开头",
                "nothing reads \(key) in config.json (a typo?). Top-level keys: pollMinutes, language, aliases, providers, claudeClient, syncDesktopSessions, followInUse, autoSwitch, checkUpdates; start your own notes with _")))
        }
        if let inUse = AccountSelection.inUse(among: accounts) {
            resolution.append(L("在用：\(inUse.displayName)  [\(inUse.key)]", "In use: \(inUse.displayName)  [\(inUse.key)]"))
        } else {
            resolution.append(L("在用：菜单里没有对得上的账号，菜单栏显示最紧的那个",
                                "In use: no account on show matches, so the menu bar shows the tightest one"))
        }

        let keys = Set(accounts.map(\.key))
        for alias in settings.aliases.keys.sorted() where !keys.contains(alias) {
            let hint = alias.hasPrefix("litellm:")
                ? L("LiteLLM 账号现在是 litellm:<id>（id = key 的末 4 位），对照上面列出的 key 改",
                    "LiteLLM accounts are now litellm:<id> (id = the key's last 4 chars); see the keys listed above")
                : L("账号 key 就是下面每个账号后面 [...] 里那串（来源关了或没登录也会这样）",
                    "account keys are the [...] tags printed below (a disabled or logged-out source also causes this)")
            findings.append(Finding(isError: false, text: L(
                "aliases[\"\(alias)\"] 匹配不到任何账号；\(hint)",
                "aliases[\"\(alias)\"] matches no account; \(hint)")))
        }
        if UserDefaults.standard.string(forKey: "pinnedAccountKey") != nil {
            findings.append(Finding(isError: false, text: L(
                "钉住账号的功能在 0.10.0 去掉了：菜单栏显示「我在用」那个客户端当前的账号，之前钉住的设置不再生效。清掉这条提示：defaults delete dev.popring.headroom pinnedAccountKey",
                "pinning an account to the menu bar was removed in 0.10.0: the menu bar shows the account the client under \"I'm using\" is on, and the saved pin no longer applies. Clear this notice with: defaults delete dev.popring.headroom pinnedAccountKey")))
        }
        return (resolution, findings)
    }
}
