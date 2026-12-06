import AccCore
import Foundation

func switchTo(_ ref: String, tool: Tool? = nil) throws {
    let chosen = try store.update { r in
        let account = try r.resolve(ref, tool: tool)
        try r.use(account.id)
        return account
    }
    say("\(chosen.tool.spec.command) → \(describe(chosen))")
}

/// Interactive pick. Returns the chosen account id, or nil if cancelled.
func pick(_ registry: Registry, tool: Tool?) throws -> String? {
    let lines = rows(registry, tool: tool).map { "\($0.0.id)\t\($0.1)" }
    guard !lines.isEmpty else { throw AccError.usage("no accounts yet (run: acc setup)") }
    guard let fzf = Runner.which("fzf") else {
        lines.forEach { say(String($0.split(separator: "\t", maxSplits: 1)[1])) }
        FileHandle.standardOutput.write(Data("account: ".utf8))
        guard let answer = readLine(), !answer.isEmpty else { return nil }
        return try registry.resolve(answer, tool: tool).id
    }
    let jumps = registry.ordered.prefix(9).enumerated()
        .filter { tool == nil || $1.tool == tool }
        .map { "\($0 + 1):become(echo \($1.id))" }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: fzf)
    process.arguments = [
        "--height=~\(lines.count + 4)", "--reverse", "--no-sort", "--delimiter=\t", "--with-nth=2..",
        "--prompt=account › ", "--header=new sessions of that tool, in every terminal, will use it",
        "--bind=\(jumps.joined(separator: ","))",
    ]
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.start()
    input.fileHandleForWriting.write(Data(lines.joined(separator: "\n").utf8))
    try input.fileHandleForWriting.close()
    let chosen = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    guard process.waitForExit() == 0 else { return nil }
    return chosen.split(separator: "\t").first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
}
