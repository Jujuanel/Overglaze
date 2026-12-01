# 主流 Coding Agent 桌面端额度形态

核查日期：2026-11-21。各家额度规则调整频繁，以官方页面为准。

收录范围：有官方桌面端（GUI 应用）的 Coding Agent。只列官方自己的计费方式，用户自行接入第三方模型或中转站的用法不在此列。

## 额度形态

| 形态 | 含义 | 图标可显示 |
|---|---|---|
| 订阅 · 滚动窗口 | 按 5 小时、日、周等窗口限额，窗口到期自动恢复 | 剩余百分比 + 窗口重置倒计时 |
| 订阅 · 月度额度池 | 每个计费周期发放一笔 credits / 积分 / 美元额度，周期结束清零 | 剩余百分比或剩余额度 + 周期重置日 |
| API 预付余额 | 先充值，按 token 扣费，没有订阅、没有窗口 | 账户余额（金额） |

「超出后」一列说明订阅额度用完后官方提供的补充方式（usage credits、加油包、按量付费等），暂不作为显示对象。

## 模型厂商的桌面端

| App | 厂商 | 官方计费方式 | 额度形态与窗口 | 超出后 |
|---|---|---|---|---|
| ChatGPT（Codex 视图） | OpenAI | ChatGPT 订阅（Free / Go / Plus / Pro / Business 等）；也可用 OpenAI API key 登录，按 API 价格计费 | 订阅 · 滚动窗口：Plus、Business 为 5 小时 + 周；Pro 目前没有 5 小时限额，周限额可能适用。Chat、Work、Codex 共用同一份额度 | 购买 ChatGPT credits；或改用 API key |
| Claude Desktop | Anthropic | Claude 订阅（Pro / Max / Ultra / Team / Enterprise） | 订阅 · 滚动窗口：5 小时 session + 周（全模型）；Max、Ultra 另有 Fable 单独周限额；Ultra 已验证账号没有 5 小时限额。claude.ai、Claude Code、Claude Desktop 共用同一份额度 | 开启 usage credits |
| Antigravity | Google | Google AI 订阅（Free / Plus / Pro / Ultra） | 订阅 · 滚动窗口：Pro、Ultra 为 5 小时 + 周；Free、Plus 只有周。分两个独立额度池：Gemini 模型、Claude 与 GPT 模型，各有自己的 5 小时与周限额 | Pro、Ultra 可用 AI credits |
| DeepSeek Harness | DeepSeek | 无订阅；DeepSeek 开放平台预充值。登录 DeepSeek 账号和填 API Key 是两种凭据，可以属于同一个或不同的账户 | API 预付余额：充值余额与赠金余额分开记 | 充值 |
| Kimi Code 桌面端 | 月之暗面 | Kimi 会员（Plus 及以上含 Kimi Code） | 订阅 · 滚动窗口 + 月度额度池：新套餐为 5 小时滚动窗口 + 月度共享额度池，无周限额；旧套餐为 5 小时 + 周 + 月度共享池。月度池与 Kimi 其他会员功能共用 | 加油包（按量付费） |
| ZCode | 智谱 | GLM Coding Plan；也可用智谱开放平台 API key 按量计费 | 订阅 · 滚动窗口：5 小时积分 + 周积分（5 小时窗口从请求起算，周窗口从下单起每 7 天刷新） | 套餐内用完需等窗口恢复，不扣账户余额 |
| MiniMax Code | MiniMax | M Plan 订阅（Go / Explore / Build）；也可用 MiniMax API key | 订阅制，与通过订阅 Key 接入的其他工具共用一份 M Plan 额度；窗口细节未核实，App 内「设置 > 用量与模型」可查 | 购买积分 |
| GitHub Copilot app | GitHub | Copilot 订阅（Free / Pro / Pro+ / Max） | 订阅 · 月度额度池：每月发放美元计价的 AI credits（Pro $15、Pro+ $70、Max $200），按月重置 | 设置预算后按量付费 |

## 编辑器 / Agent 厂商的桌面端

| App | 厂商 | 官方计费方式 | 额度形态与窗口 | 超出后 |
|---|---|---|---|---|
| Cursor | Anysphere | 订阅（Plus / Premium / Super / Ultra；旧 Pro / Pro+ / Ultra 保留给老用户） | 订阅 · 滚动窗口：新套餐为每周重置的共享额度池，没有 5 小时窗口；旧套餐按月 | Premium 及以上，第三方模型按 API 价格从预付 credit 扣 |
| Kiro | AWS | 订阅（Free / Pro / Pro+ / Pro Max / Power） | 订阅 · 月度额度池：每月 50 / 1,000 / 2,000 / 5,000 / 10,000 credits | $0.04 / credit |
| TRAE（国际版） | 字节跳动 | 订阅（Pro / Pro+ / Ultra） | 订阅 · 月度额度池：每月 $20 / $60 / $200 美元额度 | — |
| TRAE CN（TraeCode） | 字节跳动 | 免费 + 会员（Lite / Pro / Pro+ / Ultra） | 订阅 · 月度额度池：免费每月 500 积分，会员每月 2,000 – 40,000 积分；另有签到等奖励积分，各有有效期 | 增购积分 |
| Devin Desktop（原 Windsurf） | Cognition | 订阅（Free / Pro / Max） | 订阅 · 滚动窗口：日 + 周配额，具体数量未公布 | 按 API 价格付费 |
| Qoder / Qoder CN | 阿里巴巴 | 订阅（Lite / Pro / Pro+ / Ultra） | 订阅 · 月度额度池：每月 Credits，周期结束清零；用尽后仍可用基础模型，但有日、月限额 | 资源包 |
| CodeBuddy | 腾讯 | 订阅（标准 / 高级 / 旗舰），与 WorkBuddy 同账号共用积分 | 订阅 · 月度额度池：每月积分，含基础积分与限时赠送积分 | 加量包 |
| Factory Desktop | Factory | 订阅（Pro / Plus / Max）；Free 档只能自带模型 | 订阅 · 滚动窗口：5 小时 + 7 天 + 30 天三个独立滚动窗口 | Extra Usage 预付 credits |
| OpenCode 桌面端 | OpenCode | OpenCode Go 订阅（Go / Go Plus）；也有官方 Console 按量预付 | 订阅 · 滚动窗口：按模型分别设月度美元上限，5 小时窗口可用其 20%、周窗口可用其 50% | 开启 Extra Usage 后从 Console 余额扣 |
| Zed | Zed Industries | Zed Pro 订阅 | 订阅 · 月度额度池：每月含 $5 token 额度，按账单日重置 | 按 API 价格 +10% 按量付费，受月度消费上限约束 |

以下也有官方桌面端，额度形态尚未逐一核实：JetBrains Air（JetBrains AI 订阅）、Intent（Augment Code）、Replit Desktop。

## 按窗口结构归并

实现时真正决定图标画法的是窗口结构：

| 窗口结构 | App |
|---|---|
| 5 小时 + 周 | Claude（Ultra 已验证账号只有周）、ChatGPT Plus / Business（Pro 只有周）、Antigravity Pro / Ultra（两个池各一套）、ZCode、Kimi Code 旧套餐 |
| 5 小时 + 周 + 月 | OpenCode Go（按模型分别计）、Factory Desktop（30 天窗口） |
| 5 小时 + 月度池 | Kimi Code 新套餐 |
| 日 + 周 | Devin Desktop |
| 仅周 | Cursor 新套餐、Antigravity Free / Plus |
| 仅月度池 | GitHub Copilot app、Kiro、TRAE、TRAE CN、Qoder、CodeBuddy、Zed |
| 余额 | DeepSeek Harness |

## 来源

- ChatGPT / Codex：[Pricing](https://learn.chatgpt.com/docs/pricing)、[Authentication](https://learn.chatgpt.com/docs/auth)、[Moving to the new ChatGPT desktop app](https://help.openai.com/en/articles/20001276-moving-to-the-new-chatgpt-desktop-app)
- Claude：[How do usage and length limits work?](https://support.claude.com/en/articles/11647753-how-do-usage-and-length-limits-work)、[What is the Max plan?](https://support.claude.com/en/articles/11049741-what-is-the-max-plan)、[What is the Ultra plan?](https://support.claude.com/en/articles/17728952-what-is-the-ultra-plan)
- Antigravity：[Plans](https://antigravity.google/docs/plans/)、[Pricing](https://antigravity.google/pricing/)
- DeepSeek Harness：[用户协议](https://www.deepseek.com/harness/terms-of-use/)、源码 `packages/account/deepseek-account/README.zh.md`
- Kimi Code：[Kimi Code 桌面端](https://www.kimi.com/resources/kimi-code-desktop)、[会员订阅服务权益介绍](https://www.kimi.com/help/membership/membership-overview)
- ZCode / GLM Coding Plan：[ZCode 安装](https://zcode.z.ai/cn/docs/install)、[套餐概览](https://docs.bigmodel.cn/cn/coding-plan/overview)
- MiniMax Code：[MiniMax Code](https://platform.minimax.cn/docs/m-plan/minimax-code)、[M Plan](https://www.minimax.cn/m-plan)
- GitHub Copilot app：[GitHub Copilot app](https://docs.github.com/en/copilot/concepts/copilot-surfaces/github-copilot-app)；Copilot 额度取自 [WhichCodingPlan](https://whichcodingplan.com/)（第三方汇总）
- Cursor、Kiro、TRAE 国际版、Devin Desktop：[WhichCodingPlan](https://whichcodingplan.com/)、[PlanDiff](https://plandiff.dev/)（第三方汇总，链接到各家官网）；[Devin Desktop](https://devin.ai/desktop)
- TRAE CN：[套餐与计费](https://docs.trae.cn/ide_plans-and-billing?lang=zh)
- Qoder：[价格](https://docs.qoder.com/zh/account/pricing)、[Qoder CN 计费说明](https://docs.qoder.cn/product-overview/billing-description)
- CodeBuddy：[定价](https://www.codebuddy.cn/docs/ide/Account/pricing)
- Factory：[Individual Plans](https://docs.factory.com/pricing/individuals)、[Factory Desktop](https://factory.com/product/desktop)
- OpenCode：[Go](https://opencode.ai/console/go)
- Zed：[Plans & Pricing](https://zed.dev/docs/account/plans-and-pricing)
