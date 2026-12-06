import Foundation
import Testing
@testable import AccCore

@Suite struct FollowingLimits {
    private func account(_ id: String) -> Account { sample.account(id: id)! }

    private func follow(
        _ follower: inout LimitFollower, _ registry: Registry = sample, usage: [String: Usage],
        logins: [String: Identity.Login] = [:], active: Set<String> = [], capped: [String] = [], ready: [String] = [],
        autoSwitch: Bool = true, continueAutomatically: Bool = false, at now: Date = t0, refuse: Bool = false
    ) -> [LimitFollower.Notice] {
        follower.follow(registry, usage: usage, logins: logins, active: active, capped: capped, ready: ready,
                        autoSwitch: autoSwitch, continueAutomatically: continueAutomatically, at: now) { _ in !refuse }
    }

    @Test func movesNewSessionsOffACappedPickAndRemembersTheWayBack() {
        var follower = LimitFollower()
        let usage = ["cto": usage(100), "personal": usage(10), "team": usage(60)]
        let notices = follow(&follower, usage: usage)
        #expect(notices == [.switched(from: account("cto"), to: account("personal"), returning: false, until: t0 + 3600)])
        #expect(follower.detours == [.claude: Detour(from: "cto", to: "personal")])
    }

    @Test func aMoveTheStoreRefusesChangesNothing() {
        var follower = LimitFollower()
        let notices = follow(&follower, usage: ["cto": usage(100), "personal": usage(10)], refuse: true)
        #expect(notices.isEmpty)
        #expect(follower.detours.isEmpty)
    }

    @Test func movingBackSaysTheResetSoTheLoginIsNotAnnouncedTwice() throws {
        var registry = sample
        try registry.use("personal")
        let logins = ["cto": Identity.Login(account: "u", organization: "o"), "team": Identity.Login(account: "u", organization: "o")]
        var follower = LimitFollower(detours: [.claude: Detour(from: "cto", to: "personal")])
        let notices = follow(&follower, registry, usage: ["cto": usage(20), "personal": usage(10), "team": usage(20)],
                             logins: logins, ready: ["cto", "team"])
        #expect(notices == [.switched(from: account("personal"), to: account("cto"), returning: true, until: t0 + 3600)])
        #expect(follower.detours.isEmpty)
    }

    @Test func oneLoginComingOffItsLimitIsAnnouncedOnce() {
        let logins = ["cto": Identity.Login(account: "u", organization: "o"), "team": Identity.Login(account: "u", organization: "o")]
        var follower = LimitFollower()
        let notices = follow(&follower, usage: ["cto": usage(20), "team": usage(20)], logins: logins,
                             ready: ["cto", "team", "personal"], autoSwitch: false)
        #expect(notices == [.ready(account("cto"), usage(20)), .ready(account("personal"), nil)])
    }

    @Test func aPickByHandSinceTheMoveDropsTheDetour() throws {
        var registry = sample
        try registry.use("team")
        var follower = LimitFollower(detours: [.claude: Detour(from: "cto", to: "personal")])
        #expect(follow(&follower, registry, usage: ["cto": usage(20), "team": usage(10)]).isEmpty)
        #expect(follower.detours.isEmpty)
    }

    // 95% of a 5-hour window that resets in an hour fills in about 13 minutes at its pace.
    @Test func warnsOncePerLoginAndWindowUntilTheWindowResets() {
        var follower = LimitFollower()
        let usage = ["cto": usage(95), "personal": usage(10)]
        let first = follow(&follower, usage: usage, active: ["cto"], autoSwitch: false)
        guard case let .nearing(warnedAccount, forecast, target) = first.first, first.count == 1 else {
            Issue.record("expected one warning, got \(first)")
            return
        }
        #expect(warnedAccount == account("cto"))
        #expect(forecast.window.label == "5h")
        #expect(target == account("personal"))
        #expect(follow(&follower, usage: usage, active: ["cto"], autoSwitch: false, at: t0 + 60).isEmpty)
        // The warning is kept only until the window it was about resets.
        _ = follow(&follower, usage: [:], autoSwitch: false, at: t0 + 3601)
        #expect(follower.warned.isEmpty)
    }

    @Test func aWarningOffersASwitchOnlyForTheCurrentAccount() {
        var follower = LimitFollower()
        let notices = follow(&follower, usage: ["personal": usage(95), "team": usage(10)], active: ["personal"], autoSwitch: false)
        guard case let .nearing(_, _, target) = notices.first else {
            Issue.record("expected a warning, got \(notices)")
            return
        }
        #expect(target == nil)
    }

    @Test func anAccountThatRanOutWhileInUseOffersItsConversation() {
        var follower = LimitFollower()
        let usage = ["personal": usage(100), "team": usage(10)]
        #expect(follow(&follower, usage: usage, active: ["personal"], capped: ["personal"], autoSwitch: false)
                == [.atLimit(account("personal"), continueOn: account("team"))])
        #expect(follow(&follower, usage: usage, active: ["personal"], capped: ["personal"], autoSwitch: false, continueAutomatically: true)
                == [.continueRunning(account("personal"), on: account("team"))])
        // Nobody was working on it, so there is no conversation to move.
        #expect(follow(&follower, usage: usage, capped: ["personal"], autoSwitch: false).isEmpty)
    }

    @Test func withNowhereToGoItStillSaysTheAccountRanOut() {
        var follower = LimitFollower()
        let usage = ["personal": usage(100), "team": usage(95), "cto": usage(99)]
        #expect(follow(&follower, usage: usage, active: ["personal"], capped: ["personal"], autoSwitch: false, continueAutomatically: true)
                == [.atLimit(account("personal"), continueOn: nil)])
    }
}
