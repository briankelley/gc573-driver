# SPDX-License-Identifier: GPL-2.0
# The gc573-dkms package's checks before it changes anything: the .deb's
# preinst and its prerm for an upgrade, the .rpm's %pre. tools/pkg/build.sh
# puts the functions they use from tools/card-release.sh before this, as
# they are there (extracted, not rewritten), and a call of gc573_precheck
# after it. The same checks as install.sh and uninstall.sh make before they
# touch the card: refused (status 1, nothing changed) while the driver keeps
# a card dead until reboot (dead_cards, or the driver_override it leaves),
# or while an unbind of the card has not finished.

NAME=gc573
say() { printf '%s\n' "$*"; }

gc573_precheck() {
	local why
	if why=$(gc573_dead_check listed); then
		say "gc573-dkms: $why. Reboot first, then try again; nothing was changed" >&2
		return 1
	fi
	# before the driver_override read of the full check, which on some
	# kernels waits for that unbind
	if why=$(gc573_unbind_pending); then
		say "gc573-dkms: $why: a program holds the card's I2C or sound devices, and the unbind finishes once that program closes them. Try again after that; nothing was changed" >&2
		return 1
	fi
	if why=$(gc573_dead_check); then
		say "gc573-dkms: $why. Reboot first, then try again; nothing was changed" >&2
		return 1
	fi
	return 0
}
