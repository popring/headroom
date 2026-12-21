<p align="center">
  <img src="docs/headroom-icon.png" width="128" alt="Headroom icon">
</p>

# Headroom

**English** | [中文](README.zh-CN.md)

**All your AI subscription quotas, one glance away.**

You subscribe to Claude Code and Codex, and your company hands you a gateway key on top — every quota lives in a different place, and nothing warns you before you hit the ceiling. Headroom pulls them all into the macOS menu bar: a percentage always in sight, full details one click away, and a notification before you run dry.

<p align="center">
  <img src="docs/menu.png" width="480" alt="Headroom menu screenshot">
</p>

## Features

- **Everything in one place**: Claude Code (multiple teams), every account managed by Claude Swap (cswap), Codex, and a self-hosted LiteLLM gateway — one menu covers them all
- **Follows the account in use**: pick the client you work in — Claude Desktop or the Claude Code CLI — and the menu bar number tracks the account that client is on: Desktop's current team, or the cswap slot. A switch is picked up within seconds
- **cswap compatible**: if you use [claude-swap](https://github.com/realiti4/claude-swap) (cswap), there is nothing to configure — the app reads its usage cache directly, every slot account shows up in the menu, and the currently active slot is marked. With the client set to the CLI, **click an account to switch the CLI to it** (`cswap switch` under the hood; the menu bar follows). Credentials stay cswap's — the app only calls its commands
- **Auto-switch near limits**: one menu toggle, so once the account in use reaches the threshold on its 5h, 7d or any per-model window (e.g. Fable), it moves to the account with the most headroom — and tells you with a notification. The threshold is set in Settings → **Switch At** (default 90%). The CLI is switched by a resident `cswap auto` (without cswap, the menu and Settings show how to install it); Claude Desktop by pressing its own Switch organization shortcut, ⌘⌃S — see "Claude Desktop or the CLI" below
- **Desktop sessions in every team**: Claude Desktop keeps a separate Code session list per team, so earlier sessions vanish when you switch. One menu toggle mirrors the current team's sessions into your other teams — they're already there when you arrive, with no Desktop restart
- **Quota alerts**: a system notification fires when the account you're using approaches its limit — no more discovering it at 100%
- **Always shows data age**: every reading is labeled with how long ago it was fetched, and anything older than 10 minutes is marked stale — better an honest "3m ago" than fake real-time
- **Bilingual**: the UI follows your system language (English / Chinese) and can be forced either way in Settings
- **Update check**: once a day Headroom looks for a newer release on GitHub, and says so at the top of the menu and with one notification; Update to… downloads, verifies, replaces and restarts in one step (never silently: you should be there when it restarts). Check for Updates… sits at the bottom of the menu
- **No telemetry**: nothing is uploaded anywhere; the app only talks to the vendors' own endpoints. The whole thing is ~1000 lines of code you can audit yourself

## Install

Requires macOS 13+ and Swift 6 (Command Line Tools is enough — **no full Xcode needed**).

```bash
./scripts/bundle.sh && cp -R "build/Headroom.app" ~/Applications/
```

Or grab a prebuilt `.app` from [Releases](../../releases). On first launch macOS says it can't verify the developer: right-click the app → Open, or allow it under System Settings → Privacy & Security.

**Signing and permissions.** Releases from v0.11.0 on are signed with one fixed self-signed certificate, so macOS recognizes each new version as the same app: upgrades keep the Accessibility and keychain permissions. Moving from v0.10.0 or earlier to v0.11.0 asks for them one last time. A build of your own is signed with the certificate named by `HEADROOM_SIGN_IDENTITY` (default `Headroom Local Signing`) when your keychain has one, and ad-hoc otherwise; an ad-hoc build is a new app to macOS each time, so every rebuild needs both permissions again. To get a stable identity of your own, create a code-signing certificate with that name in Keychain Access → Certificate Assistant → Create a Certificate (type Code Signing).

Launch at login: Settings panel → Startup (or System Settings → General → Login Items).

## Configuration

Menu → **Settings…** (⌘,) opens the panel: source toggles, LiteLLM gateway URL and API keys, poll interval, UI language, and **one-click Add Claude Team**. Changes apply immediately, no restart.

Behind the panel sits `~/.config/headroom/config.json` (respects `XDG_CONFIG_HOME`; auto-generated on first run with `0600` permissions). Hand-editing works too — **changes apply on save** (the file is watched; nothing to click):

```json
{
  "pollMinutes": 20,
  "language": "auto",
  "claudeClient": "desktop",
  "syncDesktopSessions": false,
  "followInUse": true,
  "autoSwitch": false,
  "checkUpdates": true,
  "aliases": { "codex:codex": "work", "claude-swap:3": "eng" },
  "providers": {
    "claude-code": { "enabled": true },
    "claude-swap": { "enabled": true },
    "codex":       { "enabled": true },
    "litellm": {
      "enabled": true,
      "baseURL": "https://gateway.example.com",
      "keys": [
        { "name": "work", "apiKey": "sk-…" },
        { "name": "eng",  "apiKey": "sk-…" }
      ]
    }
  }
}
```

Set `enabled` to `false` to hide a source entirely (it won't even be refreshed). `aliases` renames accounts in the menu and menu bar — handy for hiding emails or org names; keys are the `[...]` tags printed by `--dump`, and cswap slots also pick up `cswap alias`. `language` accepts `auto` (follow system) / `zh` / `en`. LiteLLM `keys` lists every key on the one gateway, each shown as its own row; `name` is optional (without it the row uses the gateway's `key_alias`, then `…` plus the last 4 chars). Each key's account key is `litellm:<id>`, where `<id>` is the key's last 4 chars (`-2`, `-3` if two collide), so renaming doesn't break an alias. A single top-level `apiKey` (the older form) still works; Settings → Save rewrites it as `keys`. `pollMinutes` has a floor of 5 — see "Two design trade-offs" below. `claudeClient` is `desktop` or `cli` — the menu's **I'm using** choice, see "Claude Desktop or the CLI" below; leave it out and cswap users get `cli`, everyone else with Claude Desktop signed in gets `desktop`. `syncDesktopSessions` turns session mirroring on (desktop client only). `followInUse` (default `true`) makes the menu bar show the account in use; `false` shows the tightest account instead. `autoSwitch` keeps `cswap auto` running (cli client only). These four are the switches in the menu — clicking one writes the same key. `checkUpdates` (default `true`) set to `false` stops the daily look for a new version.

### Let an AI configure and troubleshoot it

The config is one JSON file that applies on save, so hand the job to Claude Code / Codex or any agent. Send it this along with what you want:

```
Headroom's config lives at ~/.config/headroom/config.json (respects XDG_CONFIG_HOME); fields are in the README's "Configuration" section.
Loop until clean: edit the file → run "/Applications/Headroom.app/Contents/MacOS/Headroom" --dump --refresh
→ read the lines starting with error: / warning: → fix → run again. It applies automatically, no restart.
I want: <e.g. add a second LiteLLM key named eng, disable Codex, poll every 10 minutes>
```

Everything the menu and the Settings panel can change, an agent can change too:

| To change | An agent does |
|---|---|
| Sources on / off, LiteLLM gateway and keys, poll interval, language, display names | `providers.*`, `pollMinutes`, `language`, `aliases` in config.json |
| Which client is in use (**I'm using**) | `"claudeClient": "desktop"` or `"cli"` |
| Follow the account in use | `"followInUse": true` / `false` |
| Mirror Desktop sessions to other teams | `"syncDesktopSessions": true` / `false` |
| Auto-switch near limits | `"autoSwitch": true` / `false` |
| Auto-switch threshold, watched models | `cswap config set autoswitch.threshold 85`, `cswap config set autoswitch.model Fable` — a running Headroom restarts its `cswap auto` with the new values |
| Launch at login | `Headroom --launch-at-login on` / `off` (it's a macOS login item, so it isn't in config.json) |
| Check for / install an update | `Headroom --check-update`, `Headroom --update` (replaces the .app; restart to use it); no daily check: `"checkUpdates": false` |
| Add a Claude team | create `~/.claude-<name>`, then log in once with `CLAUDE_CONFIG_DIR=~/.claude-<name> claude` — the login itself needs you in a browser |
| Switch the CLI's account | `cswap switch <slot>` (what clicking an account does) |

Claude Desktop's team can be switched too: `Headroom.app --desktop-switch <team>`, started through `open` (see "Claude Desktop or the CLI" below), once Headroom is allowed to control the computer.

`--dump` runs without UI, so the agent checks its own work. Before the accounts it prints:

- `Config: <path> (parsed)`, or `(didn't parse; …)` with the JSON error's line and column. A file that doesn't parse runs on defaults, and the Settings panel refuses to save over it.
- How LiteLLM resolved: which source won (config `keys` / legacy `apiKey` / env / `~/.zshrc`), the gateway, and each key as `[litellm:<id>]  <name>  …<last 4>`. When a source shows nothing, look here first.
- `Claude client: …` (from config, or the automatic pick) and `In use: …` (the account the menu bar follows).
- One line per switch, saying whether it is on and whether it is actually running: `Follow the account in use: …`, `Session sync: …` (with what the next pass would copy), `Auto-switch: …` (with the threshold), `Launch at login: …`.
- `error:` lines (the exit code is then 1): a `keys` entry without `apiKey`, `keys` not a list, an empty or non-http(s) `baseURL`, a `claudeClient` that isn't `desktop` or `cli`, a top-level key with the wrong type (`"autoSwitch": "yes"`).
- `warning:` lines: duplicate keys, an `aliases` entry that matches no account, a pin left over from before 0.10.0, `claudeClient: desktop` with no Desktop team to read, a top-level key nothing reads (usually a typo), leftovers from an older version.

The menu also shows the first config error as one orange line.

## Claude Desktop or the CLI

Claude Desktop and the Claude Code CLI keep separate logins: Desktop signs in per team inside the app, the CLI uses the login cswap swaps. So "the account in use" depends on which one you work in. Pick it under **I'm using** in the menu (or `claudeClient` in config.json):

| | Claude Desktop | Claude Code CLI |
|---|---|---|
| Menu bar follows | the team Desktop is on | the cswap slot (without cswap: the default login) |
| Clicking a cswap account | switches to it (presses Desktop's ⌘⌃S) | switches to it (`cswap switch`) |
| Near a limit (auto-switch on) | switches to the team with the most headroom (⌘⌃S) | `cswap auto` switches for you |
| Session mirroring | available | — |

**How Desktop's team gets switched.** Desktop has no way to switch teams from outside, but it has a Switch organization shortcut, ⌘⌃S, that moves to the next team in its list. Headroom presses that: it brings Desktop forward, presses once, checks whether the team in `config.json` changed, presses again until it is on the target, then hands focus back to the app you were in. So:

- Headroom has to be allowed under System Settings → Privacy & Security → Accessibility (macOS asks when auto-switch is turned on). A build signed ad-hoc has to be allowed again after every rebuild, and so does the first v0.11.0 after an older one (see Install → Signing and permissions); when that happens the old Headroom entry still looks switched on but no longer counts: remove it with −, then add Headroom.app back with +; until it is, the menu item says it isn't allowed and `--dump` prints a warning.
- Desktop comes to the front for a moment. With session mirroring (below) on, one mirroring pass runs before the first press, so the target team already lists every session.
- **Switching teams stops every running task in Desktop** (Desktop's own doing). So Headroom:
  - **waits for running tasks to finish**: at the threshold, if any task is still running it looks again every 30 seconds and switches once they're done; at 100% it doesn't wait, since the tasks are stuck anyway.
  - **resumes what the switch stopped**: it finds the stopped sessions in Desktop's log, opens a new Code session with the request filled in (then presses the Send button beside that draft, or Return while that very draft has focus — if the draft isn't on screen it opens it again, so another session is never sent), and the Claude in it uses Desktop's own send-a-message-to-a-session tool to tell each one to carry on from where it was. Auto-switch asks nothing; a click on an account in the menu asks first and says how many tasks are running. One switch runs at a time.
  - Sessions are mirrored once more right before the switch (while Desktop's confirmation is up), and any leftover switch confirmations are cancelled afterwards.
  - Telling running and stopped sessions apart relies on Desktop's log, `~/Library/Logs/Claude/main.log`; `--dump` warns when a Desktop update changed its format.
- Auto-switch checks after every refresh: when any window of Desktop's current team reaches the threshold, it switches to the emptiest team whose data is under an hour old, error-free and under the threshold, then waits 10 minutes before switching again. With every team full it says so once.
- To switch by hand: click an account in the menu, or run `open -n -W --stdout /dev/stdout ~/Applications/Headroom.app --args --desktop-switch <team name or start of org uuid>`. It has to go through `open`: macOS records the permission against the app that launched it, so run straight from a terminal it would check the terminal's.

**Session mirroring.** Desktop files Code session records per team (`~/Library/Application Support/Claude/claude-code-sessions/<account>/<team>/`) and lists only the current team's folder; the transcripts themselves are shared. With **Mirror Code sessions to other teams** on, Headroom copies the current team's records into your other teams' folders whenever they change. It writes only to the other teams, never the current one, so Desktop needs no restart. Archived sessions aren't copied (a copy that already exists still gets updated), deletions follow, and a copy newer than its source is left alone. `Headroom --session-sync` shows what a pass would do.

Two caveats: this relies on Desktop's internal layout, which an app update may change — when the folders can't be found, the menu item says so instead of guessing. And connectors belong to a team, so a session continued in another team may ask you to pick them again.

## How each source works

### Claude Desktop (with "I'm using: Claude Desktop")

**First run**: Headroom walks you through two permissions; both can wait (the menu keeps an orange "Allow…" entry at the top, and Settings → Claude Desktop has them too):

1. **Read Desktop's teams and usage**: macOS asks whether Headroom may use "Claude Safe Storage" from the keychain — enter your login password and choose **Always Allow** (plain Allow asks every time). Headroom never shows this on its own during refreshes; only when you click Allow….
2. **Switch Desktop's team**: turn Headroom on under System Settings → Privacy & Security → Accessibility. If Headroom is listed and on but doesn't work, remove it with − and add it back with +.

Upgrades from v0.11.0 on keep both. An ad-hoc build of your own needs both again after every rebuild (see Install → Signing and permissions); Headroom asks again on its own. Team names default to the cswap alias or the team name minus its parenthetical, and can be changed in Settings.

Uses Desktop's own claude.ai sign-in: the team list is the one Desktop switches between, and each team's usage comes from `claude.ai/api/organizations/<team>/usage` — the same numbers as Desktop's Settings → Usage. No cswap, no per-team login.

The sign-in is Desktop's `sessionKey` cookie, stored encrypted with a key kept in the keychain as "Claude Safe Storage". macOS asks the first time Headroom reads it — choose Always Allow; an ad-hoc rebuild is asked again. The cookie is used in memory and sent only to claude.ai, never written to disk; `~/.cache/headroom/desktop.json` holds usage numbers only. When it can't be read (not allowed, Desktop signed out) the menu falls back to the cswap / config-dir rows.

> ⚠️ These are claude.ai's own web endpoints, not a published API, and may change; a change shows up as an error on these rows, not as wrong numbers.

### Claude Code

Reads `.claude.json` (`cachedUsageUtilization`) from each config directory — **never touches credentials**. Refreshing runs `claude -p "/usage" --safe-mode`: headless mode can run slash commands, fetching live quota from the server and writing it back to the cache, **without invoking the model or spending anything** (`total_cost_usd: 0`, `num_turns: 0` in the response).

**Multiple teams**: each team under the same account needs its own login state, achieved with separate config directories. **Use the panel**: Settings → **Add Claude Team…** — pick a short name, the app creates the directory and opens Terminal, you log in as usual (choosing the right team), and it appears in the menu automatically.

The manual equivalent:

```bash
mkdir -p ~/.claude-work ~/.claude-personal
CLAUDE_CONFIG_DIR=~/.claude-work claude       # pick team A at login
CLAUDE_CONFIG_DIR=~/.claude-personal claude   # pick team B at login
```

The app auto-discovers `~/.claude` and every `~/.claude-*`. Logging in once per team is dictated by Claude Code's credential model (one login state belongs to one org) — there is no way around it.

> ⚠️ **Never export `CLAUDE_CONFIG_DIR` in your shell config** — it relocates *all* your `claude` runs, losing history, settings, MCP, and plugins. Use an alias instead:
> ```bash
> alias claude-work='CLAUDE_CONFIG_DIR=$HOME/.claude-work claude'
> ```

### Claude Swap (cswap)

If you manage multiple Claude accounts with [claude-swap](https://github.com/realiti4/claude-swap), **there is nothing to set up**: the app reads its artifacts directly (the usage cache and config backups under `~/.claude-swap-backup/`), every slot account appears in the menu, and the currently active slot is marked.

Read-only — never touches its credentials or state. cswap has no background daemon: its usage cache is only rewritten while its CLI runs, so left alone this group can sit frozen for hours. So every refresh this app does — the background poll, opening the menu on stale data, or "Refresh Now" — drives cswap's own collector (`cswap list`, which reads every slot and switches nothing) and then re-reads the cache. You get the same automatic cadence as every other source. Without cswap installed, the group simply doesn't appear.

### Codex

`GET https://chatgpt.com/backend-api/wham/usage`, authenticated with the OAuth token from `~/.codex/auth.json` — the same credential and the same endpoint the Codex CLI itself uses.

> ⚠️ **Undocumented endpoint** — OpenAI may change it at any time. Blast radius is limited to `CodexProvider.swift`.

**Where the quota lives depends on the plan type** — the easiest thing to get wrong:

| Plan | Quota field |
|---|---|
| Personal (Plus / Pro) | `rate_limit.primary` / `.secondary` percentage windows |
| business / team | `spend_control.individual_limit`, denominated in **credits** (not dollars; `rate_limit` is `null` here) |

Local session rollouts (`~/.codex/sessions/**/rollout-*.jsonl`) **only record `rate_limits`**, so inspecting local files on a business plan wrongly concludes "no quota data". You have to hit the endpoint.

On a 401 (expired token) the app runs `codex doctor` once — it exchanges the refresh_token for a new access token and writes it back to `auth.json`, via the official flow, without touching your login state.

### LiteLLM gateway

[LiteLLM](https://github.com/BerriAI/litellm) is a common self-hosted AI gateway: teams use it to proxy multiple model vendors, issue per-key budgets, and centralize billing. If your company gave you a gateway key starting with `sk-` and an internal URL, it's probably this.

`GET {baseURL}/key/info` returns the key's `spend` / `max_budget` / `budget_duration` / `budget_reset_at` — how much you've spent this cycle, the cap, and when it resets. This is LiteLLM's public API, not a private endpoint, so this source is the most stable of the bunch.

Each key in `keys` is its own row in the LITELLM group, all on the one `baseURL`. A key without `max_budget` has no percentage to show, so its row reads `$0.12 spent this 30d period · resets in 4d`.

Config resolution order: config file `keys` (or the legacy single `apiKey`) → environment variables `LITELLM_BASE_URL` / `LITELLM_API_KEY` → the matching `export` lines in your shell config. Env and shell config give one key and apply only when the config file has none.

That last fallback isn't laziness — an `.app` launched from Finder **doesn't inherit shell environment variables**; without it, env-var-only setups would silently see nothing.

## Privacy & Security

This tool touches your credentials, so the boundaries are spelled out for easy auditing (the whole codebase is ~1000 lines).

**What it reads**

| File | Contents | Purpose |
|---|---|---|
| `~/.claude.json`, `~/.claude*/.claude.json` | Usage cache and account metadata, **no credentials** | Show Claude Code quota |
| `~/.claude-swap-backup/cache/usage.json` etc. | Per-slot usage and org metadata written by claude-swap's own collector, **read-only** | Show cswap account quota |
| `~/Library/Application Support/Claude/Cookies` + keychain "Claude Safe Storage" | **Desktop's claude.ai sign-in cookie (`sessionKey`)**, Desktop mode only; decrypted in memory only | Listing Desktop's teams and their usage |
| `~/Library/Application Support/Claude/config.json` | Only `lastActiveOrgUuid` and `lastKnownAccountUuid` are taken. The file also holds Desktop's encrypted token cache, which is never used or stored | Which team Claude Desktop is on |
| `~/Library/Application Support/Claude/claude-code-sessions/` | Desktop's Code session records (titles, folders, ids — no transcripts, no credentials). **Only with session mirroring on** | Mirror sessions across teams |
| `~/.codex/auth.json` | **Contains the OAuth access token** | Used solely as the `Authorization` header to ChatGPT |
| `~/.config/headroom/config.json` | The LiteLLM URL and key you entered | Query your own gateway |
| Shell config (e.g. `~/.zshrc`) | Matches only the `LITELLM_BASE_URL` / `LITELLM_API_KEY` lines | Config fallback |

**Where it sends**

- `https://claude.ai/api/organizations`, `…/<team>/usage` — with Desktop's claude.ai sign-in cookie, reading usage only (Desktop mode only)
- `https://api.github.com/repos/popring/headroom/releases/latest` — once a day, no credentials; on Update, the release's zip from GitHub
- `https://chatgpt.com/backend-api/wham/usage` — with your Codex token (the identical request the Codex CLI sends)
- `{your configured baseURL}/key/info` — with your gateway key, only to your own gateway

**No third parties, no telemetry, no analytics.** No network requests beyond the ones listed above.

**What it executes**

- `claude -p "/usage" --safe-mode --output-format json` — fetch Claude Code quota
- `zsh -lc "codex doctor"` — **only when Codex returns 401**, refreshing the expired token via the official command

**What it writes**

- `~/.cache/headroom/*.json` — only the usage numbers it needs, **never any token**
- `~/.config/headroom/config.json` — template generated on first run with `0600` permissions; loose permissions are tightened at startup
- With session mirroring on: copies of session records in your **other** teams' folders under `claude-code-sessions/` — never the current team's

**What it presses**

- Only to switch Claude Desktop's team (an account click, or auto-switch at the threshold): ⌘⌃S, sent to Desktop's process alone — never to another app, and no keystrokes are read

**What it never does**: read browser data, upload anything, or modify your login state (`codex doctor` is the official refresh flow — identical to typing it yourself).

## Two design trade-offs

**1. Refresh has a floor.** Claude Code's `/usage` only truly refetches about every 5 minutes; calls within the window get served stale data — **with exit code 0**. So the app compares timestamps before and after a refresh and only counts it as an update when the clock actually moved. The 20-minute background poll is just a safety net — opening the menu auto-refreshes anything older than 5 minutes, so what you see is always fresh; setting pollMinutes lower than 5 has no effect.

**2. Data age is always shown.** These are snapshots, not a live stream. Anything older than 10 minutes is marked stale. Better an honest "3m ago" than pretend real-time.

## Adding a new source

All data fetching lives behind the `UsageProvider` protocol; the UI only knows `Account`:

```swift
struct FooProvider: UsageProvider {
    let id = "foo"
    let displayName = "Foo"
    func readAccounts() -> [Account] { ... }                    // read local cache, no requests
    func refresh(_ account: Account) -> RefreshResult { ... }    // sync/blocking; scheduler handles concurrency
}
```

Register it in the `registered` array in `Provider.swift`. Menu bar title, grouped display, parallel refresh, and data-age labels all work without changes.

Push-style sources can return `.notSupported` from `refresh` — the UI labels it honestly instead of pretending to refresh.

## Debugging

```bash
swift run Headroom --dump              # no UI, local reads only
swift run Headroom --dump --refresh    # refresh first, then print
swift run Headroom --dump-menu         # print the menu as text, nothing to click
swift run Headroom --session-sync      # what a mirroring pass would do (--apply to do it)
swift run Headroom --desktop-org       # log the team Claude Desktop is on, and each change
swift run Headroom --check-update      # is there a newer release on GitHub? (--update installs it)
"/Applications/Headroom.app/Contents/MacOS/Headroom" --launch-at-login   # report the login item; add on / off to change it
```

For screenshots / testing, `HEADROOM_HOME=<dir>` redirects all local reads to a fake home directory, and `HEADROOM_DEMO=1` disables all network refreshes — feed it fixture data and run the real UI.

## Known limitations

- Claude Code's default directory `~/.claude` changes as you switch teams in the UI. When it points at the same team as a dedicated directory, it is auto-hidden — the dedicated directory is the stable copy.
- Subscription quotas only. API billing accounts (Anthropic Console / OpenAI Platform) are a different system and out of scope.
- A source that has never been refreshed shows "Not fetched yet" — click "Refresh Now" once.

## Feedback

Hit a bug, want a new source supported, or have any suggestion — open an
[Issue](https://github.com/popring/headroom/issues). Attaching the output of `swift run Headroom --dump` (with emails and other sensitive bits redacted) speeds up diagnosis a lot.

If you find it useful, a ⭐ **Star** is the best way to keep this project moving.

## License

MIT
