#!/usr/bin/env bash
# Build the ocpag UBI 9 image and, with --push, send it to a registry.
#
#   podman login quay.io
#   container/build.sh quay.io/<namespace>/ocpag:4.22 --push
#   container/build.sh quay.io/<namespace>/ocpag:4.22 --build-arg OCP_CHANNEL=stable-4.22
#
# OCPAG_IMAGE can supply the tag when no positional image name is given.
# Build arguments: OCP_CHANNEL, ANSIBLE_CORE_VERSION, PODMAN_COLLECTION_VERSION,
# MAKESELF_VERSION. See the Controller image section of the README.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="${OCPAG_IMAGE:-}"
PUSH=0
BUILD_ARGS=()

usage() {
  echo "Usage: container/build.sh [quay.io/<namespace>/ocpag:4.22] [--push] [--build-arg KEY=VALUE]" >&2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --push)
      PUSH=1
      ;;
    --build-arg)
      shift
      if [[ $# -eq 0 || -z "$1" ]]; then
        echo "--build-arg requires KEY=VALUE" >&2
        exit 1
      fi
      BUILD_ARGS+=(--build-arg "$1")
      ;;
    --build-arg=*)
      BUILD_ARGS+=(--build-arg "${1#--build-arg=}")
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      IMAGE="$1"
      ;;
  esac
  shift
done

if [[ -z "${IMAGE}" ]]; then
  usage
  exit 1
fi

if ! command -v podman >/dev/null 2>&1; then
  echo "podman is required" >&2
  exit 1
fi

podman build "${BUILD_ARGS[@]}" -f "${ROOT}/container/Containerfile" -t "${IMAGE}" "${ROOT}/container"

if [[ "${PUSH}" -eq 1 ]]; then
  podman push "${IMAGE}"
fi

echo "Image: ${IMAGE}"
