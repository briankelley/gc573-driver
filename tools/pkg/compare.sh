#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# What differs between two builds of the packages: each .deb and .rpm in
# DIR_A and DIR_B unpacked (contents, and the .deb's control files and
# maintainer scripts, the .rpm's scriptlets and dependencies) and compared,
# in the build VM gc573-build (dpkg-deb, rpm2cpio). For a release built
# after its tests: the tested packages and the released ones may differ
# only where the commits between them changed a file (the documentation).
# Prints each differing file, then "same" or "differ" per package.
# Usage: tools/pkg/compare.sh DIR_A DIR_B   (exit 0 always; read the list)
set -uo pipefail
A=${1:?usage: compare.sh DIR_A DIR_B} B=${2:?usage: compare.sh DIR_A DIR_B}
VM=gc573-build
vm() { ssh -n -o BatchMode=yes -o ConnectTimeout=10 "$VM" "$@"; }
W=/tmp/gc573-compare
vm "rm -rf $W && mkdir -p $W/a $W/b"
for side in a b; do
	d=$A
	[ $side = a ] || d=$B
	for f in "$d"/gc573-dkms_*_all.deb "$d"/gc573-dkms-*.noarch.rpm; do
		[ -f "$f" ] || continue
		ssh -o BatchMode=yes "$VM" "cat > $W/$side/$(basename "$f")" < "$f"
	done
done
vm "cd $W && for s in a b; do
	mkdir -p \$s/deb \$s/rpm
	dpkg-deb -R \$s/gc573-dkms_*_all.deb \$s/deb/tree
	(cd \$s/rpm && rpm2cpio ../gc573-dkms-*.noarch.rpm | cpio -idm --quiet)
	rpm -qp --scripts --requires --provides --info \$s/gc573-dkms-*.noarch.rpm 2> /dev/null |
		grep -v -e '^Build Date' -e '^Signature' -e '^Install Date' > \$s/rpm-meta.txt
done
echo '--- .deb'
diff -rq a/deb b/deb && echo 'deb: same' || echo 'deb: differ'
diff a/deb/tree/DEBIAN/control b/deb/tree/DEBIAN/control | sed -n 's/^[<>] /  control: /p'
zdiff a/deb/tree/usr/share/doc/gc573-dkms/changelog.Debian.gz b/deb/tree/usr/share/doc/gc573-dkms/changelog.Debian.gz | sed -n 's/^[<>] /  changelog: /p'
echo '--- .rpm'
{ diff -rq a/rpm b/rpm; diff a/rpm-meta.txt b/rpm-meta.txt | sed -n 's/^[<>] /  metadata: /p'; } | tee rpm.diff
[ -s rpm.diff ] && echo 'rpm: differ' || echo 'rpm: same'
cd / && rm -rf $W"
