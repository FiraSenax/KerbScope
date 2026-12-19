# KerbScope user guide

[Install KerbScope](../README.md#install) · [Diagnostics](#investigate-a-hybrid-mac) · [Platform SSO](#check-platform-sso) · [Ticket selection](#choose-a-default) · [Command line](#command-line) · [Notifications](#notifications) · [Updates](#updates)

The menu bar icon shows three dog heads. A slash means there are no tickets.
An exclamation mark can indicate a failed check or an ambiguous selection.
Open the menu and look at **Switching Status** for details.
Choose **About KerbScope** for the version, developer and GitHub project.
On a managed Mac, check **Settings… → Management** for restrictions.
See the [deployment guide](management.md) for Jamf Pro and Intune examples.

## Why the default matters

A Mac using Microsoft Entra Platform SSO can hold both cloud and on-premises
tickets. The available tickets depend on the organization's [Platform SSO
configuration](https://learn.microsoft.com/en-us/entra/identity/devices/device-join-macos-platform-single-sign-on-kerberos-configuration).
For example, the same person might see these two identities.

```
* jane.doe\@example.com@KERBEROS.MICROSOFTONLINE.COM
  JDOE@CORP.EXAMPLE.COM
```

Some applications rely on the default cache. Others select a ticket themselves,
retain a session or use another sign-in method. When access fails after a
network change, wake or renewal, record the default before changing it.

## Check Platform SSO

Choose **Platform SSO Status…** to read the current account's status.
Use **Refresh Status** (⌘R) after a sign-in or network change. It reads
the current state. To pause automatic switching first, start read-only
diagnostics.

To request a new Platform SSO token, choose **Open Users & Groups…**.
Open your account details in macOS and choose **Refresh Token** if available.
Complete any sign-in with macOS and return to the Platform SSO window.
KerbScope checks status once when the window regains focus. You can also
choose **Refresh Status** yourself. The comparison shows whether the reported receipt time moved
forward, stayed the same, moved backward or could not be compared. A later
receipt alone cannot confirm which account an application is using.

- Check device registration, login and user configuration, sign-in method,
  token receipt and expiry times and reported Kerberos import results.
  **SSO session current** describes the observed SSO session. Confirm the default
  ticket in the menu and the actual sign-in in the affected application.
- **SSO extension** identifies Microsoft Entra, Okta Verify or Omnissa
  Workspace ONE when the reported extension identifier matches. Conflicting
  identifiers, missing information and unrecognized extensions are labeled.
  The extension name indicates configuration. It cannot prove a successful login.
- Expand the history to compare up to 12 manual readings of registration,
  session lifetime and changes in token receipt time. A new receipt can be
  a routine renewal. Closing the window clears the history and current snapshot.
- **Keys** shows available key fields, algorithms, shared key setting and
  change dates. Explicit public NIST P-256, P-384 and P-521 keys in canonical
  SubjectPublicKeyInfo format can show the public bytes and SHA-256 fingerprint.
  Many Macs report only opaque references. KerbScope never treats these as
  public keys or accesses private key material.
- A reported public X.509 device signing certificate can show its expiry.
  This local date lookup does not evaluate trust. A configured smart card
  sign-in method says nothing about whether a card is inserted.
- This view uses the diagnostic output of `/usr/bin/app-sso platform -s`.
  The format can change. If details are missing, check **System Settings →
  Users & Groups** and your [Platform SSO deployment](https://support.apple.com/guide/deployment/dep7bbb05313/web).
  No configuration reported can also mean registration is incomplete.
  Raw output, keys and exact dates stay out of exports and notifications.
  Use a [validation report](#export-a-validation-report) to share status categories.

### Check Kerberos configuration

Open **Platform SSO Status…** or choose **Health → Check SSO**. The
**Kerberos configuration** table separates three questions.

1. **Login mapping** shows which ticket sources the provider lists in its
   [login configuration](https://developer.apple.com/documentation/authenticationservices/asauthorizationproviderextensionloginconfiguration/kerberosticketmappings).
   KerbScope interprets the cloud and AD paths only for a recognized Entra
   extension. **Not reported** means the list was missing. **Not listed**
   means the list was readable and lacked that source.
2. **Exchange required**, **Import successful** and **Connection failed**
   reflect separate flags in the reported user status. A required exchange
   can be normal. An import and a connection failure can appear together.
3. Check **Kerberos tickets** for current availability and the default.
   An expired ticket can still have a successful import and a listed mapping.

For Apple's separate Kerberos SSO extension, choose **Check Settings** in
the inspector. KerbScope requests the list of configured realms and reads
shared settings for up to four of them. KerbScope checks the Entra cloud
realm first, regardless of capitalization. Each request uses the exact
spelling reported by macOS. When macOS provides them, the rows
show [use of the Platform SSO TGT, Kerberos-only mode](https://learn.microsoft.com/en-us/entra/identity/devices/device-join-macos-platform-single-sign-on-kerberos-configuration),
local password sync and the number of preferred KDCs. Missing flags stay
unknown. Refreshing or closing the window clears these results. The validation
report offers a separate check. Neither view can establish the complete MDM policy.

### Check what changed after a password reset

Open **Platform SSO Status…** before the reset when possible. Leave the
window open during the investigation.

1. Choose **Mark Now** when the change happens, or **Earlier Reset…** to
   enter the local time of a reset performed by a helpdesk. No password
   is needed. A time entered to the minute leaves the order within that
   minute uncertain.
2. Compare the last reported login and token receipt with the marker.
   When a reading predates the marker and both readings identify the same
   account and extension, KerbScope also shows changes to registration,
   session lifetime, ticket imports, caches and default source.
3. Use **Refresh Status** after signing in again. A new receipt can be a
   background refresh. Check the actual account in the affected app.
   **Clear** removes the marker. Closing the window clears the investigation.

While this window is open, a [Kerberos SSO extension signal](https://www.apple.com/business/docs/site/Kerberos_Single_Sign_on_Extension_User_Guide.pdf#page=11)
can suggest a time for an AD password change or a local password sync.
Choose **Compare since signal** only if you recognize the event. Any local
sender can post a signal. A remote reset may produce none. The comparison
shows the order of observations and cannot establish the cause of a failure.

### Distinguish Entra cloud and on-premises AD tickets

Use **Platform SSO Status…** or **Health → Check SSO**. The Kerberos
tickets panel compares two local readings taken at the time shown.

- **SSO import** uses the [Microsoft Entra ticket mappings](https://learn.microsoft.com/en-us/entra/identity/devices/device-join-macos-platform-single-sign-on-kerberos-configuration#testing-kerberos-sso)
  reported for the user. `tgt_cloud` identifies the cloud import and
  `tgt_ad` identifies the on-premises AD import.
- **Local cache** checks whether that successful import matches a unique
  macOS cache with the same identifier, realm and, when reported, principal.
  An imported ticket may have expired or disappeared.
- **Default at this check** identifies the matched source of the default
  cache. Missing, ambiguous or conflicting evidence leaves it unmapped.
  The overview's **Other realms** includes all non-Entra realms. A preferred
  realm alone cannot establish that an AD ticket was imported.
- Read the explanation below each unresolved source. For example, an import
  can succeed and the matching cache can later disappear. A missing cache
  list means availability is unknown. A duplicate claim prevents attribution
  even if a matching cache is present.

Refresh after switching tickets. A match cannot establish which account
a running browser, SAP GUI or another client is using.

## Investigate a hybrid Mac

**Start Read-Only Diagnostics…** pauses automatic, manual, temporary and
application-triggered changes in KerbScope. **Closing the window keeps the
pause in effect**, including on the next launch. Use **Resume Switching…**
to reapply your preferences and any pending temporary return.
If management blocks switching, choose **End Diagnostics…** to leave the
session. Switching stays disabled. In-app update checks can resume if
your organization allows them.

<img src="diagnostics.png" width="720" alt="Example with simulated data. Both tickets are valid, but Entra is the default instead of the preferred realm.">

### Reproduce a problem

1. In **Health**, check the default and ticket counts. Each row gives the next
   step for that finding. The headline summarizes the available checks. A
   green result cannot confirm sign-in inside a client.
2. With sign-in working, use **Compare → Save Reference**. This saves the
   current observations in memory. Repeat any optional checks you want to
   compare after changing networks.
3. Reproduce the issue in the affected app. Press **Control–Option–Command–M**
   to flag the time from any application while diagnostics are paused, even
   when the window is closed. **Mark Problem** in the window and menu also
   works when another app owns the shortcut. Each marker requests a ticket
   capture. A pending operation can delay it.
4. In **Timeline**, filter for changes, markers, applications, network and
   session events, or optional checks. Sleep, session deactivation and
   markers are events without a fresh ticket measurement. In **Compare**,
   inspect the differences or replace your reference. Clearing the history,
   resuming switching or quitting removes the reference.
5. In **Assistant**, select the symptom, such as **After wake** or **SAP GUI
   or SLC**. The steps use the local observations and never perform a repair.

### Compare an incident

Open **Incidents** during a read-only session. Select **Follow latest** or
choose an event. KerbScope tracks the last 12 comparisons in the current
session, within the 80-event timeline. It compares the last ticket reading
before a VPN, network, wake or session activation signal with the first
reading after it and a follow-up around ten seconds later. New signals
can supersede a pending follow-up.

The first **Mark Problem** within two minutes adds a reading to that event.
Further markers start new comparisons. Each reading needs a measurement
within 45 seconds of its own event or marker. Missing and stale observations
are shown as gaps. Counts are valid tickets divided by total tickets.
For example, the default can change from Preferred to Entra while a
preferred ticket remains valid. Check which identity the client actually
used before attributing the failure to the change.

<img src="incidents.png" width="720" alt="Simulated VPN change with a preferred ticket still valid after Entra becomes the default.">

### Optional checks

Each check runs only when requested. A network or session change, wake,
resuming switching or five minutes of elapsed time invalidates current
results. The separate Platform SSO window offers more detail.

- **Check SSO** reads the local macOS report and cache list. Diagnostics
  keeps the health status, [Kerberos configuration](#check-kerberos-configuration)
  and [ticket categories](#distinguish-entra-cloud-and-on-premises-ad-tickets)
  until the check expires. The timeline records only the health result.
- **[Check Software](#check-software)** looks for selected products. The
  timeline records neither this check nor its results.
- **Check DNS** queries `_kerberos._udp` and `_kerberos._tcp` SRV records
  for the preferred DNS realm. Only use this on a network where sharing
  the realm with the configured DNS resolver is allowed. A `.local` realm
  can use multicast DNS. The check counts records and never contacts the
  advertised servers. An organization can also configure KDCs without SRV.
- **Check clock** estimates the Mac's offset against the HTTPS Date header
  from `www.apple.com`. Positive values mean the Mac appears ahead. This
  comparison includes uncertainty for network delay and timestamp precision.
  A possible one-minute difference warrants review. An estimated difference
  of at least five minutes beyond uncertainty gets a stronger warning.
  The domain controller's time and policy may differ. The app never changes
  the system clock.
- **Check TLS…** accepts one authorized DNS name. **Check Host** looks it
  up and attempts a TLS connection on TCP port 443 with macOS trust checks
  and an eight-second timeout. A trusted connection can show the server
  certificate validity dates. No HTTP request, login or client certificate
  is sent by KerbScope. System certificate checks may contact other services.
  The result stays in the sheet and cannot confirm the application's SSO flow.

### Check software

Choose **Health → Check Software** for a local snapshot of recognized
products. **Running** is a point-in-time application hint. **Detected**
means macOS reports a matching app bundle in a local Applications directory.
The check can miss unregistered apps, nonstandard locations and background
services. A match cannot establish sign-in, a VPN connection or publisher trust.

| Category | Products | Check |
|---|---|---|
| SSO and management | SAP Secure Login Client, Microsoft Company Portal, Okta Verify, Workspace ONE Intelligent Hub, Jamf Self Service+ | Installation and activity |
| VPN and network access | Cisco Secure Client / AnyConnect, GlobalProtect, FortiClient, Zscaler Client Connector, OpenVPN Connect, Tailscale, WireGuard, Tunnelblick | Installation and activity |
| Browsers and applications | Safari, Chrome, Edge, Firefox, Windows App, SAP GUI | Activity only |

This list can differ from **Running clients**. That count also considers
custom applications and excludes installed-only matches. Software checks
never launch an application or change its launch approval.

### Reading and sharing observations

- Compare valid and total counts for Entra, other realms and your preferred
  realm. The categories can overlap. “Other” includes every non-Entra realm.
  Confirm which one belongs to your organization.
- Check **Running clients** for recognized applications and helpers. Only
  their display names appear locally. A process match cannot establish
  which credentials are in use.
- **Capture** records a fresh observation. The timeline includes initial
  state, changes to the default or expiry, wake, session activation,
  recognized clients starting or exiting during the pause, network changes,
  available VPN configuration events and the results of earlier switches.
  Connection events are timing hints. They cannot identify a cause.
- Read-only mode checks every 15 seconds. Short changes can be missed.
  Notifications from the macOS dynamic store vary by VPN provider. A
  follow-up check runs about ten seconds after an environment event.
- **Export → Export Report…** saves counts, categories, mode, relative times and
  the number of recognized running clients to a text file you choose.
  Account names, realm names, application names, cache IDs, paths, network
  addresses and raw command errors are excluded. Review it before sharing.
  The report records when SSO, DNS and clock checks ran and omits their results.
  The last 80 events stay in memory. **Clear…** discards this history.
- **Export → Review Support Bundle…** freezes the current read-only session,
  including incident comparisons, a summary and a suggested next step.
  Review the entire JSON document before saving. Version 1 uses relative
  offsets and ticket categories. The file is unencrypted and saved locally
  under a new name. Share it through an approved channel only.
- **Export → Export Validation Report…** adds a [fresh Platform SSO check](#export-a-validation-report)
  to the session and incident comparisons in one JSON file.
- An organization can disable exports or restrict the text report, support
  bundle and CLI diagnostics to the latest read-only finding and a suggested
  next step. Either restriction disables validation reports.

Opening the menu displays the last completed observation. **Check Again** is
a fresh read. Other software can still change the default. For the earliest
possible observation use the standalone command below before starting a
configured menu app.

### Export a validation report

1. Choose **Start Read-Only Diagnostics…**. For a [password reset comparison](#check-what-changed-after-a-password-reset),
   open **Platform SSO Status…** before the change, choose **Mark Now**
   when it happens and keep that window open until the preview appears.
   **Mark Problem** in Diagnostics marks an incident only.
2. Reproduce the issue, then choose **Export → Export Validation Report…**
   in Diagnostics. KerbScope reads Platform SSO and the local ticket caches
   again even if you ran **Health → Check SSO**. Review the SSO health,
   registration and session lifetime categories. When available, check the
   cloud and AD login mappings, user import flags, cache states, default source
   and counts of unmapped caches and unclassified imports. Unresolved matches include fixed reasons
   without identifiers. If the network or session changes during
   the check, close the preview and export again.
3. With a reset marker, check whether the last login and token receipt came
   before or after it. The report distinguishes a user-entered time from an
   unverified signal and includes the earlier state only when comparable.
   Timing alone cannot establish why a sign-in failed.
4. Both optional checks start off for every report. Selecting one runs a
   fresh local check. Deselecting it removes its results from the preview.
   - **Check and include recognized software** adds built-in product names,
     categories and detection results under `validation.software`.
     Custom names, bundle identifiers and paths stay private.
   - **Check and include shared Kerberos settings** adds generic realm labels,
     available flags, preferred KDC counts and availability under
     `validation.sharedKerberosSettings`. An absent flag means unknown.
     Realm names and server addresses stay private.
5. Review the frozen JSON preview before saving. The file is unencrypted.
   KerbScope saves it locally and never uploads it. Share it only through
   an approved channel.

The [Platform SSO validation checklist](platform-sso-validation.md) separates
synthetic coverage from field tests across providers and macOS versions.

## Command line

```bash
KS="/Applications/KerbScope.app/Contents/MacOS/KerbScope"
"$KS" --diagnose
"$KS" --diagnose CORP.EXAMPLE.COM
```

Both commands make one read and exit without starting the menu app or
running a switch. The optional argument compares a realm without storing
it. Exit 0 means the list was read, even if it is empty. Exit 1 indicates
an unreadable or inconsistent list. The report never echoes the argument.
Managed export restrictions can also cause exit 1.

- `--policy` prints a [managed settings summary](management.md#verify-the-profile)
  as JSON without reading tickets. It requires 0.7.0-rc.4 or later.
- `--read-only` starts the menu app with switching paused before the first
  observation. If it is already open, use the menu to pause it.
- `--ensure CORP.EXAMPLE.COM` can change the default. Exit 0 requires a
  confirmed valid default in that realm. Missing, expired or ambiguous
  choices, failed verification and a read-only pause cause exit 1. An
  already active valid account in the requested realm satisfies this
  realm-level check. Verify the actual account separately.
- `--help` prints usage. Invalid options and missing arguments exit 64.
  A realm passed on the command line can appear in local process listings
  or shell history. Use the menu for sensitive values.

## Choose a default

Click a valid ticket to set the default and remember its realm. **Preferred
realm** configures the realm separately. **Keep preferred realm as default**
checks about every 30 seconds, after session activation and when the system
signals a network change. **Launch at login** starts KerbScope with your
user session. **Switching Status** explains the current decision.

Switches use `/usr/bin/kswitch`. KerbScope re-reads `/usr/bin/klist` and
checks the cache, principal and expiry before confirming a change. If a
record is incomplete or contradictory, the app pauses that operation.
If multiple valid tickets match and none is active, select the intended
account explicitly.

### Renew the default Kerberos ticket

1. Connect to the network or VPN for your realm and check the default
   account in the menu. End any temporary selection first.
2. Choose **Renew Default Ticket…**. Check the account and expiration time
   before choosing **Renew Ticket**. macOS may replace cached service tickets
   during renewal, so an application may need to reconnect.
3. KerbScope checks the local ticket-granting ticket and asks macOS to extend
   its lifetime only if it is valid and marked renewable. Success requires
   a later expiration for the same default account and cache.

Renewal requires a macOS `API:` cache with a UUID and a DNS-style realm.
Read-only diagnostics and management restrictions can prevent it.
If the ticket has expired or its renewal window has ended, sign in again
through your SSO provider or Ticket Viewer. KerbScope never requests a password.
Renewing a Kerberos ticket and refreshing Platform SSO are separate actions.

## Open an application with a checked ticket

Starting with 0.7.0-rc.4, your organization can limit which applications
KerbScope opens for each realm. Check **Settings… → Management** if an
application is unavailable for your preferred realm.

1. Set the preferred realm for the service and open **Applications**.
2. Choose Safari, Google Chrome, Microsoft Edge, Firefox, Windows App or
   SAP GUI. Use **Add Application…** for another signed local application.
   The first launch asks you to review the path, signed identifier and
   publisher. Applications must be installed locally under Applications or
   the supported macOS system directories.
3. Choose **Check Ticket & Open** for the usual launch, or **Renew Ticket
   & Open…** to require a longer ticket lifetime first. KerbScope verifies
   the installation and warns about an existing session. Review the
   account and expiry before confirming renewal. If several valid accounts
   match, confirm the active one or cancel and select the intended account.
4. Verify the sign-in inside the client. A changed default also affects
   other applications and remains in effect if macOS cannot open the app.
   Launches from Finder and the Dock bypass KerbScope.

**Renew Ticket & Open…** uses the preferred realm for this launch. It renews
the confirmed ticket in its own cache and checks for a later expiry before
making it the default. If renewal fails or the approved account changes,
KerbScope stops the launch. The same restrictions as for [default ticket
renewal](#renew-the-default-kerberos-ticket) apply. End a temporary selection
first. There is no automatic retry or fallback to a normal launch.

The general **Renew Default Ticket…** command still acts on the current
default without launching a client. Both commands operate on Kerberos
tickets shared by the macOS session. They cannot refresh an application's
private session or the system-wide Platform SSO token.

**Choose Installation** changes a built-in selection. **Forget Application**
removes an approval. Built-in profiles stay in the menu. A stored path
from 0.3.0 must pass the new verification and approval before use. The
local preference contains the approved path, bundle identifier and signing
team. A signed update with the same identity can be used after revalidation.

### Example with SAP GUI for Java and Secure Login Client

Choose the realm configured for the service, then **Applications → SAP GUI
→ Renew Ticket & Open…** to renew before launch. Use **Check Ticket & Open**
to keep the existing lifetime.
The app checks for a running GUI and Secure Login Client (SLC) before
proceeding. A warning means an existing session might still be in use.
KerbScope neither closes clients nor inspects their internal caches. Check
the actual SNC sign-in in the client. For background, see the [SAP Community
example](https://community.sap.com/t5/technology-blog-posts-by-members/setting-the-default-kerberos-credential-in-macbook-credential-cache/ba-p/14306359).

## Temporary switches

Choose **Switch Temporarily**, a valid ticket and a duration. The preferred
realm stays unchanged. KerbScope keeps that specific cache selected until
the timer ends or the ticket expires. With automatic switching enabled it
then resumes the preferred realm. In manual mode it restores the previous
ticket if still valid and the temporary ticket is still the default.
A normal click on a ticket ends the timer and saves the new preference.

The timer stores cache identifiers, account comparison hashes and a deadline
in local preferences so it can resume after a restart. KerbScope checks the deadline on wake and
launch. It must be running to switch tickets.

## Notifications

Open **Settings…** in the menu bar and enable the alerts you want. New
alerts are off by default. Upgrading preserves your expiry setting, which is also
available in the main menu. The default lead time is ten minutes.
Your organization can change this interval, set quiet hours per event or
disable all alerts. Check **Settings… → Management** for local quiet hours
and the required number of consecutive Platform SSO expiry reports.

Use **Send Test Notification** to check delivery without changing tickets
or alert preferences. macOS can ask for permission on the first test or
when you enable an alert. If permission is denied, use **Open System
Settings** to allow notifications for KerbScope.

| Alert | When it appears |
| --- | --- |
| Kerberos ticket expiring soon | At the configured interval before the valid default ticket expires, or immediately if less time remains. Switching or renewing updates the pending warning. |
| Preferred ticket selected | After KerbScope verifies a change to the preferred non-Entra ticket, including before an application launch. |
| Microsoft Entra became the default | When a check detects a change from another realm to Entra outside KerbScope, even if automatic switching immediately corrects it. The first observation establishes a baseline. |
| Automatic switch failed | Once per problem, including a missing, expired or ambiguous target or a switch that could not be verified. Recovery resets the alert. |
| Temporary switch ended | When a temporary selection ends, including early returns. The previous ticket may be unavailable. |
| Application launch blocked | When an application or ticket check fails, or macOS cannot open the app. Cancelling the app picker or the running-client warning stays silent. |
| Platform SSO session expired | After one report confirms expiry, or after the number of consecutive confirmations your organization requires. Checks run on opt-in, at launch, on wake and session activation, and every five minutes. A confirmed recovery re-arms the alert. |

Alerts are local and omit account names, realm names, cache identifiers
and command output. Event alerts require KerbScope to be running. The launch alert keeps your previous notification setting for SAP GUI.

## Updates

KerbScope checks your selected channel daily. Review the update before installing it,
or opt into **Download and install on quit** under **Settings… → Updates**.
You can turn off scheduled checks or use **Check for Updates…** in the menu.
Read-only diagnostics pause new checks and postpone relaunches.
On managed Macs, **Settings… → Management** shows whether the channel
is fixed or your organization distributes updates through Intune. If a
menu check is unavailable, compare it with **Settings… → Updates** and
[check for a diagnostic pause or policy restriction](management.md#troubleshoot-update-checks).

### Try a release candidate

Starting with 0.7.0-rc.1, **Settings… → Updates → Update channel** offers
**Stable** (the default) and **Release Candidates**. The second option
includes prereleases as well as newer stable releases. Your installation
preference applies to both. Choose **Check for Updates…** to check immediately.

Starting with 0.7.0-rc.3, a manual update check waits for any ticket
refresh to finish. If GitHub's release list is temporarily unavailable,
KerbScope tries up to two more times. If the check still fails, retry
from the error message. For a failed background check, open
**Settings… → Updates** to see the status and choose **Check for Updates…**.

On 0.6.0, or if RC 1 or RC 2 misses an update, download the latest candidate from
[Releases](https://github.com/FiraSenax/KerbScope/releases) and install the DMG.
**About KerbScope** shows the full version, including the RC number.
Leave the channel on **Stable** to wait for the final release, or choose
**Release Candidates** to receive subsequent candidates too. Switching back
to Stable keeps your current build until a newer stable build is available.

In-app updates require a Developer ID build in a writable local folder.
For managed installations, follow your organization's distribution process.
See the [security policy](../SECURITY.md) for network requests and recovery.
