import Foundation

/// Config problems that would otherwise be silent: a config.json that doesn't parse,
/// LiteLLM entries that resolve to nothing, aliases or a pin that match no account.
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
        if let pinned = UserDefaults.standard.string(forKey: "pinnedAccountKey"), !keys.contains(pinned) {
            findings.append(Finding(isError: false, text: L(
                "菜单栏钉住的账号 \(pinned) 匹配不到任何账号，菜单栏已回到自动；在菜单里点账号名重新钉",
                "the account pinned to the menu bar (\(pinned)) matches no account, so the menu bar is back on Auto; click an account name in the menu to pin again")))
        }
        return (resolution, findings)
    }
}
