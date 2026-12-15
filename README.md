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
- Launch at login (via `SMAppService`)
- CLI mode for scripts: `KerbSwitch.app/Contents/MacOS/KerbSwitch --ensure CORP.EXAMPLE.COM`
- No network access, no privileges, no secrets touched: it only calls
  `/usr/bin/klist --list-all --json` and `/usr/bin/kswitch --cache=…`

## Install

1. Download `KerbSwitch.zip` from Releases, unzip, move `KerbSwitch.app` to `/Applications`.
2. The app is ad-hoc signed, not notarized. On first start either right-click and pick
   **Open**, or run:
   ```
   xattr -dr com.apple.quarantine /Applications/KerbSwitch.app
   ```
3. Click the key icon, click your on-prem ticket, enable
   **Keep preferred realm as default** and **Launch at login**.

After the default changes, restart apps that cache the ticket or the
credential they derived from it.

## Build

Needs only the Xcode Command Line Tools (macOS 13+).

```
swift test
scripts/build-app.sh 0.1.0      # -> build/KerbSwitch.app, build/KerbSwitch.zip
```

Set `SIGN_ID="Developer ID Application: …"` to sign with a real certificate,
and `BUNDLE_ID` to change the bundle identifier.

## License

MIT
