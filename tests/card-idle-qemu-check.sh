#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Does QEMU read the card's BAR0 as the guest does? tools/vms/card-idle.sh
# reads VERSION (0x000), DMA_RUN (0x008) and VIP_CTRL (0x1000) through
# QEMU's monitor (virsh qemu-monitor-command, HMP xp at BAR0's
# guest-physical address) where the guest's kernel lockdown forbids its own
# read. Run on the host, against a VM without lockdown that holds the card
# with its memory decoding on (gc573 loaded): each register is read in the
# guest (tests/gc573-regs.c on the sysfs resource0), through QEMU, and in
# the guest again; VERSION must match exactly, and DMA_RUN's audio bit (1)
# and VIP_CTRL's output enable (bit 0), the bits card-idle.sh judges by,
# must match both guest reads.
#   --stream   with a capture running, video (v4l2-ctl, 600 frames) and
#              audio (arecord, 12 s), started here: the bits read set,
#              not only clear
# Prints RESULT lines (qemu-read-idle or qemu-read-stream). Reads only.
# Usage: tests/card-idle-qemu-check.sh [--stream] VM
set -uo pipefail

stream=0
[ "${1:-}" = --stream ] && { stream=1; shift; }
VM=${1:?usage: card-idle-qemu-check.sh [--stream] VM}
here=$(cd "$(dirname "$0")" && pwd)
SUDO=(sudo)
[ -t 0 ] || SUDO=(sudo -A)
vm() { ssh -n -o BatchMode=yes -o ConnectTimeout=10 "$VM" "$@"; }
res() { printf 'RESULT\t%s\t%s\t%s\n' "$1" "$2" "$3"; }
step=qemu-read-idle
[ "$stream" = 0 ] || step=qemu-read-stream

ssh -o BatchMode=yes "$VM" 'cat > /tmp/gc573-qcheck-regs.c' < "$here/gc573-regs.c"
vm 'gcc -O2 -o /tmp/gc573-qcheck-regs /tmp/gc573-qcheck-regs.c' || { res $step FAIL "cannot build gc573-regs in $VM"; exit 1; }
d=$(vm 'for f in /sys/bus/pci/devices/*; do [ "$(cat $f/vendor)" = 0x1461 ] && [ "$(cat $f/device)" = 0x0054 ] && echo $f; done | head -1')
[ -n "$d" ] || { res $step FAIL "no GC573 in $VM"; exit 1; }
bar=$(vm "awk 'NR == 1 { print \$1 }' $d/resource")
echo "card: ${d##*/}; BAR0 at $bar; driver: $(vm "basename \$(readlink $d/driver) 2>/dev/null || echo none"); PCI_COMMAND $(vm "od -An -tx2 -j4 -N2 $d/config" | tr -d ' ')"
echo "lockdown: $(vm 'cat /sys/kernel/security/lockdown 2>/dev/null')"
sp=
if [ "$stream" = 1 ]; then
	vdev=/dev/$(vm "ls $d/video4linux | head -1")
	card=$(vm "ls -d $d/sound/card[0-9]* | head -1"); card=${card##*card}
	sp=$(vm "nohup v4l2-ctl -d $vdev --set-dv-bt-timings query --stream-mmap --stream-count 600 > /tmp/gc573-qcheck-stream.out 2>&1 & echo \$!")
	ap=$(vm "nohup arecord -q -D hw:$card,0 -f S16_LE -r 48000 -c 2 -d 12 /dev/null > /tmp/gc573-qcheck-audio.out 2>&1 & echo \$!")
	python3 -c 'import time; time.sleep(3)'
	echo "capture: v4l2-ctl pid $sp on $vdev, arecord pid $ap on hw:$card,0"
fi
# in the guest: "VERSION DMA_RUN VIP_CTRL"
guest() {
	vm "sudo /tmp/gc573-qcheck-regs $d/resource0 0x000 0x008 0x1000" |
		awk '$1 == "0x00000" { v = $2 } $1 == "0x00008" { r = $2 } $1 == "0x01000" { c = $2 } END { print v, r, c }'
}
xp() {
	"${SUDO[@]}" virsh qemu-monitor-command "$VM" --hmp "xp /1wx $(printf '0x%x' $((bar + $1)))" 2> /dev/null |
		tr -d '\r' | awk 'NF == 2 && $2 ~ /^0x[0-9a-f]+$/ { print $2; exit }'
}
g1=$(guest)
q="$(xp 0x000) $(xp 0x008) $(xp 0x1000)"
g2=$(guest)
[ -z "$sp" ] || { vm "kill $sp $ap 2>/dev/null; true"; echo "capture: $(vm 'tail -c 200 /tmp/gc573-qcheck-stream.out | tr "\r" "\n" | tail -1; cat /tmp/gc573-qcheck-audio.out')"; }
vm 'rm -f /tmp/gc573-qcheck-regs /tmp/gc573-qcheck-regs.c /tmp/gc573-qcheck-stream.out /tmp/gc573-qcheck-audio.out'
echo "guest: $g1"
echo "qemu:  $q"
echo "guest: $g2"
bits() { read -r v r c <<< "$1"; [ -n "$c" ] || { echo "?"; return; }; echo "$v $((r & 2)) $((c & 1))"; }
b1=$(bits "$g1") bq=$(bits "$q") b2=$(bits "$g2")
echo "VERSION, DMA_RUN bit 1, VIP_CTRL bit 0: guest $b1, qemu $bq, guest $b2"
want="0 0"
[ "$stream" = 0 ] || want="2 1"
if [ "$bq" != "?" ] && [ "$bq" = "$b1" ] && [ "$bq" = "$b2" ] && [ "${bq#* }" = "$want" ]; then
	res $step PASS "QEMU read BAR0 as the guest did: VERSION ${bq%% *}, DMA_RUN bit 1 and VIP_CTRL bit 0 = ${bq#* }$([ "$stream" = 1 ] && echo ' (streaming)' || echo ' (no capture)')"
else
	res $step FAIL "guest '$b1' / '$b2', qemu '$bq' (want bits $want)"
fi
