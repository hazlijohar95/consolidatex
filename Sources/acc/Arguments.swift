import AccCore
import Foundation

func tool(named name: String) -> Tool? { Tool.allCases.first { $0.rawValue == name || $0.spec.command == name } }

/// Pulls `--name value` out of args.
func option(_ name: String, in args: inout [String]) throws -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { throw AccError.usage("\(name) needs a value") }
    let value = args[i + 1]
    args.removeSubrange(i...i + 1)
    return value
}

func flag(_ name: String, in args: inout [String]) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
