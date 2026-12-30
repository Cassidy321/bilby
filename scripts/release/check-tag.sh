#!/usr/bin/env bash

set -euo pipefail

TAG="${1:?usage: check-tag.sh <tag>}"

commit="$(git rev-parse --verify "refs/tags/${TAG}^{commit}")"
others="$(git tag --list 'v*' --points-at "${commit}" | grep -vxF "${TAG}" || true)"
if [ -n "${others}" ]; then
  echo "::error::${TAG} is on the same commit as ${others//$'\n'/, }: GitHub Pages would not publish its appcast"
  exit 1
fi
