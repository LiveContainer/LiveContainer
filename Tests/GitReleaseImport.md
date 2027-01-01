# Git release sources

Paste a public GitHub or GitLab repository URL in **Apps → + → Install from URL**
for a one-time import, or in **Sources → +** to track it. The picker shows IPA
assets from the provider's latest applicable release. Supported direct Git
release asset URLs also offer to save the repository. Nothing installs or
updates automatically. Other direct IPA links, manifests and AltStore JSON
sources still use their existing entry points.

## Maintainer notes

- `GitReleaseImport` defines the shared repository and asset models.
  `GitReleaseClient` handles GitHub releases and routes GitLab requests to
  `GitLabReleases`. GitLab's latest endpoint may include preview tags.
- `GitReleasePresentation` resolves optional repo metadata and icons. Metadata
  failure does not block an otherwise valid release. For missing descriptions, use a bounded, plain-text README summary on both
  providers. GitLab also looks for conventional app icon files (app/ or
  repository root) when no project avatar exists. These optional file requests are
  token-free, same-project, and never follow README links. Presentation refresh
  preserves previously valid fields and retries incomplete results after five
  minutes; complete data expires after one hour.
- `GitProviderAPI` and `GitTokenStore` keep optional credentials in separate
  Keychain items and scope them to provider API calls. Download and icon requests
  do not receive these credentials. Private repos and self-hosted GitLab are
  outside this feature's scope. Provider-specific cooldowns honor rate-limit
  headers; Git source refresh batches at most three sources at a time.
  Public project identity is revalidated for release lookups and cached only
  to avoid duplicate optional presentation requests.
- `GitReleaseSources` stores canonical source URLs and receipts using the
  existing defaults keys. Multiple independently installed bundles from one
  source retain separate receipts; an update still requires a unique matching
  variant. Legacy receipts are read in their original format and migrated on
  the next recorded install. A signed source install records the bundle identifier
  and the packaged version. The source UI does not offer manual linking; already
  recorded and uniquely matched receipts continue to drive update detection.
  The Sources add-on requests the current visible Apps snapshot; removed,
  hidden, and ambiguous duplicate installs do not produce update claims.
- For updates, prefer an exact filename. Otherwise match exactly one asset
  whose filename differs only by the release's numeric version token. The rest
  of the filename remains exact, including variant suffixes. Compare the
  current bundle version to a compatible numeric release tag; fall back to
  publication order only when the recorded installed version still matches.
  An unrecognizable filename or ambiguous variant requires explicit selection.
- `InstallContext` carries digest and optional receipt metadata from Apps or
  the Sources add-on. Keep it encoded across the add-on boundary; passing a
  Swift struct compiled into both modules would not be type-compatible.
- `IPAIntegrity` compares the published SHA-256 before extraction. A missing
  checksum prompts; a malformed or mismatched checksum blocks. This is a
  byte-integrity check, not publisher attestation. GitLab release links may publish an exact sibling IPA .sha256 file.
  Its content is bounded, token-free, and must contain a single SHA-256 with
  the expected filename (if provided). An unreadable published companion
  fails closed. Extraction uses the upstream IPA unpacker.
- When changing shared source files, keep them in both the SwiftUI and the
  Sources Add-on build targets. Test distribution assets belong on a separate
  branch, not in an upstream contribution.

## Review boundaries

This contribution leaves the shared IPA unpacker and SDK workarounds out of
scope. Git-specific code connects to the existing Apps, Sources and Settings
entry points without adding automatic downloads, installs or replacements.
A newer SDK can require an independent recursive-lock declaration fix in the
upstream checkout; do not mix that into feature review.

## Verification

On macOS from the repository root:

```sh
sh Tests/git-release-import.sh
# Optional network smoke checks, metadata only:
sh Tests/git-release-import.sh --gitlab --gitlab-ipa --droiddeck --manic
sh Tests/git-release-import.sh --gitlab-droiddeck
```

On an iPhone:
1. In Apps, use **Install from URL** with a public repository that has multiple
   IPA variants. Confirm long names wrap and the selection is accessible. Cancel
   once and check that nothing downloads.
2. Add `https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver` in Sources.
   Expand it, confirm the IPA is listed and the repo description appears, then
   check the missing-checksum prompt. Cancel if only testing the picker.
   This tests discovery, not whether the guest app can run in LiveContainer.
3. Test one trusted, known-compatible IPA with a published SHA-256 and confirm
   the source becomes tracked only when requested. Confirm the correct app is
   identified after a relaunch, and that canceling a replacement does not change
   its receipt.
4. With a test token on each provider, check Paste, Save, reopen and Remove.
   Confirm saved status refreshes immediately; don't include tokens in logs.
5. Recheck a regular AltStore JSON source, a direct IPA, and an existing
   `itms-services` install flow. Use a disposable test app for install checks.

### Direct download and manual-install regression

- On Apps → Install from URL, paste a tagged GitHub release IPA or a GitLab project release IPA. “Add to Sources” appears before Install. Enable it, install, and verify the repository appears in Sources. Plain HTTPS IPA links do not show that choice.
- With DroidDeck 0.3.24 listed as the latest release, manually replace it with a 0.3.21 IPA. Sources should show installed 0.3.21 next to latest 0.3.24 and offer Update. If no receipt exists, install from the verified Git source to establish the automatic association. No manual-link control is shown.
- Update and return to Sources; the update indication should clear. An uninstalled app, a mismatched bundle ID, and a different IPA variant must not inherit the update indication.
- Direct GitHub tagged/latest and GitLab project/generic package URLs resolve to a verified public release and its exact published asset. Latest aliases are downloaded using the resolved immutable tagged link, and pasted query parameters are not sent to download endpoints. Numeric GitLab project identity is verified through the provider API. If a direct Git release-like URL cannot be matched to verified release metadata, do not install it as an ordinary unverified direct link.
- Turn Add to Sources OFF, then ON, for a GitHub asset with a published SHA-256: both installs must enforce the same digest. Tracking only controls receipt creation. When verified metadata has no checksum, the existing warning appears regardless of tracking.
- Add https://github.com/zhuowei/WDBFontOverwrite to verify the transferred repository resolves to ginsudev/WDBFontOverwrite. Inspect release discovery only; guest compatibility is not implied.
- Paste https://gitlab.com/api/v4/projects/90847733/packages/generic/release-files/v0.4.0/DroidDeck.ipa and confirm it is recognized as a direct Git link rather than a repository. Add to Sources should be offered.
- Expand https://gitlab.com/Munzzyy/wren-ios to check its published Wren-unsigned.ipa.sha256 companion path. No installation is necessary to inspect metadata; an unavailable or malformed companion blocks rather than downgrades verification.
- Manic EMU v2.0.2 ships `ManicEMU.v2.0.2.SideloadJIT.ipa`; v2.1.0 changes the version in the filename and also offers Watch and TV variants. Verify that only `ManicEMU.v2.1.0.SideloadJIT.ipa` shows Update. Its bundle ID must still satisfy the existing install guard.

### GitLab project attachment regression

- Add https://gitlab.com/thepublic/bong-yeu and verify the latest release lists
  the exact legacy project attachment release asset.
- Add https://gitlab.com/elmtools/elmrelay-releases and verify the numeric
  project attachment resolves to the same project's tagged release alias.
- Paste the original published attachment links in Apps → Install from URL:
  Add to Sources is offered and checksum handling is independent of tracking.
  Attachment IDs must be exactly 32 hexadecimal characters; the owning public
  project and exact release asset URL must be verified via the provider API.
  Older attachments without a release tag cannot be resolved unless present in
  latest release metadata. Unpublished or ambiguous links fail safely.

### Source artwork and update association

- Source rows use published app artwork before repository/project avatars. Owner
  avatars are header-only, never substitute for app artwork. Release icons can
  explicitly match an IPA filename; a general repository app icon is used on an
  app card only for a single-asset release. For independently installed apps,
  a tracked unique bundle may reuse the existing Apps icon (bounded PNG).
- Git sources without artwork use a native readable initials tile in both light
  and dark appearances. No arbitrary images are downloaded or inferred from
  screenshots, filenames, unrelated apps, or owner avatars.
- Verify multiple Wrath IPA cards still appear independently and no source card
  exposes a manual linking button or sheet. GitHub, GitLab and AltStore source
  installs retain their existing verified update flow.
