# How Consolidatex works

Consolidatex gives Claude Code, Codex and opencode more than one account each, without changing the tools. This doc explains how, for someone about to change the code. It covers the account model, how a session lands on an account, where usage numbers come from, how accounts are found, and how the menu bar app keeps up.

## One folder per account

Every one of these tools already has a setting that moves all of its state to another folder. Consolidatex treats each such folder as an account and never patches the tool itself.

| Tool | Variable | Default folder | New accounts |
|---|---|---|---|
| Claude Code | `CLAUDE_CONFIG_DIR` | `~/.claude`, plus `~/.claude.json` | `~/.claude-<id>` |
| Codex | `CODEX_HOME` | `~/.codex` | `~/.codex-<id>` |
| opencode | `XDG_DATA_HOME` | `~/.local/share` | `~/.opencode-<id>` |

The account on a tool's default folder runs with the variable unset. Setting it explicitly is not the same thing for Claude Code. `CLAUDE_CONFIG_DIR=~/.claude` points Claude Code at a different state file and a different keychain item than leaving it unset. opencode accounts other than the default also get `--standalone`, so each runs its own server instead of sharing the default account's.

`ToolSpec` in `Sources/AccCore/Tool.swift` holds all of this per tool: the command, the variable, the folders, the login arguments, and the files that accounts share. Every other part of the code reads the table instead of naming tools.

## Three layers

- `Sources/AccCore` is the model. It has no UI and no process-wide state. It holds the account registry, the rules for changing it, the per-tool knowledge, and usage.
- `Sources/acc` is the `acc` command. `main.swift` parses arguments and calls the commands in `Commands.swift` and `Setup.swift`, which call AccCore.
- `Sources/Consolidatex` is the menu bar app. `Model` owns the registry state and `UsageMonitor` owns usage. The SwiftUI views are `UsagePanel` and `AccountsView`. The app is macOS only; `Package.swift` leaves it out elsewhere.

AccCore and `acc` also build on Linux. Code that differs by platform sits behind `#if` in one place each: the process table (`ProcessTable+Darwin.swift`, `ProcessTable+Linux.swift`), where Claude's login is read, extended attributes (through `Sources/CXattr`, since Swift's Glibc module leaves out `<sys/xattr.h>`), and file times. `script/linux` runs the whole test suite in a Linux container, and CI runs it on every push.

A rule that both the CLI and the app need belongs in AccCore. If a view starts deciding what counts as an account, a folder or a limit, move that decision down.

## The registry

`~/.config/acc/accounts.json` is the only state Consolidatex owns. `$ACC_HOME` moves it, which the tests use.

```json
{
	"version": 2,
	"accounts": [
		{ "id": "team", "tool": "claude", "label": "Haz (team)", "email": "me@company.com" },
		{ "id": "personal", "tool": "claude", "label": "Haz (Personal)", "configDir": "~/.claude-acc2" }
	],
	"current": { "claude": "personal" },
	"removed": [{ "tool": "codex", "configDir": "~/.codex-old" }]
}
```

- `configDir: null` means the tool's default folder.
- `acc add --dir` stores the folder absolute, without a trailing slash, and written `~/…` under home (`Account.configDir(typed:)`). A relative folder would name a different folder in every directory a tool starts in.
- `current` names the account each tool's next session starts on.
- `removed` lists folders that `acc rm` took out, so discovery doesn't add them back. `Registry.Removed.matches` compares folders after expanding `~` and resolving symlinks, so `~/.codex-old` and `/Users/me/.codex-old` count as the same folder.

`Registry.validate()` rejects a registry where ids are invalid or repeat, where a tool has no current account, or where two accounts of one tool share a folder, compared the way `matches` compares them. `RegistryStore.save` validates before it writes. It writes a temporary file next to `accounts.json`, then renames it over the original, so a reader never sees half a file. Changes go through `RegistryStore.update`, which reads the file, applies the change, and saves only if something changed, so a change that makes no difference doesn't wake the app's file watcher. The edits that people make (`add`, `use`, `rename`, `remove`, `move`) are methods on `Registry` in `Editing.swift`. The CLI and the app share them, so both enforce the same rules.

## Starting a session on an account

`acc setup` adds one line to the shell's startup file, for example `eval "$(acc shell-init zsh)"`. That line defines `claude`, `codex` and `opencode` as shell functions, each of which runs `acc launch <tool> -- "$@"`. When `acc` isn't on the PATH, as for an app dragged to Applications from the disk image, setup writes the line with `acc`'s path instead, and `shell-init` gives the functions that same path. It runs at every shell start, so a new `acc` changes the functions without touching the startup file. They are written `function claude { … }`, because `claude() { … }` under an alias named `claude` is an error in zsh and bash that stops the whole hook. An alias still wins when typed. One that starts with the command, such as `alias claude='claude --flag'`, reaches the function. One that points elsewhere skips acc, and `acc doctor` reports one in the startup file.

`launch` in `Commands.swift` picks the account in this order:

1. If the first argument is `@name`, use that account once.
2. If the tool's variable is already set, for example inherited from a parent session, leave it alone.
3. Otherwise use the tool's current account.

`Runner.exec` then replaces the `acc` process with the real binary through `execve`, with the variable set or unset by `Runner.environment(for:)`, the same code `acc run`, logins and status checks use. The tool ends up as a direct child of the shell, with no wrapper left running. If the registry is missing, the tool starts on its default account. If the registry is broken, `launch` prints the error, then starts the tool on its default account anyway. A broken `accounts.json` never stops `claude` from starting.

Picking an account only writes `current`. Nothing reaches running sessions, because their variable was fixed when they started.

## Shared config

Every account of a tool shares config with that tool's main account. The main account is the one on the default folder, or else the first one listed (`Registry.primary`). Reordering can't change it, because `Registry.move` keeps a first-listed main account first. `Shared.link` symlinks each of the tool's `sharedItems` from the main account's folder into the other accounts' folders. For Claude Code these are `CLAUDE.md`, `settings.json`, `skills`, `agents`, `commands`, `plugins` and `hooks`. `Shared.link` never replaces a real file. It reports one instead, and `acc doctor` shows it.

Claude Code keeps user-scope MCP servers in each account's own `.claude.json`, so they can't be shared with a symlink. `Shared.sync` copies them instead, through `claude mcp add-json` and `claude mcp remove`, so Claude Code's own file locking applies.

## Usage

`Usage` in `Usage.swift` is one account's reading: a list of `Usage.Window` values and the time it was read. A window has a length in minutes, an optional model name for per-model limits ("7d Fable"), the percentage used, and a reset time. A window kept from an older reading also has the time it was read. A window whose reset time has passed counts as 0% used.

Four sources write readings:

| Source | Tool | When |
|---|---|---|
| Claude Code's status line (`acc statusline`) | Claude Code | Every time Claude Code redraws it |
| `token_count` events in Codex's session files | Codex | Whenever Codex runs |
| Anthropic's usage endpoint (`ClaudeUsageAPI`) | Claude Code | Every 5 minutes, only with live Claude usage on |
| `codex app-server` (`CodexAppServer.swift`) | Codex | Every 5 minutes, in the menu bar app |

`UsageStore` keeps one file per account in `~/.config/acc/usage/`. `UsageStore.merge` folds a new reading into the stored one, using `Usage.merged(over:)`. Windows the new reading reports replace the stored ones. Windows it doesn't report are kept until they reset, along with the time they were read. The status line's readings are filtered first. Every Claude Code session runs the status line with the numbers from its own last request, so an idle session reports older numbers than a busy one or the API. `Usage.droppingWindows(olderThan:)` drops each window the store holds a newer reading of, by `Window.isNewer`: use only grows within a window, and a window resets at least its length after the one before. So a status line that shows less of the same window used, or a window that ended earlier or hasn't started, loses. A status line with nothing newer writes nothing, so its old numbers never look recent. A live read is the server's value at that moment and always replaces what's stored. A reading's age is that of its newest window (`Usage.lastRead`), not of the last write. The status line reports only the 5-hour and 7-day windows, and the API also reports per-model ones, so this rule keeps the per-model windows between API reads. Claude Code redraws its status line often, so `merge` rewrites an unchanged reading at most once a minute. For Codex, `Usages.usage(for:)` takes whichever of the stored reading and the session-file reading is newer.

The two live sources sit behind `LiveUsage`. `LiveUsage.fetch` asks the right service for one account. `LiveUsage.Schedule` spaces requests 5 minutes apart per account, and longer when a server sends `Retry-After`. `Schedule.toAsk` asks an account when the schedule allows it and the account has no reading, or has a window read 5 minutes ago or more. An account in use still gets asked, because its status line keeps the 5-hour and 7-day windows fresh while its per-model windows age. The menu bar app saves the schedule, so restarting the app doesn't skip a wait. The two sources differ on consent. Codex asks OpenAI with its own login, so the app does it without asking. The Claude read sends the account's login token, so it waits for the user to turn it on.

An account's load is its fullest shared window, the ones without a model (`Usage.sharedWindows`). A per-model window stops only that model, and the account keeps working on the others, so it never makes the account capped, never sets its load, and never adds "resets in" to its summary. It still shows as a percentage. An account that reports only per-model windows has a load of 0. A reading taken before a shared window of a day or more reset is outdated (`Usage.isOutdated`): the account may have been used since where acc couldn't see it. It shows as "—" or "unknown since its last reset", isn't counted as ready, and ranks like an account with no reading. `isCapped`, `limitingWindow`, `roomiest`, `byHeadroom`, `autoPick`, the status line's suggestion and history samples all read load this way.

Folders logged in to one Claude login share its quota. `Registry.sharedLogins` finds them by user and organization ID, and `Registry.sharingReadings` gives each the group's newer reading of every window (`Usage.combined`), since the folder not in use stops updating. The app, `acc ls`, `acc continue`, `acc auto` and the status line's suggestion all read usage this way, and a move away from an account skips its whole login (`Registry.sameLogin`), so a switch never lands on the same quota. `acc ls`, `acc doctor` and the panel say "same login as" the others.

Two decisions read from usage:

- `Registry.roomiest` suggests the account with the most left on its shared limits. A per-model limit doesn't lower its rank: every account defaults to a model that limit doesn't cover, so an account with only Fable used up beats one with most of its week gone. It skips accounts at 90% or more. The status line shows the suggestion once the current account reaches 90%, and the panel marks it **Most tokens left**.
- `Usage.forecast` projects when a window fills if use continues at its average rate since the window opened, as of when that window was read. It reports nothing for a window under 10% used, a window less than a tenth of the way through, or a projection that falls in the past or within the window's last 5%. A 5-hour pace only holds while someone is working, so windows shorter than a day count only while the account is active.

## Following limits

The menu bar app acts on limits, not only shows them. After every refresh, `UsageMonitor` reports which accounts reached a limit and which came off one (`LimitChanges`). `LimitFollower.follow` in AccCore decides what to do and returns it as `Notice` values, and `Model.follow` posts the notifications and opens the terminals. The decisions are:

1. **It moves new sessions.** `Registry.autoPick` in `AutoSwitch.swift` decides when. If a tool's current account is at a limit, it picks the account with the most left. A `Detour` records the move, from the account the person picked to the one the app chose. Once the picked account has room again, `autoPick` sends new sessions back along the detour. `Detour.after` keeps the person's pick across several moves in a row. A pick by hand, or a current account that no longer matches the detour, drops the detour, so the app never undoes someone's own choice.
2. **It moves the conversation, or offers to.** For an account that hit its limit while active, `Sessions.latest` finds its newest conversation and the folder it ran in. The notification's **Continue There** action, and the row's Continue button, run `acc continue <target> --session <id>` in that folder, in the picked terminal. `TerminalApp` knows each terminal by bundle ID and how to start a command in it: Terminal, Ghostty and iTerm open a `.command` script that deletes itself, which needs no automation permission, and Rex, which opens no scripts, takes it through `rex run`. With **Continue Conversations Automatically** on, `continueRunning` does this without asking, for as many of the account's conversations as it has running sessions, taken from transcripts written in the last 10 minutes (`Sessions.recent`). It passes `--prompt` so each picks its work back up, opens the windows without taking focus, and posts its notification only once they opened, saying which didn't.
3. **It announces resets** that the switch back didn't already announce.
4. **It warns before a limit.** When an account in use will fill a shared window within 30 minutes at its current pace (`Usage.capsWithin`), it posts one notification per login and window, keyed to the reset time to the nearest 10 minutes, since sources report one reset a fraction of a second apart. The keys are saved with the detours, so a relaunch doesn't warn again, and each is dropped once its window resets. If the account is the one new sessions start on, the notification's **Switch Now** moves them to the account with the most left.

Resets happen by the clock, not only when a new reading arrives, so this runs on every refresh rather than only when readings change.

## History and the weekly report

`UsageHistory` stores one sample per account every 15 minutes, as a JSON line in `~/.config/acc/usage/history/<id>.jsonl`. A sample holds the account's load, the fullest shared weekly window's share, and, for a Claude Code account, the output tokens spent since its previous sample. After a relaunch, the previous sample is the last line of the account's file. `TranscriptLog` holds only the last 5 hours of replies, so an account's first sample, or one after a longer gap, counts those 5 hours. The app prunes samples older than 35 days once a day. `WeekReport` reads the last 7 days of samples. It reports the most of the weekly limit used, the hours spent at a limit, and how many hours the history covers. A gap longer than two samples means the app wasn't running, so it counts as two samples' worth. `WeekReport.note` names the one thing worth acting on: an account that was capped for an hour or more, or one that used under 15% of its week across at least 3 days of history. The app shows the report in the **Last 7 Days** window, and `acc report` prints it.

## Which app runs which account

Two sources answer this, one for now and one for the past.

`RunningSessions.scan` reads the process table through `ProcessTable`, which has one file per platform. On macOS it lists this user's processes with `proc_listallpids` and reads each one's short record (`PROC_PIDT_SHORTBSDINFO`, 64 bytes), which also exists for root-owned processes such as `login`. On Linux it reads `/proc`: each process's owner, its `stat` line for the name and parent, and `cmdline` and `environ` for the arguments and environment. Each tool's `ToolSpec` says what its processes look like: `processNames` (opencode's npm package runs `opencode.exe`), `versionedInstallDir` (Claude Code's native install runs a file named for its version, such as `2.1.314`, from `~/.local/share/claude/versions/`), `ignoredArguments`, and `loginVariables`. For each tool process, the scan reads the arguments and environment (`KERN_PROCARGS2`) into one 32 KB buffer that it reuses. Real sessions use 1 to 10 KB. The kernel cuts the data to fit without reporting it, so a buffer that comes back full is read again at `kern.argmax`. The scan takes only the variables the tool's spec names. Every other variable, login tokens included, is compared byte by byte and never turned into a string. The app a session runs in is the highest app bundle among its parents on macOS. On Linux it's the desktop app whose systemd unit the session inherited, named `app-<launcher>-<app id>@<random>.service` or `…-<random>.scope` by uwsm, GNOME and KDE, and shown by its desktop entry's `Name`.

- The folder variable gives the account, through `Registry.account(for:configDir:)`.
- Claude desktop passes a login instead of a folder. Its sessions name that login in `CLAUDE_CODE_ACCOUNT_UUID` and `CLAUDE_CODE_ORGANIZATION_UUID`, and take the account whose `.claude.json` has the same `oauthAccount.accountUuid` and `organizationUuid`. Both IDs are needed. One person in two organizations has one user ID, so the user ID alone can't tell a team account from a personal one.
- Some apps run Claude Code on config folders of their own, as Orca does with one folder per profile. A session on a folder outside the registry takes the account with that folder's login, matched by both IDs in the same way (`Registry.account(loggedInAs:)`). The status line finds its account the same way (`Registry.claudeAccount`), so what those sessions use is recorded on the account whose quota it comes off. A login no account has stays "unknown account".
- The app is the highest `.app` bundle among the process's parents, the one closest to launchd. That is the app a person works in. A helper inside it reads as the app, and so does a session started from inside another, such as a `claude` that a Claude desktop session runs from its shell tool. `RunningSessions.knownApps` names Rex, T3 Code and Claude desktop by bundle id.
- `claude --chrome-native-host`, Claude Code's entry in `ignoredArguments`, is the Claude in Chrome bridge, not a session, so it is left out. A process whose direct parent has the same tool name is a wrapper's inner half, so it is left out too. So is anything the scanning process started itself, such as the app's own `codex app-server`, even through a launcher like npm's `codex` script.

For the past, `TranscriptLog` files each reply's tokens under an `Origin` taken from the transcript's `entrypoint` and `cwd`: `claude-desktop`, `cli` (a terminal), and Agent SDK sessions in `~/.t3` (T3 Code). A transcript can't tell one terminal from another, so past terminal work shows as "Terminal". Each history sample keeps the tokens spent since the previous sample, by origin (`TranscriptLog.tokens(since:)`), so summing a week of samples gives exact shares without reading 7 days of transcripts again. The menu bar app publishes per-app counts (`AppCount`), not processes. The Agent SDK starts a new process per query, and counts that stay the same don't redraw the panel.

## Activity and identity

`TranscriptLog` is an actor that reads one Claude Code account's transcripts, `projects/**/*.jsonl`, subagents included. On each call it reports the output tokens and requests of the last 5 hours, plus the newest change to any transcript. It reads a transcript changed in the last 5 hours in full once. After that it reads only the bytes added since, so each refresh costs only the new lines. One folder can hold several logins' work: Orca runs each profile on its own config folder but links them all to `~/.claude/projects`. Claude Code writes a `session-owner` line with the login's IDs before each turn, so each reply counts for the account with that login (`Registry.owner(of:in:)`), and a subagent's reply for its session's. The app adds up each account's work across every folder, and `Sessions.latest`, `Sessions.recent` and `acc continue` find an account's conversations the same way. Finding new transcripts means opening every folder under `projects/`, so a full walk runs once a minute, before each history sample, and on a manual refresh; in between, only the transcripts already known are checked. Lines are found and filtered on the raw bytes, and only assistant replies are decoded, and only those inside the 5 hours are kept. An account counts as active when it wrote something in the last 3 minutes. For Codex and opencode, `Sessions.lastActive` reads the modification time of the newest rollouts or of opencode's database instead.

`Identity` reads who an account is logged in as without running the tool. For Claude Code it reads `oauthAccount` in `.claude.json`, where `organizationType: "claude_team"` becomes the plan "Team". For Codex it reads the claims in `auth.json`'s ID token. Claude Code's state file can run to megabytes, so the app reads an account's identity once, then again only after the account logs in, its email changes or someone presses refresh.

## Discovery

`Discovery.find` lists account folders that aren't in the registry and weren't removed. It looks for the default folders, then for `~/.claude-*`, `~/.codex-*` and `~/.opencode-*` folders that hold the tool's files. A found account is named by the first of these that no other account uses:

1. Its T3 Code name, from `~/.t3/userdata/settings.json`.
2. The part of its email before the `@`.
3. That with the plan added, such as "me · Team".
4. Its folder name.

`acc setup` shows what it found and asks before adding it. The menu bar app adds found accounts by itself, every 60 seconds and on every registry change, but only for tools it can find. It looks for the tools every 60 seconds too, so one installed while the app runs counts from the next minute. Both run the search inside the same `RegistryStore.update` that saves the result, `acc setup` again after its question. That way the search always works from the file on disk, and a folder can't be added twice.

Adding an account lists it before anything else happens: `Registry.addNew` inside an update, then `Shared.setUp` to create the folder and share the primary's config, then the tool's login. Discovery already knows the folder while the login fills it, and a failed login leaves the account listed for `acc login` to retry, instead of a stray folder that discovery would add under a second name.

## The menu bar app

The app starts with launchd's short `PATH`, which misses tools installed through Homebrew, nvm, pnpm or mise. At launch, `LoginShell` runs the login shell once (`$SHELL -ilc`) and puts its `PATH` in front of the app's own. Every tool the app starts then sees what a terminal sees. A tool installed through npm needs this to find `node`. The shell writes the `PATH` to a temporary file rather than a pipe, because a background job started by an rc file can hold a pipe open after the shell exits. Slow shells get 10 seconds.

`Model` holds the registry. Every edit goes through `RegistryStore.update`, which reads `accounts.json` from disk first, applies the change, and saves only if something changed. Skipping unchanged saves matters: a save wakes the folder watcher, the watcher reloads, and the reload runs discovery, which edits again. Without the check that cycle never stops. An edit hands back whether it worked, and a failure shows as the error line in the panel and in Manage. That line belongs to what the person did last: their next action replaces it, and closing the panel or Manage dismisses it.

`UsageMonitor` runs every 15 seconds and whenever the panel opens. It does two separate jobs:

- `readLocal` reads usage files, transcripts and session files. It doesn't touch the network.
- `fetchLive` asks the live sources for the accounts `Schedule.toAsk` picks. It skips an account when every window of its stored reading was read in the last 5 minutes. When it finishes, it runs `readLocal` again.

A live read that brings no reading shows on its account as a `LiveUsage.Miss` until any newer reading arrives. Its reason is one of two. `failed` is a real problem, such as no saved login or an HTTP error, and shows in red. On macOS the login comes from the keychain. Where Claude Code has no keychain, as on Linux, it keeps the login in `.credentials.json` in its config folder, and acc reads it there. `tokenExpired` is not a problem. Claude Code's access token lasts about 8 hours and Claude Code renews it only when the account is used, so an idle account's token runs out, and a token within a minute of running out counts as run out. A 401 is a rejected login and shows in red. `ClaudeUsageAPI.fetch` then returns `.tokenExpired` without asking Anthropic, and the panel keeps the last reading under a grey note that says when it was read and that it updates when the account is next used. acc never renews or writes tokens itself. The schedule keeps asking every 5 minutes, so the first read after Claude Code renews the token succeeds. A reading written after the miss also clears it, as when one message on the account renews the token, without waiting up to 5 minutes for the next live read.

A slow network request never delays the local numbers. Blocking work, such as waiting on `codex app-server` or on `security` reading the keychain, runs on a dispatch thread (`LiveUsage.offPool`). So do the app's logins, health checks, config syncs and its read of the login shell's `PATH`. It would otherwise hold one of Swift concurrency's few shared threads, which other tasks need. On Linux those threads block nearly every signal, and a child inherits its spawning thread's mask, so every tool acc starts goes through `Process.start()`, which runs it with no signals blocked. Waits go through `Process.waitForExit()`, because Linux Foundation reports an exit only once everything the child left running has exited too. Only a refresh the user asks for spins the refresh icon. Timer ticks change nothing that is published unless the numbers change, and the minute's discovery and the folder watcher publish the registry only when it differs, so the views don't redraw for nothing. A window that resets by the clock changes nothing published either, so the menu bar label and Manage's usage bars keep a minute clock of their own, as the panel does.

⌥⌘A opens `QuickSwitchView`, for switching from any app, and ⇧⌥⌘A opens the menu bar panel. Both open in a `FloatingPanel`, a window in the middle of the screen that closes on Esc or a click elsewhere. SwiftUI has no way to open a menu bar extra from code, and on macOS 27 clicking its status item from code does nothing, so the panel can't open under its icon. `HotKey` registers the shortcuts through Carbon's hot-key API, which needs no accessibility permission. Each shortcut's handler passes on presses that aren't its own, since the first handler to claim a press ends it.

The look follows opencode's design tokens, in `Theme`: solid surfaces (`background`, `raised`), three text greys (`text`, `muted`, `faint`), hairline borders, and state colours used only near a limit (`Theme.level`). Primary and secondary actions use `PrimaryButtonStyle` and `GhostButtonStyle`. A view takes its colours from these names rather than from opacities of its own. The ⇧⌥⌘A panel opens with nothing focused, so no focus ring shows until Tab.

In the panel, clicking an account asks for confirmation before switching, because a switch changes every terminal's next session. After the first switch, if the shell line is missing, the panel offers to add it and to turn on the status line. Right-click opens **Rename…**, **Log In Again** and **Show in Finder**. Each row's interaction is one `RowFocus` value: confirming, renaming, or none. A row receives everything it can do as one `RowActions` value, so a row only displays and calls back.

## Updates

The app from the disk image updates itself through Sparkle. `release.yml` signs `Consolidatex.zip` with an EdDSA key, writes `appcast.xml` naming that release's zip, and attaches both to the release. Every release's bundle asks `releases/latest/download/appcast.xml`, so an old app always finds the newest. Sparkle checks once a day without asking first (`SUEnableAutomaticChecks`), and asks before it installs. **Check for Updates…** in the panel's menu checks now.

Only `script/bundle` given a feed URL and public key writes `SUFeedURL` into Info.plist, and release builds are the only ones that pass them. `Updater` starts Sparkle only when the key is there. A Homebrew or `script/install` build therefore never replaces itself inside Homebrew's prefix, and has no menu item. Every bundle still carries `Sparkle.framework`, which the app links. Its XPC services are removed, since they serve only sandboxed apps.

## Moving a conversation

`acc continue` finds the newest Claude Code or Codex conversation started in the current folder, in any account. It copies the conversation to the target account, then resumes it there. A Claude Code conversation is a transcript in `projects/<folder slug>/` plus a folder of subagent transcripts beside it. A Codex conversation is one rollout file under `sessions/YYYY/MM/DD/`. opencode keeps conversations in a database, so they can't move.

What the copy holds is the first account's work, and the readers of usage take every line in an account's folder as that account's. So `copyReplacing` stores each copied file's length in an extended attribute, `io.cynco.consolidatex.copied-bytes` (on Linux `user.io.cynco.consolidatex.copied-bytes`, since users may set attributes only in the `user.` namespace), and `TranscriptLog` and the Codex `token_count` reader start after it (`CopiedBytes`). Without it, a capped Codex account's last reading would cap the target, and a Claude Code account would count the first account's replies of the last 5 hours as its own. Finding and resuming the conversation still read the whole file. A copy that is copied on gets a new mark at its new length, so it never keeps the one it came with. The mark relies on both tools appending to a conversation file. A tool that rewrote one through a new file would drop the mark, and a volume without extended attributes can't hold one, so those copies count as the target's again.

## acc ls --json

`acc ls --json` emits a `ListStatus` value built by `AccCore.ListStatus.build`: the registry's existing keys (`version`, `current`, `accounts`, `removed`) plus per-account `configDirPath`, `current`, `rank` (1 = most headroom within the tool), and `usage` (load, capped, outdated, recordedAt, windows with per-now used values) and `running` (app name and count), with a top-level `roomiest` map ({tool: accountId-or-null}) so a skill or agent can pick the best account without re-implementing the headroom logic.

## Tests

`script/test` runs the unit tests in `Tests/AccCoreTests`, then `Tests/e2e.sh`, and `script/linux` runs the same in a Linux container. The end-to-end script builds a throwaway `HOME` with stub `claude`, `codex` and `opencode` scripts. It then drives the real `acc` binary and the shell functions it generates through setup, switching, `@account`, usage, `continue`, `doctor`, `sync`, rename and removal. The unit tests use the same kind of stub for `codex app-server`. They also include a reply copied from a real Codex.

## Adding a tool

1. Add a case to `Tool` and a `ToolSpec` with its variable, folders and shared items.
2. Add a `<Tool>Support` file for its login status, and for its usage and conversations if it keeps any.
3. Extend the `switch` statements the compiler then points you to. They cover `Runner.authStatus`, `Discovery`, `Identity`, `Sessions`, `Usages` and `LiveUsage`.
4. Add the tool's stub to `Tests/e2e.sh`.

## Known limits

- `TranscriptLog` walks each Claude Code account's whole `projects/` folder once a minute to find new transcripts. An FSEvents stream would replace the walk. Comparing folders' modification times would not, because appending to an existing transcript doesn't change its folder.
- Anthropic's usage endpoint and `codex app-server`'s `account/rateLimits/read` aren't documented. A change on their side shows up as a red message under each affected account.
- The status line can't lower a window's use, since an idle session's older numbers look the same as a real drop. If Anthropic lowers an account's use within a window, as when it raises a limit, the higher number stays until a live read or the window's reset. For folders sharing a login, it stays until the window resets, since each folder's live read is weighed against the others'.
- `TranscriptLog` can only split a shared folder by login for transcripts that name one. Those without a `session-owner` line count for the account whose folder they're in, and a folder outside the registry is read only if its `projects/` is a link to a registered one.
- Kiro CLI keeps its login in one database that no setting moves, so it can't have separate accounts.
- Automatic continue picks conversations by when their transcripts were last written, not by which sessions are open: neither tool says which process writes which transcript. A conversation closed just before the limit can be reopened, and one idle for more than 10 minutes is left.
- On Linux, a session shows the app it runs in only when the desktop starts apps in their own systemd units or slices (uwsm, GNOME, KDE). Elsewhere it shows as Background.
