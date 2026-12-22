import AccCore
import Foundation

/// Logs the account in if it is not already, and returns its status.
func ensureLoggedIn(_ account: Account, runner: Runner) throws -> Runner.AuthStatus {
    var status = try runner.authStatus(for: account)
    if !status.loggedIn {
        say("Log in to \(account.tool.spec.name) for '\(account.label)'.")
        if let hint = account.tool.spec.loginHint { say(hint) }
        let code = try runner.run(account: account, arguments: account.tool.spec.loginArguments)
        guard code == 0 else { throw AccError.toolFailed(runner.spec.command, "login exited \(code)") }
        status = try runner.authStatus(for: account)
        guard status.loggedIn else { throw AccError.toolFailed(runner.spec.command, "still not logged in after login") }
    }
    return status
}

func doctor(fix: Bool) throws -> Bool {
    let registry = try store.load()
    let health = AccountHealth.checkAll(registry, runners: Runner.locateAll())
    var healthy = true
    var emails: [String: String] = [:]
    let shared = registry.sharedLogins(ClaudeSupport.logins(in: registry))
    let width = registry.accounts.map(\.id.count).max() ?? 0
    for account in registry.ordered {
        let h = health[account.id]!
        let name = pad(account.id, width)
        if !h.problems.isEmpty {
            healthy = false
            h.problems.forEach { say("✗ \(name)  \($0)") }
        } else if let email = h.email, email != account.email {
            if fix { emails[account.id] = email }
            say("! \(name)  logged in as \(email), registry says \(account.email ?? "nothing") (\(fix ? "recorded" : "acc doctor --fix records it"))")
        } else {
            say("✓ \(name)  \(account.tool.spec.name)  \(h.email ?? h.detail ?? "logged in")")
        }
        h.issues.forEach { say("! \(name)  \($0)") }
        if let others = shared[account.id] {
            say("! \(name)  \(UsageFormat.sameLogin(as: others)), so they share one quota → acc login \(account.id) to use another")
        }
    }
    if let shell = ShellInit.Shell.from(path: environment["SHELL"]) {
        if !ShellInit.isInstalled(shell) {
            let why = ShellInit.hasLegacyHook(shell) ? "is the old one, so only `claude` follows acc" : "not installed, so `claude`/`codex`/`opencode` ignore acc"
            say("! shell     \(shell.rawValue) hook \(why) → acc setup")
        }
        for alias in ShellInit.bypassingAliases(shell) {
            say("! shell     \(abbreviatingHome(alias.file)) aliases \(alias.command) to \(alias.target), which skips acc → remove the alias and put that folder on PATH")
        }
    }
    if case .outdated(let installed, let old, _) = appStatus() {
        say("! app       \(abbreviatingHome(installed)) is \(old ?? "older"), acc is \(version) → acc setup")
    }
    if !emails.isEmpty { try store.update { r in for (id, email) in emails { r.recordEmail(email, for: id) } } }
    return healthy
}

func statusLine() {
    let input = (try? JSONDecoder().decode(StatusInput.self, from: FileHandle.standardInput.readDataToEndOfFile())) ?? .empty
    guard let registry = try? store.load() else {
        print("✳ acc: registry problem, run acc doctor")
        return
    }
    let now = Date()
    let account = registry.claudeAccount(configDir: environment["CLAUDE_CONFIG_DIR"])
    // Claude Code runs this on every update, so each account's file is read once.
    var claude = usages.all(registry, tool: .claude)
    // Nothing newer than what's stored is left alone: rewriting it would make old numbers look recent.
    if let live = input.usage(at: now), let account, case let fresh = live.droppingWindows(olderThan: claude[account.id], at: now), !fresh.windows.isEmpty {
        claude[account.id] = (try? usages.store.merge(fresh, over: claude[account.id], for: account.id, at: now)) ?? fresh.merged(over: claude[account.id], at: now)
    }
    // Shown from 90% only, and finding logins reads every account's state file, so only then.
    var suggestion: Account?
    if let account, let usage = claude[account.id], usage.load(at: now) >= 90 {
        let logins = ClaudeSupport.logins(in: registry)
        suggestion = registry.roomiest(.claude, registry.sharingReadings(claude, logins: logins, at: now), excluding: registry.sameLogin(as: account.id, logins), at: now)
    }
    print(StatusLine.render(account: account, usage: account.flatMap { claude[$0.id] }, input: input, suggestion: suggestion, now: now))
}

/// Starts a tool on its current account. The shell functions from `acc shell-init` call this.
/// Never stops the tool from starting: with no registry it runs the tool untouched.
func launch(_ tool: Tool, _ arguments: [String]) throws -> Never {
    var args = arguments
    let runner = try Runner.locate(tool)
    // `@account` is asked for on this command line, so it beats a variable inherited from a parent session.
    // A first argument with a space in it is a prompt that mentions a file (`claude "@README.md explain"`).
    if let first = args.first, first.hasPrefix("@"), first.count > 1, !first.contains(where: \.isWhitespace) {
        let account = try store.load().resolve(String(first.dropFirst()), tool: tool)
        args.removeFirst()
        throw runner.exec(account: account, arguments: args)
    }
    if let pinned = environment[tool.spec.variable], !pinned.isEmpty { throw runner.exec(account: nil, arguments: args) }
    let registry: Registry
    do {
        registry = try store.load()
    } catch AccError.registryMissing {
        throw runner.exec(account: nil, arguments: args)
    } catch {
        warn("\(error)\nacc: starting \(tool.spec.command) on its default account instead (run: acc doctor)")
        throw runner.exec(account: nil, arguments: args)
    }
    throw runner.exec(account: registry.current(for: tool), arguments: args)
}

func continueSession(_ ref: String?, sessionID: String?, prompt: String?) throws -> Never {
    let registry = try store.load()
    let cwd = FileManager.default.currentDirectoryPath
    let named = try ref.map { try registry.resolve($0) }
    if let named, !Sessions.supports(named.tool) {
        throw AccError.usage("\(named.tool.spec.name) conversations cannot move between accounts")
    }
    let sessions = Sessions.forProject(cwd, in: registry, tool: named?.tool)
    let candidates = sessionID.map { id in sessions.filter { $0.id.hasPrefix(id) } } ?? sessions
    guard let session = candidates.first else {
        throw AccError.usage(sessionID.map { "no conversation \($0) for \(cwd)" } ?? "no Claude Code or Codex conversation found for \(cwd)")
    }
    let tool = session.account.tool
    let logins = ClaudeSupport.logins(in: registry)
    let owner = Sessions.owner(of: session, in: registry, logins)
    guard let target = named ?? registry.roomiest(tool, readings(registry, logins: logins), excluding: registry.sameLogin(as: owner.id, logins)) else {
        throw AccError.usage("every other \(tool.spec.name) account is near its limit; name one: acc continue <account>")
    }
    if target.id != session.account.id { try Sessions.copy(session, to: target) }
    let age = UsageFormat.span(Date().timeIntervalSince(session.modified))
    warn("↪ continuing \(session.id.prefix(8)) (last active \(age) ago on \(owner.id)) on \(target.id)")
    throw try Runner.locate(tool).exec(account: target, arguments: Sessions.resumeArguments(session) + (prompt.map { [$0] } ?? []))
}

/// The last 7 days per account, from the history the menu bar app records while it runs.
func report() throws {
    let registry = try store.load()
    let history = UsageHistory(usageStore: usages.store)
    let now = Date()
    let reports = registry.ordered.map { a in
        WeekReport(account: a, samples: history.samples(for: a.id, since: now - WeekReport.span), current: usages.usage(for: a), at: now)
    }
    guard reports.contains(where: { $0.coveredHours > 0 }) else {
        throw AccError.usage("not enough history yet: the Consolidatex menu bar app records usage every 15 minutes while it runs")
    }
    let width = reports.map(\.account.id.count).max() ?? 0
    say("Last 7 days")
    for r in reports {
        let week = r.weekUsed.map { "week \(Int($0.rounded()))%" } ?? "no weekly limit"
        let capped = r.cappedHours >= 0.5 ? "capped \(Int(r.cappedHours.rounded()))h" : "never capped"
        let apps = UsageFormat.shares(r.appTokens, limit: 3) ?? ""
        say("  \(pad(r.account.tool.rawValue, 8))  \(pad(r.account.id, width))  \(pad(week, 15))  \(pad(capped, 12))  \(pad(apps, 40))  \(r.note ?? "")")
    }
    let covered = reports.map(\.coveredHours).max() ?? 0
    if covered < 24 * 6 { say("\nHistory covers \(Int(covered.rounded()))h of the week so far.") }
}
