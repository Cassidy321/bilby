import argparse
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont

FAMILY = "Bilby Rounded"
POSTSCRIPT = "BilbyRounded"
UNICODES = "U+0020-007E,U+00A0-017F,U+0300-0304,U+0306-030C,U+0327-0328,U+2000-2025,U+2027-206F,U+20AC"
ASCENT = 975
DESCENT = 218


def names(weight, version):
    full = f"{FAMILY} {weight}"
    regular = {1: full, 2: "Regular", 16: FAMILY, 17: weight}
    bold = {1: FAMILY, 2: "Bold"}
    return {
        **(bold if weight == "Bold" else regular),
        3: f"{version};{POSTSCRIPT}-{weight}",
        4: full,
        5: f"Version {version}",
        6: f"{POSTSCRIPT}-{weight}",
    }


def reduce(source, weight):
    font = TTFont(source, recalcTimestamp=False)
    options = subset.Options()
    options.name_IDs = ["*"]
    options.hinting = False
    options.drop_tables += ["vhea", "vmtx"]
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=subset.parse_unicodes(UNICODES.replace("U+", "")))
    subsetter.subset(font)
    for name, text in names(weight, f"{font['head'].fontRevision:.3f}").items():
        font["name"].setName(text, name, 3, 1, 0x409)
    font["hhea"].ascent, font["hhea"].descent, font["hhea"].lineGap = ASCENT, -DESCENT, 0
    metrics = font["OS/2"]
    metrics.sTypoAscender, metrics.sTypoDescender, metrics.sTypoLineGap = ASCENT, -DESCENT, 0
    metrics.usWinAscent, metrics.usWinDescent = ASCENT, DESCENT
    return font


parser = argparse.ArgumentParser()
parser.add_argument("source", type=Path)
parser.add_argument("output", type=Path)
arguments = parser.parse_args()
for weight in ("Medium", "Bold"):
    font = reduce(arguments.source / f"MPLUSRounded1c-{weight}.ttf", weight)
    font.save(arguments.output / f"{POSTSCRIPT}-{weight}.ttf")
