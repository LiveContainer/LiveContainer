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
  failure does not block an otherwise valid release. If a public GitLab project has no
  description or avatar, use a bounded, plain-text README summary and conventional
  app icon files (app/ or repository root). These optional file requests are
  token-free, same-project, and never follow README links.
- `GitProviderAPI` and `GitTokenStore` keep optional credentials in separate
  Keychain items and scope them to provider API calls. Download and icon requests
  do not receive these credentials. Private repos and self-hosted GitLab are
  outside this feature's scope.
- `GitReleaseSources` stores canonical source URLs and receipts using the
  existing defaults keys. A signed source install records the bundle identifier
  and the packaged version. An app installed from Files can be linked explicitly.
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
  byte-integrity check, not publisher attestation. GitLab links generally
  do not expose a digest. Extraction uses the upstream IPA unpacker.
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
- With DroidDeck 0.3.24 listed as the latest release, manually replace it with a 0.3.21 IPA. Sources should show installed 0.3.21 next to latest 0.3.24 and offer Update. If this is the first install from Files and no receipt exists, use “Link Installed App” on the DroidDeck IPA card once. This links a known bundle ID and does not install anything.
- Update and return to Sources; the update indication should clear. An uninstalled app, a mismatched bundle ID, and a different IPA variant must not inherit the update indication.
- A direct URL is associated with the release metadata only when it matches the selected asset URL exactly. If no checksum was published or the exact asset couldn't be verified, the tracked install uses the existing missing-checksum prompt.
- Manic EMU v2.0.2 ships `ManicEMU.v2.0.2.SideloadJIT.ipa`; v2.1.0 changes the version in the filename and also offers Watch and TV variants. Verify that only `ManicEMU.v2.1.0.SideloadJIT.ipa` shows Update. Its bundle ID must still satisfy the existing install guard.
