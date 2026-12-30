# 2. Sparkle for updates

Date: 2026-12-10
Status: Accepted

## Context

Bilby is distributed outside the App Store, as a notarized DMG on GitHub Releases and through a Homebrew cask, so it has to update itself. An updater downloads code and replaces the running app: it needs signature checks, an installer that works inside the App Sandbox, and years of edge cases. The project allows a third-party dependency only with an ADR.

## Decision

Use Sparkle 2, pinned exactly (2.11.2 today), added with Swift Package Manager to the app target only. `BilbyKit` stays free of dependencies.

- The update is the notarized DMG itself, signed with an EdDSA key. One file serves the download page, Sparkle and Homebrew.
- The appcast is served by GitHub Pages at `https://cassidy321.github.io/bilby/appcast.xml`, so nothing depends on a domain.
- Release candidates are appcast items in the `beta` channel. The app opts in with the `IncludeTestVersions` user default until the Settings window exists.

Alternatives considered:
- An updater of our own: too much security-critical code (signature checks, a sandboxed installer) for no gain.
- The App Store: excluded by the product (direct distribution of a developer tool).
- Homebrew only: users who install the DMG would never be updated.

## Consequences

- The App Sandbox needs `SUEnableInstallerLauncherService` in the Info.plist and the `com.apple.security.temporary-exception.mach-lookup.global-name` entitlement for `$(PRODUCT_BUNDLE_IDENTIFIER)-spks` and `-spki`.
- The app has `com.apple.security.network.client`, which the transcription engines need anyway, so Sparkle's Downloader service stays off.
- `xcodebuild -exportArchive` with the `developer-id` method re-signs Sparkle's XPC services and helpers; nothing is signed by hand.
- The EdDSA private key lives in the maintainer's login keychain and in the `release` environment. Losing it means every user has to reinstall by hand once.
- `SUVerifyUpdateBeforeExtraction` checks the signature of the DMG before anything opens it.
- GitHub's Dependabot alerts miss recent Sparkle advisories, so `scripts/ci/check-sparkle.sh` reads them from the Sparkle repository, on every push to `main`, every Monday and before a release is built.
- Sparkle is bumped by hand, after reading its release notes, and checked in a release candidate.
