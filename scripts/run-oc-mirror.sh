#!/usr/bin/env bash
#
# Run oc-mirror and show its progress while it is still running.
#
# Ansible's command and shell modules keep stdout until the task exits.
# oc-mirror can run for a long time and prints its own progress. This
# wrapper prints a status line immediately, then copies oc-mirror's output
# to the terminal as each line arrives.
#
#   scripts/run-oc-mirror.sh "Mirroring Red Hat operators" -- oc-mirror --v2 ...
#
set -euo pipefail

if [[ $# -lt 3 || "$2" != "--" ]]; then
  echo "Usage: scripts/run-oc-mirror.sh MESSAGE -- COMMAND [ARG ...]" >&2
  exit 1
fi

message=$1
shift 2

use_tty=false
if [[ -w /dev/tty ]] && bash -c 'printf "" >/dev/tty' >/dev/null 2>&1; then
  use_tty=true
fi

say() {
  if [[ "$use_tty" == true ]]; then
    printf '%s\n' "$1" | tee /dev/tty >/dev/null
  else
    printf '%s\n' "$1"
  fi
}

say "$message"
say "oc-mirror progress follows. This step can take a long time."

if [[ "$use_tty" == true ]]; then
  "$@" 2>&1 | tee /dev/tty
else
  "$@"
fi
