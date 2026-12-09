#!/usr/bin/env bash
#
# Write one Podman auth file for each mirror-registry robot.
#
# oc-mirror stores a single login per registry host. ops_dev, ops_qa, and
# ops_prod share host:8443, so each robot needs its own file. Pass that file
# to mirror-to-registry.sh with --authfile and the matching --prefix.
# Leave oc_mirror_config.authfile set to the OpenShift pull secret.
#
# Quay shows a robot token only when the robot is created or regenerated.
# scripts/create-quay-robots.sh writes these files from that response. For
# robots that already exist, this script prompts for the saved tokens:
#
#   scripts/create-quay-authfiles.sh
#
# The prompt input is not printed. A token file can be used instead. Lines
# are "<organization> <token>". This is how create-quay-robots.sh passes
# tokens without putting them on the command line.
#
#   MIRROR_REGISTRY_HOSTNAME   default: mirror-registry-ntv2f.eastus.cloudapp.azure.com
#   MIRROR_REGISTRY_PORT       default: 8443
#   MIRROR_REGISTRY_ORGS       default: ops_dev ops_qa ops_prod
#   MIRROR_REGISTRY_ROBOT      default: mirror
#   MIRROR_REGISTRY_AUTH_DIR   default: $HOME
#   MIRROR_REGISTRY_TOKEN_FILE optional "<organization> <token>" lines
#
# Files are named $MIRROR_REGISTRY_AUTH_DIR/.quay-<organization>.json
# and are mode 0600. For the default organizations those paths are
# $HOME/.quay-ops_dev.json, $HOME/.quay-ops_qa.json, and
# $HOME/.quay-ops_prod.json.
#
set -euo pipefail

echo "Step 1: Read the registry address and the robot name."
HOSTNAME_FQDN="${MIRROR_REGISTRY_HOSTNAME:-mirror-registry-ntv2f.eastus.cloudapp.azure.com}"
PORT="${MIRROR_REGISTRY_PORT:-8443}"
ORGS="${MIRROR_REGISTRY_ORGS:-ops_dev ops_qa ops_prod}"
ROBOT="${MIRROR_REGISTRY_ROBOT:-mirror}"
AUTH_DIR="${MIRROR_REGISTRY_AUTH_DIR:-$HOME}"
TOKEN_FILE="${MIRROR_REGISTRY_TOKEN_FILE:-}"
registry="${HOSTNAME_FQDN}:${PORT}"
echo "  Registry: ${registry}"
echo "  Robot short name: ${ROBOT}"
echo "  Organizations: ${ORGS}"
echo "  Auth directory: ${AUTH_DIR}"

if [[ ! "$ROBOT" =~ ^[a-z][a-z0-9_-]*$ ]]; then
  echo "MIRROR_REGISTRY_ROBOT must be a lowercase Quay robot short name." >&2
  exit 1
fi

echo "Step 2: Check python3 is installed."
if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to write the auth files." >&2
  exit 1
fi
echo "  Found $(command -v python3)"

mkdir -p "$AUTH_DIR"

token_for() {
  local org=$1
  if [[ -n "$TOKEN_FILE" ]]; then
    python3 -c 'import sys
org, path = sys.argv[1], sys.argv[2]
found = ""
with open(path) as fh:
    for line in fh:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        name, sep, token = line.partition(" ")
        if not sep:
            name, sep, token = line.partition("\t")
        if name == org:
            found = token.strip()
sys.stdout.write(found)
' "$org" "$TOKEN_FILE"
    return
  fi
  local token
  read -r -s -p "  Token for ${org}+${ROBOT}: " token
  printf '\n' >&2
  printf '%s' "$token"
}

write_auth() {
  local org=$1
  local token=$2
  local dest="${AUTH_DIR}/.quay-${org}.json"
  local tmp
  tmp=$(mktemp "${AUTH_DIR}/.quay-${org}.json.XXXXXX")
  chmod 600 "$tmp"
  if ! printf '%s' "$token" | python3 -c 'import base64, json, sys
org, robot, registry, dest = sys.argv[1:5]
token = sys.stdin.read()
if not token:
    sys.exit(2)
user = "%s+%s" % (org, robot)
auth = base64.b64encode(("%s:%s" % (user, token)).encode()).decode()
with open(dest, "w") as fh:
    json.dump({"auths": {registry: {"auth": auth}}}, fh)
    fh.write("\n")
' "$org" "$ROBOT" "$registry" "$tmp"; then
    rm -f "$tmp"
    echo "No token for ${org}+${ROBOT}." >&2
    exit 1
  fi
  chmod 600 "$tmp"
  mv "$tmp" "$dest"
  echo "  Wrote ${dest}"
}

echo "Step 3: Write one auth file per organization."
for org in $ORGS; do
  token=$(token_for "$org")
  write_auth "$org" "$token"
  token=""
done

echo "Step 4: Auth files are ready."
echo "  oc_mirror_config.authfile stays the OpenShift pull secret."
for org in $ORGS; do
  echo "  scripts/mirror-to-registry.sh --vars ocp4_22_variables.yml --authfile ${AUTH_DIR}/.quay-${org}.json --prefix ${org}"
done
