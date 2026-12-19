# Adding a worker node

Joins an additional machine to the existing kubeadm cluster as a worker.

The join itself is generic: any Ubuntu or Alpine machine reachable over SSH with passwordless sudo can become a worker, arm64 or amd64. Only the **image preparation** in steps 1-3 is Raspberry Pi specific, because the cloud-init seed partition only exists on Ubuntu's single-board-computer images.

- **Raspberry Pi**: start at step 1. After flashing, the only manual action is copying two files onto the SD card.
- **Any other machine** (an amd64 mini-PC, a VM): install Ubuntu Server however you normally would, ensure SSH plus passwordless sudo for your user, then **skip to step 4**.
- **An Alpine machine**: see [Alpine node](#alpine-node), then go to step 4.
- **A cloud machine**: this page does not apply. Stage 0 creates the host and puts it on the tailnet, and the ordering differs enough to warrant its own page. See [Oracle free tier worker](oracle-free-tier-worker.md).

## How it works

```mermaid
flowchart TD
    Flash["Raspberry Pi only: flash Ubuntu Server arm64<br/>Imager, no customisation"]
    Seed["Raspberry Pi only: copy user-data and<br/>network-config onto system-boot"]
    Boot["First boot: hostname, static IP or wifi,<br/>SSH key, passwordless sudo"]
    Env["Add the node to the worker_hosts_json secret in Bitwarden"]
    Play["task stage1:ansible:playbook:worker"]
    Ready["Node Ready, tainted, opt-in only"]:::done

    Flash --> Seed --> Boot --> Env --> Play --> Ready

    classDef done stroke:#388e3c,stroke-width:2px
```

## 1. Flash the image (Raspberry Pi)

In Raspberry Pi Imager, pick **Other general-purpose OS → Ubuntu → Ubuntu Server (64-bit)**.

There are two easy mistakes here, and both produce a Pi that looks fine and then fails confusingly.

**It must be Ubuntu, not Raspberry Pi OS.** Imager offers Raspberry Pi OS first. Both ship cloud-init and both are arm64, so it looks like it should work, but stage1 targets Ubuntu and three things break on Raspberry Pi OS:

- it uses NetworkManager rather than netplan, so the `network-config` seed below does not apply as written and the node comes up on DHCP;
- it runs `dphys-swapfile`, which re-enables swap on every boot, and **kubelet refuses to start while swap is on**. `host_setup` only does `swapoff -a` plus an `/etc/fstab` edit, which does not stop it;
- it has no `apparmor` unit, so `kubeadm_pre_setup`'s apparmor task errors.

**It must be Server, not Desktop.** A worker is headless, so a desktop image spends a large share of a Pi's limited RAM on GNOME and gdm3. The desktop image's cloud-init seed also creates a 1 GB swap file by default, and swap stops kubelet from starting.

Tell them apart from the boot partition alone, before you ever boot the Pi:

| Check | Ubuntu Server | Ubuntu Desktop | Raspberry Pi OS |
|---|---|---|---|
| Partition name | `system-boot` | `system-boot` | `bootfs` |
| `network-config` file | present | **absent** | absent |
| `user-data` contains | a `chpasswd:` block | **`users: []` and `swap:`** | commented examples |

**Skip the customisation dialog** (the gear icon). Imager can pre-seed a hostname, user and SSH key, but it cannot set an SSH port, a static IP, or wifi, and whatever it writes is overwritten in the next step anyway. Keeping the config in a file under version control beats keeping it in a GUI dialog.

## 2. Seed cloud-init (Raspberry Pi)

Re-insert the card. The FAT32 `system-boot` partition mounts automatically (`/Volumes/system-boot` on macOS). If it mounts as `bootfs`, you flashed Raspberry Pi OS; go back to step 1.

Copy **both** example files over the matching files on that partition. Filenames are exact: no extension, UTF-8 without BOM.

| Copy | Over | Sets |
|---|---|---|
| [`user-data.example`](https://github.com/chrisleekr/homelab-infrastructure/blob/main/stage1/cloud-init/raspberry-pi/user-data.example) | `user-data` | hostname, user, SSH key, sudo, SSH port |
| [`network-config.example`](https://github.com/chrisleekr/homelab-infrastructure/blob/main/stage1/cloud-init/raspberry-pi/network-config.example) | `network-config` | static IP, or wifi |

Then fill in the placeholders. Three values **must** agree with this node's entry in `worker_hosts_json` (step 4), or the join will fail or the node will be unreachable:

| `user-data` / `network-config` | must equal | `worker_hosts_json` |
|---|---|---|
| `hostname` | = | `name`; kubeadm registers the node under its hostname |
| `addresses` (in `network-config`) | = | `host` |
| `users: - name:` | = | `user` |

Also replace `ssh_authorized_keys` with your own public key, change the `chpasswd` recovery password from `changeme`, and set the gateway and nameservers in `network-config` to match your LAN.

**sshd stays on the default port 22. Do not change it in the seed.** Ubuntu socket-activates sshd, and a partial `ssh.socket` override in cloud-init leaves the daemon bound to nothing on *both* ports, which locks you out with no recovery but a re-flash (learned the hard way). A worker is LAN-only and never port-forwarded, so 22 is fine (UFW rate-`limit`s it). Leave `port` out of `worker_hosts_json`, or set it to `22`. If you want a non-standard port, change it on the live node after join. See "Changing the SSH port later".

**The recovery password is deliberate.** `ssh_pwauth: true` plus a `chpasswd` password means a wrong SSH key cannot lock you out. Harden it after join (see below).

Networking goes in `network-config` rather than being hand-written into `/etc/netplan` from `user-data`. It is the mechanism the image's own boot-partition README documents, and because `meta-data` sets `dsmode: local`, cloud-init applies it *before* bringing the network up, so the Pi comes up directly on its static address instead of taking a DHCP lease first and switching. Note cloud-init only reads it on **first boot**; to change the address later, edit `/etc/netplan/50-cloud-init.yaml` on the node and run `netplan apply`.

## 3. Boot and verify (Raspberry Pi)

Boot the Pi. First boot takes a few minutes: cloud-init creates the user, applies the network, and starts `ssh.socket` on port 22.

Confirm you can reach it (use `wlan0` instead of `eth0` if you configured wifi):

```bash
ssh ubuntu@192.168.1.102 'hostname; ip -4 addr | grep inet; sudo -n true && echo "passwordless sudo OK"'
```

Expect the hostname you set, the static address, and `passwordless sudo OK`. All three matter: a wrong hostname breaks the kubeadm join, and sudo that prompts breaks the playbook.

If SSH is refused but the Pi answers `ping`, log in on a monitor as `ubuntu` with the `chpasswd` password, then check `cloud-init status --long` and `systemctl status ssh.service`.

This is the only manual touch in the process.

## Alpine node

Once it's in the cluster, an Alpine worker behaves like an Ubuntu one. The playbook installs Python, sets the host name, switches device management to `udev`, which Longhorn's volumes need, and turns off password logins over SSH. Only passwordless `sudo` has to be set up by hand.

You need a machine running Alpine, with an ordinary user that can log in over SSH with a key. Log in to it and become root. If it has no `sudo` yet, use `su -` instead:

```bash
sudo -i
```

Set the user Ansible will log in as. **This is the only line to edit:**

```bash
NODE_USER=ubuntu
```

Then paste the rest as it is:

```bash
command -v sudo || apk add sudo
echo "$NODE_USER ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/ansible
chmod 440 /etc/sudoers.d/ansible
```

In your router, reserve the node's current address so it never changes.

Back on your computer, check that Ansible will be able to use it. Put in your own user and address:

```bash
ssh ubuntu@192.168.1.102 'sudo -n true && echo "passwordless sudo OK"'
```

You should see `passwordless sudo OK`. Now carry on with step 4. Use the same user there, and put the Alpine node **last** in the list. Workers are set up one after another and the first problem stops the run, so a new node at the end can't hold up the others. The `name` you give it there also becomes its host name.

The playbook checks the node before it changes anything and tells you what's missing. If it complains about the kernel, see [Custom kernel for an Alpine node](alpine-custom-kernel.md). The first run restarts the node once, to start `udev`, and waits for it to come back.

## 4. Declare the node

Set the `worker_hosts_json` secret in Bitwarden (raw JSON value, no `\"` escaping needed, since `bws run` injects it natively). One JSON object per worker:

```json
[{"name":"worker-01","host":"192.168.1.102","user":"ubuntu","labels":{"node.homelab/class":"low-power"}}]
```

Every key is documented in [Inventory and groups](../stage1/inventory.md#declaring-workers). Three of them have to agree with what you seeded in step 2:

| Key | Must match |
|---|---|
| `name` | The cloud-init `hostname`. It also becomes the Kubernetes node name |
| `host` | `addresses` in `network-config` |
| `user` | `users: - name:` in `user-data` |

`port` is not one of them. Leave it out, or set it to `22`, as step 2 explains.

If host Tailscale is on (`tailscale_node_enable` is `true`), also give the worker a `tailscale_hostname_suffix`, such as `worker-02`, and store a new single-use auth key as `tailscale_auth_key` before the run. Nodes that have already joined never read the key again. [`tailscale_node`](../stage1/roles/tailscale-node.md#generating-the-auth-key) explains how to make one.

Adding a second worker means appending a second object. No YAML changes.

## 5. Provision and join

```bash
task stage1:ansible:playbook:worker
```

That goes through **every** worker, and also installs Ubuntu package updates on the ones you already have. To leave those alone and only set up the new one, run this instead, with your node's name:

```bash
cd stage1 && ansible-playbook --ask-become-pass -i inventories/inventory.yml site.yml --limit 'localhost:worker-02' --skip-tags post_setup
```

Ansible warns `Could not match supplied host pattern` at the start. That's fine: it only learns about the node once the playbook is running.

The playbook runs host hardening, installs the container runtime and kubelet, and joins the node. On cgroup v2 (Ubuntu 22.04+, what this repo targets) the memory cgroup controller is already on, so nothing reboots. Only a legacy cgroup v1 image triggers the one-time reboot.

The architecture is detected per host, so an arm64 worker joining an amd64 control plane gets arm64 binaries automatically. Nothing needs setting for this.

## 6. Verify

```bash
kubectl get nodes -o wide
kubectl describe node worker-01 | grep -A2 Taints
kubectl get pods -A -o wide --field-selector spec.nodeName=worker-01
```

Expect the node `Ready` with the architecture of the machine you added (`ARCH=arm64` for a Pi, `amd64` for an x86 box), carrying its `node.homelab/class:NoSchedule` taint, and running only the components that deliberately tolerate it:

| Component | Why it tolerates the taint |
|-----------|----------------------------|
| `cilium`, `kube-proxy` | CNI and service proxy, required on every node |
| `node-exporter` | Node metrics |
| `longhorn-manager`, `longhorn-csi-plugin`, `instance-manager`, `engine-image` | Let pods here mount Longhorn volumes. Replicas do **not** land on the worker: it has no `node.longhorn.io/create-default-disk=true` label, so Longhorn gives it no disk |
| `datadog-agent` | Node metrics, logs and OOM-kill events |

Anything else running there tolerates the taint unexpectedly and should be pinned back to the control plane with a `nodeSelector` in stage2.

The Longhorn and Datadog tolerations match on the taint key alone (`operator: Exists`), so they cover any `node.homelab/class` value rather than one specific class.

## Scheduling onto the worker

Workers are tainted by default, because a Raspberry Pi is a poor place for the scheduler to put things by accident, and because an arm64 node cannot run the amd64-only images in this cluster (GitLab in particular). Nothing lands there unless it opts in.

To run a workload on the worker, tolerate the taint:

```yaml
tolerations:
  - key: node.homelab/class
    operator: Equal
    value: low-power
    effect: NoSchedule
nodeSelector:
  kubernetes.io/arch: arm64
```

Three ways to change the policy, in increasing order of scope:

- **One schedulable worker**: give that node `"taints": []` in `worker_hosts_json`.
- **A different taint for one node**: give that node its own `taints` list, e.g. a GPU key.
- **A different fleet-wide default**: set the `worker_default_taints` secret in Bitwarden.

## Harden the worker after join

The playbook does this on every worker, Ubuntu and Alpine. It writes `/etc/ssh/sshd_config.d/00-hardening.conf`, which turns off password, keyboard-interactive and root logins, then reloads sshd. It runs after Ansible has logged in with a key, so key logins are known to work. The control plane is left as it is.

The seed leaves password logins on, so a wrong SSH key cannot lock you out during bring-up. The first playbook run turns them off.

Check on the worker that it took effect. Both lines must end in `no`:

```bash
sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin)'
```

If the node says `sshd` is not found, it runs the PAM build of OpenSSH, so use `sudo sshd.pam -T` there.

You can also lock the user's password, so it cannot be used at the console either. Only do this when sudo works without a password, otherwise sudo stops working. The command checks that first:

```bash
sudo -n true && sudo passwd -l ubuntu
```

## Changing the SSH port later

The seed deliberately leaves sshd on port 22, because changing it in cloud-init is what caused a full lockout during this project's bring-up: Ubuntu socket-activates sshd, and a first-boot `ssh.socket` override that clears 22 but fails to bind the new port leaves the daemon dead on both, with no way in.

If you want a non-standard port, do it on the **live** node, where 22 stays reachable as a fallback until the new port is confirmed, and where you can see which unit is actually in use first:

```bash
# 1. see how sshd is activated on this image (socket vs service)
systemctl status ssh.socket ssh.service --no-pager

# 2. if socket-activated, override the socket (empty ListenStream clears the default 22):
sudo install -d /etc/systemd/system/ssh.socket.d
printf '[Socket]\nListenStream=\nListenStream=2222\n' | sudo tee /etc/systemd/system/ssh.socket.d/listen.conf
sudo systemctl daemon-reload && sudo systemctl restart ssh.socket

# 3. from ANOTHER terminal, confirm the new port works BEFORE closing the old session:
ssh -p 2222 ubuntu@192.168.1.102 true && echo "2222 OK"
```

Then set `"port": "2222"` for this node in `worker_hosts_json` and open it in the firewall. Automating this in `host_setup` is a possible follow-up; today the repo never manages the sshd port (the control plane's port was set at OS-install time too).

## Removing a worker

```bash
kubectl drain worker-01 --ignore-daemonsets --delete-emptydir-data
kubectl delete node worker-01
```

Then remove the object from `worker_hosts_json`. Emptying the list restores the original single-node cluster: every worker play becomes a no-op.

## A note on the memory cgroup and boot layout

kubelet requires the memory cgroup controller. Every Ubuntu since 21.10 (so 22.04, 24.04, 26.04) uses cgroup v2, which enables it by default. `host_setup` checks `/sys/fs/cgroup/cgroup.controllers` and, finding `memory` already present, does nothing. The step only acts on legacy cgroup v1 images (older Raspberry Pi / ARM SBC builds), where it appends `cgroup_enable=memory` to the kernel command line and reboots once.

On that v1 fallback, mind the Ubuntu 26.04 A/B boot scheme (`piboot-try`): the command line lives at `/boot/firmware/current/cmdline.txt`, and a kernel update rotates `current/` into `old/` and regenerates a fresh `current/`. A manual edit there does **not** persist across kernel updates and may need re-applying. This does not affect the cgroup v2 images this repo targets, where the step is a no-op. ([reference](https://ubuntu.com/hardware/docs/boards/explanations/piboot-ab))

## Known gaps

- **SD card endurance.** kubelet and containerd write constantly. Booting from a USB SSD is worth considering for a long-lived node.

Worker upgrades are automated: bumping `kubeadm_version` drains, upgrades and uncordons each worker one at a time. See [Kubernetes upgrades](kubernetes-upgrades.md).
