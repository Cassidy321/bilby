# 9. Icons embedded from MingCute

Date: 2026-12-28
Status: Accepted

## Context

Bilby drew its icons with SF Symbols, like most Mac apps. Since the titles and labels are set in a rounded font (ADR 8), the system's icons no longer match the text next to them. The redesign takes all its icons from one library, MingCute: a round line that goes with the font and with the bars of the sound wave, and a drawing for each of our icons without approximation.

## Decision

Ship 34 SVG files in `Icons.xcassets`, in the resources of `BilbyUI`.

- **Source**: `assets/svg/core` in [mingcute-icons](https://github.com/mingcute-design/mingcute-icons/tree/9dc7d3ad074fb16477096a6a8109a6467d0e2fe3/assets/svg/core), commit `9dc7d3ad074fb16477096a6a8109a6467d0e2fe3`, version 3.1.0. `regular` holds the outlined icons, `filled` the solid ones.
- **Files**: copied as they are, neither redrawn nor cropped. Each image set is named after its role in Bilby and keeps the file name of the source, so `trash.imageset/delete_2.svg` leads back to `regular/system/delete_2.svg`.
- **Style**: outlined everywhere. Solid only for what plays sound (play, pause, volume) and for alerts and updates.
- **Drawing**: the images are templates, they take the color of the text, and stay vectors in the app. `Icon` is the only way to draw one. It takes a generated symbol, checked by the compiler, and the side of its square frame, from `IconSize`. The side is that of the 24-unit grid of the source, not of the ink inside it. Next to a text, the icon is centered on its capitals.
- **VoiceOver**: `Icon` is always hidden from it. The name comes from the text next to the icon, or from the label of the button when there is no text.

Two icons, `lock` and `external-link`, have no use in the app yet. They belong to the settings screens of the redesign.

What the system draws keeps the system's icons: the sidebar button in the title bar, the menu bar, the alerts.

## License

The repository is under the Apache License 2.0, read in its `LICENSE` file at this commit. It has no `NOTICE` file. We ship the text of the license with the address of the source in `BilbyUI/Licenses/MingCute.txt`. The files are not modified, so there is no change to state.

Alternatives considered:
- SF Symbols: nothing to ship, and they follow the weight of the text, but they are what gives Bilby the look of any other Mac app.
- A package of the library: thousands of icons and one more dependency, for 34 files that never change.
- An icon font: no names checked by the compiler, and VoiceOver can read its characters.

## Consequences

- The icons no longer thicken when the Mac is set to bold text, and no longer follow the weight of the text next to them.
- The icons in two colors (warning, error, update) now have one: the sign inside is cut out and shows the background.
- The volume icon has three drawings (off, up to half, above) instead of waves that fill with the level.
- The icons are drawn for a grid of 24 and mostly shown at 14, so their lines rarely fall on whole pixels. This shows on a screen that is not Retina.
- A new icon comes from the same commit, or from a newer one after checking the license again. Add its image set, then list it in `IconTests`.
