# rhel-podman-minimal

A minimal RHEL 10 host, built with image mode (bootc), whose only job is running
[Red Hat Hardened Images](https://images.redhat.com) with podman.

It starts from Red Hat's own `minimal` bootc manifest and adds only NetworkManager
and OpenSSH. Result on RHEL 10.3: **244 RPMs**, against 489 in the stock
`rhel10/rhel-bootc` image. See [RESEARCH.md](RESEARCH.md) for background, measurements
and gotchas, and [docs/packages-rhel-10.3.txt](docs/packages-rhel-10.3.txt) for the
full package list.

## Layout

| Path | Purpose |
|---|---|
| `image/Containerfile` | Two-stage build: `bootc-base-imagectl build-rootfs --manifest=minimal` plus NetworkManager, openssh-server and openssh-clients |
| `scripts/build.sh` | Rootless image build; writes the package list to `output/packages.txt` |
| `scripts/test-vm.sh` | Converts the image to qcow2 (bcvk), boots it on a libvirt host, runs a Hardened Image and checks it serves HTTP |
| `scripts/cleanup.sh` | Removes a test VM and its disk (only `rhelmin-*` names) |

## Requirements

**Build host** (tested on Fedora 44; RHEL 10 should also work):

- Packages: `podman bcvk libvirt-client virt-install subscription-manager`
- Registered with Red Hat so RHEL 10 repos are available:
  `sudo subscription-manager register --org=<org-id> --activationkey=<key>`
- Logged in to `registry.redhat.io` with a
  [registry service account](https://access.redhat.com/terms-based-registry/):
  `podman login registry.redhat.io`
- `/dev/kvm` access (bcvk uses a short-lived VM to install the image to disk)
- A test SSH key at `~/.ssh/id_ed25519_rhelmin` (baked into the image as root's
  authorized key; **test images only**)

**Test host** (optional): any libvirt/KVM host reachable as
`qemu+ssh://<host>/system`, with a storage pool and a bridged network. A dedicated
user in the `libvirt` group with key-only SSH is enough; no sudo needed.

Hardened Images themselves (`registry.access.redhat.com/hi/*`) need no login.

## Usage

    scripts/build.sh                    # build localhost/rhel-podman-minimal:10.3
    scripts/test-vm.sh rhelmin-test1    # qcow2 -> pool -> VM -> run hi/nginx -> PASS/FAIL
    scripts/cleanup.sh rhelmin-test1    # remove the VM and its disk

Environment overrides:

| Variable | Default |
|---|---|
| `BASE` | `registry.redhat.io/rhel10/rhel-bootc:10.3` |
| `TAG` | `localhost/rhel-podman-minimal:10.3` |
| `LIBVIRT_DEFAULT_URI` | `qemu+ssh://kvmhost/system` |
| `POOL` | `vmdisks` |
| `BRIDGE` | `bridge0` |
| `HI_IMAGE` | `registry.access.redhat.com/hi/nginx:latest` |

## Notes

- `openssh-clients` is only there because bcvk runs `ssh` from inside the image to
  check the installer VM is ready. Building disks with `bootc-image-builder`
  (which needs root) would let you drop it.
- The image is tagged `localhost/...`, so `bootc upgrade` won't find updates until
  it is pushed to a registry the host can reach and switched with `bootc switch`.
