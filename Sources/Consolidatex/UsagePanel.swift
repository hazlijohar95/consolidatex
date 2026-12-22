import AccCore
import AppKit
import SwiftUI

/// ✳︎ and the shortest shared window of the account being worked on, else of the first tool's current account.
struct MenuBarLabel: View {
    @ObservedObject var model: Model
    /// Its own clock: a window that resets drops to 0% by the time alone, and nothing is published
    /// then. A TimelineView doesn't tick in a menu bar label.
    @State private var now = Date()
    private static let minutes = Timer.publish(every: 60, tolerance: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        let account = model.accountInUse(at: now) ?? model.registry.flatMap { r in r.tools.first.flatMap(r.current(for:)) }
        Group {
            switch model.state {
            case .failed: Text("✳︎ ⚠︎")
            case .loaded:
                if let window = account.flatMap({ model.monitor.readings[$0.id].flatMap { $0.isOutdated(at: now) ? nil : $0.sharedWindows.first ?? $0.windows.first } }) {
                    Text("✳︎ \(Int(window.used(at: now).rounded()))%")
                } else {
                    Text("✳︎")
                }
            }
        }
        .onReceive(Self.minutes) { now = $0 }
    }
}

/// The menu bar panel: every account's usage at a glance; clicking one offers to make it the pick.
struct UsagePanel: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow
    /// The one row asking to switch or being renamed, if any.
    @State private var focus: RowFocus?

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
                if model.offerTerminal { terminalOffer.padding(.horizontal, 12).padding(.vertical, 6) }
                content(at: context.date)
                if let error = model.lastError {
                    Text(error).problem().padding(.horizontal, 14).padding(.top, 6)
                }
                Rectangle().fill(Theme.borderMuted).frame(height: 1).padding(.top, 8)
                footer.padding(.horizontal, 8).padding(.vertical, 6)
            }
        }
        .frame(width: 360)
        .background(Theme.background)
        .onAppear {
            focus = nil
            model.monitor.refresh()
            model.refreshTerminals()
            // A Terminal login finishes outside the app, so opening the panel is when to look.
            if model.logins.values.contains(where: { if case .inTerminal = $0 { true } else { false } }) { model.checkHealth() }
        }
        .onDisappear { model.dismissError() }
    }

    /// Asked the first time someone picks an account, since it's then that the terminal not following matters.
    private var terminalOffer: some View {
        let file = model.shell.map { abbreviatingHome($0.hook().file) } ?? "your shell's startup file"
        return VStack(alignment: .leading, spacing: 6) {
            Text("Make your terminal follow this pick?").font(Theme.title).foregroundStyle(Theme.text)
            Text("New claude, codex and opencode sessions start on the account you pick once Consolidatex adds one line to \(file). It also turns on Claude Code's status line, which shows each session's account and usage.")
                .font(Theme.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                Button("Add the Line") { model.connectTerminal() }.buttonStyle(PrimaryButtonStyle())
                Button("Not Now") { model.declineTerminal() }.buttonStyle(GhostButtonStyle())
            }
        }
        .padding(10)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.border))
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("✳︎").foregroundStyle(Theme.claude)
            Text("Consolidatex").font(Theme.title).foregroundStyle(Theme.text)
            Spacer()
            Button { model.monitor.refresh(force: true) } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.faint)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                    .rotationEffect(.degrees(model.monitor.spinning ? 360 : 0))
                    .animation(model.monitor.spinning ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default,
                               value: model.monitor.spinning)
            }
            .buttonStyle(.plain)
            .help("Refresh now")
        }
    }

    @ViewBuilder
    private func content(at now: Date) -> some View {
        switch model.state {
        case .loaded(let registry) where registry.accounts.isEmpty:
            Notice(title: "No accounts yet", detail: "Run acc setup in a terminal, or add one in Manage.")
        case .loaded(let registry):
            ForEach(registry.tools, id: \.self) { tool in
                ToolSection(model: model, registry: registry, tool: tool, now: now, focus: $focus)
            }
        case .failed(let message):
            Notice(title: "The account registry has a problem", detail: "\(message)\nRun acc doctor in a terminal.")
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Manage…") {
                openWindow(id: "accounts")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(GhostButtonStyle())
            .keyboardShortcut(",")
            Spacer()
            Menu {
                Button("Quick Switch…  ⌥⌘A") { model.showQuickSwitcher() }
                Button("Last 7 Days…") {
                    openWindow(id: "report")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Divider()
                Toggle("Switch Automatically at a Limit", isOn: $model.autoSwitch)
                Toggle("Continue Conversations Automatically at a Limit", isOn: $model.continueAutomatically)
                Toggle("Live Claude Usage from Anthropic", isOn: Binding(get: { model.monitor.liveClaude }, set: { model.monitor.liveClaude = $0 }))
                Toggle("Open at Login", isOn: Binding(get: { model.opensAtLogin }, set: { _ in model.toggleOpenAtLogin() }))
                if model.terminals.count > 1 {
                    Picker("Open Conversations In", selection: $model.terminal) {
                        ForEach(model.terminals) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                Divider()
                Button("Use the Accounts with the Most Room") { model.useRoomiest() }
                Divider()
                if model.updater.isAvailable {
                    Button("Check for Updates…") { model.updater.check() }
                }
                Button("Quit Consolidatex") { NSApplication.shared.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(Theme.faint)
            .padding(.horizontal, 6)
            .help("Live Claude usage asks Anthropic for each Claude account's limits every 5 minutes, using its own Claude Code login. Off, usage comes only from status lines.")
        }
    }
}

/// A row's moment of interaction. Clicking opens it: what runs on the account now, where its
/// tokens went, and, for an account that isn't the pick, the switch, which asks first because it
/// changes every terminal's next session. Renaming edits the name in place.
struct RowFocus: Equatable {
    enum Mode { case open, renaming }
    let id: String
    let mode: Mode
}

/// Everything a row can ask for, built per account by its section.
private struct RowActions {
    /// Opens or closes the row.
    let toggle: () -> Void
    let open: () -> Void
    /// Makes the account the pick; nil when it already is.
    let switchHere: (() -> Void)?
    let rename: () -> Void
    let commitName: (String) -> Void
    let dismiss: () -> Void
    let logIn: () -> Void
    let reveal: () -> Void
    /// Offered on an account at its limit with a session running: the target's name, the installed
    /// terminals with the picked one first, and the move, which also makes its terminal the pick.
    let continueElsewhere: (target: String, terminals: [TerminalApp], run: (TerminalApp) -> Void)?
    /// Offered on a Claude account with no reading: turns on live usage.
    let checkLive: (() -> Void)?
}

/// One tool's accounts, under a header that counts how many have room.
private struct ToolSection: View {
    @ObservedObject var model: Model
    let registry: Registry
    let tool: Tool
    let now: Date
    @Binding var focus: RowFocus?

    var body: some View {
        let accounts = registry.accounts(for: tool)
        let readings = model.monitor.readings
        let shared = registry.sharedLogins(model.monitor.logins)
        // An account whose limits reset since its last reading isn't known to have room.
        let known = readings.filter { !$0.value.isOutdated(at: now) }
        let ready = accounts.filter { known[$0.id].map { !$0.isCapped(at: now) } ?? false }.count
        let next = registry.roomiest(tool, readings, at: now)
        // With one account there's nothing to pick, so "Next session" and "Most tokens left" would only be noise.
        let choosing = accounts.count > 1
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(tool.spec.name).font(Theme.sans(12, .medium)).foregroundStyle(Theme.muted)
                Text("\(accounts.count)").font(Theme.figure).foregroundStyle(Theme.faint)
                Spacer()
                if accounts.contains(where: { readings[$0.id] != nil }) {
                    HStack(spacing: 5) {
                        Circle().fill(ready > 0 ? Theme.good : Theme.bad).frame(width: 6, height: 6)
                        Text("\(ready) of \(accounts.count) ready").font(Theme.figure).foregroundStyle(Theme.faint)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 4)
            ForEach(accounts) { account in
                UsageRow(account: account, usage: readings[account.id], identity: model.monitor.identities[account.id],
                         activity: model.monitor.activity[account.id], now: now,
                         isPicked: choosing && registry.isCurrent(account),
                         isNext: choosing && next?.id == account.id && known[account.id] != nil,
                         isActive: model.monitor.isActive(account, at: now),
                         miss: model.monitor.misses[account.id]?.reason,
                         sharesLogin: shared[account.id] ?? [],
                         login: model.logins[account.id],
                         running: model.monitor.running[account.id] ?? [],
                         mode: focus?.id == account.id ? focus?.mode : nil,
                         actions: actions(for: account))
            }
        }
        .padding(.horizontal, 6)
    }

    /// Where a conversation could move when `account` is at its limit and in use.
    private func continueTarget(for account: Account) -> Account? {
        guard Sessions.supports(account.tool), model.monitor.readings[account.id]?.isCapped(at: now) == true,
              model.monitor.isActive(account, at: now)
        else { return nil }
        return registry.roomiest(account.tool, model.monitor.readings, excluding: registry.sameLogin(as: account.id, model.monitor.logins), at: now)
    }

    private func actions(for account: Account) -> RowActions {
        func set(_ next: RowFocus?) { withAnimation(.easeOut(duration: 0.15)) { focus = next } }
        let picked = registry.isCurrent(account)
        return RowActions(
            toggle: { set(focus == RowFocus(id: account.id, mode: .open) ? nil : RowFocus(id: account.id, mode: .open)) },
            open: { set(RowFocus(id: account.id, mode: .open)) },
            switchHere: picked ? nil : {
                model.use(account)
                set(nil)
            },
            rename: { set(RowFocus(id: account.id, mode: .renaming)) },
            commitName: { name in
                let name = name.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, name != account.label { model.rename(account, to: name) }
                set(nil)
            },
            dismiss: { set(nil) },
            logIn: { model.logIn(account) },
            reveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: account.folder())]) },
            continueElsewhere: continueTarget(for: account).map { target in
                let others = model.terminals.filter { $0 != model.terminal }
                return (target.label, [model.terminal] + others, { app in
                    model.terminal = app
                    model.continueElsewhere(account)
                })
            },
            checkLive: account.tool == .claude && !model.monitor.liveClaude ? { model.monitor.liveClaude = true } : nil)
    }
}

private struct UsageRow: View {
    let account: Account
    let usage: Usage?
    let identity: Identity?
    let activity: TranscriptLog.Activity?
    let now: Date
    /// New sessions of its tool start here.
    let isPicked: Bool
    let isNext: Bool
    let isActive: Bool
    let miss: LiveUsage.Miss.Reason?
    /// Other accounts logged in as this one, so sharing its quota.
    let sharesLogin: [Account]
    let login: Model.Login?
    let running: [AppCount]
    let mode: RowFocus.Mode?
    let actions: RowActions
    @State private var hovering = false
    @State private var draft = ""
    /// Set once Return or Esc has decided, so the focus loss that follows doesn't save again.
    @State private var editDone = false
    @FocusState private var nameFocused: Bool

    /// The shortest shared window: the one a working session runs into first.
    private var headline: Usage.Window? { usage.flatMap { $0.sharedWindows.first ?? $0.windows.first } }
    /// Its limits reset since the last reading, so its use now is unknown and shows as "—".
    private var isOutdated: Bool { usage?.isOutdated(at: now) ?? false }
    private var isCapped: Bool { usage?.isCapped(at: now) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if mode == .renaming {
                summary
            } else {
                Button(action: actions.toggle) { summary }
                    .buttonStyle(.plain)
            }
            if mode == .open {
                details.transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background { surface }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(help)
        .contextMenu {
            Button("Use for Next Session…", action: actions.open).disabled(actions.switchHere == nil)
            Button("Rename…", action: actions.rename)
            Divider()
            Button("Log In Again", action: actions.logIn)
            Button("Show in Finder", action: actions.reveal)
        }
    }

    /// Raised with a hairline when picked or open, with opencode's accent line down the picked one.
    @ViewBuilder
    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radius)
        if isPicked || mode != nil {
            shape.fill(Theme.raised)
                .overlay(shape.strokeBorder(Theme.borderMuted))
                .overlay(alignment: .leading) {
                    if isPicked {
                        Capsule().fill(Theme.accent).frame(width: 2).padding(.vertical, 8)
                    }
                }
        } else {
            shape.fill(hovering ? Theme.hover : .clear)
        }
    }

    /// What runs on the account now, where its tokens went, and the switch.
    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            fact("Running now") {
                if running.isEmpty {
                    Text("nothing").foregroundStyle(Theme.faint)
                } else {
                    HStack(spacing: 10) {
                        ForEach(running, id: \.launcher) { app in
                            HStack(spacing: 4) {
                                LauncherIcon(launcher: app.launcher)
                                Text(app.count > 1 ? "\(app.launcher.name) · \(app.count) sessions" : app.launcher.name)
                            }
                        }
                    }
                }
            }
            if let split = tokenSplit {
                fact("Last 5 hours") { Text(split) }
            }
            if let switchHere = actions.switchHere {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Start new \(account.tool.spec.name) sessions on \(account.label)?")
                        .font(Theme.sans(12, .medium)).foregroundStyle(Theme.text)
                    Text("Applies the next time you run \(account.tool.spec.command), in any terminal. Sessions already running keep their account.")
                        .font(Theme.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Button("Switch", action: switchHere)
                            .buttonStyle(PrimaryButtonStyle())
                            .keyboardShortcut(.defaultAction)
                        Button("Cancel", action: actions.dismiss)
                            .buttonStyle(GhostButtonStyle())
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(.top, 2)
            } else {
                // The picked account has no switch, and so no Cancel button; Esc still closes the row.
                Button("", action: actions.dismiss).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 9)
    }

    private func fact<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(Theme.faint).frame(width: 78, alignment: .leading)
            content().foregroundStyle(Theme.muted)
        }
        .font(Theme.caption)
    }

    /// "T3 Code 68% · Terminal 22% · Claude desktop 10% of 1.9M output tokens", from the transcripts.
    private var tokenSplit: String? {
        guard let activity, let shares = UsageFormat.shares(activity.byOrigin) else { return nil }
        return shares + " of \(UsageFormat.tokens(activity.outputTokens)) output tokens"
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 5) {
            titleLine
            if mode == .renaming {
                Text("Return saves · Esc cancels").font(Theme.caption).foregroundStyle(Theme.faint)
            } else {
                detailLine
            }
            if let headline { Meter(percent: isCapped ? 100 : headline.used(at: now)) }
            if let forecast = usage?.forecast(at: now, active: isActive) {
                (Text("\(forecast.window.label) fills ") + Text(Format.capTime(forecast.capsAt, from: now)).foregroundColor(Theme.warn) + Text(" at this pace"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.faint)
                    .help("Projected from average use since the window opened")
            }
            loginStatus
            if let move = actions.continueElsewhere, let picked = move.terminals.first {
                HStack(spacing: 1) {
                    Button("Continue on \(move.target) in \(picked.name)") { move.run(picked) }
                        .buttonStyle(PrimaryButtonStyle())
                        .help("Moves the latest conversation to \(move.target) and resumes it there, in \(picked.name)")
                    if move.terminals.count > 1 {
                        Menu {
                            ForEach(move.terminals.dropFirst()) { app in
                                Button("Continue in \(app.name)") { move.run(app) }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .foregroundStyle(Theme.onContrast)
                        .frame(width: 24, height: 24)
                        .background(Theme.contrast, in: RoundedRectangle(cornerRadius: 5))
                        .help("Continue in another terminal, which then opens from now on")
                    }
                }
                .padding(.top, 2)
            }
            missNote
            if !sharesLogin.isEmpty {
                Button(action: actions.logIn) {
                    (Text("Same login as " + sharesLogin.map(\.label).joined(separator: ", ") + " · one quota · ")
                        + Text("Log In Again").foregroundColor(Theme.accent))
                        .font(Theme.caption).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .help("These folders are logged in to the same Claude account, so they share its limits. Log this one in with another account to get a second quota.")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var missNote: some View {
        switch miss {
        case .failed(let reason):
            Text(reason).problem()
        case .tokenExpired:
            Text(usage.map { "Usage as of \($0.recordedAt.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())) · updates when this account is next used" }
                 ?? "Updates when this account is next used")
                .font(Theme.caption).foregroundStyle(Theme.faint).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .help("The access token expired. Claude Code renews it the next time this account is used.")
        case nil:
            // Every 15-second refresh rereads the files, so a reading this old means nothing new was recorded.
            if let usage, now.timeIntervalSince(usage.lastRead) >= 900 {
                Text("Read \(UsageFormat.span(now.timeIntervalSince(usage.lastRead))) ago")
                    .font(Theme.caption).foregroundStyle(Theme.faint)
            }
        }
    }

    @ViewBuilder
    private var loginStatus: some View {
        switch login {
        case .waiting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Finish logging in in your browser").font(Theme.caption).foregroundStyle(Theme.muted)
            }
        case .inTerminal(let app):
            Text("Finish logging in in the \(app) window").font(Theme.caption).foregroundStyle(Theme.muted)
        case .failed(let reason):
            Text("Login didn't finish: \(reason)").problem()
        case nil:
            EmptyView()
        }
    }

    private var help: String {
        let action = isPicked ? "New \(account.tool.spec.name) sessions start on this account"
                              : "Click to start new \(account.tool.spec.name) sessions on \(account.label)"
        let more = "Right-click to rename, log in again or show its folder"
        guard let activity else { return "\(action)\n\(more)" }
        return "\(UsageFormat.tokens(activity.outputTokens)) output tokens · \(activity.requests) requests in the last 5h\n\(action)\n\(more)"
    }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if mode == .renaming {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                    .focused($nameFocused)
                    .onSubmit {
                        editDone = true
                        actions.commitName(draft)
                    }
                    .onExitCommand {
                        editDone = true
                        actions.dismiss()
                    }
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.accent.opacity(0.7), lineWidth: 1))
                    .padding(.horizontal, -5)
                    .onAppear {
                        draft = account.label
                        editDone = false
                        nameFocused = true
                    }
                    // Clicking elsewhere keeps what was typed, as in Finder.
                    .onChange(of: nameFocused) { focused in
                        guard !focused, !editDone else { return }
                        editDone = true
                        actions.commitName(draft)
                    }
            } else {
                // The name gives way before the badges do.
                Text(account.label).font(Theme.title).foregroundStyle(Theme.text).lineLimit(1).layoutPriority(-1)
            }
            if let plan = identity?.plan {
                Text(plan).font(Theme.caption).foregroundStyle(Theme.faint).fixedSize()
            }
            if !running.isEmpty {
                RunningApps(apps: running)
            }
            if isPicked {
                Tag(text: "Next session", tint: Theme.accent)
                    .help("The next \(account.tool.spec.command) you start, in any terminal, runs on this account")
            } else if isNext {
                Tag(text: "Most left", tint: Theme.good)
                    .help("The account with the most left on the limits all its models share")
            }
            Spacer()
            let used = isOutdated ? nil : headline.map { $0.used(at: now) }
            Text(isCapped ? "Capped" : used.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(Theme.sans(12, .medium).monospacedDigit())
                .foregroundStyle(isCapped ? Theme.bad : used.map { Theme.level($0, neutral: Theme.muted) } ?? Theme.faint)
        }
    }

    /// Who it is, the other windows, and when the headline window resets.
    private var detailLine: some View {
        HStack(spacing: 8) {
            // Masked at rest so the panel is safe to screen-share; hovering the row reveals it.
            Text((identity?.email ?? account.email).map { hovering ? $0 : Format.masked($0) } ?? account.id)
                .font(Theme.caption)
                .foregroundStyle(hovering ? Theme.muted : Theme.faint)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if usage == nil, let checkLive = actions.checkLive {
                Button("Check with Anthropic", action: checkLive)
                    .buttonStyle(.plain).font(Theme.caption).foregroundStyle(Theme.accent)
                    .help("Turns on live Claude usage: every 5 minutes, each Claude account's login asks Anthropic for its limits")
            } else if usage == nil {
                Text(UsageFormat.empty(tool: account.tool)).font(Theme.caption).foregroundStyle(Theme.faint)
            }
            ForEach(usage?.windows.dropFirst().map { $0 } ?? [], id: \.label) { window in
                let used = window.used(at: now)
                (Text(window.label).foregroundColor(Theme.faint) + Text(isOutdated ? " —" : " \(Int(used.rounded()))%"))
                    .font(Theme.figure)
                    .foregroundStyle(Theme.level(used, neutral: Theme.muted))
                    .help(window.resetsAt.map { "\(window.label) resets \($0.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" } ?? window.label)
            }
            if let headline, let resetsAt = headline.resetsAt, resetsAt > now, headline.used(at: now) > 0 {
                (Text("↻ ") + Text(timerInterval: now...resetsAt, countsDown: true))
                    .font(Theme.figure)
                    .foregroundStyle(Theme.faint)
                    .help("\(headline.label) resets \(resetsAt.formatted(date: .omitted, time: .shortened))")
            }
        }
    }
}

/// The apps running sessions on an account, as icons with a count, so who uses which
/// subscription shows without a click.
private struct RunningApps: View {
    let apps: [AppCount]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(apps.prefix(3), id: \.launcher) { app in
                HStack(spacing: 1) {
                    LauncherIcon(launcher: app.launcher)
                    if app.count > 1 { Text("\(app.count)").font(Theme.sans(9, .semibold)).foregroundStyle(Theme.faint) }
                }
            }
        }
        .fixedSize()
        .help("Running now: " + UsageFormat.running(apps))
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
    }
}

private struct LauncherIcon: View {
    let launcher: Launcher

    var body: some View {
        if let bundle = launcher.bundle {
            Image(nsImage: AppIcons.icon(for: bundle)).resizable().frame(width: 14, height: 14)
        } else {
            Image(systemName: "gearshape").font(.system(size: 10)).foregroundStyle(Theme.faint).frame(width: 14, height: 14)
        }
    }
}

/// A quiet label for a state the account is in, tinted by what it means.
private struct Tag: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(Theme.sans(10.5, .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .fixedSize()
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// A thin bar for the share of a limit used, neutral until `Theme.level` says otherwise.
private struct Meter: View {
    let percent: Double

    var body: some View {
        Capsule().fill(Theme.borderMuted)
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(Theme.level(percent))
                        .frame(width: geo.size.width * min(percent, 100) / 100)
                }
            }
            .animation(.easeOut(duration: 0.3), value: percent)
    }
}

private struct Notice: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.title).foregroundStyle(Theme.text)
            Text(detail).font(Theme.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

enum Format {
    /// Hide the mailbox, keep the domain: "name@cynco.io" → "••••@cynco.io".
    static func masked(_ email: String) -> String {
        email.firstIndex(of: "@").map { "••••" + email[$0...] } ?? "••••"
    }

    /// "in ~1h 20m" when it's today's problem, "~Thu 14:00" when it's days out.
    static func capTime(_ date: Date, from now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 12 * 3600 else {
            let rounded = max(60, (seconds / 60).rounded() * 60)
            return "in ~" + Duration.seconds(rounded).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
        }
        return "~" + date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

extension Text {
    /// Something on this account needs attention.
    func problem() -> some View {
        font(Theme.caption).foregroundStyle(Theme.bad).lineLimit(2)
    }
}
