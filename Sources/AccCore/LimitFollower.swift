import Foundation

/// What the menu bar app does after each usage refresh: move new sessions off capped accounts and
/// back, warn before a limit, announce resets, and offer to move the conversation of an account that
/// ran out while in use. It decides; the app posts the notices and opens the terminals.
public struct LimitFollower: Equatable, Sendable {
    public enum Notice: Equatable, Sendable {
        /// New sessions of a tool moved. `returning` when they went back to the account the person picked.
        case switched(from: Account, to: Account, returning: Bool, until: Date?)
        /// The account will fill a shared limit within the lead time. `switchTo` is set when it's the
        /// tool's current account and another has room.
        case nearing(Account, Usage.Forecast, switchTo: Account?)
        /// The account came off its limit.
        case ready(Account, Usage?)
        /// The account ran out while in use. `continueOn` is where its conversation could go.
        case atLimit(Account, continueOn: Account?)
        /// The account ran out while in use, and its conversations move to `on` without asking.
        case continueRunning(Account, on: Account)
    }

    /// How long before a limit fills the warning comes.
    public static let warningLead: TimeInterval = 30 * 60

    /// The automatic moves still open, per tool, so each can be undone when its account resets.
    public var detours: [Tool: Detour]
    /// Near-limit warnings already posted, each until the window it warned about resets.
    public var warned: [String: Date]

    public init(detours: [Tool: Detour] = [:], warned: [String: Date] = [:]) {
        self.detours = detours
        self.warned = warned
    }

    /// `capped` and `ready` are the accounts that reached a limit or came off one since the previous
    /// refresh, and `active` those worked on lately. `use` makes an account its tool's current one and
    /// says whether that worked; a move it refuses changes nothing and announces nothing.
    public mutating func follow(
        _ registry: Registry, usage: [String: Usage], logins: [String: Identity.Login], active: Set<String>,
        capped: [String], ready: [String], autoSwitch: Bool, continueAutomatically: Bool, at now: Date,
        use: (Account) -> Bool
    ) -> [Notice] {
        var registry = registry
        var notices: [Notice] = []
        var returned: Set<String> = []
        if autoSwitch {
            for tool in registry.tools where registry.accounts(for: tool).count > 1 {
                guard let current = registry.current(for: tool) else { continue }
                // Someone picked by hand since the move, so it's theirs now.
                if let detour = detours[tool], detour.to != current.id { detours[tool] = nil }
                guard let pick = registry.autoPick(tool, usage, detour: detours[tool], at: now) else { continue }
                let returning = detours[tool]?.from == pick.id
                var moved = registry
                guard (try? moved.use(pick.id)) != nil, use(pick) else { continue }
                registry = moved
                detours[tool] = Detour.after(moving: current.id, to: pick.id, existing: detours[tool])
                if returning { returned.insert(pick.id) }
                notices.append(.switched(from: current, to: pick, returning: returning,
                                         until: usage[current.id]?.limitingWindow(at: now)?.resetsAt))
            }
        }

        warned = warned.filter { $0.value > now }
        for account in registry.accounts where active.contains(account.id) {
            guard let forecast = usage[account.id]?.capsWithin(Self.warningLead, at: now, active: true),
                  let resets = forecast.window.resetsAt else { continue }
            // Accounts on one login fill one quota, so it's announced once. Sources report one reset a
            // second or a fraction apart, so it's keyed to the nearest 10 minutes.
            let login = registry.sameLogin(as: account.id, logins)
            let key = "\(login.sorted()) \(forecast.window.label) \(Int((resets.timeIntervalSince1970 / 600).rounded()))"
            guard warned[key] == nil else { continue }
            warned[key] = resets
            let target = registry.isCurrent(account) ? registry.roomiest(account.tool, usage, excluding: login, at: now) : nil
            notices.append(.nearing(account, forecast, switchTo: target))
        }

        // Accounts on one login reset together, so each login is announced once, and not at all when
        // the move back already said so.
        var announced = returned.reduce(into: Set<String>()) { $0.formUnion(registry.sameLogin(as: $1, logins)) }
        for id in ready where !announced.contains(id) {
            announced.formUnion(registry.sameLogin(as: id, logins))
            if let account = registry.account(id: id) { notices.append(.ready(account, usage[id])) }
        }

        for id in capped {
            guard let account = registry.account(id: id), Sessions.supports(account.tool), active.contains(id) else { continue }
            let target = registry.roomiest(account.tool, usage, excluding: registry.sameLogin(as: id, logins), at: now)
            if continueAutomatically, let target {
                notices.append(.continueRunning(account, on: target))
            } else {
                notices.append(.atLimit(account, continueOn: target))
            }
        }
        return notices
    }
}
