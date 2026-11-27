#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Build the driver inside the dev VM against the VM's running kernel; optionally
# load/unload it, run checkpatch + sparse, or run the regression suite there.
# The module is never loaded on the host.
#
# Usage: tools/vmbuild.sh [ACTION...]
#   (none)        sync tree to the VM, clean W=1 build; any compiler warning fails,
#                 and so does a modinfo dead_block other than the kernel's
#                 (6.8: match_driver; in a matrix VM, VM=gc573-..., its
#                 kernel's in tools/vms/matrix-build.sh's DEAD_BLOCK)
#   load          build, then (re)load gc573.ko and print the probe's dmesg
#   unload        rmmod gc573 and print its dmesg (no build)
#   check         build, then checkpatch --strict on src/ and a sparse (C=2) build
#   test [CASE..] build, then run tests/run.sh as root; log -> tests/logs/
# Env: VM (ssh alias, default gc573-dev), VMDIR (dir under the VM user's home,
#      default gc573-driver), INSMOD_ARGS (module parameters for load),
#      GC573_INPUT (HDMI input description recorded in test logs, default none),
#      GC573_TEST_* (a case's choices, passed to tests/run.sh: GC573_TEST_STOP
#      for 22-stop-fault, GC573_TEST_NOANSWER for 27-no-answer-dead,
#      GC573_TEST_ENTRY for 30-probe-entry)
set -euo pipefail

VM=${VM:-gc573-dev}
VMDIR=${VMDIR:-gc573-driver}
ROOT=$(cd "$(dirname "$0")/.." && pwd)

die() { echo "vmbuild: $*" >&2; exit 1; }
vm() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$VM" "$@"; }

# Print the kernel log written after a unique marker.
kmsg_mark() { vm "echo 'gc573-vmbuild: $1' | sudo tee /dev/kmsg >/dev/null"; }
kmsg_since() { vm "sudo dmesg | awk -v m='gc573-vmbuild: $1' 'f; index(\$0, m) { f = 1 }'"; }

sync_tree() {
	rsync -a --delete \
		--exclude='*.o' --exclude='*.ko' --exclude='*.mod' --exclude='*.mod.c' \
		--exclude='.*.cmd' --exclude='modules.order' --exclude='Module.symvers' \
		--exclude='/tests/logs/' \
		--include='/Makefile' --include='/Kbuild' --include='/dkms.conf' \
		--include='/src/***' --include='/tests/***' \
		--include='/tools/' --include='/tools/card-release.sh' --exclude='*' \
		-e "ssh -o BatchMode=yes" "$ROOT/" "$VM:$VMDIR/"
}

build() {
	local out krel got want
	krel=$(vm uname -r)
	echo "== build ($VM, $krel)"
	vm "make -s -C $VMDIR clean >/dev/null"
	out=$(vm "make -C $VMDIR W=1 2>&1") || { echo "$out"; die "build failed"; }
	echo "$out" | grep -vE '^make(\[[0-9]+\])?: (Entering|Leaving) directory' || true
	if echo "$out" | grep -qE 'warning:|error:'; then
		die "build has warnings"
	fi
	# the way this build keeps other drivers off a dead card (src/compat.h):
	# a Kbuild header probe that stops matching changes it with no error.
	# The 6.8 kernels here (generic, debug) have match_driver, and Ubuntu's
	# also the override in struct device, which would hide a lost probe.
	# A matrix VM's kernel (the card lent to it for a soak): its value in
	# tools/vms/matrix-build.sh's DEAD_BLOCK table, under this VM's name
	case $krel in
	6.8.*) want=match_driver ;;
	*)
		want=$(awk -v k="[$krel]=" -v vm="$VM" 'index($0, k) == 3 {
			split($0, a, "\""); split(a[2], b, " "); if (b[1] == vm) print b[2] }' \
			"$ROOT/tools/vms/matrix-build.sh")
		[ -n "$want" ] ||
			die "no expected dead_block for kernel $krel in $VM (tools/vms/matrix-build.sh's DEAD_BLOCK table)"
		;;
	esac
	got=$(vm "modinfo -F dead_block $VMDIR/gc573.ko")
	[ "$got" = "$want" ] ||
		die "dead_block is '${got:-none}' for $krel, not $want: a Kbuild header probe (GC573_HAVE_*) no longer matches"
	echo "dead_block: $got"
}

check() {
	local out rc=0
	echo "== checkpatch --strict"
	# Kernel C only: src/ and the test modules in tests/*/ (userspace test
	# tools are not kernel code). src/compat.h is where the kernel-version
	# tests live (AGENTS.md), so only there is LINUX_VERSION_CODE ignored.
	vm "cd $VMDIR && cp=\"/lib/modules/\$(uname -r)/build/scripts/checkpatch.pl --strict --no-tree --show-types\" && r=0 &&
		{ \$cp -f \$(ls src/*.[ch] | grep -vx src/compat.h) Makefile Kbuild \$(ls tests/*/*.c 2>/dev/null) || r=1; } &&
		{ \$cp --ignore LINUX_VERSION_CODE -f src/compat.h || r=1; } && exit \$r" || rc=1
	echo "== sparse (C=2)"
	vm "make -s -C $VMDIR clean >/dev/null"
	out=$(vm "make -C $VMDIR C=2 2>&1") || rc=1
	echo "$out" | grep -E 'warning:|error:' && rc=1
	[ "$rc" = 0 ] && echo "sparse: clean"
	return "$rc"
}

load() {
	local tag="load-$(date +%s%N)"
	kmsg_mark "$tag"
	vm "cd $VMDIR && { sudo rmmod gc573 2>/dev/null || true; } &&
	    deps=\$(modinfo -F depends ./gc573.ko | tr , ' ') &&
	    { [ -z \"\$deps\" ] || sudo modprobe -a \$deps; } &&
	    sudo insmod ./gc573.ko ${INSMOD_ARGS:-}"
	kmsg_since "$tag"
}

unload() {
	local tag="unload-$(date +%s%N)"
	kmsg_mark "$tag"
	vm "sudo rmmod gc573"
	kmsg_since "$tag"
}

run_tests() {
	local krel stamp log rev v testenv="" rc=0
	krel=$(vm uname -r)
	stamp=$(date -u +%Y%m%d-%H%M%S)
	rev=$(git -C "$ROOT" describe --always --dirty --abbrev=12)
	# a case's choices (GC573_TEST_STOP=teardown ...), plain words only
	for v in $(compgen -v GC573_TEST_ || true); do
		[[ ${!v} =~ ^[A-Za-z0-9_.-]*$ ]] || die "$v: letters, digits, _ . - only"
		testenv+=" $v=${!v}"
	done
	mkdir -p "$ROOT/tests/logs"
	log="$ROOT/tests/logs/${stamp}_${krel}.log"
	vm "cd $VMDIR && sudo GC573_REV=$rev GC573_INPUT='${GC573_INPUT:-none}'$testenv tests/run.sh $*" \
		2>&1 | tee "$log" || rc=$?
	echo "log: ${log#"$ROOT"/}"
	return "$rc"
}

[ $# -gt 0 ] || set -- build
case "$1" in
unload) ;;
*) sync_tree; build ;;
esac
while [ $# -gt 0 ]; do
	case "$1" in
	build) ;;
	load) load ;;
	unload) unload ;;
	check) check ;;
	test) shift; run_tests "$@"; exit ;;
	*) die "unknown action: $1" ;;
	esac
	shift
done
