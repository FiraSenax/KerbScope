# Security policy

Security fixes target the [latest stable KerbSwitch release](https://github.com/FiraSenax/kerbswitch/releases/latest).
If you encounter a problem on an older version, include its version number
in your report. Backports are not guaranteed.

## Report a vulnerability

[Submit a private vulnerability report](https://github.com/FiraSenax/kerbswitch/security/advisories/new).
If the form is unavailable, [open an issue](https://github.com/FiraSenax/kerbswitch/issues/new)
asking only for a private contact channel. Keep all details out of public issues
and pull requests.

Include the KerbSwitch and macOS versions, the expected and observed behavior,
the potential impact and steps to reproduce with synthetic data. Never send
passwords, tickets, keytabs, signing keys or raw command output, even privately.
Remove account names, realms, cache IDs, internal hosts and paths from examples.

## Protect local information

The ticket menu can reveal account names. Local preferences may contain
realm names, temporary cache identifiers and approved application paths.
Changing the default can affect other apps in the same macOS session.
Use read-only diagnostics when investigating. The timeline stays in memory.
Review any exported report before sharing it, since event timing and counts
can still reveal activity.
