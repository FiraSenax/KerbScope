# Validate Platform SSO diagnostics

## Synthetic coverage

[ProviderValidationTests](../Tests/KerbScopeCoreTests/ProviderValidationTests.swift)
feeds invented status reports and ticket caches to the parser and JSON exporter.
It checks attribution across three extensions, missing fields, conflicting
identifiers, changes across a reset marker and removal of identifying data.
These fixtures cannot establish how a deployed extension behaves on a given
macOS version.

[Kerberos configuration tests](../Tests/KerbScopeCoreTests/KerberosConfigurationTests.swift)
separate login mappings from user import results, including contradictory
flags. [Shared settings tests](../Tests/KerbScopeCoreTests/SharedKerberosSettingsTests.swift)
cover missing flags, invalid realms and partial results.
[Software and export tests](../Tests/KerbScopeCoreTests/SoftwareSnapshotTests.swift)
cover product matching, both optional checks and export restrictions.

## Field checks still pending

Use authorized test accounts. For each applicable row, repeat the check on
two distinct macOS versions supported by that deployment. Record the app
build, macOS major version, provider family and outcome privately. Use
**Pending** for untested combinations and **Unavailable** for evidence the
provider or OS does not expose.

| Deployment | What to check | Field status |
|---|---|---|
| Microsoft Entra, cloud only | A confirmed cloud import can match its cache. An absent AD import should show **Not reported**. | Pending |
| Microsoft Entra, hybrid | Compare cloud and AD imports, local validity and the default independently. An ambiguous match for the default cache leaves its source **Unmapped**. | Pending |
| Okta Verify | Compare registration and session readings. A realm name alone cannot establish ticket origin. | Pending |
| Omnissa Workspace ONE | Check the extension and available session fields. Missing import results must leave attribution open. | Pending |
| No reported configuration | Check that an empty configuration and an unreadable status produce distinct findings. | Pending |

1. Start **Read-Only Diagnostics…**. Open **Platform SSO Status…**, wait
   for a reading and compare registration with **Users & Groups**. Keep
   the inspector open.
2. Choose **Mark Now** and then **Refresh Status** after a normal sign-in
   or refresh. A marker exercises timing without requiring a
   password change. A later receipt alone cannot confirm a new sign-in.
   Record a real reset separately only if one was already planned.
3. Compare **Kerberos configuration** with the expected cloud and AD
   mappings. Compare **Check Settings** with the deployed Kerberos SSO
   extension profile separately. Record missing values as unavailable.
   A listed source and a successful import can coexist with an expired cache.
4. In **Health**, use **Check Software** to compare recognized SSO and VPN
   clients with known installations. Check activity independently.
5. If management permits, choose **Export → Export Validation Report…**
   in Diagnostics. The preview uses a fresh reading. Check the categories
   against the inspector and allow for changes between reads. With a
   missing extension identifier or a provider change, verify that the
   earlier reading and relative login times are withheld.
6. In a new preview both options should be off. Try each separately and
   together. Verify that deselecting a check removes its results and that
   no account, realm, server address or path appears.
7. Cancel the preview unless local retention is approved. The JSON is
   unencrypted. Keep raw reports, screenshots, names and identifiers out
   of public issues. Close the inspector to clear the comparison. Restore
   switching with **Resume Switching…** only if it was active before testing.

See the [report guide](usage.md#export-a-validation-report) and
[managed export rules](management.md) for details.
