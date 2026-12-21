import AppKit
import ServiceManagement

/// Menu bar app entry point.
///
/// `.accessory` keeps it out of the Dock and Cmd-Tab — so even without a .app
/// bundle, plain `swift run` behaves like a proper menu bar app.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        controller = StatusBarController()
        enableLaunchAtLoginOnFirstRun()
        ClaudeClient.applyFeatures()
        // Desktop features need two permissions; walk a new install (or a new build,
        // which macOS treats as a new app) through whatever is missing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            DesktopSetup.runIfNeeded { self?.controller?.refreshAfterSetup() }
        }
        Updater.start { [weak self] release in self?.controller?.updateFound(release) }
    }

    /// A child process outlives its parent unless told otherwise.
    func applicationWillTerminate(_ notification: Notification) {
        CswapAuto.stop()
        DesktopSessionSync.stop()
    }

    /// Launch at login defaults to on — once. After that the Settings checkbox / System
    /// Settings own it, so a user who turned it off never gets it switched back on.
    /// Only for an installed copy: a build/ folder or a translocated download would
    /// register a path that later disappears.
    private func enableLaunchAtLoginOnFirstRun() {
        let key = "launchAtLoginDefaulted"
        guard !UserDefaults.standard.bool(forKey: key),
              Bundle.main.bundlePath.contains("/Applications/") else { return }
        try? SMAppService.mainApp.register()
        UserDefaults.standard.set(true, forKey: key)
    }
}

/// `--dump` / `--dump --refresh`: no UI, print parsed results to the terminal.
/// For verifying the data layer and debugging "the numbers in the menu look wrong".
/// Prints how the config resolved plus any `error:` / `warning:` lines, and exits 1 when
/// there's a config error so an agent's verify step fails loudly.
func runDump(refresh: Bool) -> Never {
    if refresh {
        let targets = ProviderRegistry.readAllAccounts().filter(\.isLoggedIn)
        print(String(format: L("刷新 %d 个账号…", "Refreshing %d account(s)…"), targets.count))
        let semaphore = DispatchSemaphore(value: 0)
        ProviderRegistry.refresh(targets) { results in
            for account in targets {
                let name = "\(account.displayName) [\(account.key)]"
                switch results[account.key] {
                case .updated:            print("  ✓ \(name) " + L("已更新", "updated"))
                case .notYet(let age):    print("  · \(name) " + String(format: L("窗口内重复调用，仍是 %@的", "still within refresh window, data from %@"), Fmt.ago(age)))
                case .failed(let m):      print("  ✗ \(name) \(m)")
                case .needsLogin(let m):  print("  ✗ \(name) \(m)" + L("（重新登录：claude auth login）", " (re-login: claude auth login)"))
                case .notSupported:       print("  – \(name) " + L("该来源不支持主动刷新", "provider does not support manual refresh"))
                case nil:                 print("  ? \(name) " + L("无结果", "no result"))
                }
            }
            semaphore.signal()
        }
        // refreshAll's callback dispatches to the main queue; must pump the main
        // runloop here instead of blocking, or we deadlock.
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        print("")
    }

    let accounts = ProviderRegistry.readAllAccounts()
    let check = ConfigCheck.run(accounts: accounts)
    check.resolution.forEach { print($0) }
    print(Settings.shared.followInUse
        ? L("跟随在用账号：开", "Follow the account in use: on")
        : L("跟随在用账号：关（菜单栏显示最紧的那个）", "Follow the account in use: off (the menu bar shows the tightest account)"))
    print(sessionSyncLine())
    print(autoSwitchLine())
    if DesktopSetup.applies {
        let yes = L("已允许", "allowed"), no = L("未允许", "not allowed")
        print(L("桌面端权限：读取 Team 和用量 \(DesktopSetup.canRead ? yes : no)，切换 Team \(DesktopSetup.canSwitch ? yes : no)",
                "Desktop permissions: read teams and usage \(DesktopSetup.canRead ? yes : no), switch team \(DesktopSetup.canSwitch ? yes : no)")
              + L("（从终端跑时查的是终端自己的权限）", " (run from a terminal, these are the terminal's own)"))
    }
    print(launchAtLoginLine())
    check.findings.forEach { print($0.line) }
    print("")

    for account in accounts {
        guard account.isLoggedIn else {
            print("\(account.label): \(account.error ?? L("未登录", "not logged in"))")
            continue
        }
        print("\(account.displayName)  [\(account.key)]")
        if let email = account.email, let tier = account.seatTier {
            // First 8 chars of the org uuid are enough to eyeball; missing means the
            // state file is too old — follow/dedupe falls back to name matching.
            let uuid = account.orgUuid.map { "org \($0.prefix(8))" } ?? L("org uuid 缺失", "org uuid missing")
            print("  \(email) · \(tier) · \(uuid)")
        }
        if let age = account.cacheAge {
            print("  " + L("数据 ", "Data ") + Fmt.ago(age) + (account.isStale ? L(" ⚠ 已过期", " ⚠ stale") : ""))
        }
        if let error = account.error { print("  \(error)") }
        for w in account.windows.sorted(by: { ($0.sortRank, $0.label) < ($1.sortRank, $1.label) }) {
            let mark = w.isActive ? "●" : " "
            print(String(format: L("  %@ %@ %3d%%  %@ · 重置 %@", "  %@ %@ %3d%%  %@ · resets %@"),
                         mark, Fmt.bar(w.percent), Int(w.percent.rounded()),
                         w.displayName, Fmt.until(w.resetsAt)))
        }
        if let spend = account.spend { print("  \(spend.line)") }
        if let e = account.extraUsage {
            let amounts = e.isCredits
                ? String(format: "%g / %g credits", e.used, e.limit)
                : String(format: "$%.2f / $%.2f", e.used, e.limit)
            print("    " + L("额外额度 ", "Extra usage ") + amounts + (e.hasBuffer ? "" : L("（无兜底）", " (no buffer)")))
        }
        print("")
    }
    exit(check.findings.contains(where: \.isError) ? 1 : 0)
}

/// Where session mirroring stands, from a dry run: what the next pass would copy.
func sessionSyncLine() -> String {
    guard DesktopSessionSync.enabled else { return L("会话同步：关", "Session sync: off") }
    guard ClaudeClient.current == .desktop else {
        return L("会话同步：开，但没在跑（只在 desktop 客户端下运行）", "Session sync: on, not running (desktop client only)")
    }
    switch DesktopSessionSync.run(apply: false) {
    case .failure(let failure):
        return "warning: " + L("会话同步开着但跑不了：\(failure.reason)", "session sync is on but can't run: \(failure.reason)")
    case .success(let report):
        let head = L("会话同步：开，当前 team \(report.source.prefix(8))", "Session sync: on, current team \(report.source.prefix(8))")
        guard !report.teams.isEmpty else { return head + L("，其他 team 已是最新", ", other teams up to date") }
        return head + " → " + report.teams
            .map { L("\($0.org.prefix(8)) 待更新 \($0.copied) 条、待删 \($0.removed) 条",
                     "\($0.org.prefix(8)): \($0.copied) to copy, \($0.removed) to remove") }
            .joined(separator: L("；", "; "))
    }
}

/// Where auto-switch stands. The engine lives in the menu bar app, so from here
/// "running" means some `cswap auto` process exists.
func autoSwitchLine() -> String {
    guard CswapAuto.enabled else { return L("自动切号：关", "Auto-switch: off") }
    let head = L("自动切号：开，阈值 \(CswapAuto.threshold)%", "Auto-switch: on, threshold \(CswapAuto.threshold)%")
    if ClaudeClient.current == .desktop { return head + desktopAutoSwitchState() }
    guard CswapAuto.isInstalled else {
        return head + L("，但没在跑（没装 cswap）", ", not running (cswap isn't installed)")
    }
    guard ClaudeClient.current == .cli else {
        return head + L("，但没在跑（只在 cli 客户端下运行）", ", not running (cli client only)")
    }
    return head + (CswapAuto.runningElsewhere
        ? L("，cswap auto 在跑", ", cswap auto is running")
        : L("，cswap auto 没在跑（Headroom 没开？开着的话 60 秒内会自己拉起）",
            ", cswap auto isn't running (is Headroom open? it starts one within 60 s)"))
}

/// Desktop client: whether Headroom may press the shortcut, and what a check would do now.
func desktopAutoSwitchState() -> String {
    guard Bundle.main.bundleIdentifier != nil else {
        return L("，桌面端（权限读不到：要用 .app 里的 Headroom 跑）", ", Desktop (permission unknown: run the Headroom inside the .app)")
    }
    guard DesktopSwitch.mayPostKeys else {
        return "\nwarning: " + L("自动切号开着，但 Headroom 还没被允许控制电脑（系统设置 → 隐私与安全性 → 辅助功能），切不了桌面端的 team。重新编译过的 Headroom 要重新允许。从终端跑时这里查的是终端自己的权限",
                                  "auto-switch is on, but Headroom isn't allowed to control the computer (System Settings → Privacy & Security → Accessibility), so it can't switch Desktop's team. A rebuilt Headroom has to be allowed again. Run from a terminal, this line reports the terminal's own permission")
    }
    let lines = DesktopLog.recent()
    guard DesktopLog.isReadable(lines) else {
        return "\nwarning: " + L("读不懂桌面端日志（\(DesktopLog.file.path)），没法判断哪些任务在跑、切完也续不上；桌面端升级后日志格式可能变了",
                                  "can't make sense of Claude Desktop's log (\(DesktopLog.file.path)), so running tasks can't be told apart or resumed after a switch; a Desktop update may have changed its format")
    }
    let busy = DesktopLog.busySessions(in: lines)
    let head = L("，桌面端靠 ⌘⌃S 切，已授权；\(busy.count) 个任务在跑", ", Desktop via ⌘⌃S, allowed; \(busy.count) task(s) running")
    guard let plan = DesktopAutoSwitch.plan(accounts: ProviderRegistry.readAllAccounts()) else {
        return head + L("；在用的 team 没到阈值", "; the team in use is under the threshold")
    }
    let from = "\(plan.from.displayName) \(Int(plan.fromPercent.rounded()))%"
    guard let to = plan.to else {
        return head + L("；\(from)，但没有低于阈值的 team 可切", "; \(from), but no team is under the threshold")
    }
    if !busy.isEmpty, plan.fromPercent < 100 {
        return head + L("；\(from)，等任务跑完切到 \(to.displayName)，切完自动续上",
                        "; \(from), switching to \(to.displayName) once they finish, then resuming them")
    }
    return head + L("；\(from)，下次刷新会切到 \(to.displayName)，切完自动续上被打断的任务",
                    "; \(from), the next refresh switches to \(to.displayName) and resumes what it stops")
}

/// The login item belongs to macOS (System Settings can change it too), so it is read
/// from there rather than kept in config.json.
func launchAtLoginLine() -> String {
    guard Bundle.main.bundleIdentifier != nil else {
        return L("开机自启：读不到（要用 .app 里的 Headroom 跑）", "Launch at login: unknown (run the Headroom inside the .app)")
    }
    switch SMAppService.mainApp.status {
    case .enabled: return L("开机自启：开", "Launch at login: on")
    case .requiresApproval:
        return L("开机自启：等批准（系统设置 → 通用 → 登录项）", "Launch at login: waiting for approval (System Settings → General → Login Items)")
    default: return L("开机自启：关", "Launch at login: off")
    }
}

Settings.migrateFromLegacyName()

let args = CommandLine.arguments
if args.contains("--dump") {
    runDump(refresh: args.contains("--refresh") || args.contains("-r"))
}

/// `--launch-at-login on|off`: the Settings checkbox, as a command. Without a value it
/// only reports.
if let flag = args.firstIndex(of: "--launch-at-login") {
    guard Bundle.main.bundleIdentifier != nil else {
        print("error: " + L("要用 .app 里的可执行文件跑：<路径>/Headroom.app/Contents/MacOS/Headroom --launch-at-login on",
                            "run the executable inside the app: <path>/Headroom.app/Contents/MacOS/Headroom --launch-at-login on"))
        exit(1)
    }
    do {
        switch args.dropFirst(flag + 1).first {
        case "on": if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
        case "off": if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
        case nil: break
        case let other?:
            print("error: " + L("--launch-at-login 后面只能是 on 或 off，收到的是 \(other)",
                                "--launch-at-login takes on or off, got \(other)"))
            exit(1)
        }
    } catch {
        print("error: \(error.localizedDescription)")
        exit(1)
    }
    print(launchAtLoginLine())
    exit(0)
}

/// `--session-sync`: one mirroring pass, toggle or not. Reports what it would do;
/// add `--apply` to do it.
if args.contains("--session-sync") {
    let apply = args.contains("--apply")
    switch DesktopSessionSync.run(apply: apply) {
    case .failure(let failure):
        print("error: " + failure.reason)
        exit(1)
    case .success(let report):
        print(L("当前 team：\(report.source)", "Current team: \(report.source)"))
        if report.teams.isEmpty {
            print(L("其他 team 已经是最新的，没什么要同步。", "The other teams are up to date; nothing to mirror."))
        }
        for team in report.teams {
            print(apply
                ? L("\(team.org)：更新 \(team.copied) 条，删除 \(team.removed) 条",
                    "\(team.org): copied \(team.copied), removed \(team.removed)")
                : L("\(team.org)：会更新 \(team.copied) 条，删除 \(team.removed) 条（加 --apply 才真的同步）",
                    "\(team.org): would copy \(team.copied), remove \(team.removed) (add --apply to do it)"))
        }
        exit(0)
    }
}

/// `--desktop-switch <team>`: switch Claude Desktop to a team now, the way the menu does
/// (its ⌘⌃S shortcut). `<team>` is a display name or the start of an org uuid. macOS ties
/// the permission to the app that asks, so start it through Launch Services:
/// `open -n -W --stdout /dev/stdout Headroom.app --args --desktop-switch eng`.
if let flag = args.firstIndex(of: "--desktop-switch") {
    setvbuf(stdout, nil, _IONBF, 0)
    _ = NSApplication.shared
    guard let wanted = args.dropFirst(flag + 1).first?.lowercased() else {
        print("error: " + L("--desktop-switch 后面要跟 team 名或 org uuid 开头", "--desktop-switch takes a team name or the start of an org uuid"))
        exit(1)
    }
    let teams = AccountSelection.visible(ProviderRegistry.readAllAccounts()).filter { $0.orgUuid != nil }
    guard let team = teams.first(where: { $0.displayName.lowercased() == wanted })
            ?? teams.first(where: { $0.orgUuid!.lowercased().hasPrefix(wanted) }) else {
        print("error: " + L("没有叫 \(wanted) 的 team，可选：", "no team called \(wanted); choose from: ")
              + teams.map { "\($0.displayName) (\($0.orgUuid!.prefix(8)))" }.joined(separator: ", "))
        exit(1)
    }
    print(L("现在：", "Now: ") + (DesktopApp.state()?.orgUuid ?? "?") + L("  目标：", "  target: ")
          + "\(team.displayName) \(team.orgUuid!)")
    if !DesktopSwitch.mayPostKeys {
        DesktopSwitch.requestPermission()
        print("error: " + L("Headroom 还没被允许控制电脑：系统设置 → 隐私与安全性 → 辅助功能，打开 Headroom 后重跑",
                            "Headroom isn't allowed to control the computer: System Settings → Privacy & Security → Accessibility, turn on Headroom, then run again"))
        exit(1)
    }
    let fromName = AccountSelection.inUse(among: ProviderRegistry.readAllAccounts())?.displayName ?? "?"
    var result: (switched: DesktopSwitch.Outcome, resumed: DesktopResume.Outcome?)?
    DispatchQueue.global().async {
        result = DesktopResume.switchAndResume(org: team.orgUuid!, fromName: fromName, toName: team.displayName)
    }
    while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    print(L("结果：", "Result: ") + "\(result!.switched)  " + L("现在：", "now: ") + (DesktopApp.state()?.orgUuid ?? "?"))
    if let resumed = result!.resumed { print(L("续接：", "Resume: ") + DesktopResume.describe(resumed) + "  (\(resumed))") }
    exit(result!.switched.succeeded ? 0 : 1)
}

/// `--desktop-dialog`: list the buttons in any dialog Claude Desktop has open, and which
/// one `--desktop-switch` would press. Started through `open`, like `--desktop-switch`.
if args.contains("--desktop-dialog") {
    _ = NSApplication.shared
    guard DesktopSwitch.mayPostKeys else {
        DesktopSwitch.requestPermission()
        print("error: " + L("Headroom 还没被允许控制电脑（辅助功能）", "Headroom isn't allowed to control the computer (Accessibility)"))
        exit(1)
    }
    guard let claude = NSRunningApplication.runningApplications(withBundleIdentifier: DesktopSwitch.bundleID).first else {
        print(L("桌面端没开", "Claude Desktop isn't running")); exit(1)
    }
    let buttons = DesktopSwitch.dialogButtons(in: claude.processIdentifier)
    if buttons.isEmpty { print(L("没有打开的对话框", "No dialog is open")) }
    for b in buttons {
        print("[\(b.dialog)] \(b.title)" + (DesktopSwitch.isConfirm(b.title) ? L("  ← 会点这个", "  ← would press") : ""))
    }
    exit(0)
}

/// `--check-update` / `--update`: what the menu's update items do, without UI. `--update`
/// replaces this .app in place and leaves restarting it to you.
if args.contains("--check-update") || args.contains("--update") {
    setvbuf(stdout, nil, _IONBF, 0)
    _ = NSApplication.shared
    var checked: Result<Updater.Release?, Updater.UpdateError>?
    Updater.check { checked = $0 }
    while checked == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    switch checked! {
    case .failure(let error):
        print("error: " + L("检查更新失败：", "couldn't check for updates: ") + error.message); exit(1)
    case .success(nil):
        print(L("已是最新：\(AppInfo.version)", "Up to date: \(AppInfo.version)")); exit(0)
    case .success(let release?):
        print(L("有新版本：\(release.version)（当前 \(AppInfo.version)）\n下载：\(release.zip)",
                "Newer version: \(release.version) (this is \(AppInfo.version))\nDownload: \(release.zip)"))
        guard args.contains("--update") else { exit(0) }
        var installed: Result<Void, Updater.UpdateError>?
        DispatchQueue.global().async { installed = Updater.install(release) }
        while installed == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        if case .failure(let error) = installed! { print("error: " + error.message); exit(1) }
        print(L("已装好 \(release.version)：\(Bundle.main.bundlePath)，重启 Headroom 生效",
                "Installed \(release.version) at \(Bundle.main.bundlePath); restart Headroom to use it"))
        exit(0)
    }
}

/// `--dump-menu`: build the menu and print it as text, without showing anything to
/// click. Pair with `HEADROOM_HOME` + `HEADROOM_DEMO=1` to check a setup offline.
if args.contains("--dump-menu") {
    _ = NSApplication.shared
    StatusBarController().menuText().forEach { print($0) }
    exit(0)
}

/// `--test-alert`: fabricate a 95% account and exercise the notification chain
/// (authorization prompt + banner). Must run from the .app bundle — under plain
/// `swift run` there is no bundle and it's silently skipped.
if args.contains("--test-alert") {
    var fake = Account(providerID: "claude-code", localID: "/tmp/fake", label: L("测试Team", "Test Team"))
    fake.isLoggedIn = true
    fake.org = L("测试Team", "Test Team")
    fake.windows = [LimitWindow(kind: "session", label: "", percent: 95,
                                resetsAt: Date().addingTimeInterval(3600), isActive: true)]
    var alt = Account(providerID: "claude-code", localID: "/tmp/fake2", label: L("备胎Team", "Backup Team"))
    alt.isLoggedIn = true
    alt.org = L("备胎Team", "Backup Team")
    alt.windows = [LimitWindow(kind: "session", label: "", percent: 12,
                               resetsAt: nil, isActive: true)]
    UserDefaults.standard.removeObject(forKey: "quotaAlertedKeys")   // don't let dedupe block the test
    QuotaAlert.check(focused: fake, all: [fake, alt])
    print(L("已触发测试通知（若无横幅：检查系统设置 > 通知 > Headroom）",
            "Test notification fired (no banner? check System Settings > Notifications > Headroom)"))
    RunLoop.main.run(until: Date().addingTimeInterval(3))
    exit(0)
}

/// `--test-auto-switch`: feed fake `cswap auto --json` events through the notification
/// path (poll → switch, then all-exhausted). Like --test-alert, needs the .app bundle.
if args.contains("--test-auto-switch") {
    CswapAuto.handle(["event": "poll", "windowsPct": ["3": ["5h": 12.0, "7d": 60.0, "Fable": 96.0]]])
    CswapAuto.handle(["event": "switch", "trigger": "proactive", "dryRun": false,
                      "from": ["number": 3], "to": ["number": 4]])
    RunLoop.main.run(until: Date().addingTimeInterval(4))
    CswapAuto.handle(["event": "all-exhausted",
                      "earliestResetAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(5400))])
    RunLoop.main.run(until: Date().addingTimeInterval(3))
    exit(0)
}

/// `--desktop-org`: no UI, log the team Claude Desktop is on and each change to it.
/// For debugging why following Desktop didn't jump or jumped late.
if args.contains("--desktop-org") {
    // Output is often redirected to a file for observation; block buffering delays
    // the log lines, so disable it.
    setvbuf(stdout, nil, _IONBF, 0)
    var last = DesktopApp.state()?.orgUuid
    print(L("现在: ", "Now: ") + (last ?? L("读不到（\(DesktopApp.configFile.path) 里没有 lastActiveOrgUuid）",
                                           "unreadable (no lastActiveOrgUuid in \(DesktopApp.configFile.path))")))
    print(L("盯着 Desktop 切 team…（Ctrl-C 退出）", "Watching Desktop team switches… (Ctrl-C to quit)"))
    let watcher = FileWatcher(path: DesktopApp.configFile.path) {
        let now = DesktopApp.state()?.orgUuid
        guard now != last else { return }
        last = now
        print("\(Date()) org -> \(now ?? "nil")")
    }
    withExtendedLifetime(watcher) { RunLoop.main.run() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
