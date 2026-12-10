#!/usr/bin/env bash

set -euo pipefail

: "${DISPLAY_VERSION:?}" "${SIGNING_IDENTITY:?}" "${KEYCHAIN:?}" "${RUNNER_TEMP:?}"
: "${APPLE_API_KEY:?}" "${APPLE_API_ISSUER:?}" "${APPLE_API_KEY_PATH:?}"

APP="${RUNNER_TEMP}/export/Bilby.app"
DMG="${RUNNER_TEMP}/Bilby-${DISPLAY_VERSION}.dmg"

notarize() {
  local result status id
  result="$(xcrun notarytool submit "$1" --key "${APPLE_API_KEY_PATH}" --key-id "${APPLE_API_KEY}" \
    --issuer "${APPLE_API_ISSUER}" --wait --timeout 1h --output-format json)"
  status="$(printf '%s' "${result}" | plutil -extract status raw -o - -)"
  id="$(printf '%s' "${result}" | plutil -extract id raw -o - -)"
  echo "Notarization of $(basename "$1"): ${status} (${id})"
  if [ "${status}" != "Accepted" ]; then
    xcrun notarytool log "${id}" --key "${APPLE_API_KEY_PATH}" --key-id "${APPLE_API_KEY}" \
      --issuer "${APPLE_API_ISSUER}"
    exit 1
  fi
}

ditto -c -k --keepParent "${APP}" "${RUNNER_TEMP}/Bilby.zip"
notarize "${RUNNER_TEMP}/Bilby.zip"
xcrun stapler staple "${APP}"

STAGE="${RUNNER_TEMP}/dmg"
rm -rf "${STAGE}"
mkdir -p "${STAGE}"
ditto "${APP}" "${STAGE}/Bilby.app"
ln -s /Applications "${STAGE}/Applications"
hdiutil create -volname Bilby -srcfolder "${STAGE}" -fs APFS -format ULFO -ov "${DMG}"

codesign --sign "${SIGNING_IDENTITY}" --keychain "${KEYCHAIN}" --timestamp "${DMG}"
notarize "${DMG}"
xcrun stapler staple "${DMG}"

echo "DMG=${DMG}" >> "${GITHUB_ENV}"
