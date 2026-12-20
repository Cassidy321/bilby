#!/usr/bin/env bash

set -euo pipefail

APP="${1:?usage: dmg.sh path/to/Bilby.app path/to/Bilby.dmg}"
DMG="${2:?usage: dmg.sh path/to/Bilby.app path/to/Bilby.dmg}"
HERE="$(cd "$(dirname "$0")" && pwd)"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

python3 -m venv "${WORK}/venv"
"${WORK}/venv/bin/pip" install --quiet --disable-pip-version-check --no-deps --only-binary :all: \
  --require-hashes --requirement "${HERE}/dmg/requirements.txt"

rm -f "${DMG}"
"${WORK}/venv/bin/dmgbuild" --settings "${HERE}/dmg/settings.py" \
  -D "app=${APP}" -D "background=${HERE}/dmg/background.png" Bilby "${DMG}"
