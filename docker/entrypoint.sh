#!/usr/bin/env bash
# playwright-slim-ci entrypoint. Runs under tini (PID 1) and then exec's the
# command, so signals reach your test runner directly.
#
#   docker run --rm IMAGE doctor          # print a diagnostic report and exit
#   PWSLIM_DOCTOR=1 docker run IMAGE ...  # print the report to stderr, then run the command
set -euo pipefail

VERSIONS_FILE=/etc/playwright-slim-ci/versions

free_mb() {
  # Prints the free space of a mount in MiB, or nothing if it cannot be read.
  df -Pk "$1" 2>/dev/null | awk 'NR==2 { printf "%d", $4 / 1024 }'
}

doctor() {
  echo "== playwright-slim-ci doctor =="
  if [[ -r "$VERSIONS_FILE" ]]; then
    sed 's/^/  /' "$VERSIONS_FILE"
  fi
  echo "  user=$(id -un 2>/dev/null || echo '?') uid=$(id -u) gid=$(id -g)"
  echo "  HOME=${HOME:-unset}"
  echo "  PLAYWRIGHT_BROWSERS_PATH=${PLAYWRIGHT_BROWSERS_PATH:-unset}"
  local shm tmp
  shm=$(free_mb /dev/shm)
  tmp=$(free_mb /tmp)
  echo "  /dev/shm free=${shm:-unknown} MiB  /tmp free=${tmp:-unknown} MiB"
  if [[ ! -w /tmp ]]; then
    echo "  WARNING: /tmp is not writable; Chromium uses it for shared memory and profiles"
  elif [[ -n "$shm" && "$shm" -lt 512 ]]; then
    echo "  note: small /dev/shm is fine for Playwright (it passes --disable-dev-shm-usage),"
    echo "        but custom launchers should use --ipc=host or --shm-size=1g"
  fi
  if [[ -d "${PLAYWRIGHT_BROWSERS_PATH:-/ms-playwright}" ]]; then
    echo "  browsers:"
    find "${PLAYWRIGHT_BROWSERS_PATH:-/ms-playwright}" -mindepth 1 -maxdepth 1 -type d -printf '    %f\n' 2>/dev/null | sort
    if [[ ! -r "${PLAYWRIGHT_BROWSERS_PATH:-/ms-playwright}" ]]; then
      echo "  WARNING: browsers path is not readable by uid $(id -u)"
    fi
  fi
  local fonts
  fonts=$(fc-list : family 2>/dev/null | wc -l || true)
  echo "  font families=${fonts}"
  echo "== end doctor =="
}

# Arbitrary UIDs (OpenShift, `docker run --user 12345`) often get HOME=/ or a
# HOME they cannot write to. Chromium and npm both need a writable HOME.
if [[ -z "${HOME:-}" || "${HOME}" == "/" || ! -w "${HOME}" ]]; then
  export HOME=/tmp
fi

if [[ "${1:-}" == "doctor" ]]; then
  doctor
  exit 0
fi

if [[ "${PWSLIM_DOCTOR:-0}" == "1" ]]; then
  doctor >&2
fi

if [[ $# -eq 0 ]]; then
  set -- bash
fi

exec "$@"
