<img src="Resources/AppIcon.png" width="112" alt="Cerberus with two switching arrows">

# KerbSwitch

A tiny macOS menu bar app that shows your Kerberos tickets and lets you choose
which one is the **default credential**, and keeps it that way.

## Why

With Microsoft Entra Platform SSO (Company Portal SSO extension), a Mac often
holds two Kerberos TGTs:

```
* jane.doe\@example.com@KERBEROS.MICROSOFTONLINE.COM   <- default (Entra, cloud)
  JDOE@CORP.EXAMPLE.COM                                 <- on-prem Active Directory
```

Browsers pick the right ticket by themselves, but many tools only use the
**default** credential cache: GSSAPI/SNC clients for desktop apps, command-line
tools, database and ERP clients. With the Entra ticket as default, they ask the
cloud KDC for a service ticket for an SPN that only exists in the on-prem realm,
and single sign-on fails.

The manual fix is `kswitch` or Ticket Viewer's "Set as Default", but macOS
puts the Entra ticket back as default on every login or ticket renewal.
KerbSwitch does that switch for you.

## Features

- Menu bar list of all credential caches with expiry; the default is checked
- Click a ticket to make it the default (same as `kswitch`)
- **Preferred realm** + **Keep preferred realm as default**: re-applies your
  choice every 30 s and after wake/unlock, so renewals don't break SSO
- Warning icon when the preferred realm is available but not default
- **Switch Temporarily** for 15, 30 or 60 minutes, with **Return Now** to end early
- **Settings…** with six optional macOS alerts and a test notification
- **Switching Status** explains missing or expired tickets and offers **Check Again**
- **SAP GUI** checks your preferred ticket before opening SAP GUI for Java
- Launch at login (via `SMAppService`)
- CLI mode for scripts: `KerbSwitch.app/Contents/MacOS/KerbSwitch --ensure CORP.EXAMPLE.COM`
- Ticket selection uses the local macOS commands `/usr/bin/klist --list-all --json`
  and `/usr/bin/kswitch --cache=…`. KerbSwitch needs no passwords or administrator access.

## Install

Requires macOS 13 or later on Apple silicon or Intel.

1. Open `KerbSwitch.dmg` from [Releases](https://github.com/FiraSenax/kerbswitch/releases)
   and drag KerbSwitch into Applications. You can also extract `KerbSwitch.zip`
   and move the app there.
2. Launch KerbSwitch from Applications. Look for the three dog heads in the menu
   bar. A slash means no tickets are available. An exclamation mark warns that a
   valid ticket for your preferred realm is available but isn't the default.
3. Choose your on-prem ticket. To keep it selected across logins, enable
   **Keep preferred realm as default** and **Launch at login**.

After the default changes, restart apps that cache the ticket or the
credential they derived from it.

## Open SAP GUI with the right ticket

If you have both Entra and on-premises tickets, start with the realm your
SAP system uses for SSO. The [SAP Community walkthrough](https://community.sap.com/t5/technology-blog-posts-by-members/setting-the-default-kerberos-credential-in-macbook-credential-cache/ba-p/14306359)
describes this setup.

1. In **Preferred realm**, choose the realm used by SAP, such as `CORP.EXAMPLE.COM`.
   Clicking a ticket in the main menu also updates this preference.
2. Choose **SAP GUI → Open SAP GUI**. The first time, select your SAP GUI for
   Java app, usually under **Applications → SAP Clients**. KerbSwitch remembers
   the location. Use **Choose SAP GUI…** to change it.
3. KerbSwitch checks the current default, switches if needed and verifies
   the selected cache and account before opening SAP GUI. This works even
   with automatic switching off. The new default stays in effect for other
   apps too. Launches from Finder or the Dock skip this check.

For missing or expired tickets, the alert offers **Open Ticket Viewer**.
If a temporary switch conflicts, use **Return Now** or wait for it to end.
When several valid tickets match and none is the default, choose one in
the main menu first. In this case automatic switching waits for your
choice and the `--ensure` command exits with an error.

If KerbSwitch detects a running SAP GUI or Secure Login Client, it warns
that SAP may still be using an earlier ticket. It cannot inspect their
internal caches or confirm an SAP sign-in. To start fresh, cancel, save
your work, quit both apps and retry from KerbSwitch.

## Temporary switches

Choose **Switch Temporarily**, a valid ticket and a duration. The preferred
realm stays unchanged. KerbSwitch keeps that specific cache selected until
the timer ends or the ticket expires. With automatic switching enabled it
then resumes the preferred realm. In manual mode it restores the previous
ticket if still valid and the temporary ticket is still the default.
A normal click on a ticket ends the timer and saves the new preference.

The timer stores cache identifiers and a deadline in local preferences so
it can resume after a restart. KerbSwitch checks the deadline on wake and
launch. It must be running to switch tickets.

## Notifications

Open **Settings…** in the menu bar and enable the alerts you want. New
alerts are off by default. Upgrading preserves your expiry setting, which is also
available as **Warn 10 minutes before expiry** in the main menu.

Use **Send Test Notification** to check delivery without changing tickets
or alert preferences. macOS can ask for permission on the first test or
when you enable an alert. If permission is denied, use **Open System
Settings** to allow notifications for KerbSwitch.

| Alert | When it appears |
| --- | --- |
| Kerberos ticket expiring soon | Ten minutes before the valid default ticket expires, or immediately if less time remains. Switching or renewing updates the pending warning. |
| Preferred ticket selected | After KerbSwitch verifies a change to the preferred non-Entra ticket, including before an SAP GUI launch. |
| Microsoft Entra became the default | When a check detects a change from another realm to Entra outside KerbSwitch, even if automatic switching immediately corrects it. The first observation establishes a baseline. |
| Automatic switch failed | Once per problem, including a missing, expired or ambiguous target or a switch that could not be verified. Recovery resets the alert. |
| Temporary switch ended | When a temporary selection ends, including early returns. The previous ticket may be unavailable. |
| SAP GUI launch blocked | When the Kerberos check prevents opening SAP GUI. Cancelling the app picker or the running-client warning stays silent. |

Alerts are local and omit account names, realm names, cache identifiers
and command output. Event alerts require KerbSwitch to be running. SAP
sign-in must be verified inside SAP GUI.

## Build and test

Use Xcode 16 or newer for Swift Testing. To build the DMG, use macOS 15 or
newer with Python 3.11+ on your PATH. The packaging script installs pinned
Python wheels into `build/dmg-env` and runs without Finder automation.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
scripts/build-app.sh 0.1.0
scripts/build-dmg.sh
scripts/verify.sh
```

Local test builds use ad hoc app signing. The scripts generate a universal
binary, the icon set, a Retina disk image and a ZIP. Verification mounts the
image read-only, checks the Applications link and both architectures, compares
both copies of the app and writes `build/SHA256SUMS.txt`. It never launches
KerbSwitch. Distribute the archives from `build/`. A cloud sync service may
add Finder metadata to the loose `build/KerbSwitch.app` after signing.

## Sign and notarize locally

Use a Developer ID Application certificate with its private key in your
keychain. Create a [notarytool profile](https://developer.apple.com/documentation/technotes/tn3147-migrating-to-the-latest-notarization-tool)
once. Enter the app-specific password at the prompt.

```bash
xcrun notarytool store-credentials KerbSwitch --apple-id "you@example.com" --team-id "TEAMID"
```

Run these commands in order. The first submission covers the app in the ZIP.
The second covers the signed disk image containing that same stapled app.

```bash
export SIGN_ID="Developer ID Application: Your Name (TEAMID)"
export NOTARY_PROFILE=KerbSwitch
scripts/build-app.sh 0.1.0
scripts/notarize.sh app
scripts/build-dmg.sh
scripts/notarize.sh dmg
scripts/verify.sh --notarized
```

## GitHub Actions

Pull requests, pushes to `main` and regular manual runs produce test artifacts.
Configure these six secrets in the **release-signing** environment for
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

For a full rehearsal, run **Build KerbSwitch** on `main` with **Sign and
notarize** enabled. Optionally enter a version such as `0.2.0` to identify
the test build. This uploads artifacts to the workflow run only. Pushing
a tag such as `v1.2.3` publishes a GitHub Release after Apple accepts both
submissions, the tickets are stapled and verified, and Gatekeeper accepts
the app and disk image. The release includes the DMG, ZIP and SHA-256 checksums.
A failed check stops publication.

## License

MIT
