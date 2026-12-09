# Contributing

## Setup

Xcode 27 on macOS 14.2 or later. Open `Bilby.xcodeproj` and run the `Bilby` scheme.

## Before opening a pull request

```sh
xcrun swift-format format --in-place --recursive Bilby
xcrun swift-format lint --strict --recursive Bilby
xcodebuild -project Bilby.xcodeproj -scheme Bilby -destination 'platform=macOS' build
```

## Pull requests

- Branch from `main` with a short prefixed name: `feat/`, `fix/`, `docs/`, `refactor/`, `test/`, `build/`, `ci/`, `chore/`.
- Title the pull request with [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/): `feat: add meeting import`, `fix(player): keep position after seek`.
- Pull requests are squash-merged; the title becomes the commit message.
- New dependencies need an architecture decision record in `docs/adr/` first.

## Reporting a security issue

See [SECURITY.md](SECURITY.md). Do not open a public issue.
