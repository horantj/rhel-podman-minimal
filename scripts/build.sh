#!/bin/bash
# Build the minimal bootc image and report its package count.
set -euo pipefail
cd "$(dirname "$0")/.."
TAG=${TAG:-localhost/rhel-podman-minimal:10.3}
BASE=${BASE:-registry.redhat.io/rhel10/rhel-bootc:10.3}

# The build container's dnf needs RHEL entitlements under /run/secrets
# (RHEL hosts do this automatically via mounts.conf; Fedora does not).
SECRETS=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/rhel-secrets.XXXXXX")
trap 'rm -rf "$SECRETS"' EXIT
ls /etc/pki/entitlement/*.pem >/dev/null 2>&1 || { echo "No entitlement certs: register this host with subscription-manager first" >&2; exit 1; }
cp -r /etc/pki/entitlement "$SECRETS/etc-pki-entitlement"
cp -r /etc/rhsm "$SECRETS/rhsm"
# No redhat.repo needed: subscription-manager inside the RHEL container generates
# the RHEL 10 BaseOS/AppStream repos from these certs (Fedora's own redhat.repo
# lacks them because the host has no RHEL product cert).

podman build \
  --cap-add=all --security-opt=label=type:container_runtime_t --device /dev/fuse \
  --build-arg BASE="$BASE" \
  --build-arg SSH_PUBKEY="$(cat ~/.ssh/id_ed25519_rhelmin.pub)" \
  -v "$SECRETS:/run/secrets:ro,z" \
  -t "$TAG" image/

mkdir -p output
podman run --rm "$TAG" rpm -qa --qf '%{NAME}\n' | sort > output/packages.txt
echo "Image: $TAG"
echo "Packages: $(wc -l < output/packages.txt)  (list in output/packages.txt)"
podman image inspect "$TAG" --format 'Size: {{.Size}} bytes'
