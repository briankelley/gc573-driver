#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# The .deb under Secure Boot, with the card, in gc573-ubuntu2604sb (Ubuntu
# 26.04, Secure Boot on: tools/vms/create.sh ubuntu2604sb). Run on the
# host, in the style of pkg-test.sh. The kernel there loads only modules
# signed with a key it trusts. DKMS signs gc573 with the machine's own key
# (MOK, /var/lib/shim-signed/mok/MOK.der), which is made when first needed;
# its enrollment is queued through update-secureboot-policy (a debconf
# question asks for a password), and at the next boot shim's MOK manager (a
# blue screen) asks to enroll the key with that password. Each install
# starts with no MOK, as where gc573 is the first DKMS module.
#   sb-prepare   the card in the VM; Secure Boot on; nothing of gc573
#                installed; no MOK and nothing queued
#   sb-pkcon     installed through PackageKit (pkgcli install, PackageKit
#                1.3's client; pkcon install-local where there is pkcon:
#                the backend of a desktop's software installer: no terminal,
#                debconf cannot ask): exit 0; the key made and gc573 signed
#                with it; the key not queued; gc573 not loaded, the
#                no-autoload entry on
#   sb-note      PackageKit shows no maintainer script output: the package's
#                install.sh run by hand, as the user would after that
#                install: the load refused (Key was rejected by service),
#                and the note names sudo mokutil --import
#                /var/lib/shim-signed/mok/MOK.der, then
#                /usr/share/gc573/install.sh
#   sb-import    that command, as the user types it (the password given
#                twice on its input): the key queued. Then the package
#                purged, the request revoked and the key deleted
#   sb-preseed   apt-get install without a terminal, the password preseeded
#                in debconf (an automated install): exit 0; the key queued,
#                gc573 signed with it; the note says the enrollment is
#                queued. Then purged and reset as above (not with
#                --preseed-only: sb-remove removes it)
#   sb-tty       apt-get install at a terminal (a pty of its own, TERM=xterm,
#                debconf's own frontend, tests/pty-expect.py): debconf's
#                Secure Boot screens show on that terminal (the explanation,
#                the password, again: Tab to the note's Ok, Enter; the
#                password, Enter; again) and are answered; exit 0; the key
#                queued, gc573 signed with it; the note says the enrollment
#                is queued and names /usr/share/gc573/install.sh
#   sb-enroll    a reboot (card-idle.sh first); the MOK manager driven
#                with virsh send-key (Enroll MOK, Continue, Yes, the
#                password, Reboot); after the boot the key is enrolled and
#                gc573 is not loaded (its first probe waits for install.sh)
#   sb-take      /usr/share/gc573/install.sh: gc573 loads, takes the card,
#                autoload on; the input locks and 30 frames stream
#   sb-reboot    after a reboot gc573 loaded by its alias and has the card;
#                it streams
#   sb-remove    the package removed and purged: nothing of gc573 left, no
#                warning in the kernel log (the MOK stays enrolled: DKMS
#                signs every module with it)
#   sb-cleanup   the debconf answers cleared (not seen); an enrollment still queued
#                revoked and the MOK manager's timeout set back to 10 s (a
#                queued key, with update-secureboot-policy's timeout of -1,
#                holds the next boot in the MOK manager until a key is
#                pressed); the VM powered off once card-idle.sh says so
# --tty-only, --preseed-only: sb-prepare, that step, sb-remove, sb-cleanup.
# The password is a test VM's, not a secret. The MOK manager's screens are
# kept (not committed) for a failed sb-enroll.
# Log: tests/logs/install/<UTC>-<sha>/gc573-ubuntu2604sb-pkg-sb.log
# Usage: tools/vms/pkg-sb-test.sh [-r REF] [--pkgdir DIR] [--tty-only | --preseed-only]
set -uo pipefail

REF=HEAD PKGDIR= only=
VM=gc573-ubuntu2604sb
PW=gc573-mok-1
while [ $# -gt 0 ]; do
	case $1 in
	-r) REF=$2; shift 2 ;;
	--pkgdir) PKGDIR=$2; shift 2 ;;
	--tty-only) only=tty; shift ;;
	--preseed-only) only=preseed; shift ;;
	-h | --help) sed -n '3,/^# Usage:/p' "$0"; exit 0 ;;
	*) echo "unknown argument $1" >&2; exit 2 ;;
	esac
done
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
sha=$(git -C "$root" rev-parse --short=12 "$REF^{commit}")
export DISPLAY=${DISPLAY:-:0} XAUTHORITY=${XAUTHORITY:-$HOME/.Xauthority}
OUTPUT=${GC573_OUTPUT:-DVI-D-0}
SUDO=(sudo)
[ -t 0 ] || SUDO=(sudo -A)
"${SUDO[@]}" -v || { echo "sudo: no credential" >&2; exit 2; }
out=$root/tests/logs/install/$(date -u +%Y%m%dT%H%M%SZ)-$sha
mkdir -p "$out"
log=$out/$VM-pkg-sb.log
shots=$(mktemp -d /tmp/gc573-sb-shots.XXXXXX)

vm() { ssh -n -o BatchMode=yes -o ConnectTimeout=5 "$VM" "$@"; }
res() { printf 'RESULT\t%s\t%s\t%s\n' "$1" "$2" "$3"; }
has() { grep -q -- "$1" <<< "$2"; }
quiet() {
	sed -e '/Reading database \.\.\./d' -e '/^ *$/d' -e '/^No .* need/d' -e '/^Running kernel seems/d' \
		-e '/Scanning \(processes\|linux images\)/d' -e '/^\(Reading\|Building\|Solving\|Need to get\|After this\|0 upgraded\)/d'
}
show() { quiet <<< "$1" | sed 's/^/  /'; }
key() { "${SUDO[@]}" virsh send-key "$VM" "$@" > /dev/null; sleep 1.5; }
shot() { "${SUDO[@]}" virsh screenshot "$VM" "$shots/$1.ppm" > /dev/null 2>&1; }
# the password at the MOK manager: one key per character
typepw() {
	local c i
	for ((i = 0; i < ${#PW}; i++)); do
		c=${PW:i:1}
		case $c in
		-) key KEY_MINUS ;;
		*) key "KEY_${c^^}" ;;
		esac
	done
}
state() {
	vm "d=/sys/bus/pci/devices/$bdf; echo \"driver: \$([ -L \$d/driver ] && basename \$(readlink \$d/driver)) loaded: \$([ -d /sys/module/gc573 ] && echo yes || echo no) noload: \$([ -f /etc/modprobe.d/gc573-no-autoload.conf ] && echo yes || echo no) probe: \$([ -e /var/lib/gc573-install/first-probe ] && echo yes || echo no) dkms: \$(dkms status gc573 2>/dev/null | tr '\n' ' ') video: \$(ls \$d/video4linux 2>/dev/null | tr '\n' ' ') pkg: \$(dpkg-query -W -f='\${db:Status-Abbrev}' gc573-dkms 2>/dev/null | tr -d ' ')\""
}
# the MOK as root sees it (MokNew is root's to read): mokutil --test-key
mok() { vm "k=/var/lib/shim-signed/mok/MOK.der; if [ -f \$k ]; then sudo mokutil --test-key \$k 2>/dev/null | head -1; else echo 'no MOK'; fi"; }
signer() { vm "modinfo -F signer gc573 2> /dev/null"; }
# the input locked at 1920x1080 and 30 frames streamed (show.sh's pattern)
stream_check() {
	"$root/tools/testsrc/show.sh" "$OUTPUT" 1920x1080 60 > /dev/null 2>&1 ||
		{ sleep 5; "$root/tools/testsrc/show.sh" "$OUTPUT" 1920x1080 60 > /dev/null 2>&1; }
	q=none
	for _ in $(seq 30); do
		q=$(vm "v4l2-ctl -d /dev/\$(ls /sys/bus/pci/devices/$bdf/video4linux | head -1) --query-dv-timings 2>/dev/null | grep -E 'Active (width|height)' | awk '{ print \$3 }' | paste -sd x")
		[ "$q" = 1920x1080 ] && break
		sleep 1
	done
	c=$(vm "v4l2-ctl -d /dev/\$(ls /sys/bus/pci/devices/$bdf/video4linux | head -1) --set-dv-bt-timings query --stream-mmap --stream-count 30 2>&1 | tail -1; echo rc=\${PIPESTATUS[0]}" | tr '\n' ' ')
	"$root/tools/testsrc/show.sh" --off > /dev/null 2>&1
	echo "  lock: $q; capture: $c"
	[ "$q" = 1920x1080 ] && has 'rc=0' "$c"
}
wait_boot() {
	local b
	for _ in $(seq 120); do
		sleep 2
		b=$(vm cat /proc/sys/kernel/random/boot_id 2> /dev/null) || continue
		[ "$b" != "$1" ] && return 0
	done
	return 1
}
# the kernel log's warnings and bugs since boot (none expected)
kwarn() { vm "sudo dmesg | grep -cE 'WARNING:|BUG:|Oops|Call Trace'"; }
PD=/var/tmp/gc573-pkg
APT="sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get"
# nothing of gc573, no MOK, nothing queued, no debconf answers, and the
# password questions not seen (a preseeded answer, even an empty one,
# marks them seen, and debconf then skips them: update-secureboot-policy
# says "Running in non-interactive mode, doing nothing")
reset_all() {
	if vm "dpkg -s gc573-dkms > /dev/null 2>&1"; then
		vm "$APT purge -y -q gc573-dkms" 2>&1 | quiet | sed 's/^/  reset: /'
	fi
	vm "sudo mokutil --revoke-import > /dev/null 2>&1; sudo rm -f /var/lib/shim-signed/mok/MOK.der /var/lib/shim-signed/mok/MOK.priv
		for q in shim/secureboot_key shim/secureboot_key_again; do printf 'shim-signed %s password\\nshim-signed %s seen false\\n' \$q \$q | sudo debconf-set-selections; done"
}

{
echo "# the .deb under Secure Boot with the card, $VM"
echo "date: $(date -u '+%Y-%m-%d %H:%M:%S UTC')  ref: $REF ($sha)"
if [ "$("${SUDO[@]}" virsh domstate "$VM")" != running ]; then
	"${SUDO[@]}" virsh start "$VM" > /dev/null
fi
up=no
for _ in $(seq 40); do vm true 2> /dev/null && { up=yes; break; }; sleep 4; done
if [ $up = no ]; then
	# held in the MOK manager by a key an earlier run left queued: its
	# first entry, Continue boot (sb-prepare revokes the request)
	echo "  no ssh after 160 s: Enter at the MOK manager (Continue boot)"
	key KEY_ENTER
	for _ in $(seq 40); do vm true 2> /dev/null && break; sleep 4; done
fi
"$root/tools/vms/card.sh" "$VM" | sed 's/^/  /'
sleep 3
echo "vm: $(vm '. /etc/os-release; echo "$PRETTY_NAME, kernel $(uname -r), $(dkms --version), $(dpkg-query -W -f="shim-signed \${Version}" shim-signed)"'); $(vm 'mokutil --sb-state'); lockdown: $(vm 'cat /sys/kernel/security/lockdown')"
bdf=$(vm "lspci -D -d 1461:0054 | cut -d' ' -f1")
echo "card: $bdf"
[ -n "$bdf" ] || { echo "no card in $VM"; exit 2; }
if [ -n "$PKGDIR" ]; then
	pk=$PKGDIR
else
	pk=$(mktemp -d /tmp/gc573-sbpkg.XXXXXX)
	bash "$root/tools/pkg/build.sh" -r "$REF" --out "$pk" > "$pk/build.out" 2>&1 || { tail -20 "$pk/build.out"; exit 2; }
	grep -E '^ref ' "$pk/build.out" | sed 's/^/  build: /'
fi
PF=$(cd "$pk" && ls gc573-dkms_*_all.deb | head -1)
echo "package: $PF sha256 $(sha256sum < "$pk/$PF" | cut -d' ' -f1)"
host=$(vm "hostname -s")

echo "=== sb-prepare"
reset_all
vm "sudo rm -rf $PD && sudo mkdir -p $PD"
ssh -o BatchMode=yes "$VM" "sudo tee $PD/$PF > /dev/null && sudo chmod 0644 $PD/$PF" < "$pk/$PF"
[ -n "$PKGDIR" ] || rm -rf "$pk"
ssh -o BatchMode=yes "$VM" "cat > /tmp/pty-expect.py" < "$root/tests/pty-expect.py"
s=$(state); m=$(mok); n=$(vm "sudo mokutil --list-new 2>/dev/null | grep -c Subject:")
echo "  $s; MOK: $m; queued: $n"
if vm "mokutil --sb-state | grep -q 'SecureBoot enabled'" && has 'driver:  loaded: no noload: no' "$s" &&
	has 'dkms:  video' "$s" && [ "$m" = "no MOK" ] && [ "$n" = 0 ]; then
	res sb-prepare PASS "Secure Boot on; nothing of gc573 installed, the card on no driver; no MOK, nothing queued"
else
	res sb-prepare FAIL "MOK '$m', queued $n; $s"
fi

if [ -z "$only" ]; then
echo "=== sb-pkcon"
if vm "command -v pkcon > /dev/null"; then PKI="sudo pkcon -y --noninteractive install-local $PD/$PF"; else PKI="sudo pkgcli -y install $PD/$PF"; fi
echo "  ${PKI#sudo }"
o=$(vm "$PKI" 2>&1); rc=$?
grep -E '^(Fatal|Error)|gc573' <<< "$o" | sort -u | sed 's/^/  /'
s=$(state); m=$(mok); g=$(signer)
echo "  exit $rc; $s; MOK: $m; signer: $g"
if [ $rc = 0 ] && has 'is not enrolled' "$m" && [ "$g" = "$host Secure Boot Module Signature key" ] &&
	has 'driver:  loaded: no noload: yes' "$s" && has 'pkg: ii' "$s"; then
	res sb-pkcon PASS "installed through PackageKit (${PKI#sudo }, exit 0); DKMS made the key and signed gc573 with it ($g); debconf could not ask, so the key is not queued ($m); gc573 not loaded, the no-autoload entry on"
else
	res sb-pkcon FAIL "exit $rc; MOK '$m'; signer '$g'; $s"
fi

echo "=== sb-note"
o=$(vm "sudo /usr/share/gc573/install.sh" 2>&1); rc=$?
show "$o"
if [ $rc = 1 ] && has "Key was rejected by service" "$o" && has "sudo mokutil --import /var/lib/shim-signed/mok/MOK.der" "$o" &&
	has "Then: sudo /usr/share/gc573/install.sh" "$o"; then
	res sb-note PASS "install.sh by hand: the load refused (exit 1), and the note names sudo mokutil --import /var/lib/shim-signed/mok/MOK.der, then /usr/share/gc573/install.sh"
else
	res sb-note FAIL "exit $rc"
fi

echo "=== sb-import"
o=$(vm "printf '%s\n%s\n' $PW $PW | sudo mokutil --import /var/lib/shim-signed/mok/MOK.der" 2>&1); rc=$?
show "$o"
m=$(mok); echo "  MOK: $m"
if [ $rc = 0 ] && has 'already in the enrollment request' "$m"; then
	res sb-import PASS "the note's command queued the key ($m)"
else
	res sb-import FAIL "exit $rc; MOK '$m'"
fi
reset_all
fi

if [ -z "$only" ] || [ "$only" = preseed ]; then
echo "=== sb-preseed"
vm "for q in shim/secureboot_key shim/secureboot_key_again; do echo \"shim-signed \$q password $PW\" | sudo debconf-set-selections; done"
o=$(vm "$APT install -y -q $PD/$PF" 2>&1); rc=$?
show "$o" | grep -v '^  *\(The following\|gc573-dkms$\|Get:1\|Selecting\|Preparing\|Unpacking\|Suggested\|driverctl$\)'
s=$(state); m=$(mok); g=$(signer)
echo "  $s; MOK: $m; signer: $g"
if [ $rc = 0 ] && has 'already in the enrollment request' "$m" && [ "$g" = "$host Secure Boot Module Signature key" ] &&
	has 'its enrollment is queued' "$o" && has 'Then: sudo /usr/share/gc573/install.sh' "$o" &&
	has 'driver:  loaded: no noload: yes' "$s" && has 'pkg: ii' "$s"; then
	res sb-preseed PASS "without a terminal, the password preseeded: exit 0; DKMS signed gc573 with the new key ($g), the key queued; the note says so and names /usr/share/gc573/install.sh; gc573 not loaded, the no-autoload entry on"
else
	res sb-preseed FAIL "exit $rc; MOK '$m'; signer '$g'; note: $(grep -o 'Secure Boot is on.*' <<< "$o" | head -1); $s"
fi
# sb-tty next starts from nothing; --preseed-only goes on to sb-remove
[ -n "$only" ] || reset_all
fi

if [ -z "$only" ] || [ "$only" = tty ]; then
echo "=== sb-tty"
vm "python3 /tmp/pty-expect.py --timeout 900 --unblock '\\x1b' --transcript /tmp/sb-tty.txt \
	--step 'Your system has UEFI Secure Boot' '\\t\\r' 150 \
	--step 'Enter a password for Secure Boot' '$PW\\r' 30 \
	--step 'Enter the same password again' '$PW\\r' 30 \
	-- sudo apt-get install -y $PD/$PF" > "$out/.pty" 2>&1
p=$(cat "$out/.pty"); rm -f "$out/.pty"
t=$(vm "cat /tmp/sb-tty.txt; rm -f /tmp/sb-tty.txt")
show "$p"
echo "  on the terminal (the debconf screens left out; escape sequences removed):"
grep -v 'Configuring Secure Boot\|Package configuration' <<< "$t" | quiet |
	grep -v '^ *\(The following\|gc573-dkms$\|Get:1\|Selecting\|Preparing\|Unpacking\|Suggested\|driverctl$\|0%\)' | sed 's/^ */    /'
s=$(state); m=$(mok); g=$(signer)
echo "  $s; MOK: $m; signer: $g"
if has 'exit: 0' "$p" && ! has 'NOT SEEN' "$p" && has 'already in the enrollment request' "$m" &&
	[ "$g" = "$host Secure Boot Module Signature key" ] && has 'its enrollment is queued' "$t" &&
	has 'Then: sudo /usr/share/gc573/install.sh' "$t" && has 'driver:  loaded: no noload: yes' "$s" && has 'pkg: ii' "$s"; then
	res sb-tty PASS "at a terminal: debconf's Secure Boot screens showed there and were answered; exit 0; DKMS signed gc573 with the new key ($g), the key queued; the note says so and names /usr/share/gc573/install.sh; gc573 not loaded, the no-autoload entry on"
else
	res sb-tty FAIL "$(tr '\n' ';' <<< "$p") MOK '$m'; signer '$g'; $s"
fi
fi

if [ -z "$only" ]; then
echo "=== sb-enroll"
ok=no m= s=
if "$root/tools/vms/card-idle.sh" "$VM"; then
	b0=$(vm cat /proc/sys/kernel/random/boot_id)
	vm "sudo systemctl reboot" 2> /dev/null
	# shim's MOK manager: with update-secureboot-policy's timeout (-1) its
	# menu shows at once and waits (Continue boot, Enroll MOK, ...)
	sleep 40
	shot 1-menu
	key KEY_DOWN
	key KEY_ENTER
	shot 3-enroll
	key KEY_DOWN
	key KEY_ENTER
	shot 4-confirm
	key KEY_DOWN
	key KEY_ENTER
	shot 5-password
	typepw
	key KEY_ENTER
	shot 6-done
	key KEY_ENTER
	if wait_boot "$b0"; then
		sleep 8
		s=$(state); m=$(mok)
		k=$(vm "sudo dmesg | grep -cE '\\] gc573[: ]'")
		echo "  after the boot: $s; MOK: $m; gc573 kernel log lines: $k"
		has 'is already enrolled' "$m" && has 'loaded: no noload: yes' "$s" && [ "$k" = 0 ] && ok=yes
	else
		echo "  no new boot within 4 min"
	fi
else
	echo "  no reboot: card-idle.sh says the card is not idle"
fi
if [ $ok = yes ]; then
	res sb-enroll PASS "rebooted; the MOK manager, driven by key presses, enrolled the key ($m); gc573 not loaded at boot (its first probe waits for install.sh)"
	rm -rf "$shots"
else
	res sb-enroll FAIL "MOK '$m'; $s; the MOK manager's screens: $shots"
fi

echo "=== sb-take"
q= c=
o=$(vm "sudo /usr/share/gc573/install.sh" 2>&1); rc=$?
show "$o"
s=$(state); echo "  $s"
if [ $rc = 0 ] && has 'the card is up' "$o" && has 'driver: gc573 loaded: yes noload: no probe: no' "$s" && stream_check; then
	res sb-take PASS "install.sh: gc573, signed with the enrolled key, loaded and took the card, autoload on; the input locked at $q, 30 frames streamed"
else
	res sb-take FAIL "exit $rc; lock '$q'; capture '$c'; $s"
fi

echo "=== sb-reboot"
ok=no q= c= s=
if "$root/tools/vms/card-idle.sh" "$VM"; then
	b0=$(vm cat /proc/sys/kernel/random/boot_id)
	vm "sudo systemctl reboot" 2> /dev/null
	if wait_boot "$b0"; then
		sleep 8
		s=$(state); echo "  $s"
		has 'driver: gc573 loaded: yes' "$s" && stream_check && ok=yes
	fi
fi
if [ $ok = yes ]; then
	res sb-reboot PASS "after a reboot gc573 loaded by its alias under Secure Boot and has the card; the input locked at $q, 30 frames streamed"
else
	res sb-reboot FAIL "lock '$q'; capture '$c'; $s"
fi
fi

echo "=== sb-remove"
o=$(vm "$APT remove -y -q gc573-dkms" 2>&1); rc=$?
show "$o" | grep -v '^  *\(The following\|gc573-dkms$\)'
vm "$APT purge -y -q gc573-dkms" > /dev/null 2>&1
s=$(state)
left=$(vm "dkms status gc573; find /lib/modules /usr/src /etc/modprobe.d -name 'gc573*'; ls -d /usr/share/gc573 /var/lib/gc573-install 2>/dev/null; lsmod | grep -w gc573; dpkg-query -W gc573-dkms 2>/dev/null" | tr '\n' ' ')
m=$(mok); w=$(kwarn)
echo "  $s; left: '$left'; MOK: $m; kernel log warnings since boot: $w"
if [ $rc = 0 ] && [ -z "$left" ] && has 'driver:  loaded: no' "$s" && [ "$w" = 0 ]; then
	res sb-remove PASS "removed and purged: nothing of gc573 left, the card on no driver, no warning in the kernel log; the MOK stays ($m)"
else
	res sb-remove FAIL "exit $rc; left '$left'; $w warnings; $s"
fi

echo "=== sb-cleanup"
vm "sudo rm -rf $PD /tmp/pty-expect.py; for q in shim/secureboot_key shim/secureboot_key_again; do printf 'shim-signed %s password\\nshim-signed %s seen false\\n' \$q \$q | sudo debconf-set-selections; done"
vm "sudo mokutil --revoke-import > /dev/null 2>&1; sudo mokutil --timeout 10 > /dev/null 2>&1; true"
n=$(vm "sudo mokutil --list-new 2>/dev/null | grep -c Subject:")
echo "  keys queued: $n"
if "$root/tools/vms/card-idle.sh" "$VM"; then
	vm "sudo poweroff" > /dev/null 2>&1 || true
	for _ in $(seq 45); do [ "$("${SUDO[@]}" virsh domstate "$VM")" = "shut off" ] && break; sleep 4; done
	st=$("${SUDO[@]}" virsh domstate "$VM")
	echo "  $VM: $st"
	if [ "$st" = "shut off" ] && [ "$n" = 0 ]; then res sb-cleanup PASS "nothing queued; the card idle, $VM powered off"; else res sb-cleanup FAIL "$VM: $st; $n keys queued"; fi
else
	res sb-cleanup FAIL "card-idle.sh says the card is not idle: $VM left running"
fi
} 2>&1 | tee "$log"
grep -P '^RESULT\t' "$log" | sed "s/^RESULT\t/$VM\t/" > "$out/$VM-pkg-sb-summary.tsv"
column -t -s $'\t' "$out/$VM-pkg-sb-summary.tsv"
echo "log: ${log#"$root"/}"
! grep -qP '\tFAIL\t' "$out/$VM-pkg-sb-summary.tsv"
