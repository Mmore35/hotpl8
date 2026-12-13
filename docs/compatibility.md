# Compatibility and supported platforms

Which platforms, provider tools and versions HotPl8 has been tested with, what is still experimental, and the limits of each provider integration.

| Surface | Candidate status |
|---|---|
| Windows PowerShell 5.1 | Primary runtime; offline tests exercise CLI, dashboard, fake providers, and isolated lifecycle. |
| macOS 14+ with PowerShell 7.5+ | Candidate. CI on macOS 15 builds the compiled program and runs its unit tests, the delivery, publication and T3 bridge suites and the Mac delivery suites. The complete offline suite runs on Windows only. The tray is Windows-only. `start.sh` installs PowerShell 7.5+ if it is missing. |
| Linux | Not supported. The download entrypoints refuse it. |
| Claude inventory | Via separately installed claude-swap; package metadata floor in prior implementation was 0.25.0, with 0.26.0 documented during development. Revalidate upstream contracts before promotion. |
| Claude switching/warming/probes | Experimental. A new policy has switching on, warming and probes off. Legacy configs preserve enabled behavior. No guarantee that prompts open a useful quota window. |
| Codex | Native app-server API; prior live account evidence used CLI 0.153.4. Synthetic local HTTP/WebSocket rollover, including the real shared policy/broker chain, is qualified separately on CLI 0.155.1. |
| Codex meters/windows | codex and codex_bengalfox; 300/10080-minute windows. Unknown shapes/constraints block automatic use. |
| Codex model selection | Native owns model choice and entitlement; HotPl8 uses the configured account quota basis without model registration. Explicit-slot launch is separate from a quota guarantee. |
| Codex warming | Unavailable after the conditional native investigation; see the [evidence gate](plans/codex-warming.md). |
| Banked resets | Codex detection and redemption are experimental. Codex CLI 0.177.4's generated app-server schema includes `rateLimitResetCredits` in `account/rateLimits/read` and [`account/rateLimitResetCredit/consume`](https://github.com/openai/codex/blob/main/codex-rs/app-server-protocol/src/protocol/common.rs). Tested with an offline stand-in. Live redemption remains unverified. The claude-swap 0.26.0 adapter supplies no banked balance. Claude notes are manual. |
| Multi-account live routing / native refresh contention | Offline mechanics covered; release acceptance still pending with independent native accounts. |
| Automatic continue | Experimental; on in new policy. Waiter and bridge covered offline; Claude Code 2.1.289 and Codex CLI 0.160.0 qualified on Windows against local stand-in services. Real subscriptions, live hosts and macOS login pickup remain pending. [Behavior and evidence](plans/automatic-continue.md). |
| T3 Code | Optional Windows adapter; native Codex 0.155.1 first/resumed turns and synthetic HTTP/WebSocket same-turn rollover with follow-ups qualified. Real multi-account billing, exhaustive child/retry races and multi-day refresh promotion remain pending. [Scope and setup](t3-integration.md). |
| Other desktop / IDE clients | Not claimed. |

The [official app-server contract](https://learn.chatgpt.com/docs/app-server) can evolve. Passing fixture tests is not proof of behavior on an untested native CLI or subscription plan. Never widen quota eligibility merely because a required field is missing. Provider permission review remains independent of technical compatibility.

## Provider boundaries

Each user signs into the native provider tools under their own agreement. HotPl8 does not supply subscriptions, redistribute provider binaries, or offer a hosted sign-in service.

Anthropic's [authentication and credential-use rules](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use) distinguish native Claude Code sign-in from third-party credential intermediation. The claude-swap adapter and its legacy credential cleanup have not been established as an approved integration. Labeling the adapter experimental or releasing this code under MIT does not change those rules. Treat Claude automation as an unresolved integration, not an endorsed or stable capability.

Publishing this source preview does not claim completed live refresh-concurrency, independent-account, reboot/sleep, or long-running scheduler qualification. Those checks belong to promotion of the corresponding feature to stable support.

The 0.2 operations candidate retains these qualification limits. The optional Windows tray has offline model/event coverage; interactive desktop and resource qualification are still required. [Delivery status](plans/subscription-roadmap.md) separates implemented features from native evidence, and the [Mac handoff](plans/macos-handoff.md) defines the native implementation work.
