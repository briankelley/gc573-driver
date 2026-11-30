#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
# Build the release artifacts of a git ref, reproducibly, into dist/VER/
# (not in git):
#   gc573-VER.tar.gz               git archive of REF, prefix gc573-VER/,
#                                  through gzip -9n
#   gc573-dkms_VER-REL_all.deb     Ubuntu 24.04/26.04, Mint 22.x (dpkg-deb)
#   gc573-dkms-VER-REL.noarch.rpm  Fedora, RHEL/AlmaLinux 9 and 10 (rpmbuild)
#   SHA256SUMS                     of those three
#   build-info.txt                 the commit, the time stamp, the tools
#   lintian.txt, rpmlint.txt       the linters' reports on the packages
# VER is dkms.conf's PACKAGE_VERSION at REF; REL the package revision
# (GC573_PKG_REL, default 1).
#
# Both packages hold the DKMS tree (/usr/src/gc573-VER: dkms.conf, Makefile,
# Kbuild, src/) and, in /usr/share/gc573, install.sh, uninstall.sh and
# card-release.sh from tools/ with a "packaged" file beside them (the
# package, its format, the tree): the maintainer scripts run those
# (tools/pkg/deb/, tools/pkg/rpm/gc573-dkms.spec), and the checks before
# anything is unpacked are tools/pkg/precheck.sh with the functions it uses
# from tools/card-release.sh, extracted as they are. The packaged scripts'
# "#!/usr/bin/env bash" becomes "#!/bin/bash"; nothing else changes.
#
# Reproducible: every file's time is SOURCE_DATE_EPOCH, the time of the last
# commit up to REF that changed what the packages hold (so a commit of test
# logs alone leaves them as they are); owners are root; the order is
# sorted; gzip and xz run single-threaded; rpmbuild gets a fixed build host
# and that time as its build time. The same REF and the same tools give the
# same bytes: --twice builds again and compares. The tarball's bytes depend
# only on the commit and gzip: "git archive --format=tar
# --prefix=gc573-VER/ REF | gzip -9n" gives them again.
#
# The packages are built and linted in the VM gc573-build (tools/vms/create.sh
# build: Ubuntu 26.04 with dpkg-dev, rpm, lintian, rpmlint, xz-utils), from a
# git archive of REF, with REF's own copy of this script (--inside); the
# tarball here (git, gzip). The VM is started if it is off, and powered off
# again after.
# Build dependencies, to build elsewhere: bash, GNU coreutils, tar, gzip,
# xz, dpkg-deb (dpkg-dev), rpmbuild (rpm or rpm-build); optional: lintian,
# rpmlint. Run "build.sh --inside SRC OUT" with SOURCE_DATE_EPOCH set, in a
# tree extracted from git archive.
#
# --control builds the negative control of tools/vms/pkg-test.sh --control
# instead (GC573_PKG_CONTROL=tests/pkg-control for --inside): the maintainer
# scripts of a plain DKMS package, revision 0control, into --out (default a
# directory under /tmp). Never released.
#
# Lint findings accepted (lintian.txt, rpmlint.txt; none else is left):
# - lintian W initial-upload-closes-no-bugs: for uploads to Debian's
#   archive; this package is not one.
# - lintian P repeated-path-segment src: /usr/src/gc573-VER/src/ is the
#   DKMS tree's layout (Kbuild builds src/*.o).
# - rpmlint E no-signature: the packages are not signed; SHA256SUMS checks
#   them. E no-packager-tag, E no-group-tag, W invalid-license
#   GPL-2.0-only: the upstream rpmlint configuration; Fedora's (rpmlint
#   2.9 in Fedora 45) reports none of them (Group is obsolete there, and
#   GPL-2.0-only is its SPDX form). E spelling-error driverctl: a
#   program's name. W devel-file-in-non-devel-package: a DKMS package
#   ships its sources. W dangerous-command-in-%pre rm: card-release.sh's
#   gc573_unbind_pending removes its own stale pid file in /run.
# tools/pkg/compare.sh lists what differs between two builds.
#
# Usage: tools/pkg/build.sh [-r REF] [--twice] [--out DIR] [--vm VM] [--control]
#        tools/pkg/build.sh --inside SRC OUT
set -euo pipefail
export LC_ALL=C TZ=UTC

NAME=gc573
PKG=gc573-dkms
die() { printf 'build.sh: %s\n' "$*" >&2; exit 1; }

# ---- inside: the packages from a tree extracted from git archive ----

# The template $1 with #VERSION#, #RELEASE#, #DATE#, #SIZE# filled in, and a
# line "#CHECKS#" or "#FILES#" replaced by the file $2 or $3
fill() {
	awk -v cf="${2:-}" -v ff="${3:-}" '
		$0 == "#CHECKS#" { while ((getline l < cf) > 0) print l; next }
		$0 == "#FILES#" { while ((getline l < ff) > 0) print l; next }
		{ print }' "$1" |
		sed -e "s|#VERSION#|$ver|g" -e "s|#RELEASE#|$rel|g" -e "s|#DATE#|$date|g" -e "s|#SIZE#|$size|g"
}

# The checks the packages make before they change anything: the functions
# precheck.sh calls, from card-release.sh as they are (its GC573_ settings
# and those functions), then precheck.sh
checks() {
	awk -v want=" gc573_cards gc573_dead_check gc573_starttime gc573_unbind_pending " '
		/^GC573_[A-Z_]+=/ { print; next }
		/^[a-z0-9_]+\(\) \{$/ {
			n = $1
			sub(/\(\)$/, "", n)
			on = index(want, " " n " ") > 0
			if (on)
				found[n] = 1
		}
		on { print }
		on && /^\}$/ { on = 0; print "" }
		END {
			k = split(want, w, " ")
			for (i = 1; i <= k; i++)
				if (!(w[i] in found)) {
					print "card-release.sh has no " w[i] > "/dev/stderr"
					exit 1
				}
		}' "$src/tools/card-release.sh"
	sed '/^# SPDX-License-Identifier/d' "$src/tools/pkg/precheck.sh"
}

# The "packaged" file beside the scripts; $1: the format
packaged() {
	printf '%s\n' "# The $PKG package's copy of install.sh and uninstall.sh (tools/pkg/build.sh):" \
		"# the DKMS tree they install in place, and the package manager." \
		"package=$PKG" "format=$1" "source=/usr/src/$NAME-$ver"
}

# Every file's and directory's time: SOURCE_DATE_EPOCH. $1: the tree
stamp() { find "$1" -exec touch -h -d "@$sde" {} +; }

inside() {
	src=$(cd "$1" && pwd)
	mkdir -p "$2"
	out=$(cd "$2" && pwd)
	sde=${SOURCE_DATE_EPOCH:?SOURCE_DATE_EPOCH is not set}
	rel=${GC573_PKG_REL:-1}
	control=
	if [ -n "${GC573_PKG_CONTROL:-}" ]; then
		control=$src/$GC573_PKG_CONTROL
		rel=0control
	fi
	ver=$(sed -n 's/^PACKAGE_VERSION="\(.*\)"/\1/p' "$src/dkms.conf")
	[ -n "$ver" ] || die "no PACKAGE_VERSION in $src/dkms.conf"
	date= size=
	umask 022
	st=$(mktemp -d)
	trap 'rm -rf "$st"' EXIT

	# what both packages hold
	R=$st/common
	install -d "$R/usr/src/$NAME-$ver/src" "$R/usr/share/$NAME"
	install -m 0644 "$src/dkms.conf" "$src/Makefile" "$src/Kbuild" "$R/usr/src/$NAME-$ver/"
	install -m 0644 "$src"/src/*.[ch] "$R/usr/src/$NAME-$ver/src/"
	for f in install uninstall; do
		sed '1s|^#!/usr/bin/env bash$|#!/bin/bash|' "$src/tools/$f.sh" > "$R/usr/share/$NAME/$f.sh"
		chmod 0755 "$R/usr/share/$NAME/$f.sh"
	done
	install -m 0644 "$src/tools/card-release.sh" "$R/usr/share/$NAME/"
	checks > "$st/checks"

	# ---- .deb ----
	D=$st/deb
	cp -a "$R" "$D"
	chmod 0755 "$D"
	packaged deb > "$D/usr/share/$NAME/packaged"
	doc=$D/usr/share/doc/$PKG
	install -d "$doc" "$D/DEBIAN"
	install -m 0644 "$src/tools/pkg/deb/copyright" "$doc/copyright"
	date=$(date -u -R -d "@$sde")
	fill "$src/tools/pkg/deb/changelog" | gzip -9n > "$doc/changelog.Debian.gz"
	gzip -9n < "$src/RELEASE-NOTES.md" > "$doc/RELEASE-NOTES.md.gz"
	gzip -9n < "$src/KNOWN-ISSUES.md" > "$doc/KNOWN-ISSUES.md.gz"
	chmod 0644 "$doc"/*
	for f in preinst postinst prerm postrm; do
		if [ -n "$control" ]; then
			[ -f "$control/$f" ] || continue
			fill "$control/$f" > "$D/DEBIAN/$f"
		else
			fill "$src/tools/pkg/deb/$f" "$st/checks" > "$D/DEBIAN/$f"
		fi
		chmod 0755 "$D/DEBIAN/$f"
	done
	(cd "$D" && find . -path ./DEBIAN -prune -o -type f -printf '%P\n' | sort | xargs -d '\n' md5sum) > "$D/DEBIAN/md5sums"
	# Installed-Size as dpkg-gencontrol counts it: KiB per file, rounded
	# up, and 1 per directory
	size=$(cd "$D" && find . -mindepth 1 -path ./DEBIAN -prune -o -printf '%y %s\n' |
		awk '$1 == "f" { s += int(($2 + 1023) / 1024); next } { s += 1 } END { print s }')
	fill "$src/tools/pkg/deb/control" > "$D/DEBIAN/control"
	chmod 0644 "$D/DEBIAN/md5sums" "$D/DEBIAN/control"
	stamp "$D"
	debf=${PKG}_${ver}-${rel}_all.deb
	SOURCE_DATE_EPOCH=$sde dpkg-deb --root-owner-group -Zxz -z9 --threads-max=1 --build "$D" "$out/$debf" > /dev/null

	# ---- .rpm ----
	P=$st/rpm
	install -d "$P/root" "$P/top/SOURCES" "$P/top/SPECS"
	cp -a "$R/." "$P/root/"
	packaged rpm > "$P/root/usr/share/$NAME/packaged"
	install -d "$P/root/usr/share/doc/$PKG" "$P/root/usr/share/licenses/$PKG"
	install -m 0644 "$src/RELEASE-NOTES.md" "$src/KNOWN-ISSUES.md" "$P/root/usr/share/doc/$PKG/"
	install -m 0644 "$src/LICENSE" "$P/root/usr/share/licenses/$PKG/"
	stamp "$P/root"
	tar --sort=name --mtime="@$sde" --owner=0 --group=0 --numeric-owner --format=gnu \
		-cf "$P/top/SOURCES/$PKG-root.tar" -C "$P" root
	# the file list: the package's own directories, its files; docs and
	# the license marked as such
	(cd "$P/root" && find . -mindepth 1 -printf '%y %P\n' | sort -k2) | awk -v pkg="$PKG" -v name="$NAME" '
		BEGIN { print "%defattr(-,root,root,-)" }
		$1 == "d" {
			if ($2 ~ "^usr/src/" name "-" || $2 == "usr/share/" name || $2 == "usr/share/doc/" pkg || $2 == "usr/share/licenses/" pkg)
				print "%dir /" $2
			next
		}
		$2 ~ "^usr/share/doc/" { print "%doc /" $2; next }
		$2 ~ "^usr/share/licenses/" { print "%license /" $2; next }
		{ print "/" $2 }' > "$st/files"
	sed 's/%/%%/g' "$st/checks" > "$st/checks.rpm"
	date=$(date -u -d "@$sde" '+%a %b %d %Y')
	fill "$src/tools/pkg/rpm/$PKG.spec" "$st/checks.rpm" "$st/files" > "$P/top/SPECS/$PKG.spec"
	if [ -n "$control" ]; then
		# the scriptlets, from "%pre" to "%files", are the control's
		awk -v cf="$control/scriptlets.spec" '
			/^%pre / { skip = 1; while ((getline l < cf) > 0) print l }
			/^%files$/ { skip = 0 }
			!skip { print }' "$P/top/SPECS/$PKG.spec" > "$st/spec"
		mv "$st/spec" "$P/top/SPECS/$PKG.spec"
	fi
	# file times clamped to SOURCE_DATE_EPOCH: rpm 6 has a policy macro
	# for it, older rpm the clamp macro
	case $(rpmbuild --version) in
	*" "[0-5].*) mtime=(--define "clamp_mtime_to_source_date_epoch 1") ;;
	*) mtime=(--define "build_mtime_policy clamp_to_source_date_epoch") ;;
	esac
	SOURCE_DATE_EPOCH=$sde rpmbuild -bb --nodeps --quiet \
		--define "_topdir $P/top" \
		--define "_rpmformat 4" \
		--define "_binary_payload w9.gzdio" \
		--define "_binary_filedigest_algorithm 8" \
		--define "_buildhost reproducible" \
		--define "use_source_date_epoch_as_buildtime 1" \
		"${mtime[@]}" \
		--define "source_date_epoch_from_changelog 0" \
		--define "__os_install_post %{nil}" \
		--define "_build_id_links none" \
		--define "debug_package %{nil}" \
		"$P/top/SPECS/$PKG.spec"
	rpmf=$PKG-$ver-$rel.noarch.rpm
	cp "$P/top/RPMS/noarch/$rpmf" "$out/"

	# ---- lint ----
	if command -v lintian > /dev/null; then
		lintian --info --display-info --pedantic --display-experimental --tag-display-limit 0 \
			"$out/$debf" > "$out/lintian.txt" 2>&1 || true
	fi
	if command -v rpmlint > /dev/null; then
		rpmlint "$out/$rpmf" > "$out/rpmlint.txt" 2>&1 || true
	fi
	{
		echo "built in: $(. /etc/os-release && echo "$PRETTY_NAME")"
		dpkg-deb --version | head -1
		rpmbuild --version
		gzip --version | head -1
		xz --version | head -1
		tar --version | head -1
		! command -v lintian > /dev/null || lintian --version
		! command -v rpmlint > /dev/null || echo "rpmlint $(rpmlint --version)"
	} > "$out/tools.txt"
}

if [ "${1:-}" = --inside ]; then
	[ $# = 3 ] || die "usage: build.sh --inside SRC OUT"
	inside "$2" "$3"
	exit 0
fi

# ---- on the host ----
REF=HEAD twice=0 OUT= VM=gc573-build control=
while [ $# -gt 0 ]; do
	case $1 in
	-r) REF=$2; shift 2 ;;
	--twice) twice=1; shift ;;
	--control) control=tests/pkg-control; shift ;;
	--out) OUT=$2; shift 2 ;;
	--vm) VM=$2; shift 2 ;;
	-h | --help) sed -n '3,/^set -euo/{/^set -euo/d; s/^# \{0,1\}//; p}' "$0"; exit 0 ;;
	*) die "unknown argument $1 (see --help)" ;;
	esac
done
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
commit=$(git -C "$root" rev-parse --verify "$REF^{commit}")
ver=$(git -C "$root" show "$commit:dkms.conf" | sed -n 's/^PACKAGE_VERSION="\(.*\)"/\1/p')
[ -n "$ver" ] || die "no PACKAGE_VERSION in dkms.conf at $REF"
rel=${GC573_PKG_REL:-1}
sde=$(git -C "$root" log -1 --format=%ct "$commit" -- dkms.conf Makefile Kbuild src \
	tools/install.sh tools/uninstall.sh tools/card-release.sh tools/pkg \
	RELEASE-NOTES.md KNOWN-ISSUES.md LICENSE)
if [ -n "$control" ]; then
	rel=0control
	[ -n "$OUT" ] || OUT=$(mktemp -d /tmp/gc573-control.XXXXXX)
fi
out=${OUT:-$root/dist/$ver}
mkdir -p "$out"
tgz=$NAME-$ver.tar.gz
debf=${PKG}_${ver}-${rel}_all.deb
rpmf=$PKG-$ver-$rel.noarch.rpm
rm -f "$out/$tgz" "$out/$debf" "$out/$rpmf" "$out/SHA256SUMS"

echo "ref $REF = $commit, version $ver-$rel, SOURCE_DATE_EPOCH $sde ($(date -u -d "@$sde" '+%F %T UTC'))"
git -C "$root" archive --format=tar --prefix="$NAME-$ver/" "$commit" | gzip -9n > "$out/$tgz"

SSH=(ssh -o BatchMode=yes -o ConnectTimeout=5)
SUDO=(sudo)
[ -t 0 ] || SUDO=(sudo -A)
started=0
if [ "$("${SUDO[@]}" virsh domstate "$VM" 2> /dev/null)" != running ]; then
	"${SUDO[@]}" virsh start "$VM" > /dev/null || die "cannot start $VM (tools/vms/create.sh build)"
	started=1
fi
for _ in $(seq 60); do "${SSH[@]}" "$VM" true 2> /dev/null && break; sleep 3; done
"${SSH[@]}" "$VM" true || die "no ssh to $VM"

# one build in the VM, into its directory $1, fetched into $2
vmbuild() {
	git -C "$root" archive --format=tar --prefix=src/ "$commit" |
		"${SSH[@]}" "$VM" "rm -rf ~/gc573-pkg && mkdir -p ~/gc573-pkg && tar -x -C ~/gc573-pkg"
	"${SSH[@]}" "$VM" "SOURCE_DATE_EPOCH=$sde GC573_PKG_REL=$rel GC573_PKG_CONTROL=$control bash ~/gc573-pkg/src/tools/pkg/build.sh --inside ~/gc573-pkg/src ~/gc573-pkg/$1"
	mkdir -p "$2"
	"${SSH[@]}" "$VM" "tar -c -C ~/gc573-pkg/$1 ." | tar -x -C "$2"
	"${SSH[@]}" "$VM" "rm -rf ~/gc573-pkg"
}
vmbuild out "$out"
same=
if [ "$twice" = 1 ]; then
	t2=$(mktemp -d)
	vmbuild out2 "$t2"
	git -C "$root" archive --format=tar --prefix="$NAME-$ver/" "$commit" | gzip -9n > "$t2/$tgz"
	same=yes
	for f in "$tgz" "$debf" "$rpmf"; do
		a=$(sha256sum < "$out/$f") b=$(sha256sum < "$t2/$f")
		echo "second build: $f ${a%% *} $([ "$a" = "$b" ] && echo same || echo "DIFFERS: ${b%% *}")"
		[ "$a" = "$b" ] || same=no
	done
	rm -rf "$t2"
fi
if [ "$started" = 1 ]; then
	"${SSH[@]}" "$VM" sudo poweroff > /dev/null 2>&1 || true
fi
(cd "$out" && sha256sum "$tgz" "$debf" "$rpmf") > "$out/SHA256SUMS"
{
	echo "commit: $commit"
	echo "version: $ver-$rel"
	echo "SOURCE_DATE_EPOCH: $sde ($(date -u -d "@$sde" '+%F %T UTC'))"
	echo "tarball: git archive --format=tar --prefix=$NAME-$ver/ $commit | gzip -9n ($(gzip --version | head -1))"
	cat "$out/tools.txt"
	[ -z "$same" ] || echo "second build identical: $same"
} > "$out/build-info.txt"
rm -f "$out/tools.txt"
cat "$out/build-info.txt"
cat "$out/SHA256SUMS"
echo "artifacts: $out"
[ "$same" != no ]
