#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# The sleep backstop (re-review of 5ec1a5a, R1 and R2): the prepare of the
# module's own device, gc573-sleep, which the PM core calls after the
# freezer, once the probes under way have ended, and before any device's
# suspend (dpm_prepare()); its -EBUSY ends the sleep there. It refuses what
# the PM notifiers could not see: a card whose own notifier came after
# theirs ran, a death or a stop after them. Tried in idle states only, with
# the test parameter exp_pm (setting it taints the kernel), the card bound,
# idle (BAR0 read before each sleep: VIP_CTRL output and DMA_RUN audio
# off) and no stream at any time:
# - the device: gc573-sleep, bound to the platform driver gc573, which has
#   no bind or unbind file (no unbind from user space);
# - bit 1 (the notifiers and the backstop find a video stream on, on every
#   card they list), notifiers on, /sys/power/pm_test at "freezer" (no
#   device sees a suspend): the card's notifier refuses the sleep;
# - bit 0 (the notifiers let every sleep through) with bit 1, then with
#   bit 2 (an audio stream found on), then with bit 3 (one DMA stop more
#   not confirmed), pm_test at "devices": the write fails; the backstop
#   refuses, naming the card for bits 1 and 2 and the count for bit 3; the
#   PM core reports gc573-sleep not prepared; no notifier refused, and no
#   device's suspend ran (no "suspend debug" wait), bus mastering still on.
#   A wrong pass would suspend the idle card, and every other device of
#   the VM: a virtio-gpu without freeze/restore (6.8) comes back dead and
#   the VM's poweroff hangs (then tools/vms/card-idle.sh first, and a
#   forced power-off only on its "safe"). No sleep meant to go through
#   goes past the freezer;
# - bit 0 alone, pm_test at "freezer": the sleep goes through, nothing
#   refused.
# Then exp_pm 0 and the count of stops 0 (debugfs gc573/stops).
# pm_test_delay is 1 s meanwhile; it and pm_test are put back. SKIP
# without pm_test's devices level or the freeze state.
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

[ -w /sys/power/pm_test ] && grep -qw freeze /sys/power/state &&
	grep -qw devices /sys/power/pm_test ||
	skip "no /sys/power/pm_test devices level or no freeze state"
param=/sys/module/$GC573_MOD/parameters/exp_pm
delay=/sys/module/suspend/parameters/pm_test_delay
sdev=/sys/bus/platform/devices/gc573-sleep
work=$(mktemp -d)
regs=$(gc573_regs_build "$work") || fail "cannot build gc573-regs"
delay0=$(cat "$delay" 2>/dev/null)

cleanup() {
	[ -w "$param" ] && echo 0 > "$param"
	echo none > /sys/power/pm_test
	[ -z "$delay0" ] || echo "$delay0" > "$delay"
	gc573_loaded && gc573_unload
	rm -rf "$work"
}

{
	echo 'system sleep refused: exp_pm: a video stream counts as on'
	echo 'system sleep refused: card [^ ]+: exp_pm: an? (video|audio) stream counts as on'
	echo 'system sleep refused: 1 DMA stop\(s\) not confirmed yet'
} >> "$GC573_KMSG_ALLOW"
# the backstop's refusals fail gc573-sleep's prepare on purpose: the
# kernel's known warning after each is allowed there (EL10 6.12; lib.sh)
kmsg_prepare_fail_step "backstop: exp_pm 3, pm_test devices" \
	"backstop: exp_pm 5, pm_test devices" "backstop: exp_pm 9, pm_test devices"

gc573_load || fail "insmod failed"
trap cleanup EXIT
[ -z "$delay0" ] || echo 1 > "$delay"
gc573_bound || fail "the card is not bound"
[ -e "$sdev" ] || fail "no gc573-sleep device"
d=$(basename "$(readlink -f "$sdev/driver")")
[ "$d" = "$GC573_MOD" ] || fail "gc573-sleep's driver is '$d', not $GC573_MOD"
pdrv=/sys/bus/platform/drivers/$GC573_MOD
[ ! -e "$pdrv/unbind" ] && [ ! -e "$pdrv/bind" ] ||
	fail "the backstop's driver has a bind or unbind file"
echo "gc573-sleep: bound to the platform driver $GC573_MOD, no bind or unbind file"
[ -w "$param" ] || fail "no exp_pm parameter"
tag=$(kmsg_mark "backstop: taint")
echo 0 > "$param" || fail "cannot set exp_pm"
kmsg_since "$tag" | grep -q 'Setting dangerous option exp_pm - tainting kernel' ||
	fail "setting exp_pm did not taint the kernel"

# A sleep with exp_pm $1 as far as pm_test level $2, the card idle first.
# Sets st (gc573_sleep_test's status) and log (the kernel log after it)
try() {
	local idle
	idle=$(gc573_regs_idle "$regs") || fail "BAR0 does not read idle ($idle): no sleep tried"
	tag=$(kmsg_mark "backstop: exp_pm $1, pm_test $2")
	echo "$1" > "$param"
	gc573_sleep_test "$2" > "$work/sleep.out"
	st=$?
	echo 0 > "$param"
	log=$(kmsg_since "$tag")
	grep -E "$GC573_MOD|PM: |suspend debug" <<< "$log" | sed 's/^/  | /'
	[ $st != 77 ] || fail "pm_test $2: the sleep could not be tried"
}

try 2 freezer
[ $st = 1 ] || fail "exp_pm 2, pm_test freezer: the sleep went through"
grep -q "$GC573_MOD $GC573_BDF: system sleep refused: exp_pm: a video stream counts as on" <<< "$log" ||
	fail "exp_pm 2: the sleep was refused, but not by the card's notifier"
echo "exp_pm 2 (video), notifiers on, freezer: refused by the card's notifier ($(cat "$work/sleep.out"))"

for v in 3 5 9; do
	case $v in
	3) want="card $GC573_BDF: exp_pm: a video stream counts as on" ;;
	5) want="card $GC573_BDF: exp_pm: an audio stream counts as on" ;;
	9) want="1 DMA stop(s) not confirmed yet" ;;
	esac
	try $v devices
	[ $st = 1 ] || fail "exp_pm $v, pm_test devices: the sleep went through"
	grep -qF "the PM notifiers let this system sleep through" <<< "$log" ||
		fail "exp_pm $v: no line of the notifiers' bypass"
	grep -qE "$GC573_MOD( $GC573_BDF)?: system sleep refused" <<< "$log" &&
		fail "exp_pm $v: a notifier refused the sleep (bit 0 must let it through)"
	grep -qF "$GC573_MOD gc573-sleep: system sleep refused: $want" <<< "$log" ||
		fail "exp_pm $v: not refused by the backstop for '$want'"
	# the PM core's dev_info, with its "PM: " (dev_fmt) where the kernel
	# has it: "gc573 gc573-sleep: PM: not prepared ..." on 6.8
	grep -qE 'gc573-sleep: (PM: )?not prepared for power transition: code -16' <<< "$log" ||
		fail "exp_pm $v: no line of the PM core's for gc573-sleep's -EBUSY"
	grep -qF 'suspend debug: Waiting' <<< "$log" &&
		fail "exp_pm $v: the devices' suspend ran (the backstop let the sleep through)"
	gc573_master_on || fail "exp_pm $v: bus mastering off after the sleep"
	echo "exp_pm $v, notifiers bypassed, devices: refused by the backstop ($want), no device suspended"
done

try 1 freezer
[ $st = 0 ] || fail "exp_pm 1, pm_test freezer: refused ($(cat "$work/sleep.out"))"
grep -q 'system sleep refused' <<< "$log" && fail "exp_pm 1: a refusal with nothing busy"
echo "exp_pm 1 (notifiers bypassed, nothing busy), freezer: went through"

n=$(gc573_stops)
[ "$n" = 0 ] || fail "debugfs $GC573_MOD/stops reads '$n', not 0"
echo "exp_pm 0; debugfs $GC573_MOD/stops 0"
