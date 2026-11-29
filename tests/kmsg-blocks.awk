# SPDX-License-Identifier: GPL-2.0
# The kernel warnings in a case's kernel log (stdin), for tests/run.sh
# through lib.sh's warn_blocks and kmsg_judge. Prints each line with its
# class:
#   "A " a line of a kernel warning's report ("cut here" to "end trace")
#        whose WARNING: line matches a line of the case's allow list
#        (-v allow=FILE) that itself names "WARNING:": the whole report is
#        allowed, its call trace and registers too;
#   "K " a line of the kernel's known warning below, allowed whole in a
#        step that makes a device's prepare fail on purpose;
#   "I " after such a report's step, its INFO line (not a log line);
#   "N " every other line, which run.sh checks line by line.
#
# The known warning. On kernels with upstream 35e4a69b2003f ("PM: sleep:
# Allow pm_restrict_gfp_mask() stacking") and 12ffc3b1513e ("PM: Restrict
# swap use to later in the suspend sequence") but not a8d51efb5929 ("PM:
# sleep: Drop spurious WARN_ON() from pm_restore_gfp_mask()"), the GFP
# mask is restricted only once dpm_prepare() has succeeded, and
# dpm_resume_end() restores it either way: a device's failed prepare logs
#   WARNING: CPU: N PID: N at kernel/power/main.c:N pm_restore_gfp_mask+...
# from dpm_resume_end() in suspend_devices_and_enter(). EL10's
# 6.12.0-264.20.1 did in case 22's backstop step
# (logs/20261129-064222_6.12.0-264.20.1.el10_3.x86_64.log). The PM
# notifiers' refusal, the driver's normal one, comes before any prepare
# and logs none.
#
# A case names such steps (-v steps=FILE, lib.sh's
# kmsg_prepare_fail_step): one per line, the text of the step's kmsg_mark
# after its tag. A step's window runs from its mark to the first "PM:
# suspend exit" after it; another mark before that ends it unfinished.
# The report is K only when all of these hold:
# - in the window before it: one "PM: suspend entry"; gc573-sleep's
#   refusal ("gc573-sleep: system sleep refused: "); the PM core's line
#   for its -EBUSY ("gc573-sleep: PM: not prepared for power transition:
#   code -16", or the older "Device gc573-sleep not prepared ..."); "PM:
#   Some devices failed to suspend"; and no other device's failed prepare
#   or callback (another "not prepared", or a "returns -N" that is not
#   gc573_sleep_prepare's -16);
# - its WARNING: line is the one above; its kernel RIP ("RIP: 0010:") is
#   pm_restore_gfp_mask; the reliable frames of its call trace (those
#   without "?") are dpm_resume_end, then suspend_devices_and_enter, then
#   only frames of this list, in its order: enter_state, pm_suspend,
#   state_store, kobj_attr_store, sysfs_kf_write, kernfs_fop_write_iter,
#   vfs_write, ksys_write, __x64_sys_write, x64_sys_call, do_syscall_64,
#   entry_SYSCALL_64_after_hwframe (a suffix such as ".cold" dropped; no
#   module's frame);
# - it is the window's first such report, and from its end to the
#   window's "PM: suspend exit" no line says "fail", "error" or "returns
#   -N", and no new "PM: suspend entry" comes (a normal resume).
# Otherwise its lines are N: so are the same warning outside such a step,
# a second one, one in a window that does not end in "PM: suspend exit",
# and every other warning.

BEGIN {
	if (allow != "")
		while ((getline p < allow) > 0)
			if (p ~ /WARNING:/)
				pat[++np] = p
	if (steps != "")
		while ((getline p < steps) > 0)
			if (p != "")
				step[p] = 1
	n = split("enter_state pm_suspend state_store kobj_attr_store sysfs_kf_write kernfs_fop_write_iter vfs_write ksys_write __x64_sys_write x64_sys_call do_syscall_64 entry_SYSCALL_64_after_hwframe", cl, " ")
	for (i = 1; i <= n; i++)
		cpos[cl[i]] = i
}

function allowed(s,  i) {
	for (i = 1; i <= np; i++)
		if (s ~ pat[i])
			return 1
	return 0
}

# a log line's message: without its "[ seconds] " stamp and the caller's
# id after it ("[    T1] ", CONFIG_PRINTK_CALLER), where dmesg shows one
function msg(s,  i) {
	if (substr(s, 1, 1) == "[" && (i = index(s, "] ")) > 0)
		s = substr(s, i + 2)
	if (s ~ /^\[ *[TC][0-9]+\] /)
		s = substr(s, index(s, "] ") + 2)
	return s
}

# a line and its class: into the window's buffer while a window is open
function out(c, s) {
	if (inw) {
		wc[++nw] = c
		wl[nw] = s
	} else
		print c " " s
}

function openw(name) {
	inw = 1
	wname = name
	nw = 0
	wentry = wref = wnp = wfail = wother = wcand = wbad = 0
}

# the window's lines, its held report K when ok and the window's
# conditions hold (see the top), else N
function closew(ok,  i, c) {
	ok = ok && wcand && !wbad
	for (i = 1; i <= nw; i++) {
		c = wc[i]
		if (c == "?")
			c = ok ? "K" : "N"
		print c " " wl[i]
	}
	if (ok)
		print "I in step '" wname "': WARNING at kernel/power/main.c pm_restore_gfp_mask from dpm_resume_end() in suspend_devices_and_enter(), after gc573-sleep's prepare refused the sleep, then a normal resume: the kernel's own (upstream 35e4a69b2003f with 12ffc3b1513e restore the GFP mask without a restrict after a failed device prepare; a8d51efb5929 drops the warning), allowed"
	nw = 0
	inw = 0
}

# a line of the window outside any report
function watch(s,  m) {
	m = msg(s)
	if (!wcand) {
		if (index(m, "PM: suspend entry"))
			wentry++
		if (index(m, "gc573-sleep: system sleep refused: "))
			wref = 1
		if (index(m, "not prepared for power transition")) {
			if (m ~ /gc573-sleep:? (PM: )?not prepared for power transition: code -16/)
				wnp = 1
			else
				wother = 1
		}
		if (m ~ /returns -[0-9]/ && !index(m, "gc573_sleep_prepare [gc573] returns -16"))
			wother = 1
		if (index(m, "PM: Some devices failed to suspend"))
			wfail = 1
	} else if (m ~ /[Ff]ail|[Ee]rror|returns -[0-9]/ || index(m, "PM: suspend entry"))
		wbad = 1
}

# the report blk[1..nb] (its WARNING: line bw) is the known warning's
function known(  i, m, f, nf, prev, rip, tr) {
	if (bw !~ /WARNING: CPU: [0-9]+ PID: [0-9]+ at kernel\/power\/main\.c:[0-9]+ pm_restore_gfp_mask\+0x[0-9a-f]+\/0x[0-9a-f]+/)
		return 0
	rip = tr = nf = 0
	for (i = 1; i <= nb; i++) {
		m = msg(blk[i])
		if (!rip && index(m, "RIP: 0010:")) {
			if (index(m, "RIP: 0010:pm_restore_gfp_mask+") != 1)
				return 0
			rip = 1
		}
		if (index(m, "Call Trace:"))
			tr = 1
		if (!tr || m !~ /^ +[A-Za-z_][A-Za-z0-9_.]*\+0x[0-9a-f]+\/0x[0-9a-f]+/)
			continue
		if (m ~ /\[[A-Za-z0-9_]+\]/)
			return 0
		sub(/^ +/, "", m)
		sub(/\+.*/, "", m)
		sub(/\..*/, "", m)
		f[++nf] = m
	}
	if (!rip || nf < 2 || f[1] != "dpm_resume_end" || f[2] != "suspend_devices_and_enter")
		return 0
	prev = 0
	for (i = 3; i <= nf; i++) {
		if (!(f[i] in cpos) || cpos[f[i]] <= prev)
			return 0
		prev = cpos[f[i]]
	}
	return 1
}

# the report ends: complete (its "end trace" seen) or not
function endb(complete,  i, c) {
	c = "N"
	if (complete && okb)
		c = "A"
	else if (complete && inw && !wcand && wentry == 1 && wref && wnp &&
	    wfail && !wother && known()) {
		c = "?"
		wcand = 1
	}
	for (i = 1; i <= nb; i++)
		out(c, blk[i])
	nb = inb = okb = 0
	bw = ""
}

{
	if (index($0, "------------[ cut here ]------------")) {
		if (inb)
			endb(0)
		inb = 1
	}
	if (inb) {
		blk[++nb] = $0
		if ($0 ~ /WARNING: CPU: /) {
			okb = allowed($0)
			bw = $0
		}
		if (index($0, "---[ end trace "))
			endb(1)
		next
	}
	if (index($0, "gc573-test: ")) {
		if (inw)
			closew(0)
		name = substr($0, index($0, "gc573-test: ") + 12)
		sub(/^[^ ]* /, "", name)
		if (name in step)
			openw(name)
		out("N", $0)
		next
	}
	if (inw)
		watch($0)
	out("N", $0)
	if (inw && index(msg($0), "PM: suspend exit"))
		closew(1)
}

END {
	if (inb)
		endb(0)
	if (inw)
		closew(0)
}
