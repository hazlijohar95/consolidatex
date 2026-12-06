import AccCore
import Foundation

let version = "2.1.0"

let usage = """
    acc: run several subscriptions of Claude Code, Codex and opencode side by side.

      acc setup [--yes]          first run: import existing accounts, hook up your shell
      acc                        pick an account (fzf; 1-9 jump)
      acc <account>              make it the account new sessions of its tool use
      acc <tool> [<account>]     same, among one tool's accounts (acc codex work)
      acc ls [<tool>] [--json]   list accounts with last-seen usage (● = current)
      acc auto [<tool>]          switch to the account with the most quota left
      acc report                 the last 7 days: weekly use and hours capped, per account
      acc continue [<account>] [--session <id>] [--prompt <text>]
                                 resume this folder's latest conversation on another account
                                 (default: the roomiest), with <text> as its next message;
                                 Claude Code and Codex
      acc run <account> [--] [args]
                                 run the account's tool once on it, without switching
      acc add <tool> [<name>] [--id <id>] [--dir <folder>]
                                 add a subscription: new folder, shared config, login
      acc login <account>        log an account in again
      acc rename <account> <name> / acc rm <account>
      acc doctor [--fix]         check logins, shared config and setup
      acc sync [--prune]         share each tool's config from its primary account
      acc ui                     open the Consolidatex window (macOS)
      acc version

    Tools: claude, codex, opencode. After `acc setup`, typing `claude`, `codex` or `opencode`
    starts the current account, and `claude @work …` runs one session on another.
    <account> is a position, an id, or any unique part of a name or email.
    """

let store = RegistryStore.standard()
let usages = Usages(store: UsageStore(registryStore: store))
let environment = ProcessInfo.processInfo.environment
let isTTY = isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1

// MARK: commands

func main() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    let command = args.isEmpty ? nil : args.removeFirst()

    switch command {
    case nil:
        let registry = try store.load()
        if isTTY {
            if let id = try pick(registry, tool: nil) { try switchTo(id) }
        } else {
            rows(registry).forEach { say($0.1) }
        }

    case "ls", "list":
        let asJSON = flag("--json", in: &args)
        let toolFilter = args.first.flatMap(tool(named:))
        let registry = try store.load()
        if asJSON {
            let logins = ClaudeSupport.logins(in: registry)
            let allUsage = readings(registry, logins: logins)
            let running = Dictionary(grouping: RunningSessions.scan(registry, logins: { logins }), by: \.accountID)
            say(try json(ListStatus.build(registry: registry, usages: allUsage, running: running, tool: toolFilter)))
        } else {
            rows(registry, tool: toolFilter).forEach { say($0.1) }
        }

    case "current":
        let asJSON = flag("--json", in: &args)
        let registry = try store.load()
        let accounts = (args.first.flatMap(tool(named:)).map { [$0] } ?? registry.tools).compactMap(registry.current(for:))
        if asJSON { say(try json(accounts)) } else { accounts.forEach { say(describe($0)) } }

    case "use":
        guard let ref = args.first else { throw AccError.usage("usage: acc use <account>") }
        try switchTo(ref)

    case "auto":
        let registry = try store.load()
        let usage = readings(registry)
        let picks = registry.mostLeft(usage, tool: args.first.flatMap(tool(named:)))
        guard !picks.isEmpty else { throw AccError.usage("no usage recorded yet; use your accounts for a while first") }
        for best in picks {
            try switchTo(best.id)
            say("  \(UsageFormat.summary(usage[best.id], tool: best.tool))")
        }

    case "report":
        try report()

    case "continue":
        let session = try option("--session", in: &args)
        let prompt = try option("--prompt", in: &args)
        // The tool would read a prompt starting with "-" as one of its own options.
        if prompt?.hasPrefix("-") == true { throw AccError.usage("--prompt can't start with \"-\"") }
        try continueSession(args.first, sessionID: session, prompt: prompt)

    case "launch":
        guard let name = args.first, let t = tool(named: name) else { throw AccError.usage("usage: acc launch <tool> [--] [args]") }
        args.removeFirst()
        if args.first == "--" { args.removeFirst() }
        try launch(t, args)

    case "run":
        guard !args.isEmpty else { throw AccError.usage("usage: acc run <account> [--] [args]") }
        let account = try store.load().resolve(args.removeFirst())
        if args.first == "--" { args.removeFirst() }
        throw try Runner.locate(account.tool).exec(account: account, arguments: args)

    case "dir":
        let registry = try store.load()
        let account = try args.first.map { try registry.resolve($0) } ?? registry.current(for: .claude)
        say(account?.resolvedConfigDir() ?? "")

    case "add":
        let id = try option("--id", in: &args)
        let dir = try option("--dir", in: &args)
        guard let name = args.first, let t = tool(named: name) else {
            throw AccError.usage("usage: acc add <claude|codex|opencode> [<name>] [--id <id>] [--dir <folder>]")
        }
        args.removeFirst()
        let label = args.isEmpty ? nil : args.joined(separator: " ")
        let runner = try Runner.locate(t)
        let configDir = dir.map { Account.configDir(typed: $0) }
        let (account, registry) = try store.update { r in (try r.addNew(t, label: label, id: id, configDir: configDir), r) }
        do {
            for change in try Shared.setUp(account, in: registry, runner: runner) { say("  \(change)") }
        } catch {
            warn(message(error))
            throw AccError.system("added '\(account.id)', but couldn't share its config; finish with: acc sync, then acc login \(account.id)")
        }
        let status: Runner.AuthStatus
        do {
            status = try ensureLoggedIn(account, runner: runner)
        } catch {
            warn(message(error))
            throw AccError.system("added '\(account.id)', but it isn't logged in; try again with: acc login \(account.id)")
        }
        try store.update { $0.recordEmail(status.email, for: account.id) }
        var added = account
        added.email = status.email
        say("added \(describe(added))")

    case "login":
        guard let ref = args.first else { throw AccError.usage("usage: acc login <account>") }
        let account = try store.load().resolve(ref)
        let runner = try Runner.locate(account.tool)
        if let hint = account.tool.spec.loginHint { say(hint) }
        let code = try runner.run(account: account, arguments: account.tool.spec.loginArguments)
        guard code == 0 else { throw AccError.toolFailed(runner.spec.command, "login exited \(code)") }
        let status = try runner.authStatus(for: account)
        guard status.loggedIn else { throw AccError.toolFailed(runner.spec.command, "still not logged in") }
        try store.update { $0.recordEmail(status.email, for: account.id) }
        say("logged in \(account.id)" + (status.email.map { " as \($0)" } ?? ""))

    case "rename":
        guard args.count >= 2 else { throw AccError.usage("usage: acc rename <account> <name>") }
        let ref = args.removeFirst()
        let label = args.joined(separator: " ")
        try store.update { r in try r.rename(r.resolve(ref).id, to: label) }
        say("renamed to \(label)")

    case "rm":
        guard let ref = args.first else { throw AccError.usage("usage: acc rm <account>") }
        let removed = try store.update { r in
            let account = try r.resolve(ref)
            try r.remove(account.id)
            return account
        }
        say("removed \(removed.id); its folder \(removed.folder()) was left in place")

    case "doctor":
        if try !doctor(fix: flag("--fix", in: &args)) { exit(1) }

    case "sync":
        let prune = flag("--prune", in: &args)
        var changed = false, failed = false
        for (account, primary, result) in Shared.syncAll(try store.load(), runners: Runner.locateAll(), prune: prune) {
            switch result {
            case .success(let changes):
                if !changes.isEmpty { say("\(account.id): \(changes.joined(separator: ", "))"); changed = true }
            case .failure(let error):
                warn("\(account.id): \(message(error))")
                failed = true
            }
            for issue in Shared.issues(account, primary: primary) { say("! \(account.id): \(issue)") }
        }
        if failed { exit(1) }
        if !changed { say("everything already shares its primary's config") }

    case "setup":
        try setup(assumeYes: flag("--yes", in: &args))

    case "shell-init":
        guard let name = args.first, let shell = ShellInit.Shell(rawValue: name) else {
            throw AccError.usage("usage: acc shell-init zsh|bash|fish")
        }
        print(ShellInit.script(for: shell, acc: invokedAs()), terminator: "")

    case "statusline":
        statusLine()

    case "ui":
        #if os(macOS)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["consolidatex://manage"]
        try open.start()
        if open.waitForExit() != 0 { throw AccError.system("could not open Consolidatex; is the app installed?") }
        #else
        throw AccError.usage("the Consolidatex app is macOS only")
        #endif

    case "version", "--version":
        say("acc \(version)")

    case "help", "-h", "--help":
        say(usage)

    case let word? where tool(named: word) != nil:
        let t = tool(named: word)!
        let registry = try store.load()
        if let ref = args.first {
            try switchTo(ref, tool: t)
        } else if isTTY {
            if let id = try pick(registry, tool: t) { try switchTo(id) }
        } else {
            rows(registry, tool: t).forEach { say($0.1) }
        }

    case let ref?:
        if ref.hasPrefix("-") { throw AccError.usage(usage) }
        try switchTo(ref)
    }
}

do {
    try main()
} catch let error as AccError {
    fail(error)
} catch {
    fail(.system(error.localizedDescription))
}
