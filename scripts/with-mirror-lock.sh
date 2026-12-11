#!/usr/bin/env bash
#
# Run one oc-mirror job at a time against a shared cache.
#
# oc-mirror keeps a local registry inside cache_dir. Two jobs using that
# directory at once can corrupt it. This takes an exclusive lock on
# <cache_dir>/oc-mirror.lock for the duration of the command. The cache
# directory is read from the variables file, so every z-stream that points
# at the same cache waits on the same lock.
#
#   scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
#     ansible-playbook generate.yml -e @ocp4_22_variables.yml
#
set -euo pipefail

if [[ $# -lt 4 || "$1" != "--vars" || "$3" != "--" ]]; then
  echo "Usage: scripts/with-mirror-lock.sh --vars VARIABLES.yml -- COMMAND [ARG ...]" >&2
  exit 1
fi

vars=$2
shift 3

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to read oc_mirror_config.cache_dir." >&2
  exit 1
fi
if ! command -v flock >/dev/null 2>&1; then
  echo "flock is required to lock the oc-mirror cache." >&2
  exit 1
fi

cache=$(python3 -c 'import sys, yaml
data = yaml.safe_load(open(sys.argv[1]))
cache = (data.get("oc_mirror_config") or {}).get("cache_dir")
if not cache:
    sys.exit(1)
sys.stdout.write(cache)
' "$vars") || {
  echo "oc_mirror_config.cache_dir is missing from ${vars}." >&2
  exit 1
}

mkdir -p "$cache"
exec 9>"${cache}/oc-mirror.lock"
if ! flock -n 9; then
  echo "Another oc-mirror is using ${cache}. Waiting for ${cache}/oc-mirror.lock."
  flock 9
fi
echo "Cache lock acquired: ${cache}/oc-mirror.lock"
"$@"
