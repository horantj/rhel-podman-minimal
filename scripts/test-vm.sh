#!/bin/bash
# Turn the image into a qcow2, boot it on the KVM host, and run a Hardened Image.
# Usage: scripts/test-vm.sh [vm-name]     (default rhelmin-test1)
set -euo pipefail
cd "$(dirname "$0")/.."
NAME=${1:-rhelmin-test1}
TAG=${TAG:-localhost/rhel-podman-minimal:10.3}
HI_IMAGE=${HI_IMAGE:-registry.access.redhat.com/hi/nginx:latest}
POOL=${POOL:-vmdisks}
BRIDGE=${BRIDGE:-bridge0}
export LIBVIRT_DEFAULT_URI=${LIBVIRT_DEFAULT_URI:-qemu+ssh://kvmhost/system}
KEY=~/.ssh/id_ed25519_rhelmin
DISK=output/$NAME.qcow2
SSHOPTS=(-i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o LogLevel=ERROR)

echo "== 1. Converting $TAG to qcow2 (bcvk, rootless)"
rm -f "$DISK"
bcvk to-disk --format=qcow2 --disk-size=10G --filesystem=xfs "$TAG" "$DISK"

echo "== 2. Uploading to pool $POOL as $NAME"
if virsh dominfo "$NAME" >/dev/null 2>&1; then echo "VM $NAME already exists; remove it with scripts/cleanup.sh $NAME" >&2; exit 1; fi
virsh vol-delete --pool "$POOL" "$NAME" >/dev/null 2>&1 || true
virsh vol-create-as "$POOL" "$NAME" "$(stat -c %s "$DISK")" --format qcow2 >/dev/null
virsh vol-upload --pool "$POOL" "$NAME" "$DISK"

echo "== 3. Creating VM $NAME on $BRIDGE"
virt-install --name "$NAME" --memory 2048 --vcpus 2 --osinfo rhel10-unknown \
  --boot uefi --import --disk "vol=$POOL/$NAME,bus=virtio" \
  --network "bridge=$BRIDGE,model=virtio" --graphics none --noautoconsole >/dev/null
MAC=$(virsh domiflist "$NAME" | awk '/bridge/{print $5}')
echo "MAC $MAC"

echo "== 4. Waiting for an address"
IP=""
for _ in $(seq 1 40); do
  IP=$(virsh domifaddr "$NAME" --source arp 2>/dev/null | awk '/ipv4/{sub("/.*","",$4);print $4;exit}')
  [ -z "$IP" ] && IP=$(ip neigh | awk -v m="$MAC" 'tolower($5)==m{print $1;exit}')
  [ -n "$IP" ] && break
  # nudge the neighbour tables on this subnet
  NET=$(ip -4 -br a show scope global | awk '{split($3,a,".");print a[1]"."a[2]"."a[3];exit}')
  for i in $(seq 1 254); do ping -c1 -W1 "$NET.$i" >/dev/null 2>&1 & done; wait
done
[ -n "$IP" ] || { echo "No IP found for $MAC" >&2; exit 1; }
echo "IP $IP"
for _ in $(seq 1 30); do ssh "${SSHOPTS[@]}" root@"$IP" true 2>/dev/null && break; sleep 5; done

echo "== 5. Host facts"
ssh "${SSHOPTS[@]}" root@"$IP" 'echo "packages: $(rpm -qa | wc -l)"; echo "selinux: $(getenforce)"; podman --version; podman info --format "cgroups: {{.Host.CgroupsVersion}}  runtime: {{.Host.OCIRuntime.Name}}  network: {{.Host.NetworkBackend}}"; df -h /sysroot | tail -1' | tee "output/$NAME-facts.txt"

echo "== 6. Running $HI_IMAGE"
ssh "${SSHOPTS[@]}" root@"$IP" "podman run -d --name hi-test -p 8080:8080 $HI_IMAGE && sleep 3 && podman ps --format '{{.Names}} {{.Status}} {{.Image}}'"
if curl -fsS -o /dev/null -w 'HTTP %{http_code}\n' "http://$IP:8080/"; then
  echo "PASS: Hardened Image is serving from $NAME ($IP)"
else
  echo "FAIL: no HTTP response from $IP:8080"; ssh "${SSHOPTS[@]}" root@"$IP" podman logs hi-test; exit 1
fi
