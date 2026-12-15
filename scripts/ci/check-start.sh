#!/usr/bin/env bash

set -euo pipefail

APP="${1:?usage: check-start.sh path/to/Bilby.app}"
: "${CI:?check-start.sh opens the real meetings and keys of the Mac it runs on, so it only runs in CI}"

SECONDS_ALIVE=10
SECONDS_TO_STOP=5
SECONDS_FOR_REPORT=20
REPORTS="${HOME}/Library/Logs/DiagnosticReports"
MAIN_WINDOW="$(dirname "$0")/main-window.swift"

is_running() {
  kill -0 "${pid}" 2> /dev/null
}

wait_until_stopped() {
  local deadline=$((SECONDS + $1))
  while is_running && [ "${SECONDS}" -lt "${deadline}" ]; do sleep 0.2; done
  ! is_running
}

crash_report() {
  { find "${REPORTS}" -name 'Bilby*.ips' -newer "${launched}" 2> /dev/null || true; } | sort | tail -n 1
}

explain_stop() {
  local status=0 report="" deadline
  wait "${pid}" || status=$?
  echo "::error::Bilby stopped within ${SECONDS_ALIVE} s of its $1 launch, with exit code ${status}"
  if [ "${status}" -gt 128 ]; then
    deadline=$((SECONDS + SECONDS_FOR_REPORT))
    while report="$(crash_report)" && [ -z "${report}" ] && [ "${SECONDS}" -lt "${deadline}" ]; do sleep 1; done
  fi
  if [ -n "${report}" ]; then
    echo "${report}"
    cat "${report}"
  else
    echo "No crash report in ${REPORTS}"
  fi
}

check_launch() {
  "${APP}/Contents/MacOS/Bilby" &
  pid=$!
  if wait_until_stopped "${SECONDS_ALIVE}"; then
    explain_stop "$1"
    exit 1
  fi
  echo "Bilby is still running ${SECONDS_ALIVE} s after its $1 launch"
  if ! xcrun swift "${MAIN_WINDOW}" "${pid}"; then
    echo "::error::Bilby shows no main window ${SECONDS_ALIVE} s after its $1 launch"
    exit 1
  fi
  disown "${pid}"
  kill -TERM "${pid}"
  wait_until_stopped "${SECONDS_TO_STOP}" || kill -KILL "${pid}" 2> /dev/null || true
}

pid=""
launched="$(mktemp)"
trap 'kill -KILL "${pid}" 2> /dev/null || true; rm -f "${launched}"' EXIT

check_launch first
check_launch second
