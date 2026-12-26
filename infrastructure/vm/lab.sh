#!/usr/bin/env bash
# Build and manage the two-VM lab with libvirt/KVM.
# Usage: infrastructure/vm/lab.sh up|deploy|status|ssh gateway|ssh backend|down
# "down" deletes the lab VMs, their disks and the lab networks.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
state=${WAF_LAB_DIR:-$HOME/.cache/waf-lab}
image_url=https://cloud-images.ubuntu.com/noble/current
export LIBVIRT_DEFAULT_URI=qemu:///system
declare -A addr=([gateway]=192.168.56.10 [backend]=10.56.0.20)
ssh_opts=(-i "$state/id_ed25519" -o IdentitiesOnly=yes -o UserKnownHostsFile="$state/known_hosts"
  -o StrictHostKeyChecking=accept-new -o ConnectTimeout=3 -o LogLevel=ERROR
  -o ControlMaster=auto -o ControlPath="$state/ssh-%C" -o ControlPersist=30
  -o ServerAliveInterval=2 -o ServerAliveCountMax=3)

vm_ssh() { local vm=$1; shift; ssh "${ssh_opts[@]}" "wafadmin@${addr[$vm]}" "$@"; }

get_image() {
  [[ -f $state/noble.img ]] && return
  curl -fsSL -o "$state/noble-server-cloudimg-amd64.img" "$image_url/noble-server-cloudimg-amd64.img"
  (cd "$state" && curl -fsSL "$image_url/SHA256SUMS" | grep ' \*noble-server-cloudimg-amd64.img$' | sha256sum -c --quiet)
  mv "$state/noble-server-cloudimg-amd64.img" "$state/noble.img"
}

nic() { # name mac address [default gateway]
  printf '  %s:\n    match: {macaddress: "%s"}\n    set-name: %s\n    addresses: [%s/24]\n' "$1" "$2" "$1" "$3"
  [[ -z ${4:-} ]] || printf '    routes: [{to: default, via: %s}]\n    nameservers: {addresses: [%s]}\n' "$4" "$4"
}

create_vm() {
  local vm=$1 name=waf-$1 seed=$state/seed-$1 nets
  virsh dominfo "$name" &>/dev/null && { virsh start "$name" &>/dev/null || true; return; }
  mkdir -p "$seed"
  printf 'instance-id: %s-1\nlocal-hostname: %s-vm\n' "$name" "$vm" > "$seed/meta-data"
  cat > "$seed/user-data" <<CLOUD
#cloud-config
users:
  - name: wafadmin
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd: true
    ssh_authorized_keys: ["$(cat "$state/id_ed25519.pub")"]
ssh_pwauth: false
disable_root: true
CLOUD
  { printf 'version: 2\nethernets:\n'
    if [[ $vm == gateway ]]; then
      nic client0 52:54:00:56:00:10 192.168.56.10 192.168.56.1
      nic private0 52:54:00:56:01:10 10.56.0.10
    else
      nic private0 52:54:00:56:01:20 10.56.0.20 10.56.0.1
    fi; } > "$seed/network-config"
  xorriso -as mkisofs -quiet -V cidata -J -r -o "$seed.iso" "$seed" 2>/dev/null
  virsh -q vol-create-as waf-lab "$name-seed.iso" "$(stat -c %s "$seed.iso")" --format raw
  virsh -q vol-upload --pool waf-lab "$name-seed.iso" "$seed.iso"
  virsh -q vol-create-as waf-lab "$name.qcow2" 12G --format qcow2 --backing-vol noble.img --backing-vol-format qcow2
  nets=(--network "network=waf-private,mac=52:54:00:56:01:20")
  [[ $vm == backend ]] || nets=(--network "network=waf-client,mac=52:54:00:56:00:10"
    --network "network=waf-private,mac=52:54:00:56:01:10")
  virt-install --quiet --name "$name" --memory 1536 --vcpus 2 --osinfo ubuntu24.04 --import \
    --disk "vol=waf-lab/$name.qcow2" --disk "vol=waf-lab/$name-seed.iso,device=cdrom" \
    "${nets[@]}" --graphics none --noautoconsole
}

wait_ssh() {
  for _ in {1..60}; do vm_ssh "$1" true 2>/dev/null && return; sleep 2; done
  echo "$1 VM did not answer on SSH" >&2; return 1
}

deploy_vm() {
  local vm=$1
  wait_ssh "$vm"
  vm_ssh "$vm" 'cloud-init status --wait >/dev/null || true; rm -rf src && mkdir src'
  tar -C "$root" --exclude=.venv --exclude=__pycache__ --exclude='.env' -cf - backend gateway infrastructure | vm_ssh "$vm" 'tar -C src -xf -'
  if [[ $vm == gateway ]]; then
    tar -C "$state/tls" -cf - server.crt server.key | vm_ssh gateway 'umask 077; mkdir -p src/tls; tar -C src/tls -xf -'
    vm_ssh gateway 'sudo src/gateway/install.sh src/tls; rc=$?; rm -rf src/tls; exit $rc'
  else
    vm_ssh backend 'sudo src/infrastructure/systemd/install-backend.sh'
  fi
}

deploy() {
  [[ -f $state/tls/server.crt ]] || "$root/gateway/tls/make-certs.sh" "$state/tls"
  deploy_vm backend & local b=$!
  deploy_vm gateway & local g=$!
  local rc=0; wait $b || rc=1; wait $g || rc=1
  return $rc
}

up() {
  mkdir -p "$state"; chmod 700 "$state"
  [[ -f $state/id_ed25519 ]] || ssh-keygen -q -t ed25519 -N '' -C waf-lab -f "$state/id_ed25519"
  get_image
  if ! virsh pool-info waf-lab &>/dev/null; then
    virsh -q pool-define-as waf-lab dir --target /var/lib/libvirt/images/waf-lab
    virsh -q pool-build waf-lab
  fi
  virsh pool-start waf-lab &>/dev/null || true
  if ! virsh vol-info --pool waf-lab noble.img &>/dev/null; then
    virsh -q vol-create-as waf-lab noble.img "$(stat -c %s "$state/noble.img")" --format raw
    virsh -q vol-upload --pool waf-lab noble.img "$state/noble.img"
    virsh -q pool-refresh waf-lab
  fi
  local n
  for n in waf-client waf-private; do
    virsh net-info "$n" &>/dev/null || virsh -q net-define "$root/infrastructure/networking/$n.xml"
    virsh net-start "$n" &>/dev/null || true
  done
  create_vm backend; create_vm gateway
  deploy
}

down() {
  local v n
  for v in waf-gateway waf-backend; do
    virsh destroy "$v" &>/dev/null || true
    virsh undefine "$v" &>/dev/null || true
    virsh vol-delete --pool waf-lab "$v.qcow2" &>/dev/null || true
    virsh vol-delete --pool waf-lab "$v-seed.iso" &>/dev/null || true
  done
  for n in waf-client waf-private; do
    virsh net-destroy "$n" &>/dev/null || true
    virsh net-undefine "$n" &>/dev/null || true
  done
  virsh vol-delete --pool waf-lab noble.img &>/dev/null || true
  virsh pool-destroy waf-lab &>/dev/null || true
  virsh pool-undefine waf-lab &>/dev/null || true
  rm -f "$state/known_hosts"
}

case "${1:-}" in
  up|deploy|down) "$1" ;;
  status) virsh list --all; virsh net-list --all ;;
  ssh) shift; vm_ssh "$@" ;;
  *) sed -n '2,5p' "$0"; exit 2 ;;
esac
