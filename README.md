<img src="Resources/AppIcon.png" width="112" alt="Cerberus with two switching arrows">

# KerbScope

KerbScope (formerly KerbSwitch) is a macOS menu bar app for investigating Kerberos and Platform SSO sign-in issues
and choosing a default credential cache. It uses the system Kerberos tools
under your account. No password or administrator access is required.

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

## Install

Requires macOS 13 or later on Apple silicon or Intel.

**Upgrading from KerbSwitch?** The last public release under that name was
0.4.0. Use a manual upgrade when the first KerbScope release becomes available.
If you use **Launch at login**, disable it first. Quit the old app and move
the old copy out of Applications. The new name means Finder can leave both
copies in place. Keep your preferences. Both names use the existing bundle
identifier `io.github.kerbswitch` and signing identity. Re-enable login launch
in the new app if needed and update any paths in your scripts. Managed devices
should follow their organization's software deployment process.

1. Open a published disk image from [Releases](https://github.com/FiraSenax/KerbScope/releases)
   and drag KerbScope into Applications, or extract the ZIP and move the app there.
2. Launch KerbScope and look for the three dog heads in the menu bar.
   A slash indicates no tickets. An exclamation mark indicates a problem with
   the current selection, a failed check or an ambiguous state.
3. Choose **Start Read-Only Diagnostics…** to investigate an issue. To select a
   ticket instead, click a valid entry in the menu.

## Updates from 0.6.0 onward

The 0.5.0 rehearsal did not have a public release. Install KerbScope manually
if you tested it. Release builds use [Sparkle](https://sparkle-project.org/) to
check for stable versions daily. Review the update before installing it,
or opt into **Download and install on quit** under **Settings… → Updates**.
You can turn off scheduled checks or use **Check for Updates…** in the menu.
Read-only diagnostics pause new checks and postpone relaunches.

In-app updates require a Developer ID build in a writable local folder.
For managed installations, follow your organization's distribution process.
See the [security policy](SECURITY.md) for network requests and recovery.

## Check Platform SSO

Choose **Platform SSO Status…** to read the current account's status.
Use **Refresh** (⌘R) after a sign-in or network change. This separate
window makes no changes. To pause automatic switching first, start
read-only diagnostics.

- Check device registration, login and user configuration, sign-in method,
  token receipt and expiry times and reported Kerberos import results.
  **Current** describes the observed SSO session. Confirm the default
  ticket in the menu and the actual sign-in in the affected application.
- **Keys** shows available key fields, algorithms, shared key setting and
  change dates. Explicit public NIST P-256, P-384 and P-521 keys in canonical
  SubjectPublicKeyInfo format can show the public bytes and SHA-256 fingerprint.
  Many Macs report only opaque references. KerbScope never treats these as
  public keys or accesses private key material.
- This view uses the diagnostic output of `/usr/bin/app-sso platform -s`.
  The format can change. If details are missing, check **System Settings →
  Users & Groups** and your [Platform SSO deployment](https://support.apple.com/guide/deployment/dep7bbb05313/web).
  No configuration reported can also mean registration is incomplete.
  The window discards the snapshot on close. It stays out of diagnostic
  reports and notifications.

## Investigate a hybrid Mac

**Start Read-Only Diagnostics…** pauses automatic, manual, temporary and
application-triggered changes in KerbScope. **Closing the window keeps the
pause in effect**, including on the next launch. Use **Resume Switching…**
to reapply your preferences and any pending temporary return.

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

### Optional checks

Each check runs only when requested. A network or session change, wake,
resuming switching or five minutes of elapsed time invalidates current
results. The separate Platform SSO window offers more detail.

- **Check SSO** reads the local macOS report and keeps only its status in
  diagnostics.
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
  available VPN configuration events and the results of earlier switches. Connection events are timing hints. They cannot identify a cause.
- Read-only mode checks every 15 seconds. Short changes can be missed.
  Notifications from the macOS dynamic store vary by VPN provider. A
  follow-up check runs about ten seconds after an environment event.
- **Export Report…** saves counts, categories, mode, relative times and
  the number of recognized running clients to a text file you choose.
  Account names, realm names, application names, cache IDs, paths, network
  addresses and raw command errors are excluded. Review it before sharing.
  The report records when an optional check ran and omits its results.
  The last 80 events stay in memory. **Clear…** discards this history.

Opening the menu displays the last completed observation. **Check Again** is
a fresh read. Other software can still change the default. For the earliest
possible observation use the standalone command below before starting a
configured menu app.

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
account explicitly. KerbScope cannot issue or renew a ticket.

## Open an application with a checked ticket

1. Set the preferred realm for the service and open **Applications**.
2. Choose Safari, Google Chrome, Microsoft Edge, Firefox, Windows App or
   SAP GUI. Use **Add Application…** for another signed local application.
   The first launch asks you to review the path, signed identifier and
   publisher. Applications must be installed locally under Applications or
   the supported macOS system directories.
3. KerbScope verifies the publisher and installation, warns about a
   running client and checks the ticket before opening the app. A launch
   can switch the default even when periodic switching is off. If several
   valid accounts match, confirm the active account or cancel and select
   the intended one in the menu.
4. Verify the sign-in inside the client. A changed default also affects
   other applications and remains in effect if macOS cannot open the app.
   Launches from Finder and the Dock bypass KerbScope.

**Choose Installation** changes a built-in selection. **Forget Application**
removes an approval. Built-in profiles stay in the menu. A stored path
from 0.3.0 must pass the new verification and approval before use. The
local preference contains the approved path, bundle identifier and signing
team. A signed update with the same identity can be used after revalidation.

### Example with SAP GUI for Java and Secure Login Client

Choose the realm configured for the service, then **Applications → SAP GUI**.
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

The timer stores cache identifiers, account comparison hashes and a deadline in local preferences so
it can resume after a restart. KerbScope checks the deadline on wake and
launch. It must be running to switch tickets.

## Notifications

Open **Settings…** in the menu bar and enable the alerts you want. New
alerts are off by default. Upgrading preserves your expiry setting, which is also
available as **Warn 10 minutes before expiry** in the main menu.

Use **Send Test Notification** to check delivery without changing tickets
or alert preferences. macOS can ask for permission on the first test or
when you enable an alert. If permission is denied, use **Open System
Settings** to allow notifications for KerbScope.

| Alert | When it appears |
| --- | --- |
| Kerberos ticket expiring soon | Ten minutes before the valid default ticket expires, or immediately if less time remains. Switching or renewing updates the pending warning. |
| Preferred ticket selected | After KerbScope verifies a change to the preferred non-Entra ticket, including before an application launch. |
| Microsoft Entra became the default | When a check detects a change from another realm to Entra outside KerbScope, even if automatic switching immediately corrects it. The first observation establishes a baseline. |
| Automatic switch failed | Once per problem, including a missing, expired or ambiguous target or a switch that could not be verified. Recovery resets the alert. |
| Temporary switch ended | When a temporary selection ends, including early returns. The previous ticket may be unavailable. |
| Application launch blocked | When an application or ticket check fails, or macOS cannot open the app. Cancelling the app picker or the running-client warning stays silent. |

Alerts are local and omit account names, realm names, cache identifiers
and command output. Event alerts require KerbScope to be running. The launch alert preserves the previous SAP-specific opt-in.

## Build and test

Use Xcode 16 or newer for Swift Testing. To build the DMG, use macOS 15 or
newer with Python 3.11+ on your PATH. The packaging script installs pinned
Python wheels into `build/dmg-env` and runs without Finder automation.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
python3 -I scripts/test-release.py
python3 -I scripts/test-sbom.py
scripts/build-app.sh 0.6.0
scripts/test-update.sh
scripts/build-dmg.sh
scripts/verify.sh
```

Local test builds use ad hoc signing without hardened runtime on the host
executable because they lack a signing team. Developer ID builds require
hardened runtime throughout. The scripts generate a universal
binary, the icon set, a Retina disk image and a ZIP. Verification mounts the
image read-only, checks the Applications link and both architectures, compares
both copies of the app and writes `build/SHA256SUMS.txt`. It never launches
KerbScope. Distribute the archives from `build/`. A cloud sync service may
add Finder metadata to the loose `build/KerbScope.app` after signing.

## Sign and notarize locally

Use a Developer ID Application certificate with its private key in your
keychain. Create a [notarytool profile](https://developer.apple.com/documentation/technotes/tn3147-migrating-to-the-latest-notarization-tool)
once. Enter the app-specific password at the prompt.

```bash
xcrun notarytool store-credentials KerbScope --apple-id "you@example.com" --team-id "TEAMID"
```

Run these commands in order. The first submission covers the app in the ZIP.
The second covers the signed disk image containing that same stapled app.

```bash
export SIGN_ID="Developer ID Application: Your Name (TEAMID)"
export NOTARY_PROFILE=KerbScope
export APPLE_TEAM_ID="YOURTEAMID"
export EXPECTED_VERSION="0.6.0"
scripts/build-app.sh "$EXPECTED_VERSION"
scripts/notarize.sh app
scripts/build-dmg.sh
scripts/notarize.sh dmg
scripts/verify.sh --notarized
```

## GitHub Actions

Read the [release security guide](docs/release-security.md) first. It covers
the separate build and signing jobs, local tests and disabled rule templates.
Signed builds require the tested commit to be the current tip of `main`.
Pull requests, pushes to `main` and regular manual runs produce test artifacts.
Configure these seven secrets in the **release-signing** environment for
distribution builds. Restrict its deployment branches and tags to `main` and
trusted release tags (`v*`).

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE_P12` | Base64-encoded Developer ID Application certificate and private key exported as a password-protected .p12 |
| `MACOS_CERTIFICATE_PASSWORD` | Password for the .p12 export |
| `MACOS_SIGN_IDENTITY` | Full Developer ID Application identity from `security find-identity -v -p codesigning` |
| `APPLE_ID` | Apple Account email |
| `APPLE_TEAM_ID` | Developer team ID for the certificate |
| `APPLE_APP_PASSWORD` | App-specific password for notarization |
| `SPARKLE_PRIVATE_KEY` | Dedicated Sparkle Ed25519 signing key matching the public key in Info.plist |

For a full rehearsal, run **Build KerbScope** on `main` with **Sign and
notarize** enabled. Enter a version such as `0.6.0` and supply a public
recipient certificate for an encrypted download. Without a recipient the
workflow verifies the signed files and skips uploading them. Pushing
a tag such as `v1.2.3` publishes a GitHub Release after Apple accepts both
submissions, the tickets are stapled and verified, and Gatekeeper accepts
the app and disk image. The release includes the DMG, ZIP, signed update
feed and checksums, CycloneDX SBOM, source revision and license notices.
A failed check stops publication.

## License

MIT
