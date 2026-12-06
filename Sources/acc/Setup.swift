import AccCore
import Foundation

// MARK: setup

func ask(_ question: String, assumeYes: Bool) -> Bool {
    if assumeYes { say("\(question) yes"); return true }
    guard isTTY else { say("\(question) skipped (not interactive; rerun with --yes)"); return false }
    FileHandle.standardOutput.write(Data("\(question) [Y/n] ".utf8))
    let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    return answer.isEmpty || answer == "y" || answer == "yes"
}

func runCommand(_ path: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    guard (try? process.start()) != nil else { return }
    _ = process.waitForExit()
}

func appStatus() -> AppInstall.Status {
    AppInstall.status(executable: Bundle.main.executablePath ?? CommandLine.arguments[0])
}

/// Puts the menu bar app in ~/Applications (Homebrew builds it inside its keg), then offers to open it.
func setupApp(assumeYes: Bool) throws {
    var app: String?
    switch appStatus() {
    case .notBundled:
        return
    case .inPlace(let path), .current(let path):
        app = path
    case .missing(let bundle):
        if ask("\nAdd the Consolidatex menu bar app to ~/Applications?", assumeYes: assumeYes) { app = try AppInstall.install(bundle) }
    case .outdated(let installed, let old, let bundle):
        if ask("\nUpdate \(abbreviatingHome(installed)) from \(old ?? "an older version") to \(version)?", assumeYes: assumeYes) {
            runCommand("/usr/bin/pkill", ["-x", "Consolidatex"])
            app = try AppInstall.install(bundle, to: installed)
        }
    }
    if let app, ask("Open it now?", assumeYes: assumeYes) { runCommand("/usr/bin/open", [app]) }
}

/// How this acc was run: `acc` when found on PATH, else its absolute path. The shell hook and status
/// line run acc the same way, so an app dragged to Applications works without acc on PATH.
func invokedAs() -> String {
    let me = CommandLine.arguments[0]
    return me.contains("/") ? URL(fileURLWithPath: me).standardizedFileURL.path : "acc"
}

func setup(assumeYes: Bool) throws {
    // Hooks that name a path on a disk image stop working once it's ejected.
    if invokedAs().hasPrefix("/Volumes/") {
        throw AccError.usage("drag Consolidatex to Applications first, then run setup from there:\n  /Applications/Consolidatex.app/Contents/MacOS/acc setup")
    }
    let acc = Runner.which("acc") == nil ? invokedAs() : "acc"
    say("Consolidatex setup\n")
    let runners = Runner.locateAll()
    let installed = Array(runners.keys)
    for tool in Tool.allCases {
        say(installed.contains(tool) ? "  ✓ \(tool.spec.name)" : "  – \(tool.spec.name) (not installed)")
    }

    var registry = try store.loadOrEmpty()
    let candidates = Discovery.find(excluding: registry).filter { installed.contains($0.tool) }
    if candidates.isEmpty {
        say(registry.accounts.isEmpty ? "\nNo existing accounts found. Add one with: acc add <tool>" : "\nNo new accounts to import.")
    } else {
        say("\nFound \(candidates.count) account\(candidates.count == 1 ? "" : "s"):")
        candidates.forEach { say("  \(pad($0.tool.spec.name, 12)) \(pad($0.label, 24)) \($0.configDir ?? "default folder")") }
        if ask("Import them?", assumeYes: assumeYes) {
            // Found again from the file: the app may have listed some while the question waited.
            let imported = try store.update { r in
                let adopted = try Discovery.find(excluding: r).filter { installed.contains($0.tool) }.map { try r.adopt($0) }
                return (registry: r, adopted: adopted)
            }
            registry = imported.registry
            imported.adopted.forEach { say("  + \($0.id)  \($0.label)\($0.email.map { "  (\($0))" } ?? "")") }
        }
    }

    if let shell = ShellInit.Shell.from(path: environment["SHELL"]) {
        let file = abbreviatingHome(shell.hook().file)
        if ask("\nAdd the \(shell.rawValue) hook to \(file), so `claude`, `codex` and `opencode` start on the account you pick?", assumeYes: assumeYes) {
            // A startup file linked into a read-only place (nix home-manager) can't take the line;
            // setup goes on, and the person adds it where their config is made.
            do {
                switch try ShellInit.installHook(shell, acc: acc) {
                case .alreadyInstalled: say("  already there")
                case .installed: say("  added; open a new terminal to use it")
                case .replacedLegacy: say("  replaced the older acc line; open a new terminal to use it")
                }
            } catch {
                say("  couldn't write \(file): \(error)\n  add this line to it yourself:\n    \(shell.hook(acc: acc).line)")
            }
        }
    } else {
        say("\nUnknown shell \(environment["SHELL"] ?? "?"). Add `eval \"$(acc shell-init zsh|bash)\"` or `acc shell-init fish | source` yourself.")
    }

    if let primary = registry.primary(for: .claude) {
        if ask("\nShow each Claude Code session's account and usage in its status line?", assumeYes: assumeYes) {
            switch try StatusLineSetup.install(for: primary, acc: Runner.which("acc") ?? invokedAs()) {
            case .alreadyInstalled: say("  already on")
            case .installed: say("  on (applies to every Claude account sharing \(primary.id)'s settings)")
            case .otherStatusLine(let existing): say("  left alone: you already use `\(existing)`")
            }
        }
    }

    let drifting = registry.accounts.filter { a in
        registry.primary(for: a.tool).map { $0.id != a.id && !Shared.issues(a, primary: $0).isEmpty } ?? false
    }
    if !drifting.isEmpty, ask("\n\(drifting.count) account\(drifting.count == 1 ? "" : "s") don't share config (rules, settings, skills, MCP servers) with their tool's primary. Share it?", assumeYes: assumeYes) {
        for (account, _, result) in Shared.syncAll(registry, runners: runners, prune: false) {
            switch result {
            case .success(let changes): if !changes.isEmpty { say("  \(account.id): \(changes.joined(separator: ", "))") }
            case .failure(let error): warn("\(account.id): \(message(error))")
            }
        }
    }

    try setupApp(assumeYes: assumeYes)

    say("\nDone. In a new terminal:")
    say("  acc            pick accounts")
    say("  claude / codex / opencode   start on the current account")
    say("  acc doctor     check everything")
}
