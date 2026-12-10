#!/usr/bin/env bash

set -euo pipefail

OUT="${1:?usage: appcast.sh <output-dir>}"
: "${GH_TOKEN:?}" "${GITHUB_REPOSITORY:?}"

stable="$(gh release list --repo "${GITHUB_REPOSITORY}" --exclude-drafts --exclude-pre-releases --limit 1 \
  --json tagName --jq '.[0].tagName // empty')"
candidate="$(gh release list --repo "${GITHUB_REPOSITORY}" --exclude-drafts --limit 30 \
  --json tagName,isPrerelease --jq '[.[] | select(.isPrerelease)][0].tagName // empty')"

mkdir -p "${OUT}"
{
  echo '<?xml version="1.0" encoding="utf-8"?>'
  echo '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
  echo '  <channel>'
  echo '    <title>Bilby</title>'
  echo '    <link>https://cassidy321.github.io/bilby/appcast.xml</link>'
  for tag in ${stable} ${candidate}; do
    gh release download "${tag}" --repo "${GITHUB_REPOSITORY}" --pattern appcast-item.xml --output -
  done
  echo '  </channel>'
  echo '</rss>'
} > "${OUT}/appcast.xml"

cat "${OUT}/appcast.xml"
