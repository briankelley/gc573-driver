# SPDX-License-Identifier: GPL-2.0
# Sourced by tools/install.sh and tools/uninstall.sh (bash, as root): take
# the card away from a loaded gc573 so that gc573 can be unloaded, and the
# checks before anything touches the card.
#
# On a desktop the sound server keeps the card's ALSA control node open for
# as long as it manages the card (WirePlumber for PipeWire, also
# pipewire-media-session, and PulseAudio), so "modprobe -r gc573" fails
# whenever gc573 has the card. Once the device is unbound from gc573, its
# nodes go away and the sound server lets go of them, about 0.2 s later;
# then gc573 unloads. Anything else holding one of the card's nodes (OBS, a
# capture) would lose the card: then the scripts name it and leave the
# card alone, unless --yes. So does a sound server while it holds one of
# the card's PCM nodes: a stream runs through it then (OBS's PipeWire
# source, pw-record), and it closes an idle node's PCM by itself.
# A holder of the card's ALSA or I2C (i2c-dev) nodes other than a sound
# server is never overridden, not even with --yes: an unbind would wait,
# uninterruptibly, until it closes them (the I2C core always waits for
# i2c-dev users; a gc573 older than this script waits for ALSA files too).
# gc573 has i2c-dev nodes only with its i2c_bus1 or i2c_bus02 parameter.
#
# A system sound service, alsa-state.service (alsa-utils; it runs where
# /etc/alsa/state-daemon.conf exists, as on AlmaLinux 9), keeps every card's
# ALSA control node open from the moment the card appears ("alsactl ...
# rdaemon" or "daemon": udev's alsa-restore rule has it rescan), to store
# the mixer state as it changes. While it has the node open, gc573 cannot
# be unloaded, and the unbind of a gc573 older than this script waits for
# it. So the scripts stop the service before they take the card (its
# ExecStop stores the state and quits) and start it again afterwards,
# whatever came of it, from an EXIT trap too if the script ends in
# between. Only while the service's main process (systemd's MainPID, which
# only root can make a process, running alsactl) holds the card, and only
# the card's control nodes: with any other node of the card open it is a
# holder like any other program. Never a kill of alsactl: the service's
# own stop.
#
# The unbind itself is bounded: if it has not finished after 10 s (a
# program opened a node after the check, or holds one that no /proc fd
# shows: in flight in a unix socket), the scripts say so and stop. Its
# writer is recorded in GC573_UNBIND_PID. While that writer runs, or while
# the card has no driver but still has a driver's devices or interrupt
# vectors (an unbind still waits), the scripts refuse before they touch
# the card: whatever takes the device's lock (driverctl, a bind, on some
# kernels a read of driver_override) would wait for that unbind too.
#
# What /proc gives about other processes is theirs to choose (a comm, a
# file name, the path a node was opened by): a holder is found by the
# device number of each open file (stat -L of /proc/PID/fd/N, the file
# itself) against the card's nodes' sysfs dev files, never by a name or a
# path; a sound server by the executable it runs; and every name is printed
# with non-printable characters removed. The file type is stat's raw mode
# (%f), not its name (%F), which a language catalog translates: under
# another language no file would be a holder. An O_PATH descriptor is no
# holder: it holds nothing open (it needs no permission on the node, so
# any user could otherwise block the scripts, and an unbind does not wait
# for it). The scan stats every open file, and a file on a network mount
# whose server has gone can stall that: it gets GC573_SCAN_TIMEOUT seconds
# (a whole number from 1 to 600), and a scan that does not finish, or that
# fails in any other way, makes the scripts refuse (final review F5).
#
# A card the driver keeps until reboot, because it could not confirm that
# the card's DMA stopped (gc573_dead_check), is left alone until then: an
# unbind, a bind or an override (driverctl, a vfio-pci override put back)
# can each end with its bus mastering turned off under running DMA, which
# can hang the computer.
#
# Uses NAME and say() from the script that sources it.

GC573_PCI_ID=${GC573_PCI_ID:-1461:0054}
GC573_UNBIND_PID=${GC573_UNBIND_PID:-/run/gc573-unbind.pid}
GC573_SYSFS=${GC573_SYSFS:-/sys}
GC573_VFIO_CLASS=${GC573_VFIO_CLASS:-$GC573_SYSFS/class/vfio}
GC573_SCAN_TIMEOUT=${GC573_SCAN_TIMEOUT:-20}
# the driver_override the driver gives a dead card (src/compat.h)
GC573_NO_DRIVER=gc573-dead-card
# the system sound service (above): 1 while gc573_release has it stopped,
# and the EXIT trap from before that
GC573_STATE_UNIT=alsa-state.service
GC573_STATE_STOPPED=0
GC573_STATE_PREV=
# How the messages say to try again, and the --yes hint: the caller may set
# them after sourcing this (a package's maintainer scripts take no --yes)
GC573_AGAIN="run this again"
GC573_YES_HINT=", or run this with --yes, and it loses the card"

# The card's PCI devices (GC573_PCI_ID), one sysfs dir per line
gc573_cards() {
	local d
	for d in "$GC573_SYSFS"/bus/pci/devices/*; do
		[ "$(cat "$d/vendor" 2>/dev/null)" = "0x${GC573_PCI_ID%%:*}" ] &&
			[ "$(cat "$d/device" 2>/dev/null)" = "0x${GC573_PCI_ID##*:}" ] &&
			printf '%s\n' "$d"
	done
	return 0
}

# A card the driver keeps until reboot (gc573_card_dead() in
# src/gc573_core.c): it could not confirm that the card's DMA stopped, or
# its probe found bus mastering turned off after a bring-up, which it
# cannot tell from a cut under running DMA (gc573_entry_dead()). gc573
# lists such a card in its dead_cards parameter; on kernels without the
# PCI core's match_driver its driver_override also names no driver
# (GC573_NO_DRIVER), which outlasts the module. Prints why; status 0 when
# there is one. $1 = listed: dead_cards alone, since on some kernels a read
# of driver_override waits for an unbind that has not finished (check
# gc573_unbind_pending first)
gc573_dead_check() {
	local l d o why
	why="$NAME could not confirm that the card's DMA stopped, or found its bus mastering turned off after a bring-up (after a kexec, a write to the card's sysfs enable file, or an older $NAME letting go of the card; sudo dmesg | grep $NAME says which)"
	l=$(cat "$GC573_SYSFS/module/$NAME/parameters/dead_cards" 2>/dev/null) || l=
	l=$(printf '%s\n' "$l" | awk 'NF { printf "%s%s", (n++ ? ", " : ""), $1 }')
	if [ -n "$l" ]; then
		printf '%s: left as it is until reboot (dead_cards): %s' "$l" "$why"
		return 0
	fi
	[ "${1:-}" != listed ] || return 1
	while read -r d; do
		[ -n "$d" ] || continue
		o=$(cat "$d/driver_override" 2>/dev/null) || o=
		if [ "$o" = "$GC573_NO_DRIVER" ]; then
			printf '%s: left as it is until reboot (its driver_override is %s): %s' \
				"$(basename "$d")" "$o" "$why"
			return 0
		fi
	done < <(gc573_cards)
	return 1
}

# A sysfs dev file's "MAJOR:MINOR" (decimal), as stat's %t:%T prints a
# device number (hex); status 1 for anything else. $1: the dev file's text
gc573_hexdev() {
	case $1 in
	*[!0-9:]* | :* | *: | *:*:*) return 1 ;;
	*:*) printf '%x:%x\n' "$((10#${1%%:*}))" "$((10#${1##*:}))" ;;
	*) return 1 ;;
	esac
}

# The card's device nodes while a driver has it, "RDEV NODE" per node
# (RDEV as gc573_hexdev prints it): its video and media nodes, its ALSA
# card's nodes and its I2C buses' i2c-dev nodes, from sysfs. $1: the PCI
# device's sysfs dir
gc573_card_nodes() {
	local d r n
	for d in "$1"/video4linux/*/dev "$1"/media[0-9]*/dev \
		 "$1"/i2c-*/i2c-dev/i2c-*/dev "$1"/sound/card[0-9]*/*/dev; do
		[ -r "$d" ] || continue
		r=$(gc573_hexdev "$(cat "$d" 2>/dev/null)") || continue
		n=${d%/dev}
		n=${n##*/}
		case $d in
		*/sound/*) n=snd/$n ;;
		esac
		printf '%s /dev/%s\n' "$r" "$n"
	done
	return 0
}

# An O_PATH file descriptor (O_PATH, 010000000, in the flags of
# /proc/PID/fdinfo/N): it names a file but holds nothing open. Status 1
# when it is not one, or when that cannot be read (then it counts as a
# holder). $1: pid, $2: fd
gc573_fd_opath() {
	local fl
	fl=$(awk '$1 == "flags:" { print $2; exit }' "/proc/$1/fdinfo/$2" 2>/dev/null) || return 1
	case $fl in
	'' | *[!0-7]*) return 1 ;;
	esac
	(((8#$fl & 8#10000000) != 0))
}

# GC573_SCAN_TIMEOUT is a whole number of seconds from 1 to 600. Read at
# each scan, not only when this file is sourced: anything else (timeout's
# 0 is no limit at all, and bash reads 010 as octal) makes every scan fail
gc573_scan_timeout_ok() {
	case $GC573_SCAN_TIMEOUT in
	'' | *[!0-9]* | 0* | ????*) return 1 ;;
	esac
	((GC573_SCAN_TIMEOUT <= 600))
}

# The message for a scan of open files that did not finish or failed
gc573_scan_failed() {
	local v
	if ! gc573_scan_timeout_ok; then
		v=$(printf '%s' "$GC573_SCAN_TIMEOUT" | LC_ALL=C tr -cd '[:print:]' | cut -c1-40)
		printf "GC573_SCAN_TIMEOUT is '%s', not a whole number of seconds from 1 to 600, so no scan of open files was made" \
			"$v"
		return 0
	fi
	printf 'the scan of open files did not finish within %s s, or failed (a file on a network mount that does not answer?)' \
		"$GC573_SCAN_TIMEOUT"
}

# "PID RDEV" for every open character device file, in any process, whose
# device number is one of the RDEVs given (gc573_hexdev's form), sorted;
# O_PATH descriptors are left out. stat -L of /proc/PID/fd/N describes the
# open file itself, whatever path it was opened by; its raw mode (%f, hex)
# is a character device's when the file type bits read 2 (S_IFCHR,
# 0020000). Status 0 only for a scan that finished: timeout and xargs exit
# 0, or 123 (some stats failed: processes come and go meanwhile, and a file
# that went is no holder), and it saw an open file (this shell's, at
# least). Status 2, and nothing printed, for anything else (final review
# F5): GC573_SCAN_TIMEOUT not valid (gc573_scan_timeout_ok), the stats not
# done within it (124, 137: timeout kills them, its process group), or
# timeout or xargs failing on their own (125, 126, 127, ...).
gc573_fd_holders() {
	local want=" $* " out p f r
	gc573_scan_timeout_ok || return 2
	out=$(find /proc/[0-9]*/fd -mindepth 1 -maxdepth 1 -type l -print0 2>/dev/null |
		{
			LC_ALL=C timeout -k 2 "$GC573_SCAN_TIMEOUT" xargs -0 -r stat -L -c '%f|%t:%T|%n' 2>/dev/null
			echo "gc573-scan-status $?"
		}) || :
	case ${out##*gc573-scan-status } in
	0 | 123) ;;
	*) return 2 ;;
	esac
	[ -n "${out%gc573-scan-status *}" ] || return 2
	awk -F'|' -v want="$want" '
		$1 ~ /^2[0-9a-f][0-9a-f][0-9a-f]$/ && index(want, " " $2 " ") {
			n = $3
			sub(/^\/proc\//, "", n)
			p = n
			sub(/\/.*/, "", p)
			f = n
			sub(/^[0-9]+\/fd\//, "", f)
			if (p ~ /^[0-9]+$/ && f ~ /^[0-9]+$/)
				print p, f, $2
		}' <<< "${out%gc573-scan-status *}" |
		while read -r p f r; do
			gc573_fd_opath "$p" "$f" || printf '%s %s\n' "$p" "$r"
		done | sort -u -k1,1n -k2,2
	return 0
}

# A process's name for messages: its comm, printable characters only
gc573_comm() {
	local c
	c=$(LC_ALL=C tr -cd '[:print:]' 2>/dev/null < "/proc/$1/comm" | head -c 32) || true
	printf '%s' "${c:-?}"
}

# A sound server's own process, by the executable it runs, which only root
# can put there (a comm is the process's to set): PipeWire (pipewire,
# pipewire-pulse, wireplumber, pipewire-media-session) or PulseAudio. The
# file that runs must be that executable (device and inode), not another
# one mounted over its path in a mount namespace of the process's own.
# Prints which. $1: pid
gc573_sound_server() {
	local e i
	e=$(readlink "/proc/$1/exe" 2>/dev/null) || return 1
	case $e in
	/usr/bin/* | /bin/*) ;;
	*) return 1 ;;
	esac
	i=$(stat -L -c %d:%i "/proc/$1/exe" 2>/dev/null) || return 1
	[ -n "$i" ] && [ "$i" = "$(stat -L -c %d:%i "$e" 2>/dev/null)" ] || return 1
	case ${e##*/} in
	pipewire | pipewire-pulse | wireplumber | pipewire-media-session) echo PipeWire ;;
	pulseaudio) echo PulseAudio ;;
	*) return 1 ;;
	esac
}

# The system sound service's process (see the top): the pid of
# alsa-state.service's main process when it runs alsactl, by systemd's
# MainPID, which only root can make a process; nothing when there is none
# (no such unit, not running, no systemd)
gc573_state_pid() {
	local m e
	command -v systemctl > /dev/null 2>&1 || return 0
	m=$(systemctl show -p MainPID --value "$GC573_STATE_UNIT" 2>/dev/null) || return 0
	case $m in
	'' | 0 | *[!0-9]*) return 0 ;;
	esac
	e=$(readlink "/proc/$m/exe" 2>/dev/null) || return 0
	[ "${e##*/}" != alsactl ] || printf '%s\n' "$m"
	return 0
}

# "pid node comm" for each node in $1 (gc573_card_nodes output) a process
# holds open, sorted by pid. Status 2 when the scan did not finish
gc573_holders_of() {
	local p r h
	[ -n "$1" ] || return 0
	# shellcheck disable=SC2046
	h=$(gc573_fd_holders $(awk '{ print $1 }' <<< "$1")) || return 2
	while read -r p r; do
		[ -n "$p" ] || continue
		printf '%s %s %s\n' "$p" "$(awk -v r="$r" '$1 == r { print $2; exit }' <<< "$1")" \
			"$(gc573_comm "$p")"
	done <<< "$h" | sort -u -k1,1n -k2,2
	return 0
}

# "pid node comm" for each of the card's nodes a process holds open,
# sorted by pid; status 2 when the scan did not finish. $1: the PCI
# device's sysfs dir
gc573_holders() {
	gc573_holders_of "$(gc573_card_nodes "$1")"
}

# "pid comm", one line per process; $1: gc573_holders output
gc573_procs() {
	local p f c
	while read -r p f c; do
		[ -n "$p" ] && printf '%s %s\n' "$p" "$c"
	done <<< "$1" | sort -u -k1,1n
	return 0
}

# The holders that would lose the card, "pid name", one per process: every
# process but a sound server's own, and a sound server's too while it
# holds a PCM node (a stream); the system sound service's only with a node
# other than a control node open. $1: gc573_holders output
gc573_others() {
	local p f c s sp
	sp=$(gc573_state_pid)
	while read -r p f c; do
		[ -n "$p" ] || continue
		if s=$(gc573_sound_server "$p"); then
			case $f in
			/dev/snd/pcmC*) printf '%s %s\n' "$p" "$s, streaming the card's audio" ;;
			esac
		elif [ "$p" = "$sp" ]; then
			case $f in
			/dev/snd/controlC*) ;;
			*) printf '%s %s\n' "$p" "$c" ;;
			esac
		else
			printf '%s %s\n' "$p" "$c"
		fi
	done <<< "$1" | sort -u -k1,1n
	return 0
}

# The holders an unbind would wait for, "pid name": every process but a
# sound server's own that holds an ALSA or i2c-dev node of the card (a
# sound server closes its ALSA nodes when the card goes), and the system
# sound service's only for a node other than a control node (gc573_release
# stops the service first). $1: gc573_holders output
gc573_blockers() {
	local p f c sp
	sp=$(gc573_state_pid)
	while read -r p f c; do
		[ -n "$p" ] || continue
		case $f in
		/dev/i2c-*) printf '%s %s\n' "$p" "$c" ;;
		/dev/snd/controlC*)
			gc573_sound_server "$p" > /dev/null || [ "$p" = "$sp" ] ||
				printf '%s %s\n' "$p" "$c" ;;
		/dev/snd/*) gc573_sound_server "$p" > /dev/null || printf '%s %s\n' "$p" "$c" ;;
		esac
	done <<< "$1" | sort -u -k1,1n
	return 0
}

# The system sound service among the holders, "pid name": alsa-state's
# alsactl while it holds the card's control nodes and nothing else of the
# card (gc573_release stops it and starts it again); nothing otherwise.
# $1: gc573_holders output
gc573_services() {
	local sp
	sp=$(gc573_state_pid)
	[ -n "$sp" ] || return 0
	awk -v p="$sp" -v n="alsactl of $GC573_STATE_UNIT" '
		$1 == p { k++; if ($2 !~ /^\/dev\/snd\/controlC/) o++ }
		END { if (k && !o) print p, n }' <<< "$1"
}

# "name (pid P), ..." for messages; $1: "pid name" lines
gc573_names() {
	awk 'NF { p = $1; sub(/^[^ ]+ /, ""); printf "%s%s (pid %s)", (n++ ? ", " : ""), $0, p }' <<< "$1"
}

# A process that uses the card through VFIO, found by device number: it
# holds the card's VFIO group node (/dev/vfio/N) or its VFIO device node
# (iommufd: /dev/vfio/devices/vfioN) open. Prints "process PID (comm)",
# with the virtual machine's name if its command line has one, for the
# first such process; nothing if none. Status 2, with gc573_scan_failed's
# message printed, when the scan did not finish; otherwise 0: processes
# come and go meanwhile. $1: the PCI device's sysfs dir
gc573_vfio_user() {
	local d r want="" p vm
	if [ -e "$1/iommu_group" ]; then
		d=$GC573_VFIO_CLASS/$(basename "$(readlink -f "$1/iommu_group")")/dev
		r=$(gc573_hexdev "$(cat "$d" 2>/dev/null)") && want="$want $r"
	fi
	for d in "$1"/vfio-dev/vfio*/dev; do
		r=$(gc573_hexdev "$(cat "$d" 2>/dev/null)") && want="$want $r"
	done
	[ -n "$want" ] || return 0
	# shellcheck disable=SC2086
	if ! p=$(gc573_fd_holders $want); then
		gc573_scan_failed
		return 2
	fi
	p=$(awk 'NR == 1 { print $1 }' <<< "$p")
	[ -n "$p" ] || return 0
	vm=$(tr '\0' ' ' 2>/dev/null < "/proc/$p/cmdline" | LC_ALL=C tr -cd '[:print:]' |
		grep -o 'guest=[^, ]*' | head -1) || true
	printf 'process %s (%s)%s\n' "$p" "$(gc573_comm "$p")" "${vm:+, virtual machine ${vm#guest=}}"
	return 0
}

# A process's start time (/proc/PID/stat field 22), which tells it from a
# later process with the same pid; nothing if there is no such process
gc573_starttime() {
	local s
	s=$(cat "/proc/$1/stat" 2>/dev/null) || return 0
	s=${s##*) }
	# shellcheck disable=SC2086
	set -- $s
	printf '%s\n' "${20:-}"
}

# An unbind of a card that has not finished: the writer gc573_unbind()
# recorded still runs, or a card has no driver but still has a driver's
# devices, MSI vectors or interrupt handler (an unbind that waits in the
# I2C core for an i2c-dev holder has only the vectors and the handler
# left). Prints why; status 0 when one is pending.
gc573_unbind_pending() {
	local pid start b d f irq
	if read -r pid start b 2>/dev/null < "$GC573_UNBIND_PID"; then
		if [ -n "$start" ] && [ "$(gc573_starttime "$pid")" = "$start" ]; then
			printf 'the unbind of %s that an earlier run started (pid %s) has not finished\n' \
				"$b" "$pid"
			return 0
		fi
		rm -f "$GC573_UNBIND_PID"
	fi
	while read -r d; do
		{ [ -n "$d" ] && [ ! -e "$d/driver" ]; } || continue
		for f in "$d"/i2c-* "$d"/sound/card[0-9]* "$d"/video4linux/* "$d"/msi_irqs/*; do
			if [ -e "$f" ]; then
				printf '%s has no driver but still has %s: an unbind has not finished\n' \
					"$(basename "$d")" "${f#"$d"/}"
				return 0
			fi
		done
		irq=$(cat "$d/irq" 2>/dev/null) || irq=
		if [ -n "$irq" ] && [ "$irq" != 0 ] &&
		   awk -v i="$irq:" -v n="$NAME" '$1 == i { for (k = 2; k <= NF; k++) if ($k == n) f = 1 } END { exit !f }' /proc/interrupts; then
			printf '%s has no driver but %s still has its interrupt: an unbind has not finished\n' \
				"$(basename "$d")" "$NAME"
			return 0
		fi
	done < <(gc573_cards)
	return 1
}

# gc573 unloaded once nothing holds it any more: up to 5 s for its users
# (PipeWire, after an unbind) to let go. rmmod when modprobe cannot: once
# an uninstall that could not unload gc573 has removed its files,
# "modprobe -r" fails with "Module gc573 not found" (kmod 31), even
# though nothing holds it
gc573_unload_wait() {
	local i
	grep -q "^$NAME " /proc/modules || return 0
	for i in $(seq 50); do
		[ "$(cat "/sys/module/$NAME/refcnt" 2>/dev/null || echo 0)" = 0 ] && break
		sleep 0.1
	done
	modprobe -r "$NAME" 2>/dev/null || rmmod "$NAME" 2>/dev/null
}

# Unbind one device, bounded: 0 when it finished within 10 s. Otherwise
# it goes on in the background until the holders close their nodes, on
# none of the caller's files (a pipe or an ssh session reading the
# script's output would wait for it too), with its pid and start time in
# GC573_UNBIND_PID. $1: the device
gc573_unbind() {
	local u i
	( echo "$1" > "$GC573_SYSFS/bus/pci/drivers/$NAME/unbind" ) < /dev/null > /dev/null 2>&1 &
	u=$!
	printf '%s %s %s\n' "$u" "$(gc573_starttime "$u")" "$1" > "$GC573_UNBIND_PID" 2>/dev/null || true
	for i in $(seq 100); do
		if ! kill -0 "$u" 2>/dev/null; then
			rm -f "$GC573_UNBIND_PID"
			wait "$u"
			return
		fi
		sleep 0.1
	done
	return 3
}

# Take every card gc573 has away from it, and unload it. Refuses (status 1,
# nothing changed) when anything but a sound server holds a node of a card
# and $1 is not 1 (--yes), always when such a holder has an ALSA or
# i2c-dev node open (an unbind would wait for it), and when the scan for
# holders did not finish (gc573_fd_holders). The system sound service
# (see the top) is stopped before the unbinds, and its stop failing, or
# its alsactl still running after it, refuses too. Status 2: the cards
# were unbound but gc573 could not be unloaded within 5 s (a holder did
# not let go); then the cards are bound to gc573 again, so that they stay
# usable. Status 3: an unbind did not finish within 10 s (it goes on,
# nothing else is done), or one from an earlier run is still pending.
# Status 4: the DMA stop of an unbind's teardown failed, and the card is
# dead until reboot (gc573_dead_check): nothing else is done, no rebind
# either. Whatever the status, a service stopped here is started again.
gc573_release() {
	local rc=0
	gc573_release_cards "$1" || rc=$?
	gc573_state_start
	return "$rc"
}

# The system sound service stopped for the release (status 0), with
# gc573_state_start as an EXIT trap until gc573_release starts it again.
# Status 1 when its stop fails or its alsactl still runs after it: the
# card is to be left alone. $1: gc573_services output
gc573_state_stop() {
	local p st
	p=$(awk 'NF { print $1; exit }' <<< "$1")
	st=$(gc573_starttime "$p")
	say "stopping $GC573_STATE_UNIT, which has the card's control node open (alsactl, pid $p): it stores the mixer state and quits, and starts again once the card has been taken"
	gc573_state_trap
	GC573_STATE_STOPPED=1
	if ! systemctl stop "$GC573_STATE_UNIT" > /dev/null 2>&1; then
		say "could not stop $GC573_STATE_UNIT (systemctl stop failed), so the card is left alone. Nothing else was changed"
		return 1
	fi
	if gc573_alive "$p" "$st"; then
		say "$GC573_STATE_UNIT's alsactl (pid $p) still runs after the service stopped, so the card is left alone. Nothing else was changed"
		return 1
	fi
	return 0
}

# A process that still runs: there with the start time $2 (gc573_starttime)
# and not a zombie, whose files are closed. $1: pid
gc573_alive() {
	local s want=$2
	[ -n "$want" ] || return 1
	s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
	s=${s##*) }
	# shellcheck disable=SC2086
	set -- $s
	[ "${20:-}" = "$want" ] && [ "$1" != Z ] && [ "$1" != X ]
}

# The system sound service started again if gc573_release stopped it,
# whatever came of the release; then the EXIT trap as it was before (not
# from the trap itself: $1 trap)
gc573_state_start() {
	[ "$GC573_STATE_STOPPED" = 1 ] || return 0
	GC573_STATE_STOPPED=0
	if systemctl start "$GC573_STATE_UNIT" > /dev/null 2>&1; then
		say "started $GC573_STATE_UNIT again"
	else
		say "warning: could not start $GC573_STATE_UNIT again: sudo systemctl start $GC573_STATE_UNIT"
	fi
	[ "${1:-}" != trap ] || return 0
	if [ -n "$GC573_STATE_PREV" ]; then
		eval "$GC573_STATE_PREV"
	else
		trap - EXIT
	fi
	GC573_STATE_PREV=
}

# gc573_state_start as the EXIT trap, before the caller's own EXIT trap if
# it has one (trap -p prints "trap -- 'COMMAND' EXIT")
gc573_state_trap() {
	GC573_STATE_PREV=$(trap -p EXIT)
	if [ -n "$GC573_STATE_PREV" ]; then
		eval "set -- $GC573_STATE_PREV"
		# shellcheck disable=SC2064
		trap "gc573_state_start trap; ${3:-}" EXIT
	else
		trap 'gc573_state_start trap' EXIT
	fi
}

gc573_release_cards() {
	local yes=$1 d h o b n s why all="" others="" blockers="" bdfs="" hint="" nodes="" svc=""
	# before anything that takes a device's lock, which waits for that unbind
	if why=$(gc573_unbind_pending); then
		say "$why: a program holds the card; it finishes once that program closes it. Nothing was changed"
		return 3
	fi
	for d in "$GC573_SYSFS"/bus/pci/drivers/"$NAME"/0000:*; do
		[ -e "$d" ] || continue
		d=$(readlink -f "$d")
		bdfs="$bdfs $(basename "$d")"
		n=$(gc573_card_nodes "$d")
		nodes="$nodes$n"$'\n'
		if ! h=$(gc573_holders_of "$n"); then
			say "could not check which programs have the card open: $(gc573_scan_failed). The card is left alone; nothing was changed"
			return 1
		fi
		all="$all$h"$'\n'
		o=$(gc573_others "$h")
		[ -z "$o" ] || others="$others$o"$'\n'
		b=$(gc573_blockers "$h")
		[ -z "$b" ] || blockers="$blockers$b"$'\n'
		s=$(gc573_services "$h")
		[ -z "$s" ] || svc="$svc$s"$'\n'
	done
	if [ -n "${blockers//$'\n'/}" ]; then
		say "the card's audio or I2C nodes are open in $(gc573_names "$blockers"): an unbind would wait until they close them, so the card is left alone (--yes too). Close them and $GC573_AGAIN"
		return 1
	fi
	if [ -n "${others//$'\n'/}" ]; then
		if [ "$yes" != 1 ]; then
			case $others in
			*"PipeWire, streaming"* | *"PulseAudio, streaming"*)
				hint=" (for a sound server: stop what records the card's audio through it)" ;;
			esac
			say "the card is in use by $(gc573_names "$others"): close it$hint and $GC573_AGAIN$GC573_YES_HINT"
			return 1
		fi
		say "the card is in use by $(gc573_names "$others"): --yes, so it loses the card now"
	fi
	if [ -n "${all//$'\n'/}" ]; then
		say "taking the card from $NAME (open now by $(gc573_names "$(gc573_procs "$all")"))"
	fi
	if [ -n "${svc//$'\n'/}" ]; then
		gc573_state_stop "$svc" || return 1
	fi
	for d in $bdfs; do
		gc573_unbind "$d" && continue
		if [ $? = 3 ]; then
			# the nodes are gone from sysfs by now: their numbers from before
			if h=$(gc573_holders_of "$(sed '/^$/d' <<< "$nodes")"); then
				h=$(gc573_procs "$h")
				if [ -n "$h" ]; then
					h="now: $(gc573_names "$h")"
				else
					h="no process shows it open: one may be in flight between programs"
				fi
			else
				h=$(gc573_scan_failed)
			fi
			say "the unbind of $d has not finished after 10 s: a program holds the card ($h); it finishes once that program closes it. ${GC573_AGAIN^} after that. Nothing else was changed"
			return 3
		fi
		say "warning: could not unbind $d from $NAME"
	done
	# the teardown's stop, not confirmed: gc573 keeps the card, and its
	# record, until reboot (a rebind would only be refused)
	if why=$(gc573_dead_check); then
		say "$why. Reboot before using the card again; nothing else was changed"
		return 4
	fi
	gc573_unload_wait && return 0
	say "warning: $NAME is still in use 5 s after the card was taken from it, so it cannot be unloaded; the card goes back to it"
	for d in $bdfs; do
		echo "$d" > "$GC573_SYSFS/bus/pci/drivers/$NAME/bind" 2>/dev/null || true
	done
	return 2
}
