import AccCore
import Foundation

func fail(_ error: AccError) -> Never {
    FileHandle.standardError.write(Data("acc: \(error)\n".utf8))
    if case .usage = error { exit(2) }
    exit(1)
}

func say(_ line: String = "") { print(line) }
func warn(_ line: String) { FileHandle.standardError.write(Data("acc: \(line)\n".utf8)) }
func message(_ error: any Error) -> String { (error as? AccError)?.description ?? error.localizedDescription }

func json<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

func pad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
}

/// Every account's last reading, with accounts on one login holding its newest.
func readings(_ registry: Registry, logins: [String: Identity.Login]? = nil) -> [String: Usage] {
    registry.sharingReadings(usages.all(registry), logins: logins ?? ClaudeSupport.logins(in: registry))
}


func rows(_ registry: Registry, tool: Tool? = nil) -> [(Account, String)] {
    let shown = registry.ordered.filter { tool == nil || $0.tool == tool }
    // The login each folder holds now, which can differ from the email recorded when it was added.
    let identities = registry.accounts.reduce(into: [String: Identity]()) { $0[$1.id] = Identity.read($1) }
    let logins = identities.compactMapValues(\.login)
    let usage = readings(registry, logins: logins)
    let shared = registry.sharedLogins(logins)
    let email = { (a: Account) in identities[a.id]?.email ?? a.email ?? "" }
    let running = Dictionary(grouping: RunningSessions.scan(registry, logins: { logins }), by: \.accountID)
    let w = (id: shown.map(\.id.count).max() ?? 0, label: shown.map(\.label.count).max() ?? 0,
             email: shown.map { email($0).count }.max() ?? 0)
    return shown.map { a in
        let position = registry.ordered.firstIndex(of: a)! + 1
        let mark = registry.isCurrent(a) ? "●" : " "
        let line = "\(mark) \(position)  \(pad(a.tool.rawValue, 8))  \(pad(a.id, w.id))  \(pad(a.label, w.label))  \(pad(email(a), w.email))  \(UsageFormat.summary(usage[a.id], tool: a.tool))" + UsageFormat.age(usage[a.id])
            + (shared[a.id].map { "  · " + UsageFormat.sameLogin(as: $0) } ?? "") + runningNote(running[a.id] ?? [])
        return (a, line)
    }
}

/// "  · running in Rex ×2, T3 Code", or nothing.
func runningNote(_ sessions: [RunningSession]) -> String {
    sessions.isEmpty ? "" : "  · running in " + UsageFormat.running(RunningSessions.byApp(sessions))
}

func describe(_ a: Account) -> String {
    "\(a.tool.spec.name): \(a.id)  \(a.label)" + (a.email.map { "  (\($0))" } ?? "")
}
