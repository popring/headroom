import AppKit

/// The two permissions the Claude Desktop features need, and the guidance for each —
/// one place, used by the menu, Settings and the first launch, so someone who just
/// installed Headroom gets the whole thing without editing a file:
///
/// - **Read** Desktop's teams and usage: the "Claude Safe Storage" keychain item
///   (`DesktopCookie`). macOS asks once; "Always Allow" makes it stick.
/// - **Switch** Desktop's team: Accessibility (`DesktopSwitch`), ticked by hand in
///   System Settings.
///
/// Headroom is signed locally, so macOS treats every rebuild or upgrade as a new app and
/// both have to be given again; the guidance says how, including the stale-entry case.
enum DesktopSetup {

    /// Only with the Desktop client and Desktop signed in.
    static var applies: Bool { ClaudeClient.current == .desktop && DesktopApp.state() != nil }
    static var canRead: Bool { DesktopCookie.isAllowed }
    static var canSwitch: Bool { DesktopSwitch.mayPostKeys }

    // MARK: - Read (keychain)

    /// Explains what macOS is about to ask, then asks. `done(true)` once reading works.
    static func allowRead(done: @escaping (Bool) -> Void = { _ in }) {
        let alert = NSAlert()
        alert.messageText = L("让 Headroom 读取桌面端的 Team 和用量", "Let Headroom read Desktop's teams and usage")
        alert.informativeText = L(
            "Headroom 用 Claude 桌面端自己的 claude.ai 登录，列出桌面端的所有 Team 和各自的用量，不用每个 Team 单独登录。\n\n"
                + "下一步 macOS 会问能不能使用钥匙串里的「Claude Safe Storage」。输入电脑登录密码后，请点「始终允许」"
                + "——只点「允许」的话，以后每次都会再问。\n\n"
                + "登录只在内存里用、只发给 claude.ai 查用量，不写盘。",
            "Headroom uses Claude Desktop's own claude.ai sign-in to list Desktop's teams and each one's usage — no"
                + " per-team login.\n\nNext, macOS asks whether Headroom may use \"Claude Safe Storage\" from your keychain."
                + " Enter your login password, then choose Always Allow — plain Allow asks again every time.\n\n"
                + "The sign-in is used in memory and sent only to claude.ai to read usage; nothing is written to disk.")
        alert.addButton(withTitle: L("继续", "Continue"))
        alert.addButton(withTitle: L("以后再说", "Not Now"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { done(false); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = DesktopCookie.authorize()
            DispatchQueue.main.async {
                switch result {
                case .success:
                    done(true)
                case .failure(let failure):
                    let fail = NSAlert()
                    fail.alertStyle = .warning
                    fail.messageText = L("还读不到桌面端的登录", "Desktop's sign-in still can't be read")
                    fail.informativeText = failure.message
                    NSApp.activate(ignoringOtherApps: true)
                    fail.runModal()
                    done(false)
                }
            }
        }
    }

    // MARK: - Switch (Accessibility)

    /// Explains the Accessibility step and opens System Settings at it.
    static func allowSwitch() {
        let alert = NSAlert()
        alert.messageText = L("让 Headroom 能切换桌面端的 Team", "Let Headroom switch Desktop's team")
        alert.informativeText = L(
            "Headroom 通过按桌面端自带的「切换组织」快捷键（⌘⌃S）来切 Team：点菜单里的 Team，或者开了自动切号时用。"
                + "这要在「系统设置 → 隐私与安全性 → 辅助功能」里打开 Headroom。\n\n"
                + "如果列表里已经有 Headroom、开关也开着却不管用（升级或重新编译后常见），先选中它点 −，再点 + 把 Headroom 加回来"
                + "（Finder 里会帮你选中它，直接拖进列表也行）。",
            "Headroom switches teams by pressing Desktop's own Switch organization shortcut (⌘⌃S) — when you pick a"
                + " team in the menu, or with auto-switch on. That needs Headroom turned on under System Settings →"
                + " Privacy & Security → Accessibility.\n\nIf Headroom is already listed and switched on but it still"
                + " doesn't work (common after an upgrade or rebuild), select it and click −, then add Headroom back with +"
                + " (Finder will have it selected; dragging it into the list works too).")
        alert.addButton(withTitle: L("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L("以后再说", "Not Now"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        DesktopSwitch.requestPermission()
        DesktopSwitch.openPermissionSettings()
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    // MARK: - First launch

    /// Walks through whatever is missing, once per build of Headroom (a new build is a
    /// new app to macOS, so it is also when the permissions go missing again).
    static func runIfNeeded(afterRead: @escaping () -> Void) {
        guard applies, Bundle.main.bundleIdentifier != nil, !(canRead && canSwitch) else { return }
        let key = "desktopSetupShown-\(buildStamp)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let then = { if !canSwitch { allowSwitch() } }
        guard !canRead else { then(); return }
        allowRead { ok in
            if ok { afterRead() }
            then()
        }
    }

    /// Changes whenever the executable does.
    private static var buildStamp: String {
        let path = Bundle.main.executablePath ?? ""
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? nil
        return "\(AppInfo.version)-\(Int(modified?.timeIntervalSince1970 ?? 0))"
    }
}
