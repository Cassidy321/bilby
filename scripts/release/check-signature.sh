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

entitlements="$(codesign -d --entitlements - --xml "${APP}" 2>/dev/null)"
if grep -q "get-task-allow" <<< "${entitlements}"; then
  echo "The app still has the get-task-allow entitlement" >&2
  failed=1
fi
if [ "$(plutil -extract 'com\.apple\.security\.device\.audio-input' raw - <<< "${entitlements}")" != "true" ]; then
  echo "The app cannot use the microphone: com.apple.security.device.audio-input is missing" >&2
  failed=1
fi
for text in NSMicrophoneUsageDescription NSAudioCaptureUsageDescription; do
  if [ -z "$(plutil -extract "${text}" raw "${APP}/Contents/Info.plist" 2>/dev/null)" ]; then
    echo "Missing from Info.plist, so macOS will not ask: ${text}" >&2
    failed=1
  fi
done
exit "${failed}"
