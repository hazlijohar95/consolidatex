import Foundation

/// Who an account is logged in as, from the files its tool keeps: no tool run, no network.
public struct Identity: Equatable, Sendable {
    public let email: String?
    /// "Team", "Max", "Plus".
    public let plan: String?
    /// The Claude login, as a user id and an organization id. One person in two organizations has
    /// one user id, so a session that names its login (Claude desktop's do) needs both to find its account.
    public let login: Login?

    public struct Login: Hashable, Sendable {
        public let account: String
        public let organization: String?

        public init(account: String, organization: String?) {
            self.account = account
            self.organization = organization
        }
    }

    public init(email: String?, plan: String?, login: Login? = nil) {
        self.email = email
        self.plan = plan
        self.login = login
    }

    public static func read(_ account: Account, home: String = userHome()) -> Identity? {
        switch account.tool {
        case .claude: ClaudeSupport.identity(account, home: home)
        case .codex: CodexSupport.identity(home: account.folder(home: home))
        case .opencode: nil
        }
    }
}

extension Registry {
    /// The other accounts of the same tool logged in as each account. Folders on one login share one
    /// quota: switching between them gains nothing, and the one not in use stops updating.
    public func sharedLogins(_ logins: [String: Identity.Login]) -> [String: [Account]] {
        struct Key: Hashable { let tool: Tool; let login: Identity.Login }
        let groups = Dictionary(grouping: ordered.compactMap { a in logins[a.id].map { (key: Key(tool: a.tool, login: $0), account: a) } }, by: \.key)
            .values.map { $0.map(\.account) }.filter { $0.count > 1 }
        return groups.reduce(into: [:]) { shared, group in
            for account in group { shared[account.id] = group.filter { $0.id != account.id } }
        }
    }
}

extension Registry {
    /// The first account logged in as `login`. A login or an account that lacks its organization is
    /// matched by user id alone, when only one account has that user. Two different organizations never
    /// match: one person's team and personal plans are separate quotas.
    public func account(loggedInAs login: Identity.Login, _ logins: [String: Identity.Login]) -> Account? {
        let sameUser = ordered.filter { logins[$0.id]?.account == login.account }
        if let exact = sameUser.first(where: { logins[$0.id] == login }) { return exact }
        guard sameUser.count == 1, login.organization == nil || logins[sameUser[0].id]?.organization == nil else { return nil }
        return sameUser[0]
    }

    /// The account a transcript in `folder`'s account belongs to, from the login it names. One that names
    /// none (older versions of Claude Code) belongs to the folder. Nil for a login no account has.
    public func owner(of login: Identity.Login?, in folder: Account, _ logins: [String: Identity.Login]) -> Account? {
        guard let login, let own = logins[folder.id], own != login else { return folder }
        return account(loggedInAs: login, logins)
    }

    /// The account a Claude Code session belongs to, from its CLAUDE_CONFIG_DIR: the one on that folder,
    /// else the one with that folder's login. Apps such as Orca run Claude Code on folders of their own,
    /// logged in to the same accounts, and what those sessions use comes off the same quota.
    public func claudeAccount(configDir: String?, home: String = userHome()) -> Account? {
        if let account = account(for: .claude, configDir: configDir, home: home) { return account }
        guard let configDir, !configDir.isEmpty, let login = ClaudeSupport.login(configDir: configDir, home: home) else { return nil }
        return account(loggedInAs: login, ClaudeSupport.logins(in: self, home: home))
    }
}

extension Registry {
    /// `usage` with every account on a shared login holding that login's newest reading. They share one
    /// quota, and the one not in use stops updating, so its own reading says nothing about now.
    public func sharingReadings(_ usage: [String: Usage], logins: [String: Identity.Login], at now: Date = Date()) -> [String: Usage] {
        sharedLogins(logins).reduce(into: usage) { shared, entry in
            let group = Set([entry.key] + entry.value.map(\.id))
            let readings = ordered.filter { group.contains($0.id) }.compactMap { usage[$0.id] }
            if let first = readings.first { shared[entry.key] = readings.dropFirst().reduce(first) { $0.combined(with: $1, at: now) } }
        }
    }

    /// `id` and every account on its login: what a move away from `id` has to skip.
    public func sameLogin(as id: String, _ logins: [String: Identity.Login]) -> Set<String> {
        Set([id] + (sharedLogins(logins)[id] ?? []).map(\.id))
    }
}

extension UsageFormat {
    /// "same login as cto", "same login as cto, team".
    public static func sameLogin(as others: [Account]) -> String {
        "same login as " + others.map(\.id).joined(separator: ", ")
    }
}
