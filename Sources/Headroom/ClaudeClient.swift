import Foundation

/// Which Claude client you work in. The two keep separate logins, so "the account in
/// use" is a different question for each, and so is what can be done about a full one:
///
/// - `desktop`: the team Claude Desktop is on. Only the app can switch its team, so
///   near a limit Headroom notifies and names the team with the most room. Session
///   mirroring (`DesktopSessionSync`) applies here.
/// - `cli`: the cswap slot (or, without cswap, the default login). Clicking an account
///   switches to it and `cswap auto` can rotate on its own.
enum ClaudeClient: String {
    case desktop, cli

    /// `claudeClient` in config.json. Unset, the pick keeps an existing setup as it was:
    /// cswap users stay on `cli` (their auto-switch keeps running); anyone else with
    /// Desktop signed in gets `desktop`.
    static var current: ClaudeClient {
        if let chosen = Settings.shared.claudeClient { return chosen }
        return !CswapAuto.isInstalled && DesktopApp.state() != nil ? .desktop : .cli
    }

    /// Start or stop whatever the mode and the toggles call for. Idempotent: call it
    /// after anything that may have changed either.
    static func applyFeatures() {
        CswapAuto.reconcile()
        DesktopSessionSync.reconcile()
    }
}

/// Which accounts the menu shows and which of them is in use. Shared by the menu and
/// `--dump`, so what an agent reads in the terminal is what the menu bar does.
enum AccountSelection {

    /// Accounts to display.
    ///
    /// The default dir `~/.claude` changes as the UI switches teams and often points at the
    /// same team as some dedicated dir. In that case hide the default dir — the dedicated
    /// dir is the stable one.
    static func visible(_ accounts: [Account]) -> [Account] {
        let loggedIn = accounts.filter(\.isLoggedIn)
        let dedicated = loggedIn.filter {
            !$0.isDefaultDir && $0.providerID != "claude-swap"
        }
        let stable = loggedIn.filter { account in
            guard account.isDefaultDir else { return true }
            return !dedicated.contains { $0.sameOrg(as: account) }
        }
        // claude-swap slots and logged-in Claude Code dirs often point at the same orgs.
        // The cswap copy wins: cswap already polls the usage endpoint under its own
        // budget-aware pacing, and a dir copy would spend that same (small, per-account)
        // budget a second time — refresh only covers visible accounts.
        let fromSwap = stable.filter { $0.providerID == "claude-swap" }
        return stable.filter { account in
            guard account.providerID == "claude-code" else { return true }
            return !fromSwap.contains { $0.sameOrg(as: account) }
        }
    }

    /// The visible account the chosen client is on; nil when nothing on show matches.
    static func inUse(among accounts: [Account]) -> Account? {
        let shown = visible(accounts)
        switch ClaudeClient.current {
        case .desktop:
            if let org = DesktopApp.state()?.orgUuid,
               let hit = shown.first(where: { $0.orgUuid == org }) {
                return hit
            }
        case .cli:
            // The slot itself may be deduped away; map it back to the row standing in for it.
            if let live = accounts.first(where: { $0.isLiveSwapSlot }),
               let hit = shown.first(where: { $0.key == live.key })
                   ?? shown.first(where: { $0.sameOrg(as: live) }) {
                return hit
            }
        }
        // Neither signal: the default dir's login. Without cswap it is the CLI's login,
        // and Desktop copies its team into it too (tens of seconds after a switch).
        guard let login = accounts.first(where: { $0.isDefaultDir && $0.isLoggedIn }) else { return nil }
        return shown.first { $0.sameOrg(as: login) }
    }

    /// Whether a window row carries the ● "in use" dot. cswap's cache doesn't say which
    /// slot is in use — that depends on the client — so its rows take the dot from
    /// `inUse`; other sources mark their own windows.
    static func isMarked(_ window: LimitWindow, of account: Account, inUse: Account?) -> Bool {
        guard account.providerID == "claude-swap" else { return window.isActive }
        return window.kind == "session" && account.key == inUse?.key
    }
}
