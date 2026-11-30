# SPDX-License-Identifier: GPL-2.0
# gc573-dkms for Fedora and RHEL/AlmaLinux 9 and 10 (dkms from EPEL there).
# tools/pkg/build.sh fills in the #...# fields and builds it from a staged
# tree (Source0); it sets the macros that make the build reproducible.
#
# Scriptlets:
# pre: refused, before anything is installed, while the driver keeps a
#   card dead until reboot or while an unbind of the card has not finished
#   (tools/pkg/precheck.sh, with the functions it uses from
#   tools/card-release.sh).
# posttrans: the package's copy of tools/install.sh, run with
#   --from-package, builds gc573 with DKMS for every kernel with headers and
#   takes the card as install.sh does without a terminal and without --yes;
#   with a persistent driverctl override it leaves the card alone and says
#   how to take it. After the whole transaction, so that an older version
#   has left DKMS. A refusal is reported (rpm does not undo an install for
#   it): run /usr/share/gc573/install.sh once the reason has gone.
# preun, removal ($1 = 0): the package's copy of tools/uninstall.sh with
#   --from-package: gc573 lets go of the card and is unloaded, the binding
#   install.sh made is undone (an override removed for good is put back),
#   and gc573 leaves DKMS. Its refusal fails the removal.
# preun, upgrade ($1 > 0): this version leaves DKMS while its tree is still
#   here (dkms cannot remove a version whose source has gone); gc573 stays
#   loaded with the card, and the new version's posttrans takes it over.

Name:           gc573-dkms
Version:        #VERSION#
Release:        #RELEASE#
Summary:        AVerMedia Live Gamer 4K (GC573) capture card driver (DKMS)
License:        GPL-2.0-only
URL:            https://github.com/briankelley/gc573-driver
Source0:        gc573-dkms-root.tar
BuildArch:      noarch
Requires:       dkms >= 3
Requires:       (kernel-devel-matched if kernel-core)
Requires:       bash

%description
A driver for the AVerMedia Live Gamer 4K (GC573) PCIe HDMI capture card,
written from a clean-room hardware specification. The card appears as a
standard V4L2 video device and an ALSA sound card, so OBS Studio and other
V4L2 and ALSA programs use it without plugins. This release captures HDMI
input up to 1080p60, with LPCM stereo audio at 48 kHz.

DKMS builds the module for every installed kernel that has headers, and
again for each new kernel. The driver takes the card when the package is
installed, unless a driverctl override keeps the card for another driver
(a card passed to a virtual machine): then the card is left alone, and
/usr/share/gc573/install.sh --this-boot or --permanent hands it over.

%prep
%setup -q -c -T
tar -xf %{SOURCE0}

%build

%install
cp -a root/. %{buildroot}/

%pre -p /bin/bash
set -euo pipefail
export LC_ALL=C

#CHECKS#

gc573_precheck || exit 1
exit 0

%posttrans -p /bin/bash
/usr/share/gc573/install.sh --from-package

%preun -p /bin/bash
if [ "$1" -eq 0 ]; then
	/usr/share/gc573/uninstall.sh --from-package
else
	dkms remove -m gc573 -v %{version} --all > /dev/null 2>&1 || :
fi

%files
#FILES#

%changelog
* #DATE# Brian Kelley <941328+briankelley@users.noreply.github.com> - #VERSION#-#RELEASE#
- Release 1.0.0: 1080p capture from the AVerMedia Live Gamer 4K (GC573) as
  a V4L2 video device and an ALSA sound card, built with DKMS
