#!/usr/bin/env bash
#
# Install the mirror registry for Red Hat OpenShift on this host.
#
# Run this on the VM, not inside the ocpag container. The tarball's
# mirror-registry command is the installer. It runs its own Ansible playbook
# over SSH to localhost, then starts Quay with Podman and a systemd user
# service. This script extracts that installer and calls it.
#
#   export MIRROR_REGISTRY_PASSWORD=$(openssl rand -hex 8)
#   echo "$MIRROR_REGISTRY_PASSWORD"
#   scripts/install-mirror-registry.sh
#
# openssl rand -hex 8 creates a 16-character password. Print it once and save
# it. The script does not print the password, and the installer uses it for
# the initial Quay user.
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
#   MIRROR_REGISTRY_PASSWORD  required. Generate one with: openssl rand -hex 8
#   MIRROR_REGISTRY_WORKDIR   default: $HOME/mirror-registry-install
#
set -euo pipefail

echo "Step 1: Confirm this is the VM host, not the ocpag container."
if [[ -f /run/.containerenv || -f /.dockerenv ]]; then
  echo "Run this on the VM host. The ocpag container does not have Podman or systemd." >&2
  exit 1
fi
echo "  Running on the host."

TARBALL="${MIRROR_REGISTRY_TARBALL:-/home/azureuser/images/containers/mirror-registry.tar.gz}"
HOSTNAME_FQDN="${MIRROR_REGISTRY_HOSTNAME:-mirror-registry-ntv2f.eastus.cloudapp.azure.com}"
PORT="${MIRROR_REGISTRY_PORT:-8443}"
QUAY_ROOT="${MIRROR_REGISTRY_ROOT:-${HOME}/quay-install}"
INIT_USER="${MIRROR_REGISTRY_USER:-init}"
WORKDIR="${MIRROR_REGISTRY_WORKDIR:-${HOME}/mirror-registry-install}"
quay_hostname="${HOSTNAME_FQDN}:${PORT}"

echo "Step 2: Check the initial Quay password is set."
if [[ -z "${MIRROR_REGISTRY_PASSWORD:-}" ]]; then
  echo "Set MIRROR_REGISTRY_PASSWORD to the initial Quay user password." >&2
  echo "Generate one with: export MIRROR_REGISTRY_PASSWORD=\$(openssl rand -hex 8)" >&2
  exit 1
fi
echo "  Password is set. It will not be printed."

echo "Step 3: Check tar, podman, and openssl are installed."
for cmd in tar podman openssl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "$cmd is required on the VM before the mirror registry can be installed." >&2
    exit 1
  fi
  echo "  Found $(command -v "$cmd")"
done

echo "Step 4: Check the mirror-registry tarball."
if [[ ! -f "$TARBALL" ]]; then
  echo "mirror-registry tarball not found: $TARBALL" >&2
  exit 1
fi
echo "  Tarball: ${TARBALL}"

echo "Step 5: Keep Quay data out of the oc-mirror bundle directory."
if [[ "$QUAY_ROOT" == /home/azureuser/images || "$QUAY_ROOT" == /home/azureuser/images/* ]]; then
  echo "Refusing to store Quay data under /home/azureuser/images. That directory is the oc-mirror bundle." >&2
  exit 1
fi
echo "  Quay root: ${QUAY_ROOT}"

echo "Step 6: Create the installer work directory."
mkdir -p "$WORKDIR"
echo "  Work directory: ${WORKDIR}"

echo "Step 7: Extract ${TARBALL}."
tar -xzf "$TARBALL" -C "$WORKDIR"
echo "  Extract complete."

echo "Step 8: Locate the mirror-registry installer."
installer="$(find "$WORKDIR" -type f -name 'mirror-registry' -print -quit)"
if [[ -z "$installer" ]]; then
  echo "mirror-registry executable was not found in $TARBALL" >&2
  exit 1
fi
chmod 0755 "$installer"
echo "  Installer: ${installer}"

echo "Step 9: Install the mirror registry."
echo "  Public name: https://${quay_hostname}"
echo "  Quay root: ${QUAY_ROOT}"
echo "  Initial user: ${INIT_USER}"
echo "  The 1.3 installer has no --autoApprove flag. Answer its prompts to continue."
echo "  Starting mirror-registry install."

"$installer" install \
  --verbose \
  --quayHostname "$quay_hostname" \
  --quayRoot "$QUAY_ROOT" \
  --initUser "$INIT_USER" \
  --initPassword "$MIRROR_REGISTRY_PASSWORD"

echo "Step 10: Install finished."
echo "  Registry: https://${quay_hostname}"
echo "  Set oc_mirror_config.push.registry to ${quay_hostname}"
echo "  Open TCP ${PORT} on the Azure network security group for this VM."
