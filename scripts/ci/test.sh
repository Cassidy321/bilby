#!/usr/bin/env bash

set -euo pipefail

: "${1:?usage: test.sh <xcodebuild arguments>}"

SECONDS_ALLOWED="${SECONDS_ALLOWED:-600}"
SECONDS_SAMPLED=3

is_running() {
  kill -0 "${pid}" 2> /dev/null
}

report_stuck_tests() {
  local test report
  echo "::error::The tests were still running after ${SECONDS_ALLOWED} s"
  for test in $(pgrep -x xctest || true); do
    report="$(mktemp)"
    sample "${test}" "${SECONDS_SAMPLED}" -mayDie -file "${report}" > /dev/null || true
    echo "::group::Threads of xctest ${test}"
    cat "${report}"
    echo "::endgroup::"
  done
}

xcodebuild "$@" &
pid=$!
deadline=$((SECONDS + SECONDS_ALLOWED))
while is_running && [ "${SECONDS}" -lt "${deadline}" ]; do sleep 1; done

if is_running; then
  report_stuck_tests
  pkill -x xctest || true
  kill "${pid}" 2> /dev/null || true
  wait "${pid}" || true
  exit 1
fi

wait "${pid}"
