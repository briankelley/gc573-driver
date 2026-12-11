#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Test tools/install.sh and tools/uninstall.sh at a git ref in gc573-dev,
# or (--state-only) in the matrix VM that holds the card for its soak
# (the matrix VMs have none otherwise: install-test.sh). Run on
# the host; everything it changes is inside gc573-dev, apart from the test
# pattern on the loopback output (tools/testsrc/show.sh, as tests/live.sh).
# A persistent driverctl override to vfio-pci plays a host that passes the
# card to a virtual machine. In the VM vfio-pci cannot take the card (no
# IOMMU), so the card then sits unbound and overridden.
#   prepare            development module unloaded (OBS stopped), no gc573
#                      in DKMS; driverctl installed, the override saved
#                      (driverctl --noprobe, or it would not save it)
#   install-notty      no terminal, no option: installed with DKMS, the card
#                      left alone, gc573 kept from loading by alias
#   permanent-refused  --permanent without a terminal and --yes: refused
#                      before anything is done
#   install-3          terminal, choice 3: the card left alone
#   boot-race          why the modprobe.d entry: without it, a reboot has
#                      gc573 probe the card before driverctl's unit applies
#                      the saved override (the entry is put back after)
#   install-1          terminal, the default choice (1): gc573 has the card
#                      for this boot, the override still saved
#   reboot-this-boot   after a reboot gc573 is not even loaded (no probe at
#                      boot) and the saved override holds the card again
#   install-this-boot  --this-boot without a terminal: gc573 has the card;
#                      the input locks at 1920x1080 and 30 frames stream
#   uninstall-this-boot  the saved override loaded again, nothing left
#   install-permanent  --permanent --yes: the override removed and recorded,
#                      gc573 has the card, loads by alias from now on
#   reboot-permanent   after a reboot gc573 loaded by alias and bound; the
#                      input locks, 30 frames stream
#   uninstall-permanent  terminal, Enter (yes): the override back as it was,
#                      nothing left in DKMS, /lib/modules or /usr/src
#   no-override        without any override: install.sh takes the card at
#                      once and lets gc573 load by alias only after that
#                      first probe worked; uninstall.sh --yes leaves nothing
# Then with PipeWire holding the card, as on a desktop: the VM's udev rule
# that keeps PipeWire off the card is lifted, and WirePlumber keeps the
# card's ALSA control node open while gc573 has it (tools/card-release.sh):
#   pw-install         no override: gc573 takes the card, WirePlumber holds it
#   pw-update          install.sh again: the card taken from the old gc573,
#                      which unloads; the new one has the card, held again
#   holder-refused     sleep holding the video node: install.sh and
#                      uninstall.sh (no --yes) refuse, name it, change
#                      nothing on the card
#   holder-yes         uninstall.sh --yes: sleep loses the card; gc573 cannot
#                      unload while it keeps the old node open, so it gets
#                      the card back (files removed); once sleep has ended,
#                      uninstall.sh again unloads it and leaves nothing
#   pw-uninstall       install.sh, then uninstall.sh (no --yes): gc573
#                      unloads although WirePlumber held the card
#   pw-stream-refused  install.sh, then pw-record from the GC573's PipeWire
#                      node: PipeWire holds the card's PCM node (a stream).
#                      install.sh (an update) and uninstall.sh without --yes
#                      refuse, name it as PipeWire streaming, and change
#                      nothing (the stream runs on); with --yes the update
#                      goes through, and so does uninstall.sh --yes on a
#                      new recording, leaving nothing
#   pw-this-boot       the override saved again: --this-boot, then
#                      --this-boot again (an update) while WirePlumber holds
#                      the card
#   pw-uninstall-this-boot  uninstall.sh: the card taken from gc573, the
#                      saved override loaded again, nothing left; then the
#                      override unset and the udev rule back
# Then the holders an unbind would wait for (tools/card-release.sh):
#   blocker-alsa       install.sh: gc573 has the card; sleep holding its ALSA
#                      control node (opened as root by the holder itself,
#                      sh -c 'exec sleep ... < node': no sudo holds it too):
#                      install.sh --yes and uninstall.sh --yes refuse, name
#                      it, change nothing
#   blocker-i2c        "options gc573 i2c_bus1=1" in modprobe.d, install.sh
#                      (an update): bus 1's i2c-dev node, root's only; sleep
#                      holding it, as above: install.sh --yes and
#                      uninstall.sh --yes refuse
#   unbind-timeout     the i2c-dev node in flight in a unix socket (no /proc
#                      fd shows it): uninstall.sh --yes takes the card, the
#                      unbind does not finish within 10 s, exit 1
#   pending-refused    install.sh and uninstall.sh refuse at once while that
#                      unbind waits; once the holder ends it finishes, and
#                      uninstall.sh leaves nothing; the modprobe.d file goes
# Then an update from 34066fe (re-review of 5ec1a5a, R-F1-update), whose
# teardown turned the card's bus mastering off when it let go of the card;
# no override:
#   update-control-on  34066fe's install.sh takes the card; power/control
#                      on; install.sh (the update): the new gc573 finds bus
#                      mastering off after a bring-up and refuses the card,
#                      install.sh says why (exit 1), every system sleep is
#                      refused (pm_test freezer); after a reboot install.sh
#                      takes the card, 30 frames stream; uninstall.sh --yes
#                      leaves nothing
#   update-control-auto  the same with power/control at auto: the PCI
#                      core's runtime resume at the probe restores the
#                      command register saved while bus mastering was on,
#                      so the new gc573 finds it on and takes the card at
#                      once; 30 frames stream; uninstall.sh --yes leaves
#                      nothing
#   dead-refused       install.sh --permanent --yes (the override removed and
#                      recorded), then exp_stop_fault=4: uninstall.sh --yes
#                      takes the card, and its teardown counts the stop as
#                      failed, so the card is dead until reboot. The release
#                      says so and stops: no rebind, the override not put
#                      back. install.sh and uninstall.sh --yes then refuse at
#                      once ("Reboot first"; nothing changed); after a reboot
#                      (card-idle.sh first) uninstall.sh --yes puts the
#                      override back and leaves nothing
#   cleanup            driverctl purged, as before the test; reboot (then
#                      tools/vmbuild.sh load for development)
# --state-only VM: in VM (a matrix VM the card is attached to, the
# development module loaded or not, no override): DKMS's own load
# (framework.conf modprobe_on_install, printed) and, where
# alsa-state.service is active, the system sound service, whose alsactl
# keeps the card's ALSA control node open while a driver has the card
# (tools/card-release.sh; where it is not active, its checks hold):
#   state-prepare      the development module released (uninstall.sh
#                      --yes), nothing installed, the service active
#   dkms-no-bind       install.sh --no-bind: the DKMS install loads no gc573
#                      ("no driver bound yet"), the card stays unbound, gc573
#                      is not loaded, the no-autoload entry stays for boot
#   state-install      install.sh: no driver bound yet after the DKMS install;
#                      install.sh's own probe takes the card, autoload on
#                      after it; alsactl holds the card
#   state-update       install.sh --this-boot without --yes (an update; no
#                      override: installs as usual): the service stopped and
#                      started again (another main process), the card taken
#                      from the old gc573, which unloads; the new one has
#                      it, alsactl holds it again; the input locks and 30
#                      frames stream
#   state-uninstall    uninstall.sh without --yes, the card bound and held:
#                      the service stopped and started again, gc573
#                      unloaded, nothing left
#   state-reinstall    install.sh: no driver bound yet after the DKMS install,
#                      the card back with gc573, held by alsactl again; it
#                      streams
#   state-cleanup      uninstall.sh again: nothing left, the service active
#                      (then tools/vmbuild.sh load for the soaks)
# --pw-only: prepare, then (the override unset) the PipeWire and holder
# steps and cleanup: no reboot before cleanup, about 12 minutes.
# --dead-only: prepare, dead-refused and cleanup: two reboots, about 5
# minutes. --update-only: prepare, the two update steps and cleanup: four
# reboots
# Log: tests/logs/install/<UTC>-<sha>/<VM>-card.log (+ summary.tsv)
# Usage: tools/vms/install-card-test.sh [-r REF] [--pw-only | --dead-only | --update-only | --state-only VM]
set -uo pipefail

REF=HEAD VM=gc573-dev pw_only=0 dead_only=0 update_only=0 state_only=0
OLD=34066fe	# the update steps' older build
while [ $# -gt 0 ]; do
	case $1 in
	-r) REF=$2; shift 2 ;;
	--pw-only) pw_only=1; shift ;;
	--dead-only) dead_only=1; shift ;;
	--update-only) update_only=1; shift ;;
	--state-only) state_only=1; VM=${2:-}; shift 2 || shift ;;
	-h|--help) sed -n '3,/^# Usage:/p' "$0"; exit 0 ;;
	*) echo "unknown argument $1" >&2; exit 2 ;;
	esac
done
[ $((pw_only + dead_only + update_only + state_only)) -le 1 ] ||
	{ echo "--pw-only, --dead-only, --update-only and --state-only exclude each other" >&2; exit 2; }
case $state_only:$VM in
1:gc573-dev | 1:gc573-ref | 1:)
	echo "--state-only needs a matrix VM that holds the card (not gc573-dev or gc573-ref)" >&2
	exit 2 ;;
esac
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
sha=$(git -C "$root" rev-parse --short=12 "$REF^{commit}")
out=$root/tests/logs/install/$(date -u +%Y%m%dT%H%M%SZ)-$sha
mkdir -p "$out"
log=$out/$VM-card.log
export DISPLAY=${DISPLAY:-:0} XAUTHORITY=${XAUTHORITY:-$HOME/.Xauthority}
OUTPUT=${GC573_OUTPUT:-DVI-D-0}
ALIAS=pci:v00001461d00000054sv00001461sd00005730bc04sc00i00

vm() { ssh -n -o BatchMode=yes -o ConnectTimeout=5 "$VM" "$@"; }
# with a terminal, $1 typed as the answer
vm_tty() { printf '%s\n' "$1" | ssh -tt -o BatchMode=yes "$VM" "$2" | tr -d '\r'; }
res() { printf 'RESULT\t%s\t%s\t%s\n' "$1" "$2" "$3"; }
wait_boot() {	# $1: boot id before
	local i
	for i in $(seq 90); do
		sleep 2
		b=$(vm cat /proc/sys/kernel/random/boot_id 2>/dev/null) || continue
		[ "$b" != "$1" ] && return 0
	done
	return 1
}
state() {	# driver bound, override, loaded, autoload off, install state, DKMS
	vm "d=/sys/bus/pci/devices/$bdf; echo \"driver: \$([ -L \$d/driver ] && basename \$(readlink \$d/driver)) override: \$(cat \$d/driver_override) persisted: \$(cat /etc/driverctl.d/pci-$bdf 2>/dev/null) loaded: \$([ -d /sys/module/gc573 ] && echo yes || echo no) noload: \$([ -f /etc/modprobe.d/gc573-no-autoload.conf ] && echo yes || echo no) state: \$(sudo cat /var/lib/gc573-install/state 2>/dev/null) dkms: \$(dkms status gc573 2>/dev/null | tr '\n' ' ') video: \$(ls \$d/video4linux 2>/dev/null | tr '\n' ' ') alsa: \$(cat \$d/sound/card*/id 2>/dev/null)\""
}
has() { grep -q -- "$1" <<< "$2"; }
# the input locked at 1920x1080 and 30 frames streamed (show.sh's pattern)
stream_check() {
	"$root/tools/testsrc/show.sh" "$OUTPUT" 1920x1080 60 > /dev/null 2>&1 ||
		{ sleep 5; "$root/tools/testsrc/show.sh" "$OUTPUT" 1920x1080 60 > /dev/null 2>&1; }
	q=none
	for _ in $(seq 30); do
		# until locked: while the source settles, the query can fail with
		# ENOLCK, and v4l2-ctl then prints the zeroed timings (0x0)
		q=$(vm "v4l2-ctl -d /dev/\$(ls /sys/bus/pci/devices/$bdf/video4linux | head -1) --query-dv-timings 2>/dev/null | grep -E 'Active (width|height)' | awk '{ print \$3 }' | paste -sd x")
		[ "$q" = 1920x1080 ] && break
		sleep 1
	done
	c=$(vm "v4l2-ctl -d /dev/\$(ls /sys/bus/pci/devices/$bdf/video4linux | head -1) --set-dv-bt-timings query --stream-mmap --stream-count 30 2>&1 | tail -1; echo rc=\${PIPESTATUS[0]}" | tr '\n' ' ')
	"$root/tools/testsrc/show.sh" --off > /dev/null 2>&1
	echo "  lock: $q; capture: $c"
	[ "$q" = 1920x1080 ] && has 'rc=0' "$c"
}
reboot_vm() {
	local b0
	# a reboot turns the card's bus mastering off (spec/pci.md)
	"$root/tools/vms/card-idle.sh" "$VM" ||
		{ echo "  no reboot of $VM: card-idle.sh says the card is not idle"; return 1; }
	b0=$(vm cat /proc/sys/kernel/random/boot_id)
	vm "sudo systemctl reboot" 2>/dev/null
	wait_boot "$b0" && sleep 5
}
I="cd ~/gc573-install/gc573 && sudo bash tools/install.sh"
U="cd ~/gc573-install/gc573 && sudo bash tools/uninstall.sh"
# PipeWire off the card (the VM's udev rule, tools/devvm) or on it, as on a
# desktop: then WirePlumber keeps the card's ALSA control node open while a
# driver has the card
PW_RULE=/etc/udev/rules.d/90-gc573-pulse-ignore.rules
pw_rule() {	# off: the rule lifted; on: back
	if [ "$1" = off ]; then
		vm "[ ! -e $PW_RULE ] || sudo mv $PW_RULE $PW_RULE.off"
	else
		vm "[ ! -e $PW_RULE.off ] || sudo mv $PW_RULE.off $PW_RULE"
	fi
	vm "sudo udevadm control --reload && sudo udevadm trigger -s sound -c change &&
		sudo udevadm settle && systemctl --user restart wireplumber"
}
# "pid comm" of each process with one of the card's nodes open (video,
# media, the ALSA card's), by fuser: not the scripts' own way of finding them
holders() {
	vm "d=/sys/bus/pci/devices/$bdf; n=\$( { ls -d \$d/video4linux/* \$d/media[0-9]* 2>/dev/null | sed 's#.*/#/dev/#'
		for c in \$d/sound/card[0-9]*; do [ -e \$c ] && ls -d /dev/snd/controlC\${c##*card} /dev/snd/*C\${c##*card}D* 2>/dev/null; done; } )
		[ -z \"\$n\" ] || for p in \$(sudo fuser \$n 2>/dev/null | tr -cs '0-9' ' '); do echo \"\$p \$(cat /proc/\$p/comm 2>/dev/null)\"; done | sort -u -n" |
		tr '\n' ' '
}
wait_pw_hold() {	# up to 15 s for WirePlumber to open the card
	local h
	for _ in $(seq 30); do
		h=$(holders)
		has wireplumber "$h" && break
		sleep 0.5
	done
	echo "$h"
}
not_left() { vm "sudo dkms status 2>/dev/null | grep gc573; find /lib/modules /usr/src -name 'gc573*' 2>/dev/null; lsmod | grep -w gc573" | tr '\n' ' '; }
# the GC573's PipeWire source node (pw-dump can print more than one array)
pw_node() {
	vm "pw-dump 2>/dev/null | python3 -c '
import json, sys
s = sys.stdin.read(); d = json.JSONDecoder(); i = 0; objs = []
while True:
    while i < len(s) and s[i].isspace():
        i += 1
    if i >= len(s):
        break
    v, i = d.raw_decode(s, i)
    objs += v if isinstance(v, list) else [v]
for o in objs:
    p = (o.get(\"info\") or {}).get(\"props\") or {}
    if p.get(\"media.class\") == \"Audio/Source\" and p.get(\"node.name\", \"\").startswith(\"alsa_input.pci-$(tr : _ <<< "$bdf")\"):
        print(p[\"node.name\"])
        break
'"
}
# pw-record from PipeWire node $1 into a scratch file, in the background
# (no move to another source when the card goes); prints its pid
pw_rec() {
	vm "nohup pw-record --target '$1' -P '{ node.dont-reconnect = true node.name = gc573-install-test }' /tmp/gc573-pw-stream.wav > /dev/null 2>&1 & echo \$!"
}
# the card's capture PCM state (/proc/asound): RUNNING while a stream runs
pcm_state() {
	vm "c=\$(ls -d /sys/bus/pci/devices/$bdf/sound/card[0-9]* 2>/dev/null | head -1); s=;
		[ -n \"\$c\" ] && s=\$(sed -n 's/^state: //p' /proc/asound/card\${c##*card}/pcm0c/sub0/status 2>/dev/null); echo \${s:-closed}"
}
# the pids holding the card's capture PCM node open, by fuser
pcm_holders() {
	vm "c=\$(ls -d /sys/bus/pci/devices/$bdf/sound/card[0-9]* 2>/dev/null | head -1);
		[ -n \"\$c\" ] && sudo fuser /dev/snd/pcmC\${c##*card}D0c 2>/dev/null | tr -cs '0-9' ' '"
}
# A root process holding node $2 open: sleep $1 (a duration no other step
# uses, to find it by). Root's own sh opens the node and then becomes the
# sleep (exec), so the holder is that one process. With "sudo sleep <
# node" the user's shell would open it (i2c-dev nodes are root's only),
# and sudo would hold it as well
root_holder() {
	vm "sudo nohup sh -c 'exec sleep $1 < $2' > /dev/null 2>&1 &"
}
holder_pid() {	# that holder's pid once it runs (up to 5 s), or nothing
	vm "for i in \$(seq 25); do pgrep -x -f 'sleep $1' && exit 0; sleep 0.2; done"
}
# A system sleep as far as the freezer stage (pm_test): went, refused, or
# untried without pm_test
sleep_try() {
	vm "p=/sys/power; [ -e \$p/pm_test ] || { echo untried; exit 0; }
		echo freezer | sudo tee \$p/pm_test > /dev/null
		if echo freeze | sudo tee \$p/state > /dev/null 2>&1; then echo went; else echo refused; fi
		echo none | sudo tee \$p/pm_test > /dev/null"
}
wait_running() {	# up to 10 s for the card's PCM to run
	local st=closed
	for _ in $(seq 20); do
		st=$(pcm_state)
		[ "$st" = RUNNING ] && break
		sleep 0.5
	done
	echo "$st"
}

{
echo "# install.sh / uninstall.sh with the card, $VM"
echo "date: $(date -u '+%Y-%m-%d %H:%M:%S UTC')  ref: $REF ($sha)"
echo "vm: $(vm '. /etc/os-release; echo "$PRETTY_NAME, kernel $(uname -r)"')"
bdf=$(vm "lspci -D -d 1461:0054 | cut -d' ' -f1")
echo "card: $bdf"
[ -n "$bdf" ] || { echo "no card in $VM"; exit 2; }

if [ $state_only = 1 ]; then
SVC=alsa-state.service
# the system sound service: active or not, and its main process
svc() { vm "systemctl is-active $SVC; systemctl show -p MainPID --value $SVC" | paste -sd ' '; }
wait_state_hold() {	# up to 15 s for alsactl to open the card's control node
	local h
	for _ in $(seq 30); do
		h=$(holders)
		has alsactl "$h" && break
		sleep 0.5
	done
	echo "$h"
}
# Where the service runs (svc_on=1): active again after a step, with another
# main process when the step had to stop it ($1 before, $2 after, $3
# stopped 1/0); alsactl holding the card ($1 holders); the release's lines
# about it ($1 the output). Where it does not, each holds
svc_ok() {
	[ "$svc_on" = 1 ] || return 0
	[ "${2%% *}" = active ] || return 1
	[ "$3" = 0 ] || [ "${2#* }" != "${1#* }" ]
}
held() { [ "$svc_on" = 0 ] || has alsactl "$1"; }
svc_lines() {
	[ "$svc_on" = 0 ] ||
		{ has "stopping $SVC, which has the card's control node open" "$1" && has "started $SVC again" "$1"; }
}
echo "=== state-prepare"
a0=$(svc); echo "  $SVC: $a0"
svc_on=0
vm "systemctl cat $SVC > /dev/null 2>&1 && [ -e /etc/alsa/state-daemon.conf ]" && svc_on=1
mo=$(vm "grep -h '^[[:space:]]*modprobe_on_install' /etc/dkms/framework.conf /etc/dkms/framework.conf.d/*.conf 2>/dev/null | tail -1")
dv=$(vm "dkms --version 2>/dev/null | head -1")
echo "  dkms: ${dv:-?}, framework.conf: ${mo:-modprobe_on_install not set}"
vm "sudo rmmod gc573 2>/dev/null; true"
h=$(holders); echo "  holders: $h"
git -C "$root" archive --prefix=gc573/ "$REF" | ssh -o BatchMode=yes "$VM" 'rm -rf ~/gc573-install && mkdir -p ~/gc573-install && tar -x -C ~/gc573-install'
o=$(vm "$U --yes" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
a1=$(svc); echo "  $SVC: $a1"
if [ $rc = 0 ] && has 'loaded: no' "$s" && has 'state:  dkms:  video' "$s" && { [ "${a0%% *}" != active ] || svc_ok "$a0" "$a1" 0; }; then
	res state-prepare PASS "nothing installed, gc573 not loaded; $SVC: $a1$([ $svc_on = 1 ] || echo ' (not in use here: its checks hold trivially)'); ${dv:-dkms ?}, ${mo:-modprobe_on_install not set}"
else
	res state-prepare FAIL "exit $rc; $SVC '$a1'; $s"
fi

echo "=== dkms-no-bind"
o=$(vm "$I --no-bind" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
if [ $rc = 0 ] && has 'no driver bound yet' "$o" && has 'the card is left alone (--no-bind), now and at boot' "$o" &&
	has 'driver:  override' "$s" && has 'loaded: no noload: yes' "$s"; then
	res dkms-no-bind PASS "install.sh --no-bind: the DKMS install loaded no gc573 (no driver bound yet), the card left unbound, gc573 not loaded, the no-autoload entry kept for boot"
else
	res dkms-no-bind FAIL "exit $rc; $s"
fi

echo "=== state-install"
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
h=$(wait_state_hold); echo "  holders: $h"
a1=$(svc); echo "  $SVC: $a1"
if [ $rc = 0 ] && has 'no driver bound yet' "$o" && has 'the card is up' "$o" && has 'loads by itself from now on' "$o" &&
	has 'driver: gc573' "$s" && has 'noload: no' "$s" && held "$h" && svc_ok "$a1" "$a1" 0; then
	res state-install PASS "install.sh: the DKMS install loaded no gc573 (no driver bound yet); install.sh's own probe took the card, autoload on after it$([ $svc_on = 0 ] || echo ", and $SVC's alsactl holds its control node ($h)")"
else
	res state-install FAIL "exit $rc; holders '$h'; $SVC '$a1'; $s"
fi

echo "=== state-update"
# the release names the processes that hold the card ("taking the card
# from gc573 (open now by ...)") and says nothing where none does (a
# server with no sound service: gc573-ubuntu2604)
h0=$h
o=$(vm "$I --this-boot" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
h=$(wait_state_hold); echo "  holders: $h"
a2=$(svc); echo "  $SVC: $a2"
if [ $rc = 0 ] && { [ -z "${h0// /}" ] || has 'taking the card from gc573 (open now by' "$o"; } && svc_lines "$o" &&
	has 'reloading gc573' "$o" && has 'the card is up' "$o" && has 'driver: gc573' "$s" && held "$h" &&
	svc_ok "$a1" "$a2" 1 && stream_check; then
	res state-update PASS "install.sh --this-boot (no --yes): the card taken from the old gc573$([ -n "${h0// /}" ] || echo " (no process held it)"), which unloaded$([ $svc_on = 0 ] || echo ", with $SVC stopped and started again ($a1 -> $a2)"); the new one has the card$([ $svc_on = 0 ] || echo ", held again"); it streams"
else
	res state-update FAIL "exit $rc; holders '$h'; $SVC '$a1' -> '$a2'; $s"
fi

echo "=== state-uninstall"
o=$(vm "$U" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
left=$(not_left)
a3=$(svc); echo "  $SVC: $a3; left: '$left'"
if [ $rc = 0 ] && svc_lines "$o" && has 'unloaded gc573' "$o" && has 'loaded: no' "$s" && [ -z "$left" ] &&
	svc_ok "$a2" "$a3" 1; then
	res state-uninstall PASS "uninstall.sh (no --yes) with the card bound$([ $svc_on = 0 ] || echo " and held by $SVC: stopped and started again ($a2 -> $a3)"); gc573 unloaded, nothing left"
else
	res state-uninstall FAIL "exit $rc; $SVC '$a2' -> '$a3'; left '$left'; $s"
fi

echo "=== state-reinstall"
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
h=$(wait_state_hold); echo "  holders: $h"
a4=$(svc); echo "  $SVC: $a4"
if [ $rc = 0 ] && has 'no driver bound yet' "$o" && has 'the card is up' "$o" && has 'driver: gc573' "$s" && held "$h" &&
	svc_ok "$a3" "$a4" 0 && stream_check; then
	res state-reinstall PASS "install.sh again: the DKMS install loaded no gc573 (no driver bound yet), install.sh's probe took the card$([ $svc_on = 0 ] || echo ", $SVC's alsactl holds it again ($a4)"); it streams"
else
	res state-reinstall FAIL "exit $rc; holders '$h'; $SVC '$a4'; $s"
fi

echo "=== state-cleanup"
o=$(vm "$U" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
vm "rm -rf ~/gc573-install"
s=$(state); left=$(not_left)
a5=$(svc); echo "  $s; $SVC: $a5; left: '$left'"
if [ $rc = 0 ] && svc_lines "$o" && has 'loaded: no' "$s" && [ -z "$left" ] && svc_ok "$a4" "$a5" 1; then
	res state-cleanup PASS "uninstall.sh (no --yes) again: nothing left$([ $svc_on = 0 ] || echo ", $SVC active ($a5)"); the development module next: tools/vmbuild.sh load"
else
	res state-cleanup FAIL "exit $rc; $SVC '$a5'; left '$left'; $s"
fi
else
echo "=== prepare"
vm "pkill -x obs; sleep 2; sudo rmmod gc573 2>/dev/null; true"
git -C "$root" archive --prefix=gc573/ "$REF" | ssh -o BatchMode=yes "$VM" 'rm -rf ~/gc573-install && mkdir -p ~/gc573-install && tar -x -C ~/gc573-install'
vm "$U --yes" | sed 's/^/  /'
vm "sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q driverctl" | tail -1
vm "sudo driverctl --noprobe set-override $bdf vfio-pci" 2>&1 | sed 's/^/  /'
s=$(state); echo "  $s"
if has 'override: vfio-pci persisted: vfio-pci' "$s" && ! has 'driver: gc573' "$s" && has 'noload: no state:  dkms' "$s"; then
	res prepare PASS "override $bdf -> vfio-pci saved, card not bound to gc573, nothing installed"
else
	res prepare FAIL "$s"
fi

if [ $dead_only = 1 ]; then
	:
elif [ $pw_only = 0 ] && [ $update_only = 0 ]; then
echo "=== install-notty"
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
if [ $rc = 0 ] && has 'no terminal, and none of' "$o" && has 'install.sh --this-boot' "$o" &&
	has 'install.sh --permanent' "$o" && has 'persisted: vfio-pci' "$s" && has 'dkms: gc573/' "$s" &&
	has 'loaded: no noload: yes' "$s" && ! has 'driver: gc573' "$s"; then
	res install-notty PASS "exit 0; installed ($(grep -o 'dkms: [^,]*, [^,]*' <<< "$s")); the card left alone, gc573 not loaded, autoload off; the options printed"
else
	res install-notty FAIL "exit $rc; $s"
fi

echo "=== permanent-refused"
t0=$(date +%s)
o=$(vm "$I --permanent" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
if [ $rc = 1 ] && has 'add --yes' "$o" && ! has 'building' "$o" && has 'persisted: vfio-pci' "$s"; then
	res permanent-refused PASS "exit 1 in $(( $(date +%s) - t0 )) s, before the build; the override still saved"
else
	res permanent-refused FAIL "exit $rc; $s"
fi

echo "=== install-3"
o=$(vm_tty 3 "$I"); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
if [ $rc = 0 ] && has 'Choose 1, 2 or 3' "$o" && has 'the card stays with vfio-pci' "$o" &&
	has 'persisted: vfio-pci' "$s" && has 'noload: yes' "$s" && ! has 'driver: gc573' "$s"; then
	res install-3 PASS "asked; 3: the card left alone, autoload off"
else
	res install-3 FAIL "exit $rc; $s"
fi

echo "=== boot-race"
# why the modprobe.d entry: without it, does gc573 take the card at boot
# before driverctl's unit gives it to the saved override's driver?
vm "sudo mv /etc/modprobe.d/gc573-no-autoload.conf /var/tmp/gc573-no-autoload.conf"
if reboot_vm; then
	s=$(state); echo "  $s"
	k=$(vm "sudo dmesg | grep -E '\\] gc573 [0-9a-f]{4}:' | head -3")
	echo "$k" | sed 's/^/  /'
	vm "systemctl --no-pager status 'driverctl@*' 2>&1 | grep -E 'Active|load-override' | head -3" | sed 's/^/  /'
	if [ -n "$k" ] && has 'override: vfio-pci persisted: vfio-pci' "$s"; then
		res boot-race PASS "without the entry gc573 probed the card at boot ($(head -1 <<< "$k" | cut -c1-80)); driverctl's unit then set the saved override"
	else
		res boot-race FAIL "no gc573 probe at boot without the entry, or the override not applied; $s"
	fi
else
	res boot-race FAIL "no new boot within 3 min"
fi
vm "sudo mv /var/tmp/gc573-no-autoload.conf /etc/modprobe.d/gc573-no-autoload.conf"

echo "=== install-1"
o=$(vm_tty '' "$I"); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
if [ $rc = 0 ] && has 'has the card for this boot' "$o" && has 'driver: gc573 override: gc573 persisted: vfio-pci' "$s" &&
	has "noload: yes state: bind this-boot $bdf vfio-pci" "$s" && has 'video: video' "$s" && has 'alsa: GC573' "$s"; then
	res install-1 PASS "asked; Enter (1): gc573 has the card for this boot, the override still saved, recorded; $(grep -o 'the card is up: .*' <<< "$o")"
else
	res install-1 FAIL "exit $rc; $s"
fi

echo "=== reboot-this-boot"
if reboot_vm; then
	s=$(state); echo "  $s"
	# the driver's own lines ("gc573 0000:07:00.0: ...", "gc573: ..."), not
	# the VM's host name
	k=$(vm "sudo dmesg | grep -cE '\\] gc573[: ]'")
	echo "  kernel log lines from gc573 since the boot: $k"
	if has 'driver:  override: vfio-pci persisted: vfio-pci loaded: no noload: yes' "$s" && [ "$k" = 0 ]; then
		res reboot-this-boot PASS "after the reboot gc573 is not loaded and never probed (no kernel log line); the saved override holds the card (driver_override vfio-pci)"
	else
		res reboot-this-boot FAIL "kernel log lines $k; $s"
	fi
else
	res reboot-this-boot FAIL "no new boot within 3 min"
fi

echo "=== install-this-boot"
o=$(vm "$I --this-boot" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
if [ $rc = 0 ] && has 'driver: gc573 override: gc573 persisted: vfio-pci' "$s" && stream_check; then
	res install-this-boot PASS "no terminal, --this-boot: gc573 has the card; input locked at $q; 30 frames streamed"
else
	res install-this-boot FAIL "exit $rc; lock '$q'; capture '$c'; $s"
fi

echo "=== uninstall-this-boot"
o=$(vm "$U" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
left=$(vm "sudo dkms status 2>/dev/null | grep gc573; find /lib/modules /usr/src -name 'gc573*' 2>/dev/null; modprobe -n -v $ALIAS 2>/dev/null | grep gc573" | tr '\n' ' ')
if [ $rc = 0 ] && has "the saved override is loaded again: $bdf -> vfio-pci" "$o" &&
	has 'driver:  override: vfio-pci persisted: vfio-pci loaded: no noload: no state:  dkms' "$s" && [ -z "$left" ]; then
	res uninstall-this-boot PASS "no terminal: the saved override loaded again (driver_override vfio-pci), gc573 unloaded, nothing left"
else
	res uninstall-this-boot FAIL "exit $rc; left '$left'; $s"
fi

echo "=== install-permanent"
o=$(vm "$I --permanent --yes" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
if [ $rc = 0 ] && has 'override removed' "$o" && has 'loads by itself from now on' "$o" &&
	has "driver: gc573 override: (null) persisted:  loaded: yes noload: no state: bind permanent $bdf vfio-pci" "$s"; then
	res install-permanent PASS "--permanent --yes: the override removed and recorded, gc573 has the card, autoload on after the first probe"
else
	res install-permanent FAIL "exit $rc; $s"
fi

echo "=== reboot-permanent"
if reboot_vm; then
	s=$(state); echo "  $s"
	if has 'driver: gc573' "$s" && has 'video: video' "$s" && has 'alsa: GC573' "$s" && stream_check; then
		res reboot-permanent PASS "gc573 loaded by its alias and bound after the boot; input locked at $q; 30 frames streamed"
	else
		res reboot-permanent FAIL "lock '$q'; capture '$c'; $s"
	fi
else
	res reboot-permanent FAIL "no new boot within 3 min"
fi

echo "=== uninstall-permanent"
o=$(vm_tty '' "$U"); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
left=$(vm "sudo dkms status 2>/dev/null | grep gc573; find /lib/modules /usr/src -name 'gc573*' 2>/dev/null; modprobe -n -v $ALIAS 2>/dev/null | grep gc573; lsmod | grep -w gc573" | tr '\n' ' ')
if [ $rc = 0 ] && has "override restored: $bdf -> vfio-pci" "$o" &&
	has 'driver:  override: vfio-pci persisted: vfio-pci loaded: no noload: no state:  dkms' "$s" && [ -z "$left" ]; then
	res uninstall-permanent PASS "asked; Enter (yes): the override back as it was, gc573 unloaded, nothing left in DKMS, /lib/modules, /usr/src"
else
	res uninstall-permanent FAIL "exit $rc; left '$left'; $s"
fi

echo "=== no-override"
vm "sudo driverctl --noprobe unset-override $bdf" 2>&1 | sed 's/^/  /'
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
o2=$(vm "$U --yes" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
s2=$(state); echo "  $s2"
left=$(vm "sudo dkms status 2>/dev/null | grep gc573; find /lib/modules /usr/src -name 'gc573*' 2>/dev/null; lsmod | grep -w gc573" | tr '\n' ' ')
if [ $rc = 0 ] && ! has 'A persistent driverctl override' "$o" && has 'loads by itself from now on' "$o" &&
	has 'driver: gc573 override: (null) persisted:  loaded: yes noload: no state:  dkms: gc573/' "$s" &&
	[ $rc2 = 0 ] && has 'driver:  override: (null) persisted:  loaded: no noload: no state:  dkms' "$s2" && [ -z "$left" ]; then
	res no-override PASS "no override: gc573 took the card at once, autoload on after that first probe; uninstall --yes left nothing"
else
	res no-override FAIL "exit $rc/$rc2; left '$left'; $s / $s2"
fi
else
	vm "sudo driverctl --noprobe unset-override $bdf" 2>&1 | sed 's/^/  /'
fi

if [ $dead_only = 0 ] && [ $update_only = 0 ]; then
echo "=== pw-install"
pw_rule off
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
h=$(wait_pw_hold); echo "  holders: $h"
if [ $rc = 0 ] && has 'the card is up' "$o" && has 'driver: gc573' "$s" && has wireplumber "$h"; then
	res pw-install PASS "the udev rule lifted, no override: gc573 has the card and WirePlumber holds it ($h)"
else
	res pw-install FAIL "exit $rc; holders '$h'; $s"
fi

echo "=== pw-update"
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
h=$(wait_pw_hold); echo "  holders: $h"
if [ $rc = 0 ] && has 'taking the card from gc573 (open now by wireplumber' "$o" && has 'reloading gc573' "$o" &&
	has 'the card is up' "$o" && has 'driver: gc573' "$s" && has wireplumber "$h"; then
	res pw-update PASS "install.sh again while WirePlumber held the card: the card taken from the old gc573, which unloaded; the new one has the card, WirePlumber holds it again"
else
	res pw-update FAIL "exit $rc; holders '$h'; $s"
fi

echo "=== holder-refused"
vdev=/dev/$(vm "ls /sys/bus/pci/devices/$bdf/video4linux | head -1")
sp=$(vm "nohup sleep 600 < $vdev > /dev/null 2>&1 & echo \$!")
sleep 1
h=$(holders); echo "  holders: $h"
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
o2=$(vm "$U" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
s2=$(state); echo "  $s2"
if has "$sp sleep" "$h" && [ $rc = 1 ] && has "the card is in use by sleep (pid $sp)" "$o" && has 'driver: gc573' "$s" &&
	[ $rc2 = 1 ] && has "the card is in use by sleep (pid $sp)" "$o2" && has 'nothing was changed' "$o2" &&
	has 'driver: gc573' "$s2" && has 'dkms: gc573/' "$s2" && vm "kill -0 $sp"; then
	res holder-refused PASS "sleep (pid $sp) with $vdev open: install.sh and uninstall.sh without --yes exit 1 and name it; the card stays with gc573, still installed"
else
	res holder-refused FAIL "holders '$h'; exit $rc/$rc2; $s / $s2"
fi

echo "=== holder-yes"
o=$(vm "$U --yes" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
alive=$(vm "kill -0 $sp 2>/dev/null && echo yes || echo no")
vm "kill $sp"
sleep 1
# the recovery: uninstall.sh again, once the holder has ended
o2=$(vm "$U" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
left=$(not_left)
echo "  sleep still running before the kill: $alive; left after the second uninstall.sh: '$left'"
if [ $rc = 0 ] && has "the card is in use by sleep (pid $sp): --yes, so it loses the card now" "$o" &&
	has 'still in use' "$o" && has 'the card goes back to it' "$o" && has 'driver: gc573' "$s" &&
	has 'loaded: yes' "$s" && has 'state:  dkms: ' "$s" && ! has 'dkms: gc573/' "$s" && [ "$alive" = yes ] &&
	[ $rc2 = 0 ] && has 'unloaded gc573' "$o2" && [ -z "$left" ]; then
	res holder-yes PASS "uninstall.sh --yes: sleep lost the card's node; gc573 could not unload while sleep kept it open, so it has the card again (its files removed); once sleep ended, uninstall.sh again unloaded it; nothing left"
else
	res holder-yes FAIL "exit $rc/$rc2; sleep running: $alive; left '$left'; $s"
fi

echo "=== pw-uninstall"
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
h=$(wait_pw_hold); echo "  holders: $h"
o2=$(vm "$U" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
s2=$(state); echo "  $s2"
left=$(not_left)
if [ $rc = 0 ] && has wireplumber "$h" && [ $rc2 = 0 ] && has 'taking the card from gc573 (open now by wireplumber' "$o2" &&
	has 'unloaded gc573' "$o2" && has 'loaded: no' "$s2" && [ -z "$left" ]; then
	res pw-uninstall PASS "uninstall.sh without --yes while WirePlumber held the card: the card taken from gc573, gc573 unloaded, nothing left"
else
	res pw-uninstall FAIL "exit $rc/$rc2; holders '$h'; left '$left'; $s2"
fi

echo "=== pw-stream-refused"
o=$(vm "$I" 2>&1); rc0=$?
echo "$o" | sed 's/^/  /'
h=$(wait_pw_hold); echo "  holders: $h"
node=$(pw_node); echo "  the GC573's PipeWire node: ${node:-none}"
pr=$(pw_rec "$node")
st=$(wait_running)
pp=$(pcm_holders | awk '{ print $1 }')
h=$(holders); echo "  pw-record pid $pr; the card's PCM $st, open by pid ${pp:-none}; holders: $h"
o=$(vm "$I" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); st1=$(pcm_state); echo "  $s; PCM $st1"
o2=$(vm "$U" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
s2=$(state); st2=$(pcm_state); echo "  $s2; PCM $st2"
refused=no
pwn="the card is in use by PipeWire, streaming the card's audio (pid $pp)"
if [ $rc0 = 0 ] && [ -n "$node" ] && [ "$st" = RUNNING ] && [ -n "$pp" ] &&
	[ $rc = 1 ] && has "$pwn" "$o" && has 'driver: gc573' "$s" && [ "$st1" = RUNNING ] &&
	[ $rc2 = 1 ] && has "$pwn" "$o2" && has 'nothing was changed' "$o2" && has 'driver: gc573' "$s2" &&
	has 'dkms: gc573/' "$s2" && [ "$st2" = RUNNING ]; then
	refused=yes
fi
o3=$(vm "$I --yes" 2>&1); rc3=$?
echo "$o3" | sed 's/^/  /'
s3=$(state); h3=$(wait_pw_hold); echo "  $s3; holders: $h3"
vm "kill $pr 2>/dev/null"
node=$(pw_node)
pr=$(pw_rec "$node")
st4=$(wait_running)
pp4=$(pcm_holders | awk '{ print $1 }')
echo "  a new pw-record (pid $pr) from ${node:-none}: the card's PCM $st4, open by pid ${pp4:-none}"
o4=$(vm "$U --yes" 2>&1); rc4=$?
echo "$o4" | sed 's/^/  /'
s4=$(state); left=$(not_left); echo "  $s4; left: '$left'"
vm "kill $pr 2>/dev/null; rm -f /tmp/gc573-pw-stream.wav"
if [ $refused = yes ] && [ $rc3 = 0 ] && has "$pwn: --yes, so it loses the card now" "$o3" &&
	has 'the card is up' "$o3" && has 'driver: gc573' "$s3" && [ "$st4" = RUNNING ] && [ $rc4 = 0 ] &&
	has "the card is in use by PipeWire, streaming the card's audio (pid $pp4): --yes, so it loses the card now" "$o4" &&
	has 'unloaded gc573' "$o4" && has 'loaded: no' "$s4" && [ -z "$left" ]; then
	res pw-stream-refused PASS "pw-record from $node: PipeWire held the card's PCM (pid $pp); install.sh and uninstall.sh without --yes exit 1, name it as PipeWire streaming the card's audio, and the stream runs on; with --yes the update went through, and uninstall.sh --yes on a new recording left nothing"
else
	res pw-stream-refused FAIL "refused without --yes: $refused (exit $rc/$rc2, PCM $st/$st1/$st2, pid ${pp:-none}); --yes: exit $rc3/$rc4, PCM $st4; left '$left'; $s3 / $s4"
fi

echo "=== pw-this-boot"
vm "sudo driverctl --noprobe set-override $bdf vfio-pci" 2>&1 | sed 's/^/  /'
o=$(vm "$I --this-boot" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
h=$(wait_pw_hold); echo "  holders: $h"
o2=$(vm "$I --this-boot" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
s2=$(state); echo "  $s2"
h2=$(wait_pw_hold); echo "  holders: $h2"
if [ $rc = 0 ] && has wireplumber "$h" && [ $rc2 = 0 ] && has 'taking the card from gc573 (open now by wireplumber' "$o2" &&
	has 'driver: gc573 override: gc573 persisted: vfio-pci' "$s2" && has wireplumber "$h2"; then
	res pw-this-boot PASS "override saved, --this-boot while WirePlumber held the card, then again (an update): taken from the old gc573, the new one has the card for this boot, held again"
else
	res pw-this-boot FAIL "exit $rc/$rc2; holders '$h' / '$h2'; $s2"
fi

echo "=== pw-uninstall-this-boot"
o=$(vm "$U" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s"
left=$(not_left)
vm "sudo driverctl --noprobe unset-override $bdf" 2>&1 | sed 's/^/  /'
pw_rule on
if [ $rc = 0 ] && has 'taking the card from gc573 (open now by wireplumber' "$o" &&
	has "the saved override is loaded again: $bdf -> vfio-pci" "$o" &&
	has 'driver:  override: vfio-pci persisted: vfio-pci loaded: no noload: no state:  dkms' "$s" && [ -z "$left" ]; then
	res pw-uninstall-this-boot PASS "uninstall.sh while WirePlumber held the card: the card taken from gc573, the saved override loaded again, nothing left"
else
	res pw-uninstall-this-boot FAIL "exit $rc; left '$left'; $s"
fi

echo "=== blocker-alsa"
o=$(vm "$I" 2>&1); rc0=$?
echo "$o" | sed 's/^/  /'
ctl=/dev/snd/controlC$(vm "c=\$(ls -d /sys/bus/pci/devices/$bdf/sound/card[0-9]* | head -1); echo \${c##*card}")
root_holder 601 "$ctl"
sp=$(holder_pid 601)
h=$(holders); echo "  holders: $h"
o=$(vm "$I --yes" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
o2=$(vm "$U --yes" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
s2=$(state); echo "  $s2"
vm "sudo pkill -x -f 'sleep 601'"
if [ $rc0 = 0 ] && [ -n "$sp" ] && has "$sp sleep" "$h" && [ $rc = 1 ] && has "open in sleep (pid $sp): an unbind would wait" "$o" &&
	[ $rc2 = 1 ] && has "open in sleep (pid $sp): an unbind would wait" "$o2" && has 'nothing was changed' "$o2" &&
	has 'driver: gc573' "$s2" && has 'dkms: gc573/' "$s2"; then
	res blocker-alsa PASS "sleep (pid $sp) with $ctl open: install.sh --yes and uninstall.sh --yes exit 1, name it, the card stays with gc573"
else
	res blocker-alsa FAIL "exit $rc0/$rc/$rc2; holders '$h'; $s2"
fi

echo "=== blocker-i2c"
vm "echo 'options gc573 i2c_bus1=1' | sudo tee /etc/modprobe.d/gc573-i2c-test.conf > /dev/null"
o=$(vm "$I" 2>&1); rc0=$?
echo "$o" | sed 's/^/  /'
i2c=$(vm "for a in /sys/bus/pci/devices/$bdf/i2c-*; do [ \"\$(cat \$a/name)\" = 'gc573 $bdf bus 1' ] && echo /dev/\${a##*/}; done")
echo "  bus 1: ${i2c:-none}"
root_holder 602 "${i2c:-/nonexistent}"
sp=$(holder_pid 602)
h=$(holders); echo "  holders: $h"
o=$(vm "$I --yes" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
o2=$(vm "$U --yes" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
s2=$(state); echo "  $s2"
vm "sudo pkill -x -f 'sleep 602'"
if [ $rc0 = 0 ] && [ -n "$i2c" ] && [ -n "$sp" ] && [ $rc = 1 ] && has "open in sleep (pid $sp): an unbind would wait" "$o" &&
	[ $rc2 = 1 ] && has "open in sleep (pid $sp): an unbind would wait" "$o2" &&
	has 'driver: gc573' "$s2" && has 'dkms: gc573/' "$s2"; then
	res blocker-i2c PASS "i2c_bus1=1: sleep (pid $sp) with $i2c open: install.sh --yes and uninstall.sh --yes exit 1, name it, the card stays with gc573"
else
	res blocker-i2c FAIL "exit $rc0/$rc/$rc2; bus 1 '${i2c:-none}'; holders '$h'; $s2"
fi

echo "=== unbind-timeout"
ssh -o BatchMode=yes "$VM" 'cat > /tmp/gc573-inflight.py' <<'EOF'
# the i2c-dev node in flight in a unix socket: no /proc fd shows it
import os, socket, sys, time
fd = os.open(sys.argv[1], os.O_RDWR)
a, b = socket.socketpair()
socket.send_fds(a, [b"x"], [fd])
os.close(fd)
print("in flight", flush=True)
time.sleep(600)
EOF
fp=$(vm "sudo nohup python3 /tmp/gc573-inflight.py ${i2c:-/nonexistent} > /tmp/gc573-inflight.out 2>&1 & echo \$!")
sleep 2
vm "cat /tmp/gc573-inflight.out" | sed 's/^/  /'
t0=$(date +%s)
o=$(vm "$U --yes" 2>&1); rc=$?
dt=$(($(date +%s) - t0))
echo "$o" | sed 's/^/  /'
s=$(state); echo "  $s (${dt} s)"
if [ $rc = 1 ] && has 'has not finished after 10 s' "$o" && has 'run this again once the unbind has finished' "$o" &&
	has 'driver:  ' "$s" && has 'loaded: yes' "$s" && [ "$dt" -ge 10 ] && [ "$dt" -le 25 ]; then
	res unbind-timeout PASS "the i2c-dev node in flight (python3, pid $fp): uninstall.sh --yes unbound the card, the unbind did not finish within 10 s, exit 1 after $dt s"
else
	res unbind-timeout FAIL "exit $rc after $dt s; $s"
fi

echo "=== pending-refused"
t0=$(date +%s)
o=$(vm "$I" 2>&1); rc=$?
o2=$(vm "$U" 2>&1); rc2=$?
dt=$(($(date +%s) - t0))
echo "$o" | sed 's/^/  /'
echo "$o2" | sed 's/^/  /'
vm "sudo kill $fp"
done=$(vm "read p _ < /run/gc573-unbind.pid 2>/dev/null || exit 0; for i in \$(seq 50); do kill -0 \$p 2>/dev/null || { echo finished; exit 0; }; sleep 0.2; done; echo waiting")
echo "  the unbind once the holder ended: $done"
o3=$(vm "$U" 2>&1); rc3=$?
echo "$o3" | sed 's/^/  /'
vm "sudo rm -f /etc/modprobe.d/gc573-i2c-test.conf /tmp/gc573-inflight.py /tmp/gc573-inflight.out"
s3=$(state); left=$(not_left); echo "  $s3; left: '$left'"
if [ $rc = 1 ] && has 'has not finished' "$o" && has 'nothing was changed' "$o" &&
	[ $rc2 = 1 ] && has 'has not finished' "$o2" && has 'nothing was changed' "$o2" && [ "$dt" -le 10 ] &&
	[ "$done" = finished ] && [ $rc3 = 0 ] && has 'unloaded gc573' "$o3" && has 'loaded: no' "$s3" && [ -z "$left" ]; then
	res pending-refused PASS "while that unbind waited, install.sh and uninstall.sh refused at once ($dt s for both); once the holder ended it finished, and uninstall.sh left nothing"
else
	res pending-refused FAIL "exit $rc/$rc2 in $dt s; unbind: $done; exit $rc3; left '$left'; $s3"
fi
fi

if [ $pw_only = 0 ] && [ $dead_only = 0 ]; then
# No override (as after pending-refused; --update-only unset prepare's).
# Each step starts from a fresh boot, as an update on a desktop does: an
# enable a newer gc573 left behind would keep 34066fe's teardown from
# turning bus mastering off
git -C "$root" archive --prefix=gc573/ "$OLD" | ssh -o BatchMode=yes "$VM" 'rm -rf ~/gc573-old && mkdir -p ~/gc573-old && tar -x -C ~/gc573-old'
IO="cd ~/gc573-old/gc573 && sudo bash tools/install.sh"
pc=/sys/bus/pci/devices/$bdf/power/control
ctl0=$(vm "cat $pc")

echo "=== update-control-on"
reboot_vm
o0=$(vm "$IO" 2>&1); rc0=$?
echo "$o0" | sed 's/^/  /'
s0=$(state); echo "  $s0"
vm "echo on | sudo tee $pc > /dev/null"
o1=$(vm "$I" 2>&1); rc1=$?
echo "$o1" | sed 's/^/  /'
entry=$(vm "sudo dmesg | grep -F 'gc573 $bdf: probe entry:' | head -1")
echo "  $entry"
dead=$(vm "cat /sys/module/gc573/parameters/dead_cards 2>/dev/null" | tr '\n' ' ')
sl=$(sleep_try)
echo "  dead_cards: $dead; system sleep (pm_test freezer): $sl"
reboot_vm
o2=$(vm "$I" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
s2=$(state); echo "  $s2"
stream_check; sc=$?
o3=$(vm "$U --yes" 2>&1); rc3=$?
echo "$o3" | sed 's/^/  /'
left=$(not_left); echo "  left: '$left'"
if [ $rc0 = 0 ] && has 'driver: gc573' "$s0" && [ $rc1 = 1 ] &&
	has 'bus mastering off, RESET .*: dead until reboot, nothing written: bus mastering off after a bring-up' "$entry" &&
	has 'found its bus mastering turned off after a bring-up' "$o1" &&
	has 'That happens once after an update from an older gc573' "$o1" && has "$bdf" "$dead" && [ "$sl" = refused ] &&
	[ $rc2 = 0 ] && has 'driver: gc573' "$s2" && [ $sc = 0 ] && [ $rc3 = 0 ] && [ -z "$left" ]; then
	res update-control-on PASS "$OLD's gc573 had the card, power/control on: the update's probe found bus mastering off after a bring-up and refused the card, install.sh said why (exit 1), system sleep refused; after a reboot install.sh took the card, 30 frames streamed; uninstall --yes left nothing"
else
	res update-control-on FAIL "exit $rc0/$rc1/$rc2/$rc3; entry '$entry'; dead_cards '$dead'; sleep $sl; stream $sc; left '$left'; $s0 / $s2"
fi

echo "=== update-control-auto"
reboot_vm
o0=$(vm "$IO" 2>&1); rc0=$?
echo "$o0" | sed 's/^/  /'
s0=$(state); echo "  $s0"
vm "echo auto | sudo tee $pc > /dev/null"
o1=$(vm "$I" 2>&1); rc1=$?
echo "$o1" | sed 's/^/  /'
entry=$(vm "sudo dmesg | grep -F 'gc573 $bdf: probe entry:' | head -1")
echo "  $entry"
s1=$(state); echo "  $s1"
stream_check; sc=$?
o3=$(vm "$U --yes" 2>&1); rc3=$?
echo "$o3" | sed 's/^/  /'
left=$(not_left); echo "  left: '$left'"
vm "echo $ctl0 | sudo tee $pc > /dev/null"
if [ $rc0 = 0 ] && has 'driver: gc573' "$s0" && [ $rc1 = 0 ] &&
	has 'probe entry: bus mastering on, .*: the engines are stopped and checked' "$entry" &&
	has 'the card is up' "$o1" && has 'driver: gc573' "$s1" && [ $sc = 0 ] && [ $rc3 = 0 ] && [ -z "$left" ]; then
	res update-control-auto PASS "$OLD's gc573 had the card, power/control auto: the update's probe found bus mastering on (the command register the PCI core saved and restored) and took the card at once, 30 frames streamed; uninstall --yes left nothing"
else
	res update-control-auto FAIL "exit $rc0/$rc1/$rc3; entry '$entry'; stream $sc; left '$left'; $s0 / $s1"
fi
vm "rm -rf ~/gc573-old"
fi

if [ $pw_only = 0 ] && [ $update_only = 0 ]; then
echo "=== dead-refused"
# the card dead by a test parameter: the teardown's stop, confirmed, counted
# as failed (exp_stop_fault bit 2, as tests/cases/22-stop-fault.sh
# teardown); card-idle.sh lets the reboot go by that kernel log line
vm "sudo driverctl --noprobe set-override $bdf vfio-pci" 2>&1 | sed 's/^/  /'
o0=$(vm "$I --permanent --yes" 2>&1); rc0=$?
echo "$o0" | sed 's/^/  /'
s0=$(state); echo "  $s0"
vm "echo 4 | sudo tee /sys/module/gc573/parameters/exp_stop_fault > /dev/null"
o1=$(vm "$U --yes" 2>&1); rc1=$?
echo "$o1" | sed 's/^/  /'
vm "sudo dmesg | grep -F 'gc573 $bdf: ' | grep -E 'exp_stop_fault|until reboot' | tail -4" | sed 's/^/  /'
dead=$(vm "cat /sys/module/gc573/parameters/dead_cards 2>/dev/null" | tr '\n' ' ')
echo "  dead_cards: $dead"
o2=$(vm "$I" 2>&1); rc2=$?
echo "$o2" | sed 's/^/  /'
o3=$(vm "$U --yes" 2>&1); rc3=$?
echo "$o3" | sed 's/^/  /'
s3=$(state); echo "  $s3"
reboot_vm
s4=$(state); echo "  after the reboot: $s4"
o5=$(vm "$U --yes" 2>&1); rc5=$?
echo "$o5" | sed 's/^/  /'
s5=$(state); left=$(not_left); echo "  $s5; left: '$left'"
vm "sudo driverctl --noprobe unset-override $bdf" 2>&1 | sed 's/^/  /'
if [ $rc0 = 0 ] && has 'driver: gc573 override: (null) persisted:  loaded: yes' "$s0" && has 'state: bind permanent' "$s0" &&
	[ $rc1 = 1 ] && has 'Reboot before using the card again' "$o1" && has 'reboot first' "$o1" &&
	! has 'override restored' "$o1" && ! has 'goes back to it' "$o1" && has "$bdf" "$dead" &&
	[ $rc2 = 1 ] && has 'Reboot first' "$o2" && has 'nothing was changed' "$o2" &&
	[ $rc3 = 1 ] && has 'Reboot first' "$o3" && has 'nothing was changed' "$o3" &&
	has 'driver:  override: (null) persisted:  loaded: yes' "$s3" && has 'state: bind permanent' "$s3" && has 'dkms: gc573/' "$s3" &&
	has 'driver: gc573' "$s4" &&
	[ $rc5 = 0 ] && has 'override restored' "$o5" && has 'persisted: vfio-pci' "$s5" && [ -z "$left" ]; then
	res dead-refused PASS "a teardown stop counted as failed (exp_stop_fault=4) in uninstall.sh's unbind: it stopped (no rebind, no override put back); install.sh and uninstall.sh --yes then refused at once; after a reboot uninstall.sh put the override back and left nothing"
else
	res dead-refused FAIL "exit $rc0/$rc1/$rc2/$rc3/$rc5; dead_cards '$dead'; left '$left'; $s0 / $s3 / $s4 / $s5"
fi
fi

echo "=== cleanup"
vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q driverctl | tail -1; rm -rf ~/gc573-install; sudo rm -f /etc/modprobe.d/gc573-i2c-test.conf"
pw_rule on
reboot_vm
s=$(state); echo "  $s"
if has 'override: (null) persisted:  loaded: no noload: no state:  dkms' "$s" &&
	! vm "dpkg -s driverctl > /dev/null 2>&1"; then
	res cleanup PASS "no override, driverctl purged, rebooted"
else
	res cleanup FAIL "$s"
fi
fi
} 2>&1 | tee "$log"
grep -P '^RESULT\t' "$log" | sed "s/^RESULT\t/$VM\t/" > "$out/summary.tsv"
column -t -s $'\t' "$out/summary.tsv"
echo "log: ${log#"$root"/}"
