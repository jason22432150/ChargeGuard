# CG-P07-007 — 簽署與發行安全檢查
前置 CI #67 (47525283096) success; 432 XCTest methods. 8 new Python tests.
## Implemented
Read-only audit of existing P07-002 package, matching manifest and file digests before/after. Strict allowlist of current Info.plist keys; no SMPrivilegedExecutables or extra keys. Inspect executable (not distribution bundle signature) with codesign display, entitlements and strict verification; require ad hoc signature with no entitlements and valid executable signature, or explicit unsigned diagnostic. Unknown/unexpected signed identity rejected. Hardened runtime flag observation only, not assurance. No distribution certificate, private key or keychain enumeration. otool -L linkage classification, private frameworks/relative/other paths flagged for review; no raw paths in summary. Does not resolve LC_RPATH, dynamic loads, actual API use, certificate trust, revocation or Gatekeeper. Text parsing is SDK/tool output dependent; unrecognized output rejected. No execution of audited binary, no signing, upload, notarization, network operation, installer or DMG. Existing CI package build headless self-check separate. SHA256 and unsigned manifest not authenticity; local file races and toolchain trust not eliminated. All release/physical authority flags false. CI checks on generated package, not a release candidate.
## Operator
After CI passes, using already verified package directory from pinned source and normal macOS account:
```bash
python3 -B scripts/audit-dev-package.py --expected-commit REVIEWED_FULL_SHA --package "$package"
```
Replace reviewed SHA and set package to actual package directory; command verifies files then observes executable signing and linkage, prints JSON only. Does not change app, system, certificates or permissions. Do not interpret a successful audit as Apple approval.
## Proposed direct distribution path (not approved)
1. Owner chooses stable reverse-DNS ID, licensing, Developer ID Application certificate/team, installation path and distribution channel. Current org.chargeguard.development remains unchanged; no automatic preference migration. No credential in source or CI. 
2. Rebuild from reviewed commit; choose separate native artifacts vs universal after both architecture tests. No privileged helper bundled. Use minimum required entitlements (candidate empty for read-only app), Hardened Runtime, secure timestamp; no get-task-allow, disabling library validation, unsigned executable memory or SIP/Gatekeeper changes.
3. Sign release app (not this dev package), verify strict bundle signature and expected designated requirement/team/identifier. Independently review resolved dependencies, SDK, deployment target, software inventory and source/license provenance; no third-party Swift package dependencies currently, not proof of vulnerability absence. Existing pinned checkout and read-only CI permissions retained. 
4. Build DMG from approved staged content; sign as appropriate, submit through notarytool using protected credentials, review notary log and staple accepted ticket, validate on clean Mac using Gatekeeper. No notary submission, ticket or DMG created in this task. Verify both downloaded artifact hashes and actual signed bundle identity; do not disable Gatekeeper or SIP.
5. Require real GUI/telemetry/performance/system permission acceptance and explicit release approval. Actual permission request/login registration stay disabled. All 10 release blockers in report and all 9 separate physical control gates remain open.
Apple official references:
- https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution
- https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/
- https://developer.apple.com/documentation/bundleresources/diagnosing-issues-with-entitlements
- https://developer.apple.com/documentation/technotes/tn3161-inside-code-signing-certificates/
Next P07-008 physical control eligibility review. No owner identity, paid developer account, distribution license, release channel or signing credentials assumed.
