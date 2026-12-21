<p align="center">
  <img src="docs/headroom-icon.png" width="128" alt="Headroom 图标">
</p>

# Headroom

[English](README.md) | **中文**

**你的所有 AI 订阅额度，抬头一眼就能看到。**

订阅了 Claude Code、Codex，公司还发了个网关 key —— 每个额度都要跑去不同的地方查，快用完了也没人提醒你。Headroom 把它们全部收进 macOS 菜单栏：菜单栏常驻一个百分比，点开看全部明细，快到上限时主动弹通知。

<p align="center">
  <img src="docs/menu.png" width="480" alt="Headroom 菜单截图">
</p>

## 能做什么

- **一处看全**：Claude Code（多个 team）、Claude Swap（cswap）的全部槽位账号、Codex、自建 LiteLLM 网关，一个菜单全覆盖
- **跟随当前在用账号**：在菜单里选你在用的客户端（Claude 桌面端 / 命令行），菜单栏数字就跟着那个客户端当前的账号 —— 桌面端是当前 team，命令行是 cswap 槽位；切换后几秒内跟上
- **兼容 cswap**：装了 [claude-swap](https://github.com/realiti4/claude-swap)（cswap）的用户零配置 —— 直接读它的用量缓存，所有槽位账号自动出现在菜单里，当前切到的槽位带「在用」标记。客户端选命令行时，**点一下账号就把 CLI 切过去**（底下就是 `cswap switch`，菜单栏跟着切）；凭证仍归 cswap 管，本应用只调它的命令
- **额度快满自动切号**：菜单里一个开关 —— 在用的号在 5h、7d 或任一单模型窗口（如 Fable）到阈值，就切到余量最多的号，并发通知告诉你；阈值在设置 →「切号阈值」里改（默认 90%）。命令行靠 `cswap auto` 常驻（没装 cswap 时菜单和设置里会提示怎么装）；桌面端靠替你按桌面端自带的「切换组织」快捷键 ⌘⌃S，见下方「桌面端还是命令行」
- **桌面端会话跨 team 可见**：Claude 桌面端的 Code 会话列表按 team 分开存，切 team 后之前的会话就看不到了。菜单里一个开关，把当前 team 的会话镜像到你的其他 team，切过去时已经在了，不用重启桌面端
- **额度告警**：正在用的账号快到上限时发系统通知，不用等到 100% 才发现
- **永远知道数据多新**：每份数据都标注「多久之前取的」，超过 10 分钟标「已过期」—— 宁可让你看见「3 分钟前」，也不假装实时
- **中英双语**：界面默认跟随系统语言，也可在设置里强制指定
- **检查更新**：每天看一次 GitHub 上有没有新版本，有就在菜单顶部提示、发一次通知；点「更新到…」下载、校验、替换、重启一步完成（不会自己偷偷装：重启时你得在场）。菜单底部也有「检查更新…」
- **无遥测**：不上传任何东西，只跟各家厂商自己的接口通信，全部代码 1000 行出头，自己就能审计

## 安装

需要 macOS 13+ 和 Swift 6（Command Line Tools 自带即可，**不需要完整 Xcode**）。

```bash
./scripts/bundle.sh && cp -R "build/Headroom.app" ~/Applications/
```

也可以直接下 [Releases](../../releases) 里打包好的 `.app`。第一次打开时 macOS 会说无法验证开发者：右键 app → 打开，或者去「系统设置 → 隐私与安全性」里放行。

**签名和授权。** 从 v0.11.0 起，发布版都用同一张自签名证书签名，macOS 会把每个新版本认成同一个 app：升级后辅助功能和钥匙串的授权都还在。从 v0.10.0 或更早升到 v0.11.0 时要最后再授权一次。自己编译时，钥匙串里有 `HEADROOM_SIGN_IDENTITY` 指定的证书（默认名 `Headroom Local Signing`）就用它签，没有就用临时签名；临时签名的包每次在 macOS 眼里都是新 app，每次重新编译都要把两项授权再给一遍。想要自己的固定签名：在「钥匙串访问 → 证书助理 → 创建证书」里建一张这个名字、类型选「代码签名」的证书。

开机自启：设置面板 →「开机自启」勾上（也可在系统设置 → 通用 → 登录项里管）。

## 配置

菜单 → **设置…**（⌘,）打开配置面板：来源开关、LiteLLM 网关地址与多个 API Key、轮询间隔、界面语言，以及**一键添加 Claude team**。保存立刻生效，不用重启。

面板背后就是 `~/.config/headroom/config.json`（尊重 `XDG_CONFIG_HOME`；首次运行自动生成，权限 `0600`），喜欢手改 JSON 依然可以，**保存即生效**（文件有监听，不用点任何东西）：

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

不想看的来源把 `enabled` 改成 `false`，那一组会整个消失（连刷新都不会跑）。`language` 支持 `auto`（跟随系统）/ `zh` / `en`。LiteLLM 的 `keys` 列出同一个网关上的每个 key，每个 key 单独一行；`name` 可省（省了就用网关的 `key_alias`，再没有就显示 `…` 加末 4 位）。每个 key 的账号 key 是 `litellm:<id>`，`<id>` 是 key 的末 4 位（撞了就加 `-2`、`-3`），所以改名不影响 alias。顶层单个 `apiKey`（旧写法）仍然有效，在设置面板点保存会改写成 `keys`。`pollMinutes` 下限 5 分钟 —— 原因见下方「两个设计取舍」。`claudeClient` 填 `desktop` 或 `cli`，就是菜单里的「我在用」，见下方「桌面端还是命令行」；不写的话，装了 cswap 的按 `cli`，其余登录过 Claude 桌面端的按 `desktop`。`syncDesktopSessions` 打开会话同步（只在桌面端客户端下运行）。`followInUse`（默认 `true`）让菜单栏显示在用的账号，`false` 则显示最紧的那个。`autoSwitch` 让 `cswap auto` 常驻（只在命令行客户端下运行）。这四项就是菜单里的开关，点菜单写的也是同一个键。`checkUpdates`（默认 `true`）设成 `false` 就不再每天查新版本。`aliases` 给账号改显示名（菜单和菜单栏都生效，适合藏掉邮箱、组织名），key 是 `--dump` 输出里 `[...]` 中的那串；cswap 槽位也会读 `cswap alias`。

### 让 AI 帮你配置和排查

配置就是一个 JSON 文件，保存即生效，所以把活交给 Claude Code / Codex 这类 agent 就行。把下面这段连同你的需求一起发给它：

```
Headroom 的配置文件在 ~/.config/headroom/config.json（尊重 XDG_CONFIG_HOME），字段见本 README「配置」节。
循环到干净为止：改文件 → 跑 "/Applications/Headroom.app/Contents/MacOS/Headroom" --dump --refresh
→ 看 error: / warning: 开头的行 → 修 → 再跑。改完自动生效，不用重启。
我要：<例：加第二个 LiteLLM key，名字叫 eng；关掉 Codex；轮询 10 分钟>
```

菜单和设置面板能改的，agent 都能改：

| 要改什么 | agent 怎么做 |
|---|---|
| 来源开关、LiteLLM 网关和 key、轮询间隔、语言、显示名 | config.json 的 `providers.*`、`pollMinutes`、`language`、`aliases` |
| 我在用哪个客户端 | `"claudeClient": "desktop"` 或 `"cli"` |
| 跟随在用账号 | `"followInUse": true` / `false` |
| 桌面端会话同步到其他 team | `"syncDesktopSessions": true` / `false` |
| 额度快满自动切号 | `"autoSwitch": true` / `false` |
| 切号阈值、要盯的模型 | `cswap config set autoswitch.threshold 85`、`cswap config set autoswitch.model Fable` —— 正在运行的 Headroom 会用新值重启它的 `cswap auto` |
| 开机自启 | `Headroom --launch-at-login on` / `off`（这是 macOS 的登录项，所以不在 config.json 里） |
| 检查 / 安装更新 | `Headroom --check-update`、`Headroom --update`（替换 .app，重启后生效）；关掉每日检查：`"checkUpdates": false` |
| 加一个 Claude team | 建 `~/.claude-<名字>` 目录，再用 `CLAUDE_CONFIG_DIR=~/.claude-<名字> claude` 登录一次 —— 登录本身要你在浏览器里完成 |
| 切命令行的号 | `cswap switch <槽位>`（点账号做的就是这个） |

切 Claude 桌面端的 team 也行：`Headroom.app --desktop-switch <team>`，要通过 `open` 启动（见下方「桌面端还是命令行」），且 Headroom 得先被允许控制电脑。

`--dump` 不起 UI，agent 自己就能验证。它在账号列表前先打印：

- `配置：<路径>（已解析）`，或「解析失败」加 JSON 出错的行列。解析失败时按默认值运行，设置面板也拒绝覆盖保存。
- LiteLLM 怎么解析的：哪个来源生效（配置 `keys` / 旧 `apiKey` / 环境变量 / `~/.zshrc`）、网关地址、每个 key 一行 `[litellm:<id>]  <名字>  …<末 4 位>`。某个来源什么都不显示时，先看这里。
- `Claude 客户端：…`（来自配置还是自动判断）、`在用：…`（菜单栏跟着的账号）。
- 每个开关一行，写明开没开、实际在不在跑：`跟随在用账号：…`、`会话同步：…`（以及下一次会同步什么）、`自动切号：…`（带阈值）、`开机自启：…`。
- `error:` 行（此时退出码为 1）：`keys` 里某项没有 `apiKey`、`keys` 不是列表、`baseURL` 为空或不是 http(s)、`claudeClient` 不是 `desktop` / `cli`、顶层某个键的值类型不对（如 `"autoSwitch": "yes"`）。
- `warning:` 行：重复的 key、匹配不到账号的 `aliases`、0.10.0 之前留下的钉住设置、`claudeClient` 是 `desktop` 但读不到桌面端当前 team、顶层有没人读的键（多半是拼错）、旧版本留下的东西。

菜单顶上也会用一行橙字显示第一条配置错误。

## 桌面端还是命令行

Claude 桌面端和 Claude Code CLI 各有一份登录：桌面端在 app 里按 team 登录，命令行用的是 cswap 换的那份。所以「当前在用的账号」取决于你在用哪个。在菜单的「我在用」里选（或写 config.json 的 `claudeClient`）：

| | Claude 桌面端 | 命令行（Claude Code CLI） |
|---|---|---|
| 菜单栏跟谁 | 桌面端当前的 team | cswap 当前槽位（没装 cswap 就是默认登录） |
| 点 cswap 账号 | 切过去（按桌面端的 ⌘⌃S） | 切过去（`cswap switch`） |
| 额度快满（开了自动切号） | 切到余量最多的 team（按 ⌘⌃S） | `cswap auto` 自动切 |
| 会话同步 | 可用 | — |

**怎么切桌面端的 team。** 桌面端没有从外部切 team 的接口，但它自带一个「切换组织」快捷键 ⌘⌃S，每按一次切到它 team 列表里的下一个。Headroom 就按这个键：把桌面端调到前台、按一下、看 `config.json` 里的当前 team 变没变，没到目标就再按，到了就把焦点还给你原来的 app。所以：

- 要在「系统设置 → 隐私与安全性 → 辅助功能」里允许 Headroom（打开自动切号时系统会弹窗问）。临时签名的包每次重新编译后都要重新允许，第一次从旧版升到 v0.11.0 也要（见「安装 → 签名和授权」）；这时列表里旧的 Headroom 开关看着是开的，其实对新版无效：先用 − 删掉，再用 + 把 Headroom.app 加回来；没允许时菜单项会标「未授权」，`--dump` 会打 warning。
- 切的时候桌面端会到前台闪一下。开着「会话同步」时，按键之前先同步一次会话列表，切过去当前 team 的会话一条不少。
- **切 team 会停掉桌面端所有正在跑的任务**（桌面端自己的行为）。所以 Headroom 会：
  - **等任务跑完再切**：到阈值时如果还有任务在跑，每 30 秒看一次，都跑完了才切；额度已经用满（100%）就不等了，反正任务也卡住了。
  - **切完自动续上**：从桌面端日志里找出被这次切换停掉的会话，开一个新的 Code 会话（预填好请求，再点这条草稿旁边的 Send 发出去；找不到 Send 就在焦点正好是这条草稿时按回车；都不行就重新打开草稿，不会发别的对话），让里面的 Claude 用桌面端自带的「给会话发消息」功能，逐个通知它们从中断处继续。自动切号全程不用你确认；点菜单里的账号手动切时会先问一句，并告诉你有几个任务在跑。同一时间只跑一次切换。
  - 真正切换前（确认框弹出时）再同步一次会话，切完把多余的切换确认框都点「取消」。
  - 判断「谁在跑、谁被停了」靠的是桌面端日志 `~/Library/Logs/Claude/main.log`。桌面端升级改了日志格式时，`--dump` 会打 warning。
- 自动切号在每次刷新后检查：桌面端当前 team 的任一窗口到阈值，就从数据 1 小时内、没报错、低于阈值的 team 里挑最空的那个切过去；切完 10 分钟内不再切。都满了就发一次通知。
- 手动切：点菜单里的账号，或在终端跑 `open -n -W --stdout /dev/stdout ~/Applications/Headroom.app --args --desktop-switch <team名或 org uuid 开头>`。必须经 `open` 启动，因为 macOS 把权限记在启动它的 app 头上，直接在终端里跑查到的是终端的权限。

**会话同步。** 桌面端的 Code 会话记录按 team 分目录存（`~/Library/Application Support/Claude/claude-code-sessions/<账号>/<team>/`），侧边栏只读当前 team 的目录；对话正文是共用的。打开「会话列表同步到其他 team」后，当前 team 的记录一有变化，Headroom 就复制到你其他 team 的目录。只往其他 team 写，不动当前 team，所以不用重启桌面端。已归档的不复制（已有的副本照样更新），删除会跟着删，副本比来源新就不覆盖。`Headroom --session-sync` 可以看一次同步会做什么。

两点注意：这依赖桌面端内部的目录结构，app 升级后可能变 —— 找不到目录时菜单项会直接说明，不会乱猜。另外连接器是跟着 team 的，在别的 team 继续旧会话时可能要重新选一次。

## 各来源怎么工作

### Claude 桌面端（选「我在用：桌面端」时）

**第一次用**：装好打开后，Headroom 会带你走两步授权，都可以之后再做（菜单顶部会一直留着橙色的「允许…」入口，设置 →「Claude 桌面端」里也有）：

1. **读取桌面端的 Team 和用量**：系统会问能不能使用钥匙串里的「Claude Safe Storage」，输入电脑登录密码后点 **「始终允许」**（只点「允许」以后每次都会再问）。Headroom 平时刷新从不弹这个窗，只在你点「允许…」时才问。
2. **切换桌面端的 Team**：在「系统设置 → 隐私与安全性 → 辅助功能」里打开 Headroom。列表里已经有 Headroom、开关也开着却不管用时，先 − 删掉再 + 加回。

从 v0.11.0 起升级不用再做这两步。自己编译的临时签名包每次重新编译都要再做一次（见「安装 → 签名和授权」），Headroom 会自动再提示。Team 的显示名默认取自 cswap 别名或 Team 名（去掉括号部分），可以在设置里改。

直接用桌面端自己的 claude.ai 登录：Team 列表就是桌面端能切换的那几个，每个 Team 的用量取自 `claude.ai/api/organizations/<team>/usage`，和桌面端设置页里看到的同源。不需要 cswap，也不需要每个 Team 单独登录。

登录取自桌面端的 cookie（`sessionKey`），它是加密存的，密钥在钥匙串的「Claude Safe Storage」里。Headroom 第一次读时系统会问，点「始终允许」；临时签名的包每次重新编译后要再允许一次。cookie 只在内存里用、只发给 claude.ai，不写盘；`~/.cache/headroom/desktop.json` 只存用量数字。读不到时（没允许、桌面端没登录），菜单退回显示 cswap / 配置目录的数据。

> ⚠️ 这是 claude.ai 网页自己用的接口，没有公开，可能会变；变了会在这几行显示报错，不会乱显示。

### Claude Code

读各配置目录里的 `.claude.json`（`cachedUsageUtilization`），**不碰任何凭证**。刷新靠 `claude -p "/usage" --safe-mode` —— 无头模式能跑斜杠命令，向服务端取实时额度并写回缓存，**不过模型、不花钱**（返回里 `total_cost_usd: 0`、`num_turns: 0`）。

**看多个 team**：同一个账号下的多个 team 需要各自一份登录态，靠多个配置目录实现。**推荐走面板**：设置 → **添加 Claude team…**，起个短名 → 自动建目录并打开终端 → 你在终端里正常登录（选对应的 team）→ 登录完成后自动出现在菜单里。

手动做等价于：

```bash
mkdir -p ~/.claude-work ~/.claude-personal
CLAUDE_CONFIG_DIR=~/.claude-work claude       # 登录时选 team A
CLAUDE_CONFIG_DIR=~/.claude-personal claude   # 登录时选 team B
```

本程序自动发现 `~/.claude` 和所有 `~/.claude-*`。每个 team 登录一次是 Claude Code 凭证模型决定的（一份登录态只属于一个 org），绕不开。

> ⚠️ **别把 `CLAUDE_CONFIG_DIR` export 进 shell 配置** —— 那会让你所有的 `claude` 都搬家，历史、settings、MCP、plugins 全都读不到。用 alias：
> ```bash
> alias claude-work='CLAUDE_CONFIG_DIR=$HOME/.claude-work claude'
> ```

### Claude Swap（cswap）

用 [claude-swap](https://github.com/realiti4/claude-swap) 管理多个 Claude 账号的话，**什么都不用配**：本程序直接读它的产物（`~/.claude-swap-backup/` 下的用量缓存和配置备份），所有槽位账号自动出现在菜单里，当前切到的槽位标「在用」。

只读、不碰它的凭证与状态。cswap 没有后台常驻进程，用量缓存只在它自己的 CLI 跑起来时才会重写，放着不管这组数字可能几个小时不动；所以本程序的每一次刷新——后台轮询、数据过期时点开菜单、以及「立即刷新」——都会去驱动 cswap 自己的采集（`cswap list`，只读全部槽位、不切号），跑完再重读缓存；节奏和其它来源完全一致，不用手动点。没装 cswap 这一组不会出现。

### Codex

`GET https://chatgpt.com/backend-api/wham/usage`，用 `~/.codex/auth.json` 里的 OAuth token 认证 —— 和 Codex CLI 自己用的是同一个凭证、同一个口。

> ⚠️ **未公开接口**，OpenAI 随时可能改。影响范围限于 `CodexProvider.swift`。

**额度长在哪取决于计划类型**，这是最容易踩的坑：

| 计划 | 额度字段 |
|---|---|
| 个人版（Plus / Pro） | `rate_limit.primary` / `.secondary` 百分比窗口 |
| business / team | `spend_control.individual_limit` 的 **credits** 额度（不是美元；此时 `rate_limit` 是 `null`） |

本地 session rollout（`~/.codex/sessions/**/rollout-*.jsonl`）**只记 `rate_limits`**，所以在 business 计划下翻本地文件会得出「没有额度数据」的错误结论。必须打接口。

token 过期时（401）会自动跑一次 `codex doctor` —— 它用 refresh_token 换新 token 并写回 `auth.json`，走官方流程，不动你的登录态。

### LiteLLM 网关

[LiteLLM](https://github.com/BerriAI/litellm) 是常见的自建 AI 网关：团队用它统一代理各家模型、按 key 发额度、集中记账。如果你们公司给你发了一个 `sk-` 开头的网关 key 和一个内网地址，多半就是它。

`GET {baseURL}/key/info` 返回这个 key 的 `spend` / `max_budget` / `budget_duration` / `budget_reset_at` —— 也就是「这个周期你花了多少、上限多少、什么时候重置」。这是 LiteLLM 自己的公开接口，不是私有口，所以这条最稳。

`keys` 里每个 key 在 LITELLM 分组里单独一行，共用一个 `baseURL`。没设 `max_budget` 的 key 没有百分比可算，那一行显示 `本周期（30d）已花 $0.12 · 重置 4天后`。

配置来源按优先级：配置文件的 `keys`（或旧的单个 `apiKey`）→ 环境变量 `LITELLM_BASE_URL` / `LITELLM_API_KEY` → shell 配置里的对应 `export`。环境变量和 shell 配置只给一个 key，且只在配置文件里没有 key 时才用。

最后一条不是偷懒 —— 从 Finder 启动的 `.app` **拿不到 shell 环境变量**，不兜这一层就等于没配。

## 隐私与安全

这个工具会碰到你的凭证，所以把边界写清楚，方便自己审计（全部代码 1000 行出头）。

**读什么**

| 文件 | 内容 | 用途 |
|---|---|---|
| `~/.claude.json`、`~/.claude*/.claude.json` | 用量缓存与账号元信息，**不含凭证** | 展示 Claude Code 额度 |
| `~/.claude-swap-backup/cache/usage.json` 等 | claude-swap 自己的采集写入的各槽位用量与 org 元信息，**只读** | 展示 cswap 账号额度 |
| `~/Library/Application Support/Claude/Cookies` + 钥匙串「Claude Safe Storage」 | **桌面端的 claude.ai 登录 cookie（`sessionKey`）**，仅在「我在用：桌面端」时；解密只在内存里 | 列出桌面端的 Team、取各 Team 用量 |
| `~/Library/Application Support/Claude/config.json` | 只取 `lastActiveOrgUuid` 和 `lastKnownAccountUuid`。这个文件里还有桌面端加密过的 token 缓存，不使用、不存储 | 知道桌面端当前在哪个 team |
| `~/Library/Application Support/Claude/claude-code-sessions/` | 桌面端的 Code 会话记录（标题、目录、id，不含对话正文和凭证），**仅在打开会话同步时** | 把会话镜像到其他 team |
| `~/.codex/auth.json` | **含 OAuth access token** | 仅用作请求 ChatGPT 的 `Authorization` 头 |
| `~/.config/headroom/config.json` | 你填的 LiteLLM 地址与 key | 请求你自己的网关 |
| shell 配置（如 `~/.zshrc`） | 只匹配 `LITELLM_BASE_URL` / `LITELLM_API_KEY` 两行 | 配置回退 |

**发到哪**

- `https://claude.ai/api/organizations`、`…/<team>/usage` —— 带桌面端的 claude.ai 登录 cookie，只读用量（仅桌面端模式）
- `https://api.github.com/repos/popring/headroom/releases/latest` —— 每天查一次新版本，不带任何凭证；点更新时再从 GitHub 下载那个版本的 zip
- `https://chatgpt.com/backend-api/wham/usage` —— 带 Codex token（和 Codex CLI 自己发的是同一个请求）
- `{你配置的 baseURL}/key/info` —— 带你的网关 key，只发到你自己的网关

**没有第三方、没有遥测、没有分析。** 除上面列出的地址外不发任何网络请求。

**跑什么子进程**

- `claude -p "/usage" --safe-mode --output-format json` —— 取 Claude Code 额度
- `zsh -lc "codex doctor"` —— **仅在 Codex 返回 401 时**，用官方命令刷新过期 token

**写什么**

- `~/.cache/headroom/*.json` —— 只落用得上的用量数字，**不含任何 token**
- `~/.config/headroom/config.json` —— 首次运行生成模板，权限 `0600`；已存在但权限过松时启动会收紧
- 打开会话同步时：往 `claude-code-sessions/` 下**其他** team 的目录写会话记录副本，从不写当前 team 的目录

**按什么键**

- 只在切桌面端 team 时（点账号，或开了自动切号且额度到阈值），对 Claude 桌面端这一个进程发 ⌘⌃S，不发给别的 app，也不读任何按键

**不做的事**：不读浏览器数据、不上传任何东西、不改你的登录态（`codex doctor` 走官方刷新流程，和你自己敲一遍完全一样）。

## 两个设计取舍

**1. 刷新有下限。** Claude Code 的 `/usage` 大约 5 分钟才真的重新取数，窗口内重复调用服务端沿用旧数据，**而且命令退出码仍然是 0**。所以程序比对刷新前后的时间戳，只有真往前走了才算更新；后台轮询默认 20 分钟只是兜底 —— 点开菜单时数据超过 5 分钟会自动刷新，看到的总是新的；手动把 pollMinutes 调密也不会低于 5。

**2. 永远显示数据年龄。** 这是快照不是实时流，超过 10 分钟标「已过期」。宁可让你看见「3 分钟前」，也不假装实时。

## 加一个新来源

数据获取全在 `UsageProvider` 协议后面，UI 只认 `Account`：

```swift
struct FooProvider: UsageProvider {
    let id = "foo"
    let displayName = "Foo"
    func readAccounts() -> [Account] { ... }                    // 读本地缓存，不发请求
    func refresh(_ account: Account) -> RefreshResult { ... }    // 同步阻塞，调度层负责并发
}
```

然后注册进 `Provider.swift` 的 `registered` 数组。菜单栏标题、分组展示、并行刷新、数据年龄标注都不用改。

被动推送型的来源可以在 `refresh` 里返回 `.notSupported`，UI 会如实标出来而不是假装刷新过。

## 调试

```bash
swift run Headroom --dump              # 不起 UI，只读本地
swift run Headroom --dump --refresh    # 先刷新再打印
swift run Headroom --dump-menu         # 把菜单打成文本，不用点
swift run Headroom --session-sync      # 看一次会话同步会做什么（加 --apply 才真的同步）
swift run Headroom --desktop-org       # 打印桌面端当前的 team，以及之后每次变化
swift run Headroom --check-update      # 看 GitHub 上有没有新版本（--update 直接装）
"/Applications/Headroom.app/Contents/MacOS/Headroom" --launch-at-login   # 看开机自启的状态；后面加 on / off 就是改
```

截图 / 测试可以用 `HEADROOM_HOME=<目录>` 把所有本地读取整体重定向到一个假家目录，
再配 `HEADROOM_DEMO=1` 禁掉全部网络刷新，喂假数据跑 UI。

## 已知限制

- Claude Code 的默认目录 `~/.claude` 会跟着你在界面里切 team 而变。它和某个专用目录指向同一个 team 时会被自动隐藏 —— 专用目录才是稳定的那份。
- 只覆盖订阅制额度。API 计费账号（Anthropic Console / OpenAI Platform）是另一套，不在这里。
- 没被刷新过的来源显示「还没取过」，点一次「立即刷新」即可。

## 反馈

用出问题、有想支持的新来源、或者任何建议 —— 欢迎开
[Issue](https://github.com/popring/headroom/issues)。附上 `swift run Headroom --dump` 的输出（记得抹掉邮箱等敏感信息）能让问题定位快很多。

觉得好用的话，顺手点个 ⭐ **Star** —— 这是让这个项目继续迭代的最好方式。

## License

MIT
