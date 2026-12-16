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

The updater requires a signed feed for KerbScope and a newer stable version.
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

Diagnostics never run network probes automatically. **Check DNS** discloses
the preferred realm to the system resolver, possibly over multicast DNS
for local names. **Check clock** sends an HTTPS HEAD request to www.apple.com.
Results are hints and do not authenticate a domain controller. Optional test
outcomes and comparisons stay in memory and are excluded from exports.
The global problem marker registers one shortcut in read-only mode and
does not record keystrokes.

The **Platform SSO Status** window is separate from ticket diagnostics.
Opening it leaves automatic ticket switching unchanged. Check the displayed
configuration and session details before sharing a screenshot.

Update checks contact GitHub and its download infrastructure over HTTPS.
These services can observe the network address, request time and requested
files. System profiling is disabled. KerbScope sends no Kerberos tickets,
account names, realms or diagnostic reports as part of an update check.
