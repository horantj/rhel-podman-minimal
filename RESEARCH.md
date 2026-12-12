# Minimal RHEL 10 host for running Red Hat Hardened Images with podman

Research notes, 2026-12-11. Nothing has been built yet.

## Prior art (someone has already done most of this)

### 1. Red Hat / Fedora bootc base-image manifests (strongest lead)
RHEL 10 image mode ships `/usr/libexec/bootc-base-imagectl` inside
`registry.redhat.io/rhel10/rhel-bootc`. It rebuilds a root filesystem from a
named manifest. Red Hat documents this as the supported way to make a
"custom minimal base image". Upstream source: https://forge.fedoraproject.org/iot/base-images

- `minimal` manifest ("effectively just bootc, systemd, kernel, and dnf"):
  `recommends: false`, packages = coreutils, dnf, selinux-policy-targeted,
  container-selinux, tpm2-tools + kernel/bootc/bootupd/ostree/initramfs includes.
  It has **no networking, no SSH and no podman**.
- `minimal-plus` = minimal + attr, bash-completion, hostname, iproute, jq, less,
  vim-minimal, **podman, skopeo, crun, criu**, cryptsetup, lvm2, tar,
  zram-generator, iptables-nft, NetworkManager, openssh-clients/server,
  linux-firmware, polkit, sudo, tzdata, rpm-ostree, nss-altfiles, fwupd.
- `standard` = minimal-plus + a server userland (recommends: true).

The target image is roughly **`minimal` + podman (no weak deps) + a network
stack**: a trimmed `minimal-plus`. Pattern:

```Containerfile
FROM registry.redhat.io/rhel10/rhel-bootc:10.x AS builder
RUN /usr/libexec/bootc-base-imagectl build-rootfs --manifest=minimal \
      --install podman --install NetworkManager /target-rootfs
FROM scratch
COPY --from=builder /target-rootfs/ /
LABEL containers.bootc 1
RUN bootc container lint
```
Then `bootc-image-builder` turns it into a qcow2 for KVM.
Note: RHEL 10 dropped image-builder support for rpm-ostree/Edge images, so
image mode (bootc) is the only "immutable minimal" path.

### 2. Package mode via image-builder
osbuild has a `minimal-raw` image type for RHEL 10 (@core-based). This path has
more packages than option 1, but it's a classic dnf system that's easier to inspect.
A kickstart with `%packages --nocore --exclude-weakdeps` is the equivalent
hand-rolled route.

### 3. Measured podman closure (Fedora 44/45, same podman stack as RHEL 10)
`dnf install podman --setopt=install_weak_deps=False` gives about 19 packages, about 78 MiB.
Rootless, pasta networking and overlay storage still work. What remains:
podman, conmon, crun, netavark, aardvark-dns, passt, containers-common(-extra).
What's lost: qemu-user-static (foreign-arch images), criu, fuse-overlayfs, slirp4netns.

### 4. Red Hat Hardened Images (Project Hummingbird)
- Public registry, **no login needed**: `registry.access.redhat.com/hi/<name>`
  (mirror: quay.io/hummingbird). Signed with the Red Hat release key.
- Distroless by default (no shell, no package manager), runs as UID 65532.
  `:builder` variants add tooling.
- Host needs: podman, SELinux enforcing + container-selinux (`:z`/`:Z` on
  volumes), cgroup v2 (RHEL 10 default), and for rootless runs: subuid/subgid +
  passt. Optional: signature policy in /etc/containers/policy.json
  (Red Hat key ships in containers-common /etc/pki/rpm-gpg).

## Open design questions
1. Image mode (bootc, smallest supported, immutable) or package mode (dnf)?
   Recommend image mode, and measure both.
2. Network stack: NetworkManager (supported) vs pre-embedding the HI image so
   the test VM needs no network. Image pulls realistically need networking.
3. Rootful only, or rootless too (adds shadow-utils subuid setup, passt)?
4. Access for the test harness: SSH (openssh-server) vs serial console only.

## Findings from rhel10/rhel-bootc:10.3 (inspected 2026-12-11)
- Full `rhel-bootc:10.3` image: **489 RPMs**, 1.66 GB. podman 6.1.4, crun 1.30.1,
  conmon 2.2.1, netavark 2.1.0, passt, kernel 6.12.0-264.24.1.el10_3, bootc 1.17.1.
- `bootc-base-imagectl list` offers `minimal` and `standard` (plus hidden
  `minimal-plus`, `edge`). Manifests live in
  /usr/share/doc/bootc-base-imagectl/manifests/.
- **The `bootc` RPM hard-requires `podman` and `skopeo`.** So in image mode, podman
  is already part of the `minimal` manifest; it can't be removed without removing bootc.
- Estimated hard-dependency closure of `minimal` (computed from the image's rpmdb,
  no weak deps; the real dnf resolve may differ slightly): **~222 RPMs**, including
  podman, skopeo, crun, conmon, netavark, aardvark-dns, passt, containers-common(-extra),
  container-selinux, shadow-utils. python3 is pulled in by dnf (dnf4).
- `+ NetworkManager` = ~226; `+ NetworkManager + openssh-server` = ~228.
  Networking and SSH cost only about 6 packages.
- Building with `build-rootfs` needs the RHEL 10 repos, so it needs subscription
  entitlements exposed to the build container.

## Step 1 result (2026-12-11): PASS
Image `localhost/rhel-podman-minimal:10.3` = `minimal` manifest + NetworkManager +
openssh-server + openssh-clients, `--no-docs`.
- **244 RPMs** (vs 489 in stock rhel-bootc:10.3); container image 755 MB (vs 1.66 GB);
  qcow2 874 MB; ~1.0 GB used on root; ~410 MB RAM in use with nginx running.
- On the VM: SELinux Enforcing, cgroup v2, crun, netavark, podman 6.1.4, no failed units.
- `registry.access.redhat.com/hi/nginx:latest` pulled anonymously, ran as UID 65532,
  served HTTP 200 on :8080.
- openssh-clients (+1 RPM) exists only because bcvk runs `ssh` from inside the image to
  check the install VM is ready. Building disks with bootc-image-builder (needs root)
  would remove the need for it.
- `bootc container lint` warns: "Missing required runtime dependencies: zstd". This
  hasn't caused a problem yet; check it before relying on `bootc upgrade`.

### Gotchas found
- Fedora's subscription-manager generates no RHEL 10 repos (no RHEL product cert on
  the host). Mount only the entitlement certs + /etc/rhsm at /run/secrets; the RHEL
  container generates its own redhat.repo.
- Rootless `podman build` needs `--cap-add=all --security-opt=label=type:container_runtime_t
  --device /dev/fuse` so rpm-ostree's bwrap can create namespaces.

## dnf / python trim: investigated, not pursued (user decision 2026-12-11: keep dnf)
- Nothing in the image requires dnf; it comes only from the `minimal` manifest's
  `/usr/bin/dnf` entry. Removing it needs a custom manifest, and `rpm` must then be
  listed explicitly (rpm-ostree runs `rpm` in the target for sysusers).
- python3 can't go while xfsprogs is present: xfsprogs hard-requires /usr/bin/python3
  (xfs_scrub_all). Dropping python3 would also mean an ext4 root instead of XFS.
