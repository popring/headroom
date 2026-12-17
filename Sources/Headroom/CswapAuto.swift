import AppKit

/// Keeps `cswap auto` running as a child process while the menu toggle is on.
///
/// The switching logic — threshold, which per-model weekly windows count, cooldown,
/// target choice — stays in cswap and its own settings
/// (`cswap config set autoswitch.model Fable`), so there is one source of truth and
/// nothing here to drift from it. Headroom launches at login, so "on" means always on.
///
/// Only for the `cli` client: cswap rotates the CLI's login, which Claude Desktop
/// doesn't use — in `desktop` mode a rotation would move nothing the user is on.
enum CswapAuto {
    private static var process: Process?

    static var enabled: Bool { Settings.shared.autoSwitch }

    static var isRunning: Bool { process?.isRunning == true }

    /// A terminal `cswap auto` or cswap's own menu bar app would race ours over the
    /// active slot; leave the job to it rather than run two engines. Anchored on
    /// "python <script> auto", so a shell whose command line merely mentions
    /// "cswap auto" (a grep, an editor) doesn't count.
    static var runningElsewhere: Bool {
        !isRunning && CLI.run(["pgrep", "-f", "^[^ ]*python[^ ]* [^ ]*/(cswap|claude-swap) (auto|menubar)"],
                              timeout: 5)
    }

    /// Run exactly when the toggle is on and the client is the CLI.
    static func reconcile() {
        enabled && ClaudeClient.current == .cli ? start() : stop()
    }

    static func start() {
        guard enabled, ClaudeClient.current == .cli, !isRunning, !runningElsewhere else { return }
        // --json: one event per line; unbuffered, or Python holds them in an 8 KB block buffer.
        let proc = CLI.process(["cswap", "auto", "--json"] + modelArgs, env: ["PYTHONUNBUFFERED": "1"])
        let pipe = Pipe()
        proc.standardOutput = pipe
        var pending = Data()
        pipe.fileHandleForReading.readabilityHandler = { file in
            let chunk = file.availableData
            guard !chunk.isEmpty else { file.readabilityHandler = nil; return }   // EOF
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<newline]
                pending.removeSubrange(pending.startIndex...newline)
                guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                DispatchQueue.main.async { handle(event) }
            }
        }
        proc.terminationHandler = { _ in
            // Exited on its own (crash, `cswap upgrade` replacing it): retry while still on.
            // ponytail: fixed 60 s retry, add backoff if it ever crash-loops.
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { start() }
        }
        do { try proc.run(); process = proc } catch { process = nil }
        startedWith = settingsSignature
        watchSettings()
    }

    /// cswap reads its settings only at startup, so a threshold or model list changed
    /// behind our back (`cswap config set …` in a terminal, or by an agent) would not
    /// apply until the next launch. Restart the engine when they change.
    private static var settingsWatcher: FileWatcher?
    private static var startedWith: String?
    private static var settingsSignature: String {
        "\(threshold)|\(autoSettings?["model"] as? String ?? "")"
    }

    private static func watchSettings() {
        guard settingsWatcher == nil else { return }
        settingsWatcher = FileWatcher(path: backupRoot.appendingPathComponent("settings.json").path) {
            guard isRunning, settingsSignature != startedWith else { return }
            stop()
            start()
        }
    }

    // MARK: - Events → notifications

    /// Last poll's window usage per slot, to say *why* a switch happened.
    private static var lastWindows: [String: [String: Double]] = [:]
    /// cswap repeats all-exhausted every tick; say it once until something changes.
    private static var exhaustedNotified = false

    /// Handles one `cswap auto --json` event (schema: claude_swap/autoswitch.py, additive —
    /// unknown events and fields are ignored).
    static func handle(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "poll":
            lastWindows = event["windowsPct"] as? [String: [String: Double]] ?? [:]
        case "switch":
            guard event["dryRun"] as? Bool != true,
                  let to = slotNumber(event["to"]) else { return }
            exhaustedNotified = false
            var body = L("已切号", "Switched")
            if let from = slotNumber(event["from"]) {
                body = String(format: L("%@ 额度快满", "%@ nearly out"), name(from))
                if let (window, pct) = lastWindows[from]?.max(by: { $0.value < $1.value }) {
                    body = String(format: L("%@ 的 %@ 已用 %d%%", "%@: %@ at %d%%"), name(from), window, Int(pct))
                }
            }
            QuotaAlert.post(id: "cswap-auto",
                            title: String(format: L("已自动切到 %@", "Auto-switched to %@"), name(to)),
                            body: body)
        case "all-exhausted":
            guard !exhaustedNotified else { return }
            exhaustedNotified = true
            let reset = (event["earliestResetAt"] as? String).flatMap(parseISO)
            QuotaAlert.post(id: "cswap-auto",
                            title: L("所有账号额度都用完了", "Every account is out of quota"),
                            body: reset.map { L("最早 \(Fmt.until($0)) 重置", "Earliest reset \(Fmt.until($0))") }
                                ?? L("没有可切的号", "Nothing left to switch to"))
        case "account-quarantined":
            guard let slot = (event["number"] as? String) ?? slotNumber(event) else { return }
            QuotaAlert.post(id: "cswap-quarantine-\(slot)",
                            title: String(format: L("%@ 登录失效", "%@ login expired"), name(slot)),
                            body: L("已移出自动切换，重新登录后用 cswap add 补回",
                                    "Taken out of rotation; log in again and re-add it with cswap add"))
        default:
            break
        }
    }

    private static func slotNumber(_ ref: Any?) -> String? {
        let number = (ref as? [String: Any])?["number"]
        return (number as? NSNumber)?.stringValue ?? number as? String
    }

    /// Slot → the name shown everywhere else (config alias, cswap alias, org).
    private static func name(_ slot: String) -> String {
        ProviderRegistry.readAllAccounts().first { $0.key == "claude-swap:\(slot)" }?.displayName
            ?? L("槽位 \(slot)", "Slot \(slot)")
    }

    private static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions.insert(.withFractionalSeconds)
        return f.date(from: s)
    }

    /// Waits for the exit, so a restart's `runningElsewhere` check can't see the old engine.
    static func stop() {
        guard let proc = process else { return }
        proc.terminationHandler = nil
        if proc.isRunning { proc.terminate(); proc.waitUntilExit() }
        process = nil
    }

    // MARK: - cswap's own auto-switch settings (the panel edits them; cswap stays the owner)

    private static var backupRoot: URL { AppHome.url.appendingPathComponent(".claude-swap-backup") }
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: backupRoot.path) }

    // MARK: - Install help (shown where auto-switch would be, when cswap isn't set up)

    private static let installCommand = "uv tool install claude-swap && cswap add"
    private static let homepage = URL(string: "https://github.com/realiti4/claude-swap")!

    /// Auto-switching is cswap's job, not ours; without it the feature has nothing to run,
    /// so say what to install instead of leaving a missing menu item or a greyed-out field.
    static func showInstallHelp() {
        let alert = NSAlert()
        alert.messageText = L("自动切号需要 cswap", "Auto-switch needs cswap")
        alert.informativeText = L(
            "Headroom 的多号额度和自动切号都由 claude-swap（cswap）负责。在终端跑：\n\n"
                + "uv tool install claude-swap\ncswap add\n\n"
                + "没有 uv 就用 pipx install claude-swap。cswap add 录入当前登录的号，"
                + "每登录一个号跑一次。装好后 Headroom 下次刷新会自动发现，不用重启。",
            "Headroom leaves multi-account usage and auto-switching to claude-swap (cswap). In a terminal, run:\n\n"
                + "uv tool install claude-swap\ncswap add\n\n"
                + "No uv? Use pipx install claude-swap. cswap add registers the account you're logged in with; "
                + "run it once per account. Headroom picks it up on the next refresh, no restart needed.")
        alert.addButton(withTitle: L("复制安装命令", "Copy Install Command"))
        alert.addButton(withTitle: L("打开 cswap 主页", "Open cswap Homepage"))
        alert.addButton(withTitle: L("好", "OK"))
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(installCommand, forType: .string)
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(homepage)
        default:
            break
        }
    }

    private static var autoSettings: [String: Any]? {
        let data = try? Data(contentsOf: backupRoot.appendingPathComponent("settings.json"))
        let root = data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        return root?["autoswitch"] as? [String: Any]
    }

    static var threshold: Int {
        Int(((autoSettings?["threshold"] as? NSNumber)?.doubleValue ?? 90).rounded())
    }

    /// Per-model weekly windows count by default; a model list set in cswap
    /// (`cswap config set autoswitch.model Fable`) takes over.
    private static var modelArgs: [String] {
        (autoSettings?["model"] as? String)?.isEmpty == false ? [] : ["--model", "all"]
    }

    /// Writes through `cswap config` (it owns validation), then restarts our engine —
    /// cswap reads its settings only at startup.
    static func setThreshold(_ value: Int) throws {
        guard value != threshold else { return }
        if let why = CLI.failure(["cswap", "config", "set", "autoswitch.threshold", "\(value)"], timeout: 15) {
            throw NSError(domain: "Headroom", code: 1, userInfo: [NSLocalizedDescriptionKey: why])
        }
        if isRunning { stop(); start() }
    }
}
