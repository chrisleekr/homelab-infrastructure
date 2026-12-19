# alpine_setup

Prepares an Alpine Linux worker. It does the work that [`host_setup`](host-setup.md) and [`kubeadm_pre_setup`](kubeadm-pre-setup.md) do on Ubuntu, which rely on apt, UFW and systemd.

**Invoked by** play 2 (`hosts: cluster`, `serial: 1`, `become: true`), tag `alpine_setup`, only when the host runs Alpine. `host_setup` and, in play 4, `kubeadm_pre_setup` are skipped on that host.

## Task files

| File | Does |
|---|---|
| `preflight.yml` | Checks the kernel and the node, and stops before anything is changed |
| `upgrade-packages.yml` | Upgrades all installed packages, and restarts the node if that replaced its kernel. Tag `system_upgrade` |

`main.yml` then sets the host name to the node's `name`, switches device management from `mdev` to `udev`, installs and upgrades packages, loads kernel modules, applies sysctl settings, turns swap off, starts `iscsid`, creates `/etc/machine-id`, opens the firewall to the LAN and SSH, plus four Kubernetes ports from the tailnet when `tailscale_node_enable` is on, allows only key logins over SSH, and limits how far the battery charges where the kernel supports it. It reuses `update-sysctl.yml`, `disable-swap.yml` and `harden-sshd.yml` from `host_setup`.

## What preflight requires

| Check | Why |
|---|---|
| Programs get 48-bit addresses | `cilium-envoy` crash-loops on a kernel built with 39-bit addresses, which some arm64 vendor kernels are |
| `kmod` is installed | BusyBox's `modprobe` cannot check for a module without loading it |
| Every module in `alpine_setup_kernel_modules` exists | Pod networking, Services, and Longhorn volumes over iSCSI and NFS |
| No `docker-engine` or `containerd` package | Both own files this repository installs, and Docker would share containerd with Kubernetes |
| `eudev-netifnames` is not installed, unless `udev` already runs | Its rules rename network cards, so the restart after the switch to `udev` would cut the connection |
| Tailscale is in iptables mode, if it has already run on the node | Its nftables rules stop Cilium from adding its own. See [`tailscale_node`](tailscale-node.md) |

## Variables

| Variable | Purpose |
|---|---|
| `alpine_setup_packages` | Packages that kubelet, Longhorn and the playbook need |
| `alpine_setup_kernel_modules` | Modules the kernel must have, built in or loadable |
| `alpine_setup_battery_limit` | Battery level in percent where charging stops, `80` by default. Used only if the kernel has `/sys/class/power_supply/battery/batt_full_capacity` |

## Handlers notified

| Handler | When |
|---|---|
| `Reboot host` | `udev` was not managing devices yet. kubelet finds iSCSI disks under `/dev/disk/by-path`, which `mdev` does not create |
| `reload sshd`, in play 2's `handlers/sshd.yml` | `/etc/ssh/sshd_config.d/00-hardening.conf` changed. OpenRC checks the configuration first, so a bad file leaves sshd running as it was |

## Re-run behaviour

Idempotent. A second run reports no changes and does not restart the node, unless Alpine has released new packages since.

Python is installed before this role, in play 2's `pre_tasks`, because gathering facts needs it.

## Gotchas

!!! danger "Never restart or reload the `nftables` service on a joined node"

    Both flush every table, including the rules Cilium added, and Cilium does not restore them. Pods then lose internet access until the node's Cilium pod is restarted. The role replaces only the `inet filter` table when its rules change.

!!! warning "Firewall rules must go in Alpine's own table"

    Alpine's base rules drop forwarded traffic. A drop is final in nftables, so an accept rule in another table cannot undo it. Add rules to `/etc/nftables.d/`, in `table inet filter`.

!!! note "The switch to `udev` keeps network card names"

    `setup-devd udev` installs `eudev` without `eudev-netifnames`, which holds the rules that rename cards to names like `enp1s0`. The node comes back from the restart on the same addresses. Preflight stops if that package is already installed.

!!! warning "A new kernel restarts the node"

    Every run upgrades packages. If that replaces the kernel, the modules of the running one are gone, so the role drains the node, restarts it, waits until it is Ready and uncordons it. To upgrade at another time, add `--skip-tags system_upgrade`.

!!! note "Upgraded services keep running the old version"

    Alpine does not restart a service when its package is upgraded. Without a new kernel, the fix takes effect at the next restart of the service or the node.

!!! note "Kernels from outside Alpine's repositories are not upgraded"

    `apk upgrade` only knows packages in the node's repositories. Update a [custom kernel](../../operations/alpine-custom-kernel.md) by hand.

!!! note "No fail2ban"

    OpenSSH on Alpine already slows down repeated failed logins through `PerSourcePenalties`.

!!! note "No systemd journal"

    Datadog runs on the node and collects metrics and container logs, but kernel, kubelet and containerd messages are not shipped. Read them on the node with `logread` or in the syslog file.
