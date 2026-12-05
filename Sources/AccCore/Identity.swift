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
