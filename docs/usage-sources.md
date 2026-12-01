# 用量获取方案

读者：实现各 Provider 的 Agent。额度规则见 [quota-shapes.md](quota-shapes.md)。

## 一、取数规则

区域按服务版本划分：面向中国大陆的版本为国内，其余为国外。每个 Provider 按下列优先级，取第一个有数据的源：

1. **本机落盘数据**：App 写下的会话日志、HTTP 缓存、JSON、SQLite。
2. **App 的本地服务**：仅在 App 主程序（Bundle ID）运行时，连接它已开放的本机端口。
3. **官方接口直连**：仅限国内，用 App 落盘的明文凭据。

硬性约束：

- 同一 App 相邻两次取数至少间隔 60 秒，所有数据源都适用。
- 国外 App 的取数若会让官方服务器收到请求（如连接本地服务，它会代为请求官方服务器），只在 App 主程序运行时进行；主程序未运行时只读落盘数据。

不用钥匙串、官方 CLI，也不在 Overglaze 内登录厂商账号。

## 二、通用实现

- **调度**（落盘数据、本地服务）：
  - 只调度设置中打开的 App（见 [design/app.md](design/app.md)「应用页」）。
  - 任何时机触发的取数都并入该 App 下一次计划的取数，不早于上次取数后 60 秒（第一章的间隔约束）。「打开 App 以更新」的提示只看 App 是否在运行，在 App 启动、退出和在设置中重新打开时立即更新；读数仍等计划的取数。
  - App 运行时每 60 秒取一次（定时器容差 10 秒，只会推迟）。App 未运行时不定时取数。
  - 另在这些时机各取一次：Overglaze 启动，App 启动、退出，打开菜单栏面板，打开设置窗口的「应用」页，解锁、唤醒。锁屏、睡眠期间不取。
- **落盘数据**：先 `stat`，修改时间变了才读、才解析。
- **官方接口直连**：
  - 查询时机按各 Provider 的章节，不用上面「调度」的时机。
  - 锁屏、睡眠期间不请求；恢复后补发期间已到期的查询。
  - 同一数据源同时只有一个在途请求。
  - 没有响应（超时、断网）或 HTTP 5xx 视为暂时失败：按该 Provider 的最小间隔重试，直到成功。连续第一次暂时失败不显示，照常显示原读数；连续第二次起显示查询失败。其他失败等下一次计划查询。
  - 收到 429 时，冷却截止时间取 `max(Retry-After, 指数退避 10 → 20 → 40 → 60 分钟)`（`Retry-After: 0` 视为未给），持久化到 `UserDefaults`；冷却期间不请求。
- 每次取数时，落盘数据不论 App 是否运行都读；本地服务按第一章只在 App 运行时连接。
- **读数**（`UsageSnapshot`）：
  - `fetchedAt` 取数据源给出的取数时间（如 HTTP 响应的 `date` 头），数据源不给时取读到的时间。
  - `account` 是读数所属账号的标识（见下文「多账户」）。
  - 同一账号的读数，比当前读数旧的不采用。
  - App 未运行、读取失败时，保留最后一次读数，状态里带上原因。
  - 已过 `resetsAt` 的窗口按 0% 显示。

### 多账户

所有 Provider 都按多账户实现，不假设一台 Mac 上只有一个账号：

- App 可能登录过多个账号（含同一账号下的不同组织、团队），随时切换；也可能同时存有几种凭据，扣同一个或不同的账户（如 DeepSeek Harness 的账号登录和 API Key）。
- 只显示 App 当前在用的账号。App 同时持有几份凭据时按账户显示：扣不同账户的各显示一份，能确定属于同一账户的合为一份；Dock 图标默认显示 App 最近使用的那份（如 DeepSeek Harness，见第四章）。各 Provider 在自己的章节写明：怎么判断当前账号，怎么发现切换。
- 账号标识存进读数的 `account`：账号 ID、组织 ID 或凭据经 SHA-256 得到的摘要（前 16 位十六进制），不存原文。它只用于比较是不是同一个账号，不显示，不写日志。
- 另一个账号的读数不和当前读数比新旧，直接替换。
- 发现切换的时机：
  - 取到新账号的读数之前就能确定已切换的（如凭据、设置文件变了），立即丢弃旧账号的读数和它在 `UserDefaults` 里的副本，等新账号的读数；等待期间状态为「正在读取」。旧账号的读数不能冒充新账号的。
  - 只有取到新账号的读数才能发现切换的（如 Claude 的缓存），新读数到来前照常显示当前读数。
- 退出登录不算切换：保留最后一次读数，状态为需要登录。之后登录的账号与读数不同时，按切换处理。

## 三、Claude Desktop（国外）

数据源：Claude Desktop 的 HTTP 缓存。

### 3.1 调度

按第二章，App 为 Claude Desktop（`com.anthropic.claudefordesktop`）。每次取数 `stat` 全部候选条目。

### 3.2 定位条目

目录：`~/Library/Application Support/Claude/Cache/Cache_Data/`。按缓存键直接算出文件名，不扫描目录：

```
key      = "1/0/https://claude.ai/api/organizations/<orgUuid>/usage<query>"
hash     = SHA-1(UTF-8(key)) 的前 8 字节，按小端解释为 UInt64
filename = String(format: "%016llx", hash) + "_0"
```

- `<query>` 有四个：`?via=plan`、空、`?skip_spend=1`、`?cedar_ember=1&skip_spend=1`。每次都 `stat` 全部候选，取响应 `date` 最新的一份。
- `orgUuid` 的候选是 Claude Desktop 在本机登录过的全部组织，每个候选都算出四个文件名：
  1. `claude-code-sessions/<accountUuid>/<orgUuid>/` 的文件夹名。登录或切换账号、组织时，Claude Desktop 建这个文件夹（切换账号时的行为未在本机核实）。
  2. `plan-usage-history.json` 各样本的 `org`。
- 这两处的修改时间（文件夹取 `claude-code-sessions/` 及其下各账号文件夹）变了才重新收集。
- **当前账号**：Claude Desktop 只取当前登录组织的用量，所以 `date` 最新的条目属于当前账号，读数的 `account` 是该组织 UUID 的摘要。切换要等新组织的条目出现才能发现，按第二章「多账户」，在那之前照常显示上一个账号的读数。
- 不用 `~/.claude.json`（Claude Code 的登录信息）和 `main.log`。不扫描目录找条目，也不猜测新的键格式。

### 3.3 读取条目

- **文件头**：`magic: UInt64 = 0xfcfb6d1ba7725c30`、`version: UInt32`、`keyLength: UInt32`、`keyHash: UInt32`、4 字节填充，之后是 `keyLength` 字节的键。校验 magic，并核对键与预期完全一致。
- **正文**：紧跟在键之后，是一个 zstd 帧（以 `28 b5 2f fd` 开头）。用 `ZSTD_findFrameCompressedSize` 取帧长后解压，解码器为内嵌的 `zstddeclib.c`。
- **响应头**：在正文之后，以 NUL 分隔，匹配 `\0date:`（前面的 NUL 避免误中 `…-update:`），按 RFC 1123 解析为 `fetchedAt`；找不到时用文件修改时间。
- **安全**：用普通 `read`，不用 `mmap`；单文件和解压后正文的上限都是 512 KB；任何一步失败都视为该条目读不出。

### 3.4 解析

用 `ClaudeProvider.pools(from:)` 解析：`five_hour`、`seven_day`、`seven_day_<model>`、`limits[]`。`five_hour.resets_at` 为 `null` 表示 5 小时窗口尚未开始。

### 3.5 状态

`plan-usage-history.json` 最后一条样本（`org`、毫秒时间 `t`）是 Claude Desktop 最近一次取用量，这次的响应也在缓存里。据此判断：

| 情况 | 状态 |
|---|---|
| 该 `org` 的条目中最新的 `date` 早于 `t − 120 秒`，或没有该 `org` 的条目 | 读取失败：缓存格式变了，需要更新 Overglaze |
| 候选文件存在，但都读不出 | 读取失败 |
| 有读得出的条目 | 取 `date` 最新的一份；Claude Desktop 未运行时附「打开 App 以更新」 |
| 没有取数记录，也没有条目 | 需要打开 Claude |

读取失败时，系统日志（`dev.jujuanel.overglaze`，类别 `claude-cache`）写明取数时间、最新条目的时间和候选文件数。

## 四、DeepSeek Harness（国内）

数据源：官方接口直连。App 为 DeepSeek Harness 桌面端（`com.deepseek.dsh`），主目录 `~/.dsh/`（下称 `<home>`）。余额与 App 是否运行无关，App 不运行时照常查询。

### 4.1 余额池

DSH 可以同时持有几份扣 DeepSeek 余额的凭据，各自可能属于不同的 DeepSeek 账户。每份凭据是一个**余额池**：

| 池 | 名称 | 凭据（`<home>/.credentials.yaml`） |
|---|---|---|
| `account` | DeepSeek 账号 | 登录令牌：`records["deepseek-account-platform/default"].payload.token`，签发方 `payload.issuer` |
| `key.<引用名>` | API Key（引用名不是 `DEEPSEEK_API_KEY` 时写作「API Key（引用名）」） | `refs.<引用名>` |

DSH 的每条模型路由扣其中一个池，按 `<home>/profiles/desktop/cordis.patch.yml` 判断：

| 路由 | 池 |
|---|---|
| `deepseek-account` | `account` |
| `deepseek-official`（`id: llm-deepseek` 一项） | `key.<config.apiKeyEnv>`，默认 `DEEPSEEK_API_KEY`；`config.baseURL` 不在 `api.deepseek.com` 时不扣 DeepSeek 余额 |
| 模型页添加的提供方（`id: llm-pi-ai` 一项的 `config.providers.<路由>`） | 端点在 `api.deepseek.com` 时为 `key.<apiKeyEnv>`。名为 `deepseek` 的路由，`baseURL` 默认 `https://api.deepseek.com`，`apiKeyEnv` 默认 `DEEPSEEK_API_KEY` |
| 其他（ChatGPT、xAI 等） | 不扣 DeepSeek 余额 |

- 列出的池：DSH 现在持有凭据的池（并入 `account` 的除外），加上 Dock 显示的池（即使它的凭据已不在）。登录令牌的池在前，API Key 按引用名排序。
- **同一账户**：登录令牌和 API Key 可能属于同一个 DeepSeek 账户，这时只算一个池。
  - 判断：用登录令牌请求 `GET <issuer>/api/v0/users/get_api_keys`（请求头同 4.3 的登录令牌）。`data.biz_data.api_keys[].sensitive_id` 是该账户每个 API Key 的打码形式，长度与原 Key 相同，只露前 5 位和后 4 位，如 `sk-d2089***…***44fc`；DSH 自己管理的 Key 为空串。某个 `key.*` 池的 Key 长度相同、前后缀都对得上，就属于登录的账户。
  - 属于时，它并入 `account` 池：扣它的路由都算 `account`，它不再单独列出和查询，设置里选定它等于选定 `account`。
  - 每对（登录令牌、Key）只问一次，结果按两者的摘要存进 `UserDefaults`，只保留 DSH 现有的组合。登录令牌或 Key 变了就重新问；没有应答时，在 `account` 池下次查询成功后再问。有结果之前两个池分开显示。
  - 没有登录令牌时，几个 API Key 池（如自建的 DeepSeek 渠道用另一个引用名）之间无从判断是否同一账户，各自分开显示。
- `account` 为凭据经 SHA-256 得到的摘要。重新登录同一账号也会换令牌，按切换处理。
- 只读这两个文件。DSH 还能从启动环境和 `.env` 读 API Key，这些 Overglaze 读不到。
- 两个文件都是 YAML，只解析块结构（缩进的映射和列表、纯量和带引号的字符串、注释）；要读的值写成其他形式（如流式、锚点、`!!js` 标签）时，视为没有这个值。

### 4.2 Dock 显示哪个池

- **自动切换**（默认）：DSH 最近一次选择或使用的、扣 DeepSeek 余额的路由所对应的池。
  - 来源是对话日志 `<home>/sessions/**/session.v4.jsonl.zstd`：DSH 每次写入追加若干 zstd 帧（帧头不带解压后大小），内容是 JSON Lines。只看两种行：`{"type":"model/selection",…,"time":<毫秒>,"data":{"provider":"<路由>",…}}`（在模型选择器里选了模型，DSH 同时把它存为新对话的默认模型）和 `{"type":"assistant/message",…,"time":…,"data":{…,"message":{…,"source":{"kind":"…","provider":"<路由>",…}}}}`（一次回复）。
  - 不扣 DeepSeek 余额的路由不改变选择。
  - 还没见过这类事件时，取新对话的默认路由（`id: agent-default-model` 一项的 `config.provider`，没有这一项时为 `deepseek-official`）；它也不扣 DeepSeek 余额时，取列出的第一个池。
  - 最近的事件（路由和时间）持久化到 `UserDefaults`。Overglaze 启动时，只完整读一遍此后写过的日志（按修改时间最新的至多 8 个），其余日志从当前末尾开始读。
- **手动**：用户在设置里选定的池，见 [design/app.md](design/app.md)「应用页」。

### 4.3 请求

| 凭据 | 请求 | 响应 |
|---|---|---|
| 登录令牌 | `GET <issuer>/api/v0/users/get_user_summary`，请求头 `x-dsh-auth-token: <token>`、`User-Agent: node`。`issuer` 必须是 HTTPS | 成功条件为 `code == 0` 且 `data.biz_code == 0`。`data.biz_data.normal_wallets[]` 是充值余额，`bonus_wallets[]` 是赠金余额，每项有 `currency` 和 `balance`（十进制字符串，可带指数，如 `0E-16`） |
| API Key | `GET https://api.deepseek.com/user/balance`，请求头 `Authorization: Bearer <key>` | `balance_infos[]`，每项有 `currency`、`topped_up_balance`、`granted_balance` |

- 超时 15 秒，不跟随重定向，响应体上限 64 KB。
- 余额为充值与赠金之和。币种取 CNY；没有 CNY 时取第一个币种；一个钱包都没有时为 0 元。
- 登录令牌给出的余额精度更高（如 `12.4774814`），API Key 给的是两位小数（`12.47`）。显示一律截断、不进位，同一账户两种凭据显示相同。
- `fetchedAt` 取响应的 `date` 头。

| 结果 | 该池的状态 |
|---|---|
| 成功 | 显示余额 |
| DSH 没有该池的凭据；HTTP 401；登录令牌的 `code == 40003` | 需要登录（DeepSeek 账号）或需要有效的 API Key；保留最后一次读数 |
| 429 | 查询失败，按第二章冷却 |
| 没有响应（超时、断网）；HTTP 5xx | 暂时失败，每 3 分钟重试一次，直到成功；连续第二次起为查询失败 |
| 其他错误（HTTP 状态、响应格式） | 查询失败 |

App 的状态（菜单栏面板、应用页首行的提示）取 Dock 显示的池；其他池的问题写在各自的余额下面。

### 4.4 调度

每个池单独调度，下面的时间都按池计。

- **发现切换**：FSEvents 监听 `<home>`（延迟 1 秒）。`.credentials.yaml` 或 `profiles/desktop/cordis.patch.yml` 变化时重新读取余额池。某池凭据的摘要与它读数的 `account` 不同即为切换：按第二章「多账户」立即丢弃旧读数，并马上查询（新账户不受上一账户的最小间隔约束）。凭据消失时保留读数，状态为需要登录。
- **一轮对话结束**：某个对话日志停止写入 5 秒即视为一轮结束。这一轮里的回复用到了哪些池，就在结束时刻 t 的 3 分钟后至少查询它们一次；没有用到 DeepSeek 路由的一轮不查询。
- **定时查询**：距该池上次查询满 60 分钟时查询一次。上次查询的时间持久化到 `UserDefaults`，Overglaze 重启后接着算。
- **尽早查询**：池的凭据切换或出现、还没有读数、在设置中打开 DeepSeek Harness 时。
- **最小间隔**：同一个池任意两次查询至少相隔 3 分钟；触发时不足 3 分钟的，推迟到满 3 分钟。
- 满足以上规则的前提下尽早查询；一次查询可以同时满足所有已到期的要求。第二章「调度」里的其他时机（打开菜单栏面板、App 启动和退出等）不查询。

## 五、Antigravity（国外）

数据源：Antigravity 桌面 App 的本地服务。`~/.gemini/antigravity/`、`~/Library/Application Support/Antigravity/` 里没有落盘的额度数据。

- **服务**：App 主程序的子进程 `language_server`（`proc_listchildpids`），随 App 退出。CSRF 令牌取自它的环境变量 `ANTIGRAVITY_SERVER_CSRF_TOKEN`。用 libproc 列出它监听的端口，逐个用 HTTP 尝试，先试上次能应答的端口。
- 不连编辑器扩展（如 VS Code 的 Google Antigravity）启动的 `agy --hub`。
- **RPC**（Connect，请求头 `x-codeium-csrf-token`）：`RetrieveUserQuotaSummary` 返回各额度组（Gemini 模型；Claude 与 GPT 模型）的 `5h` 和 `weekly` 桶，每桶有 `remainingFraction`、`resetTime`。`remainingFraction` 缺失时按 0 处理。
- **联网**：服务自带短时缓存，过期后收到查询会向 `https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary` 取数，单次约十几到几十 KB。
- **当前账号**：服务只为 App 当前登录的账号应答，每次取数都是当前账号的。目前不向服务取账号标识，`account` 为空；按第二章「多账户」，切换后的下一次取数即换成新账号的读数。
- **调度**：按第二章，App 为 Antigravity（`com.google.antigravity`）。App 启动后 6 秒内不取（服务开始监听要几秒），这期间触发的取数顺延到 6 秒后；App 退出时不取，状态为需要打开 App。App 运行但服务不应答时，状态为读取失败。

## 六、待接入的 App

| App | 区域 | 候选数据源 |
|---|---|---|
| ChatGPT（Codex） | 国外 | 1：`~/.codex/sessions/**/*.jsonl` 中的 `rate_limits`；2：ChatGPT 启动的 `codex app-server`，前提是它开放了本机端口 |
| Kimi Code、智谱 ZCode、MiniMax Code、TRAE CN、Qoder CN、CodeBuddy | 国内 | 1 → 2 → 3 |
| 其余 App | 国外 | 1 → 2 |

接入前，先在本机核实候选数据源。
