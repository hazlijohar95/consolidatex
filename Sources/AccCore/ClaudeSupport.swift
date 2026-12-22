import Foundation

/// Claude Code specifics: login status, user-scope MCP servers (kept in each account's own
/// state file), the status line payload, and session transcripts.
public enum ClaudeSupport {
    /// ~/.claude.json for the default account, <dir>/.claude.json otherwise.
    public static func stateFile(_ account: Account, home: String = userHome()) -> String {
        account.resolvedConfigDir(home: home).map { $0 + "/.claude.json" } ?? home + "/.claude.json"
    }

    /// The login Claude Code caches in the account's state file. `organizationType` names the plan: "claude_team" → "Team".
    static func identity(_ account: Account, home: String) -> Identity? {
        struct Login: Decodable { let emailAddress: String?; let organizationType: String?; let accountUuid: String?; let organizationUuid: String? }
        guard let data = FileManager.default.contents(atPath: stateFile(account, home: home)),
              let object = object(named: "oauthAccount", in: data),
              let login = try? JSONDecoder().decode(Login.self, from: object)
        else { return nil }
        let plan = login.organizationType.map { $0.replacingOccurrences(of: "claude_", with: "").capitalized }
        return Identity(email: login.emailAddress, plan: plan,
                        login: login.accountUuid.map { Identity.Login(account: $0, organization: login.organizationUuid) })
    }

    /// The JSON object under the top-level key `name` in `json`, found on the bytes. The state file
    /// runs to hundreds of kilobytes and only the login in it is wanted, so the rest is never parsed.
    static func object(named name: String, in json: Data) -> Data? {
        json.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data? in
            let key = Array("\"\(name)\"".utf8)
            let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\")
            func endOfString(_ i: Int) -> Int {
                var j = i + 1
                while j < bytes.count, bytes[j] != quote { j += bytes[j] == backslash ? 2 : 1 }
                return min(j + 1, bytes.count)
            }
            func skipSpace(_ i: Int) -> Int {
                var j = i
                while j < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[j]) { j += 1 }
                return j
            }
            var depth = 0, i = 0
            var start: Int?
            while i < bytes.count {
                let byte = bytes[i]
                if byte == quote {
                    let string = i..<endOfString(i)
                    i = string.upperBound
                    // A top-level string is a key when a colon follows it.
                    guard start == nil, depth == 1, string.count == key.count, bytes[string].elementsEqual(key) else { continue }
                    let colon = skipSpace(i)
                    guard colon < bytes.count, bytes[colon] == UInt8(ascii: ":") else { continue }
                    let value = skipSpace(colon + 1)
                    guard value < bytes.count, bytes[value] == UInt8(ascii: "{") else { return nil }
                    start = value
                    i = value
                    continue
                }
                if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
                    depth += 1
                } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                    depth -= 1
                    if let start, depth == 1 { return Data(bytes[start...i]) }
                }
                i += 1
            }
            return nil
        }
    }

    /// Each Claude account's login, read from its state file.
    public static func logins(in registry: Registry, home: String = userHome()) -> [String: Identity.Login] {
        registry.accounts(for: .claude).reduce(into: [:]) { $0[$1.id] = identity($1, home: home)?.login }
    }

    /// The login of a Claude folder, whether or not it's in the registry.
    static func login(configDir: String, home: String) -> Identity.Login? {
        identity(Account(id: "", tool: .claude, label: "", configDir: configDir), home: home)?.login
    }

    static func authStatus(_ runner: Runner, _ account: Account) throws -> Runner.AuthStatus {
        struct Status: Decodable { let loggedIn: Bool; let email: String? }
        let (code, output) = try runner.capture(["auth", "status"], account: account, includeErrors: false)
        // `auth status` exits non-zero when logged out but still prints its JSON.
        guard let s = try? JSONDecoder().decode(Status.self, from: output) else {
            throw AccError.toolFailed("claude", "`claude auth status` exited \(code) without readable output")
        }
        return Runner.AuthStatus(loggedIn: s.loggedIn, email: s.email)
    }

    public static func mcpServers(_ account: Account, home: String = userHome()) -> [String: NSDictionary] {
        guard let data = FileManager.default.contents(atPath: stateFile(account, home: home)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any]
        else { return [:] }
        return servers.compactMapValues { $0 as? NSDictionary }
    }

    /// Adds or replaces a user-scope MCP server, through claude itself so its own file locking applies.
    /// claude takes the definition only as an argument, so for the moment it runs, other users who can
    /// see this user's process arguments can see it too, keys included: Linux shows them to every user
    /// unless /proc is mounted with hidepid; macOS shows them to none. claude's output can repeat the
    /// definition, so a failure reports only its exit status.
    public static func addMCPServer(_ runner: Runner, _ name: String, definition: NSDictionary, to account: Account) throws {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: definition, options: [.sortedKeys]), as: UTF8.self)
        if mcpServers(account)[name] != nil { try removeMCPServer(runner, name, from: account) }
        let (code, _) = try runner.capture(["mcp", "add-json", "--scope", "user", name, json], account: account)
        guard code == 0 else { throw AccError.toolFailed("claude", "mcp add-json \(name) exited \(code)") }
    }

    public static func removeMCPServer(_ runner: Runner, _ name: String, from account: Account) throws {
        let (code, _) = try runner.capture(["mcp", "remove", "--scope", "user", name], account: account)
        guard code == 0 else { throw AccError.toolFailed("claude", "mcp remove \(name) exited \(code)") }
    }

    /// Claude Code names a project's folder after its path with every non-alphanumeric character as "-".
    public static func projectSlug(for cwd: String) -> String {
        String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    static func sessions(in cwd: String, account: Account, home: String) -> [Session] {
        let dir = account.folder(home: home) + "/projects/" + projectSlug(for: cwd)
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".jsonl") }.compactMap { name in
            let path = dir + "/" + name
            guard let date = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
            return Session(id: String(name.dropLast(6)), account: account, transcript: path, modified: date)
        }
    }

    /// The `limit` transcripts written most recently since `since`, newest first, each with the folder
    /// it ran in. One that can't be read is left out rather than replaced by an older one.
    static func recentConversations(_ account: Account, home: String, since: Date, limit: Int) -> [Sessions.Conversation] {
        let fm = FileManager.default
        let projects = URL(fileURLWithPath: account.folder(home: home) + "/projects")
        let folders: [URL] = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        let files: [URL] = folders.flatMap { folder -> [URL] in
            (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }
        var recent: [(url: URL, modified: Date)] = []
        for file in files where file.pathExtension == "jsonl" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified >= since { recent.append((file, modified)) }
        }
        recent.sort { $0.modified > $1.modified }
        return recent.prefix(limit).compactMap { conversation(in: $0.url) }
    }

    /// The conversation id and the folder it started in.
    static func conversation(in transcript: URL) -> Sessions.Conversation? {
        struct Line: Decodable { let cwd: String? }
        // Claude Code files a transcript under the folder the session started in, and `acc continue`
        // looks there. Later lines can record another folder after a `cd`, so the one whose slug
        // names the transcript's own folder is the right one.
        let filedUnder = transcript.deletingLastPathComponent().lastPathComponent
        let lines = CodexSupport.headLines(of: transcript, bytes: 64 * 1024) + CodexSupport.tailLines(of: transcript, bytes: 256 * 1024).reversed()
        guard let folder = lines.lazy.filter({ $0.contains(#""cwd""#) })
                .compactMap({ try? JSONDecoder().decode(Line.self, from: Data($0.utf8)).cwd })
                .first(where: { projectSlug(for: $0) == filedUnder })
        else { return nil }
        return Sessions.Conversation(id: transcript.deletingPathExtension().lastPathComponent, folder: folder)
    }

    /// Copies the transcript and its sidecar folder (subagent transcripts) into the same project folder of `account`.
    static func copy(_ session: Session, to account: Account, home: String) throws {
        let source = URL(fileURLWithPath: session.transcript)
        let targetDir = URL(fileURLWithPath: account.folder(home: home) + "/projects").appendingPathComponent(source.deletingLastPathComponent().lastPathComponent)
        try copyReplacing([source, source.deletingPathExtension()], into: targetDir)
    }
}

/// The JSON Claude Code pipes to a status line command (only the fields acc uses).
public struct StatusInput: Decodable, Sendable {
    public struct Model: Decodable, Sendable { public let display_name: String? }
    public struct Window: Decodable, Sendable {
        public let used_percentage: Double
        public let resets_at: Double
    }
    public struct RateLimits: Decodable, Sendable {
        public let five_hour: Window?
        public let seven_day: Window?
    }
    public struct Context: Decodable, Sendable { public let used_percentage: Double? }

    public let model: Model?
    public let rate_limits: RateLimits?
    public let context_window: Context?

    /// What to render when Claude Code sends nothing readable.
    public static let empty = StatusInput(model: nil, rate_limits: nil, context_window: nil)

    init(model: Model?, rate_limits: RateLimits?, context_window: Context?) {
        self.model = model
        self.rate_limits = rate_limits
        self.context_window = context_window
    }

    public func usage(at now: Date) -> Usage? {
        guard let limits = rate_limits else { return nil }
        let windows = [(300, limits.five_hour), (10_080, limits.seven_day)].compactMap { minutes, w in
            w.map { Usage.Window(minutes: minutes, usedPercentage: $0.used_percentage, resetsAt: Date(timeIntervalSince1970: $0.resets_at)) }
        }
        return windows.isEmpty ? nil : Usage(windows: windows, recordedAt: now)
    }
}

public enum StatusLine {
    /// "✳ CTO · 5h 82% · 7d 40% · Opus 5.5 · ctx 34%", plus a nudge toward the
    /// roomiest other account once this one is nearly out.
    public static func render(account: Account?, usage: Usage?, input: StatusInput, suggestion: Account?, now: Date = Date(), color: Bool = true) -> String {
        func paint(_ s: String, _ code: String) -> String { color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
        var parts = [paint("✳ \(account?.label ?? "unknown account")", "1")]
        for w in usage.map({ $0.isOutdated(at: now) ? [] : $0.windows }) ?? [] {
            let used = w.used(at: now)
            parts.append("\(w.label) " + paint("\(Int(used.rounded()))%", used >= 90 ? "31" : used >= 70 ? "33" : "32"))
        }
        if let model = input.model?.display_name { parts.append(model) }
        if let ctx = input.context_window?.used_percentage { parts.append("ctx \(Int(ctx.rounded()))%") }
        var line = parts.joined(separator: paint(" · ", "2"))
        if let usage, usage.load(at: now) >= 90, let suggestion {
            line += paint("  ⇢ acc continue \(suggestion.id)", "35")
        }
        return line
    }
}
