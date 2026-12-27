# Compiled program for the display commands and the collector

Status: all six stages implemented. `version`, `status`, `explain`, what the tray shows and the dashboard (`hotpl8`, `hotpl8 watch`, `hotpl8 nyan`) are answered by a compiled Rust program, `hotpl8-native`, and by nothing else, and the same program is the collector: every wake runs in it, the reading of Codex accounts included. The launcher asks that program before it starts PowerShell, on Windows and on a Mac. The scheduler starts a wake without PowerShell on Windows and on a Mac that updates itself; the exceptions are under Limits. The same program chooses the account for a T3 session and launches Codex, and the commands that stay in PowerShell ask it for every rule about accounts: PowerShell holds no second copy of one.

Baseline read for this plan: main `b5ebd83986fd4bddabf1f556d7481a98be707a74`. Stage 2 was measured against main `c94ab0da562c07cc9b4f7c8c8d13b953b2d400af`, stage 3 against main `2323e0a640b5dcf4fb2c75e537e0b51bea3eb3bd`, stage 4 against main `9bd58798f54d6e8ddd5559a6602ba766706e5be9`, stage 5 against main `88f2220ad0dea7a27edf8891cb2d6f0091a21627`, stage 6 against main `6df426716cbfb8233b55a2e0e5f8c3e71b87913d`.

## Model allowances

The 7d row can carry a second percentage and a thin lavender line for a
reported Fable window. Each uses its own denominator. Only fresh, unique
readings with a future reset can supply a number. Expiry requires another
observation. Optional history uses a separate stream for each allowance.
The Fable choice in explain is an observation only. It has no authority to
change a login, continue a turn, or change ordinary account eligibility.
See [the Fable comparison](fable-preview.md) for the selection and test cases.

## Provider connection follow-up

The compiled broker also owns the metadata-only connection decision. Its optional
collector receipt, invalidation rules, inference boundary, and native qualification
are specified in [the connection contract](t3-provider-connection.md).

## Behavior

Commands that only print cached state move, one at a time, from PowerShell into one small program. A command that has moved has one implementation. PowerShell keeps no copy of it, and no setting brings one back.

The reason is cost. The dashboard and the read commands are the most frequently run code in the product and the most expensive: a display command spent seconds starting PowerShell and loading modules before it printed, and an animated dashboard held most of a processor core for as long as it was open. Their inputs and outputs are fully defined (cached files, the clock, the terminal), so a replacement can be checked exactly.

Most of that cost is PowerShell starting, so a moved command is asked for before PowerShell starts. On the measuring machine `hotpl8 status` took 2,153 ms through an ordinary installation before this stage and takes 217 ms after it.

The collector moves for the same reason. It is started every minute on every installation, and most of a wake was PowerShell starting and loading modules: 4.0 s on the measuring machine for a wake that reads fictional Claude accounts from a stand-in for cswap and changes nothing, 0.6 s for the same wake in the compiled program.

What the tray shows moves for the same reason. An open tray asks for its view every five seconds. In PowerShell one refresh took 826 ms and about a second of processor time in the tray's own process; asking the program takes 121 ms.

The dashboard moves for the same reason, and it is the one that never ends. With the animation showing, the PowerShell dashboard used 716 ms of processor time every second and held 213 MB for as long as its window was open. The compiled one uses about 8 ms a second and 10 MB, and close to nothing without the animation.

Two pieces of a wake stay in PowerShell, each started only when the wake has that work: keeping Claude's continue hook as the policy says, and closing an account addition the collector has now observed.

The last stage is not about speed. The commands a person runs by hand a few times a day (setup, account management, parking, pauses, doctor, the agent interface) still calculated in PowerShell the rules the program already held, and two calculations of one rule can come to disagree. Those commands stay in PowerShell, because what they do is change things a person owns, and they ask the program for each rule. Two of them moved whole, since each was a decision and little else: the choice of an account for a T3 session, which the bridge asks for on every session, and `hotpl8 codex`.

## Stages

| Stage | What moves | State |
|---|---|---|
| 1 | Packaging and `version` | On main |
| 2 | `status` and `explain`. The reader becomes the only implementation of all three. The Windows launcher asks the reader first. A live preview can run a candidate's reader | On main |
| 3 | The collector. A wake runs in the compiled program and PowerShell's collector is deleted. `tick.ps1` starts the program. The scheduler of a main delivery installation on Windows starts it without PowerShell | On main |
| 4 | What runs unattended. The collector reads Codex accounts itself, and PowerShell's Codex collection is deleted. The tray asks the program what to show, and PowerShell's tray model, alerts, explanation text and work-hours rule are deleted. An ordinary Windows installation, a Mac that updates itself and a newly scheduled ordinary Mac start a wake without PowerShell. The rules still in both languages that nothing compared are held to shared cases | On main |
| 5 | The dashboard. `watch` and `nyan` are drawn by the program, and PowerShell's dashboard and the rules only it needed are deleted. The launcher of a Mac asks the reader first. A live preview shows the dashboard a candidate's reader draws, and nothing in its place | On main |
| 6 | The other PowerShell commands (the agent interface, account management, parking, replay, doctor) ask the program for the rules it holds, and PowerShell's copy of them is deleted. The choice of an account for T3 and the Codex launch run in the program | On main |

This plan had five stages. Stage 4 was to have the tray, the dashboard and every other PowerShell command ask the program for its rules, and stage 5 was to draw the dashboard in the program. The order is changed for a measured reason. One refresh of the PowerShell dashboard on the measuring machine spends 264 ms calculating the rules, 549 ms laying out the lines and 140 ms colouring them, and with the animation 278, 637 and 297 ms; the table is under Evidence. A dashboard that asked the program for the rules alone would still spend about three quarters of every refresh in PowerShell, and would be written a second time one stage later. So the dashboard moved once and whole, in stage 5. Stage 4 took what runs with nobody watching: the Codex read of every wake, the tray's refresh every five seconds and the scheduled starts. The commands a person runs by hand a few times a day move last.

## Rules

1. One implementation. A command the reader answers has no PowerShell implementation and no switch to one. A copy whose reader cannot start says so and answers nothing.
2. The reader refuses what it cannot read, in words of its own and with status 1. It does not guess, and nothing else is asked in its place.
3. The contract below is written before the code. Every difference from the PowerShell command it replaced is listed.
4. A rule that is still calculated in two places is compared on every test run, and a stage is named that removes the second place. No rule is added to one place alone.
5. A case or an expected result is never edited only to make a comparison pass.
6. The checks stay cheap enough to run on every change. Starting a program costs more than any answer, so the reader answers all the questions of a check in one start.
7. A launcher file that sessions run from never changes its text. See [the launcher](../install.md#the-launcher).

## What is still calculated twice

A wake is not: it has one implementation, and since stage 4 that includes reading Codex accounts. What `status`, `explain`, the tray and the dashboard show is not either. What PowerShell had only for those is deleted. Stage 3 removed 37 functions and two whole files (`src/warming.ps1` and `src/provider-runtime.ps1`): the Claude collection and its window-opening schedule, warm receipts, the forecast and the usage history, the activity log, collection due times and backoff, attempt budgets, the one reason an action is blocked, and the registered-provider dispatch. Stage 4 removed ten more and two more files (`src/notifications.ps1` and `src/forecast.ps1`): the Codex collection, the tray's model and its details, the alerts, the explanation and overview text, the forecast text, the capacity display and the work hours of a schedule. Stage 5 removed the dashboard: the 59 functions of `src/dashboard.ps1` and `src/presentation.ps1` that laid it out, coloured it, animated it and ran its window, and two in `src/overview.ps1` that only it called. Both files are gone.

Stage 6 removed the rules the other PowerShell commands calculated for themselves: 67 functions and 14 files (`src/overview.ps1`, `src/insights.ps1`, `src/selection.ps1`, `src/capacity.ps1`, `src/critical.ps1`, `src/automation.ps1`, `src/replay.ps1`, `src/codex-routing.ps1`, `src/provider-contract.ps1`, `src/provider-decision.ps1`, `src/provider-observation.ps1`, `src/provider-registry.ps1`, `src/providers/claude.ps1` and `src/providers/claude-plans.ps1`). That is the overview, capacity, selection, eligibility, pauses, the policy and provider-definition checks, the Codex selection and its policy check, what an account's limits mean, the conversation with the Codex program and the search for it, the switch hold, the generation of the control files and what an action is told of them, replay, and finding cswap. The 28 functions another script calls kept their names in `src/rules.ps1`, where each is a few lines that ask the program; see [the contract](#contract-what-powershell-asks-the-program).

One rule is still in both places:

| Rule | PowerShell that still needs it | Held together by |
|---|---|---|
| The kind a failure is recorded under (`Get-Hotpl8FailureCode` in `src/collection.ps1`) | The two lanes a wake starts, which name their own failure before they answer | The `failures` cases of `tests/parity/shared-rules.json`: `tests/test-safety.ps1` asks PowerShell each one and the program's unit tests ask the program the same lines, on every run |

It stays because what it reads is PowerShell's own error, the type of the exception and the id of the error record, which cannot be handed to another program. Rule 4 holds for it: it is compared on every run, and it goes when the two lanes do.

The validation of the agent interface's pause leases is PowerShell's alone, since PowerShell is what writes them. The program reads the ledger only to answer whether a pause is in force, and a ledger it cannot read is answered as an invalid pause (`invalid_leases`), which is treated as a pause.

`tests/parity/shared-rules.json` and `tests/parity/codex-buckets.json` are the program's own expected results now, with `tests/parity/rule-cases.json`: 460 questions recorded from PowerShell's rules before they were deleted, with the answer PowerShell gave, which the program's unit tests replay on every run. Ten of them are marked as answers the program gives differently, each with the reason, and those reasons are the differences listed under the contract. Text formatting is not duplicated: PowerShell has no `status`, `explain` or tray text, and draws no dashboard.

The release in force is read in three places: delivery's Python, `launch.ps1` and the program's front door. That is one file format with three readers, not a rule decided twice, and no stage removes it while PowerShell commands remain. `tests/test-native.ps1`, `tests/test-lifecycle.ps1` and `tests/test_macos_delivery.py` send each of them into the same installation.

## How it runs

The launcher asks the reader, in the words typed after `hotpl8`. On Windows:

```text
hotpl8 <words>
  hotpl8.cmd           one line that hands over to hotpl8-launch.cmd
  hotpl8-launch.cmd    bin\windows\hotpl8-native.exe user <words>
                         0      the reader answered
                         1      the reader refused, and said why
                         other  powershell -File hotpl8.ps1 <words>
```

On a Mac the installed `hotpl8` is a shell script that does the same: it runs `bin/macos/hotpl8-native user <words>`, ends with the reader's status when that is 0 or 1, and starts `pwsh -File hotpl8.ps1 <words>` for any other. On a Mac that updates itself the launcher is delivery's Python (`delivery/macos.py`). It runs `<release>/bin/macos/hotpl8-native ask <installation> <words>` for the release it chose, ends with 0 or 1, and starts `launch.ps1` for any other.

The reader takes the words as its own when the first is `status`, `explain`, `version`, `watch` or `nyan` in any letter case, or when there is no command word, which means `watch`. The rest may only be `-StateDirectory <directory>`, `-PreviewPolicy <file>` and `-CodexExecutable <path>`, with `-AsJson` for the first three and `-ReducedMotion` and `-NoColor` for the dashboard, each by its whole name and once. `version` takes only `-AsJson` and `-CodexExecutable`. For any other words, an abbreviated parameter or a `-Name:value` spelling included, it ends with status 64 before it prints anything and PowerShell is started with the same words. `tray` is among the other words: a user who types it opens the tray's window, which PowerShell draws. A dashboard for a user with no policy, or with no account in it, is left to PowerShell the same way: taking a first account in is PowerShell's. The launcher holds no list of commands, so a command that moves later needs no new launcher.

`hotpl8.ps1` is the other way in: it is what a script calls and what a launcher falls through to. It loads `src/native.ps1` before any other module. A request for `version`, `status`, `explain` or `tray -Once` with no parameter beyond those above is handed over at once. One with other parameters is checked like any command and then handed over too. `watch` and `nyan` reach it when they were started some other way than through a launcher, or when the user had no account a moment ago: it runs the guided setup, or says that every account is parked, and otherwise hands the dashboard over. With a terminal at both ends it starts the reader on that terminal; anything else is passed the one frame the reader prints.

```text
hotpl8-native <version|status|explain|tray> --root <release> [--state <directory>] [--policy <file>] [-AsJson]
hotpl8-native <watch|nyan> --root <release> [--state <directory>] [--policy <file>] [--reduced-motion] [--no-color]
```

The reader prints the answer and ends with 0, or prints `HotPl8: <reason>` on standard error and ends with 1. `hotpl8.ps1` passes on either. When the reader's file is missing or cannot be started, `hotpl8.ps1` prints `HotPl8: This copy has no compiled reader it can start, and this command is answered by it. A release ships one; in a checkout, build it with scripts/build-native.ps1.` and ends with 1. For `watch` and `nyan` the same sentence says `and the dashboard is drawn by it`.

An open dashboard has one more ending, 75: the release it was started from is no longer the one in place, and the dashboard of the one that is should open in the same window. What started it opens that one. The copy beside a delivery launcher and `launch.ps1` each start the dashboard of the release now in force. A Windows or Mac launcher of an ordinary installation falls through to `hotpl8.ps1` as for any status that is not 0 or 1, and `hotpl8.ps1`, when the dashboard it started ends with 75, runs itself again from the file now on disk.

A [main delivery installation](../delivery.md) keeps a copy of the reader beside its launcher. That copy answers nothing itself. For words the reader owns it takes the shared lease on `runtime.lock` that every running command holds, reads `current.json`, and starts the reader of the release in force with the same words, the installation's state directory and its installation directory. It passes on 0 and 1. Anything else, a failure of its own included, becomes 64, so `launch.ps1` runs as before and reports the problem in its own words. A dashboard is the exception to the lease: it stays open for days and an update must not wait for it, so the copy holds none while one is open, as `launch.ps1` never did.

For `status` and `explain` the reader finds the state directory as PowerShell did: the parameter, then `HOTPL8_STATE_DIRECTORY`, then `stateDirectory` in the release's `install-state.json`, then the release directory. It reads the clock once per request, and reads `data/providers/*.json` and `data/capacity-profiles.json` from its own release when it runs.

Numbers are calculated as the PowerShell that collects on the platform calculates them: Windows PowerShell 5.1 on Windows, PowerShell 7 elsewhere. The two disagree about number types (5.1 reads `1.5` as a decimal and whole numbers as 32-bit; 7 reads them as a double and 64-bit), about rounding ties and about how a double is written, and the collector's own results are what the commands show.

The tray's window is drawn by PowerShell (`src/tray.ps1`) and shows what the reader answers. When it opens and every five seconds after, it starts `hotpl8-native tray --root <release> --state <directory>` and shows the title, the lines and the new announcements of the answer, which is always JSON. `hotpl8 tray -Once` prints that answer.

A command PowerShell still answers starts the program once for each rule it needs, as `hotpl8-native rule <question> --root <release>`; [the contract](#contract-what-powershell-asks-the-program) lists what is asked. The T3 bridge starts `hotpl8-native route` for each choice of an account, and `hotpl8 codex` ends in `hotpl8-native codex` on the caller's terminal. Each has its contract below.

A wake is one start of the program:

```text
hotpl8-native collect --root <release> [--state <directory>] [--cswap <program>] [--codex <program>]
                      [--powershell <program>] [--scheduled] [--observe-only] [--strict]
```

It takes `tick.lock`, reads `policy.json` and the control files, reads every registered provider that is due, checks the readings against each other, adds the forecast, history, activity and shadow decisions, and replaces `status.json` and its mirrors. It prints one line per account action. A scheduled wake ends with 0 whatever happened; with `--strict` a wake that could not read or store something ends with 1. `collector.json` records the outcome and the commit the program was built from.

`tick.ps1` keeps its path and its parameters (`-StateDirectory`, `-CswapExecutable`, `-CodexExecutable`, `-ObserveOnly`, `-Strict`, `-Scheduled`). It starts the program with the matching arguments, prints its lines and ends with its status. `hotpl8 tick` and `hotpl8 refresh` call it as before. A copy without a compiled program says `HotPl8: This copy has no compiled collector it can start.` and collects nothing.

Claude accounts are read and acted on inside the program: `cswap list --json`, each account's plan, the decision, `cswap switch`, and the one small request that opens a window. Codex accounts are read inside it too: for each enrolled home that is due, the Codex program is started in that home and asked four questions over its standard streams, as [the contract](#contract-reading-codex-accounts) says. The search for the Codex program runs once per wake.

What stays in PowerShell is `src/lane.ps1`, one start per piece of work, answering with one line of JSON:

| Lane | Started when | Does |
|---|---|---|
| `continue` | The policy, the hook record or Claude's settings file changed since the lane last finished | Adds or removes Claude's continue hook. What it was run for is kept in `continue/upkeep.json` |
| `onboarding` | An account addition is waiting for the collector to see the account | Closes it |

A wake with nothing changed starts no PowerShell at all. On Windows a lane runs in Windows PowerShell 5.1; elsewhere in the PowerShell named with `--powershell`, or `pwsh`.

What the scheduler starts every minute depends on the installation:

| Installation | Started |
|---|---|
| Updates itself, Windows | The copy of the program beside the launcher, with the one word `wake`. That copy takes the shared lease on `runtime.lock`, reads `current.json` and starts `collect --scheduled` in the release in force. A release from before stage 3 that a rollback puts back in force has no compiled collector, and the copy starts its `tick.ps1` in PowerShell as `launch.ps1` did. The task is registered this way only when the copy beside the launcher is the release's own, and with `tick.ps1` otherwise |
| Updates itself, Mac | The job runner (`delivery.py job collector`), which starts the program of the release in force as `wake <installation> --powershell <pwsh>` with the installation's runtime bindings. The program takes the same lease, reads the same pointer and starts `collect --scheduled` with those words in the release in force |
| Ordinary, Windows | The collector of the release under `app`, when that release and the one kept under `previous` both have one. Otherwise `tick.ps1` through PowerShell, which every release answers to |
| Ordinary, Mac | The compiled collector, with the PowerShell its lanes are to use, for a job this release writes. A job written earlier starts `tick.ps1` through PowerShell and is kept |

An update in progress is not a failure anywhere: the wake ends with 0 and the next one collects. Whichever way a wake is started, it is the same collector.

Further arguments exist for the tests, and no launcher or script sends them: `--now <instant>` and `--zone <minutes>` answer for that instant and offset instead of the machine's; `--shell desktop|core` chooses the number rules; `--dump`, with `-AsJson`, prints each number's type and exact digits; `batch <file>` answers many requests in one start. For `watch` and `nyan`, `--size <columns>x<rows>` prints one frame as a terminal of that size would show it and ends, with `--offset <lines>` scrolled, `--at <seconds>` into the animation, `--frozen`, `--colours true|indexed`, and `--plain` or `--ansi` for the text alone or the escape sequences a terminal is sent. `hotpl8-native self-check` prints `hotpl8-native sha=<commit>` for the build script, delivery and the tests. The build commit is compiled into the binary by `scripts/build-native.ps1`; CI builds the file once per platform, tests that file and packages that file.

## Contract: `version`

| Behavior | Label | Notes |
|---|---|---|
| `hotpl8 version` prints `<VERSION> main <first 12 characters of sha>` for a release with a build identity, the bare version otherwise, exit 0 | Preserve | |
| `VERSION` is read as UTF-8, with or without a byte order mark, and trimmed | Preserve | |
| A missing, null or empty `sha` in `build-info.json` prints the bare version | Preserve | |
| `version -AsJson` reports `version` and the whole build record in file order | Preserve | Layout as for the other commands, below |
| A copy without a `VERSION` file, or with one that names no version | Change on purpose | Refused: `This copy of HotPl8 has no VERSION file.` or `This copy of HotPl8 has a VERSION file that names no version.` |
| `version` no longer loads the other modules, resolves the state directory or prepares onboarding tools | Change on purpose | A fault in those steps no longer stops `version` from printing |
| `version` with `-StateDirectory` or another parameter it does not read | Preserve | Goes through PowerShell's usual checks first; the reader then answers |

## Contract: `status` and `explain`

| Behavior | Label | Notes |
|---|---|---|
| `hotpl8 status` and `hotpl8 explain` print the same lines for the same files at the same instant, exit 0 | Preserve | Compared with `tests/parity/expected-status.txt` and `expected-explain.txt`. The first version of each was what PowerShell printed; faulty lines of `explain` were then removed on purpose, listed under [the tray's differences](#differences-from-the-powershell-tray) |
| `-AsJson` reports the same properties with the same values and number types | Preserve | Compared value by value and type by type with what PowerShell's rules calculate |
| `-PreviewPolicy FILE` and the state directory order | Preserve | |
| `No cached status. Run hotpl8 refresh.` and `No observation. Run hotpl8 refresh.` | Preserve | |
| `No valid policy.json. Run hotpl8 setup or see docs/install.md.` and the policy checks | Preserve | The same words |
| The stale notices: a reading older than 900 seconds or more than 5 seconds ahead of the clock | Preserve | |
| Agent pauses, the manual pause, and an invalid pause file | Preserve | |
| Reset times in the Codex lines use the machine's time zone | Preserve | |
| Provider definitions and policies are checked by the same rules, with the same messages | Preserve | See the exceptions below |
| `refresh` and `tick`, which print status after collecting | Preserve | Not moved; they still run in PowerShell |

### Differences from the PowerShell commands

| Difference | Notes |
|---|---|
| `HOTPL8_NATIVE` is not read | There is no PowerShell implementation to choose |
| Layout of `-AsJson` text | Two-space indentation, `\uXXXX` for every non-ASCII character, and objects PowerShell built from hash tables in a fixed key order. The two PowerShell versions already differed from each other here. Numbers are written as the platform's `ConvertTo-Json` writes them |
| Output does not follow regional formats | PowerShell formatted some numbers and times by the regional settings of the session. The reader always writes what an English session wrote |
| Numbers follow the platform, not the caller | `pwsh` on Windows gets Windows PowerShell 5.1's numbers, the ones the collector on that machine calculates |
| A state file that is not JSON as HotPl8 writes it is refused | PowerShell's parser took comments, trailing commas, single-quoted text, repeated or empty property names, `\/Date(...)\/` text, a number beyond 64 bits or with more digits than a decimal holds, and `-0.0`. The reader refuses each and names the file and the place: `status.json is not JSON as HotPl8 writes it (line 1, column 2).` It also refuses a file over 1,000,000 bytes or nested more than 20 deep |
| A time that is not `yyyy-MM-ddTHH:mm:ss[.fraction]` with `Z` or an offset is refused | PowerShell parsed many other forms by regional rules |
| A value of a kind the rules do not expect is refused where PowerShell's own conversion was an accident | An array where an object belongs, a lease ledger that is not an object, a one-item list holding another list, an identifier edited to hold non-ASCII text, provider IDs whose order depends on the machine's sorting tables. The refusal names the line of the reader's source that stopped: `This state cannot be shown: one of its values is not one HotPl8 writes (<file>:<line>). Run hotpl8 refresh; if that changes nothing, run hotpl8 doctor.` |
| Provider definitions: a file that is not strict JSON | `codex.json is not JSON as HotPl8 writes it (line N, column M).` in place of `Invalid provider definition JSON.` A copy without `data/capacity-profiles.json` says `This copy of HotPl8 has no data/capacity-profiles.json.` |
| A number written with an exponent is read as the nearest double | Windows PowerShell 5.1 reads about one such number in five thousand one unit in the last place away, and writes about one double in two thousand with fifteen digits where seventeen are needed or the reverse. The reader's text always reads back as the double it wrote. `1e400`, `1e-400`, `5E-324` and `-0e0` are refused |
| `status` does not stop on a schedule time zone the machine does not know | PowerShell failed the whole command |
| The clock is read once per request | PowerShell read it at each use, a few milliseconds apart |
| A provider with no account in the policy is said to have none: `status` prints `Codex: no accounts.` or `Claude: no accounts.`, and the overview gives no collector health for it | PowerShell printed `Codex: not configured or no observation yet.` or `Claude: active slot ...`, and `No accounts enabled; provider readings stale` once the collector's last success for it aged, though no account was left to collect. A disabled account is still an account, and keeps both |
| The reader is not stopped after a time limit | It reads a bounded amount and starts nothing |
| On Windows the plain spellings do not start PowerShell | A profile-free PowerShell start was the larger part of each command. Output sent to a file or a pipe is written in the console's code page with CRLF line ends, as Windows PowerShell wrote it; this is compared byte for byte |
| Every other command costs one reader start more on Windows | About 0.1 s; see Evidence |
| A command typed in a dashboard's window after the launcher under it is removed | See [the launcher](../install.md#the-launcher) |
| An install, update or rollback that meets a release whose reader is answering | The reader runs for about 0.1 s. An update moves the release aside, which Windows allows under a running program. A rollback or an uninstall on Windows removes it, and since stage 5 refuses before it removes anything; see [the dashboard's differences](#differences-from-the-powershell-dashboard). Main delivery waits for the lease |

## Contract: a wake

| Behavior | Label | Notes |
|---|---|---|
| `status.json`, `status.js`, `status.txt`, `collector.json`, `events.jsonl`, `history.jsonl`, `activity.json`, the warm receipts, attempt records and `cred-audit.log` hold the same data for the same inputs | Preserve | Compared as data, file by file, with the PowerShell collector before it was deleted; see Evidence |
| The same decisions: which account is switched to, which window is opened, which probe is sent, and which of them a pause, a hold, the schedule, a budget or monitor mode blocks | Preserve | |
| The lines a wake prints, and its exit status with and without `-Strict` | Preserve | |
| `tick.lock` first, then `action-control.lock`; a second wake that finds the first lock held leaves | Preserve | |
| Due times and backoff: a healthy provider on its own interval, a failing one after 5, 10, 20 and then 30 minutes, a local write failure at the next wake | Preserve | Which Claude collection is a failing one changed: see [the differences](#differences-from-the-powershell-collector) |
| A failed read never looks fresh, never authorizes a credential change, and leaves the last complete snapshot in place | Preserve | |
| `tick.ps1` and its parameters | Preserve | `-CodexReader`, which only tests passed, is gone |
| Codex accounts | Preserve | Read by the program since stage 4; see [reading Codex accounts](#contract-reading-codex-accounts) |
| The continue hook and onboarding completion | Preserve | Still PowerShell, in a lane |
| Byte order marks and line ends of the files a wake writes | Preserve | The status files with a mark, `cred-audit.log` without, as PowerShell wrote them on the platform |
| A byte order mark at the start of what cswap prints is not part of its answer | Preserve | |

### Differences from the PowerShell collector

| Difference | Notes |
|---|---|
| `warmOutcome` of an account with no warm request is `null` | Windows PowerShell 5.1 wrote an empty object, and the dashboard showed an empty `warm:` note for it |
| Members of a file PowerShell built from a hash table come in one fixed order | Their order used to depend on the PowerShell version. The data is the same |
| `recentActions` are sorted by their times as plain text, and events of one instant keep the order they were recorded in | PowerShell sorted by the session's language rules, and Windows PowerShell 5.1 could reorder events of one instant |
| A lane that does not answer (it could not start, ran out of its 90 seconds or printed something else) has failed, and what it was for waits for the next wake: `continue_hook_failed` is recorded for the continue hook, and an account addition stays open | There was no second process to fail |
| The continue hook is looked at only when one of its inputs changed | PowerShell rewrote or checked it on every wake. The memo is `continue/upkeep.json` |
| The onboarding step runs only when an addition is waiting | PowerShell loaded the onboarding modules on every wake |
| Lanes on Windows always run in Windows PowerShell 5.1 | A wake started from `pwsh` used to do all of its work in `pwsh` |
| cswap is looked for on `PATH` as `.com`, `.exe`, `.bat` or `.cmd` | PowerShell also found scripts and aliases, which it could not start as a program |
| A credential file over 1 MiB is unreadable | PowerShell read any size |
| A state file that is not JSON as HotPl8 writes it is unreadable | PowerShell's parser took comments, trailing commas and single-quoted text. An unreadable pause still blocks every action, an unreadable hold still blocks nothing, and an unreadable record of the collector's own is still started over |
| A Codex collection that fails is recorded with the program's own failure code and place | The lane reported a PowerShell file and line |
| `codex-state.json` is written in the layout of `status.json`, two-space indentation | Windows PowerShell's wide layout. The data is the same, and every other reader of the file reads it as data |
| A Codex collection uses the policy and the previous snapshot the wake already read | The lane read `policy.json` and `status.json` a second time |
| A switch hold whose time is spelled with a small `t` or `z`, or whose `reason` is a list, is a hold | Found by the shared cases in the collector stage 3 put on main, which dropped both. PowerShell held, and a hold that is dropped lets a switch through. The program now reads them as PowerShell does: a list's items joined by spaces |
| A `hold.json` that is a list of objects, or whose `reason` holds an object inside a list, is no hold | Found the same way and left as it is: PowerShell read the members of the list's items and held under a reason such as `@{a=1}`. Pinned in `native/src/automation.rs` |
| A pause whose `until` is a date with no time is a pause that cannot be read | Found the same way and left as it is: PowerShell took it as a pause until that midnight. It blocks every action either way, and the program also marks the state unsafe. Pinned in `native/src/control.rs` |
| A hold whose `until` is a date with no time ends at the machine's own midnight in both | No difference, but not a shared case: the answer carries the machine's time zone, so each side checks it with the zone in hand |
| A Claude collection in which cswap answered for at least one of the policy's accounts is not a failing one, whatever it said of them, and cswap is read again at the next wake. The wait of 5 to 30 minutes is kept for a cswap that is missing, runs out of its time, exits with an error, prints what cannot be read, or lists none of the policy's accounts | PowerShell also waited when no account had a reading younger than `maxUsageAgeS`. cswap makes a request only while it is being read and spaces its own requests, up to 30 minutes apart after a refusal, so the wait could bring no reading and hid the next one: every account read `RETRYING LATER` until the wait ran out, and an installation with one account did so each time its only reading passed 15 minutes. An account with a second one that was read never waited. A reading past `maxUsageAgeS` is as it was: not fresh, no ground for a switch, a window or a probe. While cswap's own cache plans to read that account again (its `nextPollAt` for this same reading, no more than 1980 s after it, and no more than 120 s ago), the slot carries `pacedUntil`, its wake is complete and nothing says it is old. When that planned read was refused (`lastError` `http-429`), cswap leaves `nextPollAt` as it was and does not read the account again before its `backoffUntil`: that wait is the planned read instead, while it is no more than 4500 s after the refused attempt, the attempt came after this reading, and it ends no more than 7200 s after the reading (cswap's `RETRY_AFTER_FLOOR_CAP_S` and `RATE_LIMIT_TRUST_MAX_AGE_S`). A wait after any other failure is not pacing. The same holds for an account cswap lists `unavailable` with a `lastGoodUsage` after a 429 once a window in that reading has reset: its last good reading is used as a paced one. Past that, or without that cache, it is shown with its age, or as unavailable, and its wake is incomplete. Pinned in `native/src/wake.rs`, `native/src/cswap.rs` and `native/src/claude_tick.rs` |
| A late reading of the account in use is no ground for leaving it either. When the only switch on offer would not be made were that account judged by its last reading as if it were young, the account is kept. That holds while the reading, `ok` or the `lastGoodUsage` of one listed `unavailable` or `token_expired`, is no more than twice `maxUsageAgeS` old. cswap lists the account in use `token_expired` for the wakes in the five minutes before its sign-in token ends while it is not due a read, and renews the token at its next read; once the work has moved, that account is no longer in use and is listed with its reading again, which is why the one move away came straight back. An account that is lost, off, blocked for its model, one a person has to sign in again (`relogin_required`, `no_credentials`, `foreign_credential`, `keychain_unavailable`), or whose last reading would itself move the work is not kept this way | The late account was out of the running, so the one other account was the only choice left, even one nearly spent for the week. The next good reading moved the work straight back: a switch and its return a minute or a few apart, often enough to stop agents at work. Pinned in `native/src/claude_tick.rs` |
| A change of the Claude account is one `active_changed` event in `activity.json` | It was written twice, at the same time with two ids, wherever Codex was configured too: a Codex view is made from the whole snapshot and so carried Claude's `active`, and both providers record in the same `activity.json`. Only the Claude family's pass records it now. Pinned in `native/src/insights.rs` |

## Contract: the account in use while its five-hour window has not started

Under `soonest-reset`, a reset time that cannot be measured sorts behind every known one. An account whose five-hour window has ended and has nothing used in the next one has no reset time until a request starts that window, so at the end of every window it fell behind an account with no five-hour limit (whose reset is its weekly one), was switched away from, and came back minutes later once the warm (or any request) started the window again.

| Behavior | Notes |
|---|---|
| The account in use is kept when it is still eligible, its short window has nothing used (100% left) and no reset time, and the best other account resets no sooner than a fresh five-hour window here would end (now plus 300 minutes, less `resetLeadMin`), or has no reset time | Only the hold on a change is widened: the ranking is unchanged, so an account that is not in use and has not started its window still sorts behind one that has, and is not switched to. An account whose own five-hour window resets sooner is still moved to, as before: once the window here starts it would rank behind that one anyway |
| An account in use with some of its short window used and no confirmed reset is not kept by this rule | For Claude its reading is `reset_unconfirmed` and it is not eligible, as before. A Codex window whose anchor is unconfirmed stays eligible with no reset time, and is not kept, because it is not 100% left |
| The rule is part of the decision every provider shares | So a Codex account in use whose short window reads 100% left with no confirmed reset is kept the same way |

## Contract: a Claude reading with no five-hour window

A verified Ultra account has no five-hour limit, and an unverified one has a temporary limit until it is verified ([Anthropic](https://support.claude.com/en/articles/17728952-what-is-the-ultra-plan)). Pro and Max have the limit. A reading says none of this: for an account with no limit the row is simply left out, and nothing marks that as intended. So absence alone proves nothing, and only the plan can explain it.

| Behavior | Notes |
|---|---|
| A slot has no five-hour limit only when cswap's `usageStatus` is `ok`, the reading has a `sevenDay` row and no `fiveHour` row, and the plan explains the absence | The plan explains it when it was detected as `claude-max-20x`, or when asking has since failed and the last answer for the same identity was `claude-max-20x` no more than 7 days ago. Seven days bounds how long a change of plan can go unseen while the plan cannot be asked. `lastDetected` is not displayed and the dashboard still says `plan unverified`; besides this, it only sizes the account in [pooled capacity](#contract-pooled-capacity-and-the-plan-an-account-is-sized-by) |
| A reading that has the row is measured as it always was, whatever the plan says | This is how an unverified Ultra account is warmed and ranked. The plan only ever explains an absence: it cannot change sign-in or grant quota |
| The slot's `limit5h` says which case it is: `none`, or `unreported` for a fresh `ok` reading with no row that the plan does not explain | Written only in these two cases, so every other slot keeps its exact shape. Pro, Max, Team, Enterprise, a tier HotPl8 does not know and an unanswered plan past its 7 days are all `unreported` |
| `none`: `fresh` is true while the reading is under `maxUsageAgeS`, and an older reading is stale as usual. `cold` is false: there is no window to open | The account counts as healthy, so `claude_observation_unavailable` and `incompleteRuns` stop by themselves |
| `none`: never warmed and left out of the turns the stagger gives. An earlier warm outcome and block stay on file and are not shown | |
| `none`: eligible on its weekly margin and scoped limits. `margin5h` does not apply, and soonest-reset ranks it by its weekly reset | The window is `not_applicable` and not required. The 300-minute window is left out of the agent API and of the capacity accounts, so the account's whole week is its primary window there |
| `unreported`: `fresh` is false and the account is ineligible, with decision reason `five_hour_not_reported` | The wake stays incomplete, so the repeated tray alert still fires |
| Probing is not affected | A probe needs a stuck sign-in, and `usageStatus: ok` is not one |
| Stored IDs do not change: `claude-max-5x` and `claude-max-20x` stay in the schema, the catalogue and saved policies. People read `Max` and `Ultra`, and `Max or Ultra (tier unknown)` for the partial answer | A cached plan row is relabelled when it is read, and `Profiles:` prints the plan's name, not its ID |

What each surface says:

`none` has no five-hour row or part on any surface. Only the week is shown, and the plan beside the name says why.

| State | Dashboard | Overview | `hotpl8 status` | Session-start line (`status.txt`) | Tray |
|---|---|---|---|---|---|
| `none` | `ACTIVE · Ultra`, then `7d` | `50% available now (estimate) / 50% weekly left; Ready` | `Solo [1] 7d 50% remaining \| ok` | `slot 1  7d 50%` | `Claude Solo: ok`, `weekly used: 50%` |
| `none`, plan unanswered | as above, no plan tag, `plan unverified` | as above, no `Profiles:` line | as above | as above | as above |
| `none`, reading too old | `STALE · Ultra`, then `7d`, `last read 33m ago  ·  awaiting update` | `No account readable now / 1 expired; awaiting update; Readings stale - refresh` | as above, verdict `usage STALE (>15m), holding` | `[stale 2000s]`, `usage STALE (>15m), holding` | `Claude Solo: ok / stale`, `weekly used: 50%` |
| `unreported` | `INCOMPLETE · Max`, `5h ···· ? no reading`, `5-hour limit not reported  ·  hotpl8 explain` | `No account readable now / 1 reported no 5-hour window; Unavailable now - see details` | `5h not reported`, verdict `slot 1 reported no 5-hour window, holding` | `5h not reported`, `[incomplete]`, `slot 1 reported no 5-hour window, holding` | `Claude Solo: ok / incomplete`, `5h used: not reported; weekly used: 50%` |

## Contract: pooled capacity and the plan an account is sized by

The provider bar is compute usable right now, pooled across accounts. Sizes are counted in one unit: one week of the provider's smallest paid plan (Claude Pro, Codex Plus). The vendors publish every other plan as a multiple of it; the catalogue, `data/capacity-profiles.json`, records each multiple and the sentence it rests on. Prices are never used.

| Behavior | Notes |
|---|---|
| An account's `weekly` is the policy's value, else its profile's, else 1 | 1 is the smallest plan, so a plan the catalogue does not know (Team, Enterprise, tier unknown, a new Codex plan) leans low and no longer sends every account to equal weight. Its confidence reads `default size` |
| An account's `fiveHour` is the policy's value, else its profile's, else `weekly × fiveHourShare` for its provider | `fiveHourShare` is one measured number per provider in the catalogue (0.1 for both). Whether an account has a five-hour window comes from its reading alone, never from the catalogue: an unverified Ultra that reports one has `10 × 0.1`, and a verified one has only its week |
| The displayed bar's total is the sum of each account's primary window in these units: its five-hour window where it has one, otherwise its week | What is left is each account's smallest window in units, capped by what is left of its week. An account below its selection margin counts as zero, as before. Since 2026-12-12 (the owner: a Codex account at 21% under a 25% margin read `~0% now` while it ran two conversations) that holds only for the calibrated `capacity` model; the displayed bar (`immediate`) counts what such an account has left |
| The equal-weight fallback and all `sessionMultiplier` weighting are gone | Every account now has a size, so bases cannot differ. `sessionMultiplier` stays in stored plan rows and in status JSON, and weights nothing |
| The weekly text beside the bar (`7d`) is weighted by `weekly` | It was an equal average of the accounts |
| `status` no longer says `(weekly cap uncertain)` | It marked a week at 20% or less that had no size to convert it by. Every week has one now, so the estimate already counts it and reads `(estimate)` |
| A Claude account is sized from the plan last known for it: a `detected` row at any age, else `lastDetected` no more than 7 days old, else none | The same answer decides a missing five-hour window above. A plan row 25 minutes old, or one that reads `unavailable` with yesterday's `lastDetected`, still sizes an Ultra as 10. What the dashboard calls detected still needs the 20-minute row |
| When Anthropic's endpoint does not answer (`unavailable`, `rate_limited`, `authentication_required`), the stored sign-in names the plan | `src/providers/claude_plan.py` matches the stored `subscriptionType` and `rateLimitTier` against a fixed table and returns `detected` with `source: stored-sign-in`. A pair the table does not hold changes nothing. The row keeps the endpoint's `retryAfterSeconds`, and the collector honours a wait for any status that carries one, so the endpoint is asked again only when it allows and its answer then replaces the stored one |
| A Codex account with no policy profile takes the catalogue profile whose `planTypes` holds its `planType` | `plus` is Plus, `prolite` Pro 5x, `pro` and `promax` Pro 20x. The order-of-price match is an inference, and 20 is a floor for `promax` |

## Contract: reading Codex accounts

| Behavior | Label | Notes |
|---|---|---|
| Each enrolled home that is due is read once: the Codex program is started in that home as `codex app-server --stdio` with `CODEX_HOME` set to it, and asked `initialize`, `account/read` without a refresh, `account/rateLimits/read` and `config/read` | Preserve | The same messages; see the differences for their spelling |
| The program is given none of the caller's `CODEX_ACCESS_TOKEN`, `CODEX_API_KEY`, `OPENAI_API_KEY` or `CODEX_SQLITE_HOME` | Preserve | |
| No sign-in is refreshed, and no token is kept, printed or passed on. A refusal is told by its number alone | Preserve | |
| One read has 12 seconds, and a home another HotPl8 process is reading is `home_busy` | Preserve | The lock of a home is the same file in both languages, so a wake and a launch still exclude each other |
| A read that fails is named as before: `home_missing`, `home_busy`, `codex_missing`, `native_codex_required`, `subscription_login_required`, `authentication_required`, `access_denied`, `rate_limited`, `rpc_failed`, `invalid_json`, `response_too_large`, `timeout`, `process_exited`, `transport_failed` | Preserve | |
| An account signed in with a key is `subscription_login_required` | Preserve | |
| What an account's limits mean: the two measured meters and their windows, a limit HotPl8 lists without measuring, a blocked meter, a reset that slides | Preserve | 102 shared cases, answered by both |
| Which accounts a wake reads and in what order: the one attempted longest ago first, none that is disabled or backing off, none once the wake's time is spent, a busy home asked again inside it | Preserve | |
| What was last read is kept when a read fails. A record follows the sign-in it was read from, and one that is not this home's starts over. One subscription in two homes is not counted twice | Preserve | |
| The recommendation for each meter, the hold and the meter asked for | Preserve | The selection rules were already the program's, for `status` |
| After all reads, one clock reading governs the hold, each meter's choice, critical state and eligibility reasons | Fix | Each slot keeps its own observation time. A changed choice records the decision time. An unchanged choice keeps its original time. |
| `codex-state.json`, `codex-observations.jsonl` cut back to its last lines, and the provider's part of `status.json` | Preserve | Compared as data with the PowerShell collection before it was deleted |
| The Codex program used: the one named; then the one HotPl8's setup installed; then the first `codex.exe` on `PATH`; then the single native program inside the package a `codex` command on `PATH` belongs to; then, off Windows, `codex` on `PATH`. A named script is `native_codex_required`, and none found is `codex_missing` | Preserve | See the differences for the bounds of the search |
| `-CodexExecutable` on `tick.ps1`, and `--codex` on `collect` | Preserve | |

### Differences from the PowerShell Codex collection

| Difference | Notes |
|---|---|
| Accounts last attempted at the same instant are read in policy order, and the order is by the instant, not its text | Windows PowerShell 5.1's sort is not stable, so two such accounts could be read in either order |
| Requests are written in one fixed member order and end with a line feed on every system | PowerShell ended them with CRLF on Windows. The messages are the same |
| An answer and `auth.json` are read by the program's own JSON reader, as UTF-8 | A member with no name, a name outside printable ASCII or a name PowerShell keeps for itself is passed over, where PowerShell answered `invalid_json` for the first and last. `/Date(` text stays text. A number with leading zeros, a raw control character inside text and an empty answer are `invalid_json`. A number too long for an integer is a double, where 5.1 made a decimal. An `auth.json` over 16,000,000 bytes is not read |
| A message that is a list is read past, and so is one whose `id` is a list | PowerShell took the list's items one by one and answered `invalid_response`, and read `[1]` as 1 |
| An error `code` that is a list or an object is `rpc_failed` | PowerShell joined a list's items into one code |
| The account's type must be the word `chatgpt` as text | PowerShell also passed `true` and a list holding the word |
| A limit's name or a plan's name that ends in a line break is not a name | PowerShell's pattern allowed one |
| A limit holding a list or an object where a number, a word or a yes-or-no belongs is `unsupported`, with no windows | PowerShell could answer `unsupported` with windows, `blocked`, or one answer per item |
| `hold` in the result is an object with `until` and `reason` | PowerShell's was a hash table, whose member order varied |
| A request that cannot be written because the program has gone is `process_exited` | In PowerShell the same moment was sometimes `transport_failed` |
| Anything else inside one read that cannot be understood is `transport_failed` | PowerShell's error for it varied with where it stopped |
| A line longer than 1,048,576 UTF-16 units is refused when it passes that length; a line ending in a lone carriage return is delivered at once | PowerShell read the whole line first |
| The search for the Codex program runs once per wake | Once per account |
| The search does not look in the two Unix library directories on Windows, uses the other architecture's single program when this one's is absent, follows no directory links and goes 16 directories deep at most | PowerShell searched without those bounds |
| A kept record of the wrong kind in `codex-state.json` makes that account start over, and a retry time that cannot be read is no backoff | PowerShell stopped the whole collection |
| A home written with Windows short names is read as its long name for as much of the path as exists | Windows PowerShell 5.1 left some short names as written when the end of the path did not exist. Such a home is `home_missing` either way. Off Windows `~` is an ordinary character |

## Contract: what the tray shows

| Behavior | Label | Notes |
|---|---|---|
| The title, the lines of the window and the announcements for the same files at the same instant | Preserve | Compared with PowerShell's tray model before it was deleted; `tests/parity/expected-tray.txt` holds them now |
| An announcement is made only when the policy asks for it and inside the schedule's work hours | Preserve | |
| Which announcements the tray already made, the icon, the menu and the five-second timer | Preserve | Still `src/tray.ps1`. The notify command keeps [a record of its own](#the-notify-command) |
| `hotpl8 tray` opens the window; `hotpl8 tray -Once` prints the view and opens nothing | Preserve | The front door leaves `tray` to PowerShell; `tray -Once` is handed to the reader |
| `tray -Once` prints `providerOverview`, `title`, `details` and `alerts` | Preserve | And one member more; see below |

### Differences from the PowerShell tray

| Difference | Notes |
|---|---|
| `tray -Once` also prints `notify`, whether announcements are asked for | The window needs it, and it asks the same question |
| Each refresh checks the policy as `status` does | PowerShell checked it when the tray started. A policy that becomes invalid while the tray runs shows `HotPl8 - view unavailable` until it is valid again |
| A missing policy is refused with `No valid policy.json. Run hotpl8 setup or see docs/install.md.` | `Provider configuration requires a policy object.` |
| State the reader cannot read faithfully is refused, and the window shows the view as unavailable | PowerShell's tolerant rules showed something. The refusals are those of `status` |
| A provider whose name holds `$` is refused | |
| A line that begins with one of four letters outside ASCII that some comparisons fold to an ASCII letter (U+0130, U+0131, U+017F, U+212A) is not taken for the line it resembles | PowerShell's comparison folded them |
| Errors of `tray -Once` are in the reader's words | |
| Each refresh starts the program once | PowerShell calculated the view inside the tray's own process |
| `Claude: <reason>; policy <policy>` is shown for Claude's decision | PowerShell's tray left out lines by how they began, to drop the overview it showed separately, and Claude's decision line went with them. The program asks for the explanation without its overview, so nothing is filtered |
| No line for an account, a decision or a reserve that is not there, in the tray and in `explain` | PowerShell printed `Codex  []: NO OBSERVATION` without a Codex account, `Codex : next launch none; policy` and `  : ; reserve=` without a decision, and announced `codex//no-eligible` with nothing wrong. These four were found by reading the first expected files |
| `Show-Hotpl8Tray` has no `-Once`, and `src/notifications.ps1` and `src/forecast.ps1` are gone | For a script that loaded them |

## Contract: an alert away from the tray

New behavior, off until a policy asks for it. It has no PowerShell original. Which alerts there are is one set of rules in `native/src/tray.rs`; the tray and the notify command are two ways to deliver them.

### Weekly quota about to go unused

| Behavior | Notes |
|---|---|
| Asked for with `unusedQuotaAlert: {"enabled": true}`, beside `notificationsEnabled: true` | `hours` (1 to 72, 6 unless set) is how near the reset must be, `percent` (1 to 100, 40 unless set) how much must be left. Schema version 2 or 3; a setting shared by every provider. `policy.example.json` leaves both settings out: it becomes a new user's policy, and an older release would refuse it |
| An account is named when its weekly window resets within `hours` and at least `percent` of it is unused | For Claude the account's own weekly window, not a model's. For Codex the weekly window of the policy's `defaultMeter`, and only with a confirmed anchor: a window nobody started has nothing to lose |
| Only a reading that is fresh by the rule every other decision uses counts, and a disabled account is not named | No provider is asked for anything more, and no account choice changes |
| It is announced once per account and weekly reset | The alert carries `until`, an hour past the reset. An announcement with a time still to come is remembered until then, whether or not the alert is still there: a reading that goes stale and comes back, a restart, and a reset time that moves by seconds do not repeat it. The next week's does |

### The notify command

| Behavior | Notes |
|---|---|
| `notifyCommand` in `policy.json` is one line for the system's shell: `cmd.exe` on Windows, `/bin/sh` on a Mac | 1 to 2,000 characters, no control characters. It needs `notificationsEnabled: true` and keeps to the schedule's work hours, as the tray does |
| The collector runs it, once for each new alert, after the snapshot is stored | It needs no tray and works on a Mac. An observe-only wake (`hotpl8 refresh`, an observed run) neither runs it nor touches its record |
| It gets the alert as one line of JSON on its input and as environment variables | `schemaVersion`, `event`, `provider`, `slot`, `title`, `message`, `at`; `HOTPL8_EVENT`, `HOTPL8_PROVIDER`, `HOTPL8_SLOT`, `HOTPL8_TITLE`, `HOTPL8_MESSAGE`, where `none` stands for a `null`: `cmd.exe` leaves an empty variable's name in the line. An account is its slot: never a label, an address or a token. On Windows the variables hold a space for each of `& \| < > ^ "`, which `cmd.exe` would act on |
| An alert is new when it was not there at the last look. One that went away and came back is told again at most once an hour | The record is `notify-state.json`, the collector's own: the tray keeps `notification-state.json`, so neither silences the other |
| The record is written before the command starts | A wake that is ended in the middle loses that one alert and never repeats it every minute |
| 30 seconds each, then the command and what it started are ended. No further command starts once 10 seconds have gone; what is left is told by the next wake | A wake has 225 seconds and holds `tick.lock` meanwhile, and `hotpl8 pause` and a policy edit fail at once on a held lock |
| A command that cannot start, overstays or ends with another status than 0 is `notify_failed` in `events.jsonl`, with the kind of alert and the status | Not what it printed, and not the command. It is not tried again, and it never fails the collection or stops a switch |
| Changing the command, or turning it or the notifications off, starts the record over | So a corrected command is told what is wrong now |
| No HotPl8 command, agent operation or MCP tool sets, changes or shows it | It runs as the user, so only an edit of `policy.json` does. Pinned in `native/src/agent.rs` |
| A collector that has stopped cannot say so | The tray can. A wake that runs again after a stall reports what it finds then |

HotPl8 contacts nobody itself. A release before these settings refuses a policy that holds either one, so both must be taken out before going back to one.

## Contract: the dashboard

| Behavior | Label | Notes |
|---|---|---|
| `hotpl8`, `hotpl8 watch` and `hotpl8 nyan` show the same frame for the same files at the same instant: every character, and the foreground and background colour of every cell | Preserve | Compared cell by cell with the PowerShell dashboard before it was deleted, in twelve views of every case; see Evidence. `tests/parity/expected-watch.txt` holds the frame of each parity case now |
| The layout by size: 110 columns at the widest, the compact layout under 32 rows, and `Make the terminal larger.` under 48 columns or 17 rows | Preserve | |
| The animation: the same sprite, rainbow and stars at the same moment, in both sprite sizes, and the frozen frame | Preserve | The frames are still `data/nyan-frames.json`; `THIRD_PARTY_NOTICES.md` names their source |
| Colours: 24-bit, and the fixed 256-colour palette in Apple Terminal | Preserve | |
| Keys: Q, Escape and Ctrl+C close it; Space freezes and resumes; the arrows, Page Up, Page Down, Home and End scroll, a page being ten lines | Preserve | |
| The state is read again every second unless frozen. Only files are read: no provider is started and no file is written | Preserve | |
| `-ReducedMotion`, `-NoColor`, `NO_COLOR`, `HOTPL8_REDUCED_MOTION`, and `display.reducedMotion` and `display.noColor` in the policy | Preserve | |
| Output or input that is not a terminal is given one plain frame, 100 columns wide and as tall as it needs, and the command ends | Preserve | |
| On leaving, the terminal is as it was found: its screen, cursor and input mode, and on Windows its title | Preserve | |
| The dashboard of a main delivery installation names its release and update state in the window title, `HotPl8 main <12 characters> \| <state>`, and ends with 75 within about a second of another release coming into force; that release's dashboard opens in the same window | Preserve | |
| A user with no policy or no account is taken through guided setup, and one whose accounts are all parked is told so | Preserve | Still PowerShell; the reader answers 64 for both |
| The documentation images | Preserve | The 13 images drawn from the reader's frames are byte for byte those drawn from the PowerShell dashboard |

### Differences from the PowerShell dashboard

| Difference | Notes |
|---|---|
| State the reader cannot read faithfully is refused | The refusals are those of `status`: a state file that is not JSON as HotPl8 writes it, a value of a kind the rules do not expect, an account list that cannot be read. PowerShell's tolerant rules drew something. In the comparison this was 456 of 3,600 frames, all from cases written to be malformed |
| A Codex limit whose window is not named by plain digits, or two windows of one limit with the same number, is refused | |
| A line holding characters two cells wide is padded by cells | PowerShell counted characters, so the right edge of such a line stood out by one cell for each wide character. 10 of 3,600 compared frames, all of the case with labels outside ASCII |
| Characters that take no cell or control the terminal are found by one fixed table | PowerShell asked the .NET it ran on, whose tables differ between 5.1 and 7 |
| A reset day is named in English | PowerShell used the language of the session |
| A Claude slot with a `pacedUntil` still ahead is drawn as read, with no `STALE`, in the dashboard, tray and bar | cswap waits up to 30 minutes between reads after a 429; this is expected and clears by itself. Selection still reads `fresh` alone |
| A badge's colour is chosen by comparing ASCII letters without regard to case | PowerShell's comparison folded some letters outside ASCII onto ASCII ones |
| The escape sequences sent to a terminal are fewer: a colour is named only where it changes, and a blank cell is given no foreground | The cells shown are the same |
| The overview at the top has a heading and bar only for a provider with at least one enabled account | PowerShell drew one for every registered provider, so a provider with no account, or with every account disabled, showed an all-dashed bar: the sign for capacity that cannot be read, where there was nothing to read. A provider whose every account is disabled is named only in the account list, with each account marked `DISABLED`; one with no account is not named at all. A provider whose accounts cannot be read keeps its dashed bar. With no provider left to show, the overview and the rule under it are left out. The same fault the tray and `explain` lost with "No line for an account, a decision or a reserve that is not there" |
| The account list has a section only for a provider with an account to list, whichever its driver; with none anywhere, it shows how to connect the first | PowerShell drew a section for every registered provider, so one with no account showed `0 subscriptions` over `none enrolled yet` or `none in this snapshot`. A disabled account is listed, and a Claude account enrolled and not yet read is listed even without a label, where PowerShell listed it only with one |
| The footer and the `RECENT` list show only automation events from the last 24 hours; an event without a readable time is still shown | PowerShell showed the last recorded event at any age, so a failed probe from days before stayed in the footer in amber after the account had recovered. Each account's row says its current state. `recentActions` in the status file, `status -AsJson` and `explain` are unchanged |
| A row that has stopped moving is drawn once more, at rest | PowerShell left it as it last moved until the next layout, up to a second later |
| The policy is checked every second, as `status` checks it, and `display.noColor` takes effect while the dashboard is open | PowerShell read the policy every second without checking it, and read `display.noColor` once, when the dashboard opened. A `-PreviewPolicy` file is read every second too; PowerShell read it once |
| State that cannot be read while the dashboard is open leaves the last frame in place for 5 seconds and then shows the reason, until it can be read again | An error in PowerShell's layout worker ended the dashboard |
| Layout runs between frames in the one thread | PowerShell laid out in a second runspace so that its layout, most of a second of work, did not stall the animation. The program reads the state and lays out a frame in about 3 ms |
| With colours off, the dashboard still opens on the terminal's alternate screen | PowerShell drew on the ordinary screen with cursor moves, and its last frame stayed there |
| A Windows console that does not take escape sequences is given one plain frame, like a pipe | PowerShell drew on it with cursor moves |
| An open dashboard of an ordinary installation ends with 75 within about a second of an update, and the new release's opens in the same window | PowerShell's ran the old release's code until it was closed |
| A dashboard whose release directory has gone ends with 75 after three looks | Three seconds, so that an installer moving directories is not taken for a removal |
| A terminal that takes no more output ends the dashboard with 1 | |
| **A rollback or an uninstall of an ordinary Windows installation is refused while a dashboard of it is open** | Windows does not remove the file of a program that is running, and the PowerShell dashboard held no such file. `rollback.ps1`, `uninstall.ps1` and the installer's removal of the kept release now look for a program in use before they remove anything, and say `HotPl8 cannot remove <file> while it is in use: a dashboard or a command of this installation is still running. Close it and run this again. Nothing was removed.` An update is not affected: it moves the release aside, which Windows allows |
| On a Mac the installed command starts no PowerShell for what the reader owns | It started PowerShell for every command |
| On Windows the plain spellings of `hotpl8`, `hotpl8 watch` and `hotpl8 nyan` start no PowerShell | A dashboard reopened after an update, or opened by guided setup, has `hotpl8.ps1` as its parent for as long as it is open |
| A live preview shows only a candidate's compiled dashboard | A candidate with no reader for the system, or whose reader leaves the dashboard to PowerShell, ends the preview with a message; see [previewing](#previewing-a-candidates-reader). The fictional policy a preview stages must be a valid policy |
| The documentation images are drawn with the fixture's clock and UTC passed to the reader, so every machine draws the same frame | The PowerShell harness left the time zone to the machine |
| `src/presentation.ps1` and `src/dashboard.ps1` are gone | For a script that loaded them. `Show-Hotpl8Dashboard` and `Get-Hotpl8DashboardFrame` no longer exist |

## Contract: scheduled starts

| Behavior | Label | Notes |
|---|---|---|
| One collector per installation, started every minute under the same task or job name, with the same state directory | Preserve | |
| A wake during an update collects nothing and is not a failure | Preserve | |
| An installation whose task or job was written by an earlier release keeps working without being touched | Preserve | The task of an ordinary Windows installation is registered again by each update; a Mac job is kept |

### Differences from the scheduled starts before

| Difference | Notes |
|---|---|
| The task of an ordinary Windows installation names the collector: `<app>\bin\windows\hotpl8-native.exe collect --root <app> --state <state> --scheduled`, behind the same hidden host and its time limit | Only when `app` and the release kept under `previous`, if there is one, both have a compiled collector and `src/lane.ps1`. Otherwise it names `tick.ps1` as before |
| Such a task no longer prints `tick.ps1`'s message for a copy without a collector | The installer refuses a copy without one |
| The job of a Mac that updates itself starts `<release>/bin/macos/hotpl8-native wake <installation> --powershell <pwsh>`, then the installation's runtime bindings and `--observe-only` when it is set | It started `delivery.py run tick -Scheduled`, which started `launch.ps1`, which started `tick.ps1`. The lease, the check of the release in force, `HOTPL8_STATE_DIRECTORY` and `HOTPL8_INSTALL_DIRECTORY` are the program's now, and the state directory is passed by name |
| A wake named with its installation that finds a release without a compiled collector in force collects nothing and ends with 0 | It can meet one only when an update came between the job's choice and the lease. That release's own job runner starts the next wake |
| A newly written job of an ordinary Mac starts `<app>/bin/macos/hotpl8-native collect --root <app> --state <state> --scheduled --powershell <pwsh>` | An existing job is kept. The installer and uninstaller of this release recognize either form; those of an earlier release refuse the new one with `Collector ownership mismatch.` |

## Contract: what PowerShell asks the program

The commands that stay in PowerShell are the ones that change something a person owns: guided setup and sign-in, adding, renaming, parking and removing accounts, pauses, installation, update and rollback, the continue hook, and the agent interface's envelope and pause leases. They decide nothing about accounts themselves. Each rule they need is a question to the program, one start per question:

```text
hotpl8-native rule <question> --root <release>
    the question's arguments: one JSON value on standard input
    0   one line  {"value": <answer>}
    1   one line  {"error": "<the words PowerShell throws>"}
```

`src/rules.ps1` is the one place PowerShell asks from. It starts the program of the release it was loaded from and nothing else.

| Behavior | Label | Notes |
|---|---|---|
| A function another script calls keeps its name, its parameters and what it returns: `Assert-Hotpl8Policy`, `Assert-CodexPolicy`, `Get-Hotpl8Actions`, `Get-Hotpl8Pause`, `Get-Hotpl8LeasePause`, `Get-Hotpl8ProviderDriver`, `Get-Hotpl8ProviderCatalog`, `Get-Hotpl8ProviderDefinition`, `Get-Hotpl8ConfiguredProviders`, `Get-Hotpl8ConfiguredProvider`, `Get-Hotpl8ProviderStateDirectory`, `Get-Hotpl8ProviderView`, `Get-Hotpl8ProviderAccounts`, `Get-Hotpl8CapacityCatalog`, `Test-Hotpl8FreshTimestamp`, `Read-Hotpl8Snapshot`, `Get-Hotpl8HistoryStores`, `Get-Hotpl8ParkCandidates`, `Format-Hotpl8ParkReason`, `Resolve-CswapExecutable`, `Get-CswapReadTimeoutMs`, `Resolve-CodexExecutable`, `Get-CodexReadBudgetMs`, `Read-CodexQuota`, `Get-Hotpl8Doctor`, `Get-Hotpl8Capabilities`, `Write-Hotpl8Event`, `Invoke-Hotpl8Replay` | Preserve | Each is a few lines that ask. See the differences for the type of what comes back |
| A refusal is thrown in the words it had | Preserve | The program's words for a policy it refuses were already PowerShell's: the parity suite compared them |
| `src/config.ps1` and `src/providers/codex.ps1` keep their paths, and loading them still defines `Assert-Hotpl8Policy` and `Assert-CodexPolicy` | Preserve | Rollback, the delivery adapter, the Mac preflight and the delivery policy load those two files from another release, to check a policy by that release's rules. Each asks the program of the release it was loaded from |
| What `hotpl8 accounts`, `add`, `park`, `unpark`, `pause`, `resume`, `continue`, `history`, `capabilities`, `doctor`, `setup`, `init` and `enroll` print and change | Preserve | |
| The agent interface: its operations, the envelope, every error code and message, what a permission allows, pause leases, onboarding | Preserve | `src/agent-api.ps1` keeps the request checks, the envelope, the leases and onboarding. What `status`, `explain`, `accounts`, `readiness` and `doctor` report is the program's answer, or one of the codes `policy_invalid`, `snapshot_missing`, `snapshot_invalid`, `model_unknown` |
| `hotpl8 doctor` and the agent interface's `doctor`: the same members with the same meaning | Preserve | The program reports everything but `runtime`, which is the PowerShell that printed it, and whether Claude's continue hook is present, which the script that installs the hook reads |
| A Codex account read for a person (setup, add, park, capacity): the same four questions to the Codex program, the same result members, the same failure names, no token | Preserve | It is the read of [the wake](#contract-reading-codex-accounts), with the working directory and the identity-only form those commands use |
| Signing an account in, and everything written: the policy, pauses, leases, parked accounts, Claude's settings | Preserve | PowerShell's, as before. The program has never written these |
| `scripts/replay.ps1`: its parameters and what it prints | Preserve | |

### Differences from the PowerShell rules

| Difference | Notes |
|---|---|
| An answer is rebuilt from JSON | A list is an array and a record is an object with its members in the program's order, where a PowerShell function could return a hash table or an ordered dictionary. A script that tested the type of a result, and not its content, sees the difference. None of the shipped ones does |
| One question costs one start of the program, about 0.1 s on the measuring machine | A question whose answer cannot change while a command runs (a policy check, the actions a policy allows, a provider's definition) is asked once per command and remembered. One that reads a file or the clock is asked every time |
| A copy without a compiled program answers no question | The asker throws `This copy has no compiled reader it can start, and this command is answered by it. A release ships one; in a checkout, build it with scripts/build-native.ps1.` |
| The rule functions no shipped script calls are gone | Among them `Get-Hotpl8ProviderOverview`, `Get-Hotpl8ProviderDecision`, `Get-Hotpl8CapacityAccounts`, `Get-Hotpl8CriticalDecision`, `Get-ClaudeSelection`, `Select-CodexSlot`, `Get-CodexEligibility`, `ConvertTo-CodexBuckets`, `Get-Hold`, `Get-Hotpl8ControlSnapshot`, `Invoke-Hotpl8ActionAuthorization`, `Get-CodexLaunchPlan`, `Invoke-Hotpl8Codex`, `Get-Hotpl8CodexRoute`, `Get-Hotpl8Health` and `Test-Hotpl8DetectedPlan`, and two that nothing called at all, `Invoke-Hotpl8Setup` and `Get-Hotpl8ProviderDiscovery`. For a script that loaded the modules and called them |
| `Get-Hotpl8CapacityCatalog` returns the catalogue as it now is | Each profile has `weekly` in weeks of the smallest plan, `published` and, for Codex, `planTypes`; the catalogue has `fiveHourShare`. `sessionMultiplier`, a profile's `fiveHour: null` and `note` are gone. The capacity accounts that the removed `Get-Hotpl8CapacityAccounts` built are [pooled](#contract-pooled-capacity-and-the-plan-an-account-is-sized-by) |
| Sizes now come from the catalogue | PowerShell sized an account only from policy or a measured profile, and weighted the rest equally. The program sizes every account as [pooled capacity](#contract-pooled-capacity-and-the-plan-an-account-is-sized-by) says, so the recorded cases that counted capacity hold the program's answer, marked `"program":"changes"` |
| The dwell is fifteen minutes unless set | PowerShell held an emergency choice for 60 seconds when the policy named no `dwellSeconds`; the program holds it for 900, because a switch silently drops the running session's earlier thinking and rebuilds the prompt cache. The two recorded cases that switched 2 and 10 minutes after the last choice under the old default hold the program's answer, marked `"program":"changes"` |
| An account below its margin shows what it has left | PowerShell counted an account below its selection margin as zero in the displayed bar as well as in `capacity`. The program counts what is left of it in the bar (`immediate`), as [pooled capacity](#contract-pooled-capacity-and-the-plan-an-account-is-sized-by) says; switching, warming, critical mode and `capacity` still count it as zero. The recorded case `capacity: unconverted weekly limits gate zero and policy reserve but never cap session percentages directly` differs for this reason and, as before, because sizes now come from the catalogue; its `why` names this one, the later difference. Since 2026-12-13 its line also says `Held back - every account is below its switch margin` in place of `Unavailable now - see details` when the bar shows something left (the owner: the two read as a contradiction) |
| A collected choice that no longer holds is not replaced | PowerShell's overview chose again from the accounts left and named that one as next. When the account the last collection chose is gone, unread, old or no longer admitted, `status`, the tray and the overview name no other account until a collection chooses again. When another account would otherwise be selected, the overview says `Account available - refresh required` to match status. If a selection hold itself prevents a choice, it still says `Account available - selection held`. The two recorded overview cases whose chosen account had timed out differ for this reason and, as before, because sizes now come from the catalogue; their `why` names this one, the later difference |
| `Read-CodexQuota` has no `-IncludeAccessToken` and no `-RefreshToken` | Only the route below reads a token, and it does so inside the program |
| A question is one JSON object of at most 16,000,000 bytes, nested no more than two levels deeper than a HotPl8 document | Anything else is refused in the program's words, as is an unknown question and an unknown operation of the agent interface. A question that needs a directory and names none is `The question names no directory.` `scripts/replay.ps1` keeps its own check of 16,777,216 bytes on the file it reads |
| A question may carry the clock, as a `now` member | An asker passes the time its caller brought, and otherwise the program reads the machine's. An asker's clock parameter carries no type in its list, because PowerShell 7 refuses to leave out a date parameter that has no default; `scripts/check.ps1` holds every shipped function to that. The agent interface's readiness and `hotpl8 capabilities` are each answered from one reading of the clock |
| A number comes back as JSON carries it | The program writes each number as the PowerShell that asked would have calculated it; under PowerShell 7 the asker says so with `--core`. A whole number of seconds that PowerShell held as a double arrives as an integer, and doctor's `snapshotAgeSeconds` is converted back. A decimal keeps every digit one can hold. NaN and the infinities are no numbers to the program: a reading that holds one has no number there |
| A time is one only in the form HotPl8 writes | PowerShell read every form its culture could. A reading's time in another form is no time, and a rule asked to decide about a time in such a form refuses the whole decision |
| `Read-Hotpl8Snapshot` reads as the program's own commands do, and has no `-SkipDisplay` | PowerShell converted a state file in a shape HotPl8 never writes member by member; the program refuses it. In the 17 odd-state cases of the parity suite that the program already refused, the PowerShell commands refuse now too |
| The agent interface answers `internal_error` for a state file with members HotPl8 never writes, and `snapshot_invalid` for one whose generation time is not a time | PowerShell answered from what it could convert |
| For the agent interface, a policy the check refuses is `policy_invalid` and a check that could not be asked is `internal_error`. Doctor reports `policyValid: false` for either | A program that cannot start is not the policy's fault |
| `Assert-CodexPolicy` of a Codex part that is not an object is refused in the reader's words | PowerShell's error for the property it could not read |
| `Write-Hotpl8Event` takes the directory and a code, and no failure | The time and the code are all a line ever held |
| `Read-CodexQuota` given a time below zero answers `timeout` | The time it is given is the time it has |
| `Read-CodexQuota` answers `home_missing` for a home whose path holds a control character or ends in a no-break space | Neither is a path anyone enrolls. PowerShell's reader read a home with a character from U+007F to U+009F in its path. Windows PowerShell names the second by the path without that space and PowerShell 7 by the path with it |
| Two homes are one home when their full paths differ only by the case of letters, compared by upper case and then by lower | PowerShell compared by the rules of the culture it ran under. A dotless i is the letter `i` and a long s the letter `s`, as Windows names files; `ß` and `ss` are one, which Windows keeps apart, so such a pair is refused as a duplicate. See Limits |
| `Get-Hotpl8ProviderDriver` also takes `-Provider` | `status-print.ps1` gets a registered provider's driver in one start |
| `capabilities` is one question | PowerShell put it together from several rules, `Test-Hotpl8DetectedPlan` among them |
| The continue hook asks for the pause last, after everything it can decide alone | A question costs a start, and most runs of the hook stand down before it |
| Park reasons and the provider behind each registered name are asked one at a time | A list of several costs that many starts. These are commands a person runs by hand |
| `Get-Hotpl8LeasePause` asks, so `rollback.ps1` needs a program it can start | It read the ledger itself. A rollback with no program stops before it changes anything. Checking a ledger before writing one is still `src/leases.ps1` |
| `install.ps1` and `install-macos.ps1` ask the program of the release being installed to check a policy that is already there | An update over an existing policy by a release whose program cannot start stops before anything is put in place. On a Mac the copy asked is the staged one, whose executable bit the installer has just set: the package's own may have lost it in extraction |
| `Get-Hotpl8HistoryStores` lists the store the canonical providers share first and each other provider's own after it, in the order of their directories | PowerShell listed them as it met them |
| An asker returns a new copy each time | A PowerShell function could hand two callers the same object. A caller that changes what it was given no longer changes what the next one sees |
| The parameters of the registry functions that only tests passed are gone | A test brings a release directory of its own |

Two answers are worth stating although they are not differences. A pause file that cannot be read is answered `{"until":null,"reason":"invalid_pause","invalid":true}`, and a lease ledger that cannot be opened or read `{"until":null,"reason":"invalid_leases","invalid":true,"leaseCount":null}`. Whoever asks before acting is told there is a pause, as PowerShell told it.

`Get-Hotpl8FailureCode` is not asked for; why is under [What is still calculated twice](#what-is-still-calculated-twice). `scripts/check.ps1` asks nothing either, so the static check needs no compiled program: the example policies under `examples/` are checked by the program's unit tests.

## Contract: choosing an account for T3

The T3 bridge asks which account a Codex session is to use. That was one start of PowerShell per question. It is one start of the program:

```text
hotpl8-native route --root <release> --state <directory> [--codex <program>]
    one request: one line of JSON on standard input, 16,384 characters at most
    0   one line  {"slot", "home", "meter", "criticalState", "authorizationGeneration", "auth"}
    1   one line  {"error": "routing_<reason>"}
```

| Behavior | Label | Notes |
|---|---|---|
| The request: `operation` is `select`, `refresh` or `exec`; `intent` is absent, `admit` or `rebind`, and `rebind` only with `select`; `previousSlot`, `accountId`, `exclude`, `criticalState`, `cwd` | Preserve | Anything else is `routing_invalid_request` |
| Refused before anything is read when the caller's environment sets `OPENAI_API_KEY`, `CODEX_API_KEY`, `CODEX_ACCESS_TOKEN`, `CODEX_SQLITE_HOME` or `OPENAI_BASE_URL` | Preserve | `routing_environment_conflict` |
| The accounts considered: enrolled, bound to the home they were collected from, not excluded, each with exactly one stored reading, none of them older than the policy allows | Preserve | `routing_stale`, `routing_duplicate_identity` |
| The choice is the shared decision the collector and `status` use, for the meter the policy names, with the caller's previous account, its critical state, the pause, the hold and the mode | Preserve | `routing_monitor_only`, `routing_automation_paused`, `routing_switching_disabled`, `routing_selection_held`, `routing_binding_unknown`, `routing_unavailable` |
| The chosen account is read from its Codex home before it is answered, and the choice is made again with that reading; an account that fails the read is set aside and the next is tried. One whose read timed out is read once more, for a select, exec or connect that somebody waits for, when no other account can serve and the request has time left | Preserve, but for the second read | A timed-out read says nothing of the account; [admission under load](t3-admission-under-load.md) has the reason |
| Time: 30 s for a request and 6.5 s for a refresh; one read has at most 12 s and what is left; a home another process holds is asked again every 75 ms for 6.5 s, for 2.5 s on a refresh and not at all for a rebind, and is then tried after the others | Preserve | `routing_account_busy`, `routing_validation_timeout` |
| A refresh answers only for the account it names, signed in as the account the caller holds | Preserve | `routing_refresh_failed` |
| The answer is given only if the pause, the hold, the policy and the leases are what they were when the request arrived, checked under the lock of the control files, and the account is still bound to the same sign-in | Preserve | `routing_state_changed`, `routing_binding_changed`, `routing_control_unavailable` |
| The answer carries the account's access token and account id, except for `exec`. The token is read from the home's `auth.json` while the home's lock is held, written to standard output and nowhere else | Preserve | `routing_auth_unavailable` when either is missing |
| A refusal is recorded in `events.jsonl` as the time and the code and nothing more. A busy account met by a rebind is not recorded | Preserve | |
| A failure that is none of the named codes is `routing_failed` | Preserve | |
| `src/codex-route.ps1` keeps its path and its parameters | Preserve | It starts the program and passes the request and the answer through |

### Differences from the PowerShell route

| Difference | Notes |
|---|---|
| The bridge starts the program, not PowerShell | `src/t3-codex.mjs` names `bin/<platform>/hotpl8-native` of its own release. A release without one answers `routing_broker_failed` |
| The request and the home are read by the program's JSON reader and its Codex read | The [differences of that read](#differences-from-the-powershell-codex-collection) apply: one fixed spelling of the requests, the program's reading of `auth.json`, its bounds on the search for Codex |
| A request that is JSON but not an object is `routing_invalid_request` | PowerShell read members of whatever it was given and usually answered the same |
| The request line is read strictly: text that is not JSON, or an object that names a member twice, is `routing_failed` | PowerShell's reader kept the last of two members |
| A state file or a request in a shape HotPl8 never writes is `routing_failed` | PowerShell converted what it could and carried on with the rest |
| Times in the request stay the text the caller wrote, on every platform | PowerShell 7 turned text that looks like a time into a time and wrote it back in its own form |
| The time of the stored readings is read only in the form HotPl8 writes it; any other text is `routing_stale` | PowerShell accepted every form its culture could read |
| A policy with no Codex account is `routing_not_set_up`, and it is not recorded | No `codex` part, or one whose list is empty; a disabled account is still an account. It is answered once the policy and its Codex part are checked, before any reading, after the environment; a Codex part HotPl8 never writes is still `routing_failed`, recorded. PowerShell went on to the readings, found none fresh and answered `routing_stale`, recorded each time T3 asked, about every five minutes |
| A request that is wrong is said to be wrong before the caller's environment is looked at | PowerShell looked at the environment first. A caller that has both sees `routing_invalid_request` |
| A mark of the UTF-8 encoding before the request is passed over | Windows PowerShell writes one when it opens a pipe to a program, which is how `src/codex-route.ps1` passes the request on |
| `src/codex-route.ps1` with no program to start answers `{"error":"routing_failed"}` and records nothing | There is no rule left in PowerShell to record it with |
| A `--codex` program ending `.cmd`, `.bat` or `.ps1` is `native_codex_required` | The rule of the program's Codex read. PowerShell's route started a script through its interpreter |
| The bridge validates a publication a quarter of a second after its last notification, not at the first | A state file is published by replacing it, and the notification arrives as the replacement begins. For an instant the file cannot be opened, and both routes read a file they cannot open as absent. PowerShell took longer to start than a replacement takes. The program starts inside it: a validation begun at the notification refused with `routing_stale`, `routing_state_changed`, `routing_unavailable` or `routing_failed` and recorded it, and the validation of the next notification answered. The wait is in `src/t3-codex.mjs`, and neither route changed |
| A T3 integration is set up with the compiled program in its snapshot, and setup refuses when there is none | `setup-t3.ps1` copied only the scripts. In a checkout the program is built first with `scripts/build-native.ps1` |
| The opt-in rollover check asks the compiled program, with a stand-in read in place of Codex | `tests/t3-native-rollover.mjs --policy-broker` needs `cargo build --examples` in a checkout. It ran PowerShell's route before |

## Contract: `hotpl8 codex`

`hotpl8.ps1` still reads the words typed, since they are PowerShell parameters followed by words for Codex. It then starts the program on the same terminal and ends with its status, before it has loaded anything but `src/native.ps1`:

```text
hotpl8-native codex --root <release> [--state <directory>] [--codex <program>] [--provider <id>]
                    [--slot <id>] [--model <name>] [--directory <directory>] [-- <the words for Codex>]
```

Every word after `--` is Codex's, as it was written, whatever it looks like. `--directory` is the session's location, which is not the directory of its process once the session has moved. Without `--state` the state directory is found as every other command finds it.

`-Live`, `-TrustRevision`, `-PreviewPolicy`, `-AccountHome` and `-Label` were never options of `codex`. A launch written with one of them is still refused by `hotpl8.ps1`, in the sentence it always was.

| Behavior | Label | Notes |
|---|---|---|
| Refused before anything is started: a registered driver that cannot launch, no enrolled home, a conflicting environment setting, a word that changes the model, the sign-in, the working directory or the configuration, `resume` or `fork` without `-Slot`, no current reading, a stale one, no eligible account, an unknown or disabled slot | Preserve | In the same sentences |
| The account: the one named with `-Slot`, or the shared decision's choice for the model's meter | Preserve | |
| The home is read before Codex is started, and the launch is refused when the read fails, when the home names another endpoint or model provider, when an automatic choice is no longer bound to the sign-in it was collected from or is no longer eligible, or when the policy, the pause or the hold changed meanwhile | Preserve | In the same sentences |
| Codex is started on the caller's terminal in the caller's directory, with `CODEX_HOME`, `HOTPL8_SLOT`, `HOTPL8_STATE_DIRECTORY` and `HOTPL8_METER`, `--model` first when one was named, and the caller's words after | Preserve | |
| The command ends with Codex's status | Preserve | |

### Differences from the PowerShell launch

| Difference | Notes |
|---|---|
| A launch loads no PowerShell module but the one that starts the program | It loaded all of them |
| The read before the launch is the program's | The differences of that read apply |
| A launch written with no words gives Codex none | PowerShell gave Codex one empty word |
| A Codex that cannot be started is reported as `Codex could not be started:` and the system's reason. So is a session whose location is no directory Codex can be started in | PowerShell reported its own exception's words |
| While Codex runs, Ctrl+C and Ctrl+Break are left to Codex: the program neither ends before Codex has nor makes Codex ignore them | PowerShell's own handling stood between the terminal and Codex |
| The words are compared with the refused ones letter by letter, ignoring the case of ASCII letters and reading `İ` and `ı` as `i`, `ſ` as `s` and the Kelvin sign as `k`, which is every character some culture's comparison folds to one of those letters. A word that differs from a refused one only by characters a culture's comparison ignores is given to Codex as written | PowerShell compared by the culture it ran under |
| A home's model provider is `openai` when it is those letters in any ASCII case | The same culture comparison |
| A reading whose time is not written as HotPl8 writes it is no current reading | PowerShell parsed any date its culture could |
| A state file in a shape HotPl8 never writes is refused in the program's words for it, `This state cannot be shown:` and the reason | PowerShell's error for the property it could not read |
| Words the program cannot read as text, which only a broken caller can produce, are refused as `The launch was started with words it does not take.` and are not repeated | Not possible before |
| A relative `-CodexExecutable` is looked for from the directory of the process | PowerShell tested it from the session's location and then started the one at the process's directory |
| A `resume` or `fork` whose `-Slot` is written as blanks is refused like one with no `-Slot`, since it names no home | PowerShell resumed it in the account it would have chosen |

Two sentences cannot be reached through the command in either implementation: `This Codex slot is disabled. Enable it before launch.` and `Unknown or duplicate Codex slot.` A named account that is disabled or unknown is refused earlier, as `No eligible subscription for this launch: binding_changed`. The program keeps both as guards.

## Packaging

`release-files.json` carries a `platformFiles` map beside `files`. `files` and `schemaVersion` are unchanged, so existing readers of the manifest keep working.

- `Get-Hotpl8ReleaseFiles` lists a platform file only when it exists. `-Platform` limits the list to one platform and `-RequirePlatformFiles` makes a missing one an error.
- `scripts/package.ps1`, `install.ps1` and `install-macos.ps1` require their platform's binary. A package cannot be built without one, and a source checkout cannot be installed before its reader is built.
- `files` gains the launcher files: `hotpl8-launch.cmd`, `delivery/launch.cmd` and `delivery/hotpl8.cmd`.
- Stage 3 adds `src/lane.ps1` to `files` and takes `src/warming.ps1` and `src/provider-runtime.ps1` out. `tick.ps1` stays where installations and scheduled tasks name it.
- Stage 4 takes `src/notifications.ps1` and `src/forecast.ps1` out of `files` and adds what the shared cases need to the files a source package carries for its tests: `tests/test-shared-rules.ps1`, `tests/parity/shared-rules.json`, `replay-frames.txt`, `replay-expected.txt`, `codex-buckets.json`, `expected-explain.txt` and `expected-tray.txt`.
- Stage 5 takes `src/presentation.ps1` out of `files`. `src/dashboard.ps1` stayed through stage 6 as a file that held only a comment, for the preview harness of an installed release from before stage 5, and has since left `files` as well: see [Previewing a candidate's reader](#previewing-a-candidates-reader). The source package gains `tests/fixtures/console.ps1`, `tests/fixtures/frame.ps1` and `tests/parity/expected-watch.txt` for its tests.
- Stage 6 adds `src/rules.ps1` to `files` and takes out the 14 files of rules named under [What is still calculated twice](#what-is-still-calculated-twice). `src/config.ps1`, `src/providers/codex.ps1` and `src/codex-route.ps1` keep their paths, as their contracts say. The source package gains `tests/parity/rule-cases.json`, `expected-values.txt` and `expected-variations.txt` for its tests and no longer carries `tests/parity/referee.ps1`, `tests/test-shared-rules.ps1` or `tests/test-provider-core.ps1`.
- Zip extraction drops the Unix executable bit. `install-macos.ps1` sets it when copying, and the Mac delivery adapter sets it on the candidate release before preflight.
- Rust sources under `native/` are not shipped. The reader depends on no crate; `THIRD_PARTY_NOTICES.md` records what is linked into it.

The Windows binary is built for `x86_64-pc-windows-msvc` with a static C runtime. The Mac binary is one file for Apple silicon and Intel, joined with `lipo` and signed without an identity. Neither is signed with a publisher certificate; see Limits. A Linux checkout has no packaged reader and builds its own.

## Component lifecycle

| Question | Compiled reader | Windows launcher |
|---|---|---|
| Update owner | The verified release package. The binary is an inventoried file inside `releases/<sha>` or `app` | Ordinary installation: the installer writes the one-line `hotpl8.cmd`; the launcher itself is a file of the release. Main delivery: enrollment installs `hotpl8.cmd`, `launch.cmd` and the reader copy, and activation migrates an installation enrolled earlier and refreshes the copy |
| Activation boundary | The existing release pointer. A fresh `hotpl8` process uses the reader of the release in force | A new `hotpl8` command. A session already running finishes in the file it was started from, which is why that file never changes |
| Loaded-version evidence | `hotpl8-native self-check` reports the commit it was built from. Delivery starts the candidate's reader at preflight and at its health check and refuses a release whose reader does not answer `version` | `tests/test-native.ps1` holds the bytes of every launcher |
| Recovery | Pointer rollback selects the previous release and its reader. A release from before stage 2 answers the three commands in PowerShell as it always did | `rollback.ps1` leaves the one line in place; it names `app\hotpl8.cmd`, which every release has. A reader copy from stage 1 behind the delivery launcher answers 64 to everything, so PowerShell starts |

The collector is the same file of the same release, so its update owner and its recovery are the reader's. What is its own:

| Question | Collector |
|---|---|
| Activation boundary | The next wake. A wake in progress finishes in the release it started in: the copy beside the launcher holds the lease on `runtime.lock` until its collector has ended |
| Scheduled start | An installation that updates itself, on Windows: activation refreshes the copy beside the launcher and then registers the task, which names that copy and the word `wake` only when the copy is the release's own. The same on a Mac: the job runner of the release in force starts that release's program with `wake` and the installation. An ordinary Windows installation: each install or update registers the task with the collector of `app` when `app` and `previous` both have one, and with `tick.ps1` through PowerShell otherwise. An ordinary Mac: the job names the compiled collector when this release or a later one first writes it; a job that exists is kept as it is |
| Loaded-version evidence | `collector.json.runningSha` is the commit the program that ran the last wake was built from. `hotpl8 delivery` reports it |
| Recovery | A rollback to a release from before stage 3 puts back a PowerShell collector. On Windows the copy beside the launcher starts that release's `tick.ps1` in PowerShell, with the state and installation directories `launch.ps1` gave it. An ordinary Windows task names the compiled collector only once the release a rollback would restore has one. On a Mac that updates itself the job runner belongs to the release in force, so a release from before stage 4 is started as it always was; a wake that finds such a release in force after an update came between its start and its lease collects nothing and ends with 0 |

The dashboard is the same file too, and the one part of it that stays running. What is its own:

| Question | Dashboard |
|---|---|
| Activation boundary | An open dashboard looks once a second and ends with 75 when it is no longer the release in place: on an installation that updates itself, when `current.json` names another release; on any installation, when the program file it was started from has been replaced or is gone for three looks. What started it then opens the dashboard of the release in place, in the same window: the copy beside a delivery launcher, `launch.ps1`, or `hotpl8.ps1` behind the launcher of an ordinary installation. A dashboard holds no lease on `runtime.lock`, so an update never waits for one |
| Loaded-version evidence | On an installation that updates itself, the window title: `HotPl8 main <first 12 characters of sha> \| <delivery state>`, set again every second. `hotpl8 version` in another window names the release in place |
| Recovery | A rollback is another release coming into force, and the dashboard hands off to it like an update. A release from before stage 5 draws its dashboard in PowerShell as it always did. On an ordinary Windows installation a rollback or an uninstall is refused while a dashboard is open, because the program's file cannot be removed; closing the dashboard clears it |

## Previewing a candidate's reader

A live PR preview extracts the candidate's source archive, which holds no compiled file. For a candidate whose `release-files.json` lists a reader for the platform, `delivery/live_preview.py` also takes the one CI built for it:

- It downloads the artifact `hotpl8-<platform>-candidate` from the passing `pull_request` run for the pinned commit in the enrolled repository, the run the preview already requires. A missing, expired or ambiguous artifact stops the preview and asks for the workflow to be rerun.
- The artifact must hold exactly `SHA256SUMS` and one package, the package must match that checksum, and the reader inside must match the package's own `checksums.json`. Anything else stops the preview before candidate code runs.
- The reader is written to its release path under the extracted source, inside the preview's temporary directory. The head is checked again after both downloads.

The run is what vouches for the file. The checksums show only that the package arrived as CI wrote it. GitHub builds a pull request run from the head merged into the target branch, so the commit compiled into the reader is that merge and not the pinned head.

`delivery/live-preview.ps1` then asks the candidate's reader for the dashboard in the words a user types, with the terminal passed through:

```text
hotpl8-native user nyan -StateDirectory <fictional state>
```

The reader's dashboard is the only one there is, so nothing is shown in its place. A candidate with no reader for the system ends the preview with `This candidate ships no compiled reader for this system, so it has no dashboard to preview.` and status 1. Status 64 from the reader ends it with `This candidate's compiled reader left the dashboard to PowerShell, which draws none, so there is nothing to preview.` and status 1. Any other non-zero status ends it with `Candidate reader exited with <status>.`, the reader's diagnostics and that status. Each ending prints `Preview ended:` with the pull request and the revision.

The preview harness that runs is the installed release's, not the candidate's. A release from stages 2 to 4 asks the candidate's reader in the same words and shows the candidate's PowerShell dashboard when the answer is 64; a candidate from stage 5 on answers with its dashboard, so that fallback is not reached. Such a harness also loads `src/dashboard.ps1` from the candidate before it asks and refuses a candidate without it. That file no longer ships, so an installation still on a release from stages 2 to 4 cannot preview a candidate from here on until it has updated. A later stage must keep to the hand-over: the words above, and status 64 before any output when the reader does not draw.

## Evidence

| Check | Result |
|---|---|
| Unit tests of the program (`cargo test --locked` in `native/`) | 311 on Windows, 36 s. Stage 6 added those of the questions PowerShell asks, of the choice for T3 and of the launch, each with the clock, the environment and the finders of cswap and Codex passed in, and the replay of the recorded rule cases. The dashboard's hold what the PowerShell dashboard suite held: the layout at each size, scrolling, the animation at given instants, the colour of each kind of cell, the escape sequences a terminal is sent, the keys, and what a release that is no longer in place does. The collector's are run in a scratch home against a stand-in for cswap and a stand-in for Codex (`native/examples/codex_stand_in.rs`), with the clock and the upkeep lanes passed in, so none starts PowerShell, looks for a program on the machine's path or reads the machine's own state |
| Whole wakes, compared once before the PowerShell collector was deleted | Each of the 67 wakes of `tests/test-tick.sh` was run from the same files by main's PowerShell collector and by the compiled one. Every file each left was compared as data: the same decisions and the same values in all 67, in two runs. The comparison cannot be rerun on this tree, which has one collector |
| Collector suites | `tests/test-tick.sh` runs the same wakes against the compiled collector. `tests/test-safety.ps1`, `tests/test-capacity.ps1`, `tests/test-codex.ps1`, `tests/test-provider-registration.ps1` and `tests/test-operations.ps1` start it through `tick.ps1` for scheduled wakes, locks held by another program, backoff and recovery, output files that cannot be written, and a second registered provider. Checks of functions that no longer exist moved to the unit tests with the results PowerShell gave |
| Codex accounts (`tests/test-codex.ps1`) | 37 checks. Whole wakes read two fictional homes from a compiled stand-in for Codex (`tests/fake-codex.cs`) that answers, refuses, stalls, exits or sends what is not JSON, as each check asks; the rest run setup, enrollment and the launch as a person's command does, against the same stand-in. Before stage 6 it was 100 checks in 34 s: the others held PowerShell's own reader to the stand-in and to the shared cases, and are the program's unit tests now |
| Whole wakes, compared once before PowerShell's Codex collection was deleted | 18 wakes through `tick.ps1` against the stand-in: one each for an answer, an answer with a notice between, noise on standard error, no sign-in, a refusal by 401, 403 and 429, an answer that is not JSON, a program that exits, a custom endpoint, a custom provider and one subscription in two homes, and six in a row through a refusal, its backoff and a recovery. Each was run from the same files by main `9bd58798`'s PowerShell lane and by the program, and every file a wake leaves was compared as data: `status.json`, `status.js`, `status.txt`, `codex-state.json`, the last line of `codex-observations.jsonl`, `collector.json`, `activity.json` and the exit status. No file differed, setting aside the order in which accounts never attempted are read, the layout of `codex-state.json` and each snapshot's made-up id. Run again on the final code with the same result |
| What the tray shows (`tests/test-tray.ps1`), 2 s | The window's own rules: which announcements are new, and a view it cannot get shown as unavailable. What the view holds is the reader's, in the parity suite |
| Scheduled start and removal (`tests/test-lifecycle.ps1`, 24 checks; `tests/test_macos_delivery.py`; `tests/test-install-macos.ps1`) | The task of an installation that updates itself names the copy beside the launcher and `wake` only when that copy is the release's own, and `tick.ps1` otherwise. An ordinary installation's task names the collector of `app` only when `app` and the release kept under `previous` both have one. Each task's own command line is run: it reaches the collector. A wake during an update ends with 0 and collects nothing; a release without a compiled collector has its `tick.ps1` started with the same state; an installation that cannot name its release ends with 1. On a Mac: the job of an installation that updates itself starts the release's program with `wake` and the installation, and a wake named that way collects in the release in force; a newly written ordinary job names the compiled collector, and a job of either form is recognized as the installation's own. On Windows, with a program still running from the installation, a rollback and an uninstall each stop with the message under the dashboard's differences, and the launcher, the installation record, both kept releases and the policy are as they were |
| Launcher and hand-over suite (`tests/test-native.ps1`) | 18 checks on Windows, 14 elsewhere: no module-loading command in the hand-over; the commit a built reader names; `version` for a release and a checkout; `status`, `explain` and `tray -Once` through the entry; text and JSON delivery; a refusal in the reader's words with status 1; the typed words answered without PowerShell; every other request left to PowerShell with 64 and nothing printed; a start that is not a request; a copy without a reader; the dashboard as the reader's frame, from the words a user types and through the entry; a live preview that shows the dashboard a candidate's reader draws, and its three endings without one; the launcher bytes. On Windows also: each earlier launcher replaced under a running session, with one replacement that must fail; a rollback behind the new one line; output byte for byte as PowerShell wrote it; PowerShell started with the words the reader leaves, and only then; a main delivery installation answering from the release in force |
| Parity suite (`tests/test-native-parity.ps1`), 34 s | 167 fictional cases, 11 checks. The text of `status`, of `explain`, of what the tray shows and of the dashboard matches an expected file for every case that has an answer (165, 162, 165 and 164 cases). What `status -AsJson` and `explain -AsJson` hold matches `expected-values.txt`, a digest of every value and its type for each case, under Windows PowerShell's numbers and PowerShell 7's. One check gives the reader an edited reading and requires the comparison to fail; one requires a single start for many questions to change no answer |
| Seeded variations, each run | 500 variations of the cases, seed 1, asked the same four ways: 320 are answered in some form and 180 refused in every form, and what the program says for each matches its digest in `expected-variations.txt`. `-Deep` asks 1,500 and requires each to be answered or refused in the program's own words; only seed 1 has expected digests |
| The values and the variations, compared with PowerShell's rules on every run until stage 6 | 334 answers of the 167 cases: 248 the same, 54 refused by both, 32 refused by the reader alone, as their cases say. 150 variations a run, seed 1: 300 answers, 202 the same, 68 refused by both, 30 refused by the reader alone. `-Deep`, 1,500 variations, seed 6: 3,000 answers, 1,924 the same, 666 refused by both, 410 refused by the reader alone. Run a last time from the tree before the deletion, with stage 6's program: 1,500 variations, seed 7, and 500, seed 1. No differing answer in any. That suite took 107 s a run. The comparison cannot be rerun on this tree, which has one implementation; the expected digests were recorded while the two agreed |
| The rules PowerShell asked for, compared once before PowerShell's were deleted | Every call the PowerShell suites made of a rule that was about to become a question was made of both: 10,449 calls, 10,013 with the same answer. The 436 others are five kinds of input HotPl8 never writes (a number beyond 64 bits, a time in a regional form, a generation time that is not a time, a lease ledger that is not an object, a Codex policy part that is not an object) and one single case. Each was either corrected in the program before the deletion or is a difference listed under the contract |
| Recorded rule cases (`tests/parity/rule-cases.json`) | 460 calls of 24 rules, recorded from PowerShell's functions while the old suites ran, with what each answered. The program's unit tests replay them in 0.2 s. Ten are marked as answered differently on purpose, each with its reason. To see what the recording could miss, 23 small faults were put into the program's rules one at a time: the first recording missed 12, the whole test set missed 11, and none after 20 cases at the boundaries were added |
| The tray's view and the explanation text, compared once before PowerShell's were deleted | `-Deep` then asked PowerShell for those two as well. 163 cases: 479 answers the same, 108 refused by both, 64 refused by the reader alone. 1,500 variations, seed 4, 6,000 answers: 3,928 the same, 1,204 refused by both, 868 refused by the reader alone. No differing answer. The comparison cannot be rerun on this tree, which has one implementation of both; the expected files hold them now |
| The dashboard, compared once before PowerShell's was deleted | Each case was drawn twelve ways by both: to a pipe as `watch` and as `nyan`, and ten ways as a terminal from 40 by 10 to 118 by 64, with and without the animation, scrolled, frozen, in 24-bit colour, in 256 colours and plain, and one a moment after its layout. Frames were compared cell by cell: the character and the colours a terminal would show. 300 variations, seed 1, 3,600 frames: 2,330 the same, 804 refused by both, 456 refused by the reader alone, 10 padded by the cell as the differences say, none differing otherwise. Seed 2: 2,165, 864, 551, 20 and none. The first run, over the 162 cases as written, found one cell of the overview bar that the program rounded the other way at a width of 48; the program was corrected. The reader drew the 3,600 frames of seed 1 in 10.4 s, reading the state for each; PowerShell took 34 minutes. The comparison cannot be rerun on this tree, which has one dashboard; `tests/parity/expected-watch.txt` holds what it drew |
| The dashboard as a program (`tests/test-dashboard.ps1`), 13 s | 3 checks on fictional state. The frame a terminal is sent is the frame that is printed, row for row, for `watch` and `nyan` in both colour forms. The decoder the documentation images use reads both forms and refuses any other sequence. On Windows the program is opened on a console of its own with no window, and that console's screen is read back: the dashboard moves, freezes on what it had read while the state changes under it, scrolls and returns, shows the new state when resumed, stays open through other keys, closes on its key with status 0, and leaves the screen, the console modes, the title and the cursor as it found them. On a Mac, `tests/test_live_preview.py` runs a preview on a terminal it creates, freezes it, resizes it and ends it |
| Documentation images (`scripts/screenshots.ps1`) | The 13 images drawn from the reader's frames are byte for byte the 13 drawn from the PowerShell dashboard's, from the same fictional state, clock and zone |
| Shared cases (`tests/parity/shared-rules.json`, `tests/parity/codex-buckets.json`) | 55 cases of the control files and what an action is told of them, the switch hold, where cswap is found, replay and the kinds of failure, and 102 of what an account's limits mean. The program answers them in its unit tests on both platforms. Until stage 6 PowerShell answered the same lines in `tests/test-shared-rules.ps1` and `tests/test-codex.ps1`; it still answers the kinds of failure, in `tests/test-safety.ps1`. The first run of the control cases found four disagreements in code already on main; see the wake's differences |
| Number rules | The reader's reading and writing of doubles compared with 200,017 doubles recorded from each PowerShell |
| Live preview (`tests/test_live_preview.py`) | A candidate with a reader runs with the one its trusted run built, and what is shown is that reader's dashboard. Refused without running anything: fork, failed CI, changed head, missing, expired or ambiguous package, failed download, wrong or foreign checksum, extra or unsafe content, other platform, no reader, reader differing from its checksum |
| Delivery (`tests/test_delivery.py`, `tests/test_macos_delivery.py`) | Prior release without a binary, verified package with one, activation, a candidate whose reader does not start refused, rollback. On Windows: enrollment installs the launcher, the one line and the reader copy; activation migrates an earlier enrollment and replaces a reader copy that differs |
| Ordinary Mac install (`tests/test-install-macos.ps1`) | A package copy whose reader has lost its executable bit installs with the bit restored, and then updates that installation, whose policy the installed reader checks |
| Binary size, Windows | 2,206,208 bytes (local build); 1,957,888 before the questions, the choice for T3 and the launch; 1,741,312 before the dashboard; 1,575,936 before Codex reading and the tray's view; 1,092,608 before the collector |
| Installed adoption, stage 1 | Main `1079508fffd708dbc266c6813bf286a1539cf8eb` was delivered and activated on Windows on 2026-10-05. The installed reader's `self-check` reported that commit, and `hotpl8 version` printed `0.2.0-rc.1 main 1079508fffd7` |
| Installed adoption, stage 2 | Main `2323e0a640b5dcf4fb2c75e537e0b51bea3eb3bd` was delivered and activated on Windows on 2026-10-07. `delivery-status.json` named it as both the desired and the installed commit, the collector's next wake recorded it as `runningSha`, and `hotpl8 version` printed `0.2.0-rc.1 main 2323e0a640b5` |
| Installed adoption, stage 3 | Main `9bd58798f54d6e8ddd5559a6602ba766706e5be9` was delivered and activated on Windows on 2026-10-07. Its scheduled task named the copy beside the launcher and the word `wake`. The next 18 wakes each recorded that commit as `runningSha` and none failed: 526 ms at the fastest and 600 ms at the median, and 4.3, 4.9 and 6.4 s for the three that read Codex accounts through the PowerShell lane stage 4 removes |
| Installed adoption, stage 4 | Main `88f2220ad0dea7a27edf8891cb2d6f0091a21627` was delivered and activated on Windows on 2026-10-07. `delivery-status.json` named it as both the desired and the installed commit, and the scheduled task still named the copy beside the launcher and the word `wake`. The next 25 wakes, one a minute, each recorded that commit as `runningSha` and none failed. The four that read Codex accounts took 2.4, 2.8, 2.9 and 3.2 s, against 4.3, 4.9 and 6.4 s on the release before; the others took 0.5 to 1.5 s |
| Installed adoption, stage 5 | Main `6df426716cbfb8233b55a2e0e5f8c3e71b87913d` was delivered and activated on Windows on 2026-10-08, 25 minutes after the merge. `delivery-status.json` named it as both the desired and the installed commit. The dashboard that was open ended and the compiled one opened in the same window with nobody touching it. Over the next 60 s it used 0.005 of a processor core and held 10 MB; the PowerShell dashboard it replaced had used 0.65 of a core over 60 s, 0.78 averaged over the 8.7 hours it had been open, and held 188 MB. The PowerShell that had started it stayed as its idle parent, as Limits says. Main moved on the same day and the installation followed by itself, the dashboard handing over a second time: 31.5 s of processor time in the next 1 h 44 min. The 498 wakes between the first activation and that reading all completed with status 0 |
| Installed adoption, stage 6 | Stage 6 reached main as `b7d0d5f1e35250b874188a3e549074963b5c6f41` on 2026-10-09. Main's own run of it failed twice on one check of the T3 routing suite, so nothing was published and the installation stayed on the release before; the 111 wakes of the next two hours all completed with status ok. Main `8c9290870cdf447c195b20d23e54e82f64493ad3`, which makes the bridge wait for a publication to finish (Differences from the PowerShell route), passed, was published 21 minutes after its merge and was activated on Windows two minutes after that. `delivery-status.json` named it as both the desired and the installed commit. The installed release holds `src/rules.ps1` and none of the 14 files of rules stage 6 deleted. The 17 wakes sampled next, one a minute, each recorded that commit as `runningSha`. 15 completed with status ok, in 0.3 to 2.5 s and 0.8 s at the median. The first 2 were recorded incomplete, as the 4 before them had been: one reading of the Claude accounts had come back unavailable, and a wake inside the five minutes the collector then waits is counted incomplete. The same had happened three times in the hour before on the release before; the collector is the one stage 3 put there |

Time from typing a command to its last line, Windows, median of 20 rounds, fictional state. "Before" is main; both were installed side by side and every arrangement ran once per round.

| Command | Installation | Before | After | |
|---|---|---|---|---|
| `status` | Ordinary | 2,153 ms | 217 ms | 9.9 times faster |
| `status` | Main delivery | 2,511 ms | 271 ms | 9.3 times faster |
| `explain` | Ordinary | 1,926 ms | 208 ms | 9.3 times faster |
| `explain` | Main delivery | 2,312 ms | 277 ms | 8.3 times faster |
| `version` | Ordinary | 941 ms | 208 ms | 4.5 times faster |
| `version` | Main delivery | 1,436 ms | 279 ms | 5.1 times faster |
| `help`, which the reader leaves to PowerShell | Ordinary | 889 ms | 1,011 ms | 122 ms slower |

In the same rounds the reader asked directly took 129 ms, `cmd /c exit` 134 ms and `powershell -NoProfile` doing nothing 292 ms; the first two include starting the process that measured them. `status` through `powershell -File hotpl8.ps1`, the way a Mac or a script asks, took 543 ms. `status` and `explain` printed the same text as main in all 20 rounds of every arrangement.

What remains of a command on Windows is two or three `cmd` files and one program start. PowerShell is not part of it.

One wake, Windows, fictional Claude accounts behind a stand-in for cswap, nothing to switch. "Before" is main's PowerShell collector.

| Start | Before | After |
|---|---|---|
| The collector alone | 4,025 ms (median, `tick.ps1` in Windows PowerShell 5.1) | 538 to 617 ms (`hotpl8-native collect`) |
| Through `tick.ps1`, as `hotpl8 refresh` starts it, and as the scheduler started it wherever stage 3 left that to PowerShell | 4,025 ms | 950 to 1,140 ms |
| PowerShell starts in a scheduled wake of a main delivery installation | 2 (`launch.ps1`, then `tick.ps1`) | 0, and 1 more for each lane the wake needs |

`tests/test-tick.sh`, which runs 67 wakes, went from 235 s to 149 s. Its checks of the window-opening schedule, which started PowerShell once each, are unit tests now.

Stage 4, the same machine and the same kind of fictional state. "Before" is main after stage 3.

| What | Before | After |
|---|---|---|
| A wake that reads two Codex homes from a stand-in, through `tick.ps1` | 2.2 to 2.7 s | 759 to 885 ms |
| PowerShell starts for that wake's Codex read | 1 | 0 |
| The scheduled start of an ordinary Windows installation with nothing due: lowest, median, highest | 485, 505, 544 ms (`tick.ps1`) | 151, 161, 167 ms (the collector, named by the task) |
| One refresh of what the tray shows, median of 20, measured twice | 826 and 855 ms | 121 and 122 ms |
| Processor time one refresh costs the tray's own process | 1,048 and 1,072 ms | 12 and 9 ms |
| Programs a scheduled wake starts on a Mac that updates itself (counted, not timed) | Python twice and PowerShell twice | Python once, and PowerShell only for a lane with work |

A tray refreshes every five seconds, so in PowerShell it held about a fifth of one processor core for as long as its window was open.

`tests/test-codex.ps1` went from 99 s to 34 s for its 100 checks: its wakes no longer start PowerShell to read an account, and the checks of the deleted collection function are unit tests.

Stage 5, the same machine and the same kind of fictional state. "Before" is main after stage 4.

| What | Before | After |
|---|---|---|
| Processor time an open dashboard uses each second, with the animation | 716 ms | 7.8 ms |
| The same without the animation | One refresh a second, timed by its parts below | Too little to measure |
| Memory an open dashboard holds | 213 MB | About 10 MB |
| One frame laid out and coloured from files on disk, the state read included | Most of a second, by the parts below | 2.9 ms (3,600 frames in 10.4 s) |
| PowerShell functions that draw the dashboard | 59, and 2 more only it called | 0 |
| The documentation images, all 13 (`scripts/screenshots.ps1`) | 28.7 s | 24.6 s |

The PowerShell dashboard suite was 31 checks in 27 s. What it checked is in the program's unit tests now, and three checks of the running window take 13 s.

One refresh of the PowerShell dashboard that stage 5 deleted, timed by its parts (Windows PowerShell 5.1, fictional state, 15 rounds), which is what the order of the stages rested on:

| Part | Plain | With the animation |
|---|---|---|
| Loading its modules, once | 701 ms | 701 ms |
| Calculating the rules | 264 ms | 278 ms |
| Laying out the lines | 549 ms | 637 ms |
| Colouring them | 140 ms | 297 ms |
| One frame between refreshes | 18 ms | 132 ms |

Stage 6 was not done for speed, and a command that asks is no faster: each question is one start of the program, where PowerShell calculated the answer in the process it was already in. What it changed is counted in lines. "Before" is main after stage 5.

| What | Before | After |
|---|---|---|
| PowerShell that ships, outside `tests/` and `scripts/` | 6,874 lines in 60 files, 245 functions | 4,910 lines in 47 files, 181 functions |
| Rules about accounts calculated in PowerShell | Every one the other commands needed | The kind of a failure |
| The parity suite, alone | 107 s | 34 s |
| Suites in a full run | 36 | 33 |
| Unit tests of the program | 200 | 305 |
| PowerShell starts for one choice of an account for T3 | 1 | 0 |
| PowerShell modules a `hotpl8 codex` launch loads | All of them | `src/native.ps1` |

## Limits

- The binaries carry no publisher signature. Windows Smart App Control, where enabled, can refuse to start one. `version`, `status`, `explain` and the tray then have no answer and no wake collects: Windows reports the blocked start, or the copy says it has no reader or collector it can start.
- An installer or uninstaller from before stage 1 does not know the `bin/` paths and stops with `Unrecognized file in application directory` when it checks a kept release that has them. On Windows the older installer checks only `previous`, so this appears on the run after a downgrade, while the newer release is still kept there. On Mac it also checks `app` before moving it, so the downgrade itself stops. Removing `bin` from the kept copy that has it (`app/bin` or `previous/bin`) clears it. On Windows, installing the newer package again also clears it. Managed delivery is unaffected: it keeps whole release directories.
- A PowerShell command that needs a rule starts the program once for each question it asks, about 0.1 s each on the measuring machine. A command that asks several is slower by that much than it was. These are the commands a person runs by hand.
- A copy whose program cannot start can no longer check a policy, list accounts, park, report doctor or roll back: each says the copy has no compiled reader. `install.ps1` over an existing policy stops the same way before it puts anything in place. Before stage 6 those commands worked without the program.
- On Windows a Codex home whose full path is longer than 258 characters is accepted in a policy and not read. The program is started in the home unless the caller names a folder, Windows starts no program in a folder with a longer path, and the read answers `transport_failed`. PowerShell's reader started the program there as well.
- Two spellings of one Codex home that differ only in how an accented letter is composed (one character, or a letter and a combining mark) are taken for two homes, as PowerShell took them. A Mac opens both as one folder, so a policy that lists both is not refused as a duplicate and the two slots are not kept from reading that folder at the same moment.
- The kind a failure is recorded under is calculated in PowerShell for the two lanes and in the program for everything else, and compared on every run.
- The pause leases of the agent interface are checked by PowerShell when it writes them and read by the program when a pause is asked for: one file format with two readers.
- The recorded rule cases hold what the PowerShell suites happened to ask. A rule's behaviour for an input no suite asked about was never compared, beyond the 20 boundary cases the fault runs led to.
- An ordinary Windows installation updated from a release without a compiled collector keeps starting its wakes through `tick.ps1` until the update after that one, because the release it would roll back to has no collector for the task to name.
- An ordinary Mac whose collection was scheduled by an earlier release keeps the job it has, PowerShell start included, until that job is removed and written again. An installer or uninstaller from before stage 4 refuses a job that names the compiled collector, with `Collector ownership mismatch.`
- The scheduled start on a Mac was counted from its code path and tested on the Mac job, not timed.
- A wake starts PowerShell for Claude's continue hook and for closing an account addition, each only when it has work. No stage here moves those two.
- A running tray starts the program once every five seconds. One long-lived program drawing its own tray would start nothing; no stage here plans that.
- A live PR preview runs a candidate's dashboard and never its collector. What vouches for a candidate collector is the suites, the comparison under Evidence and, for a scenario with `ticks`, an observed run, which wakes it observe-only in a lab against a stub cswap ([ticks](../observe-scenarios.md#a-collector-change-ticks)).
- Every command the reader does not answer costs one reader start more on Windows, about 0.1 s on the measuring machine.
- A session still running from a launcher that is then removed ends with `The batch file cannot be found.` and status 1. See [the launcher](../install.md#the-launcher).
- macOS on Intel is built but only Apple silicon is exercised in CI. Linux is built and tested only by whoever runs a checkout there.
- A live PR preview shows a candidate's compiled dashboard and nothing else. A candidate from before stage 5 is shown its PowerShell dashboard only by an installed release from stages 2 to 4, whose harness still has that fallback.
- The reader built for a live preview comes from the pull request's merge with the target branch, while the fictional state it is shown comes from the pinned head. The two differ when the target branch has moved since the head was pushed.
- An ordinary Windows installation cannot be rolled back or uninstalled while its dashboard is open. Both stop before removing anything and say so; closing the dashboard clears it. An update is not held up. In a checkout on Windows, `scripts/build-native.ps1` cannot replace the program while a dashboard is running from it.
- An installation still on a release from before stage 5 cannot preview a candidate that has no `src/dashboard.ps1`, which is every candidate from here on. Its own update is not affected.
- A dashboard that PowerShell started, after guided setup or after an update of an ordinary installation, has that PowerShell as its parent for as long as it is open, and each further update it hands off to adds one more. On a Mac that updates itself the Python launcher stays as the dashboard's parent.
- On a Mac or Linux the window title a dashboard sets is not put back when it closes, as before. A checkout or an ordinary installation sets no title.
- A resize while a dashboard is open is tested on the Mac job. On Windows the suite opens the dashboard at one size, and the layout at every other size is held by the unit tests and the expected file.
- `tests/parity/expected-watch.txt` is 540 KB of text, 13 KB compressed, and a package carries it with the other files its tests need.
- Six of the 13 images under `docs/assets` were already older than the dashboard that draws them on main. This stage does not draw them again; CI draws all 13 for each pull request.
- The parity suite asks for both sets of number rules on every machine, but the PowerShell that reads the answers back is the platform's: Windows PowerShell 5.1 on Windows and PowerShell 7 on the Mac job. PowerShell 7 on Windows reads them only when the suite is run in `pwsh` there by hand.
