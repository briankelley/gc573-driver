#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Offline check that tests/live.sh (or GC573_LIVE) keeps its own kernel-log
# helpers: it takes tests/lib.sh's patterns (KMSG_BAD, KMSG_DRV_BAD) with
# lib_kmsg_patterns and never sources lib.sh, whose kmsg_mark and
# kmsg_since (run.sh's: /dev/kmsg as root where the driver runs) would
# replace live.sh's for the rest of a run. The 2-hour Roku soak lost its
# marks that way (tests/logs/20261126-190906_6.8.0-151-generic_live.log).
# Also: setup() puts into the VM every module of this tree that the scripts
# it puts there import, and av_results fails STEP-check when a checker
# gives no RESULT line (both: tests/logs/20261127-094342_6.8.12-gc573dbg_live.log);
# the remnant step's helpers on made-up gc573-cap output; soak_samples'
# RESULT lines with fewer than 7 samples too; and the drvsoak step's
# budgets (obssoak's) and its judges on made-up input, the negative
# controls among them: a sequence gap, a relock after its budget, a
# missing RESULT line, a stops count that stays above 0 and a stream that
# does not do what the stream policy says across a change must fail; so
# must a relock on the 24 h host soak's stale record (not the exact CTA
# mode). The lock-time recheck's judges (spec/hdmi-it6805.md 7.8, open
# question 45): the Q45 case and the ways a re-entry is not it, the
# no-spurious control after each step, and the poison step's lock lines.
# Usage: tests/live-lib-check.sh   (PASS/FAIL lines; exit 1 on a failure)
set -u
here=$(cd "$(dirname "$0")" && pwd)
LIVE=${GC573_LIVE:-$here/live.sh}
fails=0
check() {	# name, condition result, detail
	if [ "$2" = 0 ]; then echo "PASS $1 $3"; else echo "FAIL $1 $3"; fails=$((fails + 1)); fi
}
n=$(grep -cE '^[[:space:]]*(\.|source) .*tests/lib\.sh' "$LIVE")
check live-no-lib-source "$([ "$n" = 0 ]; echo $?)" "($n lines source tests/lib.sh)"
out=$(ROOT=$(cd "$here/.." && pwd) bash -c '
	. <(for f in kmsg_mark lib_kmsg_patterns; do sed -n "/^$f() {/,/^}/p;/^$f() {.*}$/p" "$1"; done)
	declare -F lib_kmsg_patterns > /dev/null || { echo "no lib_kmsg_patterns"; exit 1; }
	lib_kmsg_patterns
	printf "%s\n" "$(declare -f kmsg_mark | grep -c "gc573-live:")" "$KMSG_BAD" "$KMSG_DRV_BAD"
' _ "$LIVE" 2>&1)
mark=$(sed -n 1p <<< "$out")
bad=$(sed -n 2p <<< "$out")
drv=$(sed -n 3p <<< "$out")
check live-own-kmsg-mark "$([ "$mark" = 1 ]; echo $?)" "(kmsg_mark after the patterns: ${mark:-?})"
check live-kmsg-patterns "$(grep -q 'WARNING:' <<< "$bad" && grep -q '^gc573 ' <<< "$drv"; echo $?)" \
	"(KMSG_BAD ${#bad} characters, KMSG_DRV_BAD '${drv:0:40}...')"

# setup() puts into the VM every module of this tree that the Python
# scripts it puts there import (from tests/ or tools/testsrc/): without
# tools/testsrc/scrub.py the recording's recheck in the VM died
# (tests/logs/20261127-094342_6.8.12-gc573dbg_live.log, obsevents)
root=$(cd "$here/.." && pwd)
put=$(sed -n '/^setup() {/,/^}/p' "$LIVE" | grep -oE '\$ROOT/[A-Za-z0-9_./-]+' | sed 's|^\$ROOT/||')
missing=
for f in $put; do
	case $f in *.py) ;; *) continue ;; esac
	for m in $(grep -oE '^[[:space:]]*(from|import) [A-Za-z_][A-Za-z0-9_]*' "$root/$f" | awk '{ print $2 }' | sort -u); do
		have=0 local_mod=
		for d in tests tools/testsrc; do
			[ -e "$root/$d/$m.py" ] || continue
			local_mod+=" $d/$m.py"
			grep -qx "$d/$m.py" <<< "$put" && have=1
		done
		[ -z "$local_mod" ] || [ "$have" = 1 ] || missing+=" $f imports$local_mod"
	done
done
check live-put-imports "$([ -n "$put" ] && [ -z "$missing" ]; echo $?)" \
	"($(wc -w <<< "$put") files put; not put:${missing:- none})"

# av_results fails STEP-check when a checker gives no RESULT line, naming
# its error: the recheck's ModuleNotFoundError failed nothing (094342)
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(sed -n '/^av_results() {/,/^}/p' "$1")
result() { echo "R $1 $2 $3"; }
tb=$(printf '%s\n' 'Traceback (most recent call last):' \
	'  File "/tmp/gc573-live/obs-events.py", line 168, in <module>' \
	'    from scrub import scrub  # noqa: E402' \
	"ModuleNotFoundError: No module named 'scrub'")
echo "dead $(av_results x "$tb" | grep '^R x-check')"
echo "empty $(av_results x '' | grep '^R x-check')"
echo "info $(av_results x 'INFO no result here' | grep '^R x-check')"
echo "ok $(av_results x 'RESULT a PASS (fine)' | grep -c '^R x-check')"
EOF
)
dead=$(sed -n 's/^dead //p' <<< "$out")
check live-av-results-dead "$(grep -q "x-check FAIL .*ModuleNotFoundError: No module named 'scrub'" <<< "$dead"; echo $?)" \
	"(a checker's traceback alone: ${dead:-no x-check result})"
check live-av-results-empty "$(grep -q '^empty R x-check FAIL' <<< "$out" &&
	grep -q '^info R x-check FAIL .*INFO no result here' <<< "$out"; echo $?)" \
	"(no output, and output without RESULT: $(grep -E '^(empty|info)' <<< "$out" | tr '\n' ';'))"
check live-av-results-ok "$(grep -qx 'ok 0' <<< "$out"; echo $?)" \
	"(a RESULT line: $(sed -n 's/^ok //p' <<< "$out") x-check results)"

# the remnant step's helpers on made-up gc573-cap output: the frame list
# as runs, the capture's size, the kept frames with their times from
# STREAMON and from the lock line before gc573-cap's STREAMON mark, their
# classification, a capture that kept nothing, and the 720p verdict on
# the kept frames' classes in turn (a black start allowed, as INFO)
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(for f in frame_runs cap_size remnant_kept remnant_order; do sed -n "/^$f() {/,/^}/p" "$1"; done)
W=/w
vm() {
	case $1 in
	'sudo dmesg') printf '%s\n' '[  100.000100] gc573 0000:07:00.0: HDMI: locked: 1280x720p, 74250000 Hz' \
		'[  200.500000] gc573 0000:07:00.0: HDMI: locked: 1280x720p, 74250000 Hz' \
		'[  205.000000] gc573-cap: STREAMON /w/b1k' ;;
	*) printf '%s\n' 'FRAME file=/w/b1k-0.YUYV class=uniform word=80108010' \
		'FRAME file=/w/b1k-1.YUYV class=expected' "RESULT a-content PASS (vm: $1)" ;;
	esac
}
result() { echo "R $1 $2 $3"; }
av_results() { echo "AV $1 $(grep '^RESULT' <<< "$2")"; }
cap=$(printf '%s\n' 'FRAME seq=0 ts_ms=5.000 sig=00000000000000aa' \
	'FRAME seq=1 ts_ms=21.700 sig=00000000000000bb' 'FRAME seq=2 ts_ms=38.300 sig=00000000000000bb' \
	'  | stats: irqs 10 frames 3 skipped 1' 'RESULT capture fmt=YUYV 1280x720 frames=3 seq_gaps=0' \
	'KEPT seq=0 ts_ms=5.000 from_streamon_ms=16.700 sig=00000000000000aa file=/w/b1k-0.YUYV' \
	'KEPT seq=1 ts_ms=21.700 from_streamon_ms=33.400 sig=00000000000000bb file=/w/b1k-1.YUYV')
frame_runs "$cap"
echo "size $(cap_size "$cap")"
remnant_kept "$cap" /w/b1k 1280x720 /w/p.png 1280 720 r720
echo "runs $(tr '\n' ';' <<< "$REMNANT_RUNS")"
echo "order1 $(remnant_order "$cap" | tr '\n' ';')"
REMNANT_RUNS='0 146.0 3302.1 expected'
echo "order2 $(remnant_order "$cap" | tr '\n' ';')"
REMNANT_RUNS=$'0 1 - black\n5 2 - expected\n9 3 - black'
echo "order3 $(remnant_order "$cap" | tr '\n' ';')"
REMNANT_RUNS=$'0 1 - other\n5 2 - expected'
echo "order4 $(remnant_order "$cap" | tr '\n' ';')"
REMNANT_RUNS=$'0 1 - black\n5 2 - expected'
echo "order5 $(remnant_order "$cap"$'\nINFO not kept: 3 more frames with a new signature (at most 16 kept)' | tr '\n' ';')"
remnant_kept 'nothing kept' /w/b0k "" - 1920 1080 r0
EOF
)
check live-remnant-runs "$(grep -qF 'frames: seq 0-0 sig=00000000000000aa (1, the first at ts_ms 5.000)' <<< "$out" &&
	grep -qF 'frames: seq 1-2 sig=00000000000000bb (2, the first at ts_ms 21.700)' <<< "$out" &&
	grep -qF 'driver: stats: irqs 10 frames 3 skipped 1' <<< "$out" && grep -qx 'size 1280 720' <<< "$out"; echo $?)" \
	"($(grep -E 'frames:|driver:|^size' <<< "$out" | tr '\n' ';'))"
check live-remnant-kept "$(grep -qF 'kept: seq 0 at 16.7 ms after STREAMON, 4516.7 ms after the lock' <<< "$out" &&
	grep -qF 'remnant-frames.py /w/remnant-a.YUYV 1920 1080 /w/p.png 1280 720 /w/b1k-0.YUYV /w/b1k-1.YUYV' <<< "$out" &&
	grep -qF 'R r0-a-content FAIL (gc573-cap kept no frame)' <<< "$out"; echo $?)" \
	"($(grep -E 'kept:|^AV|^R ' <<< "$out" | cut -c1-90 | tr '\n' ';'))"
check live-remnant-order "$(grep -qxF 'runs 0 16.7 4516.7 black;1 33.4 4533.4 expected;' <<< "$out" &&
	grep -qxF 'order1 OK black expected;INFO black start: 1 frames (seq 0-0), the pattern from seq 1, 33.4 ms after STREAMON, 4533.4 ms after the lock;' <<< "$out" &&
	grep -qxF 'order2 OK expected;' <<< "$out" && grep -qxF 'order3 BAD black expected black;' <<< "$out" &&
	grep -qxF 'order4 BAD other expected;' <<< "$out" &&
	grep -qxF 'order5 BAD black expected, not every change kept;INFO black start: 5 frames (seq 0-4), the pattern from seq 5, 2 ms after STREAMON, - ms after the lock;' <<< "$out"; echo $?)" \
	"($(grep -E '^(runs|order)' <<< "$out" | tr '\n' ' '))"

# soak_samples (a soak's memory, CPU and driver counters, from its host
# samples) gives a RESULT cpu line and a RESULT driver-counters line with
# any number of samples: with fewer than 7 it printed INFO only and ended
# before the counters, which av_results then failed as a checker with no
# RESULT line (tests/logs/20261127-175524_6.8.0-151-generic_live.log;
# e8121ea). Made-up samples: 13 fields, "|", the driver's counters
out=$(bash -c '
	. <(sed -n "/^soak_samples() {/,/^}/p" "$1")
	d=$(mktemp -d)
	line() { echo "$1 900000 200000 100000 50000 0 400000 $(($1 * 2)) $1 $((1000 + $1)):$((9000 + $1 * 9)) 100 40 0 | v_skipped=0 a_stops=$2 h_runs=$1"; }
	: > "$d/s0"
	for i in 1 2 3; do line $((i * 60)) $i; done > "$d/s3"
	for i in 1 2 3 4 5 6 7 8; do line $((i * 60)) $i; done > "$d/s8"
	for f in s0 s3 s8; do
		o=$(soak_samples "$d/$f")
		echo "$f $(grep -c "^RESULT cpu " <<< "$o") $(grep -c "^RESULT driver-counters " <<< "$o")"
	done
	rm -rf "$d"
' _ "$LIVE" 2>&1)
check live-soak-samples "$(grep -qx 's0 1 1' <<< "$out" && grep -qx 's3 1 1' <<< "$out" &&
	grep -qx 's8 1 1' <<< "$out"; echo $?)" \
	"(samples, RESULT cpu lines, RESULT driver-counters lines: $(tr '\n' ';' <<< "$out"))"

# ---- drvsoak (the kernel soaks' step) ----
# its relock budgets are obssoak's (obs-events.py: WAIT_SELF for res-*,
# TIMEOUT else), and its default rotation is obssoak's
ws=$(sed -n 's/^WAIT_SELF = \([0-9]*\).*/\1/p' "$here/obs-events.py")
to=$(sed -n 's/^TIMEOUT = \([0-9]*\).*/\1/p' "$here/obs-events.py")
br=$(sed -n 's/^DS_BUDGET_RES=\([0-9]*\).*/\1/p' "$LIVE")
b=$(sed -n 's/^DS_BUDGET=\([0-9]*\).*/\1/p' "$LIVE")
r1=$(sed -n 's/^OBSSOAK_ROTATION=\${GC573_OBSSOAK_ROTATION:-\(.*\)}$/\1/p' "$LIVE")
r2=$(sed -n 's/^DRVSOAK_ROTATION=\${GC573_DRVSOAK_ROTATION:-\(.*\)}$/\1/p' "$LIVE")
check live-drvsoak-obssoak "$([ -n "$ws" ] && [ "$br" = "$ws" ] && [ -n "$to" ] && [ "$b" = "$to" ] &&
	[ -n "$r1" ] && [ "$r1" = "$r2" ]; echo $?)" \
	"(budgets: res-* ${br:-?} s, else ${b:-?} s; obs-events.py WAIT_SELF ${ws:-?}, TIMEOUT ${to:-?}; rotation ${r2:-?}; obssoak's ${r1:-?})"

# QUERY_DV_TIMINGS output as v4l2-ctl prints it, for the mode parser and
# the relock (the driver reports 59.94 as the 60 Hz clock with the flag)
q1080() {	# flags line
	printf '\t%s\n' 'Active width: 1920' 'Active height: 1080' 'Total width: 2200' 'Total height: 1125' \
		'Frame format: progressive' 'Polarities: +vsync +hsync' 'Pixelclock: 148500000 Hz (60.00 frames per second)' \
		'Horizontal frontporch: 88' 'Horizontal sync: 44' 'Horizontal backporch: 148' 'Vertical frontporch: 4' \
		'Vertical sync: 5' 'Vertical backporch: 36' 'Standards: CTA-861, DMT' "Flags: $1" 'CTA-861 VIC: 16'
}
q720() {
	printf '\t%s\n' 'Active width: 1280' 'Active height: 720' 'Total width: 1650' 'Total height: 750' \
		'Frame format: progressive' 'Pixelclock: 74250000 Hz (60.00 frames per second)' \
		'Flags: framerate can be reduced by 1/1.001, CE-video, has CTA-861 VIC' 'CTA-861 VIC: 4'
}
q720r() {	# 720p59.94 as the driver reports it: the 60 Hz clock and the flag
	printf '\t%s\n' 'Active width: 1280' 'Active height: 720' 'Total width: 1650' 'Total height: 750' \
		'Frame format: progressive' 'Pixelclock: 74250000 Hz (59.94 frames per second)' \
		'Flags: framerate can be reduced by 1/1.001, framerate is reduced by 1/1.001, CE-video, has CTA-861 VIC' \
		'CTA-861 VIC: 4'
}
# the lock on the 24 h host soak's stale record (2026-11-28 17:43:27Z,
# spec/hdmi-it6805.md 7.8, open question 45): 1650x745 with vsync and vfp
# 0, the pixel clock from the FPGA's frame period, no CTA match
q1743() {
	printf '\t%s\n' 'Active width: 1280' 'Active height: 720' 'Total width: 1650' 'Total height: 745' \
		'Frame format: progressive' 'Polarities: -vsync -hsync' 'Pixelclock: 73693834 Hz (59.95 frames per second)' \
		'Horizontal frontporch: 110' 'Horizontal sync: 40' 'Horizontal backporch: 220' 'Vertical frontporch: 0' \
		'Vertical sync: 0' 'Vertical backporch: 25' 'Standards:' 'Flags:'
}
# v4l2-ctl 1.20 (EL9) spells it CEA; 720p59.94's totals with the 1000/1001
# clock and no flag; and with the flag, no VIC
q720cea() { q720r | sed 's/CTA-861 VIC: 4/CEA-861 VIC: 4/; s/has CTA-861 VIC/has CEA-861 VIC/'; }
q720noflag() { q720r | sed 's/Pixelclock: 74250000 Hz/Pixelclock: 74175824 Hz/; s/framerate is reduced by 1\/1.001, //'; }
q720novic() { q720r | grep -v 'VIC: 4'; }
Q60=$(q1080 'framerate can be reduced by 1/1.001, CE-video, has CTA-861 VIC')
Q5994=$(q1080 'framerate is reduced by 1/1.001, CE-video, has CTA-861 VIC')
Q720=$(q720)
Q720R=$(q720r)
Q1743=$(q1743)
Q720CEA=$(q720cea)
Q720NOFLAG=$(q720noflag)
Q720NOVIC=$(q720novic)
export Q60 Q5994 Q720 Q720R Q1743 Q720CEA Q720NOFLAG Q720NOVIC
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(sed -n '/^ds_mode_of() {/,/^}/p' "$1")
echo "60 $(ds_mode_of "$Q60")"
echo "5994 $(ds_mode_of "$Q5994")"
echo "720 $(ds_mode_of "$Q720")"
echo "720r $(ds_mode_of "$Q720R")"
echo "1743 $(ds_mode_of "$Q1743")"
echo "cea $(ds_mode_of "$Q720CEA")"
echo "none [$(ds_mode_of 'VIDIOC_QUERY_DV_TIMINGS: failed: Link has been severed')]"
EOF
)
check live-drvsoak-mode "$(grep -qx '60 1920x1080@60.00 2200x1125 16 148500000 0' <<< "$out" &&
	grep -qx '5994 1920x1080@59.94 2200x1125 16 148500000 1' <<< "$out" &&
	grep -qx '720 1280x720@60.00 1650x750 4 74250000 0' <<< "$out" &&
	grep -qx '720r 1280x720@59.94 1650x750 4 74250000 1' <<< "$out" &&
	grep -qx '1743 1280x720@59.95 1650x745 0 73693834 0' <<< "$out" &&
	grep -qx 'cea 1280x720@59.94 1650x750 4 74250000 1' <<< "$out" &&
	grep -qx 'none \[\]' <<< "$out"; echo $?)" \
	"($(tr '\n' ';' <<< "$out"))"

# The exact CTA mode (ds_mode_ok): each mode's own timings pass; the 17:43
# stale lock (negative control: its 59.95 Hz is within rate_is of 59.94,
# its totals and VIC are not 720p59.94's), the other rate, the clock
# without the flag, a lock without the VIC and another size fail
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(for f in ds_mode_of ds_cta ds_mode_ok rate_is; do sed -n "/^$f() {/,/^}/p" "$1"; done)
ok() { if ds_mode_ok "$(ds_mode_of "$2")" "$3" "$4"; then echo "$1 ok"; else echo "$1 no"; fi; }
ok 60 "$Q60" 1920x1080 60
ok 5994 "$Q5994" 1920x1080 59.94
ok 720r "$Q720R" 1280x720 59.94
ok 720 "$Q720" 1280x720 60
ok cea "$Q720CEA" 1280x720 59.94
ok stale "$Q1743" 1280x720 59.94
ok rate "$Q60" 1920x1080 59.94
ok noflag "$Q720NOFLAG" 1280x720 59.94
ok novic "$Q720NOVIC" 1280x720 59.94
ok size "$Q720R" 1920x1080 59.94
ok empty "" 1280x720 59.94
EOF
)
cta_ok=0
for c in 60 5994 720r 720 cea; do grep -qx "$c ok" <<< "$out" || cta_ok=1; done
for c in stale rate noflag novic size empty; do grep -qx "$c no" <<< "$out" || cta_ok=1; done
check live-drvsoak-cta "$cta_ok" "($(tr '\n' ';' <<< "$out"))"

# The relock (negative control: over the budget), with made-up lock
# windows (ms from the step) and short budgets: a lock in time passes; one
# after the budget, none, one in another mode and a res-* lock after its
# own budget fail; a lock that did not hold DS_STABLE s does not count
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(for f in ds_mode_of ds_cta ds_mode_ok ds_time_to_mode ds_relock rate_is query; do
	sed -n "/^$f() {/,/^}/p;/^$f() {.*}$/p" "$1"; done)
DS_STABLE=1 DS_BUDGET=2 DS_BUDGET_RES=1 DS_WAIT=3 DS_NOTE="" vdev=/dev/v4l/by-path/made-up
result() { echo "R $1 $2 $3"; }
check() { if [ "$2" = 0 ]; then result "$1" PASS "$3"; else result "$1" FAIL "$3"; fi; }
vm() {	# QUERY_DV_TIMINGS: $Q while the time since DS_T0 is in a window of WIN
	local ms w
	case $1 in *--query-dv-timings*) ;; *) return 1 ;; esac
	ms=$((($(date +%s%N) - DS_T0) / 1000000))
	for w in $WIN; do
		[ "$ms" -ge "${w%-*}" ] && [ "$ms" -lt "${w#*-}" ] && { printf '%s\n' "$Q"; return 0; }
	done
	return 1
}
run() {	# case, change, mode, rate, timings, windows
	DS_MODE=$3 DS_RATE=$4 Q=$5 WIN=$6
	DS_T0=$(date +%s%N)
	echo "$1 $(ds_relock "t-$1" "$2" | sed 's/^R t-[a-z]*-relock //')"
}
run intime rate-59.94 1920x1080 59.94 "$Q5994" "300-99999"
run late rate-59.94 1920x1080 59.94 "$Q5994" "2500-99999"
run never rate-59.94 1920x1080 59.94 "$Q5994" ""
run othermode rate-59.94 1920x1080 59.94 "$Q60" "0-99999"
run reslate res-720p 1280x720 60 "$Q720" "1500-99999"
run flap rate-59.94 1920x1080 59.94 "$Q5994" "100-600 1000-99999"
run stale sleep 1280x720 59.94 "$Q1743" "300-99999"
run good sleep 1280x720 59.94 "$Q720R" "300-99999"
EOF
)
ms() { sed -n "s/^$1 [A-Z]* (locked in [^ ]* \([0-9]*\) ms after.*/\1/p" <<< "$out"; }
check live-drvsoak-relock "$(grep -q '^intime PASS ' <<< "$out" && [ "$(ms intime)" -ge 300 ] && [ "$(ms intime)" -lt 500 ] &&
	grep -q '^late FAIL (locked in 1920x1080@59.94 25[0-9][0-9] ms after .*budget 2 s' <<< "$out" &&
	grep -q '^never FAIL (no lock in 1920x1080@59.94 that held 1 s within 3 s' <<< "$out" &&
	grep -q '^othermode FAIL (no lock in 1920x1080@59.94 .*QUERY_DV_TIMINGS now: 1920x1080@60.00' <<< "$out" &&
	grep -q '^reslate FAIL (locked in 1280x720@60 15[0-9][0-9] ms after .*budget 1 s' <<< "$out" &&
	grep -q '^flap PASS ' <<< "$out" && [ "$(ms flap)" -ge 1000 ] && [ "$(ms flap)" -lt 1200 ] &&
	grep -q '^stale FAIL (no lock in 1280x720@59.94 that held 1 s within 3 s.*QUERY_DV_TIMINGS now: 1280x720@59.95 1650x745 0 73693834 0' <<< "$out" &&
	grep -q '^good PASS ' <<< "$out"; echo $?)" \
	"($(cut -c1-110 <<< "$out" | tr '\n' ';'))"

# A segment's capture through ds_capture and the real live-av.py, on a
# made-up gc573-aud -V -P capture of avsync.sh --pattern at 1080p60 (20 s:
# a flash and a burst a second, 1 kHz left and 2 kHz right, 30 ms late):
# it passes; with one frame lost (negative control: a sequence gap, the
# interval two periods) video and exact fail; without the samples the
# checker dies and gives no RESULT line, and without gc573-aud's own
# RESULT line (exit 1) the capture fails (negative controls: a missing
# RESULT line)
syn=$(mktemp -d)
python3 - "$syn" 20 <<'EOF' 2>&1
import sys
import numpy as np
d, secs = sys.argv[1], float(sys.argv[2])
RATE, FPS = 48000, 60.0
t0 = 10 ** 12			# ns, the first sample's time
n = int(secs * RATE)
x = np.zeros((n, 2), dtype='<i2')
v = []
k = 0
while True:
    ts = t0 + 4_000_000 + round(k * 1e9 / FPS)
    if (ts - t0) / 1e9 > secs - 0.05:
        break
    v.append((k, ts, 235 if k % 60 == 30 else 16, k % 65536))
    k += 1
tt = np.arange(800) / RATE
for _, ts, y, _ in v:
    s0 = round(((ts - t0) / 1e9 + 0.030) * RATE)
    if y > 128 and s0 + 800 <= n:
        x[s0:s0 + 800, 0] = np.round(12000 * np.sin(2 * np.pi * 1000 * tt))
        x[s0:s0 + 800, 1] = np.round(12000 * np.sin(2 * np.pi * 2000 * tt))
x.tofile(f'{d}/syn.raw')
al = [(t0 + round(hw * 1e9 / RATE), f'A frames={hw} hw={hw} ts_ns={t0 + round(hw * 1e9 / RATE)} peak=0,0')
      for hw in range(480, n + 1, 480)]
vl = [(ts, f'V seq={s} ts_ns={ts} y={y} c={c}') for s, ts, y, c in v]


def write(name, vlines, last=True):
    with open(f'{d}/{name}.txt', 'w') as f:
        f.write('PARAMS pcm=made-up rate=48000 channels=2 period=480 buffer=9600\n')
        for _, line in sorted(al + vlines):
            f.write(line + '\n')
        if last:
            f.write(f'RESULT audio frames={n} secs={secs:.3f} rate=48000.000 xruns=0\n')


write('syn', vl)
write('gap', [e for e in vl if not e[1].startswith('V seq=600 ')])
write('nores', vl, last=False)


# two torn frames (gc573-aud -P's ct and cb, the bits' top and bottom
# rows): 300 across the source's scanout (the older frame above, bottom -
# top +1), 900 as a buffer the card wrote into after its dequeue would read
# (frame 904 above 900: -4)
def tear(e):
    s = int(e[1].split()[1][4:])
    if s in (300, 900):
        return (e[0], e[1].replace(f' c={s}', f" c=-1 ct={299 if s == 300 else 904} cb={s}"))
    return e


write('torn', [tear(e) for e in vl])
# a capture read while gc573-aud still wrote it (the G5 avsync step of
# 2d7a3fa, cut by the run's stop): the file ends inside a V line, with no
# RESULT line; and one with no A line at all
with open(f'{d}/syn.txt') as f:
    t = f.read()
cut = t[:t.rindex('V seq=1100 ')]
cut += [ln for ln in t[len(cut):].splitlines() if ln.startswith('V seq=1100 ')][0].split(' y=')[0]
with open(f'{d}/cut.txt', 'w') as f:
    f.write(cut)
with open(f'{d}/noaud.txt', 'w') as f:
    f.write('PARAMS pcm=made-up rate=48000 channels=2 period=480 buffer=9600\n')
EOF
cp "$here/live-av.py" "$syn/"
# live-av.py itself on those two (negative controls: a FAIL, no traceback)
# and on the clean capture (no lines FAIL)
lav=""
for c in syn cut noaud; do
	o=$(cd "$syn" && python3 live-av.py "$c.txt" syn.raw 2>&1)
	lav+="$c rc=$? tb=$(grep -c Traceback <<< "$o") $(grep -E '^RESULT (lines|duration)' <<< "$o" | tr '\n' ' ')
"
done
check live-av-cut "$(grep -qE '^syn rc=0 tb=0 RESULT duration +PASS' <<< "$lav" && ! grep -q '^syn .*RESULT lines' <<< "$lav" &&
	grep -qE "^cut rc=1 tb=0 RESULT lines +FAIL \(1 A or V line that do not parse, the first 'V seq=1100 ts_ns=[0-9]+': a capture cut short\)" <<< "$lav" &&
	grep -qE '^noaud rc=1 tb=0 RESULT duration +FAIL \(0 audio reads: no capture to judge\)' <<< "$lav"; echo $?)" \
	"($(tr '\n' ';' <<< "$lav" | cut -c1-400))"
# INFO torn: the made-up torn frames' parts, the scanout's +1 and the
# dequeued buffer's -4 (NOT +1); none in the clean capture
lt=$(cd "$syn" && python3 live-av.py torn.txt syn.raw 2>&1 | grep '^INFO torn')
ls=$(cd "$syn" && python3 live-av.py syn.txt syn.raw 2>&1 | grep '^INFO torn')
check live-av-torn "$([[ $lt == *'2 frames with an unreadable counter, 2 with both parts read: bottom - top -4: 1, +1: 1; 0 with a part unreadable too; NOT +1: 1 '* ]] &&
	[[ $ls == *'no frame with an unreadable counter' ]]; echo $?)" "(torn: ${lt:-none}; clean: ${ls:-none})"
out=$(bash -s "$LIVE" "$syn" <<'EOF' 2>&1
. <(for f in ds_capture ds_counters av_results aud_dbg aud_stat vid_counters; do
	sed -n "/^$f() {/,/^}/p;/^$f() {.*}$/p" "$1"; done)
W=$2 dbgdir=/made-up vdev=/dev/v4l/by-path/made-up pcm=hw:made-up DS_MODE=1920x1080 DS_RATE=60
result() { echo "R $1 $2 $3"; }
check() { if [ "$2" = 0 ]; then result "$1" PASS "$3"; else result "$1" FAIL "$3"; fi; }
AUD=$(printf '%s\n' 'state idle' \
	'periods 1000 silent 0 filled 0 pauses 0 starts 3 restarts 0 stops 3 stop_missing 0 stop_settled 0' \
	'order 0 bad_done 0 stale 0 late 0 interval_us 9000..11000')
VID='stream: running 0 live 0 input_restarts 2 input_stops 1 input_holds 0 held 0'
vm() {
	case $1 in
	"sudo $W/gc573-aud "*)
		cp "$W/$SYN.txt" "$W/ds.txt"
		[ "$RAW" = 0 ] || cp "$W/syn.raw" "$W/ds.raw"
		return "$RC" ;;
	"sudo cat $dbgdir/audio") printf '%s\n' "$AUD" ;;
	"sudo cat $dbgdir/video") printf '%s\n' "$VID" ;;
	*) bash -c "$1" ;;
	esac
}
SYN=syn RAW=1 RC=0 ds_capture ds1-syn 20
SYN=gap RAW=1 RC=0 ds_capture ds1-gap 20
SYN=syn RAW=0 RC=0 ds_capture ds1-dead 20
SYN=nores RAW=1 RC=1 ds_capture ds1-nores 20
EOF
)
rm -rf "$syn"
r() { grep -c "^R ds1-$1-[a-z]* $2 " <<< "$out"; }
check live-drvsoak-capture "$([ "$(r syn PASS)" = 11 ] && [ "$(r syn FAIL)" = 0 ]; echo $?)" \
	"(the made-up capture: $(r syn PASS) PASS, $(r syn FAIL) FAIL of capture, live-av.py's 9 and counters; $(grep -E '^R ds1-syn-(exact|avsync) ' <<< "$out" | cut -c1-120 | tr '\n' ';'))"
check live-drvsoak-gap "$(grep -q '^R ds1-gap-video FAIL .*1 sequence gaps' <<< "$out" &&
	grep -q '^R ds1-gap-exact FAIL (the driver: 1 sequence gaps' <<< "$out" && [ "$(r gap FAIL)" = 2 ]; echo $?)" \
	"(one frame lost: $(grep -E '^R ds1-gap-[a-z]* FAIL' <<< "$out" | cut -c1-110 | tr '\n' ';'))"
check live-drvsoak-noresult "$(grep -q '^R ds1-dead-check FAIL (the checker gave no RESULT line: .*No such file' <<< "$out" &&
	[ "$(r dead PASS)" = 2 ] && grep -q '^R ds1-nores-capture FAIL (20 s of 1920x1080@60, exit 1' <<< "$out"; echo $?)" \
	"($(grep -E '^R ds1-(dead-check|nores-capture) ' <<< "$out" | cut -c1-140 | tr '\n' ';'))"

# The stops count (negative control: not 0) and the counters over a
# capture (late, a video restart, unreadable)
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(for f in ds_stops ds_counters aud_stat; do sed -n "/^$f() {/,/^}/p;/^$f() {.*}$/p" "$1"; done)
DS_STOPS=/made-up/stops
result() { echo "R $1 $2 $3"; }
check() { if [ "$2" = 0 ]; then result "$1" PASS "$3"; else result "$1" FAIL "$3"; fi; }
calls=$(mktemp)
vm() {	# called in a subshell ($(...)): the calls counted in a file
	echo >> "$calls"
	case $STOPS in
	later) [ "$(wc -l < "$calls")" -gt 3 ] && echo 0 || echo 1 ;;
	none) return 1 ;;
	*) echo "$STOPS" ;;
	esac
}
for c in zero:0 one:1 later:later none:none; do
	: > "$calls"
	STOPS=${c#*:} ds_stops "${c%:*}"
done
a() { printf 'periods %s silent 0 filled 0 pauses 0 starts 3 restarts 0 stops 3 stop_missing 0 stop_settled 0\norder 0 bad_done 0 stale 0 late %s interval_us 1..2\n' "$1" "$2"; }
v='input_restarts 2 input_stops 1 input_holds 0'
ds_counters same "$(a 100 0)" "$(a 900 0)" "$v" "$v"
ds_counters late "$(a 100 0)" "$(a 900 1)" "$v" "$v"
ds_counters restart "$(a 100 0)" "$(a 900 0)" "$v" 'input_restarts 3 input_stops 1 input_holds 0'
ds_counters unread "$(a 100 0)" "" "$v" "$v"
rm -f "$calls"
EOF
)
check live-drvsoak-stops "$(grep -q '^R zero-stops PASS (debugfs gc573/stops 0)' <<< "$out" &&
	grep -q '^R one-stops FAIL (debugfs gc573/stops 1 after 5 s' <<< "$out" &&
	grep -q '^R later-stops PASS (debugfs gc573/stops 0 after 600 ms)' <<< "$out" &&
	grep -q '^R none-stops FAIL (debugfs gc573/stops could not be read)' <<< "$out"; echo $?)" \
	"($(grep -- '-stops ' <<< "$out" | cut -c1-80 | tr '\n' ';'))"
check live-drvsoak-counters "$(grep -q '^R same-counters PASS (audio: periods +800 ' <<< "$out" &&
	grep -q '^R late-counters FAIL .* late +1;' <<< "$out" &&
	grep -q '^R restart-counters FAIL .*video input_restarts 2 .* -> input_restarts 3' <<< "$out" &&
	grep -q '^R unread-counters FAIL .*late unreadable;' <<< "$out"; echo $?)" \
	"($(grep -- '-counters ' <<< "$out" | cut -c1-90 | tr '\n' ';'))"

# The stream across a change (gc573-cap -X -r) on made-up output, with
# negative controls: a sleep with only its loss under the stream, a DQBUF
# error where the stream carries on, none where other timings must end it,
# a hold too short, DMA outside the queued images, an event where the
# driver does nothing, no RESULT line (a dead gc573-cap), and a restart
# with an interval off or in another size
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(for f in ds_xkind ds_xjudge; do sed -n "/^$f() {/,/^}/p" "$1"; done)
result() { echo "R $1 $2 $3"; }
check() { if [ "$2" = 0 ]; then result "$1" PASS "$3"; else result "$1" FAIL "$3"; fi; }
x() {	# key=value changes to a RESULT change line; then LOCK and the restart
	local l kv
	l='fmt=YUYV 1920x1080 frames=900 event_ms=3010 events=2 last_event_ms=11200 frames_after_event=420'
	l+=' frames_after_last_event=300 last_frame_ms=16190 dqbuf_error_ms=-1 held_blocks_changed=0'
	l+=' held_tail_words_changed=0 tails_changed=0'
	for kv in "$@"; do l=$(sed -E "s/(^| )${kv%%=*}=[^ ]*/\1$kv/" <<< "$l"); done
	echo 'INFO change: streaming YUYV 1920x1080, buffer 3 held back, tails 0 bytes'
	echo "RESULT change $l"
	echo "LOCK after_ms=5 ${XM:-1920x1080}p pixelclock=148500000 flags=0x6 vic=16 fps=60.0000 tpf=1/60 h=88/44/148 v=4/5/36 pol=0x3"
	echo "RESULT capture fmt=YUYV ${XM:-1920x1080} frames=60 seq_gaps=0 err_flags=0 ivl_ms_mean=16.667 min=16.500 max=${XMAX:-16.800} ch0_bytes=4147200 distinct_frames=60"
}
DS_MODE=1920x1080 DS_RATE=60 DS_XSECS=45 XM="" XMAX=""
ds_xjudge cok sleep "$(x)" 0
ds_xjudge c1ev sleep "$(x events=1)" 0
ds_xjudge r1ev rate-59.94 "$(x events=1)" 0
ds_xjudge cerr sleep "$(x dqbuf_error_ms=12000)" 0
ds_xjudge cdma sleep "$(x held_blocks_changed=4; echo 'FAIL change: DMA outside the queued images')" 1
DS_MODE=1280x720 XM=1280x720
ds_xjudge eok res-720p "$(x last_event_ms=5000 dqbuf_error_ms=6050 frames_after_last_event=0)" 0
ds_xjudge ecarry res-720p "$(x last_event_ms=5000)" 0
ds_xjudge eshort res-720p "$(x last_event_ms=5000 dqbuf_error_ms=5300)" 0
DS_MODE=1920x1080 XM="" DS_XSECS=10
ds_xjudge nok edid-same "$(x events=0 event_ms=-1 last_event_ms=-1 frames_after_event=0 frames_after_last_event=0 frames=597 last_frame_ms=9990
	echo 'FAIL change: no SOURCE_CHANGE within 10 s')" 1
ds_xjudge nevent edid-same "$(x events=1 frames=597 last_frame_ms=9990)" 0
# the poison step's persistent-held: a lock that holds through a gap
ds_xjudge gok gap "$(x events=0 event_ms=-1 last_event_ms=-1 frames_after_event=0 frames_after_last_event=0 frames=597 last_frame_ms=9990
	echo 'FAIL change: no SOURCE_CHANGE within 10 s')" 1
ds_xjudge gloss gap "$(x events=2 last_event_ms=6400 frames=500 last_frame_ms=9990)" 0
ds_xjudge gerr gap "$(x events=1 last_event_ms=4100 dqbuf_error_ms=5200 frames=250 last_frame_ms=5200)" 0
DS_XSECS=45
ds_xjudge dead sleep 'gc573-cap: VIDIOC_STREAMON: Device or resource busy' 2
XMAX=40.000
ds_xjudge rivl sleep "$(x)" 0
XMAX="" XM=1280x720
ds_xjudge rsize sleep "$(x)" 0
EOF
)
x() { grep -q "^R $1-$2 $3 " <<< "$out"; }
check live-drvsoak-xstream "$(x cok stream PASS && x cok restart PASS && x c1ev stream FAIL && x r1ev stream PASS &&
	x cerr stream FAIL && x cdma stream FAIL &&
	x eok stream PASS && x eok restart PASS && x ecarry stream FAIL && x eshort stream FAIL &&
	x nok stream PASS && x nok restart PASS && x nevent stream FAIL &&
	x gok stream PASS && ! grep -q '^R gok-restart ' <<< "$out" && x gloss stream FAIL && x gerr stream FAIL &&
	x dead stream FAIL && x dead restart FAIL && x rivl stream PASS && x rivl restart FAIL &&
	x rsize restart FAIL; echo $?)" \
	"($(grep -E '^R [a-z0-9]+-(stream|restart) ' <<< "$out" | awk '{ printf "%s %s; ", $2, $3 }'))"

# The run's memory verdict on made-up sampler lines: flat passes;
# SUnreclaim growing 3 MB from minute 5 fails; two samples are too few
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(sed -n '/^ds_memory_verdict() {/,/^}/p' "$1")
s() {	# samples, SUnreclaim growth per sample from the 6th (kB)
	local i
	for i in $(seq "$1"); do
		echo "$((1000 + i * 60)) 900000 200000 $((100000 + (i > 6 ? (i - 6) * $2 : 0))) $((i * 3)) $((i * 2)) $((i * 100)):$((i * 900))"
	done
}
ds_memory_verdict "$(s 12 0)" 100 4 > /dev/null; echo "flat $?"
ds_memory_verdict "$(s 12 500)" 100 4 > /dev/null; echo "grow $?"
ds_memory_verdict "$(s 2 0)" 100 4 > /dev/null; echo "few $?"
EOF
)
check live-drvsoak-memory "$(grep -qx 'flat 0' <<< "$out" && grep -qx 'grow 1' <<< "$out" &&
	grep -qx 'few 1' <<< "$out"; echo $?)" "($(tr '\n' ';' <<< "$out"))"

# The memory sampler's samples land inside a segment's capture: each at
# DS_SAMPLE_AT + k * DS_SAMPLE_EVERY from the soak's start, at a phase in
# its segment of 30 s (a capture had started by +29 s in every segment of
# G6 of daedff8, a sleep segment's the latest) to DS_MARGIN before its end,
# at 600/60 (G6) and 1800/180 (the kernel soaks). Negative control: from
# +0 (as G6 of daedff8 sampled, at 600/60 never during a capture) they do
# not. And the sampler itself, run here without sudo for 5.5 s with
# samples from 1 s every 2 s, writes them on the clock: at +1, +3 and +5 s
at=$(sed -n 's/^DS_SAMPLE_AT=\([0-9]*\).*/\1/p' "$LIVE")
se=$(sed -n 's/^DS_SAMPLE_EVERY=\([0-9]*\).*/\1/p' "$LIVE")
mg=$(sed -n 's/^DS_MARGIN=\([0-9]*\).*/\1/p' "$LIVE")
phases() {	# AT SECS EVERY: "ok" if every sample is inside a capture, else the first one not
	local t
	for ((t = $1; t < $2; t += se)); do
		if [ $((t % $3)) -lt 30 ] || [ $((t % $3)) -ge $(($3 - mg)) ]; then
			echo "no (+$t s, $((t % $3)) s into its segment)"
			return
		fi
	done
	echo ok
}
p1=$(phases "${at:-0}" 600 60) p2=$(phases "${at:-0}" 1800 180) p0=$(phases 0 600 60)
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(sed -n '/^ds_sampler_start() {/,/^}/p' "$1")
vm() { local c=${1//sudo nohup /}; bash -c "${c//sudo /}"; }
W=$(mktemp -d) DS_SAMPLE_AT=1 DS_SAMPLE_EVERY=2
t0=$(date +%s)
ds_sampler_start
sleep 5.5
kill "$(cat "$W/ds-sampler.pid")"
awk -v t0="$t0" 'NF >= 7 { printf "%d ", $1 - t0 }' "$W/ds-mem.txt"
rm -rf "$W"
EOF
)
check live-drvsoak-sampler "$([ "$p1" = ok ] && [ "$p2" = ok ] && [ "$p0" != ok ] &&
	[[ $out =~ ^[12]\ [34]\ [56]\ ?$ ]]; echo $?)" \
	"(from +${at:-?} s every ${se:-?} s, margin ${mg:-?} s: 600/60 $p1, 1800/180 $p2; from +0 at 600/60: $p0; the sampler from 1 s every 2 s, its samples at +: ${out:-none})"

# ---- the lock-time recheck (spec/hdmi-it6805.md 7.8, open question 45) ----
# ds_reentry on made-up counters and kernel logs: a re-entry is the Q45
# case (INFO, LR_EXPECT counts it) only at a sleep whose signal bit stayed
# set through the off, one re-entry whose line comes after the output
# came back, and the relock to the exact mode. Negative controls: the
# signal dropped, the re-entry before the return, two re-entries, a
# change that is not a sleep, no relock: each fails with status 1
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(for f in ds_reentry lr_delta lr_lines; do sed -n "/^$f() {/,/^}/p;/^$f() {.*}$/p" "$1"; done)
result() { echo "R $1 $2 $3"; }
DS_MODE=1280x720 DS_RATE=59.94
RE='[  812.250001] gc573 0000:06:00.0: IT6805: at the lock: the input reads 1280x720p total 1650x750 HDMI, the entry measured 1280x720p total 1650x745 DVI: stable entry again'
kmsg_since() {	# $LOG: "before" puts the re-entry before the -on mark, "two" twice after it
	echo '[  800.000000] gc573-live: x-off'
	[ "$LOG" != before ] || echo "$RE"
	echo '[  808.000000] gc573-live: x-on'
	[ "$LOG" = before ] || echo "$RE"
	[ "$LOG" != two ] || echo "$RE"
}
run() {	# case, change, lr before, lr after, relocked, signal set, signal clear, log
	local rc
	LR_EXPECT=0 DS_SIG1=$6 DS_SIG0=$7 LOG=$8
	ds_reentry x "$2" "$3" "$4" "$5" > /tmp/gc573-llc-re.txt
	rc=$?
	echo "$1 rc=$rc expect=$LR_EXPECT $(grep -oE 'INFO x-q45|R x-reentry FAIL \(.*' /tmp/gc573-llc-re.txt | tr '\n' ' ')"
}
run q45 sleep '10 0' '12 1' 1 34 0 after
run dropped sleep '10 0' '12 1' 1 3 31 after
run early sleep '10 0' '12 1' 1 34 0 before
run two sleep '10 0' '13 2' 1 34 0 two
run rate rate-60 '10 0' '12 1' 1 34 0 after
run norelock sleep '10 0' '12 1' 0 34 0 after
run zero sleep '10 0' '12 0' 1 34 0 after
run nocounters sleep '' '' 1 34 0 after
rm -f /tmp/gc573-llc-re.txt
EOF
)
q() { grep -E "^$1 rc=$2 expect=$3 ${4:-}" <<< "$out" > /dev/null; }
check live-q45-reentry "$(q q45 0 1 'INFO x-q45' && q dropped 1 0 'R x-reentry FAIL .*signal bit not set' &&
	q early 1 0 'R x-reentry FAIL .*before the output came back' && q two 1 0 'R x-reentry FAIL .*2 re-entries' &&
	q rate 1 0 'R x-reentry FAIL .*not a sleep' && q norelock 1 0 'R x-reentry FAIL .*no relock' &&
	q zero 0 0 && ! grep -q '^zero .*R x-' <<< "$out" && q nocounters 0 0 &&
	! grep -q '^nocounters .*R x-' <<< "$out"; echo $?)" "($(cut -c1-90 <<< "$out" | tr '\n' ';'))"

# lr_control, the no-spurious control after each step: the step's own
# re-entries pass; one more (negative control), counters that can no
# longer be read, and a re-entry after a module reload fail (status 1).
# With debugfs hdmi locks it reports the checks per lock: 2 alone, 4 with
# its NOTE (above 3), none without a lock, those since a reload; nothing
# without the counter
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(for f in lr_control lr_delta lr_per_lock; do sed -n "/^$f() {/,/^}/p;/^$f() {.*}$/p" "$1"; done)
result() { echo "R $1 $2 $3"; }
LR_CHECKS=0 LR_OWN=0 LR_STEPS=0
run() { LR_EXPECT=$4; lr_control s "$2" "$3" > /tmp/gc573-llc-lr.txt; echo "$1 rc=$? $(grep -c '^R lock-reentries FAIL' /tmp/gc573-llc-lr.txt)"; }
run own '5 1' '9 2' 1
run none '5 1' '9 1' 0
run extra '5 1' '9 3' 1
run gone '5 1' '' 0
run reload '50 4' '3 0' 0
run reloadre '50 4' '3 1' 0
per() { LR_EXPECT=0; lr_control s "$2" "$3" "$4" "$5" | sed -n "s/^  INFO s-recheck /$1 /p"; }
per two '5 1' '9 1' 10 12
per four '5 1' '9 1' 10 11
per zero '5 1' '6 1' 10 10
per reload '50 4' '6 0' 10 3
per nocounter '5 1' '9 1' '' ''
echo "totals $LR_CHECKS $LR_OWN $LR_STEPS ${LR_LOCKS:-} ${LR_LCHECKS:-}"
rm -f /tmp/gc573-llc-lr.txt
EOF
)
check live-lr-control "$(grep -qx 'own rc=0 0' <<< "$out" && grep -qx 'none rc=0 0' <<< "$out" &&
	grep -qx 'extra rc=1 1' <<< "$out" && grep -qx 'gone rc=1 1' <<< "$out" &&
	grep -qx 'reload rc=0 0' <<< "$out" && grep -qx 'reloadre rc=1 1' <<< "$out" &&
	grep -qx "two lock-time checks +4, re-entries +0 (0 the step's own); locks +2, 2.0 checks per lock" <<< "$out" &&
	grep -qx "four lock-time checks +4, re-entries +0 (0 the step's own); locks +1, 4.0 checks per lock (NOTE: above 3)" <<< "$out" &&
	grep -qx "zero lock-time checks +1, re-entries +0 (0 the step's own); locks +0" <<< "$out" &&
	grep -qx "reload lock-time checks +6, re-entries +0 (0 the step's own); locks +3, 2.0 checks per lock" <<< "$out" &&
	grep -qx "nocounter lock-time checks +4, re-entries +0 (0 the step's own)" <<< "$out"; echo $?)" \
	"($(tr '\n' ';' <<< "$out"))"

# The poison step's lock lines: only 720p59.94's CTA lock is good; the
# 17:43 lock on the stale record (DVI, the record's clock) and another
# mode's are not
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(sed -n "/^ps_bad_locks() {/,/^}/p" "$1")
good='[ 1.0] gc573 0000:06:00.0: HDMI: locked: 1280x720p, 74250000 Hz pixel clock x 1000/1001, frame period 0x1973d2 (59.950 Hz), RGB, full range; FPGA 1004 0x3 1008 0x500 100c 0x2d0'
stale='[ 2.0] gc573 0000:06:00.0: HDMI: locked: 1280x720p, 73693834 Hz pixel clock, frame period 0x1973d2 (59.950 Hz), DVI, RGB, full range; FPGA 1004 0x3 1008 0x500 100c 0x2d0'
hd='[ 3.0] gc573 0000:06:00.0: HDMI: locked: 1920x1080p, 148500000 Hz pixel clock, frame period 0x196dad (60.006 Hz), RGB, full range; FPGA 1004 0x3 1008 0x780 100c 0x438'
echo "good $(ps_bad_locks "$good")"
echo "stale $(ps_bad_locks "$good
$stale")"
echo "hd $(ps_bad_locks "$hd")"
echo "none $(ps_bad_locks 'IT6805: stable')"
EOF
)
check live-poison-locks "$(grep -qx 'good 0' <<< "$out" && grep -qx 'stale 1' <<< "$out" &&
	grep -qx 'hd 1' <<< "$out" && grep -qx 'none 0' <<< "$out"; echo $?)" "($(tr '\n' ';' <<< "$out"))"

# ---- the run's module, and a stop ----
# module_check: the loaded srcversion against the built one; a difference
# fails (negative control), and passes with GC573_LIVE_LOADED_OK=1 as a NOTE
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(sed -n "/^module_check() {/,/^}/p" "$1")
VMDIR=gc573-driver
module_check AAA AAA; echo "same rc=$?"
module_check AAA BBB; echo "differ rc=$?"
GC573_LIVE_LOADED_OK=1 module_check AAA BBB; echo "ok rc=$?"
module_check "" BBB; echo "none rc=$?"
EOF
)
check live-module-check "$(grep -qx 'same rc=0' <<< "$out" && grep -qx 'differ rc=1' <<< "$out" &&
	grep -q '^the loaded gc573 (srcversion AAA) is not the one in ~/gc573-driver (BBB): reload it' <<< "$out" &&
	grep -qx 'ok rc=0' <<< "$out" && grep -q '^NOTE the loaded gc573 (srcversion AAA)' <<< "$out" &&
	grep -qx 'none rc=1' <<< "$out" && [ "$(grep -c 'rc=' <<< "$out")" = 4 ] &&
	[ "$(grep -c '^NOTE\|^the loaded' <<< "$out")" = 3 ]; echo $?)" "($(tr '\n' ';' <<< "$out" | cut -c1-300))"

# A stop: a made-up run with live.sh's shape (its steps in the subshell of
# { ...; } | tee, run_stop first in the EXIT trap) and live.sh's own
# run_tree, run_tools_off and run_stop, the VM stubbed (run_where). A TERM
# to the run's PID in the first step's sleep: no later step's header or
# player start, the subshell and its child gone, the trap run, our tools
# sent TERM once and nothing harder. Tools that do not exit (negative
# control) are reported after RUN_TOOLS_WAIT and left as they are. A
# normal end stops nothing. And live.sh has that shape: the subshell's PID
# written at its start and removed at its end, run_stop first in each
# EXIT trap, the module checked
st=$(mktemp -d)
cat > "$st/run.sh" <<'EOF'
. <(for f in run_tree run_tools_off run_stop; do sed -n "/^$f() {/,/^}/p" "$LIVE"; done)
RUN_SUBFILE=$ST/sub RUN_TOOLS_WAIT=${WAIT:-20} W=/tmp/gc573-llc-made-up LOCAL=0 VM=made-up
ev() { echo "ev $*" >> "$ST/ev"; }
run_where() {
	echo "$1" >> "$ST/where"
	case $1 in
	*pkill*) return 0 ;;
	*pgrep*) [ -z "${STUCK:-}" ] || echo "4321 sudo /tmp/gc573-llc-made-up/gc573-aud -t 600" ;;
	esac
}
trap 'run_stop; echo trap >> "$ST/trap"' EXIT
{
	echo "$BASHPID" > "$RUN_SUBFILE"
	cp "$RUN_SUBFILE" "$ST/subpid"
	echo "## one"
	sleep "${STEP:-30}" &
	echo $! > "$ST/child"
	sleep "${STEP:-30}"
	echo "## two"
	echo "player start"
	rm -f "$RUN_SUBFILE"
} 2>&1 | tee "$ST/log" > /dev/null
EOF
cnt() { if [ -f "$2" ]; then grep -c -E -- "$1" "$2"; else echo 0; fi; }
gone() { if kill -0 "$(cat "$1" 2>/dev/null)" 2>/dev/null; then echo alive; else echo gone; fi; }
stop_case() {	# $1 tag, $2 the TERM's delay (empty: none); env STUCK, WAIT, STEP
	local p
	rm -f "$st"/log "$st"/ev "$st"/where "$st"/trap "$st"/child "$st"/subpid "$st"/err
	ST=$st LIVE=$LIVE bash "$st/run.sh" 2> "$st/err" &
	p=$!
	if [ -n "$2" ]; then
		sleep "$2"
		kill -TERM "$p"
	fi
	wait "$p"
	sleep 0.3
	echo "$1 one=$(cnt '^## one' "$st/log") two=$(cnt '^## two' "$st/log") player=$(cnt 'player start' "$st/log") sub=$(gone "$st/subpid") child=$(gone "$st/child") trap=$(cnt trap "$st/trap") term=$(cnt 'pkill -TERM' "$st/where") hard=$(cnt 'KILL|kill -9' "$st/where") left=$(cnt 'still running .* left as it is' "$st/err")"
}
out=$(STEP=30 stop_case term 1
	STEP=30 STUCK=1 WAIT=2 stop_case stuck 1
	STEP=0.2 stop_case normal "")
rm -rf "$st"
check live-stop "$(grep -qx 'term one=1 two=0 player=0 sub=gone child=gone trap=1 term=1 hard=0 left=0' <<< "$out" &&
	grep -qx 'stuck one=1 two=0 player=0 sub=gone child=gone trap=1 term=1 hard=0 left=1' <<< "$out" &&
	grep -qx 'normal one=1 two=1 player=1 sub=gone child=gone trap=1 term=0 hard=0 left=0' <<< "$out" &&
	grep -q '^	echo "$BASHPID" > "$RUN_SUBFILE"	# for run_stop$' "$LIVE" &&
	grep -q '^	rm -f "$RUN_SUBFILE"	# a normal end: nothing for run_stop$' "$LIVE" &&
	[ "$(grep -c "^	trap 'run_stop; " "$LIVE")" = 3 ] && [ "$(grep -c "^	trap '" "$LIVE")" = 3 ] &&
	grep -q 'module_check "$m_loaded" "$m_built" || ' "$LIVE"; echo $?)" "($(tr '\n' ';' <<< "$out"))"

# live-holders: card-holders.sh's exit 0 with the system sound service's
# line is INFO and a PASS, its exit 1 with a holder a FAIL (negative
# control), and nothing printed a PASS
out=$(bash -s "$LIVE" <<'EOF' 2>&1
. <(sed -n '/^holders_check() {/,/^}/p' "$1")
W=/made-up
result() { echo "R $1 $2 $3"; }
for c in svc holder none; do
	vm() {
		case $c in
		svc) echo '0000:07:00.0: alsactl of alsa-state.service (pid 2572): /dev/snd/controlC0: a system sound service, which install.sh and uninstall.sh stop and start again' ;;
		holder) echo '0000:07:00.0: sleep (pid 77): /dev/video0'; return 1 ;;
		none) return 0 ;;
		esac
	}
	echo "case $c"
	holders_check
done
EOF
)
check live-holders "$(grep -qx '  INFO live-holders 0000:07:00.0: alsactl of alsa-state.service (pid 2572): /dev/snd/controlC0: a system sound service, which install.sh and uninstall.sh stop and start again' <<< "$out" &&
	grep -qx "R live-holders PASS (no process holds the card's nodes but the sound server's own; the system sound service: INFO)" <<< "$out" &&
	grep -qx '  0000:07:00.0: sleep (pid 77): /dev/video0' <<< "$out" &&
	grep -qx "R live-holders FAIL (processes hold the card's nodes at the run's end: 0000:07:00.0: sleep (pid 77): /dev/video0)" <<< "$out" &&
	grep -qx "R live-holders PASS (no process holds the card's nodes but the sound server's own)" <<< "$out" &&
	[ "$(grep -c '^  INFO ' <<< "$out")" = 1 ]; echo $?)" "($(tr '\n' ';' <<< "$out" | cut -c1-500))"

# The source settle before drvsoak's segment 0 (ds_settle with
# source-settle.py), on made-up looks of 12 s (gc573-aud -V -P lines at
# 60 Hz): settled in the first look (PASS, no restart); after one restart
# (PASS in look 2); never (FAIL after DS_SETTLE_MAX / DS_SETTLE_TRY = 5
# looks, a restart between each); the restart failing (FAIL). And
# source-settle.py itself: steps of 1 for 9.9 s only, then a repeat (exit
# 1: negative control), an unreadable frame passed over (exit 0), a
# sequence gap (exit 1), a step back (exit 1), one V line (exit 2)
syn=$(mktemp -d)
python3 - "$syn" <<'EOF'
import sys
d = sys.argv[1]


def write(name, secs, bad):
    # frame k: the counter 100 + k, but bad[k]: rep (the last frame's
    # counter again, the source a frame behind from then on), skip (one
    # ahead), back (5 back), torn (unreadable), gap (a sequence number lost)
    with open(f'{d}/{name}.txt', 'w') as f:
        f.write('PARAMS video 1920x1080 YUYV 60.0000 Hz\n')
        c, seq = 100, 0
        for k in range(int(secs * 60)):
            b = bad.get(k)
            c += {'rep': -1, 'skip': 1, 'back': -6}.get(b, 0)
            seq += 1 if b == 'gap' else 0
            ts = 10 ** 12 + round(k * 1e9 / 60)
            f.write(f'V seq={seq} ts_ns={ts} y=16 c=' + (f'-1 ct={c - 1} cb={c}' if b == 'torn' else f'{c % 65536}') + '\n')
            c += 1
            seq += 1


slip = {}
for k in range(30, 720, 150):
    slip[k], slip[k + 1] = 'rep', 'skip'
write('clean', 12, {})
write('slip', 12, slip)
write('short', 12, {594: 'rep'})
write('torn', 12, {300: 'torn'})
write('gap', 12, {300: 'gap'})
write('back', 12, {300: 'back'})
with open(f'{d}/one.txt', 'w') as f:
    f.write('V seq=0 ts_ns=1000000000000 y=16 c=5\n')
EOF
cp "$here/source-settle.py" "$syn/"
ss=""
for c in clean slip short torn gap back one; do
	o=$(python3 "$syn/source-settle.py" "$syn/$c.txt" 10 2>&1)
	ss+="$c rc=$? $o
"
done
out=$(bash -s "$LIVE" "$syn" <<'EOF' 2>&1
. <(sed -n '/^ds_settle() {/,/^}/p' "$1")
W=$2 pcm=hw:made-up vdev=/dev/made-up DS_SETTLE=10 DS_SETTLE_TRY=12 DS_SETTLE_MAX=60
DS_NOTE="the made-up note"
result() { echo "R $1 $2 $3"; }
ev() { :; }
# the looks a case gets, in order (made-up captures), and how many it took
vm() {
	case $1 in
	"rm -f $W/ds-settle.txt; sudo $W/gc573-aud "*)
		cp "$W/${seen[$taken]:-slip}.txt" "$W/ds-settle.txt"
		taken=$((taken + 1)) ;;
	*) bash -c "$1" ;;
	esac
}
ds_av_restart() { echo restart; [ "$rfail" = 0 ]; }
for c in "first:clean" "second:slip clean" "never:slip slip slip slip slip slip" "restartfail:slip clean"; do
	read -r -a seen <<< "${c#*:}"
	taken=0 rfail=0
	[ "${c%%:*}" != restartfail ] || rfail=1
	echo "case ${c%%:*}"
	ds_settle "ds0-${c%%:*}"
	echo "looks $taken"
done
EOF
)
rm -rf "$syn"
check live-drvsoak-settle "$(grep -q '^clean rc=0 settled: 601 frames from 0.00 s to 10.00 s' <<< "$ss" &&
	grep -q '^slip rc=1 not settled: the longest run with every step +1 2.4' <<< "$ss" &&
	grep -q '^short rc=1 not settled: the longest run with every step +1 9.88 s (from 0.00 s)' <<< "$ss" &&
	grep -q '^torn rc=0 settled: .*1 unreadable' <<< "$ss" && grep -q '^gap rc=1 not settled: .* 1 sequence gaps' <<< "$ss" &&
	grep -q '^back rc=1 not settled: .* 1 steps back' <<< "$ss" && grep -q '^one rc=2 ' <<< "$ss" &&
	[ "$(tr '\n' '|' <<< "$out" | sed 's/R ds0-[a-z]*-settle \(PASS\|FAIL\) ([^|]*/\1/g')" = \
	  "case first|PASS|looks 1|case second|restart|PASS|looks 2|case never|restart|restart|restart|restart|FAIL|looks 5|case restartfail|restart|FAIL|looks 1|" ] &&
	grep -q '^R ds0-second-settle PASS (look 2 of 12 s, [0-9]* s in, the player started again after each look before: settled' <<< "$out" &&
	grep -q '^R ds0-never-settle FAIL (no 10 s of counter steps of 1 in 5 looks of 12 s within 60 s, the player started again after each; the last: not settled' <<< "$out" &&
	grep -q '^R ds0-restartfail-settle FAIL (avsync.sh did not start again after look 1: the made-up note)' <<< "$out"; echo $?)" \
	"($(tr '\n' ';' <<< "$ss" | cut -c1-500); $(tr '\n' ';' <<< "$out" | cut -c1-700))"
echo "FAILS $fails"
[ "$fails" = 0 ]
