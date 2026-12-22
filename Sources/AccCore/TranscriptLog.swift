import Foundation

/// Where a Claude Code session ran, as its transcript records it: `entrypoint` names the kind of
/// program, and T3 Code's sessions run in its worktrees. A transcript can't tell one terminal from
/// another; the process table can, for sessions running now (`RunningSessions`).
public enum Origin: String, Codable, CaseIterable, Sendable {
    case terminal, t3Code, claudeDesktop, otherApp

    public var name: String {
        switch self {
        case .terminal: "Terminal"
        case .t3Code: "T3 Code"
        case .claudeDesktop: "Claude desktop"
        case .otherApp: "Other apps"
        }
    }

    public static func of(entrypoint: String?, cwd: String?) -> Origin {
        switch entrypoint {
        case "claude-desktop": .claudeDesktop
        case "cli": .terminal
        // T3 Code runs threads in its worktrees and names chats from a t3code-claude-title folder.
        default: (cwd ?? "").contains("/.t3/") || (cwd ?? "").contains("/t3code-claude-title") ? .t3Code : .otherApp
        }
    }
}

/// Recent work in one Claude Code folder, from its transcripts (projects/**/*.jsonl, subagents
/// included), which Claude Code appends to on every message and tool result. An app can keep several
/// logins' transcripts in one folder, so the work is split by the login each transcript names. A file is read in full
/// once, a megabyte at a time, then only for what was appended, so a refresh costs the new lines.
public actor TranscriptLog {
    public struct Activity: Equatable, Sendable {
        public var requests = 0
        /// The newest change to any transcript: when the account last did anything.
        public var lastWrite: Date?
        /// Output tokens by where they were spent.
        public var byOrigin: [Origin: Int] = [:]

        public init() {}

        public var outputTokens: Int { byOrigin.values.reduce(0, +) }

        /// Work the same account did in another folder.
        public mutating func add(_ other: Activity) {
            requests += other.requests
            lastWrite = [lastWrite, other.lastWrite].compactMap { $0 }.max()
            byOrigin.merge(other.byOrigin, uniquingKeysWith: +)
        }
    }

    /// The account work belongs to, from the login its transcript names, if any; nil to leave it out.
    public typealias Attribution = @Sendable (Identity.Login?) -> String?

    private struct Response {
        let at: Date
        let outputTokens: Int
        /// The login the transcript named last before this reply.
        let login: Identity.Login?
    }

    /// One transcript is one session, so where it ran is kept once per file.
    private struct FileState {
        var offset: UInt64 = 0
        var origin: Origin?
        var login: Identity.Login?
        var modified = Date.distantPast
        var responses: [String: Response] = [:]
    }

    private let projects: String
    private var files: [String: FileState] = [:]
    private var walkedAt = Date.distantPast

    public init(folder: String) {
        projects = folder + "/projects"
    }

    /// Finding new transcripts opens every folder under projects/, so it happens once a minute, or
    /// when `complete` asks; in between only the transcripts already known are checked.
    public func activity(at now: Date, over window: TimeInterval = 5 * 3600, complete: Bool = false, by account: Attribution) -> [String: Activity] {
        let cutoff = now - window
        var recent: [String: FileState] = [:]
        func found(_ modified: Date, _ path: () -> String) {
            guard modified > cutoff else { return }
            let file = path()
            var state = Self.readAppended(file, after: files[file] ?? FileState(), cutoff: cutoff)
            state.modified = modified
            recent[file] = state
        }
        if complete || now.timeIntervalSince(walkedAt) >= 60 {
            walkedAt = now
            Self.transcripts(in: projects, found)
        } else {
            for file in files.keys { if let modified = modificationDate(file) { found(modified) { file } } }
        }
        files = recent
        var activity: [String: Activity] = [:]
        for (file, state) in files {
            guard let id = account(state.login ?? sessionLogin(of: file)) else { continue }
            activity[id, default: Activity()].lastWrite = max(activity[id]?.lastWrite ?? state.modified, state.modified)
        }
        spending(after: cutoff, until: .distantFuture) { login, origin, tokens in
            guard let id = account(login) else { return }
            activity[id, default: Activity()].requests += 1
            activity[id, default: Activity()].byOrigin[origin, default: 0] += tokens
        }
        return activity
    }

    /// All the folder's work, whoever was logged in.
    func activity(at now: Date, complete: Bool = false) -> Activity {
        activity(at: now, complete: complete) { _ in "" }[""] ?? Activity()
    }

    /// Subagents' transcripts name no login. They're under a folder named for their session, beside its transcript.
    private func sessionLogin(of file: String) -> Identity.Login? {
        file.range(of: "/subagents/").flatMap { files[file[..<$0.lowerBound] + ".jsonl"]?.login }
    }

    /// Output tokens spent in `(since, until]` under the logins `included` accepts, by origin, from what `activity` last read. History
    /// stores these between samples, so a week's shares add up exactly.
    public func tokens(since: Date, until: Date, where included: @Sendable (Identity.Login?) -> Bool = { _ in true }) -> [Origin: Int] {
        var tokens: [Origin: Int] = [:]
        spending(after: since, until: until) { if included($0) { tokens[$1, default: 0] += $2 } }
        return tokens
    }

    /// Each reply in the span once, even when a resumed or forked session copied it into another
    /// transcript. Files go in path order, so a copied reply counts toward the same origin every time.
    private func spending(after since: Date, until: Date, _ add: (Identity.Login?, Origin, Int) -> Void) {
        var seen = Set<String>()
        for file in files.keys.sorted() {
            guard let state = files[file] else { continue }
            let session = sessionLogin(of: file)
            for (key, response) in state.responses where response.at > since && response.at <= until && seen.insert(key).inserted {
                add(response.login ?? session, state.origin ?? .otherApp, response.outputTokens)
            }
        }
    }

    /// Calls `visit` with the modification time of every .jsonl file under `directory`, and a way to
    /// get its path. The walk covers thousands of files, so it reads names straight from the
    /// directory, stats only transcripts, and makes a path only for a file that asks for it.
    static func transcripts(in directory: String, _ visit: (Date, () -> String) -> Void) {
        guard let dir = opendir(directory) else { return }
        defer { closedir(dir) }
        var folders: [String] = []
        while let entry = readdir(dir) {
            withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: tuple.pointee)) { cName in
                    let name = UnsafeRawBufferPointer(start: cName, count: strlen(cName))
                    let path = { directory + "/" + String(decoding: name, as: UTF8.self) }
                    let isTranscript = name.count > jsonl.count && name.suffix(jsonl.count).elementsEqual(jsonl)
                    var type = Int32(entry.pointee.d_type)
                    var info = stat()
                    // Some file systems don't say what an entry is. A link to a folder is never followed.
                    if type == DT_UNKNOWN {
                        guard fstatat(dirfd(dir), cName, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return }
                        type = info.st_mode & S_IFMT == S_IFDIR ? Int32(DT_DIR) : Int32(DT_REG)
                    }
                    if type == DT_DIR {
                        if !name.elementsEqual(dot), !name.elementsEqual(dotDot) { folders.append(path()) }
                    } else if isTranscript, fstatat(dirfd(dir), cName, &info, 0) == 0 {
                        visit(info.modified, path)
                    }
                }
            }
        }
        for folder in folders { transcripts(in: folder, visit) }
    }

    private static let dot = Array(".".utf8), dotDot = Array("..".utf8), jsonl = Array(".jsonl".utf8)

    /// A file shorter than what was read before has been rewritten, so it's read again from the start.
    /// What another account's conversation held when it was copied in is never read.
    private static func readAppended(_ path: String, after previous: FileState, cutoff: Date) -> FileState {
        let file = open(path, O_RDONLY)
        guard file >= 0 else { return previous }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0 else { return previous }
        let size = UInt64(info.st_size)
        var state = size < previous.offset ? FileState() : previous
        state.responses = state.responses.filter { $0.value.at > cutoff }
        state.offset = max(state.offset, CopiedBytes.count(in: file))
        guard size > state.offset else { return state }
        // Read a megabyte at a time into one buffer; a line longer than the buffer doubles it.
        var buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(min(size - state.offset, 1 << 20)), alignment: 1)
        defer { buffer.deallocate() }
        // The bytes before `filled` start a line that the last read didn't finish.
        var filled = 0
        // Stops at the size read above, so a file that keeps growing can't hold the read open.
        while state.offset + UInt64(filled) < size {
            if filled == buffer.count {
                let larger = UnsafeMutableRawBufferPointer.allocate(byteCount: buffer.count * 2, alignment: 1)
                larger.copyMemory(from: UnsafeRawBufferPointer(buffer))
                buffer.deallocate()
                buffer = larger
            }
            let base = buffer.baseAddress!
            let count = pread(file, base + filled, buffer.count - filled, off_t(state.offset) + off_t(filled))
            guard count > 0 else { break }
            let end = filled + count
            var start = 0, searchFrom = filled
            // On older systems JSONDecoder parses through Foundation objects that wait for release, and a
            // background task never drains them, so each read drains its own; otherwise a first read holds all of them.
            autoreleasepool {
                while let newline = memchr(base + searchFrom, Int32(UInt8(ascii: "\n")), end - searchFrom) {
                    let lineEnd = base.distance(to: newline)
                    read(UnsafeRawBufferPointer(rebasing: buffer[start..<lineEnd]), into: &state, cutoff: cutoff)
                    start = lineEnd + 1
                    searchFrom = start
                }
            }
            state.offset += UInt64(start)
            // A line still being written has no newline yet; the next refresh reads it.
            filled = end - start
            if start > 0 { memmove(base, base + start, filled) }
        }
        return state
    }

    /// Streaming writes a line per content block and the last carries the final count, so later lines win.
    private static func read(_ line: UnsafeRawBufferPointer, into state: inout FileState, cutoff: Date) {
        if let login = login(in: line) { state.login = login }
        guard contains(line, usageKey), contains(line, assistantValue) else { return }
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: line.baseAddress!), count: line.count, deallocator: .none)
        guard let entry = try? decoder.decode(Entry.self, from: data), entry.type == "assistant",
              let at = Date(iso8601: entry.timestamp), at > cutoff
        else { return }
        if state.origin == nil, let place = try? decoder.decode(Place.self, from: data) {
            state.origin = .of(entrypoint: place.entrypoint, cwd: place.cwd)
        }
        state.responses["\(entry.message.id ?? "")|\(entry.requestId ?? "")"] = Response(at: at, outputTokens: entry.message.usage.output_tokens ?? 0, login: state.login)
    }

    /// The login a `session-owner` line names. Claude Code writes one before each turn. Its type comes
    /// first, so text elsewhere that quotes one isn't taken for it.
    static func login(in line: UnsafeRawBufferPointer) -> Identity.Login? {
        struct Owner: Decodable { let accountUuid: String; let organizationUuid: String? }
        guard line.starts(with: ownerStart), let owner = try? decoder.decode(Owner.self, from: Data(line)) else { return nil }
        return Identity.Login(account: owner.accountUuid, organization: owner.organizationUuid)
    }

    private static let ownerStart = Array(#"{"type":"session-owner""#.utf8)

    private static func contains(_ line: UnsafeRawBufferPointer, _ text: StaticString) -> Bool {
        guard let base = line.baseAddress else { return false }
        return memmem(base, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
    }

    private static let decoder = JSONDecoder()
    /// Checked on the raw bytes first, so only assistant replies pay for a JSON parse.
    private static let usageKey: StaticString = #""usage""#
    private static let assistantValue: StaticString = #""assistant""#

    private struct Entry: Decodable {
        struct Message: Decodable {
            struct Usage: Decodable { let output_tokens: Int? }
            let id: String?
            let usage: Usage
        }
        let type: String
        let timestamp: String
        let requestId: String?
        let message: Message
    }

    /// Read from a file's first reply only.
    private struct Place: Decodable {
        let entrypoint: String?
        let cwd: String?
    }
}
