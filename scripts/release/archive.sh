#!/usr/bin/env bash

set -euo pipefail

: "${VERSION:?}" "${BUILD:?}" "${SIGNING_IDENTITY:?}" "${KEYCHAIN:?}" "${RUNNER_TEMP:?}"

TEAM_ID="PUT85L6FVD"

xcodebuild -project Bilby.xcodeproj -scheme Bilby -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "${RUNNER_TEMP}/dd" \
  -archivePath "${RUNNER_TEMP}/Bilby.xcarchive" \
  archive \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM="${TEAM_ID}" \
  CODE_SIGN_IDENTITY="${SIGNING_IDENTITY}" \
  OTHER_CODE_SIGN_FLAGS="--keychain ${KEYCHAIN}" \
  MARKETING_VERSION="${VERSION}" \
  CURRENT_PROJECT_VERSION="${BUILD}"

xcodebuild -exportArchive \
  -archivePath "${RUNNER_TEMP}/Bilby.xcarchive" \
  -exportOptionsPlist Config/ExportOptions.plist \
  -exportPath "${RUNNER_TEMP}/export"
