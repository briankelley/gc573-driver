#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Run a command on a terminal of its own (a pty, 80x25, TERM=xterm), as a
user at a terminal would, and answer what it shows.

Each --step TEXT KEYS SECS waits up to SECS seconds for TEXT (a regular
expression) to appear in what the command has written to the terminal
(escape sequences removed) since the step before, then, once the terminal
has been quiet for 1.5 s, types KEYS (Python escapes: \\r Enter, \\t
Tab, \\x1b Esc). A step not seen in time is reported with the terminal's
last line, and then --unblock KEYS is typed every 3 s (if given) until
the command ends; the remaining steps are skipped. At the end the command's
exit status is printed, and the transcript with --transcript FILE.

Prints one line per step, "step N seen at T s: TEXT" or "step N NOT SEEN
within SECS s (at T s): TEXT", then "exit: STATUS after T s" (or "exit:
timeout" after --timeout, when the command is left running: it is never
killed).
Usage: pty-expect.py [--timeout S] [--unblock KEYS] [--transcript FILE]
                     [--step TEXT KEYS SECS]... -- COMMAND [ARG]...
"""
import argparse
import codecs
import os
import pty
import re
import select
import struct
import fcntl
import termios
import time

ANSI = re.compile(rb'\x1b\[[0-9;?]*[A-Za-z]|\x1b[()][A-Za-z0-9]|\x1b[=>78DEHMc]|[\x0e\x0f]')


def clean(b):
    t = ANSI.sub(b' ', b).decode('utf-8', 'replace')
    return re.sub(r'[ \t]+', ' ', t.replace('\r', ''))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--timeout', type=float, default=900)
    ap.add_argument('--unblock', default=None)
    ap.add_argument('--transcript', default=None)
    ap.add_argument('--step', nargs=3, action='append', default=[],
                    metavar=('TEXT', 'KEYS', 'SECS'))
    ap.add_argument('cmd', nargs=argparse.REMAINDER)
    a = ap.parse_args()
    cmd = a.cmd[1:] if a.cmd and a.cmd[0] == '--' else a.cmd
    if not cmd:
        ap.error('no command')
    keys = lambda s: codecs.decode(s, 'unicode_escape').encode()

    pid, fd = pty.fork()
    if pid == 0:
        os.environ['TERM'] = 'xterm'
        os.environ.pop('DEBIAN_FRONTEND', None)
        os.execvp(cmd[0], cmd)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', 25, 80, 0, 0))

    raw = b''
    seen_from = 0
    steps = list(a.step)
    n = 0
    step_t0 = time.monotonic()
    t0 = step_t0
    blocked = False
    last_unblock = 0.0
    status = None
    while True:
        now = time.monotonic()
        if now - t0 > a.timeout:
            break
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                d = b''
            if not d:
                break
            raw += d
        if not blocked and steps:
            text, k, secs = steps[0]
            if re.search(text, clean(raw[seen_from:])):
                n += 1
                print('step %d seen at %.0f s: %s' % (n, now - t0, text), flush=True)
                # the screen drawn whole: no output for 1.5 s (at most
                # 15 s); a key typed while the program still sets up its
                # terminal can be thrown away (a flush at its mode change)
                quiet_from = time.monotonic()
                while time.monotonic() - quiet_from < 1.5 and time.monotonic() - now < 15:
                    if select.select([fd], [], [], 0.1)[0]:
                        try:
                            d = os.read(fd, 65536)
                        except OSError:
                            d = b''
                        if not d:
                            break
                        raw += d
                        quiet_from = time.monotonic()
                os.write(fd, keys(k))
                seen_from = len(raw)
                steps.pop(0)
                step_t0 = time.monotonic()
            elif now - step_t0 > float(secs):
                n += 1
                print('step %d NOT SEEN within %s s (at %.0f s): %s' % (n, secs, now - t0, text), flush=True)
                last = [l.strip() for l in clean(raw).split('\n') if l.strip()]
                print('  the terminal\'s last line then: %s' % (last[-1][:200] if last else '(nothing)'), flush=True)
                blocked = True
                for s in steps[1:]:
                    n += 1
                    print('step %d skipped: %s' % (n, s[0]), flush=True)
                steps = []
        if blocked and a.unblock is not None and now - last_unblock > 3:
            os.write(fd, keys(a.unblock))
            last_unblock = now
        p, st = os.waitpid(pid, os.WNOHANG)
        if p == pid:
            status = st
            # what is left in the pty
            while select.select([fd], [], [], 0.2)[0]:
                try:
                    d = os.read(fd, 65536)
                except OSError:
                    break
                if not d:
                    break
                raw += d
            break
    # the terminal closed (its last process gone): the command's status
    # follows at once
    end = time.monotonic() + 30
    while status is None and time.monotonic() - t0 <= a.timeout and time.monotonic() < end:
        try:
            p, st = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            break
        if p == pid:
            status = st
            break
        time.sleep(0.2)
    # steps still waiting when the command ended
    for st in steps:
        n += 1
        print('step %d NOT SEEN before the command ended: %s' % (n, st[0]), flush=True)
    if a.transcript:
        with open(a.transcript, 'w') as f:
            f.write(clean(raw))
    if status is None:
        print('exit: timeout', flush=True)
        return 124
    rc = os.waitstatus_to_exitcode(status)
    print('exit: %d after %.0f s' % (rc, time.monotonic() - t0), flush=True)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
