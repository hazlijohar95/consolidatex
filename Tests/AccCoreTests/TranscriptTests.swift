import Foundation
import Testing
@testable import AccCore

func append(_ text: String, to path: String) throws {
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
}

/// A program named `name` that sleeps for its first argument's seconds, so the process table lists it
/// under that name. It's compiled rather than copied from /bin/sleep: on macOS 26 and later that
/// binary is arm64e only, and macOS 15 kills an arm64e binary that isn't Apple's as soon as it starts.
/// Every Swift toolchain ships clang, where `cc` may be missing.
func fakeTool(_ name: String, in home: String) throws -> String {
    let fake = home + "/bin/" + name
    try FileManager.default.createDirectory(atPath: home + "/bin", withIntermediateDirectories: true)
    let cc = Process()
    cc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    cc.arguments = ["clang", "-x", "c", "-", "-o", fake]
    let source = Pipe()
    cc.standardInput = source
    try cc.start()
    try source.fileHandleForWriting.write(contentsOf: Data("#include <stdlib.h>\n#include <unistd.h>\nint main(int c, char **v) { sleep(c > 1 ? atoi(v[1]) : 30); return 0; }\n".utf8))
    try source.fileHandleForWriting.close()
    try #require(cc.waitForExit() == 0)
    return fake
}

/// Starts `executable` from a shell and returns its pid once it runs under its own name. Detached,
/// the shell exits at once and launchd adopts the process; otherwise the shell stays its parent.
func start(_ executable: String, _ arguments: [String], environment: [String: String], detached: Bool = true) throws -> pid_t {
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", #""$0" "$@" >/dev/null 2>&1 & echo $!; exec >&-"# + (detached ? "" : "; wait"), executable] + arguments
    shell.environment = environment
    let output = Pipe()
    shell.standardOutput = output
    try shell.start()
    let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let pid = try #require(pid_t(printed.trimmingCharacters(in: .whitespacesAndNewlines)))
    if detached { _ = shell.waitForExit() }
    // The shell forks first, so the new process runs as the shell until it execs.
    let name = Array(URL(fileURLWithPath: executable).lastPathComponent.utf8)
    let deadline = Date() + 5
    while kill(pid, 0) == 0, processName(pid) != name, Date() < deadline { usleep(5_000) }
    return pid
}

private func processName(_ pid: pid_t) -> [UInt8] {
    #if canImport(Darwin)
    var buffer = [UInt8](repeating: 0, count: 64)
    let length = proc_name(pid, &buffer, UInt32(buffer.count))
    return Array(buffer.prefix(Int(max(length, 0))))
    #else
    let comm = FileHandle(forReadingAtPath: "/proc/\(pid)/comm")?.readDataToEndOfFile() ?? Data()
    return Array(comm.prefix { $0 != UInt8(ascii: "\n") })
    #endif
}

/// `acc continue` copies a conversation into another account's folder. What came with the copy is
/// the first account's work, so the target counts only what it adds; resuming still reads it all.
@Suite struct ContinuedConversations {
    let project = "/work/app"
    let now = Date()

    func reply(_ id: String, _ tokens: Int, ago: TimeInterval) -> String {
        #"{"type":"assistant","timestamp":"\#(ISO8601DateFormatter().string(from: now - ago))","requestId":"r-\#(id)","entrypoint":"cli","cwd":"\#(project)","message":{"id":"\#(id)","usage":{"output_tokens":\#(tokens)}}}"# + "\n"
    }

    func claude(_ id: String, _ home: String) -> Account {
        Account(id: id, tool: .claude, label: id, configDir: home + "/.claude-" + id)
    }

    func session(on account: Account, _ registry: Registry, _ home: String) throws -> Session {
        try #require(Sessions.forProject(project, in: registry, home: home).first { $0.account == account })
    }

    @Test func claudeCountsOnlyWhatTheTargetAdds() async throws {
        let home = tempHome(), a = claude("a", home), b = claude("b", home)
        let slug = ClaudeSupport.projectSlug(for: project)
        write(reply("a1", 40, ago: 120), to: a.folder(home: home) + "/projects/\(slug)/s1.jsonl")
        write(reply("a2", 5, ago: 100), to: a.folder(home: home) + "/projects/\(slug)/s1/subagents/agent-1.jsonl")
        let registry = Registry(current: [.claude: "a"], accounts: [a, b])
        try Sessions.copy(session(on: a, registry, home), to: b, home: home)

        let log = TranscriptLog(folder: b.folder(home: home))
        #expect(await log.activity(at: now).requests == 0)
        #expect(Sessions.latest(b, in: registry, home: home) == Sessions.Conversation(id: "s1", folder: project))
        try append(reply("b1", 7, ago: 10), to: b.folder(home: home) + "/projects/\(slug)/s1.jsonl")
        let after = await log.activity(at: now)
        #expect((after.outputTokens, after.requests) == (7, 1))
        #expect(await log.tokens(since: now - 3600, until: now) == [.terminal: 7])
        #expect(await TranscriptLog(folder: a.folder(home: home)).activity(at: now).outputTokens == 45)
    }

    /// Orca keeps every login's transcripts in ~/.claude/projects. Each reply counts for the login its
    /// transcript names, and a subagent's for its session's.
    @Test func workInASharedFolderGoesToTheLoginTheTranscriptNames() async throws {
        let home = tempHome(), a = claude("a", home), b = claude("b", home)
        let registry = Registry(current: [.claude: "a"], accounts: [a, b])
        func owner(_ user: String) -> String { #"{"type":"session-owner","accountUuid":"\#(user)","organizationUuid":"o","via":"login"}"# + "\n" }
        for (account, user) in [(a, "ua"), (b, "ub")] {
            write(#"{"oauthAccount":{"accountUuid":"\#(user)","organizationUuid":"o"}}"#, to: account.folder(home: home) + "/.claude.json")
        }
        let folder = a.folder(home: home) + "/projects/" + ClaudeSupport.projectSlug(for: project)
        write(reply("old", 1, ago: 400), to: folder + "/unnamed.jsonl")
        write(owner("ua") + reply("a1", 10, ago: 300), to: folder + "/mine.jsonl")
        // A session that changed login midway: each reply counts for the one before it.
        write(owner("ua") + reply("a2", 100, ago: 200) + owner("ub") + reply("b1", 1000, ago: 100), to: folder + "/theirs.jsonl")
        write(reply("b2", 10_000, ago: 90), to: folder + "/theirs/subagents/agent-1.jsonl")
        write(owner("nobody") + reply("x", 100_000, ago: 50), to: folder + "/outside.jsonl")
        for (name, age) in [("unnamed", 400.0), ("mine", 300), ("theirs", 100), ("outside", 50)] {
            try FileManager.default.setAttributes([.modificationDate: now - age], ofItemAtPath: folder + "/\(name).jsonl")
        }

        let logins = ClaudeSupport.logins(in: registry, home: home)
        let log = TranscriptLog(folder: a.folder(home: home))
        let activity = await log.activity(at: now) { registry.owner(of: $0, in: a, logins)?.id }
        #expect(activity.mapValues(\.outputTokens) == ["a": 111, "b": 11_000])
        #expect(activity.mapValues(\.requests) == ["a": 3, "b": 2])
        #expect(await log.tokens(since: now - 150, until: now) { registry.owner(of: $0, in: a, logins)?.id == "b" } == [.terminal: 11_000])

        #expect(Sessions.latest(a, in: registry, home: home)?.id == "mine")
        #expect(Sessions.recent(b, in: registry, since: now - 600, limit: 5, home: home).map(\.id) == ["theirs"])
        let sessions = Sessions.forProject(project, in: registry, home: home)
        #expect(sessions.filter { $0.id == "theirs" }.map { Sessions.owner(of: $0, in: registry, logins).id } == ["b"])
        // Copied to b, it's b's to continue, whoever it names.
        try Sessions.copy(#require(sessions.first { $0.id == "outside" }), to: b, home: home)
        #expect(Sessions.latest(b, in: registry, home: home)?.id == "outside")
    }

    /// A → B, B works, then B → C: what B added came to C with the copy, so C counts none of it.
    @Test func aSecondCopyIsMarkedAtItsOwnLength() async throws {
        let home = tempHome(), a = claude("a", home), b = claude("b", home), c = claude("c", home)
        let file = { (account: Account) in account.folder(home: home) + "/projects/\(ClaudeSupport.projectSlug(for: project))/s1.jsonl" }
        write(reply("a1", 40, ago: 120), to: file(a))
        let registry = Registry(current: [.claude: "a"], accounts: [a, b, c])
        try Sessions.copy(session(on: a, registry, home), to: b, home: home)
        try append(reply("b1", 7, ago: 60), to: file(b))
        try Sessions.copy(session(on: b, registry, home), to: c, home: home)

        #expect(await TranscriptLog(folder: b.folder(home: home)).activity(at: now).outputTokens == 7)
        #expect(await TranscriptLog(folder: c.folder(home: home)).activity(at: now).requests == 0)
    }

    @Test func codexUsageStaysTheTargetsOwn() throws {
        let home = tempHome()
        let a = Account(id: "a", tool: .codex, label: "A", configDir: home + "/.codex-a")
        let b = Account(id: "b", tool: .codex, label: "B", configDir: home + "/.codex-b")
        let uuid = "0199a1b2-c3d4-7e5f-8a9b-0c1d2e3f4a5b"
        let rollout = "/sessions/2026/10/30/rollout-2026-10-30T10-00-00-\(uuid).jsonl"
        func tokenCount(_ percent: Int, ago: TimeInterval) -> String {
            #"{"timestamp":"\#(ISO8601DateFormatter().string(from: now - ago))","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(percent),"window_minutes":300,"resets_at":\#(Int(now.timeIntervalSince1970) + 3600)}}}}"# + "\n"
        }
        write(#"{"timestamp":"2026-10-30T10:00:00.000Z","type":"session_meta","payload":{"id":"\#(uuid)","cwd":"\#(project)"}}"# + "\n"
              + tokenCount(100, ago: 60), to: a.folder(home: home) + rollout)
        let store = UsageStore(registryStore: tempStore())
        let own = Usage(windows: [.init(minutes: 300, usedPercentage: 10, resetsAt: now + 3600)], recordedAt: now - 3600)
        try store.merge(own, for: "b", at: now - 3600)
        let registry = Registry(current: [.codex: "a"], accounts: [a, b])
        try Sessions.copy(session(on: a, registry, home), to: b, home: home)

        let usages = Usages(store: store)
        #expect(usages.usage(for: b)?.load(at: now) == 10)
        #expect(Sessions.latest(b, in: registry, home: home) == Sessions.Conversation(id: uuid, folder: project))
        try append(tokenCount(12, ago: 0), to: b.folder(home: home) + rollout)
        #expect(usages.usage(for: b)?.load(at: now) == 12)
        #expect(usages.usage(for: a)?.load(at: now) == 100)
    }
}

/// A reading is as old as its event. One taken as new each time it's read would hide every later
/// reading and never age.
@Suite struct CodexReadingTimes {
    let undated = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":90,"window_minutes":300,"resets_at":1800003600}}}}"#

    func dated(_ timestamp: String, percent: Int) -> String {
        undated.replacingOccurrences(of: #"{"type""#, with: #"{"timestamp":"\#(timestamp)","type""#)
            .replacingOccurrences(of: #""used_percent":90"#, with: #""used_percent":\#(percent)"#)
    }

    @Test func aTokenCountWithoutATimeIsNoReading() {
        #expect(CodexSupport.parseTokenCount(undated) == nil)
        for timestamp in ["2026-10-30T10:00:00Z", "2026-10-30T10:00:00.500Z"] {
            #expect(CodexSupport.parseTokenCount(dated(timestamp, percent: 40))?.recordedAt == Date(timeIntervalSince1970: 1_793_354_400))
        }
    }

    @Test func theNewestDatedTokenCountWins() {
        let file = tempHome() + "/rollout.jsonl"
        write(dated("2026-10-30T10:00:00Z", percent: 40) + "\n" + undated + "\n", to: file)
        let usage = CodexSupport.lastTokenCount(in: URL(fileURLWithPath: file), bytes: 1 << 20)
        #expect(usage?.recordedAt == Date(timeIntervalSince1970: 1_793_354_400))
        #expect(usage?.windows.first?.usedPercentage == 40)
    }
}

@Suite struct OwnProcesses {
    /// A tool that leaves something running, as a login leaves the browser it opened, has still exited.
    @Test func waitingEndsWhenTheToolExitsNotWhatItLeftRunning() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 30 >/dev/null 2>&1 & exit 3"]
        let began = Date()
        try process.start()
        #expect(process.waitForExit() == 3)
        #expect(Date().timeIntervalSince(began) < 10)
    }

    #if os(Linux)
    /// Tests run on Swift concurrency threads, which block nearly every signal; what acc starts must not inherit that.
    @Test func aToolStartsWithNoSignalsBlocked() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/grep")
        process.arguments = ["SigBlk", "/proc/self/status"]
        let output = Pipe()
        process.standardOutput = output
        try process.start()
        _ = process.waitForExit()
        #expect(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "SigBlk:\t0000000000000000\n")
    }
    #endif

    /// The app's own `codex app-server`, started to read usage, is nobody's session.
    @Test func aToolThisProcessStartedIsNoSession() throws {
        let home = tempHome(), fake = try fakeTool("codex", in: home)
        let registry = Registry(current: [.codex: "probe"], accounts: ["probe", "wrapped", "session"].map {
            Account(id: $0, tool: .codex, label: $0, configDir: home + "/.codex-" + $0)
        })
        let environment = { (id: String) in ["CODEX_HOME": home + "/.codex-" + id] }
        // Started directly, as `liveUsage` starts it.
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: fake)
        probe.arguments = ["30"]
        probe.environment = environment("probe")
        try probe.start()
        // Started through a launcher that stays its parent, as npm's codex does on a Node without execve.
        let wrapped = try start(fake, ["30"], environment: environment("wrapped"), detached: false)
        let session = try start(fake, ["30"], environment: environment("session"))
        defer { probe.terminate(); kill(wrapped, SIGTERM); kill(session, SIGTERM) }

        let ours: Set = [probe.processIdentifier, wrapped, session]
        let found = RunningSessions.scan(registry, logins: { [:] }, home: home).filter { ours.contains($0.pid) }
        #expect(found.map(\.accountID) == ["session"])
    }
}

@Suite struct CodexAppServerExits {
    /// Writing to a Codex that stopped reading raises SIGPIPE, which would end the app.
    @Test func aCodexThatStopsReadingIsAFailedRead() throws {
        let home = tempHome(), stub = home + "/codex"
        // Answers initialize only after closing its input, so the usage request meets a closed pipe.
        write("""
            #!/bin/sh
            read -r line
            exec 0<&-
            echo '{"id":1,"result":{"userAgent":"codex/1"}}'
            sleep 5
            """, to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub)
        let account = Account(id: "w", tool: .codex, label: "W", configDir: home + "/.codex-w")
        #expect(CodexSupport.liveUsage(Runner(tool: .codex, executable: stub), account, timeout: 5) == .failed("Codex didn't answer the usage request"))
    }
}
