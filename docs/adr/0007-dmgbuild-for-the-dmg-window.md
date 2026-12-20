# 7. dmgbuild for the DMG window

Date: 2026-12-20
Status: Accepted

## Context

The DMG opened as a bare Finder window: Applications on the left, Bilby on the right, no background. We want Bilby on the left, Applications on the right, a background in Bilby's identity and a fixed window size. Finder reads all of this from the volume's `.DS_Store`: the background picture (through an alias), the window bounds, the icon size and each icon's position. `hdiutil` cannot write it. The release runs on a GitHub Actions runner, and the DMG must stay APFS compressed with lzfse (`ULFO`), then be signed, notarized and stapled. The project allows a new dependency only with an ADR, even a build-time one.

## Decision

Build the DMG with [dmgbuild](https://github.com/dmgbuild/dmgbuild) 2.0.0, a build-time Python tool. It never ships in the app.

- `scripts/release/dmg.sh` creates a throwaway virtual environment and installs dmgbuild and its two dependencies, `ds_store` and `mac_alias`, from `scripts/release/dmg/requirements.txt`, pinned by version and SHA-256 hash, wheels only.
- `scripts/release/dmg/settings.py` holds the layout: a 640 × 432 window (400 pt of content under the title bar), 128 pt icons, Bilby at (176, 196) and Applications at (464, 196), APFS and `ULFO`.
- The background is `scripts/release/dmg/background.svg`, rendered to `background.png` and `background@2x.png`, which are committed. dmgbuild joins them into one HiDPI TIFF with `tiffutil`.
- The release workflow pins Python 3.13 with `actions/setup-python`, since dmgbuild needs Python 3.11 or later and the system Python is 3.9.
- Signing, notarization and stapling of the DMG are unchanged and run after dmgbuild.

Alternatives considered:
- `create-dmg` (shell): it sets the layout by scripting Finder with AppleScript. On a CI runner that needs a Finder session and the Automation permission, and timing-dependent UI scripting is what we keep out of CI.
- `appdmg` (Node): writes the `.DS_Store` without Finder, but adds Node to a Swift release.
- Writing the `.DS_Store` ourselves: an undocumented binary format with an alias record inside. Too much code for one file.

## Consequences

- With a background picture, Finder draws icon labels in black whatever the system appearance. The background has to stay light behind the labels.
- The background adds about 1 MB to the DMG, so to every download and update.
- dmgbuild 2.0 uses `diskutil image`, which needs a recent macOS on the build machine. The image format is the same as before; the window was only checked in Finder on the macOS of the build machine.
- To change the background, edit the SVG, render both PNGs with `rsvg-convert background.svg -w 640 -o background.png` and `-w 1280 -o background@2x.png`, then build a DMG and look at it in Finder in light and dark mode.
- dmgbuild is bumped by hand: new versions and hashes in `requirements.txt`, then a release candidate.
