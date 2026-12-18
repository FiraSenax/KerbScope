# Security policy

Security fixes target the [latest stable KerbScope release](https://github.com/FiraSenax/KerbScope/releases/latest).
If you encounter a problem on an older version, include its version number
in your report. Backports are not guaranteed.

## Report a vulnerability

[Submit a private vulnerability report](https://github.com/FiraSenax/KerbScope/security/advisories/new).
If the form is unavailable, [open an issue](https://github.com/FiraSenax/KerbScope/issues/new)
asking only for a private contact channel. Keep all details out of public issues
and pull requests.

Include the KerbScope and macOS versions, the expected and observed behavior,
the potential impact and steps to reproduce with synthetic data. Never send
passwords, tickets, keytabs, signing keys or raw command output, even privately.
Remove account names, realms, cache IDs, internal hosts and paths from examples.

## Updates and recovery

If you use 0.4.0 or earlier, install the next release manually.
From 0.6.0, Developer ID builds in a writable local folder check
GitHub daily by default. In **Settings → Updates** you can turn checks off or
opt in to **Download and install on quit**. New checks and relaunches pause
during read-only diagnostics and active ticket operations.

The updater requires a signed KerbScope feed and a newer version.
Stable is the default channel. With [Release Candidates](docs/usage.md#try-a-release-candidate)
enabled, KerbScope also queries GitHub's public releases API for the most
recent 30 releases. The app builds a feed URL from a valid candidate tag and
requires the signed feed to identify the RC channel. A valid list with no
newer candidate or a superseding final release selects the stable feed.
Starting with 0.7.0-rc.3, KerbScope makes up to two retries after a
temporary failure. If the list remains unavailable or is invalid, KerbScope
reports the failure and stops that check.
The releases API cannot supply a new signing key or choose a download host.
Feed signature failures never expire. Recovery requires a trusted manual
installation if the signing key is lost.
It accepts a full ZIP of up to 50 MiB at the matching GitHub release URL.
Sparkle verifies the archive signature before extraction. See the
[release verification steps](docs/release-security.md) for manual downloads.

The app also checks a bundled list of revoked signing keys and tries to
refresh it from [the public list](https://github.com/FiraSenax/KerbScope/blob/main/Resources/revoked-update-keys.json).
A remote list can block an update key. It cannot authorize a replacement.
KerbScope remembers a revocation in local preferences. A missing or invalid
network response leaves existing protections in place, so an offline Mac can
miss a new revocation. Resetting preferences can erase the saved record.
An update already staged for installation on quit may still install after
a later revocation.

If you see a revocation warning or suspect a compromised update, stop using
in-app updates. Verify the replacement release and its signing identity
through a trusted channel, then install it manually. Report unexpected
signatures or changed release files privately.

## Protect local information

The ticket menu can reveal account names. Local preferences may contain
realm names, temporary cache identifiers and approved application paths.
Changing the default can affect other apps in the same macOS session.
Use read-only diagnostics when investigating. The timeline stays in memory.
Review any exported report before sharing it, since event timing and counts
can still reveal activity.
The optional JSON support bundle contains only the current read-only session
and incident comparisons. It is plaintext. Review the frozen preview before
saving to an approved location. The app creates a new file with owner-only
permissions on filesystems that support them. It never uploads the file.

**Renew Default Ticket…** and **Renew Ticket & Open…** ask for confirmation
before contacting the Kerberos server through macOS. KerbScope checks the
selected account, the local ticket-granting ticket and its renewable flag.
The application launch option may renew a preferred ticket in a different
cache. It requires a verified extension of that ticket's lifetime before
switching the default and checks the approved app again before opening it.
KerbScope runs `/usr/bin/kinit`
in renewal mode with the selected macOS cache and no interactive input.
Renewal can replace cached service tickets. There is no password fallback.
The app compares expiration times and keeps command output out of reports.

Diagnostics never run network probes automatically. **Check DNS** discloses
the preferred realm to the system resolver, possibly over multicast DNS
for local names. **Check clock** sends an HTTPS HEAD request to www.apple.com.
**Check TLS** sends a user-entered host name to the system resolver and
opens a TLS connection on TCP port 443. The server sees a connection and
the TLS server name. macOS can contact certificate services. KerbScope
sends no HTTP request or client identity during this check. Results are
hints and cannot authenticate a domain controller. Network test outcomes
and references saved in **Compare** stay in memory and are excluded from exports.
The global problem marker registers one shortcut in read-only mode and
does not record keystrokes.

The **Platform SSO Status** window is separate from ticket diagnostics.
Opening it leaves automatic ticket switching unchanged. Check the displayed
configuration and session details before sharing a screenshot.
**Open Users & Groups…** opens System Settings. macOS handles any sign-in
and token refresh. After opening Settings from this window, KerbScope
reads the status once on return. It compares reported receipt times and keeps
up to 12 readings until the window closes. The separate optional
expiry alert checks local macOS status every five minutes, at launch, on
wake and session activation. It retains only the alert decision between checks.

Starting with 0.7.1, the inspector and **Check SSO** match Platform SSO imports
against the local cache list in memory. Only categories and counts remain in
the mapping. A process-local comparison value helps detect changes of
provider or reported account. The optional expiry monitor does not request
the cache list. Closing the inspector clears its marker and comparison.

Only **[Export Validation Report…](docs/usage.md#export-a-validation-report)**
adds a fresh local SSO and ticket check to the support bundle data. It includes
status categories and counts. An active password reset marker adds its source,
relative login and token receipt timing, and any comparable prior state.
The file excludes accounts, provider identifiers, keys, token contents,
exact dates and raw command output. Review the frozen plaintext JSON before
saving. Closing the inspector cannot change a prepared preview or saved file.
Disabling exports or requiring summary-only exports blocks this report.

The validation report includes categorical Platform SSO login mappings
and user import flags. **Check Settings** in the Platform SSO inspector
asks `/usr/bin/app-sso` for configured realms and their shared Kerberos
settings. Up to four validated realm names are passed locally as command
arguments. They may be visible to local process monitors. Each validation
preview offers a separate, default-off check for these settings. Only
generic labels, flags, counts and availability are retained or included.
Realm names, server addresses and raw settings are excluded.

**Check Software** queries registered installations for a fixed set of SSO
and network clients. The validation preview has a separate, default-off
option to run this check and disclose recognized product names, categories,
installation hints and activity. The option resets for each report. Custom
names, raw process strings, bundle identifiers and paths are excluded.
Software presence can reveal organizational details. Review before sharing.
Detection never authorizes app launches or verifies an active session.

While the inspector is open it listens for three password change or sync
signals from the Kerberos SSO extension. [Distributed notifications are untrusted](https://developer.apple.com/documentation/foundation/distributednotificationcenter).
KerbScope ignores their payloads. A signal can suggest a comparison time.
It cannot trigger a check, change a ticket or confirm that a reset occurred.
KerbScope never asks for your password.

[Managed preferences](docs/management.md) can restrict ticket changes,
renewal, app launches, network diagnostics, notifications and exports in
KerbScope. The optional summary-only export removes history, counts and
timing. The application list checks the signed bundle ID and target realm.
Publisher verification and local approval still apply. Other apps and
system tools remain independent.

Managed read-only mode leaves updates available. A user-initiated diagnostic
session pauses them. When Intune manages updates, administrators are
responsible for distributing security fixes. Apply the policy before first
launch. An installer already staged by Sparkle can still run on quit.

Update checks contact GitHub and its download infrastructure over HTTPS.
These services can observe the network address, request time and requested
files. System profiling is disabled. KerbScope sends no Kerberos tickets,
account names, realms or diagnostic reports as part of an update check.
