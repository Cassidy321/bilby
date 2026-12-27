# 8. An embedded rounded font for titles and labels

Date: 2026-12-27
Status: Accepted

## Context

Set entirely in the system font, Bilby looks like any other Mac app. The redesign gives a rounded font to everything that names something (page, column and sheet titles, row titles, voice names, buttons) and leaves the system font to everything that is read (transcript, body text, details, fields). The font chosen is M PLUS Rounded 1c. macOS does not have it, and its files weigh 3.5 MB each because they contain Japanese.

## Decision

Ship two weights, Medium and Bold, reduced to Latin, in the resources of `BilbyUI`.

- **Source**: `ofl/mplusrounded1c` in [google/fonts](https://github.com/google/fonts/tree/d50d12f162efc7bde4ce60f64b03949c56c9f317/ofl/mplusrounded1c), commit `d50d12f162efc7bde4ce60f64b03949c56c9f317`, version 1.060.
  - `MPLUSRounded1c-Medium.ttf`, SHA-256 `8c4bf1b2b3ec7eb1956b0603197a95dafa5981e4b17053f7948d149ecc37972d`
  - `MPLUSRounded1c-Bold.ttf`, SHA-256 `c698330e24aadd0da80cab1f321eee9c052d41b66ef84e7e5379e81fb084a890`
- **Characters**: basic Latin, Latin-1, Latin Extended-A, general punctuation, € and the common combining accents, because macOS file names often store é as e and an accent. U+2026 is left out: this font centers its ellipsis at mid-height, so the system draws it instead.
- **Name**: the family becomes Bilby Rounded (`BilbyRounded-Medium`, `BilbyRounded-Bold`). A full copy of the original installed on the Mac can never be picked up instead of ours. The original copyright and license records stay in the files.
- **Line height**: the files declare an ascent of 975 and a descent of 218 per 1000 instead of their own 1075 and 320. With these values SwiftUI gives a line the same height as in the system font at each of our sizes. Rows, buttons and fields keep their height and their text stays centered, with no adjustment in any view.
- **Loading**: `RoundedFont` registers the files for the process the first time a style asks for one, so before the first text is drawn. Characters outside the subset go to the system font through a cascade list; without it, CoreText falls back to Helvetica. If a file is missing or refused, the system font replaces it and the error is logged.

The files were made once, by hand, with fonttools 4.69.1 on Python 3.13 in a throwaway environment, and are committed. Nothing runs at build time. The source folder holds the two files above:

```sh
uv venv --python 3.13 fonts-env
uv pip install --python fonts-env/bin/python fonttools==4.69.1
fonts-env/bin/python -I scripts/fonts/subset.py path/to/source BilbyKit/Sources/BilbyUI/Resources/Fonts
```

## License

The sources do not agree:

- The files Google Fonts publishes declare the SIL Open Font License 1.1 (name records 13 and 14), with the copyright "Copyright 2016 The Rounded M+ Project Authors." and no reserved font name. Google's page says the family is "now released under the SIL Open Font License".
- The [site of the original project](http://jikasei.me/font/rounded-mplus/license.html), Rounded M+, publishes it under the M+ FONT LICENSE, which allows any use, copy and distribution, modified or not.
- We found no trace of the author's agreement to the change.

Both licenses allow modifying the font and distributing it with an app. We use Google's version under the OFL its files declare, and ship the OFL text with the files' copyright line, followed by the original M+ notice and its address, in `BilbyUI/Licenses/BilbyRounded.txt`.

Alternatives considered:
- The system's rounded design (SF Pro Rounded): nothing to ship, but it is what the titles used before the redesign, and it still reads as the default Mac look.
- A paid font: rejected, not worth its price here, and its license would not suit a public repository.
- Embedding the full files: 7 MB for characters the system already draws.
- Subsetting during the build: a Python dependency in every build, for files that never change.

## Consequences

- About 220 KB more in the app, and a few milliseconds at launch to register the files.
- A name in Cyrillic, Greek or Japanese is drawn in the system font, next to Latin names in Bilby Rounded.
- macOS cannot thicken this font for people who ask for bold text. The two weights are fixed.
- Long titles are wider than in the system font.
- A new weight or character range means running the script again and checking the names with `RoundedFontTests`.
