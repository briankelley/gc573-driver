#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# tools/card-release.sh's checks, offline, on this test's own processes and
# a made-up sysfs tree: what tools/install.sh and tools/uninstall.sh rely
# on before they touch the card (delta review D2, D5, D8, D16). Root, in a
# VM (install-test.sh runs it in every matrix VM). It runs in a PID and
# mount namespace of its own: the scan of open files sees only this test's
# processes, and nothing is written outside a tmpfs. That is checked, not
# trusted (final review F6): the run inside must find another mount
# namespace than its caller's, recorded before the unshare, and be PID 1
# of its PID namespace, or it does nothing; no variable skips the unshare.
# The one thing left in the caller's file system, mktemp's directory under
# which the tmpfs is mounted, goes at the exit (a trap). No device node is
# opened but /dev/full, by this test's own processes.
#   d2-export   install.sh and uninstall.sh export LC_ALL=C before they
#               source card-release.sh
#   dkms-noload install.sh writes the no-autoload entry before the running
#               kernel's dkms install, once, and takes it away after unless
#               it was there before: with dkms's modprobe_on_install (EPEL's
#               dkms 3.4.4: modprobe -a -b over every modalias) the install
#               would otherwise make gc573's first probe of the card
#   d2-catalog  a holder of a character device is found under another
#               language. stat's file type names are translated (Ubuntu's
#               language packs carry coreutils' catalog): a catalog of our
#               own, "character special file" in German, in a tmpfs over
#               /usr/share/locale, and LANGUAGE=xx. SKIP when no installed
#               locale lets a catalog take effect.
#   d8-opath    an O_PATH descriptor of the device is no holder, an open
#               one is; the scan starts once the O_PATH helper has said
#               which descriptor it opened, and that it is the device
#   vfio-user   gc573_vfio_user names the process holding a made-up
#               device's VFIO node (the device above)
#   d16-timeout a stat that hangs (a stand-in first in PATH, as for a file
#               on a network mount whose server has gone): the scan gives
#               up after GC573_SCAN_TIMEOUT s with status 2, and
#               gc573_vfio_user too, saying why
#   f5-status   a scan counts only when timeout and xargs exit 0, or 123
#               (some stats failed: their processes went), and it saw an
#               open file (final review F5): with a stand-in timeout that
#               exits 1, 125 (timeout's own for a bad duration, or no
#               fork), 126 or 127, or a stand-in find that lists nothing,
#               status 2 and no holders; so for a GC573_SCAN_TIMEOUT that
#               is not a whole number of seconds from 1 to 600, and the
#               message names it. A stat that exits 1 (xargs 123) and the
#               bounds 1 and 600 find the holder
#   d5-dead     gc573_dead_check on a made-up sysfs: a card in gc573's
#               dead_cards, or with driver_override gc573-dead-card, is
#               dead; neither, or no gc573 and no card, is not
#   holders-script  tests/card-holders.sh (the end of every live.sh run)
#               on a made-up card whose video node is the device: names
#               the holder and exits 1, with every card or the card's BDF;
#               0 once the node is another device; 2 with the scan's
#               message for a bad GC573_SCAN_TIMEOUT; 3 with no card
#   state-service  the system sound service (alsa-state.service's alsactl,
#               the M1 alma9 run 20261129-022023): a stand-in alsactl (a
#               copy of sleep) holding a made-up card's control node and a
#               stand-in systemctl first in PATH (its MainPID, a stop that
#               ends the stand-in, a start; every call logged).
#               gc573_release on a made-up gc573crc with that card (no
#               module of that name, so nothing is unloaded) stops the
#               service before the unbind and starts it again after, on
#               every outcome: 0, the unload failing (2, after the rebind),
#               the unbind not finished (3), a dead card (4), the stop
#               failing or leaving alsactl running (1, no unbind), and the
#               script ending in between (exit, HUP: the EXIT trap, then
#               the caller's own). Not touched when alsactl holds nothing
#               of the card; a holder like any other (1, no stop) with the
#               PCM node open, or when it is not the service's MainPID.
#               card-holders.sh: a line of its own, exit 0; exit 1 for
#               the PCM node
# Usage: sudo tests/card-release-check.sh   (RESULT lines; exit 1 on a FAIL)
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
[ "$(id -u)" = 0 ] || { echo "card-release-check.sh: needs root (namespaces)" >&2; exit 2; }
# $1 --in-ns and $2 the caller's mount namespace (device:inode) inside
if [ "${1:-}" != --in-ns ]; then
	ns=$(stat -L -c %d:%i /proc/self/ns/mnt) || exit 2
	exec unshare --mount --pid --fork --mount-proc bash "$0" --in-ns "$ns"
fi
here=$(stat -L -c %d:%i /proc/self/ns/mnt 2>/dev/null) || here=
if [ -z "${2:-}" ] || [ -z "$here" ] || [ "$here" = "$2" ] || [ "$$" != 1 ]; then
	echo "card-release-check.sh: not in namespaces of its own (mount namespace ${here:-unknown}, the caller's ${2:-unknown}; pid $$, not 1): nothing done" >&2
	exit 2
fi

NAME=gc573
say() { printf '%s\n' "$*"; }
# shellcheck source=tools/card-release.sh
. "$ROOT/tools/card-release.sh"
fail=0
res() {
	printf 'RESULT\tcrc-%s\t%s\t%s\n' "$1" "$2" "$3"
	[ "$2" != FAIL ] || fail=1
}
open_pid= opath_pid= sd_pid= locale_bound=0
tmp=$(mktemp -d) || exit 2
# at any exit: the helpers, the mounts (this namespace's), and mktemp's
# directory, which is in the caller's /tmp. As PID 1, bash gets INT and
# TERM only with a handler of its own. The helpers end by SIGKILL: with
# EL9's unshare --fork INT and TERM are ignored from the start, here and
# in every child (a TERM ended none of them, and their sleeps ran on)
cleanup() {
	[ -z "$open_pid$opath_pid$sd_pid" ] || kill -KILL $open_pid $opath_pid $sd_pid 2>/dev/null
	[ "$locale_bound" = 0 ] || umount -l /usr/share/locale
	! mountpoint -q "$tmp" || umount -l "$tmp"
	rmdir "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
mount -t tmpfs gc573-crc "$tmp" || { echo "card-release-check.sh: no tmpfs" >&2; exit 2; }
dev=/dev/full
rdev=$(LC_ALL=C stat -L -c '%t:%T' "$dev")
sleep 300 < "$dev" &
open_pid=$!
# The O_PATH holder says when its descriptor is open (final review F6): a
# scan before that would find it no holder without testing anything. The
# FIFO is open here for reading and writing, so neither side's open waits
mkfifo "$tmp/opath-ready"
exec 8<> "$tmp/opath-ready"
python3 -I -c 'import os, sys, time; fd = os.open(sys.argv[1], os.O_PATH); f = open(sys.argv[2], "w"); f.write("%d\n" % fd); f.close(); time.sleep(300)' \
	"$dev" "$tmp/opath-ready" &
opath_pid=$!
opath_fd=
read -r -t 20 opath_fd <&8 || opath_fd=
exec 8<&-
case $opath_fd in
'' | *[!0-9]*)
	echo "card-release-check.sh: the O_PATH holder (pid $opath_pid) did not open its descriptor within 20 s" >&2
	exit 2 ;;
esac
# and the open holder once it runs sleep, with the device as its stdin
for _ in $(seq 100); do
	[ "$(cat "/proc/$open_pid/comm" 2>/dev/null)" = sleep ] &&
		[ "$(LC_ALL=C stat -L -c '%t:%T' "/proc/$open_pid/fd/0" 2>/dev/null)" = "$rdev" ] && break
	sleep 0.1
done
echo "device $dev ($rdev): open in pid $open_pid (sleep), O_PATH in pid $opath_pid (python3, fd $opath_fd)"
has_pid() { grep -q "^$1 " <<< "$2"; }

# ---- d2-export
for s in install.sh uninstall.sh; do
	e=$(grep -n -m1 '^export LC_ALL=C$' "$ROOT/tools/$s" | cut -d: -f1)
	c=$(grep -n -m1 '^\. .*card-release\.sh"$' "$ROOT/tools/$s" | cut -d: -f1)
	if [ -n "$e" ] && [ -n "$c" ] && [ "$e" -lt "$c" ]; then
		res d2-export PASS "$s: export LC_ALL=C at line $e, card-release.sh sourced at line $c"
	else
		res d2-export FAIL "$s: export LC_ALL=C at line '${e:-none}', card-release.sh sourced at line '${c:-none}'"
	fi
done

# ---- dkms-noload: the lines, whole, in this order
il() { grep -n -x -F -m1 -- "$1" "$ROOT/tools/install.sh" | cut -d: -f1; }
n0=$(il 'noload_on() {')
n1=$(il '	noload_on "while DKMS installs it"')
n2=$(il 'dkms install -m "$NAME" -v "$ver" -k "$krel" > /dev/null || rc=$?')
n3=$(il '[ "$noload_dkms" = 0 ] || noload_off')
nd=$(grep -c -F 'dkms install -m "$NAME" -v "$ver" -k "$krel"' "$ROOT/tools/install.sh")
if [ -n "$n0" ] && [ -n "$n1" ] && [ -n "$n2" ] && [ -n "$n3" ] && [ "$n0" -lt "$n1" ] &&
	[ "$n1" -lt "$n2" ] && [ "$n2" -lt "$n3" ] && [ "$nd" = 1 ]; then
	res dkms-noload PASS "install.sh: noload_on defined at line $n0, the entry written at $n1, the running kernel's dkms install at $n2 (its one), taken away at $n3"
else
	res dkms-noload FAIL "install.sh: noload_on at '${n0:-none}', the entry at '${n1:-none}', dkms install at '${n2:-none}' ($nd of them), taken away at '${n3:-none}'"
fi

# ---- d2-catalog
de="zeichenorientierte Spezialdatei"
mkdir -p "$tmp/locale/xx/LC_MESSAGES"
python3 -I - "$tmp/locale/xx/LC_MESSAGES/coreutils.mo" "$de" <<'PY'
# A GNU .mo catalog: the header and one translation, keys sorted
import struct, sys
msgs = {b"": b"Content-Type: text/plain; charset=UTF-8\n",
        b"character special file": sys.argv[2].encode()}
keys = sorted(msgs)
ids = strs = b""
ent = []
for k in keys:
    ent.append((len(k), len(ids), len(msgs[k]), len(strs)))
    ids += k + b"\0"
    strs += msgs[k] + b"\0"
n = len(keys)
kstart = 28 + 16 * n
vstart = kstart + len(ids)
kt = [x for kl, ko, vl, vo in ent for x in (kl, kstart + ko)]
vt = [x for kl, ko, vl, vo in ent for x in (vl, vstart + vo)]
with open(sys.argv[1], "wb") as f:
    f.write(struct.pack("<7I", 0x950412de, 0, n, 28, 28 + 8 * n, 0, 0))
    f.write(struct.pack("<%dI" % len(kt), *kt))
    f.write(struct.pack("<%dI" % len(vt), *vt))
    f.write(ids + strs)
PY
mount --bind "$tmp/locale" /usr/share/locale && locale_bound=1
loc=
for l in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
	if [ "$(env -u LC_ALL -u LC_MESSAGES LANG="$l" LANGUAGE=xx stat -L -c %F "$dev" 2>/dev/null)" = "$de" ]; then
		loc=$l
		break
	fi
done
if [ -z "$loc" ]; then
	res d2-catalog SKIP "no installed locale makes stat use the catalog (tried C.UTF-8, en_US.UTF-8)"
else
	h=$(unset LC_ALL LC_MESSAGES; export LANG="$loc" LANGUAGE=xx; gc573_fd_holders "$rdev")
	if has_pid "$open_pid" "$h"; then
		res d2-catalog PASS "LANG=$loc LANGUAGE=xx, stat -c %F says '$de': the holder is found (pid $open_pid)"
	else
		res d2-catalog FAIL "LANG=$loc LANGUAGE=xx, stat -c %F says '$de': holders '$(tr '\n' ' ' <<< "$h")', not pid $open_pid"
	fi
fi
umount /usr/share/locale && locale_bound=0

# ---- d8-opath: the O_PATH descriptor is there, and it is the device
h=$(gc573_fd_holders "$rdev")
o=$(LC_ALL=C stat -L -c '%t:%T' "/proc/$opath_pid/fd/$opath_fd" 2>/dev/null) || o=
if [ "$o" != "$rdev" ]; then
	res d8-opath FAIL "pid $opath_pid's fd $opath_fd is '${o:-gone}', not the device ($rdev): nothing tested"
elif has_pid "$open_pid" "$h" && ! has_pid "$opath_pid" "$h"; then
	res d8-opath PASS "holders: pid $open_pid (open); not pid $opath_pid (O_PATH, fd $opath_fd)"
else
	res d8-opath FAIL "holders '$(tr '\n' ' ' <<< "$h")': want pid $open_pid and not pid $opath_pid (O_PATH, fd $opath_fd)"
fi

# ---- vfio-user: a made-up device whose VFIO node is the device above
vd=$tmp/0000:99:00.0
mkdir -p "$vd/vfio-dev/vfio0"
printf '%d:%d\n' "$((16#${rdev%%:*}))" "$((16#${rdev##*:}))" > "$vd/vfio-dev/vfio0/dev"
u=$(gc573_vfio_user "$vd")
if [ "$u" = "process $open_pid (sleep)" ]; then
	res vfio-user PASS "'$u'"
else
	res vfio-user FAIL "'$u', not 'process $open_pid (sleep)'"
fi

# ---- d16-timeout: stat hangs
mkdir -p "$tmp/bin"
printf '#!/bin/sh\nexec sleep 300\n' > "$tmp/bin/stat"
chmod +x "$tmp/bin/stat"
for f in holders vfio; do
	(
		export PATH="$tmp/bin:$PATH" GC573_SCAN_TIMEOUT=2
		if [ $f = holders ]; then
			gc573_fd_holders "$rdev" > "$tmp/$f.out"
		else
			gc573_vfio_user "$vd" > "$tmp/$f.out"
		fi
		echo $? > "$tmp/$f.rc"
	) &
	w=$!
	t0=$(date +%s)
	for _ in $(seq 150); do
		kill -0 "$w" 2>/dev/null || break
		sleep 0.1
	done
	dt=$(($(date +%s) - t0))
	if kill -0 "$w" 2>/dev/null; then
		res d16-timeout FAIL "$f: still scanning after $dt s with GC573_SCAN_TIMEOUT=2"
		continue
	fi
	rc=$(cat "$tmp/$f.rc")
	o=$(cat "$tmp/$f.out")
	if [ "$rc" = 2 ] && { [ $f = holders ] || [[ $o == *"did not finish within 2 s"* ]]; }; then
		res d16-timeout PASS "$f: status 2 after $dt s${o:+, '$o'}"
	else
		res d16-timeout FAIL "$f: status $rc after $dt s, '$o'"
	fi
done

# ---- f5-status: what counts as a finished scan
# $1 the case, $2 a directory first in PATH (or none), $3
# GC573_SCAN_TIMEOUT, $4 the status wanted: 0 must find the open holder,
# 2 must print no holder
f5() {
	local h r l
	h=$(if [ -n "$2" ]; then PATH="$2:$PATH"; fi; GC573_SCAN_TIMEOUT=$3; gc573_fd_holders "$rdev")
	r=$?
	l=$(printf '%s' "$h" | tr '\n' ';')
	if [ "$r" != "$4" ]; then
		res f5-status FAIL "$1: status $r, holders '$l' (want status $4)"
	elif [ "$r" = 0 ] && ! has_pid "$open_pid" "$h"; then
		res f5-status FAIL "$1: status 0, holders '$l' without pid $open_pid"
	elif [ "$r" = 2 ] && [ -n "$h" ]; then
		res f5-status FAIL "$1: status 2, but holders '$l'"
	else
		res f5-status PASS "$1: status $r, holders '$l'"
	fi
}
# a stand-in $2 in a directory of its own, exiting $3 after $4 (or nothing)
standin() {
	mkdir -p "$tmp/f5/$1"
	printf '#!/bin/sh\n%s\nexit %s\n' "${4:-}" "$3" > "$tmp/f5/$1/$2"
	chmod +x "$tmp/f5/$1/$2"
}
for n in 1 125 126 127; do
	standin "timeout-$n" timeout "$n"
	f5 "timeout exits $n" "$tmp/f5/timeout-$n" 20 2
done
standin find-none find 0
f5 "find lists no open file" "$tmp/f5/find-none" 20 2
standin stat-1 stat 1 "$(command -v stat) \"\$@\""
f5 "every stat exits 1 after its output (xargs 123)" "$tmp/f5/stat-1" 20 0
for v in x 0 601 010 1.5 99999999999999999999 ''; do
	f5 "GC573_SCAN_TIMEOUT='$v'" "" "$v" 2
	m=$(GC573_SCAN_TIMEOUT=$v; gc573_scan_failed)
	if [[ $m == *"GC573_SCAN_TIMEOUT is '$v'"* ]]; then
		res f5-status PASS "GC573_SCAN_TIMEOUT='$v': '$m'"
	else
		res f5-status FAIL "GC573_SCAN_TIMEOUT='$v': the message '$m' does not name it"
	fi
done
for v in 1 600; do
	f5 "GC573_SCAN_TIMEOUT=$v" "" "$v" 0
done

# ---- d5-dead: a made-up sysfs
sys=$tmp/sys
card=$sys/bus/pci/devices/0000:07:00.0
mkdir -p "$sys/module/$NAME/parameters" "$card"
echo 0x1461 > "$card/vendor"
echo 0x0054 > "$card/device"
dead() {
	local o r
	o=$(GC573_SYSFS=$sys; gc573_dead_check 2>&1)
	r=$?
	printf '%s|%s' "$r" "$o"
}
echo 0000:07:00.0 > "$sys/module/$NAME/parameters/dead_cards"
echo '(null)' > "$card/driver_override"
d1=$(dead)
: > "$sys/module/$NAME/parameters/dead_cards"
echo gc573-dead-card > "$card/driver_override"
d2=$(dead)
echo '(null)' > "$card/driver_override"
d3=$(dead)
rm -r "$sys/module/$NAME" "$card"
d4=$(dead)
# $1 the case, $2 dead()'s "STATUS|MESSAGE" (the message may hold a "|"),
# $3 the status wanted, $4 a part of the message wanted
dead_res() {
	local r=${2%%|*} o=${2#*|}
	if [ "$r" = "$3" ] && [[ $o == *"$4"* ]]; then
		res d5-dead PASS "$1: status $r${o:+, '$o'}"
	else
		res d5-dead FAIL "$1: status $r, '$o' (want status $3${4:+ and $4})"
	fi
}
dead_res listed "$d1" 0 0000:07:00.0
dead_res driver_override "$d2" 0 gc573-dead-card
dead_res neither "$d3" 1 ""
dead_res nothing "$d4" 1 ""

# ---- holders-script: a made-up card, its video node the device above
hs=$tmp/hsys
hc=$hs/bus/pci/devices/0000:07:00.0
mkdir -p "$hc/video4linux/video0" "$hc/sound/card0/controlC0" "$tmp/nosys"
echo 0x1461 > "$hc/vendor"
echo 0x0054 > "$hc/device"
printf '%d:%d\n' "$((16#${rdev%%:*}))" "$((16#${rdev##*:}))" > "$hc/video4linux/video0/dev"
echo 250:250 > "$hc/sound/card0/controlC0/dev"
# $1 the case, $2 the status wanted, $3 the output wanted (a glob), then
# card-holders.sh's environment (VAR=VALUE), and after a -- its arguments
hs_res() {
	local what=$1 want_r=$2 want_o=$3 o r e=()
	shift 3
	while [ $# -gt 0 ] && [ "$1" != -- ]; do
		e+=("$1")
		shift
	done
	[ "${1:-}" != -- ] || shift
	o=$(env "${e[@]}" bash "$ROOT/tests/card-holders.sh" "$@" 2>&1)
	r=$?
	# shellcheck disable=SC2053
	if [ "$r" = "$want_r" ] && [[ $o == $want_o ]]; then
		res holders-script PASS "$what: status $r, '$o'"
	else
		res holders-script FAIL "$what: status $r, '$o' (want status $want_r, '$want_o')"
	fi
}
hs_res "every card" 1 "0000:07:00.0: sleep (pid $open_pid): /dev/video0" GC573_SYSFS="$hs"
hs_res "the card's BDF" 1 "0000:07:00.0: sleep (pid $open_pid): /dev/video0" GC573_SYSFS="$hs" -- 0000:07:00.0
echo 250:251 > "$hc/video4linux/video0/dev"
hs_res "no holder" 0 "" GC573_SYSFS="$hs"
hs_res "a bad GC573_SCAN_TIMEOUT" 2 "0000:07:00.0: GC573_SCAN_TIMEOUT is 'x', *" GC573_SYSFS="$hs" GC573_SCAN_TIMEOUT=x
hs_res "no card" 3 "no GC573" GC573_SYSFS="$tmp/nosys"

# ---- state-service: the system sound service, with stand-ins. From here
# on /dev/full is open in the stand-in alsactl alone
kill -KILL $open_pid $opath_pid 2>/dev/null
wait $open_pid $opath_pid 2>/dev/null
open_pid= opath_pid=
st=$tmp/state
rs=$tmp/rsys
rc_card=$rs/bus/pci/devices/0000:07:00.0
rc_drv=$rs/bus/pci/drivers/gc573crc
mkdir -p "$st" "$tmp/sbin" "$rc_card/video4linux/video0" "$rc_card/sound/card0/controlC0" \
	"$rc_card/sound/card0/pcmC0D0c" "$rc_drv" "$rs/module/gc573crc/parameters"
echo 0x1461 > "$rc_card/vendor"
echo 0x0054 > "$rc_card/device"
echo 250:251 > "$rc_card/video4linux/video0/dev"
ln -s ../../drivers/gc573crc "$rc_card/driver"
ln -s ../../devices/0000:07:00.0 "$rc_drv/0000:07:00.0"
full=$(printf '%d:%d' "$((16#${rdev%%:*}))" "$((16#${rdev##*:}))")
cp "$(command -v sleep)" "$tmp/sbin/alsactl"
# The stand-in systemctl: alsa-state.service's MainPID from $st/mainpid.
# Its stop records whether the unbind came first, then ends the stand-in
# alsactl and waits until it has gone (unless stop-fails or stop-leaves),
# as the service's ExecStop and systemd would; its start records the
# unbind and the rebind
cat > "$tmp/sbin/systemctl" <<EOF
#!/bin/sh
d=$st
echo "\$*" >> "\$d/calls"
case "\$*" in
"show -p MainPID --value alsa-state.service") cat "\$d/mainpid" ;;
"stop alsa-state.service")
	echo "stop unbind=[\$(cat $rc_drv/unbind)]" >> "\$d/order"
	[ ! -e "\$d/stop-fails" ] || exit 1
	[ ! -e "\$d/stop-leaves" ] || exit 0
	p=\$(cat "\$d/mainpid")
	echo 0 > "\$d/mainpid"
	kill -KILL "\$p" 2> /dev/null
	i=0
	while [ -e "/proc/\$p" ] && [ \$i -lt 50 ]; do sleep 0.1; i=\$((i + 1)); done ;;
"start alsa-state.service")
	echo "start unbind=[\$(cat $rc_drv/unbind)] bind=[\$(cat $rc_drv/bind)]" >> "\$d/order" ;;
*) exit 1 ;;
esac
EOF
chmod +x "$tmp/sbin/systemctl"
# the stand-in alsactl, running with the device open (a new one if the
# last has gone); status 1 if it does not come up
sd_alive() { [ -n "$sd_pid" ] && [ "$(readlink "/proc/$sd_pid/exe" 2>/dev/null)" = "$tmp/sbin/alsactl" ]; }
sd_start() {
	! sd_alive || return 0
	"$tmp/sbin/alsactl" 600 < "$dev" &
	sd_pid=$!
	for _ in $(seq 50); do
		sd_alive && [ "$(LC_ALL=C stat -L -c '%t:%T' "/proc/$sd_pid/fd/0" 2>/dev/null)" = "$rdev" ] && return 0
		sleep 0.1
	done
	return 1
}
# the made-up card's nodes: $1 control (the device is its control node),
# pcm (its capture PCM node) or none
sd_nodes() {
	echo 250:252 > "$rc_card/sound/card0/controlC0/dev"
	echo 250:253 > "$rc_card/sound/card0/pcmC0D0c/dev"
	case $1 in
	control) echo "$full" > "$rc_card/sound/card0/controlC0/dev" ;;
	pcm) echo "$full" > "$rc_card/sound/card0/pcmC0D0c/dev" ;;
	esac
}
# gc573_release 0 in a subshell with an EXIT trap of its own, on the
# made-up card. $1 the case, $2 sd_nodes' layout, $3 the MainPID (sd: the
# stand-in alsactl's; none: 0), $4 the stop (ok, fails, leaves), $5 a
# stand-in for a part of the release (none; unload: gc573 does not
# unload; unbind3: the unbind does not finish; dead: the teardown's stop
# fails; exit: the script ends; hup: a HUP, as from a closed terminal or
# ssh session), $6 the status wanted, $7
# the stand-in systemctl's stops and starts and the caller's trap wanted
# (';'-joined, exactly), $8 a part of the output wanted. After a status
# from gc573_release, the caller's EXIT trap must be back
sd_case() {
	local what=$1 lay=$2 mp=$3 stop=$4 part=$5 want_r=$6 want_ord=$7 want_o=$8 o r ord alive
	: > "$rc_drv/unbind"
	: > "$rc_drv/bind"
	: > "$rs/module/gc573crc/parameters/dead_cards"
	: > "$st/order"
	rm -f "$st/stop-fails" "$st/stop-leaves"
	[ "$stop" = ok ] || : > "$st/stop-$stop"
	sd_nodes "$lay"
	if ! sd_start; then
		res state-service FAIL "$what: the stand-in alsactl did not start"
		return
	fi
	if [ "$mp" = sd ]; then echo "$sd_pid" > "$st/mainpid"; else echo 0 > "$st/mainpid"; fi
	o=$( (
		PATH=$tmp/sbin:$PATH NAME=gc573crc GC573_SYSFS=$rs GC573_UNBIND_PID=$tmp/unbind.pid
		case $part in
		unload) gc573_unload_wait() { return 1; } ;;
		unbind3) gc573_unbind() { return 3; } ;;
		dead) gc573_unbind() { echo "$1" > "$GC573_SYSFS/module/$NAME/parameters/dead_cards"; } ;;
		exit) gc573_unbind() { exit 7; } ;;
		hup) gc573_unbind() { kill -HUP "$BASHPID"; sleep 5; } ;;
		esac
		trap 'echo "caller trap" >> "$st/order"' EXIT
		gc573_release 0
		r=$?
		echo "trap after: $(trap -p EXIT)"
		exit $r
	) 2>&1 )
	r=$?
	ord=$(paste -sd ';' "$st/order")
	alive=gone
	! sd_alive || alive=running
	if [ "$r" = "$want_r" ] && [ "$ord" = "$want_ord" ] && [[ $o == *"$want_o"* ]] &&
		{ [ "$r" = 7 ] || [ "$r" = 129 ] || [[ $o == *"trap after: trap -- 'echo \"caller trap\" >> \"\$st/order\"' EXIT"* ]]; }; then
		res state-service PASS "$what: status $r; $ord; alsactl $alive"
	else
		res state-service FAIL "$what: status $r (want $want_r); '$ord' (want '$want_ord'); alsactl $alive; '$(tr '\n' ';' <<< "$o" | cut -c1-600)'"
	fi
}
if ! "$tmp/sbin/alsactl" 0 2>/dev/null; then
	res state-service SKIP "a copy of sleep does not run under another name here (a multi-call binary?)"
else
	B=0000:07:00.0
	sd_case "the service holds the control node: stopped before the unbind, started after" control sd ok none 0 \
		"stop unbind=[];start unbind=[$B] bind=[];caller trap" \
		"stopping alsa-state.service, which has the card's control node open (alsactl, pid"
	sd_case "alsactl holds nothing of the card: the service not touched" none sd ok none 0 "caller trap" ""
	sd_case "alsactl holds the PCM node: a holder, refused, no stop" pcm sd ok none 1 "caller trap" \
		"the card's audio or I2C nodes are open in alsactl (pid"
	sd_case "alsactl not the service's MainPID: a holder, refused, no stop" control none ok none 1 "caller trap" \
		"the card's audio or I2C nodes are open in alsactl (pid"
	sd_case "the stop fails: refused, no unbind, started again" control sd fails none 1 \
		"stop unbind=[];start unbind=[] bind=[];caller trap" "could not stop alsa-state.service"
	sd_case "alsactl still runs after the stop: refused, no unbind, started again" control sd leaves none 1 \
		"stop unbind=[];start unbind=[] bind=[];caller trap" "still runs after the service stopped"
	sd_case "gc573 does not unload (2): started again after the rebind" control sd ok unload 2 \
		"stop unbind=[];start unbind=[$B] bind=[$B];caller trap" "the card goes back to it"
	sd_case "the unbind does not finish (3): started again" control sd ok unbind3 3 \
		"stop unbind=[];start unbind=[] bind=[];caller trap" "has not finished after 10 s"
	sd_case "a dead card (4): started again" control sd ok dead 4 \
		"stop unbind=[];start unbind=[] bind=[];caller trap" "Reboot before using the card again"
	sd_case "the script ends after the stop: the EXIT trap starts it, then the caller's" control sd ok exit 7 \
		"stop unbind=[];start unbind=[] bind=[];caller trap" "started alsa-state.service again"
	# a HUP ignored from the start (as INT and TERM are here on EL9) would
	# end nothing
	ign=$(awk '$1 == "SigIgn:" { print $2 }' /proc/$$/status)
	if [ -n "$ign" ] && (((16#$ign & 1) == 0)); then
		sd_case "a HUP after the stop: the EXIT trap starts it, then the caller's" control sd ok hup 129 \
			"stop unbind=[];start unbind=[] bind=[];caller trap" "started alsa-state.service again"
	else
		res state-service SKIP "a HUP after the stop: HUP is ignored here (SigIgn ${ign:-unknown})"
	fi
	# card-holders.sh: the service's line, not counted; the PCM node counted
	sd_nodes control
	if sd_start; then
		echo "$sd_pid" > "$st/mainpid"
		hs_res "the system sound service" 0 \
			"0000:07:00.0: alsactl of alsa-state.service (pid $sd_pid): /dev/snd/controlC0: a system sound service, which install.sh and uninstall.sh stop and start again" \
			GC573_SYSFS="$rs" PATH="$tmp/sbin:$PATH"
		sd_nodes pcm
		hs_res "the service's alsactl with the PCM node open" 1 "0000:07:00.0: alsactl (pid $sd_pid): /dev/snd/pcmC0D0c" \
			GC573_SYSFS="$rs" PATH="$tmp/sbin:$PATH"
	else
		res holders-script FAIL "the stand-in alsactl did not start"
	fi
fi

exit $fail
