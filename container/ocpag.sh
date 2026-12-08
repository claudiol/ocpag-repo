#!/usr/bin/env bash
# Run ocpag-repo inside the UBI 9 image. Bind-mounts the repo and $HOME so
# the playbook can read the pull secret and write the bundle as your user.
#
#   export OCPAG_IMAGE=quay.io/<namespace>/ocpag:4.22
#   container/ocpag.sh ansible-playbook generate.yml -e @my_variables.yml
#
# The bundle destination, oc-mirror cache, pull secret, and ~/.docker/config.json
# must live under $HOME or the current directory. Both are mounted into the
# container. $XDG_RUNTIME_DIR is mounted read-only so oc-mirror can read
# $XDG_RUNTIME_DIR/containers/auth.json, which is Podman's registry login.
set -euo pipefail

is_container() {
  [[ -n "${KUBERNETES_SERVICE_HOST:-}" ]] && return 0
  [[ -f /.dockerenv || -f /run/.containerenv ]] && return 0
  return 1
}

version() {
  echo "$1" | awk -F. '{ printf("%d%03d%03d%03d\n", $1,$2,$3,$4); }'
}

if is_container; then
  exec "$@"
fi

IMAGE="${OCPAG_IMAGE:-}"
if [[ -z "${IMAGE}" ]]; then
  echo "Set OCPAG_IMAGE to the image you pushed, for example quay.io/<namespace>/ocpag:4.22" >&2
  exit 1
fi

if ! command -v podman >/dev/null 2>&1; then
  echo "podman is required" >&2
  exit 1
fi

PODMAN_VERSION_STR="$(podman --version)"
PODMAN_VERSION="${PODMAN_VERSION_STR##* }"
if [[ "$(version "${PODMAN_VERSION}")" -lt "$(version "4.3.0")" ]]; then
  echo "podman 4.3 or newer is required (found ${PODMAN_VERSION_STR})" >&2
  exit 1
fi

MYNAME="$(id -un)"
MYUID="$(id -u)"
MYGID="$(id -g)"
WORKDIR="$(pwd -P)"

PKI_MOUNTS=()
if [[ -d /etc/pki/tls ]]; then
  PKI_MOUNTS=(-v /etc/pki:/etc/pki:ro)
elif [[ -d /etc/ssl ]]; then
  PKI_MOUNTS=(-v /etc/ssl:/etc/ssl:ro)
elif [[ -d /usr/share/ca-certificates ]]; then
  PKI_MOUNTS=(-v /usr/share/ca-certificates:/usr/share/ca-certificates:ro)
fi

# Podman stores registry credentials in $XDG_RUNTIME_DIR/containers/auth.json.
# oc-mirror's default --authfile is that path, and it is outside $HOME.
RUNTIME_MOUNTS=()
if [[ -n "${XDG_RUNTIME_DIR:-}" && -d "${XDG_RUNTIME_DIR}" ]]; then
  RUNTIME_MOUNTS=(-e XDG_RUNTIME_DIR -v "${XDG_RUNTIME_DIR}:${XDG_RUNTIME_DIR}:ro")
fi

exec podman run -it --rm --pull=newer \
  --security-opt label=disable \
  --ulimit nofile=65536:65536 \
  -e ANSIBLE_STDOUT_CALLBACK \
  -e KUBECONFIG \
  -e http_proxy -e https_proxy -e no_proxy \
  -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
  "${PKI_MOUNTS[@]}" \
  "${RUNTIME_MOUNTS[@]}" \
  -v "${WORKDIR}:${WORKDIR}" \
  -v "${HOME}:${HOME}" \
  --passwd-entry "${MYNAME}:x:${MYUID}:${MYGID}:${MYNAME}:${HOME}:/bin/bash" \
  --user "${MYUID}:${MYGID}" \
  --userns "keep-id:uid=${MYUID},gid=${MYGID}" \
  -w "${WORKDIR}" \
  "${IMAGE}" \
  "$@"
