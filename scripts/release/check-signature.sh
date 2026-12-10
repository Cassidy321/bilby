#!/usr/bin/env bash

set -euo pipefail

APP="${1:?usage: check-signature.sh path/to/Bilby.app path/to/Bilby.dmg}"
DMG="${2:?usage: check-signature.sh path/to/Bilby.app path/to/Bilby.dmg}"
TEAM_ID="PUT85L6FVD"

codesign --verify --deep --strict --verbose=2 "${APP}"
assessment="$(spctl --assess --type execute --verbose=4 "${APP}" 2>&1 || true)"
echo "${assessment}"
grep -q "source=Notarized Developer ID" <<< "${assessment}"
xcrun stapler validate "${APP}"

assessment="$(spctl --assess --type open --context context:primary-signature --verbose=4 "${DMG}" 2>&1 || true)"
echo "${assessment}"
grep -q "source=Notarized Developer ID" <<< "${assessment}"
xcrun stapler validate "${DMG}"

failed=0
while IFS= read -r -d '' file; do
  file -b "${file}" | grep -q "Mach-O" || continue
  details="$(codesign -dv "${file}" 2>&1)"
  if ! grep -q "^TeamIdentifier=${TEAM_ID}$" <<< "${details}" || ! grep -q "flags=.*runtime" <<< "${details}"; then
    echo "Not signed with team ${TEAM_ID} and the hardened runtime: ${file}" >&2
    failed=1
  fi
done < <(find "${APP}/Contents" -type f -perm +111 -print0)

if codesign -d --entitlements - --xml "${APP}" 2>/dev/null | grep -q "get-task-allow"; then
  echo "The app still has the get-task-allow entitlement" >&2
  failed=1
fi
exit "${failed}"
