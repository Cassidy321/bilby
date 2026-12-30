#!/usr/bin/env bash

set -euo pipefail

RESOLVED="Bilby.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
ADVISORIES="${1:-}"

pinned="$(jq -r '.pins[] | select(.identity == "sparkle") | .state.version // empty' "${RESOLVED}")"
if [[ ! "${pinned}" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
  echo "Sparkle is not pinned to a release in ${RESOLVED}: ${pinned:-no version}" >&2
  exit 1
fi

if [ -z "${ADVISORIES}" ]; then
  ADVISORIES="$(mktemp)"
  gh api --paginate repos/sparkle-project/Sparkle/security-advisories > "${ADVISORIES}"
fi

fixes="$(jq -r '.[] | .ghsa_id as $id | .vulnerabilities[] | [$id, (.patched_versions // "")] | @tsv' "${ADVISORIES}")"
if [ -z "${fixes}" ]; then
  echo "No advisory of Sparkle could be read" >&2
  exit 1
fi

failed=0
while IFS=$'\t' read -r id patched; do
  fixed="$(grep -oE '[0-9]+(\.[0-9]+)+' <<< "${patched}" | sort -V | tail -n 1 || true)"
  if [ -z "${fixed}" ]; then
    echo "::warning::${id} has no fixed version, read https://github.com/sparkle-project/Sparkle/security/advisories/${id}"
  elif [ "$(printf '%s\n' "${pinned}" "${fixed}" | sort -V | head -n 1)" != "${fixed}" ]; then
    echo "::error::Sparkle ${pinned} has ${id}, fixed in ${fixed}"
    failed=1
  fi
done <<< "${fixes}"

if [ "${failed}" -eq 0 ]; then echo "Sparkle ${pinned} has every published security fix"; fi
exit "${failed}"
