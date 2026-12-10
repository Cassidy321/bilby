#!/usr/bin/env bash

set -euo pipefail

TAG="${1:?usage: version.sh <tag> <build-number>}"
BUILD="${2:?usage: version.sh <tag> <build-number>}"

display="${TAG#v}"
if [[ "${display}" =~ ^([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  channel=""
  prerelease="false"
elif [[ "${display}" =~ ^([0-9]+\.[0-9]+\.[0-9]+)-rc\.[0-9]+$ ]]; then
  channel="beta"
  prerelease="true"
else
  echo "::error::${TAG} is neither vX.Y.Z nor vX.Y.Z-rc.N" >&2
  exit 1
fi

echo "version=${BASH_REMATCH[1]}"
echo "display=${display}"
echo "build=${BUILD}"
echo "channel=${channel}"
echo "prerelease=${prerelease}"
