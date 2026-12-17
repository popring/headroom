import AppKit

/// Menu bar icon and its dropdown menu.
final class StatusBarController: NSObject, NSMenuDelegate {

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var accounts: [Account] = []
    private var timer: Timer?
    private var isRefreshing = false
    private var isMenuOpen = false
    /// Accounts that had problems in the last refresh (key → result), shown inline under each account.
    private var refreshIssues: [String: RefreshResult] = [:]
    private var defaultDirWatcher: FileWatcher?
    private var desktopConfigWatcher: FileWatcher?
    private var swapStateWatcher: FileWatcher?
    /// config.json edited by hand or by an AI agent applies without touching the menu.
    private var configWatcher: FileWatcher?
    /// Last follow target, to distinguish an actual team switch from routine state-file writes.
    private var lastFollowTargetKey: String?

    private lazy var settingsController: SettingsWindowController = {
        let controller = SettingsWindowController()
        controller.onSave = { [weak self] in self?.applyConfigChange() }
        controller.onTeamAdded = { [weak self] in self?.refresh() }
        return controller
    }()

    override init() {
        super.init()
        menu.delegate = self
        // Info rows have no action; AppKit's auto-enabling would treat them as disabled
        // and render them gray/translucent. Turn it off and control enabled explicitly.
        menu.autoenablesItems = false
        statusItem.menu = menu
        reload()
        lastFollowTargetKey = followTargetKey
        refresh()
        restartTimer()
        watchInUseSignals()
        configWatcher = FileWatcher(path: Settings.path.path) { [weak self] in
            self?.reloadConfigClicked()
        }
    }

    /// The files that say which account is in use (`AccountSelection.inUse` reads them):
    /// - Claude Desktop's config.json, rewritten when the team is switched in the app.
    /// - cswap's sequence.json, rewritten on every slot switch.
    /// - The default dir's state file `~/.claude.json`: the fallback for both clients, and
    ///   where Claude Code writes its usage cache.
    private func watchInUseSignals() {
        desktopConfigWatcher = FileWatcher(path: DesktopApp.configFile.path) { [weak self] in
            self?.inUseSignalChanged()
        }
        swapStateWatcher = FileWatcher(path: ClaudeSwapProvider.liveStateFile.path) { [weak self] in
            self?.inUseSignalChanged()
        }
        let state = UsageReader.stateFile(for: UsageReader.home.appendingPathComponent(".claude"))
            ?? UsageReader.home.appendingPathComponent(".claude.json")
        defaultDirWatcher = FileWatcher(path: state.path) { [weak self] in
            self?.inUseSignalChanged()
        }
    }

    /// Key used to detect whether the follow target changed.
    private var followTargetKey: String? { followedAccount?.key ?? defaultLoginOrgKey }

    /// Any signal fired. Most writes to these files aren't a switch (Desktop saves
    /// window state, Claude Code its usage cache) — pick up fresh numbers; only a real
    /// switch needs extra work.
    private func inUseSignalChanged() {
        reload()
        if isMenuOpen { rebuildMenu() }

        guard followTargetKey != lastFollowTargetKey else { return }
        lastFollowTargetKey = followTargetKey
        // The team just switched to may have very old data; refresh it.
        if let followed = followedAccount, followed.isStale {
            refresh()
        }
    }

    /// Poll interval comes from config; rebuild the timer after a config reload.
    /// Floor of 5 minutes: /usage only re-fetches about every 5 minutes, so polling more often is wasted.
    private func restartTimer() {
        timer?.invalidate()
        let minutes = max(5, Settings.shared.pollMinutes)
        timer = Timer.scheduledTimer(withTimeInterval: Double(minutes) * 60,
                                     repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    // MARK: - Data

    /// Re-reads local state only; no network requests.
    private func reload() {
        accounts = ProviderRegistry.readAllAccounts()
        updateTitle()
    }

    /// Ask each provider to refresh, then re-read. Only refreshes the accounts that will be
    /// shown — no wasted call on a hidden default dir.
    private func refresh() {
        guard !isRefreshing else { return }
        reload()
        let targets = visibleAccounts
        guard !targets.isEmpty else { return }

        isRefreshing = true
        updateTitle()

        ProviderRegistry.refresh(targets) { [weak self] results in
            guard let self else { return }
            self.isRefreshing = false

            self.refreshIssues = results.filter { _, r in
                switch r {
                case .failed, .needsLogin: return true
                default: return false
                }
            }

            self.reload()
            // Alert proactively when the team in use is nearly full; don't wait for the user to discover 100%.
            QuotaAlert.check(focused: self.pinnedOrFollowed, all: self.visibleAccounts)
            // Update in place while the menu is open so the user isn't staring at stale numbers.
            if self.isMenuOpen { self.rebuildMenu() }
        }
    }

    // MARK: - Menu bar title

    /// Key of the pinned account; nil = auto (show the tightest one).
    ///
    /// Scenario: one team hits its limit and you switch to another team to keep working —
    /// the "tightest" is forever the maxed-out one, so the title sticks at 100% and carries
    /// no information. Clicking an account name in the menu pins the one in use.
    private var pinnedKey: String? {
        get { UserDefaults.standard.string(forKey: "pinnedAccountKey") }
        set { UserDefaults.standard.set(newValue, forKey: "pinnedAccountKey") }
    }

    /// Follow mode: the menu bar auto-pins to the account in use. Manual pin beats follow;
    /// with nothing in use on show, fall back to auto. (The stored key predates the
    /// desktop / cli choice.)
    private var followInUse: Bool {
        get { UserDefaults.standard.object(forKey: "followDesktopTeam") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "followDesktopTeam") }
    }

    /// The default dir's org; only used to notice a switch when nothing on show matches it.
    private var defaultLoginOrgKey: String? {
        accounts.first { $0.isDefaultDir && $0.isLoggedIn }?.orgKey
    }

    /// The account the chosen client (`ClaudeClient`) is on.
    private var inUseAccount: Account? { AccountSelection.inUse(among: accounts) }

    /// The account the menu bar tracks in follow mode.
    private var followedAccount: Account? { followInUse ? inUseAccount : nil }

    /// The account in focus: manual pin first, then follow; nil = auto mode.
    private var pinnedOrFollowed: Account? {
        (visibleAccounts.first { $0.key == pinnedKey }) ?? followedAccount
    }

    /// Menu bar label: the product (Claude / Codex / LiteLLM), or — when that product has
    /// several accounts on show — the account itself, so "which one am I on" reads at a glance.
    private func barName(_ account: Account) -> String {
        let isClaude = { (a: Account) in a.providerID.hasPrefix("claude-") }
        let product = isClaude(account) ? "Claude"
            : ProviderRegistry.all.first { $0.id == account.providerID }?.displayName ?? account.label
        let siblings = visibleAccounts.filter {
            isClaude(account) ? isClaude($0) : $0.providerID == account.providerID
        }
        guard siblings.count > 1 else { return product }
        let name = account.displayName
        return name.count > 14 ? name.prefix(13) + "…" : name
    }

    /// The account the menu bar title shows: pinned or followed, else the tightest one.
    private var barAccount: Account? {
        pinnedOrFollowed ?? visibleAccounts.max {
            ($0.tightestWindow?.percent ?? -1) < ($1.tightestWindow?.percent ?? -1)
        }
    }

    /// By default show the tightest window across all accounts; if pinned/followed, only that one.
    private func updateTitle() {
        // The pinned account may have logged out or been disabled in config; fall back to follow/auto.
        let owner = barAccount
        let window = owner?.tightestWindow
        // No toolTip on the status button: this runs on every watcher reload, and re-setting a
        // status item's toolTip while it's showing leaves the bubble stuck on screen. The menu
        // already marks the pinned (✓) and followed (–) account.

        let name = owner.map(barName) ?? "Headroom"
        let text: String
        if isRefreshing {
            text = "\(name) …"
        } else if let window {
            text = "\(name) \(Int(window.percent.rounded()))%"
        } else {
            text = "\(name) —"
        }

        let color: NSColor = {
            guard let p = window?.percent else { return .secondaryLabelColor }
            if p >= 90 { return .systemRed }
            if p >= 70 { return .systemOrange }
            return .labelColor
        }()

        statusItem.button?.attributedTitle = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: color,
            ]
        )
    }

    // MARK: - Menu

    /// Rebuilt on every open so relative times ("3 min ago") stay fresh.
    /// Also refreshes when data is older than /usage's refresh window — background polling
    /// defaults to 1 hour, so "fresh numbers on open" mostly relies on this.
    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        reload()
        // Also refresh when some account has never been fetched (cacheAge nil, e.g. a just-added team).
        let accounts = visibleAccounts
        let ages = accounts.compactMap(\.cacheAge)
        if ages.count < accounts.count || (ages.max() ?? .infinity) > Refresher.refreshWindow {
            refresh()
        }
        rebuildMenu()
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
    }

    private var visibleAccounts: [Account] { AccountSelection.visible(accounts) }

    private func rebuildMenu() {
        menu.removeAllItems()

        // A broken config otherwise just looks unconfigured; say so, details in --dump.
        let configErrors = ConfigCheck.run(accounts: accounts).findings.filter(\.isError)
        if let first = configErrors.first {
            let text = first.text.count > 90 ? first.text.prefix(89) + "…" : first.text
            let more = configErrors.count > 1
                ? L("（还有 \(configErrors.count - 1) 条）", " (+\(configErrors.count - 1) more)") : ""
            let item = info("⚠ " + text + more, size: 11, color: .systemOrange)
            item.toolTip = (configErrors.map(\.text) + [L("详情：Headroom --dump", "Details: Headroom --dump")])
                .joined(separator: "\n")
            menu.addItem(item)
            menu.addItem(.separator())
        }

        let shown = visibleAccounts
        if shown.isEmpty {
            menu.addItem(info(L("没有已登录的账号", "No logged-in accounts"), size: 12))
            menu.addItem(info(L("先跑 claude 登录，或建 ~/.claude-<名字> 目录",
                               "Run claude to log in, or create a ~/.claude-<name> directory"), size: 11))
        } else {
            // Group by provider only when there are several; a single provider skips the noise.
            let providers = ProviderRegistry.all.filter { p in
                shown.contains { $0.providerID == p.id }
            }
            // Hierarchy: a separator between groups, the group title flush left in small
            // tracked caps, and everything in the group indented one level under it.
            let grouped = providers.count > 1
            // A long menu runs off a laptop screen, so only the accounts being watched —
            // the one in use and the one in the menu bar — get a row per window; the rest
            // are one line each.
            let inUse = inUseAccount
            let expanded = Set([inUse?.key, barAccount?.key].compactMap { $0 })
            let column = (shown.map { Self.nameWidth($0.displayName) }.max() ?? 0) + 14
            for (index, provider) in providers.enumerated() {
                if grouped {
                    if index > 0 { menu.addItem(.separator()) }
                    menu.addItem(sectionTitle(provider.displayName))
                }
                let firstRow = menu.numberOfItems
                for account in shown where account.providerID == provider.id {
                    addAccount(account, expanded: expanded.contains(account.key), inUse: inUse, column: column)
                }
                if grouped {
                    menu.items[firstRow...].forEach { $0.indentationLevel = 1 }
                }
            }
        }

        menu.addItem(.separator())

        // Data age as one global line — accounts refresh together, no need to repeat per group.
        // A stale account (usually one whose refresh keeps failing) is named instead of
        // dragging the age of every freshly refreshed account down with it.
        let stale = shown.filter(\.isStale)
        let fresh = shown.filter { !$0.isStale }
        if let age = (fresh.isEmpty ? shown : fresh).compactMap(\.cacheAge).max() {
            var text = L("数据 ", "Data ") + Fmt.ago(age)
            if !stale.isEmpty {
                let names = stale.map { $0.displayName }.joined(separator: ", ")
                text += fresh.isEmpty ? L(" · 已过期", " · stale") : L(" · \(names) 已过期", " · \(names) stale")
            }
            menu.addItem(info(text, size: 11, color: stale.isEmpty ? .tertiaryLabelColor : .systemOrange))
        }
        let refreshItem = NSMenuItem(
            title: isRefreshing ? L("刷新中…", "Refreshing…") : L("立即刷新", "Refresh Now"),
            action: #selector(refreshClicked), keyEquivalent: "r")
        refreshItem.target = self
        refreshItem.isEnabled = !isRefreshing
        menu.addItem(refreshItem)

        // The switch for this lives in a submenu, so a failure has to be said out here.
        if let problem = DesktopSessionSync.lastFailure {
            let text = L("会话没在同步：", "Sessions aren't syncing: ") + problem
            let item = info("⚠ " + (text.count > 90 ? text.prefix(89) + "…" : text), size: 11, color: .systemOrange)
            item.toolTip = text
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(optionsItem())

        let settingsItem = NSMenuItem(title: L("设置…", "Settings…"),
                                      action: #selector(settingsClicked), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: L("退出 Headroom \(AppInfo.version)", "Quit Headroom \(AppInfo.version)"),
                              action: #selector(quitClicked), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    /// What gets set once and left alone, behind one row: the client in use, follow, that
    /// client's own switch, and the config reload. The row names the client, so the
    /// current mode still reads without opening it.
    private func optionsItem() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        var title = L("选项", "Options")

        let client = ClaudeClient.current
        if accounts.contains(where: { $0.providerID.hasPrefix("claude-") }) || DesktopApp.state() != nil {
            let choices: [(ClaudeClient, String, String)] = [
                (.desktop, L("Claude 桌面端", "Claude Desktop"),
                 L("跟随桌面端当前的 team。team 只能在桌面端里切，额度快满时发通知告诉你切到哪个。",
                   "Follows the team Claude Desktop is on. Only the app can switch its team, so near"
                       + " a limit you get a notification naming the team to switch to.")),
                (.cli, L("命令行（Claude Code CLI）", "Claude Code CLI"),
                 L("跟随 cswap 当前的槽位（没装 cswap 就是默认登录）。点账号即切号，额度快满可自动切。",
                   "Follows the cswap slot (or the default login without cswap). Click an account to"
                       + " switch to it; auto-switch near limits is available.")),
            ]
            for (choice, name, tip) in choices {
                let item = NSMenuItem(title: name, action: #selector(clientClicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = choice.rawValue
                item.state = choice == client ? .on : .off
                item.toolTip = tip
                submenu.addItem(item)
                if choice == client { title = L("我在用：\(name)", "I'm using: \(name)") }
            }
            submenu.addItem(.separator())
        }

        let followItem = NSMenuItem(title: L("跟随当前在用账号", "Follow the account in use"),
                                    action: #selector(followClicked), keyEquivalent: "")
        followItem.target = self
        followItem.state = followInUse ? .on : .off
        followItem.toolTip = L("菜单栏自动固定到「我在用」那个客户端当前的账号，切换后几秒内跟上。手动固定的账号优先。",
                               "Pins the menu bar to the account the client picked under \"I'm using\" is on;"
                                   + " follows a switch within seconds. A manually pinned account takes priority.")
        submenu.addItem(followItem)

        if client == .desktop {
            // Desktop's team can't be switched from outside, so auto-switch has nothing to
            // offer here; session mirroring is the Desktop-only counterpart.
            if DesktopApp.state() != nil {
                let syncItem = NSMenuItem(title: L("会话列表同步到其他 team", "Mirror Code sessions to other teams"),
                                          action: #selector(sessionSyncClicked), keyEquivalent: "")
                syncItem.target = self
                syncItem.state = DesktopSessionSync.enabled ? .on : .off
                syncItem.toolTip = L("桌面端的 Code 会话列表按 team 分开存，切 team 后看不到之前的会话。"
                                         + "打开后把当前 team 的会话记录复制到你的其他 team，切过去就已经在了；"
                                         + "只往其他 team 写，不动当前 team，不用重启桌面端。已归档的不复制，删除会跟着删。",
                                     "Claude Desktop keeps a separate Code session list per team, so earlier"
                                         + " sessions disappear when you switch. This copies the current team's"
                                         + " session records into your other teams, ready when you get there. It only"
                                         + " writes to the other teams, never the current one, so Desktop needs no"
                                         + " restart. Archived sessions aren't copied; deletions follow.")
                submenu.addItem(syncItem)
            }
        } else if accounts.contains(where: { $0.providerID == "claude-swap" }) {
            var autoTitle = L("额度快满时自动切号", "Auto-switch near limits")
            if CswapAuto.enabled, CswapAuto.runningElsewhere {
                autoTitle += L("（已有其他 cswap 在管）", " (another cswap is handling it)")
            }
            let autoItem = NSMenuItem(title: autoTitle, action: #selector(autoSwitchClicked),
                                      keyEquivalent: "")
            autoItem.target = self
            autoItem.state = CswapAuto.enabled ? .on : .off
            autoItem.toolTip = L("后台跑 cswap auto。阈值和要盯的模型在 cswap 里设，"
                                     + "例：cswap config set autoswitch.model Fable",
                                 "Runs cswap auto in the background. Threshold and watched models"
                                     + " live in cswap, e.g. cswap config set autoswitch.model Fable")
            submenu.addItem(autoItem)
        } else if !CswapAuto.isInstalled {
            let installItem = NSMenuItem(title: L("额度快满时自动切号（需要先装 cswap）…",
                                                  "Auto-switch near limits (needs cswap)…"),
                                         action: #selector(installCswapClicked), keyEquivalent: "")
            installItem.target = self
            submenu.addItem(installItem)
        }

        submenu.addItem(.separator())

        // Hand-editing the JSON is still supported (the panel only covers common options), so keep the reload entry.
        let reloadItem = NSMenuItem(title: L("重新加载配置", "Reload Config"),
                                    action: #selector(reloadConfigClicked), keyEquivalent: "l")
        reloadItem.target = self
        reloadItem.toolTip = Settings.path.path
        submenu.addItem(reloadItem)

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        item.isEnabled = true
        return item
    }

    private static let nameFont = NSFont.systemFont(ofSize: 13, weight: .semibold)

    private static func nameWidth(_ name: String) -> CGFloat {
        (name as NSString).size(withAttributes: [.font: nameFont]).width
    }

    private static func usageColor(_ percent: Double, normal: NSColor) -> NSColor {
        percent >= 90 ? .systemRed : percent >= 70 ? .systemOrange : normal
    }

    /// One account: its name, with everything that fits beside it on the same row.
    /// `expanded` adds a bar per window underneath; otherwise the windows are the
    /// row's summary and their reset times move to the tooltip.
    private func addAccount(_ account: Account, expanded: Bool, inUse: Account?, column: CGFloat) {
        // Fixed order (5h → 7d overall → 7d per-model → budget), not by usage — an order
        // that jumps around can't be compared across opens.
        let windows = account.windows.sorted {
            ($0.sortRank, $0.label) < ($1.sortRank, $1.label)
        }
        let showBars = expanded && windows.count > 1 && account.spend == nil
            && windows.contains { $0.percent > 0 }

        var warning: String?
        var summary: [(text: String, color: NSColor)] = []
        var details: [String] = []

        // A failed fetch with last-known numbers (cswap keeps them through a 429): usage
        // only rises within a window, so they're a valid lower bound — show them, flagged.
        if let error = account.error, !windows.isEmpty {
            let note = error.contains("429") ? L("限流中", "rate-limited") : error
            let full = "⚠ " + note + (account.cacheAge.map { " · " + L("数据 ", "data ") + Fmt.ago($0) } ?? "")
            warning = showBars ? full : "⚠"
            if !showBars { details.append(full) }
        }

        if let error = account.error, windows.isEmpty {
            summary.append((error, .secondaryLabelColor))
        } else if let spend = account.spend {
            // Spend with no cap (LiteLLM key without max_budget): there's no percentage.
            summary.append((spend.line, .secondaryLabelColor))
        } else if !windows.contains(where: { $0.percent > 0 }) {
            summary.append((L("未使用", "unused"), .tertiaryLabelColor))
            details += windows.map { "\($0.displayName) 0% · \(L("重置 ", "resets "))\(Fmt.until($0.resetsAt))" }
        } else if !showBars {
            for window in windows {
                let pct = Int(window.percent.rounded())
                // Padded where rows of several windows sit under each other.
                summary.append((String(format: windows.count > 1 ? "%@ %2d%%" : "%@ %d%%", window.shortName, pct),
                                Self.usageColor(window.percent, normal: .secondaryLabelColor)))
                details.append("\(window.displayName) \(pct)% · \(L("重置 ", "resets "))\(Fmt.until(window.resetsAt))")
            }
        }
        if let extra = account.extraUsage, extra.hasBuffer {
            summary.append((extra.isCredits
                ? String(format: "%g / %g credits", extra.used, extra.limit)
                : String(format: "$%.2f / $%.0f", extra.used, extra.limit), .secondaryLabelColor))
        }

        // Names end at a tab stop shared by every account, so the summaries line up.
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .left, location: column)]
        let small = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let title = NSMutableAttributedString(
            string: account.displayName,
            attributes: [.font: Self.nameFont, .foregroundColor: NSColor.labelColor])
        func append(_ text: String, _ color: NSColor) {
            title.append(NSAttributedString(string: text, attributes: [.font: small, .foregroundColor: color]))
        }
        if warning != nil || !summary.isEmpty { append("\t", .labelColor) }
        for (index, piece) in summary.enumerated() {
            if index > 0 { append(" · ", .tertiaryLabelColor) }
            append(piece.text, piece.color)
        }
        // After the numbers, so a flagged row's columns still line up with its neighbours'.
        if let warning { append((summary.isEmpty ? "" : " ") + warning, .systemOrange) }
        title.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: title.length))

        // Clicking the account name pins/unpins it to the menu bar (✓ = pinned, – = follow target).
        let header = NSMenuItem(title: title.string, action: #selector(pinClicked(_:)),
                                keyEquivalent: "")
        header.target = self
        header.representedObject = account.key
        header.state = account.key == pinnedKey ? .on
            : (pinnedKey == nil && account.key == followedAccount?.key ? .mixed : .off)
        header.attributedTitle = title
        header.isEnabled = true

        var hint = followInUse
            ? L("点击后菜单栏只显示这个账号；再点一次恢复跟随",
                "Click to show only this account in the menu bar; click again to undo (back to Follow)")
            : L("点击后菜单栏只显示这个账号；再点一次恢复自动",
                "Click to show only this account in the menu bar; click again to undo (back to Auto)")
        if let slot = swapSlot(for: account) {
            hint = ClaudeClient.current == .cli
                ? L("点击把 Claude Code CLI 切到这个号（cswap switch \(slot.localID)），菜单栏跟着切",
                    "Click to switch Claude Code CLI to this account (cswap switch \(slot.localID));"
                        + " the menu bar follows")
                : L("桌面端的 team 要在桌面端里切，切过去菜单栏会跟着切",
                    "Switch teams inside Claude Desktop; the menu bar follows")
        }
        header.toolTip = (details.isEmpty ? "" : details.joined(separator: "\n") + "\n\n") + hint
        menu.addItem(header)

        if showBars {
            for window in windows {
                let mark = AccountSelection.isMarked(window, of: account, inUse: inUse) ? "●" : " "
                let pct = String(format: "%3d%%", Int(window.percent.rounded()))
                let line = "  \(mark) \(Fmt.bar(window.percent, width: 8)) \(pct)  \(window.displayName) · \(Fmt.until(window.resetsAt))"
                menu.addItem(info(line, size: 11, mono: true,
                                  color: Self.usageColor(window.percent, normal: .labelColor)))
            }
        }

        addRefreshIssue(for: account)
    }

    /// Issues from the last refresh, attached under the account. Dead logins get a
    /// clickable fix entry; other failures just state the reason.
    private func addRefreshIssue(for account: Account) {
        switch refreshIssues[account.key] {
        case .needsLogin(let message):
            menu.addItem(info("   ⚠ \(message)" + L("，数据停在上面那份", " — showing last fetched data"),
                              size: 11, color: .systemOrange))
            guard account.providerID == "claude-code" else { break }
            let fix = NSMenuItem(title: "   ⟳ " + L("在终端重新登录…", "Re-login in Terminal…"),
                                 action: #selector(reloginClicked(_:)), keyEquivalent: "")
            fix.target = self
            fix.representedObject = account.localID
            fix.toolTip = String(format: L("打开终端跑 claude auth login（%@），浏览器授权完成后回来点「立即刷新」",
                                           "Opens Terminal to run claude auth login (%@); after authorizing in the browser, come back and click \"Refresh Now\""),
                                 account.label)
            menu.addItem(fix)
        case .failed(let message):
            menu.addItem(info("   ⚠ " + L("刷新失败：", "Refresh failed: ") + message,
                              size: 11, color: .systemOrange))
        default:
            break
        }
    }

    /// Display-only row. **Must set `isEnabled = true`** — otherwise AppKit renders it as
    /// disabled (gray/translucent). The menu has autoenablesItems off, so this value isn't
    /// overridden, and having no action means clicking it does nothing anyway.
    private func sectionTitle(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(
            string: text.uppercased(),
            attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .bold),
                .kern: 1.2,
                .foregroundColor: NSColor.tertiaryLabelColor,
            ])
        item.isEnabled = false
        return item
    }

    private func info(_ text: String, size: CGFloat = 12,
                      mono: Bool = false, color: NSColor = .secondaryLabelColor) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(
            string: text,
            attributes: [
                .font: mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
                            : NSFont.systemFont(ofSize: size),
                .foregroundColor: color,
            ])
        item.isEnabled = true
        return item
    }

    // MARK: - Actions

    @objc private func refreshClicked() { refresh() }

    /// Writes a .command file and hands it to Terminal to run `claude auth login`.
    /// Not AppleScript-driving Terminal — that would trigger an extra Automation permission prompt.
    @objc private func reloginClicked(_ sender: NSMenuItem) {
        guard let dirPath = sender.representedObject as? String else { return }
        let dirName = URL(fileURLWithPath: dirPath).lastPathComponent

        var lines = [
            "#!/bin/zsh",
            #"export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH""#,
        ]
        if dirName != ".claude" {
            lines.append("export CLAUDE_CONFIG_DIR=\"$HOME/\(dirName)\"")
        }
        let echoIntro = String(
            format: L("==> 重新登录 %@：浏览器会弹授权页，选对 team 后回到这里",
                      "==> Re-login %@: the browser will open an auth page; pick the right team, then come back here"),
            dirName)
        let echoOutro = L("==> 完成。回菜单栏点「立即刷新」，本窗口可以关了",
                          "==> Done. Click \"Refresh Now\" in the menu bar; you can close this window")
        lines += [
            "echo '\(echoIntro)'",
            "claude auth login",
            "echo '\(echoOutro)'",
        ]

        let file = AppHome.url
            .appendingPathComponent(".cache/headroom")
            .appendingPathComponent("relogin\(dirName).command")
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file)
        } catch {
            NSSound.beep()
        }
    }

    /// The cswap slot behind a menu row: the row itself, or — since a same-org Claude Code
    /// dir hides its slot from the menu (see `visibleAccounts`) — the slot it stands in for.
    private func swapSlot(for account: Account) -> Account? {
        if account.providerID == "claude-swap" { return account }
        guard account.providerID == "claude-code" else { return nil }
        return accounts.first { $0.providerID == "claude-swap" && $0.sameOrg(as: account) }
    }

    /// Clicking an account makes it the one the menu bar shows. If cswap manages it, that
    /// means switching the CLI to it — follow then picks the switch up from sequence.json.
    /// Accounts nothing can switch to (Codex, gateway, a team with no slot) get pinned.
    @objc private func pinClicked(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let account = accounts.first(where: { $0.key == key }) else { return }
        guard let slot = swapSlot(for: account) else {
            pinnedKey = pinnedKey == key ? nil : key
            updateTitle()
            return
        }
        // Desktop's team can't be switched from here. With follow on, a pin would only
        // look like a switch that didn't happen — say where to switch instead.
        if ClaudeClient.current == .desktop {
            guard followInUse else {
                pinnedKey = pinnedKey == key ? nil : key
                updateTitle()
                return
            }
            pinnedKey = nil
            updateTitle()
            if account.key == inUseAccount?.key {
                showAlert(.informational, L("已经在这个 team", "Already on This Team"),
                          L("Claude 桌面端现在就在 \(account.displayName)，不用切",
                            "Claude Desktop is already on \(account.displayName)"))
            } else {
                showAlert(.informational, L("请在 Claude 桌面端里切", "Switch in Claude Desktop"),
                          L("桌面端的 team 只能在桌面端里切。切到 \(account.displayName) 之后，菜单栏会自动跟过去。\n\n"
                                + "想在这里点一下就切命令行的号，把「我在用」改成命令行。",
                            "Claude Desktop's team can only be switched inside the app. Switch to"
                                + " \(account.displayName) there and the menu bar follows.\n\n"
                                + "To switch the CLI's account with a click here, set \"I'm using\" to Claude Code CLI."))
            }
            return
        }
        // Let follow show it; with follow off, pin it so the click still lands.
        pinnedKey = followInUse ? nil : key
        updateTitle()
        guard !slot.isLiveSwapSlot else {
            showAlert(.informational, L("已经在用这个号", "Already on This Account"),
                      L("Claude Code CLI 现在就在 \(slot.displayName)（cswap 槽位 \(slot.localID)），不用切",
                        "Claude Code CLI is already on \(slot.displayName) (cswap slot \(slot.localID))"))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let why = CLI.failure(["cswap", "switch", slot.localID], timeout: 30) else { return }
            DispatchQueue.main.async {
                self.showAlert(.warning, L("切换失败", "Switch Failed"), why)
            }
        }
    }

    private func showAlert(_ style: NSAlert.Style, _ title: String, _ text: String) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func autoSwitchClicked() {
        CswapAuto.enabled.toggle()
    }

    @objc private func installCswapClicked() {
        CswapAuto.showInstallHelp()
    }

    @objc private func followClicked() {
        followInUse.toggle()
        lastFollowTargetKey = followTargetKey
        updateTitle()
    }

    @objc private func clientClicked(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? String else { return }
        writeSetting("claudeClient", choice)
    }

    @objc private func sessionSyncClicked() {
        writeSetting("syncDesktopSessions", !DesktopSessionSync.enabled)
    }

    /// The menu's own config.json switches. The file's watcher would apply the change a
    /// second later; apply now so the title doesn't lag the click.
    private func writeSetting(_ key: String, _ value: Any) {
        do {
            try Settings.set(key, to: value)
            applyConfigChange()
        } catch {
            showAlert(.warning, L("没存上", "Couldn't Save"), error.localizedDescription)
        }
    }

    @objc private func settingsClicked() {
        settingsController.show()
    }

    /// Config changes apply without restart: provider toggles, poll interval, and menu bar prefix take effect immediately.
    /// Also fired by the config.json watcher, so the menu item is only a manual fallback.
    @objc private func reloadConfigClicked() {
        Settings.reload()
        applyConfigChange()
    }

    /// Common follow-up after a config change (panel save / manual reload).
    private func applyConfigChange() {
        ClaudeClient.applyFeatures()
        lastFollowTargetKey = followTargetKey
        restartTimer()
        refreshIssues = [:]
        refresh()
    }

    /// The menu as text, one line per item (`--dump-menu`): ✓ on, – follow target,
    /// `·` a row with no action. For checking the menu without clicking it.
    func menuText() -> [String] {
        reload()
        rebuildMenu()
        func lines(_ menu: NSMenu, depth: Int) -> [String] {
            menu.items.flatMap { item -> [String] in
                let indent = String(repeating: "  ", count: item.indentationLevel + depth * 2)
                if item.isSeparatorItem { return ["  " + indent + "────"] }
                let state = item.state == .on ? "✓" : item.state == .mixed ? "–"
                    : item.action == nil && item.submenu == nil ? "·" : " "
                let row = "\(state) " + indent + item.title.replacingOccurrences(of: "\t", with: "  │ ")
                guard let submenu = item.submenu else { return [row] }
                return [row + "  ▸"] + lines(submenu, depth: depth + 1)
            }
        }
        return lines(menu, depth: 0)
    }

    @objc private func quitClicked() { NSApp.terminate(nil) }
}
