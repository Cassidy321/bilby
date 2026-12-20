#!/usr/bin/env bash

set -euo pipefail

DMG="${1:?usage: [CRITICAL=true] appcast-item.sh <dmg> <display-version> <build> <tag> [channel] < private-key}"
DISPLAY_VERSION="${2:?}"
BUILD="${3:?}"
TAG="${4:?}"
CHANNEL="${5:-}"
: "${RUNNER_TEMP:?}"

SIGN_UPDATE="${RUNNER_TEMP}/dd/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
KEY="$(cat)"
if [ -z "${KEY}" ]; then
  echo "The EdDSA private key was not supplied on stdin" >&2
  exit 1
fi

attributes="$(printf '%s' "${KEY}" | "${SIGN_UPDATE}" --ed-key-file - "${DMG}")"
url="https://github.com/Cassidy321/bilby/releases/download/${TAG}/$(basename "${DMG}")"
page="https://github.com/Cassidy321/bilby/releases/tag/${TAG}"

echo "    <item>"
echo "      <title>${DISPLAY_VERSION}</title>"
echo "      <link>${page}</link>"
echo "      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>"
echo "      <sparkle:version>${BUILD}</sparkle:version>"
echo "      <sparkle:shortVersionString>${DISPLAY_VERSION}</sparkle:shortVersionString>"
echo "      <sparkle:minimumSystemVersion>14.2</sparkle:minimumSystemVersion>"
if [ "${CRITICAL:-}" = "true" ]; then
  echo "      <sparkle:criticalUpdate></sparkle:criticalUpdate>"
fi
if [ -n "${CHANNEL}" ]; then
  echo "      <sparkle:channel>${CHANNEL}</sparkle:channel>"
fi
echo "      <enclosure url=\"${url}\" ${attributes} type=\"application/octet-stream\"/>"
echo "    </item>"
