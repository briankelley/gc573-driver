#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Install the GC573 (AVerMedia Live Gamer 4K) driver with DKMS. Needs the
# running kernel's headers, dkms, make and gcc; without the headers or
# dkms it stops and names the package to install. Kernels 5.14 (AlmaLinux
# 9) to 7.3 (Fedora 45) build it; capture is tested on 6.8.
#
# Builds and installs gc573.ko for the running kernel and every other
# installed kernel with headers; DKMS builds it again for every kernel
# installed later (dkms.conf AUTOINSTALL), as long as that kernel's
# headers are installed too. It loads the module at once and names the
# card's video device and ALSA card; with Secure Boot on, a load that
# fails gets the command to enroll the key DKMS signs with. The module
# then loads by itself whenever the card is present (its PCI ID,
# 1461:0054, is in the module's alias list).
#
# A reboot is the way back from any trouble, so a crash while gc573 takes
# the card must never repeat at boot. gc573 loads by itself only once it
# has taken the card on this system: until then, and while a driverctl
# override keeps the card for another driver, a modprobe.d entry
# (/etc/modprobe.d/gc573-no-autoload.conf) keeps it from loading by its
# alias. "modprobe gc573" and driverctl still load it. If gc573 ever hangs
# the system at boot anyway, boot once with module_blacklist=gc573 on the
# kernel command line (in GRUB: press e, add it to the line that starts
# with "linux"), then run uninstall.sh.
#
# A persistent driverctl override that gives the card to another driver
# (vfio-pci, to pass it to a virtual machine) leaves three choices:
#   --this-boot  gc573 takes the card for this boot only (driverctl
#                --nosave). The override stays saved, and a reboot gives
#                the card back. The default when you answer on a terminal.
#   --permanent  remove the override, so gc573 takes the card at every
#                boot. Asks first; --yes skips that (needed without a
#                terminal).
#   --no-bind    install only and leave the card alone (gc573 then does not
#                load by itself until this runs without --no-bind, unless
#                it has the card already).
# Without a terminal and without one of these, the card is left alone. A
# virtual machine that is using the card stops the script before it
# touches the card.
#
# An update while an older gc573 has the card takes the card from it
# (unbind), unloads it and loads the new one. Once, from a gc573 older
# than this one, the new one then refuses the card until a reboot: the
# older one turned the card's bus mastering off when it let go of it,
# which the new one cannot tell from a cut under running DMA. The script
# says so; reboot and run it again. The sound server (PipeWire,
# PulseAudio), which keeps the card's ALSA control node open on a desktop,
# lets go of it by itself. alsa-state.service (alsa-utils' state
# daemon), whose alsactl keeps that node open too, is stopped while the
# card is taken (it stores the mixer state) and started again, whatever
# the outcome. Any other program with the card open (OBS, a
# capture) would lose the card: the script names it and leaves the card
# alone, unless --yes. PipeWire streaming the card's audio (OBS's
# PulseAudio or PipeWire source, pw-record) is named like any other
# program. A program other than the sound server with the card's sound
# devices open, or one with its I2C devices open (/dev/i2c-*, with the
# module parameters i2c_bus1 or i2c_bus02), is never overridden, not even
# with --yes. An unbind that has not finished (status 3: a program holds
# the card's I2C or, with an older gc573, sound devices), or one still
# going after 10 s, stops the script, here or at its next run, before it
# touches the card.
#
# Other ways of reserving the card (vfio-pci.ids on the kernel command
# line or in modprobe.d) are reported, not changed.
#
# Secure Boot: where DKMS signs with the shim-signed machine owner key
# (Ubuntu, Mint), a missing key is made before the build and its
# enrollment queued (update-secureboot-policy: debconf asks for a password
# on this script's terminal, once), as is a key neither enrolled nor
# queued when the kernel rejects the module. The note then says to reboot
# and enroll it in the MOK manager, and to run this script again.
#
# The gc573-dkms package (.deb, .rpm; tools/pkg/build.sh) carries a copy of
# this script in /usr/share/gc573, next to a file named "packaged". That
# copy installs the package's own DKMS tree (/usr/src/gc573-VERSION) in
# place and never removes it. The package runs it as "install.sh
# --from-package" when it is installed, reinstalled or updated: no
# question, no --yes, and with a persistent driverctl override the card is
# left alone (sudo /usr/share/gc573/install.sh --this-boot or --permanent
# takes it). There, a missing header package for the running kernel, or
# a module that Secure Boot rejects until its key is enrolled, ends the
# script with a note (status 0). The probe it makes is recorded before
# it starts (/var/lib/gc573-install/first-probe) and the record removed
# when it has ended: a later run with --from-package that finds it (the
# system went down during that probe, and dpkg --configure -a runs the
# package's script again, as unattended-upgrades does after an
# interrupted dpkg) leaves the card alone. While the package is installed, this script
# from a source tree refuses: it would replace the package's files.
#
# Usage: sudo tools/install.sh [--this-boot | --permanent | --no-bind] [--yes]
#   --yes: no question for --permanent, and programs that have the card
#   open lose it at an update
#   (the package's copy: sudo /usr/share/gc573/install.sh [options])
# Undo:  sudo tools/uninstall.sh [--yes] (the package: remove it)
set -euo pipefail
# The checks read what tools print (stat, among others: card-release.sh),
# which a language catalog would translate; sudo keeps the caller's LANG,
# LANGUAGE and LC_*
export LC_ALL=C

NAME=gc573
PCI_ID=1461:0054
STATE_DIR=/var/lib/gc573-install
STATE=$STATE_DIR/state
NOLOAD=/etc/modprobe.d/gc573-no-autoload.conf
# a probe made with the no-autoload entry in place, recorded until it ends
PROBING=$STATE_DIR/first-probe
# the gc573-dkms package's copy of these scripts has this file beside it
PKG_MARK=/usr/share/gc573/packaged

say() { printf '%s\n' "$*"; }
die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

mode= yes=0 frompkg=0
for a in "$@"; do
	case $a in
	--this-boot) m=this-boot ;;
	--permanent) m=permanent ;;
	--no-bind) m=no-bind ;;
	--yes|-y) yes=1; continue ;;
	--from-package) frompkg=1; continue ;;
	-h|--help) sed -n '3,/^set -euo/{/^set -euo/d; s/^# \{0,1\}//; p}' "$0"; exit 0 ;;
	*) die "unknown option $a (see --help)" ;;
	esac
	[ -z "$mode" ] || [ "$mode" = "$m" ] || die "--$mode and --$m exclude each other"
	mode=$m
done
[ "$frompkg" = 0 ] || { [ -z "$mode" ] && [ "$yes" = 0 ]; } ||
	die "--from-package (the package's own run) takes no other option"
tty=0
[ -t 0 ] && [ -t 1 ] && [ "$frompkg" = 0 ] && tty=1
[ "$mode" != permanent ] || [ "$yes" = 1 ] || [ "$tty" = 1 ] ||
	die "--permanent removes the driverctl override for good: without a terminal to ask on, add --yes"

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
pkg= pkgfmt=
if [ -f "$here/packaged" ]; then
	# the package's copy: the package's DKMS tree, installed in place
	pkg=$(sed -n 's/^package=//p' "$here/packaged")
	pkgfmt=$(sed -n 's/^format=//p' "$here/packaged")
	root=$(sed -n 's/^source=//p' "$here/packaged")
	{ [ -n "$pkg" ] && [ -n "$root" ]; } || die "$here/packaged is incomplete: reinstall the package"
	self=$here/install.sh
	undo_cmd=$(pkg_remove "$pkgfmt" "$pkg")
	undo="removing the package ($undo_cmd)"
else
	root=$(cd "$here/.." && pwd)
	self=tools/install.sh
	undo_cmd="sudo tools/uninstall.sh"
	undo=uninstall.sh
	[ "$frompkg" = 0 ] || die "--from-package is for the gc573-dkms package's copy of this script"
	if [ -f "$PKG_MARK" ]; then
		p=$(sed -n 's/^package=//p' "$PKG_MARK")
		p=${p:-gc573-dkms}
		die "the $p package is installed, and this would replace its files. Use the package's own copy (sudo /usr/share/gc573/install.sh), or remove the package first ($(pkg_remove "$(sed -n 's/^format=//p' "$PKG_MARK")" "$p")); nothing was changed"
	fi
fi
# shellcheck source=tools/card-release.sh
. "$here/card-release.sh"
# How to try again; the package's own run names the command
again="run this again"
if [ "$frompkg" = 1 ]; then
	case $pkgfmt in
	deb) again="run: sudo dpkg --configure -a" ;;
	*) again="run: sudo $self" ;;
	esac
	GC573_AGAIN=$again
	GC573_YES_HINT=
fi
# A card the driver keeps until reboot (gc573_dead_check): an update would
# take it from gc573 or hand it on, so nothing is done. dead_cards here;
# the card's driver_override below, after the check for an unbind that has
# not finished
if why=$(gc573_dead_check listed); then
	die "$why. Reboot first, then $again; nothing was changed"
fi
for f in dkms.conf Makefile Kbuild; do
	[ -f "$root/$f" ] || die "$root/$f is missing: run the script from a complete source tree"
done
ver=$(sed -n 's/^PACKAGE_VERSION="\(.*\)"/\1/p' "$root/dkms.conf")
[ -n "$ver" ] || die "no PACKAGE_VERSION in $root/dkms.conf"
krel=$(uname -r)

# distribution family, for package names in the hints (in a subshell:
# os-release sets NAME, VERSION and more)
ids=$(. /etc/os-release 2>/dev/null; echo " ${ID:-} ${ID_LIKE:-} ")
case $ids in
*" debian "*|*" ubuntu "*) fam=deb ;;
*" fedora "*|*" rhel "*|*" centos "*) fam=rpm ;;
*) fam=other ;;
esac

# ---- prerequisites ----
if ! command -v dkms > /dev/null; then
	case $fam in
	deb) die "dkms is not installed. Install it with: sudo apt install dkms" ;;
	rpm) die "dkms is not installed. Install it with: sudo dnf install dkms (RHEL, AlmaLinux, Rocky: enable EPEL first: sudo dnf install epel-release)" ;;
	*) die "dkms is not installed: install your distribution's dkms package" ;;
	esac
fi
nohdr=0
if [ ! -f "/lib/modules/$krel/build/Makefile" ]; then
	case $fam in
	deb) hint="sudo apt install linux-headers-$krel" ;;
	rpm) hint="sudo dnf install kernel-devel-$krel" ;;
	*) hint="install the headers package for kernel $krel" ;;
	esac
	# the package: added to DKMS anyway, and built for the kernels that
	# have headers (after a kernel update not booted yet, the running
	# kernel's headers may be gone from the archive)
	[ -n "$pkg" ] || die "no headers for the running kernel $krel (/lib/modules/$krel/build). Install them with: $hint, then run this again"
	nohdr=1
fi
for t in make gcc; do
	command -v "$t" > /dev/null ||
		die "$t is not installed (needed to build kernel modules): install your distribution's build tools (deb: build-essential; rpm: gcc make)"
done

# A file that a crash must find: on disk before the script goes on (sync
# -f: its whole file system, so the directory entry too). Without that, a
# crash in the probe that follows, within the file system's commit
# interval (ext4 5 s; XFS and Btrfs 30 s), would leave no file at the next
# boot. $1: the file
durable() { sync -f "$1" 2> /dev/null || sync; }

# gc573 kept from loading by its alias (so at boot); $1: why
noload_on() {
	[ -f "$NOLOAD" ] && return 0
	cat > "$NOLOAD" <<- EOF
	# Written by the gc573 driver's install.sh: gc573 does not load by
	# itself (by its PCI alias), so it does not take the card at boot ($1).
	# "modprobe gc573" and driverctl still load it. install.sh removes this
	# file once gc573 is to take the card at every boot; uninstall.sh (or
	# removing the gc573-dkms package) too.
	blacklist $NAME
	EOF
	durable "$NOLOAD"
}
noload_off() { rm -f "$NOLOAD"; }

# A tree under /usr/src that a package owns (dpkg or rpm): its package
# manager removes it. $1: the directory
owned() {
	{ command -v dpkg-query > /dev/null && dpkg-query -S "$1" > /dev/null 2>&1; } ||
		{ command -v rpm > /dev/null && rpm -qf "$1" > /dev/null 2>&1; }
}

# ---- Secure Boot ----
sb=off
if command -v mokutil > /dev/null && mokutil --sb-state 2>/dev/null | grep -q 'SecureBoot enabled'; then
	sb=on
fi
# Where DKMS signs with the shim-signed machine owner key (MOK): on Ubuntu
# and the distributions that name it in ID_LIKE (Mint, Pop!_OS), unless
# its framework configuration names a key of its own. Its build makes the
# key when it is missing and asks, through debconf, for the password of
# the key's enrollment; that question would go to the build's output,
# which this script keeps (for an error): on a terminal nothing would
# show, and the build would wait for an answer (tests/logs/install:
# pkg-sb, sb-tty). So the key is made before the build as DKMS makes it,
# and the question asked on this script's own terminal, once.
MOK_DER=/var/lib/shim-signed/mok/MOK.der
MOK_PRIV=/var/lib/shim-signed/mok/MOK.priv
shim_mok=0
if command -v update-secureboot-policy > /dev/null &&
	! grep -qs '^[[:space:]]*mok_signing_key=' /etc/dkms/framework.conf /etc/dkms/framework.conf.d/*.conf; then
	case $(. /etc/os-release 2> /dev/null; if [ "${ID:-}" = ubuntu ]; then echo ubuntu; else echo "${ID_LIKE:-${ID:-}}"; fi) in
	ubuntu*) shim_mok=1 ;;
	esac
fi
sbasked=0
# $1: the key; queues its enrollment unless it is enrolled or queued (the
# debconf question; without a terminal and no answer preseeded,
# update-secureboot-policy does nothing)
mok_enroll() {
	local t
	[ "$sbasked" = 0 ] || return 0
	t=$(mokutil --test-key "$1" 2> /dev/null || :)
	case $t in *"is not enrolled"*) ;; *) return 0 ;; esac
	sbasked=1
	update-secureboot-policy --enroll-key || true
}

# ---- build and install with DKMS ----
src=/usr/src/$NAME-$ver
[ -z "$pkg" ] || [ "$root" = "$src" ] || die "$here/packaged names $root, not $src: reinstall the package"
# Earlier versions (or an earlier copy of this one) go first. A tree under
# /usr/src that a package owns stays for its package manager (the
# package's own copy of the current version, too)
if [ -d "/var/lib/dkms/$NAME" ]; then
	for d in /var/lib/dkms/$NAME/*/; do
		old=$(basename "$d")
		case $old in kernel-*) continue ;; esac
		say "removing the installed $NAME $old from DKMS"
		dkms remove -m "$NAME" -v "$old" --all > /dev/null 2>&1 || true
		{ [ -n "$pkg" ] && [ "$old" = "$ver" ]; } || owned "/usr/src/$NAME-$old" ||
			rm -rf "/usr/src/$NAME-$old"
	done
fi
if [ -z "$pkg" ]; then
	rm -rf "$src"
	mkdir -p "$src/src"
	cp "$root/dkms.conf" "$root/Makefile" "$root/Kbuild" "$src/"
	cp "$root"/src/*.[ch] "$src/src/"
fi
dkms add -m "$NAME" -v "$ver" > /dev/null || die "dkms add failed"
if [ "$nohdr" = 1 ]; then
	say "note: no headers for the running kernel $krel (/lib/modules/$krel/build), so $NAME is not built for it. Install them with: $hint, then: sudo $self"
else
# The key, before the build that signs with it (mok_enroll above); after
# dkms add, since update-secureboot-policy --enroll-key queues nothing
# while /var/lib/dkms holds no module ("No DKMS modules installed.")
if [ "$sb" = on ] && [ "$shim_mok" = 1 ] && { [ ! -f "$MOK_PRIV" ] || [ ! -f "$MOK_DER" ]; }; then
	say "Secure Boot is on: making the key DKMS signs $NAME with ($MOK_DER)"
	rm -f "$MOK_DER"
	SHIM_NOTRIGGER=y update-secureboot-policy --new-key > /dev/null 2>&1 || true
	if [ -f "$MOK_DER" ]; then
		mok_enroll "$MOK_DER"
	fi
fi
say "building $NAME $ver for $krel with DKMS (this takes a minute)"
if ! out=$(dkms build -m "$NAME" -v "$ver" -k "$krel" 2>&1); then
	printf '%s\n' "$out" | tail -20 >&2
	log=/var/lib/dkms/$NAME/$ver/build/make.log
	[ -f "$log" ] && { say "--- $log (last 30 lines) ---" >&2; tail -30 "$log" >&2; }
	dkms remove -m "$NAME" -v "$ver" --all > /dev/null 2>&1 || true
	[ -n "$pkg" ] || rm -rf "$src"
	die "the build failed (log above); nothing was installed"
fi
# DKMS may load what it has just installed: with modprobe_on_install in
# its framework.conf (EPEL's dkms 3.4.4 sets it) it runs "modprobe -a -b"
# over every device's modalias. With the card present that would be
# gc573's first probe, made before the no-autoload entry exists (a crash
# there would repeat at every boot), and it would take the card under
# --no-bind. -b honours a blacklist, so the entry is in place while DKMS
# installs, and goes again after unless it was there before: gc573 is not
# loaded by the install, and takes the card below, or not, as the options
# say. (A script killed meanwhile leaves the entry: no load at boot.)
noload_dkms=0
if [ ! -f "$NOLOAD" ]; then
	noload_on "while DKMS installs it"
	noload_dkms=1
fi
rc=0
dkms install -m "$NAME" -v "$ver" -k "$krel" > /dev/null || rc=$?
[ "$noload_dkms" = 0 ] || noload_off
[ "$rc" = 0 ] || die "dkms install failed"
say "installed: $(modinfo -n "$NAME" 2>/dev/null)"
fi

# the other installed kernels that have headers, so a fallback kernel has
# the driver too
for b in /lib/modules/*/build; do
	k=$(basename "$(dirname "$b")")
	{ [ "$k" != "$krel" ] && [ -f "$b/Makefile" ]; } || continue
	if dkms build -m "$NAME" -v "$ver" -k "$k" > /dev/null 2>&1 &&
	   dkms install -m "$NAME" -v "$ver" -k "$k" > /dev/null 2>&1; then
		say "also installed for kernel $k"
	else
		say "note: the build for kernel $k failed, so that kernel has no $NAME (the running kernel has)"
	fi
done

# future kernels: DKMS needs their headers
case $fam in
deb)
	# a headers metapackage (linux-headers-generic, -virtual, -generic-hwe-..)
	# brings the headers of each new kernel
	dpkg-query -W -f='${Package} ${Status}\n' 'linux-headers-*' 2>/dev/null |
		awk '$1 !~ /^linux-headers-[0-9]/ && / installed$/ { f = 1 } END { exit !f }' ||
		say "note: no linux-headers metapackage is installed, so kernel updates may come without headers and DKMS cannot rebuild the module for them. To keep it working across updates: sudo apt install linux-headers-generic (or the variant that matches your kernel package)" ;;
rpm)
	rpm -q kernel-devel > /dev/null 2>&1 ||
		say "note: kernel-devel is not installed as a package, so kernel updates may come without headers and DKMS cannot rebuild the module for them: sudo dnf install kernel-devel" ;;
esac

# ---- the card ----
dev=
for d in /sys/bus/pci/devices/*; do
	[ "$(cat "$d/vendor")" = 0x${PCI_ID%%:*} ] && [ "$(cat "$d/device")" = 0x${PCI_ID##*:} ] &&
		{ dev=$d; break; }
done
if [ -z "$dev" ]; then
	say "no GC573 card found: the driver loads by itself once the card is present"
	exit 0
fi
bdf=$(basename "$dev")
# before anything that takes the device's lock (driverctl, a bind, on some
# kernels a read of driver_override), which waits for that unbind too
if why=$(gc573_unbind_pending); then
	die "$why: a program holds the card's I2C or sound devices, and the unbind finishes once that program closes them. ${again^} after that; nothing was changed"
fi
if why=$(gc573_dead_check); then
	die "$why. Reboot first, then $again; $NAME $ver is installed in DKMS, and the card was not touched"
fi
drv=
[ -e "$dev/driver" ] && drv=$(basename "$(readlink -f "$dev/driver")")
ovr=$(cat "$dev/driver_override" 2>/dev/null || true)
[ "$ovr" = "(null)" ] && ovr=
# The card's driver after the DKMS install, before this script binds it.
# tools/vms/pkg-test.sh and install-card-test.sh match "no driver bound yet"
# (the DKMS install loaded no gc573) and this line's "card: " prefix
cur=${drv:+bound to $drv}
say "card: $bdf, ${cur:-no driver bound yet}${ovr:+, driver_override: $ovr}"

# The package's own run after one that went down during its probe (a crash
# or a reset; the record is removed whenever a probe ends): dpkg runs the
# package's script again (dpkg --configure -a, as unattended-upgrades does
# after an interrupted dpkg), and it must not probe again. A run by hand is
# the retry
if [ -f "$PROBING" ]; then
	if [ "$frompkg" = 1 ]; then
		[ "$drv" = "$NAME" ] || noload_on "an earlier probe did not end"
		say "an earlier start of $NAME on the card did not end ($(head -c 200 "$PROBING" | tr -cd '[:print:] ')): the system went down or was reset during it. So the package does not start $NAME on the card again, and $NAME does not load by itself. To try again: sudo $self"
		exit 0
	fi
	rm -f "$PROBING"
fi
# the running kernel has no gc573 of this version (no headers): the card
# stays as it is, and the first probe waits for a run of this script
if [ "$nohdr" = 1 ]; then
	[ "$drv" = "$NAME" ] || noload_on "until $NAME has taken the card once"
	say "the card is left alone: the running kernel has no $NAME $ver. Once its headers are installed: sudo $self"
	exit 0
fi

if grep -qi "vfio-pci.ids=[^ ]*$PCI_ID" /proc/cmdline; then
	say "warning: the kernel command line reserves the card for vfio-pci (vfio-pci.ids=...$PCI_ID). Remove $PCI_ID from it in your boot loader configuration (e.g. GRUB_CMDLINE_LINUX in /etc/default/grub, then update-grub) to use the card with $NAME"
fi
if grep -qsi "ids=[^ ]*$PCI_ID" /etc/modprobe.d/*.conf; then
	say "warning: a file in /etc/modprobe.d gives vfio-pci the card ($(grep -lsi "ids=[^ ]*$PCI_ID" /etc/modprobe.d/*.conf | tr '\n' ' ')). Remove $PCI_ID there (and rebuild the initramfs) to use the card with $NAME"
fi

# driverctl keeps a persistent override in /etc/driverctl.d/pci-<device>,
# holding the driver's name (its list-overrides shows the driver bound now)
persistent=
if command -v driverctl > /dev/null && [ -f "/etc/driverctl.d/pci-$bdf" ]; then
	persistent=$(cat "/etc/driverctl.d/pci-$bdf")
fi
# A virtual machine using the card through vfio-pci holds its VFIO group
# or device node open; taking the card from under it would stall it or the
# unbind (gc573_vfio_user: by device number)
user=
if [ "$drv" = vfio-pci ]; then
	user=$(gc573_vfio_user "$dev") ||
		die "could not check whether a virtual machine uses the card: $user. The card was not touched"
fi
vm_busy() {
	[ -n "$user" ] || return 1
	say "the card is in use by a virtual machine through vfio-pci: $user. Shut that virtual machine down (or move the card out of it), then $again; the card was not touched"
}

bound() { if [ -L "$dev/driver" ]; then basename "$(readlink "$dev/driver")"; fi; }

# A load that Secure Boot refused (sbkey=1): the key DKMS signed the module
# with is not enrolled yet. Where that is the shim-signed MOK, its
# enrollment is queued as DKMS queues it when it makes that key (once a
# run, and only while the key is neither enrolled nor queued: mok_enroll)
sbkey=0
# Load the new module. An older copy loaded without the card (a failed
# probe, or the card elsewhere) goes first, so that the new one is what
# takes it
load_module() {
	local out key t
	if [ -d "/sys/module/$NAME" ] && [ "$(bound)" != "$NAME" ]; then
		gc573_unload_wait ||
			say "warning: an older $NAME is loaded and cannot be unloaded; it is the one that takes the card until a reboot"
	fi
	if ! out=$(modprobe "$NAME" 2>&1); then
		say "modprobe $NAME failed: $out"
		if [ "$sb" = on ]; then
			key=
			for k in /var/lib/shim-signed/mok/MOK.der /var/lib/dkms/mok.pub; do [ -f "$k" ] && { key=$k; break; }; done
			case $out in
			*"Key was rejected"* | *"Required key not available"*) sbkey=1 ;;
			esac
			# mokutil --test-key exits 1 for a key in the enrollment request
			if [ "$sbkey" = 1 ] && [ "$shim_mok" = 1 ] && [ "$key" = "$MOK_DER" ]; then
				mok_enroll "$MOK_DER"
			fi
			t=$(mokutil --test-key "$key" 2>/dev/null || :)
			case $t in
			*"enrollment request"*)
				say "Secure Boot is on, and the kernel loads only modules signed with a key it trusts. DKMS signed $NAME with this computer's own key ($key), and its enrollment is queued. Reboot: the blue MOK manager screen asks for it (Enroll MOK, Continue, Yes, then the password set for it). Then: sudo $self" ;;
			*)
				say "Secure Boot is on, and the kernel loads only modules signed with an enrolled key. Enroll the key DKMS signs with: sudo mokutil --import ${key:-<the DKMS signing key>}, reboot, and confirm the key in the blue MOK manager screen$([ -z "$pkg" ] || echo ". Then: sudo $self")" ;;
			esac
		fi
		return 1
	fi
}

# The probe made with the no-autoload entry in place, recorded on disk
# while it runs (see the top): probe_start before the load, probe_end once
# it has ended, either way
probe_start() {
	mkdir -p "$STATE_DIR"
	printf '%s %s pid %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')" "$NAME $ver" "$$" > "$PROBING"
	durable "$PROBING"
}
probe_end() { rm -f "$PROBING"; }

# Wait for gc573 on the card and its nodes (udev and the driver need a
# moment), then name them
card_up() {
	local v a f
	for _ in $(seq 50); do
		v= a=
		for f in "$dev"/video4linux/*; do [ -e "$f" ] && { v=${f##*/}; break; }; done
		for f in "$dev"/sound/card[0-9]*/id; do [ -r "$f" ] && { a=$(cat "$f" 2>/dev/null) || a=; break; }; done
		[ -e "/sys/bus/pci/drivers/$NAME/$bdf" ] && [ -n "$v" ] && [ -n "$a" ] && break
		sleep 0.1
	done
	[ -e "/sys/bus/pci/drivers/$NAME/$bdf" ] || return 1
	say "the card is up: video /dev/${v:-?}, ALSA card ${a:-?}"
}

record() {
	mkdir -p "$STATE_DIR"
	printf 'bind %s %s %s\n' "$1" "$bdf" "$persistent" > "$STATE"
	durable "$STATE"
}

# After a load that did not take the card: gc573 left it as it is until
# reboot (gc573_dead_check). An update from an older gc573 meets this once:
# every version before this one turned the card's bus mastering off when
# it let go of the card, and this one cannot tell that from a cut under
# running DMA. Says so and what to do; status 1 if the card is not dead
refused() {
	local why
	why=$(gc573_dead_check listed) || return 1
	say "$why."
	say "That happens once after an update from an older $NAME, which turned the card's bus mastering off when it let go of the card, and after a kexec or a write to the card's sysfs enable file. A reboot resets the card: reboot, then $again, and $NAME takes the card"
}

if [ -n "$persistent" ] && [ "$persistent" != "$NAME" ]; then
	say ""
	say "A persistent driverctl override gives the card ($bdf) to $persistent."
	say "This is how the card is passed to a virtual machine (VFIO)."
	if [ -z "$mode" ] && [ "$tty" = 1 ]; then
		say "  1) $NAME takes the card for this boot only. The override stays saved,"
		say "     and a reboot gives the card back to $persistent."
		say "  2) $NAME takes the card for good: the override is removed."
		say "  3) Leave the card alone for now."
		read -r -p "Choose 1, 2 or 3 [1]: " ans || ans=3
		case $ans in
		""|1) mode=this-boot ;;
		2) mode=permanent ;;
		*) mode=no-bind ;;
		esac
	elif [ -z "$mode" ] && [ "$frompkg" = 1 ]; then
		say "(the package leaves a card that a driverctl override keeps for another driver alone)"
		mode=no-bind
	elif [ -z "$mode" ]; then
		say "(no terminal, and none of --this-boot, --permanent or --no-bind given: the card is left alone)"
		mode=no-bind
	fi
	case $mode in
	no-bind)
		noload_on "a driverctl override keeps the card for $persistent"
		if [ "$drv" = "$NAME" ]; then
			say "the $NAME that has the card for this boot keeps it until a reboot; then it goes back to $persistent. $NAME is installed, and does not load by itself while the override is saved. To use the card with $NAME:"
		else
			say "the card stays with $persistent. $NAME is installed, and does not load by itself while the override is saved. To use the card with $NAME:"
		fi
		say "  for this boot (a reboot undoes it): sudo $self --this-boot"
		say "  for good: sudo $self --permanent"
		exit 0
		;;
	this-boot)
		! vm_busy || exit 1
		noload_on "a driverctl override keeps the card for $persistent"
		record this-boot
		# an older gc573 with the card already (an earlier --this-boot):
		# it lets go of the card (a sound server by itself; another program
		# only with --yes) and the new one takes over
		if [ "$drv" = "$NAME" ]; then
			rc=0
			gc573_release "$yes" || rc=$?
			case $rc in
			0) ;;
			3)
				say "run this again once the unbind has finished, or reboot (the card goes back to $persistent) and run this again"
				exit 1 ;;
			4) exit 1 ;;
			*)
				say "the older $NAME keeps the card. Run this again once the card is free, or reboot (the card goes back to $persistent) and run this again"
				exit 1 ;;
			esac
		fi
		probe_start
		if ! load_module; then
			probe_end
			exit 1
		fi
		# --nosave: driver_override for this boot; the saved override is
		# untouched. Judged by the result, not driverctl's exit status
		driverctl --nosave set-override "$bdf" "$NAME" > /dev/null 2>&1 || true
		if ! card_up; then
			probe_end
			refused ||
				say "warning: $NAME did not take the card; see: sudo dmesg | grep $NAME. A reboot gives the card back to $persistent"
			exit 1
		fi
		probe_end
		say "$NAME has the card for this boot. A reboot gives it back to $persistent: the override stays saved."
		say "To switch for good: sudo $self --permanent. ${undo^} gives the card back at once."
		exit 0
		;;
	permanent)
		! vm_busy || exit 1
		if [ "$yes" != 1 ]; then
			say "$NAME will then take the card at every boot. If it ever hangs the system while starting, boot once with module_blacklist=$NAME on the kernel command line (in GRUB: press e and add it to the line that starts with linux), then: $undo_cmd."
			read -r -p "Remove the override for good? [y/N] " ans || ans=n
			case $ans in
			y|Y|yes|YES) ;;
			*)
				noload_on "a driverctl override keeps the card for $persistent"
				say "nothing changed: the card stays with $persistent (sudo $self --this-boot to try $NAME until the next reboot)"
				exit 0 ;;
			esac
		fi
		# recorded first: a crash at the first probe must not lose the
		# override for uninstall.sh. Autoload stays off until that probe
		# has worked
		record permanent
		noload_on "until $NAME has taken the card once"
		# --noprobe: without it driverctl stops with an error, before it
		# deletes the persistent override, when no driver takes the card at
		# once (gc573 binds below)
		driverctl --noprobe unset-override "$bdf" > /dev/null 2>&1 || true
		ovr=$(cat "$dev/driver_override" 2>/dev/null || true)
		[ "$ovr" = "(null)" ] && ovr=
		if [ -f "/etc/driverctl.d/pci-$bdf" ] || [ -n "$ovr" ]; then
			die "driverctl unset-override $bdf failed; the override may still be in place (driverctl list-persisted)"
		fi
		say "override removed. To give the card back to $persistent (and virtual machines): sudo driverctl set-override $bdf $persistent"
		if [ -n "$pkg" ]; then
			say "${undo^} puts it back."
		else
			say "uninstall.sh offers to put it back."
		fi
		drv=$(bound)
		;;
	esac
elif [ -n "$ovr" ] && [ "$ovr" != "$NAME" ]; then
	say "warning: the card's driver_override is '$ovr' (set by hand or a script, not by driverctl): $NAME cannot bind until it is cleared: echo > $dev/driver_override as root, or reboot"
	exit 0
elif [ "$mode" = no-bind ]; then
	if [ "$drv" = "$NAME" ]; then
		say "the card is left alone (--no-bind): the $NAME that has it keeps it; the new one takes it at the next boot, or when this runs again without --no-bind"
	else
		# not at boot either: the first probe is install.sh's, with the
		# no-autoload entry in place
		noload_on "--no-bind: until install.sh lets it take the card once"
		say "the card is left alone (--no-bind), now and at boot: $NAME does not load by itself until it has taken the card once. To let it take the card: sudo $self"
	fi
	exit 0
elif [ -n "$mode" ]; then
	say "note: no driverctl override holds the card, so --$mode changes nothing: installing as usual"
fi

# bind: no override (any more). An older gc573 with the card lets go of
# it (a sound server by itself; another program only with --yes) and is
# reloaded
if [ "$drv" = "$NAME" ]; then
	rc=0
	gc573_release "$yes" || rc=$?
	case $rc in
	0) say "reloading $NAME" ;;
	3)
		say "once the unbind has finished, $again: then the new $NAME takes the card. A reboot gives it the card too"
		exit 1 ;;
	4)
		# the older gc573 had the card at boot: the new one takes it at the next
		noload_off
		exit 1 ;;
	*)
		say "the older $NAME keeps the card: the new one takes over after a reboot, or once the card is free and you $again"
		noload_off
		exit 1 ;;
	esac
elif [ -n "$drv" ]; then
	say "warning: the card is bound to $drv, not $NAME. Unbind it (echo $bdf > /sys/bus/pci/drivers/$drv/unbind as root) or remove that driver, then: sudo modprobe $NAME"
	exit 0
fi
# the first probe on this system with autoload off: if it brings the
# system down, the next boot does not try again
noload_on "until $NAME has taken the card once"
probe_start
up=1
{ load_module && card_up; } || up=0
probe_end
if [ "$up" = 0 ]; then
	# Secure Boot: the package's install is done, the card waits for the
	# key (the note is above)
	[ "$sbkey" = 1 ] && [ "$frompkg" = 1 ] && exit 0
	refused && exit 1
	[ -d "/sys/module/$NAME" ] && say "warning: $NAME loaded but did not bind $bdf; see: sudo dmesg | grep $NAME"
	say "$NAME does not load by itself until it has taken the card once: $again after fixing that ($NOLOAD)"
	exit 1
fi
noload_off
say "$NAME loads by itself from now on whenever the card is present"
