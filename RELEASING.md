# Releasing

Pushing a `v*` tag runs `.github/workflows/release.yml`: it builds, signs and notarizes the app, checks that it starts, publishes the DMG on GitHub Releases, updates the Sparkle appcast on GitHub Pages and, for a stable version, the Homebrew cask.

- `vX.Y.Z-rc.N` is a release candidate: a GitHub pre-release whose notes are the `git-cliff` draft, and an appcast item in the `beta` channel.
- `vX.Y.Z` is a stable release: a GitHub release whose notes are the reviewed `CHANGELOG.md` section, an appcast item without a channel, and `Casks/bilby.rb` in `Cassidy321/homebrew-tap`.

## Release candidate

1. `main` is green, on both the CI and Release build workflows. Release build compiles the Release configuration for Apple silicon and Intel, checks that it starts, runs the audio ring tests with the thread sanitizer, and fails if Sparkle lacks a published security fix.
2. `git cliff --tag vX.Y.Z-rc.N --strip header | awk '/^## \[/{n++} n==1'` lists what the release brings.
3. `git tag vX.Y.Z-rc.N && git push origin vX.Y.Z-rc.N`, on a commit that has no other version tag: GitHub Pages ignores a second deployment of the same commit, so the appcast would never list the version. A pushed tag cannot be moved or deleted; use the next number.
4. The Release workflow is green. A job cancelled because no `xcode-27` runner picked it up is re-run with `gh run rerun <run-id> --failed`. If "Check that the app starts" fails, nothing is published: its log has the exit code and the crash report, or the size of the windows found when the main one is missing.
5. The pre-release has `Bilby-X.Y.Z-rc.N.dmg` and `appcast-item.xml`, and `https://cassidy321.github.io/bilby/appcast.xml` lists the new item.

## Testing a release candidate

- [ ] Download the DMG with a browser, so it carries the quarantine flag.
- [ ] `spctl --assess --type open --context context:primary-signature -v Bilby-X.Y.Z-rc.N.dmg` reports `source=Notarized Developer ID`.
- [ ] Drag Bilby to Applications and open it: macOS shows only its first-open prompt.
- [ ] About Bilby shows the version and the build number.
- [ ] The window opens in English and French, in light and dark appearance.
- [ ] Install the previous release candidate in /Applications, open it with `open -a /Applications/Bilby.app --args -IncludeTestVersions YES`, then Check for Updates… finds the next release candidate, installs it and relaunches.

## Stable release

1. Pull request `chore(release): X.Y.Z`: `git cliff --tag vX.Y.Z --strip header | awk '/^## \[/{n++} n==1'` gives a draft, then the `## [X.Y.Z] - YYYY-MM-DD` section of `CHANGELOG.md` is written by hand for users: what they can do now, what was fixed, in plain words, without pull request numbers or internal changes.
2. The section is reviewed in the pull request. The release notes on GitHub are this section, word for word; the workflow fails if it is missing.
3. After the merge: `git tag vX.Y.Z && git push origin vX.Y.Z`.
4. The release is public, the appcast lists it, and the cask has the new version and checksum.
5. `brew update && brew install --cask cassidy321/tap/bilby` installs it.

## Every year

- The Developer ID certificate and the App Store Connect API key stored in the `release` environment are still valid.
- The `HOMEBREW_TAP_TOKEN` of the `release` environment is still valid: a fine-grained token limited to `Cassidy321/homebrew-tap`, with Contents set to read and write. The current one expires on 2027-12-29.
- Sparkle is on its latest stable version.
