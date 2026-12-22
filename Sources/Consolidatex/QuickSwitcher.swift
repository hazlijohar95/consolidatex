import AccCore
import SwiftUI

/// The ⌥⌘A window: the accounts of every tool with a choice, arrow keys to move, Return to switch.
struct QuickSwitchView: View {
    @ObservedObject var model: Model
    let close: () -> Void
    @State private var selection: String?
    @FocusState private var listFocused: Bool

    private var accounts: [Account] {
        guard let registry = model.registry else { return [] }
        return registry.ordered.filter { registry.accounts(for: $0.tool).count > 1 }
    }

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 8) {
            Text("Start new sessions on…").font(Theme.title).foregroundStyle(Theme.text)
            if accounts.isEmpty {
                Text("No tool has more than one account yet.").font(Theme.caption).foregroundStyle(Theme.muted)
            } else {
                List(selection: $selection) {
                    ForEach(accounts) { account in row(account, now: now).tag(account.id) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .focused($listFocused)
                .frame(height: min(CGFloat(accounts.count) * 30 + 8, 330))
            }
            Text("↑↓ choose · Return switches · Esc closes").font(Theme.caption).foregroundStyle(Theme.faint)
            // Return and Esc, with no visible buttons.
            Button("", action: switchToSelection).keyboardShortcut(.defaultAction).opacity(0).frame(width: 0, height: 0)
            Button("", action: close).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
        }
        .padding(14)
        .frame(width: 420)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
        .onAppear {
            selection = initialSelection(at: now)
            listFocused = true
        }
    }

    private func row(_ account: Account, now: Date) -> some View {
        let usage = model.monitor.readings[account.id]
        // The fullest shared window, which is what "most tokens left" ranks by.
        let used = usage.flatMap { $0.isOutdated(at: now) ? nil : $0.load(at: now) }
        let capped = usage?.isCapped(at: now) ?? false
        return HStack(spacing: 8) {
            Text(account.tool.spec.name).font(Theme.caption).foregroundStyle(Theme.faint).frame(width: 76, alignment: .leading)
            Text(account.label).font(Theme.sans(13)).foregroundStyle(Theme.text).lineLimit(1)
            if model.registry?.isCurrent(account) == true {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).help("Next session")
            }
            Spacer()
            Text(capped ? "Capped" : used.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(Theme.sans(12, .medium).monospacedDigit())
                .foregroundStyle(capped ? Theme.bad : used.map { Theme.level($0, neutral: Theme.muted) } ?? Theme.faint)
        }
    }

    /// The account with the most left, in the first tool that has a choice: what you most likely want next.
    private func initialSelection(at now: Date) -> String? {
        guard let registry = model.registry, let tool = accounts.first?.tool else { return nil }
        return (registry.roomiest(tool, model.monitor.readings, excluding: Set([registry.current(for: tool)?.id].compactMap { $0 }), at: now) ?? accounts.first)?.id
    }

    private func switchToSelection() {
        guard let id = selection, let account = model.registry?.account(id: id) else { return }
        if model.registry?.isCurrent(account) == false { model.use(account) }
        close()
    }
}
