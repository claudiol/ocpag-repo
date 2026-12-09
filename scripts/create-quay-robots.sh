#!/usr/bin/env bash
#
# Create a push robot in each mirror-registry organization and write its
# auth file.
#
# The robot token is in the create response and is not shown again. This
# script writes $HOME/.quay-<organization>.json from that response by calling
# scripts/create-quay-authfiles.sh. Each robot is added to a team with the
# admin role so it can create repositories in its organization and push.
#
#   export MIRROR_REGISTRY_PASSWORD='the-init-user-password'
#   scripts/create-quay-organizations.sh
#   scripts/create-quay-robots.sh
#
# Robots that already exist are left in place. Quay cannot return the old
# token. Run scripts/create-quay-authfiles.sh with the saved token, or
# replace the token:
#
#   scripts/create-quay-robots.sh --regenerate
#
# --regenerate invalidates the previous token for that robot.
#
#   MIRROR_REGISTRY_HOSTNAME   default: mirror-registry-ntv2f.eastus.cloudapp.azure.com
#   MIRROR_REGISTRY_PORT       default: 8443
#   MIRROR_REGISTRY_USER       default: init
#   MIRROR_REGISTRY_PASSWORD   required
#   MIRROR_REGISTRY_ORGS       default: ops_dev ops_qa ops_prod
#   MIRROR_REGISTRY_ROBOT      default: mirror
#   MIRROR_REGISTRY_TEAM       default: mirror
#   MIRROR_REGISTRY_AUTH_DIR   default: $HOME
#   MIRROR_REGISTRY_REGENERATE set to true, or pass --regenerate
#
set -euo pipefail

REGENERATE=false
if [[ "${MIRROR_REGISTRY_REGENERATE:-}" == "true" ]]; then
  REGENERATE=true
fi
for arg in "$@"; do
  case "$arg" in
    --regenerate) REGENERATE=true ;;
    -h|--help)
      sed -n '2,32p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown argument: ${arg}" >&2
      exit 1
      ;;
  esac
done

echo "Step 1: Read the registry address and the robot name."
HOSTNAME_FQDN="${MIRROR_REGISTRY_HOSTNAME:-mirror-registry-ntv2f.eastus.cloudapp.azure.com}"
PORT="${MIRROR_REGISTRY_PORT:-8443}"
INIT_USER="${MIRROR_REGISTRY_USER:-init}"
ORGS="${MIRROR_REGISTRY_ORGS:-ops_dev ops_qa ops_prod}"
ROBOT="${MIRROR_REGISTRY_ROBOT:-mirror}"
TEAM="${MIRROR_REGISTRY_TEAM:-mirror}"
registry="${HOSTNAME_FQDN}:${PORT}"
echo "  Registry: https://${registry}"
echo "  User: ${INIT_USER}"
echo "  Organizations: ${ORGS}"
echo "  Robot short name: ${ROBOT}"
echo "  Team: ${TEAM} (admin)"
if [[ "$REGENERATE" == "true" ]]; then
  echo "  Existing robot tokens will be replaced."
fi

if [[ ! "$ROBOT" =~ ^[a-z][a-z0-9_-]*$ ]]; then
  echo "MIRROR_REGISTRY_ROBOT must be a lowercase Quay robot short name." >&2
  exit 1
fi
if [[ ! "$TEAM" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]]; then
  echo "MIRROR_REGISTRY_TEAM must be a Quay team name." >&2
  exit 1
fi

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

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cookie=$(mktemp)
signin_body=$(mktemp)
signin_json=$(mktemp)
api_body=$(mktemp)
api_json=$(mktemp)
token_file=$(mktemp)
trap 'rm -f "$cookie" "$signin_body" "$signin_json" "$api_body" "$api_json" "$token_file"' EXIT
chmod 600 "$token_file"

fetch_csrf() {
  local body
  body=$(curl -sk -b "$cookie" -c "$cookie" "https://${registry}/csrf_token")
  python3 -c 'import json,sys; print(json.load(sys.stdin)["csrf_token"])' <<<"$body"
}

quay_call() {
  local method=$1
  local path=$2
  local bodyfile=${3:-}
  local -a args
  args=(
    curl -sk -o "$api_body" -w '%{http_code}'
    -b "$cookie" -c "$cookie"
    -H "X-Requested-With: XMLHttpRequest"
    -H "X-CSRF-Token: ${csrf}"
    -X "$method"
  )
  if [[ -n "$bodyfile" ]]; then
    args+=(-H "Content-Type: application/json" --data-binary @"$bodyfile")
  fi
  QUAY_CODE=$("${args[@]}" "https://${registry}${path}")
  csrf=$(fetch_csrf)
}

body_matches() {
  python3 -c 'import sys
text = open(sys.argv[1]).read().lower()
sys.exit(0 if sys.argv[2] in text else 1)
' "$api_body" "$1"
}

extract_token() {
  python3 -c 'import json,sys
data = json.load(open(sys.argv[1]))
token = data.get("token") or ""
if not token:
    sys.exit(1)
sys.stdout.write(token)
' "$1"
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

echo "Step 5: Create the robots and grant the admin team."
created=0
for org in $ORGS; do
  python3 -c 'import json,sys; json.dump({"description": "Push credential for mirror-to-registry.sh"}, open(sys.argv[1], "w"))' \
    "$api_json"
  quay_call PUT "/api/v1/organization/${org}/robots/${ROBOT}" "$api_json"
  token=""
  if [[ "$QUAY_CODE" == "201" ]]; then
    if ! token=$(extract_token "$api_body"); then
      echo "Quay did not return a token for ${org}+${ROBOT}." >&2
      exit 1
    fi
    echo "  Created ${org}+${ROBOT}."
  elif [[ "$QUAY_CODE" == "400" ]] && body_matches "exist"; then
    if [[ "$REGENERATE" == "true" ]]; then
      echo "  Replacing the token for ${org}+${ROBOT}. The previous token stops working."
      quay_call POST "/api/v1/organization/${org}/robots/${ROBOT}/regenerate"
      if [[ "$QUAY_CODE" != "200" && "$QUAY_CODE" != "201" ]]; then
        echo "Regenerating ${org}+${ROBOT} failed with HTTP ${QUAY_CODE}." >&2
        exit 1
      fi
      if ! token=$(extract_token "$api_body"); then
        echo "Quay did not return a token for ${org}+${ROBOT}." >&2
        exit 1
      fi
    else
      echo "  ${org}+${ROBOT} already exists. Quay will not return the existing token."
      echo "  Run scripts/create-quay-authfiles.sh with the saved token, or re-run with --regenerate."
    fi
  else
    echo "Creating ${org}+${ROBOT} failed with HTTP ${QUAY_CODE}." >&2
    cat "$api_body" >&2
    echo >&2
    exit 1
  fi

  python3 -c 'import json,sys; json.dump({"role": "admin"}, open(sys.argv[1], "w"))' "$api_json"
  quay_call PUT "/api/v1/organization/${org}/team/${TEAM}" "$api_json"
  if [[ "$QUAY_CODE" == "200" || "$QUAY_CODE" == "201" ]]; then
    echo "  Team ${org}/${TEAM} is admin."
  elif [[ "$QUAY_CODE" == "400" ]] && body_matches "exist"; then
    echo "  Team ${org}/${TEAM} already exists."
  else
    echo "Creating team ${org}/${TEAM} failed with HTTP ${QUAY_CODE}." >&2
    cat "$api_body" >&2
    echo >&2
    exit 1
  fi

  member=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "${org}+${ROBOT}")
  quay_call PUT "/api/v1/organization/${org}/team/${TEAM}/members/${member}"
  if [[ "$QUAY_CODE" == "200" || "$QUAY_CODE" == "201" ]]; then
    echo "  Added ${org}+${ROBOT} to ${TEAM}."
  elif [[ "$QUAY_CODE" == "400" ]] && body_matches "already"; then
    echo "  ${org}+${ROBOT} is already a member of ${TEAM}."
  else
    echo "Adding ${org}+${ROBOT} to ${TEAM} failed with HTTP ${QUAY_CODE}." >&2
    cat "$api_body" >&2
    echo >&2
    exit 1
  fi

  if [[ -n "$token" ]]; then
    printf '%s %s\n' "$org" "$token" >> "$token_file"
    created=$((created + 1))
    token=""
  fi
done

echo "Step 6: Write auth files for robots whose tokens were returned."
if [[ "$created" -eq 0 ]]; then
  echo "  No new tokens were returned, so no auth files were written."
  exit 0
fi
token_orgs=$(python3 -c 'import sys
names = []
for line in open(sys.argv[1]):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    names.append(line.split()[0])
print(" ".join(names))
' "$token_file")
MIRROR_REGISTRY_ORGS="$token_orgs" \
  MIRROR_REGISTRY_TOKEN_FILE="$token_file" \
  MIRROR_REGISTRY_HOSTNAME="$HOSTNAME_FQDN" \
  MIRROR_REGISTRY_PORT="$PORT" \
  MIRROR_REGISTRY_ROBOT="$ROBOT" \
  "$SCRIPT_DIR/create-quay-authfiles.sh"
