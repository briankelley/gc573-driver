#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Remove the GC573 driver that tools/install.sh installed, and undo the
# binding install.sh made:
# - gc573 for this boot only (install.sh --this-boot): the saved driverctl
#   override is loaded again now (driverctl load-override), as a reboot
#   would do;
# - the override removed for good (install.sh --permanent): put back as it
#   was. Asks first on a terminal; --yes skips that; without a terminal and
#   without --yes it only prints the command.
# First gc573 lets go of the card and is unloaded. The sound server
# (PipeWire, PulseAudio), which keeps the card's ALSA control node open on
# a desktop, lets go by itself; alsa-state.service (alsa-utils' daemon),
# whose alsactl keeps that node open too, is stopped while the card is
# taken (it stores the mixer state) and started again, whatever the
# outcome; any other program with the card open (OBS,
# a capture) is named and nothing is changed, unless --yes: then it loses
# the card. PipeWire streaming the card's audio (OBS's PulseAudio or
# PipeWire source, pw-record) is named like any other program. A program
# other than the sound server with the card's sound devices open, or one
# with its I2C devices open (/dev/i2c-*), is never overridden, not even
# with --yes. An unbind that has not finished (a program holds the card's
# I2C or, with an older gc573, sound devices), or one still going after
# 10 s, stops the script before it touches the card. Then every gc573
# version is removed from DKMS, with its sources in /usr/src, and the
# modprobe.d entry install.sh may have left is removed.
#
# The gc573-dkms package carries a copy of this script in /usr/share/gc573
# (see install.sh), which its removal runs as "uninstall.sh
# --from-package": no question, no --yes. A program with the card open
# makes it refuse, and with it the removal, as without --yes; an override
# install.sh removed for good is put back without a question (the removal
# puts things back); the package's own tree in /usr/src is left to the
# package manager. Run by hand, that copy refuses: remove the package. So
# does this script from a source tree while the package is installed.
# Usage: sudo tools/uninstall.sh [--yes]
#   --yes: the override is put back without a question, and programs that
#   have the card open lose it
set -euo pipefail
# The checks read what tools print (stat, among others: card-release.sh),
# which a language catalog would translate; sudo keeps the caller's LANG,
# LANGUAGE and LC_*
export LC_ALL=C

NAME=gc573
STATE_DIR=/var/lib/gc573-install
STATE=$STATE_DIR/state
NOLOAD=/etc/modprobe.d/gc573-no-autoload.conf
PROBING=$STATE_DIR/first-probe
PKG_MARK=/usr/share/gc573/packaged

say() { printf '%s\n' "$*"; }
die() { printf 'uninstall.sh: %s\n' "$*" >&2; exit 1; }

yes=0 frompkg=0
for a in "$@"; do
	case $a in
	--yes|-y) yes=1 ;;
	--from-package) frompkg=1 ;;
	-h|--help) sed -n '3,/^set -euo/{/^set -euo/d; s/^# \{0,1\}//; p}' "$0"; exit 0 ;;
	*) die "unknown option $a (see --help)" ;;
	esac
done

[ "$frompkg" = 0 ] || [ "$yes" = 0 ] || die "--from-package (the package's own run) takes no --yes"
[ "$(id -u)" = 0 ] || exec sudo -- "$0" "$@"
here=$(cd "$(dirname "$0")" && pwd)
# The package manager's removal command; $1: the format line of a packaged
# file (deb, rpm), $2: the package
pkg_remove() {
	case $1 in
	deb) echo "sudo apt remove $2" ;;
	rpm) echo "sudo dnf remove $2" ;;
	*) echo "remove the $2 package" ;;
	esac
}
pkg= srctree=
if [ -f "$here/packaged" ]; then
	pkg=$(sed -n 's/^package=//p' "$here/packaged")
	srctree=$(sed -n 's/^source=//p' "$here/packaged")
	rm_cmd=$(pkg_remove "$(sed -n 's/^format=//p' "$here/packaged")" "${pkg:-gc573-dkms}")
	[ "$frompkg" = 1 ] ||
		die "this is the ${pkg:-gc573-dkms} package's copy: remove the package instead ($rm_cmd), which runs it; nothing was changed"
else
	[ "$frompkg" = 0 ] || die "--from-package is for the gc573-dkms package's copy of this script"
	if [ -f "$PKG_MARK" ]; then
		p=$(sed -n 's/^package=//p' "$PKG_MARK")
		p=${p:-gc573-dkms}
		die "the $p package is installed: remove it instead ($(pkg_remove "$(sed -n 's/^format=//p' "$PKG_MARK")" "$p")); this would remove its files from under it. Nothing was changed"
	fi
fi
command -v dkms > /dev/null || die "dkms is not installed: nothing to remove with it"
# shellcheck source=tools/card-release.sh
. "$here/card-release.sh"
# How to try again: for the package, its removal
again="run this again"
if [ "$frompkg" = 1 ]; then
	again="run the removal again ($rm_cmd)"
	GC573_AGAIN=$again
	GC573_YES_HINT=
fi

bound() { if [ -L "/sys/bus/pci/devices/$1/driver" ]; then basename "$(readlink "/sys/bus/pci/devices/$1/driver")"; fi; }

# An unbind that has not finished: whatever takes the device's lock below
# (driverctl, a bind, on some kernels a read of driver_override) would
# wait for it too
if why=$(gc573_unbind_pending); then
	die "$why: a program holds the card's I2C or sound devices, and the unbind finishes once that program closes them. ${again^} after that; nothing was changed"
fi
# A card the driver keeps until reboot (gc573_dead_check): an unbind, or a
# vfio-pci override put back, could end with its bus mastering off under
# running DMA
if why=$(gc573_dead_check); then
	die "$why. Reboot first, then $again; nothing was changed"
fi

# gc573 lets go of the card (a sound server by itself; another program
# only with --yes), then unloads. inuse: it could not be unloaded yet (a program
# with --yes did not let go): the card is back with it, and the binding
# below takes it away again
inuse=0
if grep -q "^$NAME " /proc/modules; then
	if ls -d /sys/bus/pci/drivers/"$NAME"/0000:* > /dev/null 2>&1; then
		rc=0
		gc573_release "$yes" || rc=$?
		case $rc in
		0) say "unloaded $NAME" ;;
		1) die "nothing was changed" ;;
		3) die "$again once the unbind has finished" ;;
		4) die "reboot first, then $again" ;;
		*) inuse=1 ;;
		esac
	elif gc573_unload_wait; then
		say "unloaded $NAME"
	else
		inuse=1
	fi
fi

# ---- the binding install.sh made (state: "bind MODE DEVICE DRIVER"; an
# older install.sh wrote "override DEVICE DRIVER" for a removed override)
if [ -f "$STATE" ]; then
	read -r what a b c < "$STATE" || true
	case $what in
	bind) mode=$a bdf=$b drv=$c ;;
	override) mode=permanent bdf=$a drv=$b ;;
	*) mode= ;;
	esac
	case $mode in
	this-boot)
		saved=$(cat "/etc/driverctl.d/pci-$bdf" 2>/dev/null || true)
		now=$(cat "/sys/bus/pci/devices/$bdf/driver_override" 2>/dev/null || true)
		if [ "$now" != "$NAME" ] && [ "$(bound "$bdf")" != "$NAME" ]; then
			say "$NAME does not have the card (a reboot gave it back to ${saved:-its saved driver}, or $NAME never took it): nothing to undo"
		elif [ -z "$saved" ] || ! command -v driverctl > /dev/null; then
			say "warning: the saved driverctl override for $bdf is gone, so there is nothing to load again; the card stays as it is until a reboot"
		else
			[ "$inuse" = 0 ] || say "$NAME is still in use: what has the card open loses it now"
			# judged by the result: driverctl exits 1 when the driver
			# cannot take the card at once (vfio-pci without an IOMMU)
			driverctl load-override "$bdf" > /dev/null 2>&1 || true
			now=$(cat "/sys/bus/pci/devices/$bdf/driver_override" 2>/dev/null || true)
			if [ "$now" = "$saved" ]; then
				b=$(bound "$bdf")
				say "the saved override is loaded again: $bdf -> $saved (bound now: ${b:-no driver; $saved takes it when a virtual machine starts with it or at the next boot})"
			else
				say "warning: could not load the saved override; run: sudo driverctl load-override $bdf (or reboot)"
			fi
		fi ;;
	permanent)
		say ""
		say "install.sh removed a driverctl override that bound $bdf to $drv."
		ans=n
		if [ "$yes" = 1 ] || [ "$frompkg" = 1 ]; then
			# the package's removal puts things back
			ans=y
		elif [ -t 0 ] && [ -t 1 ]; then
			read -r -p "Put it back now (the card goes back to $drv)? [Y/n] " ans || ans=n
			[ -n "$ans" ] || ans=y
		else
			say "(no terminal and no --yes: not changing it)"
		fi
		case $ans in
		y|Y|yes|YES)
			[ "$inuse" = 0 ] || say "$NAME is still in use: what has the card open loses it now"
			# --noprobe: without it driverctl does not save the override
			# when the driver cannot take the card at once; probe after
			if command -v driverctl > /dev/null &&
			   driverctl --noprobe set-override "$bdf" "$drv" > /dev/null 2>&1 &&
			   [ "$(cat "/etc/driverctl.d/pci-$bdf" 2>/dev/null)" = "$drv" ]; then
				echo "$bdf" > /sys/bus/pci/drivers_probe 2>/dev/null || true
				b=$(bound "$bdf")
				say "override restored: $bdf -> $drv (the card is bound to ${b:-no driver now; $drv takes it at the next boot or when a virtual machine starts with it})"
			else
				say "warning: could not restore it; run: sudo driverctl set-override $bdf $drv"
			fi ;;
		*)
			say "left as it is. To restore it later: sudo driverctl set-override $bdf $drv" ;;
		esac ;;
	esac
fi
# without the card any more, gc573 can go now, once what used the card
# has let go (up to 5 s; PipeWire needs about 0.2 s)
if [ "$inuse" = 1 ]; then
	if gc573_unload_wait; then
		say "unloaded $NAME"
	else
		if [ "$frompkg" = 1 ]; then
			say "warning: $NAME is still in use; it stays loaded until the next reboot, or until nothing has it open and: sudo rmmod $NAME (its files are removed below)"
		else
			say "warning: $NAME is still in use; it stays loaded until the next reboot, or until this script runs again once nothing has the card open (its files are removed below)"
		fi
	fi
fi

# ---- DKMS ----
found=0
if [ -d "/var/lib/dkms/$NAME" ]; then
	for d in /var/lib/dkms/$NAME/*/; do
		v=$(basename "$d")
		case $v in kernel-*) continue ;; esac
		say "removing $NAME $v from DKMS (all kernels)"
		dkms remove -m "$NAME" -v "$v" --all > /dev/null 2>&1 ||
			say "warning: dkms remove $NAME/$v failed"
		# the package's own tree is its package manager's to remove
		[ "/usr/src/$NAME-$v" = "$srctree" ] || rm -rf "/usr/src/$NAME-$v"
		found=1
	done
	rmdir "/var/lib/dkms/$NAME" 2>/dev/null || true
fi
[ "$found" = 1 ] || say "no $NAME in DKMS"
# RHEL family: weak-modules links the module into the other installed
# kernels (weak-updates/); dkms remove leaves those links behind
for l in /lib/modules/*/weak-updates/"$NAME".ko*; do
	{ [ -L "$l" ] || [ -e "$l" ]; } || continue
	k=${l#/lib/modules/}
	k=${k%%/*}
	rm -f "$l"
	depmod -a "$k" 2>/dev/null || true
	say "removed the weak-modules link $l"
done
left=$(find /lib/modules -name "$NAME.ko*" -path '*dkms*' 2>/dev/null || true)
[ -z "$left" ] || say "warning: module files left behind: $left"
depmod -a 2>/dev/null || true
if [ -f "$NOLOAD" ]; then
	rm -f "$NOLOAD"
	say "removed $NOLOAD"
fi
rm -f "$STATE" "$PROBING"
rmdir "$STATE_DIR" 2>/dev/null || true
say "done"
