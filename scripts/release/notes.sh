#!/usr/bin/env bash

set -euo pipefail

TAG="${1:?usage: notes.sh <tag> [changelog]}"
CHANGELOG="${2:-CHANGELOG.md}"
: "${DRAFT?}"

display="${TAG#v}"
base="${display%%-rc.*}"

if [ "${display}" != "${base}" ]; then
  echo "Release candidate of ${base}, for testing."
  echo
  printf '%s\n' "${DRAFT}" | awk '/^## \[/ { n++ } n == 1'
  exit 0
fi

section="$(awk -v version="${base}" '
  /^## \[/ {
    if (found) exit
    if (index($0, "## [" version "]") == 1) { found = 1; next }
  }
  found { print }
' "${CHANGELOG}")"

if [ -z "$(printf '%s' "${section}" | tr -d '[:space:]')" ]; then
  echo "::error file=${CHANGELOG}::no section [${base}] in ${CHANGELOG}" >&2
  exit 1
fi

printf '%s\n' "${section}"
