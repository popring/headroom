import AppKit
import ApplicationServices
import CoreGraphics

/// Switches Claude Desktop's team from outside, the one way the app itself offers: its
/// "Switch organization" shortcut, ⌘⌃S, which moves Desktop to the *next* team in its
/// own list. Pressing it until `config.json` names the target reaches any team. Each
/// press opens Desktop's "Switch organization?" confirmation; Headroom finds its confirm
/// button through the accessibility tree and presses it.
///
/// Sending a keystroke to another app needs macOS's permission to control the computer
/// (System Settings → Privacy & Security → Accessibility). Without it nothing is sent.
/// The app is ad-hoc signed, so a rebuilt Headroom is a new app to macOS and has to be
/// allowed again; `--dump` and the menu say when that is the case.
enum DesktopSwitch {
    static let bundleID = "com.anthropic.claudefordesktop"

    /// kVK_ANSI_S. The shortcut is ⌘⌃S on macOS (`switch_organization` in Desktop's
    /// keymap); if Desktop ever moves it, the press changes nothing and we give up.
    private static let sKey: CGKeyCode = 1

    /// Both halves of the Accessibility grant: posting the keystroke, and reading and
    /// pressing the confirmation dialog.
    static var mayPostKeys: Bool { CGPreflightPostEventAccess() && AXIsProcessTrusted() }

    /// Shows macOS's own "Headroom would like to control this computer" prompt, once per
    /// build; after that the user has to tick it in System Settings.
    static func requestPermission() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        _ = CGRequestPostEventAccess()
    }

    static func openPermissionSettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }

    enum Outcome: Equatable {
        case switched(presses: Int)
        case alreadyThere
        case noPermission
        case notRunning
        /// A full lap of Desktop's teams without meeting the target.
        case notInDesktop
        /// Pressing went nowhere.
        case failed(String)

        var succeeded: Bool {
            switch self {
            case .switched, .alreadyThere: return true
            default: return false
            }
        }
    }

    /// Presses ⌘⌃S until Desktop is on `target` (an org uuid). **Blocks** for up to
    /// `maxPresses × perPress` seconds — call it off the main thread.
    static func switchTo(org target: String, maxPresses: Int = 8,
                         perPress: TimeInterval = 15) -> Outcome {
        let target = target.lowercased()
        guard let start = DesktopApp.state()?.orgUuid.lowercased() else {
            return .failed(L("读不到桌面端当前的 team", "can't read Claude Desktop's current team"))
        }
        if start == target { return .alreadyThere }
        guard mayPostKeys else { return .noPermission }
        guard let claude = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { return .notRunning }

        // Sessions follow you across the switch only if their records are already in
        // the target team's folder; the background mirror can be up to a minute behind.
        DesktopSessionSync.syncNow()

        let previous = onMain { NSWorkspace.shared.frontmostApplication }
        defer { if let previous, previous.bundleIdentifier != bundleID { bringForward(previous) } }

        var current = start
        for press in 1...maxPresses {
            // The shortcut is a keydown listener in Desktop's window, so the window has
            // to be the one taking keys.
            bringForward(claude)
            guard waitUntil(timeout: 5, { onMain { NSWorkspace.shared.frontmostApplication?.processIdentifier }
                                            == claude.processIdentifier }) else {
                return .failed(L("没能把桌面端调到前台", "couldn't bring Claude Desktop to the front"))
            }
            Thread.sleep(forTimeInterval: 0.4)
            pressKey(sKey, flags: [.maskCommand, .maskControl], to: claude.processIdentifier)
            // The shortcut asks before switching. Mirror sessions once more while it
            // asks — Desktop reads the target team's session list the moment it switches,
            // so whatever changed since the pass before the press would be missing there.
            // Not finding the dialog isn't fatal: the wait below decides.
            var confirm: AXUIElement?
            if waitUntil(timeout: 6, { confirm = findConfirm(in: claude.processIdentifier); return confirm != nil }),
               let confirm {
                DesktopSessionSync.syncNow()
                AXUIElementPerformAction(confirm, kAXPressAction as CFString)
            }

            let before = current
            guard waitUntil(timeout: perPress, {
                guard let now = DesktopApp.state()?.orgUuid.lowercased() else { return false }
                current = now
                return now != before
            }) else {
                return .failed(L("按了 ⌘⌃S，桌面端没切（快捷键变了，或者弹了确认框？）",
                                 "pressed ⌘⌃S and Desktop didn't switch (shortcut changed, or a dialog came up?)"))
            }
            if current == target {
                // A press can leave a second "Switch organization?" behind (another window
                // heard it too). Left open, the next Return anywhere would switch again.
                Thread.sleep(forTimeInterval: 1.5)
                dismissLeftoverDialogs(in: claude.processIdentifier)
                return .switched(presses: press)
            }
            if current == start { return .notInDesktop }
            // Desktop reloads after a switch; give it a moment before the next press.
            Thread.sleep(forTimeInterval: 2)
        }
        return .failed(L("按了 \(maxPresses) 次还没到", "not there after \(maxPresses) presses"))
    }

    /// Posted to Claude's process, not to whatever is in front, so a focus change in
    /// between can never land a keystroke in another app.
    static func pressKey(_ key: CGKeyCode, flags: CGEventFlags = [], to pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            event.flags = flags
            event.postToPid(pid)
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    // MARK: - The confirmation dialog

    /// Words on the dialog's buttons, in the languages Desktop is likely to be in.
    private static let confirmWords = ["switch", "切换", "切換", "confirm", "continue", "确认", "確認", "继续"]
    private static let cancelWords = ["cancel", "取消", "close", "关闭", "關閉", "not now"]

    /// The confirm button of the switch dialog Desktop shows; nil while there is none.
    static func findConfirm(in pid: pid_t) -> AXUIElement? {
        dialogButtons(in: pid).first(where: { isConfirm($0.title) })?.element
    }

    /// Cancels every switch dialog still open, in any of Desktop's windows.
    static func dismissLeftoverDialogs(in pid: pid_t) {
        let buttons = dialogButtons(in: pid)
        let dialogs = Set(buttons.filter { isConfirm($0.title) }.map(\.dialog))
        for button in buttons where dialogs.contains(button.dialog) && isCancel(button.title) {
            AXUIElementPerformAction(button.element, kAXPressAction as CFString)
        }
    }

    static func isCancel(_ title: String) -> Bool {
        let t = title.lowercased()
        return cancelWords.contains(where: t.contains)
    }

    static func isConfirm(_ title: String) -> Bool {
        let t = title.lowercased()
        return !cancelWords.contains(where: t.contains) && confirmWords.contains(where: t.contains)
    }

    struct DialogButton {
        let element: AXUIElement
        let title: String
        let dialog: String
    }

    /// Buttons inside dialogs in Desktop's windows. Chromium only builds the web
    /// content's tree for assistive apps, so ask for it first (`AXManualAccessibility`).
    static func dialogButtons(in pid: pid_t) -> [DialogButton] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var found: [DialogButton] = []
        var visited = 0
        func walk(_ element: AXUIElement, dialog: String?, depth: Int) {
            visited += 1
            guard depth < 60, visited < 40_000 else { return }
            let role = string(element, kAXRoleAttribute) ?? ""
            let subrole = string(element, kAXSubroleAttribute) ?? ""
            var inDialog = dialog
            if inDialog == nil, subrole == "AXApplicationDialog" || subrole == "AXApplicationAlertDialog"
                || subrole == "AXDialog" || role == "AXSheet" {
                inDialog = label(element).isEmpty ? subrole : label(element)
            }
            if let inDialog, role == kAXButtonRole as String {
                found.append(DialogButton(element: element, title: label(element), dialog: inDialog))
            }
            for child in children(element) { walk(child, dialog: inDialog, depth: depth + 1) }
        }
        walk(app, dialog: nil, depth: 0)
        return found
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func label(_ element: AXUIElement) -> String {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
            .compactMap { string(element, $0) }.first { !$0.isEmpty } ?? ""
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
        else { return [] }
        return value as? [AXUIElement] ?? []
    }

    /// `activate()` from a background app is refused on newer macOS; opening the app
    /// through Launch Services brings it forward reliably.
    static func bringForward(_ app: NSRunningApplication) {
        guard let url = app.bundleURL else { _ = onMain { app.activate() }; return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in done.signal() }
        }
        _ = done.wait(timeout: .now() + 5)
    }

    static func waitUntil(timeout: TimeInterval, _ check: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if check() { return true }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return false
    }

    static func onMain<T>(_ work: () -> T) -> T {
        Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
    }
}

/// The policy on top of `DesktopSwitch`: with the Desktop client and the auto-switch
/// toggle on, move Desktop off a team that has reached the threshold onto the team
/// with the most room. The CLI counterpart is `cswap auto` (`CswapAuto`).
enum DesktopAutoSwitch {

    static var isActive: Bool { Settings.shared.autoSwitch && ClaudeClient.current == .desktop }

    /// Shared with `cswap auto` (Settings → switch threshold), so one number means the same thing for both clients.
    static var threshold: Double { Double(CswapAuto.threshold) }

    /// Like `cswap auto --model all`: any window counts, per-model ones included — a
    /// full 7d Fable stops Fable work even while the team's other windows have room.
    static func pressure(_ account: Account) -> Double? {
        account.windows.map(\.percent).max()
    }

    /// Data older than this isn't trusted to pick a team with.
    static let freshEnough: TimeInterval = 60 * 60

    struct Plan {
        let from: Account
        let fromPercent: Double
        /// nil: every other team is at the threshold too.
        let to: Account?
    }

    /// What a check would do right now; nil when nothing needs to happen.
    static func plan(accounts: [Account]) -> Plan? {
        guard let org = DesktopApp.state()?.orgUuid.lowercased() else { return nil }
        let shown = AccountSelection.visible(accounts)
        // Only an account that *is* Desktop's team, matched by uuid; the default-dir
        // fallback `inUse` also accepts could be a step behind a switch.
        guard let current = shown.first(where: { $0.orgUuid?.lowercased() == org }),
              let percent = pressure(current), percent >= threshold else { return nil }
        let candidates = shown.filter { account in
            guard let uuid = account.orgUuid?.lowercased(), uuid != org,
                  !unreachable.contains(uuid),
                  account.error == nil, let age = account.cacheAge, age < freshEnough,
                  let p = pressure(account) else { return false }
            return p < threshold
        }
        let best = candidates.min { (pressure($0) ?? 100) < (pressure($1) ?? 100) }
        return Plan(from: current, fromPercent: percent, to: best)
    }

    /// Teams Desktop's shortcut never reached; skipped until Headroom restarts.
    private static var unreachable = Set<String>()
    private static var inFlight = false
    private static var lastAttemptAt = Date.distantPast
    /// A switch reloads Desktop and the numbers lag behind; don't bounce on the old ones.
    private static let cooldown: TimeInterval = 10 * 60
    private static var notified = Set<String>()

    /// While a switch waits for running turns to finish: the accounts it was planned on
    /// and the timer that looks again.
    private static var waiting: (accounts: [Account], didSwitch: () -> Void)?
    private static var waitTimer: Timer?
    static let idlePoll: TimeInterval = 30

    /// Call after each refresh (main thread). Does nothing unless the toggle, the client
    /// and the numbers all say so.
    static func check(accounts: [Account], didSwitch: @escaping () -> Void) {
        guard isActive, !inFlight, Date().timeIntervalSince(lastAttemptAt) > cooldown,
              let plan = plan(accounts: accounts) else { stopWaiting(); return }
        let fromName = plan.from.displayName
        let reason = String(format: L("%@ 已用 %d%%", "%@ at %d%%"), fromName, Int(plan.fromPercent.rounded()))

        guard let target = plan.to, let targetOrg = target.orgUuid else {
            notifyOnce("all-full", title: L("所有 team 都快满了", "Every team is nearly full"),
                       body: reason + L("，没有低于阈值的 team 可切", "; no team is under the threshold"))
            return
        }
        guard DesktopSwitch.mayPostKeys else {
            notifyOnce("permission", title: L("自动切 team 需要授权", "Auto-switch needs permission"),
                       body: L("给 Headroom 打开「系统设置 → 隐私与安全性 → 辅助功能」，否则没法替你按桌面端的切换快捷键",
                               "Allow Headroom under System Settings → Privacy & Security → Accessibility so it can press Desktop's switch shortcut"))
            return
        }

        // A switch stops every running turn. Below the hard limit there is time to let
        // them finish; at 100% they are stuck anyway, so switch and resume them.
        let busy = DesktopLog.busySessions()
        if !busy.isEmpty, plan.fromPercent < 100 {
            notifyOnce("waiting", title: String(format: L("等 %d 个任务跑完再切", "Waiting for %d running task(s)"), busy.count),
                       body: reason + String(format: L("；跑完就切到 %@", "; switching to %@ once they finish"), target.displayName))
            waiting = (accounts, didSwitch)
            if waitTimer == nil {
                waitTimer = Timer.scheduledTimer(withTimeInterval: idlePoll, repeats: true) { _ in
                    guard let waiting else { stopWaiting(); return }
                    let fresh = ProviderRegistry.readAllAccounts()
                    check(accounts: fresh.isEmpty ? waiting.accounts : fresh, didSwitch: waiting.didSwitch)
                }
            }
            return
        }
        stopWaiting()

        inFlight = true
        lastAttemptAt = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = DesktopResume.switchAndResume(org: targetOrg, fromName: fromName, toName: target.displayName)
            DispatchQueue.main.async {
                inFlight = false
                report(result.switched, to: target, targetOrg: targetOrg, reason: reason, resumed: result.resumed)
                if result.switched.succeeded { didSwitch() }
            }
        }
    }

    private static func stopWaiting() {
        waitTimer?.invalidate()
        waitTimer = nil
        waiting = nil
    }

    private static func report(_ outcome: DesktopSwitch.Outcome, to target: Account, targetOrg: String, reason: String,
                               resumed: DesktopResume.Outcome?) {
        let name = target.displayName
        switch outcome {
        case .switched, .alreadyThere:
            notified.removeAll()
            let pct = Int((pressure(target) ?? 0).rounded())
            QuotaAlert.post(id: "desktop-auto",
                            title: String(format: L("桌面端已切到 %@", "Claude Desktop switched to %@"), name),
                            body: reason + String(format: L("；%@ 最紧窗口 %d%%", "; %@ tightest window %d%%"), name, pct)
                                + (resumed.map { "\n" + DesktopResume.describe($0) } ?? ""))
        case .noPermission:
            notifyOnce("permission", title: L("自动切 team 需要授权", "Auto-switch needs permission"),
                       body: L("给 Headroom 打开「系统设置 → 隐私与安全性 → 辅助功能」",
                               "Allow Headroom under System Settings → Privacy & Security → Accessibility"))
        case .notRunning:
            break   // Desktop closed: nothing is using the team, nothing to say.
        case .notInDesktop:
            unreachable.insert(targetOrg.lowercased())
            notifyOnce("failed-\(targetOrg)",
                       title: String(format: L("没切到 %@", "Couldn't switch to %@"), name),
                       body: reason + L("。桌面端的 team 列表里没有它，之后跳过", ". It isn't among Claude Desktop's teams; skipping it from now on"))
        case .failed(let why):
            notifyOnce("failed-\(targetOrg)",
                       title: String(format: L("没切到 %@", "Couldn't switch to %@"), name),
                       body: reason + L("。", ". ") + why)
        }
    }

    private static func notifyOnce(_ key: String, title: String, body: String) {
        guard notified.insert(key).inserted else { return }
        QuotaAlert.post(id: "desktop-auto-\(key)", title: title, body: body)
    }
}
