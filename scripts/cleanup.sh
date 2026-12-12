#!/bin/bash
# Remove a test VM and its disk from the KVM host. Only touches rhelmin-* names.
set -euo pipefail
NAME=${1:?usage: cleanup.sh rhelmin-NAME}
case "$NAME" in rhelmin-*) ;; *) echo "Refusing: only rhelmin-* VMs" >&2; exit 1;; esac
export LIBVIRT_DEFAULT_URI=${LIBVIRT_DEFAULT_URI:-qemu+ssh://kvmhost/system}
virsh destroy "$NAME" 2>/dev/null || true
virsh undefine "$NAME" --nvram 2>/dev/null || true
virsh vol-delete --pool "${POOL:-vmdisks}" "$NAME" 2>/dev/null || true
echo "Removed $NAME"
