#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Is what install.sh writes for a crash to find on disk when the probe
# starts? Run as root in a VM with the card (tools/vms/pkg-test.sh step
# durable), with nothing of gc573 installed and the card on no driver.
#
# install.sh writes the no-autoload entry (/etc/modprobe.d/
# gc573-no-autoload.conf) just before the first probe, so that a crash in
# that probe does not repeat at boot; with --permanent it first records the
# driverctl override it removes (/var/lib/gc573-install/state), so that
# uninstall.sh can put it back after such a crash; since 1.0.0 it also
# records the probe itself (/var/lib/gc573-install/first-probe). A file
# that is written but not synced reaches the disk only at the file
# system's next commit (ext4 5 s, XFS and Btrfs 30 s): a crash in the probe
# before that finds no file at the next boot.
#
# Here /etc/modprobe.d and /var/lib/gc573-install are bind mounts from an
# ext4 image on a loop device, mounted with commit=600, so nothing reaches
# that image but what is synced. A modprobe.d "install gc573" line runs a
# hook instead of loading gc573: it copies the image file as the loop
# device has written it, which is what the disk would hold if the system
# went down at that moment, and fails the load. The copy is then mounted
# (its journal replayed) and read.
#   durable-noload     install.sh, no override: at the probe the copy holds
#                      the no-autoload entry and (1.0.0 on) the probe record
#   durable-permanent  install.sh --permanent --yes with a driverctl override
#                      to vfio-pci: the copy holds the override's record
#                      (bind permanent) and the no-autoload entry. SKIP
#                      without driverctl
# After each: the bind mounts go, then uninstall.sh --yes of the same tree
# (the override put back). Nothing is loaded: the card is never probed.
# Usage: tests/noload-durable.sh TREE   (TREE: a git archive with tools/)
set -uo pipefail
export LC_ALL=C

tree=${1:?usage: noload-durable.sh TREE}
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }
[ -f "$tree/tools/install.sh" ] || { echo "no $tree/tools/install.sh" >&2; exit 2; }
W=/var/tmp/gc573-durable
IMG=$W/fs.img COPY=$W/crash.img MNT=$W/fs CMNT=$W/crash
HOOK=$W/hook.sh
MD=/etc/modprobe.d SD=/var/lib/gc573-install
res() { printf 'RESULT\t%s\t%s\t%s\n' "$1" "$2" "$3"; }
has() { grep -q -- "$1" <<< "$2"; }
bdf=$(for d in /sys/bus/pci/devices/*; do
	[ "$(cat "$d/vendor")" = 0x1461 ] && [ "$(cat "$d/device")" = 0x0054 ] && basename "$d"
done | head -1)
[ -n "$bdf" ] || { echo "no GC573 here" >&2; exit 2; }

setup() {
	umount -q "$MD" "$SD" "$MNT" "$CMNT" 2> /dev/null
	rm -rf "$W"
	mkdir -p "$W" "$MNT" "$CMNT" "$SD"
	truncate -s 64M "$IMG"
	mkfs.ext4 -q -F "$IMG"
	mount -o loop,commit=600 "$IMG" "$MNT"
	mkdir -p "$MNT/modprobe.d" "$MNT/state"
	cp -a "$MD/." "$MNT/modprobe.d/"
	cp -a "$SD/." "$MNT/state/"
	# the hook: the image as the loop device has written it, then a failed
	# load, as if the system had gone down here
	cat > "$HOOK" <<- EOF
	#!/bin/sh
	cp --sparse=always "$IMG" "$COPY"
	exit 1
	EOF
	chmod 0755 "$HOOK"
	echo "install gc573 $HOOK" > "$MNT/modprobe.d/zz-gc573-durable-test.conf"
	# what is there before the run is on the image
	sync -f "$MNT"
	mount --bind "$MNT/modprobe.d" "$MD"
	mount --bind "$MNT/state" "$SD"
}

# What the copy holds: "copy:yes|no noload:yes|no state:<line> probe:yes|no";
# copy:yes when it mounts and holds the hook's own line, synced before the
# run (so that "no" below is a file missing from a readable copy)
inspect() {
	local b n s p
	b=no n=no s= p=no
	if [ -f "$COPY" ] && mount -o loop "$COPY" "$CMNT" 2> /dev/null; then
		grep -qx "install gc573 $HOOK" "$CMNT/modprobe.d/zz-gc573-durable-test.conf" 2> /dev/null && b=yes
		grep -qx 'blacklist gc573' "$CMNT/modprobe.d/gc573-no-autoload.conf" 2> /dev/null && n=yes
		s=$(head -1 "$CMNT/state/state" 2> /dev/null)
		[ -s "$CMNT/state/first-probe" ] && p=yes
		umount "$CMNT"
	fi
	echo "copy:$b noload:$n state:${s:-none} probe:$p"
}

teardown() {
	local keep
	# install.sh's record goes to the real directory, so that the
	# uninstall puts the override back
	keep=$(mktemp -d)
	cp -a "$SD/." "$keep/"
	umount "$MD" "$SD"
	umount "$MNT"
	cp -a "$keep/." "$SD/"
	rm -rf "$keep"
	bash "$tree/tools/uninstall.sh" --yes 2>&1 | sed 's/^/  uninstall: /'
	rm -rf "$W"
}

echo "=== durable-noload"
rm -f "$COPY"
setup
o=$(bash "$tree/tools/install.sh" 2>&1); rc=$?
echo "$o" | sed 's/^/  /'
c=$(inspect)
echo "  at the probe the disk held: $c (install.sh exit $rc)"
hooked=no
grep -q 'modprobe gc573 failed' <<< "$o" && hooked=yes
teardown
if [ "$hooked" = no ] || ! has copy:yes "$c"; then
	res durable-noload FAIL "the probe's hook did not run (no 'modprobe gc573 failed'), or its copy cannot be read: $c"
elif has noload:yes "$c" && { has probe:yes "$c" || ! grep -q first-probe "$tree/tools/install.sh"; }; then
	res durable-noload PASS "at the probe the disk held the no-autoload entry$(grep -q first-probe "$tree/tools/install.sh" && echo ' and the probe record'): $c"
else
	res durable-noload FAIL "at the probe the disk held: $c: a crash there would boot without the no-autoload entry, and gc573 would load by its alias and probe the card again"
fi

echo "=== durable-permanent"
if ! command -v driverctl > /dev/null; then
	res durable-permanent SKIP "no driverctl"
else
	driverctl --noprobe set-override "$bdf" vfio-pci > /dev/null 2>&1
	rm -f "$COPY"
	setup
	o=$(bash "$tree/tools/install.sh" --permanent --yes 2>&1); rc=$?
	echo "$o" | sed 's/^/  /'
	c=$(inspect)
	echo "  at the probe the disk held: $c (install.sh exit $rc)"
	hooked=no
	grep -q 'modprobe gc573 failed' <<< "$o" && hooked=yes
	teardown
	p=$(cat "/etc/driverctl.d/pci-$bdf" 2> /dev/null)
	echo "  override after the uninstall: ${p:-none}"
	driverctl --noprobe unset-override "$bdf" > /dev/null 2>&1
	if [ "$hooked" = no ] || ! has copy:yes "$c"; then
		res durable-permanent FAIL "the probe's hook did not run, or its copy cannot be read: $c"
	elif has noload:yes "$c" && has "state:bind permanent $bdf vfio-pci" "$c"; then
		res durable-permanent PASS "at the probe the disk held the override's record and the no-autoload entry: $c"
	else
		res durable-permanent FAIL "at the probe the disk held: $c: a crash there would lose the record of the removed override (uninstall.sh could not put it back) or the no-autoload entry"
	fi
fi
