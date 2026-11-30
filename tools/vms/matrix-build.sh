#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Build the driver at a git ref on the regression-matrix VMs, against every kernel
# that has headers installed in each VM. W=1; any warning counts as a failure.
# Each build must give its kernel's way of keeping other drivers off a dead card
# (modinfo dead_block) as DEAD_BLOCK below has it: a mismatch fails, and so do a
# kernel built that the table lacks and one in it that its VM did not build.
# Optional: --load (insmod/rmmod of the running kernel's build; no card needed, so
# only module init/exit and symbol resolution are tested, and the sleep backstop
# with no card: its device bound, a suspend to idle with pm_test at "freezer"
# through, and at "devices" refused at its prepare with exp_pm 9), --dkms (dkms add/build
# for every kernel with headers, then remove).
# Starts shut-off VMs and powers them off afterwards. Never touches the VM that
# holds the card unless it is named explicitly (and then never loads the module).
# Logs: tests/logs/matrix/<UTC>-<sha>/<vm>.log + summary.tsv
# Usage: tools/vms/matrix-build.sh [-r REF] [-j N] [--load] [--dkms] [VM...]
#   default VMs: every libvirt domain gc573-* except gc573-ref (vendor driver,
#   kernel 5.4 is outside the supported range) and gc573-dev (agent bring-up VM),
#   gc573-build (packaging, no kernel headers) and gc573-ubuntu2604sb (Secure
#   Boot: ubuntu2604's kernels, and it loads no unsigned module). The first two
#   are refused even when named: both claim the card when they start.
# Needs: sudo (virsh), ssh aliases = VM names (tools/vms/create.sh, mint.sh).
set -euo pipefail

# The way each kernel must get (src/compat.h, from Kbuild's GC573_HAVE_* header
# probes), by kernel release: its VM and the dead_block value. A probe that stops
# matching its headers changes the value with no build error, so this is the
# check. A kernel added to or gone from a VM: change the table, from what that
# kernel's headers have (tests/logs/matrix/20261127T125115Z-82ad8565d4dd).
declare -A DEAD_BLOCK=(
  [5.14.0-741.26.1.el9_9.x86_64]="gc573-alma9 match_driver"
  [6.12.0-264.20.1.el10_3.x86_64]="gc573-alma10 generic,pci_dev"
  [6.14.0-37-generic]="gc573-mint223 match_driver"
  [6.17.0-14-generic]="gc573-mint223 pci_dev"
  [6.18.65-061865-generic]="gc573-ubuntu2604 generic"
  [7.0.0-43-generic]="gc573-ubuntu2604 generic"
  [7.0.0-44-generic]="gc573-ubuntu2604 generic"
  [7.3.4-300.fc45.x86_64]="gc573-fedora45 generic"
)

REF=HEAD J=1 LOAD=0 DKMS=0 VMS=()
while [ $# -gt 0 ]; do
  case $1 in
    -r) REF=$2; shift 2 ;;
    -j) J=$2; shift 2 ;;
    --load) LOAD=1; shift ;;
    --dkms) DKMS=1; shift ;;
    -h|--help) sed -n '3,20p' "$0"; exit 0 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) VMS+=("$1"); shift ;;
  esac
done

root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
sha=$(git -C "$root" rev-parse --short=12 "$REF^{commit}")
# sudo: cached credential, a tty prompt, or SUDO_ASKPASS (used automatically without a tty)
sudo -n true 2>/dev/null || sudo -v || { echo "sudo: no credential" >&2; exit 2; }
if [ ${#VMS[@]} -eq 0 ]; then
  mapfile -t VMS < <(sudo virsh list --all --name | grep '^gc573-' | grep -vx -e gc573-ref -e gc573-dev -e gc573-build -e gc573-ubuntu2604sb)
fi
for vm in "${VMS[@]}"; do
  case $vm in gc573-dev|gc573-ref) echo "refusing $vm (it claims the card at start; not a matrix VM)" >&2; exit 2 ;; esac
done
card=$("$root/tools/vms/card.sh" --where 2>/dev/null || true)
out=$root/tests/logs/matrix/$(date -u +%Y%m%dT%H%M%SZ)-$sha
mkdir -p "$out"
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=5)

# Runs inside the VM. Args: load(0/1) dkms(0/1). Prints RESULT lines.
remote() {
  cat <<'EOS'
set -uo pipefail
load=$1 dkms=$2
cd ~/gc573-matrix/gc573
. /etc/os-release
echo "distro: $PRETTY_NAME"; echo "running: $(uname -r)"; echo "cc: $(gcc --version | head -1)"
# The sleep backstop with no card (re-review of 5ec1a5a, R1 and R2): its
# device gc573-sleep bound, debugfs gc573/stops 0. With /sys/power/pm_test
# at "freezer" (the notifiers, the freezer, 1 s, thaw: no device touched)
# a suspend to idle goes through; at "devices" with exp_pm 9 (the
# notifiers bypassed, one stop counted) the backstop alone refuses it at
# its prepare, before any device's suspend. Never a devices-level sleep
# that goes through: every device in the VM is suspended and resumed, and
# a virtio-gpu without freeze/restore (EL9's 5.14, 6.8) comes back dead.
# gc573-alma9 then hung at its poweroff, systemd blocked on the console
# (tests/logs/matrix/20261127T185721Z-cff5a98378fb). Prints STATUS<tab>detail; the kernel log cleared after
backstop() {
  local p=/sys/power dl=/sys/module/suspend/parameters/pm_test_delay d0 st l1 l2 ok=1 ref=0
  [ -e /sys/bus/platform/devices/gc573-sleep/driver ] || { echo "FAIL	no gc573-sleep device bound"; return; }
  st=$(sudo cat /sys/kernel/debug/gc573/stops 2>/dev/null)
  [ "$st" = 0 ] || { echo "FAIL	debugfs gc573/stops reads '$st'"; return; }
  if [ ! -e $p/pm_test ] || ! grep -qw devices $p/pm_test || ! grep -qw freeze $p/state; then
    echo "SKIP	gc573-sleep bound, stops 0; no pm_test devices level or no freeze state"; return
  fi
  d0=$(cat $dl 2>/dev/null)
  [ -z "$d0" ] || echo 1 | sudo tee $dl > /dev/null
  echo freezer | sudo tee $p/pm_test > /dev/null
  sudo dmesg -C
  echo freeze | sudo tee $p/state > /dev/null 2>&1 || ok=0
  l1=$(sudo dmesg)
  echo devices | sudo tee $p/pm_test > /dev/null
  echo 9 | sudo tee /sys/module/gc573/parameters/exp_pm > /dev/null
  sudo dmesg -C
  echo freeze | sudo tee $p/state > /dev/null 2>&1 || ref=1
  l2=$(sudo dmesg)
  echo 0 | sudo tee /sys/module/gc573/parameters/exp_pm > /dev/null
  echo none | sudo tee $p/pm_test > /dev/null
  [ -z "$d0" ] || echo "$d0" | sudo tee $dl > /dev/null
  sudo dmesg -C
  if [ $ok = 1 ] && grep -q 'suspend debug: Waiting' <<< "$l1" && ! grep -q 'system sleep refused' <<< "$l1" &&
    [ $ref = 1 ] && grep -qF 'gc573-sleep: system sleep refused: 1 DMA stop(s) not confirmed yet' <<< "$l2" &&
    ! grep -q 'suspend debug: Waiting' <<< "$l2"; then
    echo "PASS	gc573-sleep bound, stops 0; pm_test freezer: suspend to idle went through, nothing refused; pm_test devices with exp_pm 9: the backstop alone refused it, before any device's suspend"
  else
    echo "FAIL	went through: $ok, refused with exp_pm 9: $ref; $(grep -hE 'gc573|PM: (suspend|Some)|suspend debug' <<< "$l1
$l2" | tr '\n' ' ' | cut -c1-400)"
  fi
}
kernels=()
for b in /lib/modules/*/build; do [ -e "$b/Makefile" ] && kernels+=("$(basename "$(dirname "$b")")"); done
[ ${#kernels[@]} -gt 0 ] || echo "RESULT	-	build	FAIL	no kernel headers installed"
for k in "${kernels[@]}"; do
  echo "=== build $k"
  make -s clean KDIR=/lib/modules/$k/build >/dev/null 2>&1 || true
  make KDIR=/lib/modules/$k/build W=1 > build.log 2>&1; rc=$?
  cat build.log
  w=$(grep -c 'warning:' build.log || true)
  ko=$(find . -name gc573.ko -newer build.log -o -name gc573.ko -print 2>/dev/null | head -1)
  if [ $rc -ne 0 ]; then echo "RESULT	$k	build	FAIL	rc=$rc warnings=$w"
  elif [ "$w" -gt 0 ]; then echo "RESULT	$k	build	FAIL	warnings=$w"
  else echo "RESULT	$k	build	PASS	$(modinfo -F vermagic "$ko" 2>/dev/null | cut -d' ' -f1) dead_block=$(modinfo -F dead_block "$ko" 2>/dev/null)"; fi
  if [ "$load" = 1 ] && [ "$k" = "$(uname -r)" ] && [ $rc -eq 0 ]; then
    echo "=== load $k"
    deps=$(modinfo -F depends "$ko" | tr ',' ' ')
    [ -n "$deps" ] && sudo modprobe -a $deps
    sudo dmesg -C
    if msg=$(sudo insmod "$ko" 2>&1); then
      lsmod | grep -w gc573 || true
      # the load's kernel log, then the backstop's own, then the unload's
      kl=$(sudo dmesg)
      bs=$(backstop)
      sudo rmmod gc573
      kl+=$'\n'$(sudo dmesg)
      # the unsigned-module taint line is expected
      if grep -v 'module verification failed' <<< "$kl" | grep -E -i 'WARNING:|BUG:|Oops|Call Trace|gc573.*(error|fail)'; then
        echo "RESULT	$k	load	FAIL	dmesg"
      else echo "RESULT	$k	load	PASS	init/exit (no card)"; fi
      echo "RESULT	$k	backstop	$bs"
    elif echo "$msg" | grep -q -i 'key was rejected\|required key not available'; then
      echo "RESULT	$k	load	SKIP	secure boot rejects unsigned module"
    else echo "$msg"; echo "RESULT	$k	load	FAIL	insmod"; fi
  fi
done
if [ "$dkms" = 1 ]; then
  ver=$(sed -n 's/^PACKAGE_VERSION="\(.*\)"/\1/p' dkms.conf)
  echo "=== dkms gc573/$ver"
  sudo dkms remove "gc573/$ver" --all >/dev/null 2>&1 || true
  sudo rm -rf "/usr/src/gc573-$ver"; sudo cp -r . "/usr/src/gc573-$ver"
  sudo dkms add "gc573/$ver" >/dev/null
  for k in "${kernels[@]}"; do
    if sudo dkms build "gc573/$ver" -k "$k" 2>&1 | tail -5; then
      echo "RESULT	$k	dkms	PASS	build"
    else
      sudo cat "/var/lib/dkms/gc573/$ver/build/make.log" 2>/dev/null | tail -30
      echo "RESULT	$k	dkms	FAIL	build"
    fi
  done
  sudo dkms remove "gc573/$ver" --all >/dev/null 2>&1 || true
  sudo rm -rf "/usr/src/gc573-$ver"
fi
EOS
}

wait_ssh() {
  local vm=$1 i
  for i in $(seq 1 60); do "${SSH[@]}" "$vm" true 2>/dev/null && return 0; sleep 4; done
  return 1
}

# dead_block RESULT lines: each kernel whose build passed against DEAD_BLOCK, and
# DEAD_BLOCK's kernels of this VM that it has no build of. $1: the VM; stdin:
# the VM's RESULT lines
dead_block_check() {
  local vm=$1 tag k step res detail got want seen=" "
  while IFS=$'\t' read -r tag k step res detail; do
    [ "$tag" = RESULT ] && [ "$step" = build ] || continue
    seen="$seen$k "
    [ "$res" = PASS ] || continue
    got=
    case $detail in *dead_block=*) got=${detail##*dead_block=} ;; esac
    want=${DEAD_BLOCK[$k]:-}
    if [ -z "$want" ]; then
      printf 'RESULT\t%s\tdead_block\tFAIL\t%s; this kernel is not in DEAD_BLOCK (matrix-build.sh)\n' "$k" "${got:-none}"
    elif [ "${want%% *}" != "$vm" ]; then
      printf 'RESULT\t%s\tdead_block\tFAIL\t%s; DEAD_BLOCK has this kernel for %s\n' "$k" "${got:-none}" "${want%% *}"
    elif [ "$got" = "${want#* }" ]; then
      printf 'RESULT\t%s\tdead_block\tPASS\t%s\n' "$k" "$got"
    else
      printf 'RESULT\t%s\tdead_block\tFAIL\t%s, not %s: a Kbuild header probe (GC573_HAVE_*) no longer matches\n' \
        "$k" "${got:-none}" "${want#* }"
    fi
  done
  for k in "${!DEAD_BLOCK[@]}"; do
    want=${DEAD_BLOCK[$k]}
    [ "${want%% *}" = "$vm" ] || continue
    case $seen in
      *" $k "*) ;;
      *) printf 'RESULT\t%s\tdead_block\tFAIL\tin DEAD_BLOCK for %s, but no build of it here (headers gone?)\n' "$k" "$vm" ;;
    esac
  done
}

one() {
  local vm=$1 log=$out/$1.log started=0 load=$LOAD i o
  [ "$vm" = "$card" ] && load=0
  {
    echo "vm: $vm  ref: $sha  date: $(date -u +%FT%TZ)"
    if [ "$(sudo virsh domstate "$vm")" != running ]; then
      sudo virsh start "$vm" >/dev/null; started=1
    fi
    if ! wait_ssh "$vm"; then
      echo "RESULT	-	ssh	FAIL	no ssh after 240 s"
    else
      git -C "$root" archive --format=tar --prefix=gc573/ "$sha" |
        "${SSH[@]}" "$vm" 'rm -rf ~/gc573-matrix && mkdir -p ~/gc573-matrix && tar -x -C ~/gc573-matrix'
      o=$("${SSH[@]}" "$vm" bash -s -- "$load" "$DKMS" < <(remote) 2>&1) || true
      printf '%s\n' "$o"
      { grep -P '^RESULT\t' <<< "$o" || true; } | dead_block_check "$vm" || true
    fi
    # a shutdown turns the bus mastering of a card the VM holds off (spec/pci.md)
    if [ $started = 1 ] && ! "$root/tools/vms/card-idle.sh" "$vm"; then
      echo "note: $vm left running: card-idle.sh says its card is not idle"
    elif [ $started = 1 ]; then
      "${SSH[@]}" "$vm" sudo poweroff >/dev/null 2>&1 || true
      for i in $(seq 1 45); do [ "$(sudo virsh domstate "$vm")" = "shut off" ] && break; sleep 4; done
      [ "$(sudo virsh domstate "$vm")" = "shut off" ] || { sudo virsh shutdown "$vm" >/dev/null 2>&1; echo "note: $vm still running after poweroff"; }
    fi
  } > "$log" 2>&1
}

for vm in "${VMS[@]}"; do
  while [ "$(jobs -rp | wc -l)" -ge "$J" ]; do wait -n || true; done
  one "$vm" &
done
wait

{
  printf 'vm\tdistro\tkernel\tstep\tresult\tdetail\n'
  for vm in "${VMS[@]}"; do
    d=$(sed -n 's/^distro: //p' "$out/$vm.log" | head -1)
    grep -P '^RESULT\t' "$out/$vm.log" | cut -f2- | sed "s|^|$vm\t${d:-?}\t|" ||
      printf '%s\t%s\t-\t-\tFAIL\tno results\n' "$vm" "${d:-?}"
  done
} > "$out/summary.tsv"
column -t -s $'\t' "$out/summary.tsv"
echo "logs: $out"
! grep -q -P '\tFAIL\t' "$out/summary.tsv"
