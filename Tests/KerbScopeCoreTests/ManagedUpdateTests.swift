import Foundation
import Testing
@testable import KerbScopeCore

@Suite struct ManagedUpdateTests {
    private func selection(_ values: [ManagedPolicy.Key: Any]) -> UpdatePolicy {
        UpdatePolicy(ManagedPolicy { values[$0] })
    }

    @Test func intuneAndMalformedSettingsDisableSparkleEvenWhenCandidatesWereEnabled() {
        let intune = selection([.updateManagement: "intune", .updateChannel: "rc"])
        #expect(intune.valid && !intune.allowsSparkle)
        #expect(!intune.includesCandidates(userPreference: true))
        for invalid in [selection([.updateManagement: "unknown"]), selection([.updateChannel: true])] {
            #expect(!invalid.valid && !invalid.allowsSparkle)
            #expect(!invalid.includesCandidates(userPreference: true))
        }
        // A bad ticket setting must not prevent security updates.
        #expect(selection([.interval: 0]).allowsSparkle)
    }

    @Test func managedChannelOverridesOnlyTheEffectiveSelection() {
        for owner in ["user", "sparkle"] {
            let free = selection([.updateManagement: owner])
            let stable = selection([.updateManagement: owner, .updateChannel: "stable"])
            let rc = selection([.updateManagement: owner, .updateChannel: "rc"])
            #expect(free.allowsSparkle && free.channel == nil)
            #expect(stable.allowsSparkle && stable.channel == .stable)
            #expect(rc.allowsSparkle && rc.channel == .rc)
            for userPreference in [true, false] {
                #expect(free.includesCandidates(userPreference: userPreference) == userPreference)
                #expect(!stable.includesCandidates(userPreference: userPreference))
                #expect(rc.includesCandidates(userPreference: userPreference))
                #expect(selection([:]).includesCandidates(userPreference: userPreference) == userPreference)
            }
        }
    }

    @Test func hiddenCandidateReportsRestartOnlyWhileBlockedByLivePolicy() {
        let stable = selection([.updateChannel: "stable"])
        let rc = selection([.updateChannel: "rc"])
        let user = selection([:])
        let intune = selection([.updateManagement: "intune"])
        func needsRestart(_ policy: UpdatePolicy, session: Bool = true, channel: String? = "rc",
                          candidates: Bool = true, discarded: Bool = false) -> Bool {
            policy.requiresRestart(sessionActive: session, activeChannel: channel,
                                   userPreference: candidates, relaunchDiscarded: discarded)
        }
        #expect(!needsRestart(rc, candidates: false))
        #expect(needsRestart(stable))
        #expect(!needsRestart(stable, session: false))
        #expect(!needsRestart(stable, channel: nil))
        #expect(!needsRestart(intune))
        #expect(needsRestart(user, candidates: false))
        #expect(!needsRestart(user))
        // A dropped relaunch cannot be restored by reverting the profile.
        #expect(needsRestart(rc, discarded: true))
        #expect(!needsRestart(rc, session: false, discarded: true))
        #expect(!needsRestart(intune, discarded: true))
    }

    @Test func manualCheckRetriesOnceAfterInstallerProbeOrAppcastInterruption() {
        for duringAppcast in [false, true] {
            for ticketFirst in [false, true] {
                var state = UpdatePreflight()
                state.begin(manual: true)
                state.complete(.ready(nil))
                let initial = state.takeAction(canCheck: true, sessionActive: false)
                #expect(initial == .checkManually)
                let probe = state.canContinueCheck(manual: true, ticketBusy: !duringAppcast)
                #expect(probe == duringAppcast)
                if duringAppcast {
                    let proceed = state.canContinueCheck(manual: true, ticketBusy: true)
                    #expect(!proceed)
                }
                // Sparkle can report canCheck while the cancelled session is winding down.
                let early = state.takeAction(canCheck: ticketFirst, sessionActive: ticketFirst)
                #expect(early == nil && state.manualPending)
                let resumed = state.takeAction(canCheck: true, sessionActive: false)
                let again = state.takeAction(canCheck: true, sessionActive: false)
                #expect(resumed == .checkManually && again == nil && !state.pending)
            }
        }
    }

    @Test func interruptedCheckRefreshesStaleOrMissingDiscoveryWithoutLooping() {
        let now = Date()
        for missing in [true, false] {
            var state = UpdatePreflight()
            if !missing { state.complete(.ready(nil), now: now) }
            _ = state.canContinueCheck(manual: true, ticketBusy: true)
            let retry = state.takeAction(canCheck: true, sessionActive: false, now: now.addingTimeInterval(121))
            #expect(retry == .refreshManual && !state.pending)
            state.begin(manual: true)
            state.complete(.failed)
            let result = state.takeAction(canCheck: true, sessionActive: false)
            #expect(result == .showFailure && !state.pending)
        }
    }

    @Test func busyBackgroundCheckDoesNotQueueAManualCheck() {
        var state = UpdatePreflight()
        state.complete(.ready(nil))
        let proceed = state.canContinueCheck(manual: false, ticketBusy: true)
        #expect(!proceed && !state.pending)
    }
}
