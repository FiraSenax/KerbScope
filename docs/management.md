# Manage KerbScope on macOS

Use the preference domain **`io.github.kerbswitch`**. KerbScope retained
its original identifier after the rename.

| Profile | Intune | Jamf Pro | Compatibility |
| --- | --- | --- | --- |
| Read-only pilot | [Intune.xml](management/Intune.xml) | [Jamf.plist](management/Jamf.plist) | 0.7.0-rc.3 supports the five settings in these files. |
| All 15 settings | [Intune-Managed.xml](management/Intune-Managed.xml) | [Jamf-Managed.plist](management/Jamf-Managed.plist) | Requires 0.7.0-rc.4 or later for all 15 settings and `--policy`. |

0.7.0-rc.3 also supports `ManagedPreferredRealm`, which the pilot omits.
It ignores the nine settings added in 0.7.0-rc.4, including restrictions
on app launches, export detail and in-app updates.

Both profiles start in read-only mode with optional network diagnostics
disabled and 60-second polling outside a diagnostic session. The full
profile limits exports to a summary and hands updates to Intune. Replace
`CORP.EXAMPLE.COM` in all three places before testing with real accounts.
If you use Jamf to distribute updates, the same `intune` value disables
in-app updates. Choose `sparkle` to leave them available instead.

## Deploy a pilot

1. Assign one profile to an isolated test Mac or test group. Start with
   the pilot and verify the installed version before using the full profile.
   - In [Jamf Pro](https://learn.jamf.com/r/en-US/technical-articles/Deploying_Custom_Computer_Configuration_Profiles_Using_the_Application_and_Custom_Settings_Payload),
     use **Application & Custom Settings → Upload** with
     the selected plist and the preference domain above.
   - In [Microsoft Intune](https://learn.microsoft.com/en-us/intune/device-configuration/templates/configure-preference-file-macos),
     use the macOS **Preference file** template and the same domain.
     Upload the selected XML fragment. It contains only key/value pairs.
2. Use [forced preferences](https://developer.apple.com/documentation/devicemanagement/managedpreferences).
   KerbScope uses [objectIsForced](https://developer.apple.com/documentation/foundation/userdefaults/objectisforced(forkey:))
   to distinguish policy from ordinary user defaults. Set-once values and local
   `defaults write` entries for the keys below do not enforce policy.
3. After the Mac syncs, open **Settings… → Management → Refresh**. Check
   the effective rules. This view describes KerbScope preferences only.
   It cannot confirm enrollment or compliance.
4. Verify that ticket selection, temporary switching and app launches through
   KerbScope are disabled. In **Start Read-Only Diagnostics…**, check that DNS,
   clock and TLS controls are disabled and that **Export → Review Support Bundle…**
   opens a preview. Cancel without saving and choose **End Diagnostics…**.
   Ticket switching stays disabled. In-app update checks can resume with
   the pilot profile. The full profile keeps them disabled.

## Verify the profile

Run this in the signed-in test user's session on 0.7.0-rc.4 or later.
Check the actual installation separately in your MDM console.

```bash
/Applications/KerbScope.app/Contents/MacOS/KerbScope --policy
```

The JSON contains `schemaVersion` 1, `valid`, a `settings` entry for each
known key (`forced`, `unmanaged` or `invalid`) and an `effective` policy
summary. Realm and app restrictions appear as flags. No tickets, names,
user choices or raw application lists appear in the report. The command
works even if diagnostic exports are disabled.

The `effective.updateManagement` field reports `disabled` if either updater
setting is invalid. The report includes `effective.updateChannel` only when
policy allows the built-in updater and forces a channel.

Exit 0 means the policy parsed successfully. An unmanaged Mac also returns
0. Verify that every expected key is `forced` and that the effective limits
match the deployment. Exit 1 indicates an invalid policy or encoding error.
Exit 64 indicates a usage error, including `--policy` on 0.7.0-rc.3.

## Supported settings

| Key | Property list type | Behavior |
| --- | --- | --- |
| `ManagedReadOnly` | Boolean | True blocks KerbScope ticket changes, app launches through KerbScope and CLI `--ensure`. It leaves updates and the user's choice to start a diagnostic session independent. False respects a user pause. |
| `ManagedPreferredRealm` | String | An exact DNS-style realm such as `CORP.EXAMPLE.COM`. KerbScope limits selection to this realm, disables new temporary selections and suspends any existing timer. No wildcard or suffix matching. |
| `ManagedAutomaticSwitching` | Boolean | True requires a managed realm. A managed realm alone turns automation off. False disables automatic maintenance of the preferred realm. |
| `ManagedCheckInterval` | Integer | 15–300 seconds outside diagnostics. By default the app selects 30 or 120 seconds. Diagnostic sessions always sample every 15 seconds. Ticket deadlines can trigger an earlier check. |
| `ManagedAllowNetworkChecks` | Boolean | False blocks optional DNS, clock and TLS diagnostics. Renewal inherits this value unless explicitly configured. |
| `ManagedAllowExport` | Boolean | False disables text reports, support bundles, validation reports and CLI `--diagnose`. True allows local exports subject to the summary restriction below. No report is sent by the app. |
| `ManagedAllowTicketRenewal` | Boolean | Controls user-confirmed renewal of the default ticket and renewal before app launch. True allows contact with the Kerberos server even when optional network diagnostics are off. Read-only and realm restrictions still apply. |
| `ManagedAllowedApplications` | Dictionary of strings | Map each exact, case-sensitive signed bundle ID to one DNS-style realm. Realm matching ignores ASCII case. An empty dictionary blocks all app launches through KerbScope. Omit the key to keep the usual app choices. |
| `ManagedUpdateManagement` | String | `user` (default) or `sparkle` allows the built-in updater and preserves the user's scheduling and installation choices. `intune` disables in-app checks and leaves deployment to IT. |
| `ManagedUpdateChannel` | String | `stable` restricts updates to releases. `rc` also includes release candidates. Applies only to the built-in updater. |
| `ManagedRequireRedactedExport` | Boolean | True disables [validation reports](usage.md#export-a-validation-report) and limits text reports, support bundles and CLI diagnostics to the current read-only finding and guidance. History, timing, incident details and counts are omitted. The support bundle evidence arrays stay empty. |
| `ManagedNotificationsEnabled` | Boolean | False blocks all KerbScope alerts, including test alerts. True still requires per-alert opt-in and macOS permission. |
| `ManagedExpiryWarningMinutes` | Integer | 1–1440 minutes before the default ticket expires. Defaults to 10. |
| `ManagedPlatformSSOFailureThreshold` | Integer | 1–12 consecutive reports confirming an expired session that requires sign-in. Defaults to 1. An unreadable or ambiguous report interrupts the count. |
| `ManagedNotificationQuietHours` | Dictionary of strings | A daily local time range for each listed event. Use 24-hour times such as `22:00-07:00`. The start is included and the end excluded. The two times must differ. |

Absent keys leave the user's choices in effect unless the table specifies a
dependency. An invalid supported value blocks switching, optional network
checks, renewal and exports until corrected. Invalid updater settings also
disable the updater. Invalid notification settings suppress all alerts.
**Management** lists the invalid keys.
Unknown keys are ignored. These controls apply inside KerbScope. They cannot
restrict Ticket Viewer, other clients, or system tools.

The quiet-hours dictionary accepts `expiry`, `preferredSwitch`, `entraDefault`,
`automaticFailure`, `temporaryEnded`, `launchBlocked` and `platformSignIn`.
Unlisted events have no quiet hours. KerbScope discards one-time events
during a quiet interval. Ticket and SSO warnings require a fresh reading
if the warning was suppressed. The full example uses two confirmations for
Platform SSO. A test alert is user-initiated and ignores quiet hours.

## Test changes in isolation

- **Updates**. Deploy the update policy before first launch. Switching to
  `intune` cannot recall an in-flight download or an installer already staged
  by Sparkle. If a new channel rule blocks an open update offer, quit and
  reopen KerbScope when prompted. Confirm that your MDM service distributes
  security updates when in-app updates are disabled.
- **Applications**. With read-only mode off, test Safari and Edge with the
  configured preferred realm. Verify that another client is blocked before
  any ticket change. The list grants no publisher approval. KerbScope still
  verifies the signed application and checks the default again after that
  verification. This setting does not restrict standalone ticket selection.
- **Renewal**. With read-only mode off and optional network checks disabled,
  set `ManagedAllowTicketRenewal` to true. Use a valid renewable test ticket
  for **Renew Default Ticket…** and **Renew Ticket & Open…**. Check the
  expiry before and after each attempt. Renewal can replace service tickets.
  macOS and the identity provider control Platform SSO token refresh.
- **Notifications**. Opt into the expiry warning and check the displayed
  interval. Set `ManagedNotificationsEnabled` to false, refresh Management
  and verify that the test button is disabled. User choices are preserved.

To test automatic switching, set `ManagedReadOnly` to false, add
`ManagedPreferredRealm` with a real test realm and set
`ManagedAutomaticSwitching` to true. Use an isolated test account because
this changes the default for other apps. Missing, expired or ambiguous
tickets still require review.

## Remove a policy

Remove the configuration from the test scope, allow the Mac to sync and
refresh Management. Earlier user preferences and suspended temporary timers
can take effect again. Start diagnostics before removing the profile if
you need to keep switching paused. Verify the default in Ticket Viewer.
