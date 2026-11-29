#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Has the test source settled? Reads gc573-aud -V -P's V lines (the
counter picture of avsync.sh --pattern or show.sh --counter: "V seq=N
ts_ns=T y=Y c=C", C -1 when the counter is unreadable) and looks for SECS
seconds straight in which the counter steps by exactly 1 from every frame
to the next: each source frame captured once. A frame whose counter is
unreadable (torn or blended) is passed over when the counter after it has
moved by the frames since the last readable one; a sequence gap ends a
run, as does any other step (0: a frame shown again; 2 or more: frames
skipped; a step back).

Prints one line, and exits 0 when such a run exists ("settled: ..."),
1 when not ("not settled: ..." with the longest run and what broke the
runs), 2 when the file has fewer than 2 V lines.

tests/live.sh drvsoak runs it before segment 0's capture (ds_settle).
Usage: source-settle.py FILE SECS
"""
import re
import sys

V = re.compile(r'^V seq=(\d+) ts_ns=(\d+) y=\d+ c=(-?\d+)')


def judge(rows, secs):
    """(settled, line) for rows of (seq, ts_ns, counter)"""
    rep = skip = back = gap = unread = 0
    best = (0.0, 0, 0)		# the longest run: seconds, first and last row
    start = None		# the row the current run began at
    prev = None			# the last readable row in it
    t0 = rows[0][1]
    for i, (seq, ts, c) in enumerate(rows):
        if i and seq - rows[i - 1][0] != 1:
            gap += 1
            start = prev = None
        if c < 0:
            unread += 1
            continue
        if prev is not None:
            step = (c - rows[prev][2]) % 65536
            want = i - prev
            if step != want:
                if step < want:
                    rep += 1
                elif step < 32768:
                    skip += 1
                else:
                    back += 1
                start = None
        if start is None:
            start = i
        prev = i
        run = (ts - rows[start][1]) / 1e9
        if run > best[0]:
            best = (run, start, i)
        if run >= secs:
            return True, (f"settled: {i - start + 1} frames from {(rows[start][1] - t0) / 1e9:.2f} s to "
                          f"{(ts - t0) / 1e9:.2f} s with every step +1; before them {rep} repeats, {skip} "
                          f"skips, {back} steps back, {gap} sequence gaps, {unread} unreadable")
    span = (rows[-1][1] - t0) / 1e9
    return False, (f"not settled: the longest run with every step +1 {best[0]:.2f} s"
                   + (f" (from {(rows[best[1]][1] - t0) / 1e9:.2f} s)" if best[0] > 0 else '')
                   + f" of the {secs:g} s wanted; {rep} repeats, {skip} skips, {back} steps back, "
                   f"{gap} sequence gaps, {unread} unreadable over {span:.2f} s")


def main(argv):
    if len(argv) != 3:
        print(__doc__.strip().splitlines()[-1], file=sys.stderr)
        return 2
    rows = []
    for line in open(argv[1], errors='replace'):
        m = V.match(line)
        if m:
            rows.append((int(m[1]), int(m[2]), int(m[3])))
    if len(rows) < 2:
        print(f"{len(rows)} frames with a counter in {argv[1]}: nothing to judge")
        return 2
    ok, line = judge(rows, float(argv[2]))
    print(line)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
