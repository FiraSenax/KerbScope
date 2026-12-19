<img src="Resources/AppIcon.png" align="right" width="96" alt="KerbScope">

# KerbScope

KerbScope is a macOS menu bar app for troubleshooting Kerberos and Platform SSO.
See which Kerberos ticket is the default, track changes when your Mac wakes up,
and switch between work accounts.

**[Download for Mac](https://github.com/FiraSenax/KerbScope/releases/latest/download/KerbScope.dmg)** · [Release notes](https://github.com/FiraSenax/KerbScope/releases/latest) · [User guide](docs/usage.md)

## Install

Requires macOS 13 or later on Apple silicon or Intel.

**Coming from KerbSwitch?** Turn off **Launch at login** if enabled, quit
KerbSwitch and move it out of Applications first. KerbScope keeps your
preferences. You can re-enable **Launch at login** after the upgrade.

Open the DMG, drag **KerbScope** into **Applications**, then launch it.
Look for the three dog heads in the menu bar.

## Troubleshoot a sign-in

If single sign-on fails in your browser or SAP GUI after a VPN reconnect,
compare the ticket state before and after the reconnect.

1. Choose **Start Read-Only Diagnostics…** to pause ticket switching.
2. While sign-in works, choose **Compare → Save Reference**.
3. Reconnect to the VPN. If sign-in fails, click **Mark Problem** or press **⌃⌥⌘M**.
4. Open **Incidents** to compare the default ticket before and after the
   reconnect. Check **Timeline** for nearby network and application events.

Closing the window keeps switching and update checks paused. When you’re
done, choose **Resume Switching…** or **End Diagnostics…** if your
organization requires read-only mode.

## More ways to use KerbScope

- [Check Platform SSO](docs/usage.md#check-platform-sso) for registration, session expiry and Kerberos configuration.
- [Identify relevant software](docs/usage.md#check-software) for an SSO or VPN investigation.
- [Choose a default ticket](docs/usage.md#choose-a-default) or [switch temporarily](docs/usage.md#temporary-switches).
- [Get notified](docs/usage.md#notifications) before a ticket expires.
- [Export a diagnostic report](docs/usage.md#reading-and-sharing-observations) with product names excluded by default.
- [Deploy with Intune or Jamf](docs/management.md) and check which settings macOS enforces.

[Security](SECURITY.md) · [Build from source](docs/building.md) · [MIT license](LICENSE)
