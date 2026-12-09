#!/usr/bin/env bash
#
# Install the mirror registry for Red Hat OpenShift on this host.
#
# Run this on the VM, not inside the ocpag container. The tarball's
# mirror-registry command is the installer. It runs its own Ansible playbook
# over SSH to localhost, then starts Quay with Podman and a systemd user
# service. This script extracts that installer and calls it.
#
#   export MIRROR_REGISTRY_PASSWORD='choose-a-password'
#   scripts/install-mirror-registry.sh
#
# Defaults match the Azure VM used with ocp4_22_variables.yml. Override them
# with the variables below. Quay listens on 8443 unless you change the port.
# Set oc_mirror_config.push.registry to the same host:port before pushing.
#
#   MIRROR_REGISTRY_TARBALL   default: /home/azureuser/images/containers/mirror-registry.tar.gz
#   MIRROR_REGISTRY_HOSTNAME  default: mirror-registry-ntv2f.eastus.cloudapp.azure.com
#   MIRROR_REGISTRY_PORT      default: 8443
#   MIRROR_REGISTRY_ROOT      default: $HOME/quay-install
#   MIRROR_REGISTRY_USER      default: init
#   MIRROR_REGISTRY_PASSWORD  required
#   MIRROR_REGISTRY_WORKDIR   default: $HOME/mirror-registry-install
#
set -euo pipefail

if [[ -f /run/.containerenv || -f /.dockerenv ]]; then
  echo "Run this on the VM host. The ocpag container does not have Podman or systemd." >&2
  exit 1
fi

TARBALL="${MIRROR_REGISTRY_TARBALL:-/home/azureuser/images/containers/mirror-registry.tar.gz}"
HOSTNAME_FQDN="${MIRROR_REGISTRY_HOSTNAME:-mirror-registry-ntv2f.eastus.cloudapp.azure.com}"
PORT="${MIRROR_REGISTRY_PORT:-8443}"
QUAY_ROOT="${MIRROR_REGISTRY_ROOT:-${HOME}/quay-install}"
INIT_USER="${MIRROR_REGISTRY_USER:-init}"
WORKDIR="${MIRROR_REGISTRY_WORKDIR:-${HOME}/mirror-registry-install}"

if [[ -z "${MIRROR_REGISTRY_PASSWORD:-}" ]]; then
  echo "Set MIRROR_REGISTRY_PASSWORD to the initial Quay user password." >&2
  exit 1
fi

for cmd in tar podman openssl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "$cmd is required on the VM before the mirror registry can be installed." >&2
    exit 1
  fi
done

if [[ ! -f "$TARBALL" ]]; then
  echo "mirror-registry tarball not found: $TARBALL" >&2
  exit 1
fi

if [[ "$QUAY_ROOT" == /home/azureuser/images || "$QUAY_ROOT" == /home/azureuser/images/* ]]; then
  echo "Refusing to store Quay data under /home/azureuser/images. That directory is the oc-mirror bundle." >&2
  exit 1
fi

mkdir -p "$WORKDIR"
tar -xzf "$TARBALL" -C "$WORKDIR"

installer="$(find "$WORKDIR" -type f -name 'mirror-registry' -print -quit)"

if [[ -z "$installer" ]]; then
  echo "mirror-registry executable was not found in $TARBALL" >&2
  exit 1
fi
chmod 0755 "$installer"

quay_hostname="${HOSTNAME_FQDN}:${PORT}"
echo "Installing mirror registry at https://${quay_hostname}"
echo "Quay root: ${QUAY_ROOT}"
echo "Initial user: ${INIT_USER}"

"$installer" install \
  --autoApprove \
  --verbose \
  --quayHostname "$quay_hostname" \
  --quayRoot "$QUAY_ROOT" \
  --initUser "$INIT_USER" \
  --initPassword "$MIRROR_REGISTRY_PASSWORD"

echo "Registry: https://${quay_hostname}"
echo "Set oc_mirror_config.push.registry to ${quay_hostname}"
echo "Open TCP ${PORT} on the Azure network security group for this VM."
