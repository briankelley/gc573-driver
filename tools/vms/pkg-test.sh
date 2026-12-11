#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Test the gc573-dkms package (tools/pkg/build.sh at REF: the .deb in a
# Debian-family VM, the .rpm in a Fedora or EL one) with the card, in a
# matrix VM, as install-card-test.sh tests install.sh. Run on the host. The
# VM is started if it is off and the card moved into it (tools/vms/card.sh);
# at the end, once card-idle.sh says so, the VM is powered off and the card
# is back on the host. Every package operation runs without a terminal
# (apt-get with DEBIAN_FRONTEND=noninteractive, dnf -y), as a desktop's
# software installer runs it. A persistent driverctl override to vfio-pci
# plays a host that passes the card to a VM (in the VM vfio-pci cannot bind:
# no IOMMU). Steps:
#   prepare          the card in the VM; nothing of gc573 installed or
#                    loaded, the card on no driver, no override; driverctl
#                    installed; the packages copied in
#   durable-*        tests/noload-durable.sh with REF's install.sh: what it
#                    writes for a crash to find is on disk when the probe
#                    starts
#   fresh            the package installed: exit 0; DKMS built it for every
#                    kernel with headers; install.sh's own probe took the
#                    card, and autoload is on after it
#   noload-dkms      the package's DKMS install loaded no gc573 ("driver
#                    now: none"): the only probe was install.sh's, made with
#                    the no-autoload entry in place. Where dkms has
#                    modprobe_on_install (EPEL, Fedora), a plain DKMS
#                    package fails this (--control)
#   stream           the input locks at 1920x1080 and 30 frames stream
#   reboot           after a reboot gc573 loaded by its alias and has the
#                    card; it streams
#   reinstall        the same package again (an upgrade to itself): the card
#                    taken from the loaded gc573 (a sound server or
#                    alsa-state released and started again), the module
#                    rebuilt and reloaded; it streams
#   holder           sleep holding the video node: the reinstall refused (the
#                    .deb's configuration fails, the .rpm's posttrans says
#                    so), the card stays with gc573, sleep keeps it open;
#                    the removal refused, the package still installed. Once
#                    sleep has ended: dpkg --configure -a (.deb) or
#                    /usr/share/gc573/install.sh (.rpm) takes the card
#   source-refused   tools/install.sh and tools/uninstall.sh from a source
#                    tree refuse while the package is installed, and so
#                    does the package's own uninstall.sh run by hand;
#                    nothing changed
#   remove           the package removed: gc573 unloaded, the card on no
#                    driver, nothing in DKMS, /lib/modules, /usr/src,
#                    /usr/share/gc573, modprobe.d or /var/lib; the .deb
#                    then purged
#   pkcon            (.deb) installed and removed through PackageKit
#                    (pkcon install-local, or pkgcli install where
#                    PackageKit 1.3 has no pkcon: the backend of a
#                    desktop's software installer): the card taken, then
#                    let go
#   upgrade-0.1      0.1's install.sh (OLD) has the card; the package over
#                    it: 0.1 gone from DKMS and /usr/src, the new gc573 has
#                    the card; it streams; removal leaves nothing
#   install-0.1      0.1's install.sh, then REF's tools/install.sh over it:
#                    the same; tools/uninstall.sh leaves nothing
#   override         the override saved: the package leaves the card alone
#                    and names /usr/share/gc573/install.sh --this-boot and
#                    --permanent; after a reboot gc573 is not loaded and
#                    never probed, the override still saved;
#                    install.sh --this-boot: gc573 has the card, it
#                    streams; the removal loads the override again
#   override-permanent  the package with the override saved, then
#                    install.sh --permanent --yes: the override removed and
#                    recorded; the removal puts it back without a question
#   override-0.1     0.1's install.sh --permanent --yes (the override
#                    removed and recorded), then the package over it: the
#                    record kept, the new gc573 has the card; the removal
#                    puts the override back
#   probe-record     a first probe that never ends (a modprobe.d install
#                    line runs sleep): the package's install.sh is killed in
#                    it, as a reset would end it; after a reboot gc573 is not
#                    loaded, the probe's record is there; the package's
#                    script run again (dpkg --configure -a, as
#                    unattended-upgrades runs it after an interrupted dpkg;
#                    dnf reinstall) leaves the card alone and says why;
#                    /usr/share/gc573/install.sh by hand takes the card
#   dead             exp_stop_fault=4: the removal's unbind counts the stop
#                    as failed, the card dead until reboot: the removal
#                    refused ("Reboot first"), the package still installed;
#                    a reinstall refused before anything is unpacked; after
#                    a reboot (card-idle.sh first) the removal leaves
#                    nothing
#   cleanup          driverctl purged; nothing of gc573 left
# --control: prepare, then noload-dkms on a plain DKMS package's maintainer
# scripts (tools/pkg/build.sh --control), then cleanup: the failing-before
# of noload-dkms where dkms has modprobe_on_install. --durable OLDREF:
# prepare, the durable steps with OLDREF's install.sh (the failing-before
# of the sync), cleanup.
# Log: tests/logs/install/<UTC>-<sha>/<VM>-pkg.log (+ summary.tsv)
# Usage: tools/vms/pkg-test.sh [-r REF] [--pkgdir DIR] [--control | --durable OLDREF] VM
# Needs: sudo (virsh; SUDO_ASKPASS without a tty), the host's DISPLAY for
# tools/testsrc/show.sh, gc573-build for the packages unless --pkgdir.
set -uo pipefail

REF=HEAD PKGDIR= control=0 durable_ref= VM=
OLD=146e359	# 0.1: main before 1.0.0, today's install.sh
while [ $# -gt 0 ]; do
	case $1 in
	-r) REF=$2; shift 2 ;;
	--pkgdir) PKGDIR=$2; shift 2 ;;
	--control) control=1; shift ;;
	--durable) durable_ref=$2; shift 2 ;;
	-h | --help) sed -n '3,/^# Usage:/p' "$0"; exit 0 ;;
	-*) echo "unknown option $1" >&2; exit 2 ;;
	*) VM=$1; shift ;;
	esac
done
case $VM in
'' | gc573-dev | gc573-ref | gc573-build)
	echo "usage: pkg-test.sh [-r REF] [--pkgdir DIR] [--control | --durable OLDREF] VM (a matrix VM)" >&2
	exit 2 ;;
esac
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
sha=$(git -C "$root" rev-parse --short=12 "$REF^{commit}")
export DISPLAY=${DISPLAY:-:0} XAUTHORITY=${XAUTHORITY:-$HOME/.Xauthority}
OUTPUT=${GC573_OUTPUT:-DVI-D-0}
ALIAS=pci:v00001461d00000054sv00001461sd00005730bc04sc00i00
SUDO=(sudo)
[ -t 0 ] || SUDO=(sudo -A)
"${SUDO[@]}" -v || { echo "sudo: no credential" >&2; exit 2; }
out=$root/tests/logs/install/$(date -u +%Y%m%dT%H%M%SZ)-$sha
mkdir -p "$out"
tag=pkg
[ "$control" = 0 ] || tag=pkg-control
[ -z "$durable_ref" ] || tag=pkg-durable
log=$out/$VM-$tag.log

vm() { ssh -n -o BatchMode=yes -o ConnectTimeout=5 "$VM" "$@"; }
res() { printf 'RESULT\t%s\t%s\t%s\n' "$1" "$2" "$3"; }
has() { grep -q -- "$1" <<< "$2"; }
# apt's and dnf's progress lines out of the log
quiet() { sed -e '/Reading database \.\.\./d' -e '/^$/d' -e '/^ *Verifying *:/d' -e '/^\[[0-9]*\/[0-9]*\] /d'; }
show() { quiet <<< "$1" | sed 's/^/  /'; }
wait_boot() {	# $1: boot id before
	local i b
	for i in $(seq 90); do
		sleep 2
		b=$(vm cat /proc/sys/kernel/random/boot_id 2> /dev/null) || continue
		[ "$b" != "$1" ] && return 0
	done
	return 1
}
reboot_vm() {
	local b0
	# a reboot turns the card's bus mastering off (spec/pci.md)
	"$root/tools/vms/card-idle.sh" "$VM" ||
		{ echo "  no reboot of $VM: card-idle.sh says the card is not idle"; return 1; }
	b0=$(vm cat /proc/sys/kernel/random/boot_id)
	vm "sudo systemctl reboot" 2> /dev/null
	wait_boot "$b0" && sleep 8
}
# the package's state: ii (installed), rc (removed, not purged), iF/iU
# (.deb: not configured), none
pkgst() {
	if [ "$fam" = deb ]; then
		vm "dpkg-query -W -f='\${db:Status-Abbrev}' gc573-dkms 2> /dev/null | tr -d ' '; true" | grep . || echo none
	else
		vm "rpm -q gc573-dkms > /dev/null 2>&1 && echo ii || echo none"
	fi
}
state() {	# driver bound, override, loaded, autoload off, records, DKMS, package
	vm "d=/sys/bus/pci/devices/$bdf; echo \"driver: \$([ -L \$d/driver ] && basename \$(readlink \$d/driver)) override: \$(cat \$d/driver_override) persisted: \$(cat /etc/driverctl.d/pci-$bdf 2>/dev/null) loaded: \$([ -d /sys/module/gc573 ] && echo yes || echo no) noload: \$([ -f /etc/modprobe.d/gc573-no-autoload.conf ] && echo yes || echo no) state: \$(sudo cat /var/lib/gc573-install/state 2>/dev/null) probe: \$([ -e /var/lib/gc573-install/first-probe ] && echo yes || echo no) dkms: \$(dkms status gc573 2>/dev/null | tr '\n' ' ') video: \$(ls \$d/video4linux 2>/dev/null | tr '\n' ' ') alsa: \$(cat \$d/sound/card*/id 2>/dev/null)\""
	printf ' pkg: %s\n' "$(pkgst)"
}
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
# anything of gc573 left: DKMS, module files, sources, the package's
# files, modprobe.d, the records, a loaded module, the package
not_left() {
	vm "dkms status gc573 2>/dev/null; find /lib/modules /usr/src /usr/share/gc573 /etc/modprobe.d /var/lib/gc573-install -name 'gc573*' 2>/dev/null; ls -d /usr/share/gc573 /var/lib/gc573-install 2>/dev/null; lsmod | grep -w gc573; modprobe -n -v $ALIAS 2>/dev/null | grep gc573" | tr '\n' ' '
	p=$(pkgst)
	[ "$p" = none ] || printf 'package %s' "$p"
}
# "pid comm" of each process with one of the card's nodes open, by fuser
holders() {
	vm "d=/sys/bus/pci/devices/$bdf; n=\$( { ls -d \$d/video4linux/* \$d/media[0-9]* 2>/dev/null | sed 's#.*/#/dev/#'
		for c in \$d/sound/card[0-9]*; do [ -e \$c ] && ls -d /dev/snd/controlC\${c##*card} /dev/snd/*C\${c##*card}D* 2>/dev/null; done; } )
		[ -z \"\$n\" ] || for p in \$(sudo fuser \$n 2>/dev/null | tr -cs '0-9' ' '); do echo \"\$p \$(cat /proc/\$p/comm 2>/dev/null)\"; done | sort -u -n" |
		tr '\n' ' '
}
# the system sound service where it runs: active and its main process
svc() { vm "systemctl is-active alsa-state.service; systemctl show -p MainPID --value alsa-state.service" | paste -sd ' '; }
# the release's lines when a sound server or alsa-state held the card
released() { grep -E "taking the card from gc573|stopping alsa-state|started alsa-state" <<< "$1" | tr '\n' ' '; }
T=/home/dev/gc573-pkgtest
REFT=$T/ref/gc573
OLDT=$T/old/gc573
PD=/var/tmp/gc573-pkg
IR="cd $REFT && sudo bash tools/install.sh"
UR="cd $REFT && sudo bash tools/uninstall.sh"
IO="cd $OLDT && sudo bash tools/install.sh"
UO="cd $OLDT && sudo bash tools/uninstall.sh"
IP="sudo /usr/share/gc573/install.sh"
UP="sudo /usr/share/gc573/uninstall.sh"
override_on() { vm "sudo driverctl --noprobe set-override $bdf vfio-pci" 2>&1 | sed 's/^/  /'; }
override_off() { vm "sudo driverctl --noprobe unset-override $bdf" 2>&1 | sed 's/^/  /'; }

{
echo "# the gc573-dkms package with the card, $VM"
echo "date: $(date -u '+%Y-%m-%d %H:%M:%S UTC')  ref: $REF ($sha)  0.1: $OLD$([ -z "$durable_ref" ] || echo "  durable: $durable_ref")"
started=0
if [ "$("${SUDO[@]}" virsh domstate "$VM")" != running ]; then
	"${SUDO[@]}" virsh start "$VM" > /dev/null
	started=1
fi
for _ in $(seq 60); do vm true 2> /dev/null && break; sleep 4; done
"$root/tools/vms/card.sh" "$VM" | sed 's/^/  /'
sleep 3
echo "vm: $(vm '. /etc/os-release; echo "$PRETTY_NAME, kernel $(uname -r)"')"
fam=$(vm '. /etc/os-release; case " $ID $ID_LIKE " in *" debian "*|*" ubuntu "*) echo deb ;; *) echo rpm ;; esac')
bdf=$(vm "lspci -D -d 1461:0054 | cut -d' ' -f1")
echo "card: $bdf; packages: $fam"
[ -n "$bdf" ] || { echo "no card in $VM"; exit 2; }
mo=$(vm "grep -h '^[[:space:]]*modprobe_on_install' /etc/dkms/framework.conf /etc/dkms/framework.conf.d/*.conf 2>/dev/null | tail -1")
echo "dkms: $(vm 'dkms --version 2>/dev/null | head -1'), framework.conf: ${mo:-modprobe_on_install not set}"
kernels=$(vm 'for b in /lib/modules/*/build; do [ -e $b/Makefile ] && basename $(dirname $b); done' | tr '\n' ' ')
nk=$(wc -w <<< "$kernels")
echo "kernels with headers: $kernels"

# ---- the packages (none for --durable) ----
pk=
if [ -n "$durable_ref" ]; then
	:
elif [ -n "$PKGDIR" ]; then
	pk=$PKGDIR
elif [ "$control" = 1 ]; then
	pk=$(mktemp -d /tmp/gc573-pkgtest.XXXXXX)
	bash "$root/tools/pkg/build.sh" -r "$REF" --control --out "$pk" | sed 's/^/  build: /'
else
	pk=$(mktemp -d /tmp/gc573-pkgtest.XXXXXX)
	bash "$root/tools/pkg/build.sh" -r "$REF" --out "$pk" | sed 's/^/  build: /'
fi
if [ "$fam" = deb ]; then
	PF=$([ -n "$pk" ] && cd "$pk" && ls gc573-dkms_*_all.deb 2> /dev/null | head -1)
	PI="sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get install -y -q $PD/$PF"
	PRI="sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get install -y -q --reinstall $PD/$PF"
	PR="sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get remove -y -q gc573-dkms"
	PRETRY="sudo DEBIAN_FRONTEND=noninteractive dpkg --configure -a"
else
	PF=$([ -n "$pk" ] && cd "$pk" && ls gc573-dkms-*.noarch.rpm 2> /dev/null | head -1)
	PI="sudo dnf install -y $PD/$PF"
	PRI="sudo dnf reinstall -y $PD/$PF"
	PR="sudo dnf remove -y gc573-dkms"
	PRETRY="$IP"
fi
if [ -n "$pk" ]; then
	[ -n "$PF" ] && [ -f "$pk/$PF" ] || { echo "no package in $pk"; exit 2; }
	echo "package: $PF sha256 $(sha256sum < "$pk/$PF" | cut -d' ' -f1)"
fi

echo "=== prepare"
vm "pkill -x obs; true"
if [ "$(pkgst)" != none ]; then
	o=$(vm "$PR; sudo dpkg --purge gc573-dkms 2>/dev/null; true" 2>&1)
	show "$o"
fi
vm "rm -rf $T && mkdir -p $T/ref $T/old"
git -C "$root" archive --prefix=gc573/ "$REF" | ssh -o BatchMode=yes "$VM" "tar -x -C $T/ref"
git -C "$root" archive --prefix=gc573/ "$OLD" | ssh -o BatchMode=yes "$VM" "tar -x -C $T/old"
vm "sudo rm -rf $PD && sudo mkdir -p $PD"
if [ -n "$pk" ]; then
	ssh -o BatchMode=yes "$VM" "sudo tee $PD/$PF > /dev/null && sudo chmod 0644 $PD/$PF" < "$pk/$PF"
	[ -n "$PKGDIR" ] || rm -rf "$pk"
fi
vm "$UR --yes" 2>&1 | sed 's/^/  /'
vm "sudo rmmod gc573 2>/dev/null; true"
if [ "$fam" = deb ]; then
	vm "sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q driverctl" 2>&1 | tail -1 | sed 's/^/  /'
	# PackageKit's client for the pkcon step: pkcon (packagekit-tools,
	# PackageKit 1.2), or pkgcli, in packagekit itself from 1.3 (Ubuntu
	# 26.04), which has no pkcon
	vm "command -v pkcon > /dev/null || command -v pkgcli > /dev/null || sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q packagekit-tools > /dev/null 2>&1; true"
else
	vm "sudo dnf install -y -q driverctl" 2>&1 | tail -1 | sed 's/^/  /'
fi
override_off
s=$(state); echo "  $s"
left=$(not_left)
if vm "command -v driverctl > /dev/null" && has 'driver:  override: (null) persisted:  loaded: no noload: no state:  probe: no dkms:  video' "$s" && [ -z "$left" ]; then
	res prepare PASS "nothing of gc573 installed or loaded, the card on no driver, no override; driverctl installed"
else
	res prepare FAIL "left '$left'; $s"
fi

if [ -n "$durable_ref" ]; then
	git -C "$root" archive --prefix=gc573/ "$durable_ref" | ssh -o BatchMode=yes "$VM" "mkdir -p $T/dur && tar -x -C $T/dur"
	DURT=$T/dur/gc573
else
	DURT=$REFT
fi

if [ "$control" = 0 ]; then
echo "=== durable"
o=$(vm "sudo bash $REFT/tests/noload-durable.sh $DURT" 2>&1)
echo "$o" | grep -v '^RESULT' | sed 's/^/  /'
grep '^RESULT' <<< "$o"
s=$(state); left=$(not_left); echo "  $s; left: '$left'"
fi

if [ "$control" = 1 ]; then
echo "=== noload-dkms"
# the plain DKMS package: its scriptlets run dkms add, build and install
h0=$(vm "sudo dmesg | grep -cE '\\] gc573 [0-9a-f]{4}:'")
o=$(vm "$PI" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
k=$(vm "sudo dmesg | grep -E '\\] gc573 [0-9a-f]{4}:' | tail -n +$((h0 + 1)) | head -3")
echo "$k" | sed 's/^/  kernel: /'
if [ $rc = 0 ] && has 'loaded: no' "$s" && ! has 'driver: gc573' "$s"; then
	res noload-dkms PASS "a plain DKMS package's install (exit 0) loaded no gc573 here (${mo:-modprobe_on_install not set}): the card stays on no driver"
else
	res noload-dkms FAIL "a plain DKMS package's install (exit $rc): dkms loaded gc573 (${mo:-modprobe_on_install not set}) and it probed the card with no no-autoload entry ($(head -1 <<< "$k" | cut -c1-90)): a crash there would repeat at every boot; $s"
fi
o=$(vm "$PR" 2>&1)
show "$o"
vm "$UR --yes" 2>&1 | sed 's/^/  /'
fi

if [ "$control" = 0 ] && [ -z "$durable_ref" ]; then
echo "=== fresh"
o=$(vm "$PI" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
n=$(grep -o ': installed' <<< "$s" | wc -l)
if [ $rc = 0 ] && has 'the card is up' "$o" && has 'loads by itself from now on' "$o" &&
	has 'driver: gc573 override: (null) persisted:  loaded: yes noload: no state:  probe: no' "$s" && has 'pkg: ii' "$s" && [ "$n" -ge "$nk" ]; then
	res fresh PASS "installed (exit 0), built for $n of $nk kernels with headers; install.sh's probe took the card ($(grep -o 'the card is up: .*' <<< "$o")), autoload on after it"
else
	res fresh FAIL "exit $rc; installed for $n of $nk; $s"
fi
if has 'no driver bound yet' "$o"; then
	res noload-dkms PASS "the package's DKMS install loaded no gc573 (no driver bound yet; ${mo:-modprobe_on_install not set}): the one probe was install.sh's, with the no-autoload entry in place"
else
	res noload-dkms FAIL "after the package's DKMS install: $(grep -o 'card: [^,]*, [^,]*' <<< "$o")"
fi

echo "=== stream"
if stream_check; then
	res stream PASS "input locked at $q; 30 frames streamed"
else
	res stream FAIL "lock '$q'; capture '$c'"
fi

echo "=== reboot"
if reboot_vm; then
	s=$(state); echo "  $s"
	if has 'driver: gc573' "$s" && has 'noload: no' "$s" && has 'video: video' "$s" && stream_check; then
		res reboot PASS "gc573 loaded by its alias at boot and has the card; input locked at $q; 30 frames streamed"
	else
		res reboot FAIL "lock '$q'; capture '$c'; $s"
	fi
else
	res reboot FAIL "no new boot within 3 min"
fi

echo "=== reinstall"
h=$(holders); a0=$(svc); echo "  holders: $h; alsa-state: $a0"
o=$(vm "$PRI" 2>&1); rc=$?
show "$o"
s=$(state); a1=$(svc); echo "  $s; alsa-state: $a1"
if [ $rc = 0 ] && has 'reloading gc573' "$o" && has 'the card is up' "$o" && has 'driver: gc573' "$s" &&
	has 'noload: no' "$s" && has 'pkg: ii' "$s" && { [ -z "${h// /}" ] || has 'taking the card from gc573' "$o"; } &&
	{ [ "${a0%% *}" != active ] || [ "${a1%% *}" = active ]; } && stream_check; then
	res reinstall PASS "the package again (exit 0): the card taken from the loaded gc573$([ -z "${h// /}" ] || echo " (held by $h: $(released "$o"))"), rebuilt and reloaded; it streams"
else
	res reinstall FAIL "exit $rc; holders '$h'; alsa-state '$a0' -> '$a1'; $s"
fi

echo "=== holder"
vdev=/dev/$(vm "ls /sys/bus/pci/devices/$bdf/video4linux | head -1")
sp=$(vm "nohup sleep 900 < $vdev > /dev/null 2>&1 & echo \$!")
sleep 1
h=$(holders); echo "  holders: $h"
# the removal first, while the package is configured; then the reinstall
o2=$(vm "$PR" 2>&1); rc2=$?
show "$o2"
s2=$(state); echo "  $s2"
o=$(vm "$PRI" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
alive=$(vm "kill -0 $sp 2>/dev/null && echo yes || echo no")
vm "kill $sp"
sleep 1
o3=$(vm "$PRETRY" 2>&1); rc3=$?
show "$o3"
s3=$(state); echo "  $s3"
if [ "$fam" = deb ]; then
	refused1() { [ $rc != 0 ] && has "the card is in use by sleep (pid $sp)" "$o" && has 'dpkg --configure -a' "$o"; }
else
	refused1() { has "the card is in use by sleep (pid $sp)" "$o" && has 'POSTTRANS\|posttrans' "$o"; }
fi
if has "$sp sleep" "$h" && refused1 && has 'driver: gc573' "$s" && [ $rc2 != 0 ] &&
	has "the card is in use by sleep (pid $sp)" "$o2" && has 'driver: gc573' "$s2" && has 'pkg: ii' "$s2" &&
	[ "$alive" = yes ] && [ $rc3 = 0 ] && has 'the card is up' "$o3" && has 'driver: gc573' "$s3" && has 'pkg: ii' "$s3"; then
	res holder PASS "sleep (pid $sp) with $vdev open: the reinstall refused (exit $rc) and the removal refused (exit $rc2), both naming it; the card stayed with gc573, the package installed; once sleep ended, '${PRETRY#sudo }' took the card"
else
	res holder FAIL "holders '$h'; exit $rc/$rc2/$rc3; sleep alive: $alive; $s / $s2 / $s3"
fi

echo "=== source-refused"
o=$(vm "$IR" 2>&1); rc=$?
o2=$(vm "$UR" 2>&1); rc2=$?
o3=$(vm "$UP" 2>&1); rc3=$?
show "$o"; show "$o2"; show "$o3"
s=$(state); echo "  $s"
if [ $rc = 1 ] && has 'package is installed, and this would replace its files' "$o" && [ $rc2 = 1 ] &&
	has 'package is installed: remove it instead' "$o2" && [ $rc3 = 1 ] && has "package's copy: remove the package instead" "$o3" &&
	has 'driver: gc573' "$s" && has 'pkg: ii' "$s" && has ': installed' "$s"; then
	res source-refused PASS "tools/install.sh and tools/uninstall.sh from a source tree, and /usr/share/gc573/uninstall.sh by hand, refused (exit 1) and named the package's removal; nothing changed"
else
	res source-refused FAIL "exit $rc/$rc2/$rc3; $s"
fi

echo "=== remove"
h=$(holders); echo "  holders: $h"
o=$(vm "$PR" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
o2=
if [ "$fam" = deb ]; then
	o2=$(vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q gc573-dkms" 2>&1)
	show "$o2"
fi
left=$(not_left); echo "  left: '$left'"
if [ $rc = 0 ] && has 'unloaded gc573' "$o" && has 'driver:  override: (null) persisted:  loaded: no noload: no state:  probe: no dkms:  video' "$s" &&
	[ -z "$left" ]; then
	res remove PASS "removed (exit 0)$([ "$fam" = rpm ] || echo ' and purged'): gc573 unloaded$([ -z "${h// /}" ] || echo " ($(released "$o"))"), the card on no driver, nothing left in DKMS, /lib/modules, /usr/src, /usr/share/gc573, modprobe.d, /var/lib, the package database"
else
	res remove FAIL "exit $rc; left '$left'; $s"
fi

if [ "$fam" = deb ]; then
echo "=== pkcon"
if vm "command -v pkcon > /dev/null || command -v pkgcli > /dev/null"; then
	if vm "command -v pkcon > /dev/null"; then
		PKI="sudo pkcon -y --noninteractive install-local $PD/$PF" PKR="sudo pkcon -y --noninteractive remove gc573-dkms"
	else
		PKI="sudo pkgcli -y install $PD/$PF" PKR="sudo pkgcli -y remove gc573-dkms"
	fi
	echo "  ${PKI#sudo }"
	o=$(vm "$PKI" 2>&1); rc=$?
	echo "$o" | grep -vE '^(Percentage|Status|Results|Waiting|Loading|Resolving|Testing|Finished|Downloading|Installing|Running|Committing|Querying|Removing|Transaction|Checking|Starting|Refreshing|Updating|Copying)' | tail -5 | sed 's/^/  /'
	s=$(state); echo "  $s"
	o2=$(vm "$PKR" 2>&1); rc2=$?
	s2=$(state); left=$(not_left); echo "  $s2; left: '$left'"
	vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q gc573-dkms > /dev/null 2>&1; true"
	left=$(not_left)
	if [ $rc = 0 ] && has 'driver: gc573' "$s" && has 'noload: no' "$s" && has 'pkg: ii' "$s" && [ $rc2 = 0 ] &&
		has 'driver:  override: (null) persisted:  loaded: no' "$s2" && [ -z "$left" ]; then
		res pkcon PASS "through PackageKit (${PKI#sudo }; a software installer's backend): installed, the card taken; removed, the card let go; nothing left after the purge"
	else
		res pkcon FAIL "exit $rc/$rc2; left '$left'; $s / $s2"
	fi
else
	res pkcon SKIP "no PackageKit here"
fi
fi

echo "=== upgrade-0.1"
o0=$(vm "$IO" 2>&1); rc0=$?
show "$o0"
s0=$(state); echo "  $s0"
o=$(vm "$PI" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
src01=$(vm "ls -d /usr/src/gc573-0.1 2>/dev/null")
sc=1; stream_check && sc=0
o2=$(vm "$PR" 2>&1); rc2=$?
show "$o2"
[ "$fam" = rpm ] || vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q gc573-dkms > /dev/null 2>&1; true"
left=$(not_left); echo "  left: '$left'"
if [ $rc0 = 0 ] && has 'driver: gc573' "$s0" && has 'dkms: gc573/0.1' "$s0" && [ $rc = 0 ] && has 'removing the installed gc573 0.1 from DKMS' "$o" &&
	has 'reloading gc573' "$o" && has 'driver: gc573' "$s" && ! has 'gc573/0.1' "$s" && has 'gc573/1.0.0' "$s" && [ -z "$src01" ] &&
	[ $sc = 0 ] && [ $rc2 = 0 ] && [ -z "$left" ]; then
	res upgrade-0.1 PASS "0.1's install.sh had the card; the package over it: 0.1 gone from DKMS and /usr/src, the card taken from 0.1's gc573 and given to 1.0.0's; it streams; the removal left nothing"
else
	res upgrade-0.1 FAIL "exit $rc0/$rc/$rc2; /usr/src/gc573-0.1 '$src01'; stream $sc; left '$left'; $s0 / $s"
fi

echo "=== install-0.1"
o0=$(vm "$IO" 2>&1); rc0=$?
s0=$(state); echo "  $s0"
o=$(vm "$IR" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
src01=$(vm "ls -d /usr/src/gc573-0.1 2>/dev/null")
sc=1; stream_check && sc=0
o2=$(vm "$UR" 2>&1); rc2=$?
show "$o2"
left=$(not_left); echo "  left: '$left'"
if [ $rc0 = 0 ] && has 'dkms: gc573/0.1' "$s0" && has 'driver: gc573' "$s0" && [ $rc = 0 ] && has 'removing the installed gc573 0.1 from DKMS' "$o" &&
	has 'reloading gc573' "$o" && has 'gc573/1.0.0' "$s" && ! has 'gc573/0.1' "$s" && [ -z "$src01" ] && [ $sc = 0 ] &&
	[ $rc2 = 0 ] && [ -z "$left" ]; then
	res install-0.1 PASS "0.1's install.sh, then tools/install.sh 1.0.0 over it: 0.1 gone from DKMS and /usr/src, 1.0.0's gc573 has the card, it streams; tools/uninstall.sh left nothing"
else
	res install-0.1 FAIL "exit $rc0/$rc/$rc2; /usr/src/gc573-0.1 '$src01'; stream $sc; left '$left'; $s0 / $s"
fi

echo "=== override"
override_on
o=$(vm "$PI" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
ok1=no
if [ $rc = 0 ] && has 'the package leaves a card that a driverctl override keeps' "$o" &&
	has '/usr/share/gc573/install.sh --this-boot' "$o" && has '/usr/share/gc573/install.sh --permanent' "$o" &&
	has 'driver:  override: vfio-pci persisted: vfio-pci loaded: no noload: yes' "$s" && has 'pkg: ii' "$s"; then
	ok1=yes
fi
ok2=no
if reboot_vm; then
	s2=$(state); echo "  $s2"
	k=$(vm "sudo dmesg | grep -cE '\\] gc573[: ]'")
	echo "  kernel log lines from gc573 since the boot: $k"
	# the override saved, gc573 neither loaded nor bound, never probed.
	# driver_override itself is driverctl's to set at boot, and vfio-pci
	# cannot bind in a VM (no IOMMU): Ubuntu 26.04 read "(null)" there
	# (tests/logs/install/20261130T201140Z-cb2d9e4140ba)
	has 'driver:  override: ' "$s2" && has ' persisted: vfio-pci loaded: no noload: yes' "$s2" && [ "$k" = 0 ] && ok2=yes
fi
o3=$(vm "$IP --this-boot" 2>&1); rc3=$?
show "$o3"
s3=$(state); echo "  $s3"
sc=1; stream_check && sc=0
o4=$(vm "$PR" 2>&1); rc4=$?
show "$o4"
s4=$(state); echo "  $s4"
[ "$fam" = rpm ] || vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q gc573-dkms > /dev/null 2>&1; true"
left=$(not_left); echo "  left: '$left'"
if [ $ok1 = yes ] && [ $ok2 = yes ] && [ $rc3 = 0 ] && has 'driver: gc573 override: gc573 persisted: vfio-pci' "$s3" && [ $sc = 0 ] &&
	[ $rc4 = 0 ] && has "the saved override is loaded again: $bdf -> vfio-pci" "$o4" &&
	has 'driver:  override: vfio-pci persisted: vfio-pci loaded: no noload: no state:  probe: no dkms:  video' "$s4" && [ -z "$left" ]; then
	res override PASS "override saved: the package left the card alone and named install.sh --this-boot and --permanent; after a reboot gc573 not loaded, never probed; install.sh --this-boot: gc573 had the card, it streamed; the removal loaded the override again, nothing left"
else
	res override FAIL "install ok: $ok1; reboot ok: $ok2; exit $rc/$rc3/$rc4; stream $sc; left '$left'; $s3 / $s4"
fi

echo "=== override-permanent"
o=$(vm "$PI" 2>&1); rc=$?
show "$o"
o2=$(vm "$IP --permanent --yes" 2>&1); rc2=$?
show "$o2"
s2=$(state); echo "  $s2"
o3=$(vm "$PR" 2>&1); rc3=$?
show "$o3"
s3=$(state); echo "  $s3"
[ "$fam" = rpm ] || vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q gc573-dkms > /dev/null 2>&1; true"
left=$(not_left); echo "  left: '$left'"
if [ $rc = 0 ] && has 'the card stays with vfio-pci' "$o" && [ $rc2 = 0 ] && has 'override removed' "$o2" && has 'Removing the package' "$o2" &&
	has "driver: gc573 override: (null) persisted:  loaded: yes noload: no state: bind permanent $bdf vfio-pci" "$s2" &&
	[ $rc3 = 0 ] && has "override restored: $bdf -> vfio-pci" "$o3" &&
	has 'driver:  override: vfio-pci persisted: vfio-pci loaded: no noload: no state:  probe: no dkms:  video' "$s3" && [ -z "$left" ]; then
	res override-permanent PASS "the package left the card alone; install.sh --permanent --yes removed the override and recorded it; the removal put it back without a question, nothing left"
else
	res override-permanent FAIL "exit $rc/$rc2/$rc3; left '$left'; $s2 / $s3"
fi

echo "=== override-0.1"
o0=$(vm "$IO --permanent --yes" 2>&1); rc0=$?
show "$o0"
s0=$(state); echo "  $s0"
o=$(vm "$PI" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
o2=$(vm "$PR" 2>&1); rc2=$?
show "$o2"
s2=$(state); echo "  $s2"
[ "$fam" = rpm ] || vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q gc573-dkms > /dev/null 2>&1; true"
left=$(not_left); echo "  left: '$left'"
if [ $rc0 = 0 ] && has "state: bind permanent $bdf vfio-pci" "$s0" && has 'gc573/0.1' "$s0" && [ $rc = 0 ] && has 'reloading gc573' "$o" &&
	has "driver: gc573 override: (null) persisted:  loaded: yes noload: no state: bind permanent $bdf vfio-pci" "$s" && has 'gc573/1.0.0' "$s" &&
	[ $rc2 = 0 ] && has "override restored: $bdf -> vfio-pci" "$o2" && has 'persisted: vfio-pci' "$s2" && [ -z "$left" ]; then
	res override-0.1 PASS "0.1's install.sh --permanent --yes removed the override and recorded it; the package over it kept the record, 1.0.0's gc573 took the card; the removal put the override back, nothing left"
else
	res override-0.1 FAIL "exit $rc0/$rc/$rc2; left '$left'; $s0 / $s / $s2"
fi
override_off

echo "=== probe-record"
# a probe that does not end: modprobe gc573 runs sleep instead of loading
vm "echo 'install gc573 /bin/sleep 1200' | sudo tee /etc/modprobe.d/gc573-zz-probe-test.conf > /dev/null"
ssh -n -o BatchMode=yes "$VM" "nohup $PI > /tmp/gc573-probe-test.out 2>&1 &"
ip=
for _ in $(seq 300); do
	sleep 2
	ip=$(vm "[ -e /var/lib/gc573-install/first-probe ] && pgrep -f 'sleep 1200' > /dev/null && pgrep -f 'install.sh --from-package'" | head -1)
	[ -n "$ip" ] && break
done
echo "  the package's install.sh in its probe: pid ${ip:-none}"
# as a reset would end it: install.sh, its modprobe and the sleep
vm "sudo pkill -9 -f 'install.sh --from-package'; sudo pkill -9 -f 'sleep 1200'; true"
for _ in $(seq 60); do vm "pgrep -x apt-get > /dev/null || pgrep -x dnf > /dev/null || pgrep -x dnf5 > /dev/null" || break; sleep 2; done
vm "cat /tmp/gc573-probe-test.out" | quiet | tail -6 | sed 's/^/  /'
vm "sudo rm -f /etc/modprobe.d/gc573-zz-probe-test.conf /tmp/gc573-probe-test.out"
s0=$(state); echo "  $s0"
ok1=no
if reboot_vm; then
	s1=$(state); echo "  after the reboot: $s1"
	k=$(vm "sudo dmesg | grep -cE '\\] gc573[: ]'")
	has 'loaded: no noload: yes' "$s1" && has 'probe: yes' "$s1" && [ "$k" = 0 ] && ok1=yes
fi
if [ "$fam" = deb ]; then
	o2=$(vm "$PRETRY" 2>&1); rc2=$?
else
	o2=$(vm "$PRI" 2>&1); rc2=$?
fi
show "$o2"
s2=$(state); echo "  $s2"
o3=$(vm "$IP" 2>&1); rc3=$?
show "$o3"
s3=$(state); echo "  $s3"
sc=1; stream_check && sc=0
if [ -n "$ip" ] && has 'probe: yes' "$s0" && [ $ok1 = yes ] && [ $rc2 = 0 ] && has 'an earlier start of gc573 on the card did not end' "$o2" &&
	has 'driver:  ' "$s2" && has 'loaded: no noload: yes' "$s2" && has 'pkg: ii' "$s2" &&
	[ $rc3 = 0 ] && has 'the card is up' "$o3" && has 'driver: gc573' "$s3" && has 'noload: no' "$s3" && has 'probe: no' "$s3" && [ $sc = 0 ]; then
	res probe-record PASS "install.sh killed in a probe that did not end: after a reboot gc573 not loaded, the record there; '${PRETRY#sudo }' ran the package's script again: it left the card alone and said why; /usr/share/gc573/install.sh by hand took the card, it streams"
else
	res probe-record FAIL "in the probe: ${ip:-no}; after the reboot: $ok1; exit $rc2/$rc3; stream $sc; $s0 / $s2 / $s3"
fi

echo "=== dead"
# the card dead by a test parameter: the teardown's stop, confirmed, counted
# as failed (exp_stop_fault bit 2); card-idle.sh lets the reboot go by that
# kernel log line
vm "echo 4 | sudo tee /sys/module/gc573/parameters/exp_stop_fault > /dev/null"
o1=$(vm "$PR" 2>&1); rc1=$?
show "$o1"
dead=$(vm "cat /sys/module/gc573/parameters/dead_cards 2>/dev/null" | tr '\n' ' ')
s1=$(state); echo "  dead_cards: $dead; $s1"
o2=$(vm "$PRI" 2>&1); rc2=$?
show "$o2"
s2=$(state); echo "  $s2"
o3=$(vm "$PR" 2>&1); rc3=$?
show "$o3"
s3=$(state); echo "  $s3"
ok4=no
if reboot_vm; then
	s4=$(state); echo "  after the reboot: $s4"
	has 'driver: gc573' "$s4" && ok4=yes
fi
o5=$(vm "$PR" 2>&1); rc5=$?
show "$o5"
[ "$fam" = rpm ] || vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q gc573-dkms > /dev/null 2>&1; true"
s5=$(state); left=$(not_left); echo "  $s5; left: '$left'"
if [ $rc1 != 0 ] && has 'Reboot before using the card again' "$o1" && has "$bdf" "$dead" && has 'pkg: ii' "$s1" &&
	[ $rc2 != 0 ] && has 'Reboot first' "$o2" && has 'pkg: ii' "$s2" && has ': installed' "$s2" &&
	[ $rc3 != 0 ] && has 'Reboot first' "$o3" && has 'nothing was changed' "$o3" && has 'pkg: ii' "$s3" &&
	[ $ok4 = yes ] && [ $rc5 = 0 ] && [ -z "$left" ]; then
	res dead PASS "a teardown stop counted as failed (exp_stop_fault=4) in the removal's unbind: the removal refused (Reboot first), the package still installed; a reinstall refused before anything was unpacked, the removal again refused at once; after a reboot the removal left nothing"
else
	res dead FAIL "exit $rc1/$rc2/$rc3/$rc5; dead_cards '$dead'; reboot ok: $ok4; left '$left'; $s1 / $s2 / $s3"
fi
fi

echo "=== cleanup"
override_off
if [ "$fam" = deb ]; then
	vm "sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y -q driverctl" 2>&1 | tail -1 | sed 's/^/  /'
	vm "sudo DEBIAN_FRONTEND=noninteractive apt-get autoremove -y -q" > /dev/null 2>&1
else
	vm "sudo dnf remove -y -q driverctl" 2>&1 | tail -1 | sed 's/^/  /'
fi
vm "sudo rm -rf $PD $T /etc/modprobe.d/gc573-zz-probe-test.conf"
s=$(state); left=$(not_left); echo "  $s; left: '$left'"
if ! vm "command -v driverctl > /dev/null" && [ -z "$left" ] && has 'loaded: no' "$s"; then
	res cleanup PASS "driverctl removed; nothing of gc573 left"
else
	res cleanup FAIL "left '$left'; $s"
fi
if [ "$started" = 1 ]; then
	if "$root/tools/vms/card-idle.sh" "$VM"; then
		vm "sudo poweroff" > /dev/null 2>&1 || true
		for _ in $(seq 45); do [ "$("${SUDO[@]}" virsh domstate "$VM")" = "shut off" ] && break; sleep 4; done
		echo "  $VM: $("${SUDO[@]}" virsh domstate "$VM")"
	else
		echo "  note: $VM left running: card-idle.sh says the card is not idle"
	fi
fi
} 2>&1 | tee "$log"
grep -P '^RESULT\t' "$log" | sed "s/^RESULT\t/$VM\t/" > "$out/$VM-$tag-summary.tsv"
column -t -s $'\t' "$out/$VM-$tag-summary.tsv"
echo "log: ${log#"$root"/}"
! grep -qP '\tFAIL\t' "$out/$VM-$tag-summary.tsv"
