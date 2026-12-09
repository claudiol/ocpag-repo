#!/usr/bin/env bash
#
# Create the Dev, QA, and Prod organizations in the mirror registry.
#
# The mirror-registry installer creates the init user and does not create
# these organizations. mirror-to-registry.sh publishes into
# <registry>/<organization>/<repository>, so each organization must exist
# before the first push.
#
#   export MIRROR_REGISTRY_PASSWORD='the-init-user-password'
#   scripts/create-quay-organizations.sh
#
# Defaults match the Azure VM used with ocp4_22_variables.yml.
#
#   MIRROR_REGISTRY_HOSTNAME  default: mirror-registry-ntv2f.eastus.cloudapp.azure.com
#   MIRROR_REGISTRY_PORT      default: 8443
#   MIRROR_REGISTRY_USER      default: init
#   MIRROR_REGISTRY_PASSWORD  required
#   MIRROR_REGISTRY_ORGS      default: ops_dev ops_qa ops_prod
#
set -euo pipefail

echo "Step 1: Read the registry address and the organization list."
HOSTNAME_FQDN="${MIRROR_REGISTRY_HOSTNAME:-mirror-registry-ntv2f.eastus.cloudapp.azure.com}"
PORT="${MIRROR_REGISTRY_PORT:-8443}"
INIT_USER="${MIRROR_REGISTRY_USER:-init}"
ORGS="${MIRROR_REGISTRY_ORGS:-ops_dev ops_qa ops_prod}"
registry="${HOSTNAME_FQDN}:${PORT}"
echo "  Registry: https://${registry}"
echo "  User: ${INIT_USER}"
echo "  Organizations: ${ORGS}"

echo "Step 2: Check the init user password is set."
if [[ -z "${MIRROR_REGISTRY_PASSWORD:-}" ]]; then
  echo "Set MIRROR_REGISTRY_PASSWORD to the password from the mirror-registry install." >&2
  exit 1
fi
echo "  Password is set. It will not be printed."

echo "Step 3: Check curl and python3 are installed."
for cmd in curl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "$cmd is required to call the Quay API." >&2
    exit 1
  fi
  echo "  Found $(command -v "$cmd")"
done

cookie=$(mktemp)
signin_body=$(mktemp)
signin_json=$(mktemp)
org_body=$(mktemp)
org_json=$(mktemp)
trap 'rm -f "$cookie" "$signin_body" "$signin_json" "$org_body" "$org_json"' EXIT

# Quay stores the CSRF token in the session. Sign-in replaces that session,
# so the token from before login is rejected. Fetch again after sign-in and
# keep the Set-Cookie from that response.
fetch_csrf() {
  local body
  body=$(curl -sk -b "$cookie" -c "$cookie" "https://${registry}/csrf_token")
  python3 -c 'import json,sys; print(json.load(sys.stdin)["csrf_token"])' <<<"$body"
}

echo "Step 4: Sign in to https://${registry}."
csrf=$(fetch_csrf)
python3 -c 'import json,os,sys; json.dump({"username": sys.argv[1], "password": os.environ["MIRROR_REGISTRY_PASSWORD"]}, open(sys.argv[2], "w"))' \
  "$INIT_USER" "$signin_json"
signin_code=$(curl -sk -o "$signin_body" -w '%{http_code}' \
  -b "$cookie" -c "$cookie" \
  -H "Content-Type: application/json" \
  -H "X-Requested-With: XMLHttpRequest" \
  -H "X-CSRF-Token: ${csrf}" \
  --data-binary @"$signin_json" \
  "https://${registry}/api/v1/signin")
if [[ "$signin_code" != "200" ]]; then
  echo "Sign-in failed with HTTP ${signin_code}." >&2
  cat "$signin_body" >&2
  echo >&2
  exit 1
fi
csrf=$(fetch_csrf)
echo "  Signed in."

echo "Step 5: Create the organizations."
for org in $ORGS; do
  python3 -c 'import json,sys; json.dump({"name": sys.argv[1]}, open(sys.argv[2], "w"))' \
    "$org" "$org_json"
  code=$(curl -sk -o "$org_body" -w '%{http_code}' \
    -b "$cookie" -c "$cookie" \
    -H "Content-Type: application/json" \
    -H "X-Requested-With: XMLHttpRequest" \
    -H "X-CSRF-Token: ${csrf}" \
    --data-binary @"$org_json" \
    "https://${registry}/api/v1/organization/")
  if [[ "$code" == "201" ]]; then
    echo "  Created ${org}."
  elif [[ "$code" == "400" ]]; then
    echo "  ${org} already exists."
  else
    echo "Creating ${org} failed with HTTP ${code}." >&2
    cat "$org_body" >&2
    echo >&2
    exit 1
  fi
done

echo "Step 6: Organizations are ready."
echo "  Push Dev with: scripts/mirror-to-registry.sh --vars ocp4_22_variables.yml --prefix ops_dev"
echo "  Promote the same bundle with --prefix ops_qa or --prefix ops_prod."
