#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Offline check of run.sh's kernel-log judge (lib.sh's kmsg_judge and
# warn_blocks, tests/kmsg-blocks.awk): no card, no root. Made-up case
# logs, judged as run.sh judges a case's, against what must come out:
# - kj-known: case 22's backstop step as EL10's 6.12.0-264.20.1 logs it
#   (gc573-sleep's prepare refuses, then the kernel's warning at
#   kernel/power/main.c pm_restore_gfp_mask from dpm_resume_end() in
#   suspend_devices_and_enter(), then a normal resume), the step named:
#   no bad line, one INFO kernel-known;
# - negative controls, each a bad WARNING: line: the same log with the
#   step not named (kj-unnamed), the warning after another step's mark
#   (kj-other-step), another warning in the step (kj-other-warn,
#   kj-same-file), a call trace with a frame more (kj-chain-module,
#   kj-chain-extra) or another caller (kj-chain-other), another RIP
#   (kj-rip), a sleep not refused (kj-not-refused), another device's
#   failed prepare (kj-other-prepare), a resume that was not normal
#   (kj-resume-error, kj-no-exit, kj-log-ends), and the warning twice
#   (kj-twice: the first allowed, the second not);
# - what was before stays: a warning the case's allow list allows, whole
#   (kj-allow-list), and the same one without it bad (kj-not-allowed);
# - case 31's three backstop steps, each with the warning (kj-case31),
#   and its notifier step (not named) with it (kj-case31-notifier);
# - the cases and run.sh (kj-wiring): cases 22 and 31 name their steps by
#   the text of those steps' marks, and run.sh passes the case's list on.
# Each with every awk found of mawk, gawk and busybox's (Ubuntu's awk is
# mawk, EL's and Fedora's gawk). Then the re-judge of LOG (default: the
# committed log of case 22 in gc573-alma10, where the warning first came):
# its case 22's kernel log, with case 22's allow list and its named step:
# no bad line (kj-rejudge); without the step: the two lines the run
# failed on (kj-rejudge-before).
# Usage: tests/kmsg-judge-check.sh [LOG]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
GC573_BDF=0000:07:00.0	# set: lib.sh runs no lspci
# shellcheck source=tests/lib.sh
. "$here/lib.sh"
LOG=${1:-$here/logs/20261129-064222_6.12.0-264.20.1.el10_3.x86_64.log}

tmp=$(mktemp -d)
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT

npass=0
nfail=0
result() {
	printf 'RESULT\t%s\t%s\t%s\n' "$1" "$2" "$3"
	if [ "$2" = PASS ]; then npass=$((npass + 1)); else nfail=$((nfail + 1)); fi
}

# $1 name, $2 log file, $3 allow list file, $4 steps file ("" none),
# $5 a regex the bad lines must match ("": no bad line), $6 the INFO
# kernel-known lines wanted
check() {
	local nk got
	kmsg_judge "$(cat "$2")" "$3" "$4"
	nk=$(grep -c . <<< "$known")
	got="bad: $(grep -c . <<< "$bad") line(s)$([ -z "$bad" ] || echo " ($(head -n 3 <<< "$bad" | cut -c1-110 | tr '\n' '|'))"); $nk INFO kernel-known"
	if [ -z "$5" ]; then
		if [ -z "$bad" ] && [ "$nk" = "$6" ]; then
			result "$1" PASS "($got)"
		else
			result "$1" FAIL "(want no bad line and $6 INFO; $got)"
		fi
	elif grep -qE "$5" <<< "$bad" && [ "$nk" = "$6" ]; then
		result "$1" PASS "($got)"
	else
		result "$1" FAIL "(want a bad line matching '$5' and $6 INFO; $got)"
	fi
}

# the step of case 22 as gc573-alma10 logged it (20261129-064222), with
# the lines of its warning's report kept that the judge reads
cat > "$tmp/base.log" << 'EOF'
[ 2339.596654] gc573-test: 1795934547532891610-19893 stop-fault teardown
[ 2342.042641] gc573-test: 1795934549979361100-10894 stop-fault backstop
[ 2342.043550] Setting dangerous option exp_pm - tainting kernel
[ 2342.049399] PM: suspend entry (s2idle)
[ 2342.057404] Filesystems sync: 0.007 seconds
[ 2342.059256] gc573: exp_pm 0x1: the PM notifiers let this system sleep through, and the sleep backstop alone decides
[ 2342.063109] Freezing user space processes
[ 2342.066502] Freezing user space processes completed (elapsed 0.001 seconds)
[ 2342.068702] OOM killer disabled.
[ 2342.073356] printk: Suspending console(s) (use no_console_suspend to debug)
[ 2342.074748] gc573 gc573-sleep: system sleep refused: 1 card(s) did not confirm their DMA stopped, or were refused at the probe's start (bus mastering off after a bring-up): see dead_cards. The PCI core would turn bus mastering off; reboot first
[ 2342.074752] gc573 gc573-sleep: PM: device_prepare(): gc573_sleep_prepare [gc573] returns -16
[ 2342.074765] gc573 gc573-sleep: PM: not prepared for power transition: code -16
[ 2342.074766] PM: Some devices failed to suspend, or early wake event detected
[ 2342.074779] ------------[ cut here ]------------
[ 2342.074780] WARNING: CPU: 2 PID: 121095 at kernel/power/main.c:40 pm_restore_gfp_mask+0x95/0xa0
[ 2342.074787] Modules linked in: gc573(OE) sd_mod v4l2_dv_timings videobuf2_v4l2 snd_pcm
[ 2342.074848] CPU: 2 UID: 0 PID: 121095 Comm: bash Tainted: G     U     OE      ------  ---  6.12.0-264.20.1.el10_3.x86_64 #1 PREEMPT(voluntary)
[ 2342.074856] RIP: 0010:pm_restore_gfp_mask+0x95/0xa0
[ 2342.074861] RSP: 0018:ffffce63810d7cd8 EFLAGS: 00010246
[ 2342.074881] Call Trace:
[ 2342.074883]  <TASK>
[ 2342.074885]  ? show_trace_log_lvl+0x1af/0x2f0
[ 2342.074897]  ? __warn.cold+0x93/0xf6
[ 2342.074921]  ? pm_restore_gfp_mask+0x15/0xa0
[ 2342.074923]  dpm_resume_end+0x16/0x20
[ 2342.074926]  suspend_devices_and_enter+0x1ca/0x2a0
[ 2342.074929]  enter_state+0x275/0x2ae
[ 2342.074933]  pm_suspend.cold+0x20/0x42
[ 2342.074936]  state_store+0x2e/0x60
[ 2342.074938]  kernfs_fop_write_iter+0x14d/0x200
[ 2342.074943]  vfs_write+0x287/0x440
[ 2342.074947]  ksys_write+0x6c/0xf0
[ 2342.074949]  do_syscall_64+0xa0/0x280
[ 2342.074952]  ? handle_mm_fault+0x242/0x360
[ 2342.074965]  entry_SYSCALL_64_after_hwframe+0x76/0x7e
[ 2342.074968] RIP: 0033:0x7fa7f247aa04
[ 2342.074996]  </TASK>
[ 2342.074997] ---[ end trace 0000000000000000 ]---
[ 2342.106614] OOM killer enabled.
[ 2342.106849] Restarting tasks ... done.
[ 2342.107207] random: crng reseeded on system resumption
[ 2342.107520] PM: suspend exit
[ 2342.107800] Setting dangerous option exp_pm - tainting kernel
EOF
echo 'system sleep refused: 1 card\(s\) did not confirm their DMA stopped' > "$tmp/allow22"
echo 'stop-fault backstop' > "$tmp/steps22"
: > "$tmp/none"
W='WARNING: CPU: 2 PID: 121095 at kernel/power/main\.c:40 pm_restore_gfp_mask'

# $1 variant: base.log through sed expression $2
variant() { sed "$2" "$tmp/base.log" > "$tmp/$1.log"; }
variant other-step 's|10894 stop-fault backstop|10894 stop-fault cleanup|'
variant other-warn 's|at kernel/power/main.c:40 pm_restore_gfp_mask+0x95/0xa0|at drivers/base/power/main.c:1170 dpm_prepare+0x95/0xa0|'
variant same-file 's|kernel/power/main.c:40 pm_restore_gfp_mask+|kernel/power/main.c:48 pm_restrict_gfp_mask+|'
variant chain-module '/ suspend_devices_and_enter+/i [ 2342.074925]  gc573_sleep_complete+0x10/0x40 [gc573]'
variant chain-extra '/ pm_suspend.cold+/i [ 2342.074931]  some_resume_hook+0x10/0x40'
variant chain-other 's| suspend_devices_and_enter+0x1ca/0x2a0| hibernation_snapshot+0x1ca/0x2a0|'
variant rip 's|RIP: 0010:pm_restore_gfp_mask+0x95/0xa0|RIP: 0010:dpm_resume_end+0x16/0x20|'
variant not-refused '/system sleep refused\|device_prepare\|not prepared\|Some devices failed/d'
variant other-prepare '/PM: Some devices failed/i [ 2342.074765] e1000e 0000:00:19.0: PM: not prepared for power transition: code -5'
variant resume-error '/OOM killer enabled/a [ 2342.106700] virtio_net virtio1: PM: failed to resume: error -5'
variant no-exit 's|] PM: suspend exit|] gc573-test: 1795934550000000000-1 stop-fault after|'
variant log-ends '/PM: suspend exit/,$d'
sed -n '/cut here/,/end trace/p' "$tmp/base.log" > "$tmp/block"
sed "/end trace/r $tmp/block" "$tmp/base.log" > "$tmp/twice.log"

# a warning the case's own allow list allows (DMA-API debug at a remove)
cat > "$tmp/allowed.log" << 'EOF'
[  100.000000] gc573-test: 1-1 stop-fault unbind
[  100.100000] ------------[ cut here ]------------
[  100.100001] WARNING: CPU: 0 PID: 7 at kernel/dma/debug.c:1036 dma_debug_device_change+0x1a/0x2b0
[  100.100002] RIP: 0010:dma_debug_device_change+0x1a/0x2b0
[  100.100003] Call Trace:
[  100.100004]  blocking_notifier_call_chain+0x64/0x90
[  100.100005] ---[ end trace 0000000000000000 ]---
EOF
echo 'WARNING: CPU: [0-9]+ PID: [0-9]+ at kernel/dma/debug\.c:[0-9]+ dma_debug_device_change' > "$tmp/allow-dma"

# case 31's steps: its notifier step (exp_pm 2, freezer; not named) and
# its three backstop steps, each refused at gc573-sleep's prepare
{
	for v in 2 3 5 9; do
		echo "[ 3$v.000000] gc573-test: 3$v-1 backstop: exp_pm $v, pm_test $([ "$v" = 2 ] && echo freezer || echo devices)"
		echo "[ 3$v.000001] PM: suspend entry (s2idle)"
		if [ "$v" = 2 ]; then
			echo "[ 3$v.000002] gc573 0000:07:00.0: system sleep refused: exp_pm: a video stream counts as on"
		else
			echo "[ 3$v.000002] gc573 gc573-sleep: system sleep refused: card 0000:07:00.0: exp_pm: a video stream counts as on"
			echo "[ 3$v.000003] gc573 gc573-sleep: PM: device_prepare(): gc573_sleep_prepare [gc573] returns -16"
			echo "[ 3$v.000004] gc573 gc573-sleep: PM: not prepared for power transition: code -16"
			echo "[ 3$v.000005] PM: Some devices failed to suspend, or early wake event detected"
			sed -n '/cut here/,/end trace/p' "$tmp/base.log"
		fi
		echo "[ 3$v.000009] PM: suspend exit"
	done
} > "$tmp/case31.log"
sed 's|^\(\[ 32\.000002\].*\)$|\1\n[ 32.000003] ------------[ cut here ]------------\n[ 32.000004] WARNING: CPU: 2 PID: 9 at kernel/power/main.c:40 pm_restore_gfp_mask+0x95/0xa0\n[ 32.000005] RIP: 0010:pm_restore_gfp_mask+0x95/0xa0\n[ 32.000006] Call Trace:\n[ 32.000007]  dpm_resume_end+0x16/0x20\n[ 32.000008]  suspend_devices_and_enter+0x1ca/0x2a0\n[ 32.000009] ---[ end trace 0000000000000000 ]---|' \
	"$tmp/case31.log" > "$tmp/case31-notifier.log"
printf '%s\n' 'system sleep refused: exp_pm: a video stream counts as on' \
	'system sleep refused: card [^ ]+: exp_pm: an? (video|audio) stream counts as on' > "$tmp/allow31"
printf 'backstop: exp_pm %s, pm_test devices\n' 3 5 9 > "$tmp/steps31"

awks=""
for a in mawk gawk busybox; do
	p=$(command -v "$a") || continue
	mkdir -p "$tmp/bin-$a"
	ln -s "$p" "$tmp/bin-$a/awk"
	awks+=" $a"
done
[ -n "$awks" ] || { echo "kmsg-judge-check: none of mawk, gawk, busybox found" >&2; exit 2; }
path0=$PATH
for a in $awks; do
	PATH=$tmp/bin-$a:$path0
	echo "== awk: $a ($(awk -W version 2>/dev/null | head -n 1 | cut -c1-40 || true))"
	check "kj-known ($a)" "$tmp/base.log" "$tmp/allow22" "$tmp/steps22" "" 1
	check "kj-unnamed ($a)" "$tmp/base.log" "$tmp/allow22" "$tmp/none" "$W" 0
	check "kj-other-step ($a)" "$tmp/other-step.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-other-warn ($a)" "$tmp/other-warn.log" "$tmp/allow22" "$tmp/steps22" 'WARNING: .* at drivers/base/power/main\.c' 0
	check "kj-same-file ($a)" "$tmp/same-file.log" "$tmp/allow22" "$tmp/steps22" 'WARNING: .* pm_restrict_gfp_mask' 0
	check "kj-chain-module ($a)" "$tmp/chain-module.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-chain-extra ($a)" "$tmp/chain-extra.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-chain-other ($a)" "$tmp/chain-other.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-rip ($a)" "$tmp/rip.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-not-refused ($a)" "$tmp/not-refused.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-other-prepare ($a)" "$tmp/other-prepare.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-resume-error ($a)" "$tmp/resume-error.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-no-exit ($a)" "$tmp/no-exit.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-log-ends ($a)" "$tmp/log-ends.log" "$tmp/allow22" "$tmp/steps22" "$W" 0
	check "kj-twice ($a)" "$tmp/twice.log" "$tmp/allow22" "$tmp/steps22" "$W" 1
	check "kj-allow-list ($a)" "$tmp/allowed.log" "$tmp/allow-dma" "$tmp/none" "" 0
	check "kj-not-allowed ($a)" "$tmp/allowed.log" "$tmp/none" "$tmp/none" 'WARNING: .* dma_debug_device_change' 0
	check "kj-case31 ($a)" "$tmp/case31.log" "$tmp/allow31" "$tmp/steps31" "" 3
	check "kj-case31-notifier ($a)" "$tmp/case31-notifier.log" "$tmp/allow31" "$tmp/steps31" 'WARNING: CPU: 2 PID: 9 at kernel/power/main\.c' 3
done
PATH=$path0

# the cases name their steps by their marks' text, and run.sh passes them on
w=""
c22=$here/cases/22-stop-fault.sh
c31=$here/cases/31-sleep-backstop.sh
grep -qxF 'kmsg_prepare_fail_step "stop-fault backstop"' "$c22" || w+="case 22 names no step 'stop-fault backstop'; "
grep -qF 't=$(kmsg_mark "stop-fault backstop")' "$c22" || w+="case 22 has no mark 'stop-fault backstop'; "
grep -qF 'tag=$(kmsg_mark "backstop: exp_pm $1, pm_test $2")' "$c31" &&
	grep -qxF 'for v in 3 5 9; do' "$c31" && grep -qxF '	try $v devices' "$c31" ||
	w+="case 31's backstop steps are not 'backstop: exp_pm 3|5|9, pm_test devices'; "
awk '/^kmsg_prepare_fail_step / { f = 1 } f { print; if ($0 !~ /\\$/) f = 0 }' "$c31" > "$tmp/c31.sh"
GC573_KMSG_PREPARE_FAIL=$tmp/c31.steps
# shellcheck disable=SC1090
. "$tmp/c31.sh"
cmp -s "$tmp/c31.steps" "$tmp/steps31" || w+="case 31 names other steps: $(tr '\n' '|' < "$tmp/c31.steps"); "
grep -qF '	GC573_KMSG_PREPARE_FAIL=$(mktemp)' "$here/run.sh" &&
	grep -qF 'export GC573_KMSG_ALLOW GC573_KMSG_PREPARE_FAIL ' "$here/run.sh" &&
	grep -qxF '	kmsg_judge "$klog" "$GC573_KMSG_ALLOW" "$GC573_KMSG_PREPARE_FAIL"' "$here/run.sh" ||
	w+="run.sh does not give each case a steps file and judge with it; "
if [ -z "$w" ]; then
	result kj-wiring PASS "(cases 22 and 31 name their backstop steps by their marks; run.sh gives each case a steps file and judges with it)"
else
	result kj-wiring FAIL "(${w%; })"
fi

# The re-judge: LOG's case 22 kernel log, as run.sh printed it, with case
# 22's allow list ({ ... } >> "$GC573_KMSG_ALLOW") and its named step
awk '$0 == "## 22-stop-fault" { f = 1; next } f && /^## / { exit }
	f && /^  -- kernel log \(/ { k = 1; next }
	k && /^  \| / { print substr($0, 5); next }
	k { exit }' "$LOG" > "$tmp/rejudge.log"
n=$(grep -c . "$tmp/rejudge.log")
want=$(sed -n 's/^.*-- kernel log (\([0-9]*\) lines)$/\1/p' "$LOG" | head -n 1)
GC573_KMSG_ALLOW=$tmp/rejudge.allow
: > "$GC573_KMSG_ALLOW"
# shellcheck disable=SC1090
. <(sed -n '/^{$/,/^} >> "\$GC573_KMSG_ALLOW"$/p' "$c22")
GC573_KMSG_PREPARE_FAIL=$tmp/rejudge.steps
: > "$GC573_KMSG_PREPARE_FAIL"
# shellcheck disable=SC1090
. <(awk '/^kmsg_prepare_fail_step / { f = 1 } f { print; if ($0 !~ /\\$/) f = 0 }' "$c22")
echo "== re-judge: $LOG: case 22's kernel log ($n lines; the log says $want), its allow list ($(grep -c . "$GC573_KMSG_ALLOW") regexes), its steps: $(tr '\n' '|' < "$GC573_KMSG_PREPARE_FAIL")"
if [ "$n" = 0 ] || [ "$n" != "$want" ]; then
	result kj-rejudge FAIL "(the case's kernel log read $n lines, the log says '$want')"
else
	check kj-rejudge "$tmp/rejudge.log" "$GC573_KMSG_ALLOW" "$GC573_KMSG_PREPARE_FAIL" "" 1
	echo "$expected" | sed 's/^/  expected: /'
	echo "$known" | sed 's/^/  INFO kernel-known /'
	# without the step: what the run said (its "-- bad kernel messages")
	kmsg_judge "$(cat "$tmp/rejudge.log")" "$GC573_KMSG_ALLOW" "$tmp/none"
	ran=$(awk '$0 == "## 22-stop-fault" { f = 1; next } f && /^## / { exit }
		f && /^  -- bad kernel messages$/ { b = 1; next }
		b && /^  ! / { print substr($0, 5); next } b { exit }' "$LOG")
	if [ -n "$ran" ] && [ "$bad" = "$ran" ]; then
		result kj-rejudge-before PASS "(without the step, the $(grep -c . <<< "$bad") bad lines the run printed: $(cut -c1-100 <<< "$bad" | tr '\n' '|'))"
	else
		result kj-rejudge-before FAIL "(without the step: $(tr '\n' '|' <<< "$bad"); the run: $(tr '\n' '|' <<< "$ran"))"
	fi
fi

echo "SUMMARY pass=$npass fail=$nfail"
[ "$nfail" = 0 ]
