# Custom kernel for an Alpine node

You only need this page if the worker playbook stopped with one of these messages:

- `gives programs fewer than 48 address bits`
- `lacks:` followed by a list of kernel modules

Both mean the kernel on the board can't run this cluster, so you have to build one that can. **Try Alpine's own kernel first.** Alpine 3.24's `linux-virt` 6.18 works as it is. Boards that only start with their maker's kernel are the ones that need this page.

Ansible doesn't do this for you, because a bad kernel can stop the board from starting. You do it once per board, with the board within reach. The build itself takes about 10 minutes on a 10-core Mac.

## How it works

```mermaid
flowchart TD
    Values["1. Fill in five values"] --> Ask["2. Ask the node for the rest"]
    Ask --> Build["3 to 5. Build the kernel<br/>on your computer"]
    Build --> Package["6. Turn it into an Alpine package"]
    Package --> Install["7. Install it on the node"]
    Install --> Boot["8. Only some boards:<br/>write the boot partition"]
    Boot --> Restart["9. Restart and check"]:::done

    classDef done stroke:#388e3c,stroke-width:2px
```

## Before you start

You need Docker on your computer, SSH access to the node, and 10 GB of free disk space for Docker.

Steps 1 to 6 run **on your computer**, all in one terminal. Steps 7 to 9 run **on the node**. You can paste every block as it is. Only step 1 needs editing.

The blocks are written for `bash`. If you use another shell, such as `fish`, start `bash` first:

```bash
bash
```

If you close the terminal halfway, start `bash` again and run this to carry on:

```bash
cd ~/alpine-kernel && source board.env
```

## 1. Fill in your board's values

This creates a file with example values:

```bash
mkdir -p ~/alpine-kernel/package && cd ~/alpine-kernel
cat > board.env <<'EOF'
# How you log in to the node
NODE=ubuntu@192.168.1.102
# Where the board's kernel source lives, and which branch or tag to use
KERNEL_SOURCE_URL=https://github.com/example/linux-for-my-board.git
KERNEL_SOURCE_BRANCH=main
# The board's file name in arch/arm64/configs/ of that source
BOARD_DEFCONFIG=my_board_defconfig
# Added to the kernel's version, so you can tell it apart. No slashes.
KERNEL_SUFFIX=-k8s
EOF
```

Open it, replace the example values with yours, and save:

```bash
nano board.env
```

```bash
source board.env
```

Use the same source and defconfig the board's current kernel was built from, so its storage, network and power keep working. It must be version 5.10 or newer, which is [Cilium's minimum](https://docs.cilium.io/en/stable/operations/system_requirements/).

## 2. Ask the node for the rest

This looks up the name and version of the installed kernel package, and where Alpine keeps its files:

```bash
INSTALLED=$(ssh "$NODE" 'apk info -W /boot/vmlinuz*' | sed 's/.* //')
cat >> board.env <<EOF
KERNEL_PACKAGE=$(ssh "$NODE" 'apk info -qW /boot/vmlinuz*')
KERNEL_VERSION=$(echo "$INSTALLED" | sed 's/.*-\([^-]*\)-r[0-9]*$/\1/')
KERNEL_RELEASE=$((${INSTALLED##*-r} + 1))
KERNEL_FILE=$(ssh "$NODE" 'ls /boot/vmlinuz*')
MODULES_DIR=$(ssh "$NODE" 'test -L /lib && echo usr/lib/modules || echo lib/modules')
EOF
source board.env
cat board.env
```

Check that the last five lines all have a value. If `KERNEL_FILE` shows more than one file, the node has several kernels installed, so edit `board.env` and keep the one it starts from.

The old package may also hold hardware descriptions (device trees) that the board needs to start. They don't change here, so copy them:

```bash
ssh "$NODE" "apk info -qL $KERNEL_PACKAGE | grep -E '\.(dtb|dtbo)$|dtbo\.img$' | tar -C / -cf - -T -" > package/board-files.tar
tar -tf package/board-files.tar
```

An empty list is fine if the board's kernel package has none.

## 3. Get the source

First, a container with the build tools. Drivers from board makers are often only tested with one compiler, so if your board's source names a version, change the three `14`s:

```bash
cat > Dockerfile <<'EOF'
FROM debian:bookworm
RUN apt-get update && apt-get install -y --no-install-recommends bc bison build-essential ca-certificates clang-14 cpio device-tree-compiler dwarves file flex git kmod libelf-dev libssl-dev lld-14 llvm-14 lz4 python3 rsync xz-utils
ENV PATH=/usr/lib/llvm-14/bin:$PATH
WORKDIR /work
EOF
docker build -t kernel-build .
```

Then download the source. It goes into a Docker volume, because a normal macOS folder can't hold files whose names differ only in capital letters:

```bash
docker run --rm -v kernel-work:/work kernel-build git clone --depth 1 --branch "$KERNEL_SOURCE_BRANCH" "$KERNEL_SOURCE_URL" linux
```

## 4. Choose the options

These are the options containers, Cilium, kube-proxy and Longhorn need:

```bash
cat > kubernetes.config <<'EOF'
# Envoy's memory allocator assumes 48-bit addresses
# CONFIG_ARM64_VA_BITS_39 is not set
CONFIG_ARM64_VA_BITS_48=y
# Containers
CONFIG_NAMESPACES=y
CONFIG_PID_NS=y
CONFIG_USER_NS=y
CONFIG_SYSVIPC=y
CONFIG_POSIX_MQUEUE=y
CONFIG_KEYS=y
CONFIG_OVERLAY_FS=y
CONFIG_MEMCG=y
CONFIG_CPUSETS=y
CONFIG_CFS_BANDWIDTH=y
CONFIG_CGROUP_PIDS=y
CONFIG_CGROUP_DEVICE=y
CONFIG_CGROUP_FREEZER=y
CONFIG_CGROUP_PERF=y
CONFIG_HUGETLBFS=y
CONFIG_CGROUP_HUGETLB=y
CONFIG_DEVTMPFS=y
# Cilium
CONFIG_BPF=y
CONFIG_BPF_SYSCALL=y
CONFIG_BPF_JIT=y
CONFIG_BPF_EVENTS=y
CONFIG_CGROUP_BPF=y
CONFIG_NET_CLS_ACT=y
CONFIG_NET_CLS_BPF=y
CONFIG_NET_SCH_INGRESS=y
CONFIG_NET_SCH_FQ=y
CONFIG_DEBUG_INFO_BTF=y
CONFIG_PERF_EVENTS=y
CONFIG_SCHEDSTATS=y
CONFIG_CRYPTO_SHA1=y
CONFIG_VXLAN=y
CONFIG_GENEVE=y
CONFIG_FIB_RULES=y
CONFIG_IP_SET=y
CONFIG_IP_SET_HASH_IP=y
CONFIG_NETFILTER_XT_SET=y
CONFIG_NETFILTER_XT_MATCH_COMMENT=y
CONFIG_NETFILTER_XT_MATCH_MARK=y
CONFIG_NETFILTER_XT_MATCH_SOCKET=y
CONFIG_NETFILTER_XT_TARGET_CT=y
CONFIG_NETFILTER_XT_TARGET_MARK=y
CONFIG_NETFILTER_XT_TARGET_TPROXY=y
# kube-proxy and the node firewall
CONFIG_BRIDGE=y
CONFIG_BRIDGE_NETFILTER=y
CONFIG_VETH=y
CONFIG_NETFILTER_XT_MATCH_ADDRTYPE=y
CONFIG_NETFILTER_XT_MATCH_CONNTRACK=y
CONFIG_NETFILTER_XT_MATCH_MULTIPORT=y
CONFIG_NETFILTER_XT_MATCH_STATISTIC=y
CONFIG_IP_NF_TARGET_MASQUERADE=y
CONFIG_IP6_NF_NAT=y
CONFIG_IP6_NF_TARGET_MASQUERADE=y
CONFIG_NF_TABLES=y
CONFIG_NF_TABLES_INET=y
CONFIG_NFT_COMPAT=y
CONFIG_NFT_COUNTER=y
CONFIG_NFT_CT=y
CONFIG_NFT_LIMIT=y
CONFIG_NFT_LOG=y
CONFIG_NFT_MASQ=y
CONFIG_NFT_NAT=y
CONFIG_NFT_REJECT=y
# Longhorn: volumes over iSCSI, shared volumes over NFS
CONFIG_SCSI_LOWLEVEL=y
CONFIG_ISCSI_TCP=y
CONFIG_NETWORK_FILESYSTEMS=y
CONFIG_NFS_FS=y
CONFIG_NFS_V4=y
CONFIG_NFS_V4_1=y
CONFIG_NFS_V4_2=y
CONFIG_DM_CRYPT=y
EOF
```

These make the new kernel easy to recognise and fix two things some board makers set:

```bash
cat > board.config <<EOF
# The name ends up in a folder path, so it must not contain a slash
CONFIG_LOCALVERSION="$KERNEL_SUFFIX"
# CONFIG_LOCALVERSION_AUTO is not set
# When this is on with an empty path, the kernel can't start any helper program
# CONFIG_STATIC_USERMODEHELPER is not set
EOF
```

!!! warning "Moving from 39-bit to 48-bit addresses can break a driver"

    A driver that has a 39-bit address written into it will crash. This lists suspicious lines. No output is what you want:

    ```bash
    docker run --rm -v kernel-work:/work kernel-build grep -rniE '0xffffff[89a-f]0[0-9a-f]{8}\b' linux/drivers --include='*.c' --include='*.h'
    ```

## 5. Build it

```bash
docker run --rm -v kernel-work:/work -v "$PWD":/host -e BOARD_DEFCONFIG="$BOARD_DEFCONFIG" kernel-build bash -ec 'cd linux; export ARCH=arm64 LLVM=1 LLVM_IAS=1 O=/work/out; mkdir -p $O; make O=$O $BOARD_DEFCONFIG; scripts/kconfig/merge_config.sh -m -O $O $O/.config /host/kubernetes.config /host/board.config; make O=$O olddefconfig; make O=$O -j$(nproc) Image'
```

Lots of lines ending in `not handled!` near the end are harmless. The build worked if the last line says `Leaving directory` with no `Error` above it.

The build quietly skips an option if something it depends on is missing. Check that none were skipped:

```bash
docker run --rm -v kernel-work:/work -v "$PWD":/host kernel-build bash -c 'grep -h "=y" /host/kubernetes.config | while read -r o; do grep -qxF "$o" out/.config || echo "missing: $o"; done; echo "separate modules: $(grep -c "=m" out/.config)"'
```

You want exactly one line: `separate modules: 0`.

- `missing: ...` means you have to turn on whatever that option depends on. Search for its name in the source's `Kconfig` files, add the options to `board.config`, and build again.
- Any number other than 0 means some drivers are built as separate files, which step 6 doesn't pack. Set those options to `=y` in `board.config` and build again.

Copy the result out of the container:

```bash
docker run --rm -v kernel-work:/work -v "$PWD":/host kernel-build bash -ec 'cd out; cp arch/arm64/boot/Image include/config/kernel.release modules.builtin modules.builtin.modinfo /host/package/; ls -l /host/package'
```

## 6. Turn it into an Alpine package

Don't just copy the kernel file to the node. Alpine keeps a list of the kernel's drivers next to it, and with an old list the playbook still says drivers are missing.

```bash
cat > package/APKBUILD <<EOF
pkgname=$KERNEL_PACKAGE
pkgver=$KERNEL_VERSION
pkgrel=$KERNEL_RELEASE
_kernel_file=$KERNEL_FILE
_modules_dir=$MODULES_DIR
EOF
cat >> package/APKBUILD <<'EOF'
pkgdesc="Kernel with Kubernetes support"
url="https://kernel.org"
arch="aarch64"
license="GPL-2.0-only"
options="!check !strip !tracedeps"
source="Image kernel.release modules.builtin modules.builtin.modinfo board-files.tar"

package() {
	local release="$(cat "$srcdir/kernel.release")"
	install -Dm644 "$srcdir/Image" "$pkgdir$_kernel_file"
	install -Dm644 "$srcdir/kernel.release" "$pkgdir/usr/share/kernel/${pkgname#linux-}/kernel.release"
	install -Dm644 "$srcdir/modules.builtin" "$srcdir/modules.builtin.modinfo" -t "$pkgdir/$_modules_dir/$release/"
	# Alpine deletes the driver list of a kernel without this file
	touch "$pkgdir/$_modules_dir/$release/modules.order"
	tar -C "$pkgdir" -xf "$startdir/board-files.tar"
}
EOF
```

```bash
docker run --rm --platform linux/arm64 -v "$PWD/package":/host/package alpine:3.24 sh -ec 'apk add -q alpine-sdk; cp -r /host/package /tmp/build; cd /tmp/build; abuild-keygen -an; cp ~/.abuild/*.rsa.pub /etc/apk/keys/; abuild -F checksum; abuild -F -d -P /tmp/out; cp $(find /tmp/out -name "*.apk") /host/package/kernel.apk'
```

Compare the new package with the installed one. The two lists should show the same files, apart from the version in the folder name:

```bash
tar -tzf package/kernel.apk 2>/dev/null | grep -v '^\.' | grep -v '/$' | sort; echo ---; ssh "$NODE" "apk info -qL $KERNEL_PACKAGE" | sort
```

Send it to the node:

```bash
scp package/kernel.apk "$NODE":kernel.apk
```

## 7. Install it on the node

!!! danger "Make sure you can undo this"

    If the new kernel doesn't start, you can't log in to fix it. Stay next to the board, and know how to put the old kernel back without it: a recovery mode, a serial cable, or plugging its storage into another computer.

Is the node already in the cluster? Then [drain it](https://kubernetes.io/docs/tasks/administer-cluster/safely-drain-node/) first.

Log in to the node. **Everything from here on runs there:**

```bash
ssh "$NODE"
```

```bash
sudo apk add --allow-untrusted ./kernel.apk
```

`--allow-untrusted` is needed because you built the package yourself, so Alpine doesn't know who signed it.

Now find out whether you need step 8:

```bash
test -e /boot/boot.img -a -e /dev/disk/by-partlabel/boot && echo "do step 8" || echo "skip to step 9"
```

## 8. Write the boot partition

On these boards the kernel also has to be written to its own partition. Until you do, the board keeps starting the old one.

Check that the new image fits:

```bash
test "$(stat -c %s /boot/boot.img)" -le "$(sudo blockdev --getsize64 /dev/disk/by-partlabel/boot)" && echo "it fits" || echo "STOP: too big"
```

If it's too big, go back to step 4 and turn off things a server never uses in `board.config`, such as sound (`# CONFIG_SND is not set`), then build again.

Save the old kernel:

```bash
sudo dd if=/dev/disk/by-partlabel/boot of="$HOME/boot-old.img" bs=1M
```

Copy `boot-old.img` to your computer too. It's no use on a board that won't start.

Write the new one:

```bash
sudo dd if=/boot/boot.img of=/dev/disk/by-partlabel/boot bs=1M conv=fsync
```

Check that it was written correctly:

```bash
sudo cmp -n "$(stat -c %s /boot/boot.img)" /boot/boot.img /dev/disk/by-partlabel/boot && echo "safe to restart" || echo "DO NOT RESTART"
```

If it says `DO NOT RESTART`, put the old one back and run the check on it before anything else:

```bash
sudo dd if="$HOME/boot-old.img" of=/dev/disk/by-partlabel/boot bs=1M conv=fsync && sudo cmp "$HOME/boot-old.img" /dev/disk/by-partlabel/boot && echo "old kernel is back"
```

## 9. Restart and check

```bash
sudo reboot
```

Give it two minutes, log in again, and paste this:

```bash
uname -rv
test "$(grep -F '[stack]' /proc/self/maps | cut -d- -f1 | tr -d '\n' | wc -c)" -ge 12 && echo "48-bit addresses: ok" || echo "48-bit addresses: NO"
for m in br_netfilter overlay vxlan cls_bpf sch_ingress xt_TPROXY xt_socket iscsi_tcp nfsv4; do sudo modprobe -n "$m" && echo "$m: ok"; done
```

The first line should show your suffix and today's build date. Everything below it should say `ok`.

You're done here. Carry on with [Alpine node](adding-a-worker-node.md#alpine-node).

## Keeping it up to date

`apk upgrade` can't update this kernel, because it doesn't come from a repository. For security fixes, pull the newer source, add 1 to `KERNEL_RELEASE` in `board.env`, and go through steps 5 to 9 again.

```bash
docker run --rm -v kernel-work:/work kernel-build git -C linux pull
```
