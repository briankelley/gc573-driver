# SPDX-License-Identifier: GPL-2.0
# Helpers shared by tests/run.sh and tests/cases/*.sh. Sourced by bash, run as root.

GC573_TESTS=${GC573_TESTS:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}
GC573_KO=${GC573_KO:-$(cd "$GC573_TESTS/.." && pwd)/gc573.ko}
GC573_MOD=gc573
GC573_PCI_ID=1461:0054
GC573_BDF=${GC573_BDF:-$(lspci -D -n -d "$GC573_PCI_ID" | awk 'NR == 1 { print $1 }')}

# Case exit codes (automake convention).
T_PASS=0
T_FAIL=1
T_SKIP=77

# Kernel messages that fail any case: warnings and oopses, sanitizer, lockdep,
# atomic-sleep and DMA-API debug reports, IRQ and list corruption trouble,
# and a freed page written to (page_poison=1: "pagealloc: memory
# corruption"). kmemleak is checked separately by run.sh (its automatic
# scan is paused).
KMSG_BAD='WARNING:|BUG:|Oops|general protection fault|Call Trace:|KASAN|UBSAN'
KMSG_BAD+='|lockdep|possible (circular|recursive) locking|inconsistent lock state'
KMSG_BAD+='|non-static key|DEBUG_LOCKS_WARN_ON|DMA-API|nobody cared|Disabling IRQ'
KMSG_BAD+='|list_(add|del) corruption|refcount_t:|scheduling while atomic'
KMSG_BAD+='|sleeping function called from invalid context|soft lockup|hard LOCKUP'
KMSG_BAD+='|blocked for more than|rcu.*stall|sysfs: cannot create|memory corruption'

# Driver messages that fail any case: the driver's error and warning wording.
# "refused": an I2C transfer on bus 1 to an address that is none of the
# card's HDMI chips (i2c-dev, with the i2c_bus1 adapter on).
KMSG_DRV_BAD="$GC573_MOD [^ ]+: .*(error|timeout|not ready|unexpected|failed|cannot|MISMATCH|refused)"

# kmemleak reports an object only after two consecutive scans found it
# unreferenced with unchanged contents: a scan that sees a changed checksum
# (every new object starts at 0) greys the object instead (mm/kmemleak.c,
# update_checksum). So every check scans twice; one scan reports nothing new.
KML=/sys/kernel/debug/kmemleak
kml_available() { [ -w "$KML" ]; }
# Report what leaked so far, then forget it.
kml_reset() {
	echo scan > "$KML"
	echo scan > "$KML"
	echo clear > "$KML"
}
# Print the leaks since the last kml_reset. Objects younger than 5 s are
# skipped by kmemleak, hence the wait.
kml_report() {
	sleep 6
	echo scan > "$KML"
	echo scan > "$KML"
	cat "$KML"
}

fail() { echo "FAIL: $*"; exit "$T_FAIL"; }
skip() { echo "SKIP: $*"; exit "$T_SKIP"; }

# Write a unique marker to the kernel log; print the tag to pass to kmsg_since.
kmsg_mark() {
	local tag
	tag="$(date +%s%N)-$RANDOM $*"
	echo "gc573-test: $tag" > /dev/kmsg
	echo "$tag"
}

# Kernel log written after the marker for TAG.
kmsg_since() {
	dmesg | awk -v m="gc573-test: $1" 'f; index($0, m) { f = 1 }'
}

# A case names the steps of its own that make a device's prepare fail on
# purpose (a system sleep refused at gc573-sleep's prepare), each by the
# text of its kmsg_mark: in each, run.sh allows the kernel's known
# warning after that refusal, and nothing else (tests/kmsg-blocks.awk)
kmsg_prepare_fail_step() {
	[ -n "${GC573_KMSG_PREPARE_FAIL:-}" ] || return 0
	printf '%s\n' "$@" >> "$GC573_KMSG_PREPARE_FAIL"
}

# A kernel warning's report, from "cut here" to "end trace", is one block.
# When its "WARNING:" line matches a line of the case's allow list that
# itself names "WARNING:", the whole block is allowed (its message, call
# trace and registers); so is the kernel's known warning in the steps the
# case names (kmsg_prepare_fail_step); otherwise each of its lines is
# checked as usual. Prints the log (stdin) with the lines of allowed
# blocks prefixed "A ", of known ones "K ", every other line "N ", and an
# INFO line per known block "I " (tests/kmsg-blocks.awk). $1: the case's
# allow list, $2: its steps (a file each; "" none)
warn_blocks() {
	awk -v allow="$1" -v steps="${2:-}" -f "$GC573_TESTS/kmsg-blocks.awk"
}

# run.sh's judge of a case's kernel log $1: the kernel warnings the
# case's allow list $2 (regexes) allows, whole, and the kernel's known
# warning in the steps it names ($3), whole (warn_blocks); then every
# other line against KMSG_BAD and KMSG_DRV_BAD, less those the allow list
# matches. Sets expected (the lines allowed, each with why), bad (the
# lines that fail the case) and known (an INFO line per known warning)
kmsg_judge() {
	local marked wexp kexp
	marked=$(warn_blocks "$2" "${3:-}" <<< "$1")
	known=$(sed -n 's/^I //p' <<< "$marked")
	wexp=$(sed -n 's/^A //p' <<< "$marked")
	kexp=$(sed -n 's/^K //p' <<< "$marked")
	bad=$(sed -n 's/^N //p' <<< "$marked" | grep -E "$KMSG_BAD|$KMSG_DRV_BAD")
	expected=$(grep -E "$KMSG_BAD|$KMSG_DRV_BAD" <<< "$wexp" | sed 's/^/(allowed warning) /'
		grep -E "$KMSG_BAD|$KMSG_DRV_BAD" <<< "$kexp" | sed 's/^/(known kernel warning) /')
	if [ -n "$bad" ] && [ -s "$2" ]; then
		expected=$(printf '%s\n%s' "$expected" "$(echo "$bad" | grep -Ef "$2")" | sed '/^$/d')
		bad=$(echo "$bad" | grep -vEf "$2")
	fi
}

gc573_loaded() { grep -q "^$GC573_MOD " /proc/modules; }
gc573_bound() { [ -e "/sys/bus/pci/drivers/$GC573_MOD/$GC573_BDF" ]; }

# Load the module under test (plus the in-tree modules it depends on).
gc573_load() {
	local deps
	deps=$(modinfo -F depends "$GC573_KO" | tr , ' ')
	if [ -n "$deps" ]; then
		# shellcheck disable=SC2086
		modprobe -a $deps || return
	fi
	insmod "$GC573_KO" "$@"
}

# The module-wide count of DMA stops whose verdict is not in (debugfs
# gc573/stops, review R3), or "-" without the module or that file.
gc573_stops() {
	local v
	v=$(cat "/sys/kernel/debug/$GC573_MOD/stops" 2>/dev/null) && [ -n "$v" ] || v=-
	echo "$v"
}

# A count of stops left above 0 refuses every system sleep: say so, and
# note it in $GC573_STOPS_FILE, which run.sh fails the case for ($1: when).
# Status 1 then.
gc573_stops_check() {
	local n
	n=$(gc573_stops)
	case $n in -|0) return 0 ;; esac
	echo "-- $n DMA stop(s) still counted $1 (debugfs $GC573_MOD/stops): every system sleep is refused"
	[ -z "${GC573_STOPS_FILE:-}" ] || echo "$n DMA stop(s) still counted $1" >> "$GC573_STOPS_FILE"
	return 1
}

# Unload the module. A new video node is opened briefly by udev (v4l_id) and
# desktop media daemons (wireplumber), which holds a module reference: wait
# for udev, retry for up to 5 s, then report the last error. The count of
# stops must be 0 first (gc573_stops_check).
gc573_unload() {
	local i
	gc573_stops_check "at an unload"
	udevadm settle 2>/dev/null
	for i in $(seq 50); do
		rmmod "$GC573_MOD" 2>/dev/null && return 0
		gc573_loaded || return 0
		sleep 0.1
	done
	rmmod "$GC573_MOD"
}

# The card's V4L2 capture node (/dev/videoN) while the driver is bound.
gc573_video_dev() {
	local d
	for d in /sys/bus/pci/devices/"$GC573_BDF"/video4linux/video*; do
		[ -e "$d" ] || continue
		echo "/dev/${d##*/}"
		return 0
	done
	return 1
}

# The driver's debugfs state: registers, slots, counters, last completions.
gc573_debugfs() { echo "/sys/kernel/debug/$GC573_MOD-$GC573_BDF/video"; }

# FPGA input measurement registers (0x1004-0x1010), from debugfs. With no
# input, 1010 (frame period) reads 0xffffffff.
gc573_input_regs() { grep '^input:' "$(gc573_debugfs)"; }

# Take the HDMI input away for a case that needs none: clear the EDID
# (VIDIOC_S_EDID, 0 blocks: both HPDs go low and the source stops), then
# wait until QUERY_DV_TIMINGS has failed for 1 s in a row. Unloads and
# fails if the input stays locked for 10 s.
gc573_input_off() {
	local i n=0
	v4l2-ctl -d "$1" --clear-edid=0 >/dev/null 2>&1 ||
		{ gc573_unload; fail "S_EDID with 0 blocks failed"; }
	for i in $(seq 100); do
		if v4l2-ctl -d "$1" --query-dv-timings >/dev/null 2>&1; then
			n=0
		else
			n=$((n + 1))
			[ "$n" -ge 10 ] && return 0
		fi
		sleep 0.1
	done
	gc573_unload
	fail "HDMI input still locked 10 s after the EDID was cleared"
}

# The HDMI front-end's debugfs state (chips, poll statistics, input).
gc573_hdmi_debugfs() { echo "/sys/kernel/debug/$GC573_MOD-$GC573_BDF/hdmi"; }

# One counter from the "hdmi:" line of that file, e.g. gc573_hdmi_stat xfers
gc573_hdmi_stat() {
	sed -n "s/^hdmi:.* $1 \([0-9]*\).*/\1/p" "$(gc573_hdmi_debugfs)"
}

# Build the capture test tool into directory $1; print the binary's path.
gc573_cap_build() {
	gcc -O2 -Wall -Wextra -o "$1/gc573-cap" "$GC573_TESTS/gc573-cap.c" >&2 &&
		echo "$1/gc573-cap"
}

# Build the single-ioctl test tool (tests/gc573-sec.c) into directory $1;
# print the binary's path.
gc573_sec_build() {
	gcc -O2 -Wall -Wextra -o "$1/gc573-sec" "$GC573_TESTS/gc573-sec.c" >&2 &&
		echo "$1/gc573-sec"
}

# Build the BAR0 register reader (tests/gc573-regs.c) into directory $1;
# print the binary's path.
gc573_regs_build() {
	gcc -O2 -Wall -Wextra -o "$1/gc573-regs" "$GC573_TESTS/gc573-regs.c" >&2 &&
		echo "$1/gc573-regs"
}

# PCI_COMMAND bit 2, bus master enable, as the card's config space has it
gc573_master_on() {
	local cmd
	cmd=$(od -An -tx2 -j4 -N2 "/sys/bus/pci/devices/$GC573_BDF/config" | tr -d ' ')
	[ -n "$cmd" ] && [ $((0x$cmd & 4)) != 0 ]
}

# The cards the driver leaves as they are until reboot (parameter
# dead_cards: a DMA stop not confirmed); empty if none or not loaded
gc573_dead_cards() { cat "/sys/module/$GC573_MOD/parameters/dead_cards" 2>/dev/null; }

# A dead card with no driver, its runtime PM (delta review D9c): with
# power/control at auto its runtime status stays active (the driver keeps
# a usage count), so the port above it cannot suspend under its DMA. Prints
# the card's and the port's states; status 1 if the card suspended, 2 if
# power/control cannot be set. power/control is put back.
gc573_dead_rpm() {
	local d=/sys/bus/pci/devices/$GC573_BDF ctl st port i
	ctl=$(cat "$d/power/control")
	echo auto > "$d/power/control" || return 2
	for i in $(seq 20); do
		st=$(cat "$d/power/runtime_status")
		[ "$st" = suspended ] && break
		sleep 0.1
	done
	port=$(readlink -f "$d/..")
	echo "runtime PM, control auto: the card $st, its port ${port##*/} $(cat "$port/power/runtime_status" 2>/dev/null) (control $(cat "$port/power/control" 2>/dev/null))"
	echo "$ctl" > "$d/power/control"
	[ "$st" = active ]
}

# A dead card with no driver, its INTx (delta review D14): PCI_COMMAND
# INTx Disable (bit 10) set after the teardown. Shows PCI_STATUS's
# interrupt status (bit 3) and the legacy line's counts, read only.
gc573_dead_intx() {
	local d=/sys/bus/pci/devices/$GC573_BDF cmd stat irq
	cmd=$(od -An -tx2 -j4 -N2 "$d/config" | tr -d ' ')
	stat=$(od -An -tx2 -j6 -N2 "$d/config" | tr -d ' ')
	irq=$(cat "$d/irq")
	echo "INTx: PCI_COMMAND $cmd (INTx Disable $(((0x$cmd >> 10) & 1))), PCI_STATUS $stat (interrupt status $(((0x$stat >> 3) & 1))); line $irq: $(awk -v i="$irq:" '$1 == i { $1 = ""; print }' /proc/interrupts | tr -s ' ' | cut -c1-100)"
	[ $(((0x$cmd >> 10) & 1)) = 1 ]
}

# Both, for a dead card with no driver: fails the case with every one that
# does not hold
gc573_dead_left() {
	local bad=""
	gc573_dead_rpm || bad+="the card's runtime PM suspended it (no usage count kept); "
	gc573_dead_intx || bad+="INTx is enabled on the dead card (INTx Disable clear); "
	[ -z "$bad" ] || fail "${bad%; }"
}

# The card's DMA engines idle as BAR0 reads, with register reader $1 and
# no driver in between: VIP_CTRL output enable (bit 0) and DMA_RUN audio
# (bit 1) off, neither all-ones. Prints the two values.
gc573_regs_idle() {
	local out run vip
	out=$("$1" "/sys/bus/pci/devices/$GC573_BDF/resource0" 0x008 0x1000) || return 2
	run=$(awk '$1 == "0x00008" { print $2 }' <<< "$out")
	vip=$(awk '$1 == "0x01000" { print $2 }' <<< "$out")
	echo "DMA_RUN $run VIP_CTRL $vip"
	[ -n "$run" ] && [ -n "$vip" ] && [ "$run" != 0xffffffff ] &&
		[ "$vip" != 0xffffffff ] && [ $((run & 2)) = 0 ] && [ $((vip & 1)) = 0 ]
}

# System sleep (suspend to idle), as far as the /sys/power/pm_test level $1
# goes: "freezer" (the default: the notifiers run, then the tasks freeze
# for its delay and thaw; no device sees a suspend) or "devices" (then
# every device's prepare, and its suspend, which turns an idle card's bus
# mastering off: only for a sleep the card's driver must refuse, with
# the card idle). Status 0 it went through, 1 refused, 77 not available
# here. Prints the write's error. pm_test is put back.
gc573_sleep_test() {
	local p=/sys/power rc old level=${1:-freezer}
	[ -w $p/pm_test ] && grep -qw freeze $p/state 2>/dev/null &&
		grep -qw "$level" $p/pm_test || return 77
	old=$(sed -n 's/.*\[\([a-z]*\)\].*/\1/p' $p/pm_test)
	echo "$level" > $p/pm_test || return 77
	if echo freeze 2>&1 > $p/state; then rc=0; else rc=1; fi
	echo "${old:-none}" > $p/pm_test
	return $rc
}

# Build the audio test tool into directory $1 (alsa-lib headers:
# libasound2-dev); print the binary's path.
gc573_aud_build() {
	gcc -O2 -Wall -Wextra -o "$1/gc573-aud" "$GC573_TESTS/gc573-aud.c" \
		-lasound -lm >&2 && echo "$1/gc573-aud"
}

# The card's ALSA capture PCM (hw:CARD=<id>,DEV=0) while the driver is bound.
gc573_pcm() {
	local c
	for c in /sys/bus/pci/devices/"$GC573_BDF"/sound/card*; do
		[ -e "$c/id" ] || continue
		echo "hw:CARD=$(cat "$c/id"),DEV=0"
		return 0
	done
	return 1
}

# The same PCM by card index (hw:N,0): alsa-lib opens that card's control
# node alone (for a card id it opens every card's before it to compare)
gc573_pcm_hw() {
	local c
	for c in /sys/bus/pci/devices/"$GC573_BDF"/sound/card*; do
		[ -e "$c/number" ] || continue
		echo "hw:$(cat "$c/number"),0"
		return 0
	done
	return 1
}

# One counter from the driver's debugfs "audio" file, e.g. gc573_aud_stat periods
gc573_aud_stat() {
	grep -o "\b$1 [0-9]*" "/sys/kernel/debug/$GC573_MOD-$GC573_BDF/audio" |
		head -1 | cut -d' ' -f2
}
