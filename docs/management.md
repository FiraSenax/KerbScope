# Manage KerbScope on macOS

Starting with 0.7.0, use the preference domain **`io.github.kerbswitch`**.
The app retained its original identifier when it became KerbScope. Both
examples configure a read-only pilot with local exports allowed, optional
network diagnostics disabled and a 60-second polling interval outside a
diagnostic session. Neither sample contains an organization name or a realm.

## Deploy a pilot

1. Scope the settings to a test Mac running KerbScope 0.7.0 or later.
   - In [Jamf Pro](https://learn.jamf.com/r/en-US/technical-articles/Deploying_Custom_Computer_Configuration_Profiles_Using_the_Application_and_Custom_Settings_Payload),
     use **Application & Custom Settings → Upload** with
     [Jamf.plist](management/Jamf.plist) and the preference domain above.
   - In [Microsoft Intune](https://learn.microsoft.com/en-us/intune/device-configuration/templates/configure-preference-file-macos),
     use the macOS **Preference file** template and the same domain.
     Upload [Intune.xml](management/Intune.xml). This file intentionally
     contains just the key/value pairs that Intune expects.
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
   opens a preview. Cancel without saving. Choose **End Diagnostics…** to
   resume update checks. Ticket switching remains disabled by policy.

## Supported settings

| Key | Property list type | Behavior |
| --- | --- | --- |
| `ManagedReadOnly` | Boolean | True blocks KerbScope ticket changes, app launches through KerbScope and CLI `--ensure`. It leaves updates and the user's choice to start a diagnostic session independent. False respects a user pause. |
| `ManagedPreferredRealm` | String | An exact DNS-style realm such as `CORP.EXAMPLE.COM`. KerbScope limits selection to this realm, disables new temporary selections and suspends any existing timer. No wildcard or suffix matching. |
| `ManagedAutomaticSwitching` | Boolean | True requires a managed realm. A managed realm alone turns automation off. False disables automatic maintenance of the preferred realm. |
| `ManagedCheckInterval` | Integer | 15–300 seconds outside diagnostics. By default the app selects 30 or 120 seconds. Diagnostic sessions always sample every 15 seconds. Ticket deadlines can trigger an earlier check. |
| `ManagedAllowNetworkChecks` | Boolean | False blocks optional DNS, clock and TLS diagnostics and Kerberos ticket renewal. Updates have separate settings. |
| `ManagedAllowExport` | Boolean | False disables text and JSON exports and CLI `--diagnose`. True allows a local export. No report is sent by the app. |

Absent keys leave the user's choices in effect unless the table specifies a
dependency. An invalid supported value blocks switching, optional network
checks and exports until corrected. **Management** lists the invalid keys.
Unknown keys are ignored. These controls apply inside KerbScope. They cannot
restrict Ticket Viewer, other clients, or system tools.

**Renew Default Ticket…** and **Renew Ticket & Open…** respect
`ManagedReadOnly`, `ManagedPreferredRealm`
and `ManagedAllowNetworkChecks`. The user must confirm the renewal. Platform
SSO token refresh is controlled by macOS and the identity provider.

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
