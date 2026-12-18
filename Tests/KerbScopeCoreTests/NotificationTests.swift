import Foundation
import KerbScopeCore
import Testing

@Suite struct NotificationTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let entra = "KERBEROS.MICROSOFTONLINE.COM"

    private func ticket(_ realm: String, user: String = "alice", cache: String = "cache",
                        active: Bool = true, remaining: TimeInterval = 3600) -> Credential {
        Credential(rawPrincipal: "\(user)@\(realm)", cacheName: cache, isDefault: active,
                   isExpired: false, expires: now.addingTimeInterval(remaining))
    }

    @Test func independentPreferencesPreserveTheExpirySetting() {
        let all = NotificationKind.allCases
        #expect(all.count == 7)
        #expect(Set(all.map(\.preferenceKey)).count == all.count)
        #expect(Set(all.map(\.identifier)).count == all.count)
        #expect(NotificationKind.expiry.preferenceKey == "expiryNotifications")
        #expect(NotificationKind.launchBlocked.preferenceKey == "notifications.sapBlocked")
        #expect(NotificationKind.launchBlocked.title == "Application launch blocked")
        for kind in all {
            #expect(!kind.title.isEmpty && !kind.body.isEmpty)
            #expect(!kind.identifier.hasPrefix("expiry."))
        }
    }

    @Test func signInRequiresEvidenceAndRearmsOnlyAfterConfirmedRecovery() {
        var alerts = PlatformAlerts()
        for state: PlatformSSOStatus.Health in [.unknown, .unavailable, .unconfigured, .current] {
            #expect(alerts.observe(health: state, requiresSignIn: true) == nil)
        }
        #expect(alerts.observe(health: .attention, requiresSignIn: false) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true) == .platformSignIn)
        #expect(alerts.observe(health: .unknown, requiresSignIn: false) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true) == nil)
        #expect(alerts.observe(health: .current, requiresSignIn: false) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true) == .platformSignIn)
    }

    @Test func signInThresholdNeedsConsecutiveEvidenceAndRechecksAfterQuietHours() {
        var alerts = PlatformAlerts()
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == nil)
        #expect(alerts.observe(health: .unknown, requiresSignIn: false, threshold: 2) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2, quiet: true) == nil)
        #expect(alerts.observe(health: .current, requiresSignIn: false, threshold: 2, quiet: true) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2, quiet: true) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == .platformSignIn)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == nil)
        #expect(alerts.observe(health: .unavailable, requiresSignIn: false, threshold: 2) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == nil)
    }

    @Test func signInSuppressedDuringDeliveryRequiresFreshEvidenceAfterQuietHours() throws {
        var alerts = PlatformAlerts()
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == nil)
        let observation = alerts.observe(health: .attention, requiresSignIn: true, threshold: 2)
        let event = try #require(observation)
        alerts.discarded(NotificationKind.preferredSwitch.identifier)
        #expect(alerts.active)
        // Quiet hours begin while macOS is requesting notification permission.
        alerts.discarded(event.identifier)
        #expect(!alerts.active)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2, quiet: true) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == .platformSignIn)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == nil)
    }

    @Test func discardedSignInCannotBypassRecoveryOrConfirmationThreshold() {
        var alerts = PlatformAlerts()
        _ = alerts.observe(health: .attention, requiresSignIn: true, threshold: 2)
        _ = alerts.observe(health: .attention, requiresSignIn: true, threshold: 2)
        alerts.discarded(NotificationKind.platformSignIn.identifier)
        #expect(alerts.observe(health: .current, requiresSignIn: false, threshold: 2) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == nil)
        #expect(alerts.observe(health: .attention, requiresSignIn: true, threshold: 2) == .platformSignIn)
    }

    @Test func firstObservationAndRepeatedChecksAreQuiet() {
        var events = SwitchEvents()
        let cloud = [ticket(entra)]
        #expect(events.observe([]) == nil)
        #expect(events.observe(cloud) == nil)
        #expect(events.observe(cloud) == nil)
        #expect(events.observe([ticket("CORP.EXAMPLE", active: false)]) == nil)
        #expect(events.observe(cloud) == nil)
    }

    @Test func detectsExternalEntraChangesBeforeAutomaticCorrection() {
        var events = SwitchEvents()
        let work = [ticket("CORP.EXAMPLE")]
        let cloud = [ticket(entra.lowercased())]
        #expect(events.observe(work) == nil)
        #expect(events.observe([]) == nil)
        #expect(events.observe(cloud) == .entraDefault)
        #expect(events.observe(cloud) == nil)
        #expect(events.observe(work, intentional: true) == nil)
        #expect(events.observe(cloud) == .entraDefault)
    }

    @Test func intentionalEntraSwitchDoesNotCauseAWarningOnTheNextPoll() {
        var events = SwitchEvents()
        let cloud = [ticket(entra)]
        #expect(events.observe([ticket("WORK")]) == nil)
        #expect(events.observe(cloud, intentional: true) == nil)
        #expect(events.observe(cloud) == nil)
        #expect(SwitchEvents.preferredSwitch(realm: entra.lowercased()) == nil)
        #expect(SwitchEvents.preferredSwitch(realm: nil) == nil)
        #expect(SwitchEvents.preferredSwitch(realm: "WORK") == .preferredSwitch)
    }

    @Test func automaticFailureRearmsAfterRecovery() {
        var events = SwitchEvents()
        #expect(events.automaticCheck(failed: true) == .automaticFailure)
        #expect(events.automaticCheck(failed: true) == nil)
        #expect(events.automaticCheck(failed: false) == nil)
        #expect(events.automaticCheck(failed: true) == .automaticFailure)
    }

    @Test func verifyCacheAccountAndValidityBeforeReportingSuccess() {
        let requested = ticket("WORK", active: false)
        #expect(requested.isConfirmedDefault(in: [ticket("WORK")], at: now))
        for other in [ticket("WORK", cache: "other"), ticket("WORK", user: "bob"),
                      ticket(entra), ticket("WORK", remaining: 0), requested] {
            #expect(!requested.isConfirmedDefault(in: [other], at: now))
        }
    }
}
