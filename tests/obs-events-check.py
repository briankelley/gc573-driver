#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Offline checks of tests/obs-events.py's recording judge (recheck) on
made-up samples and counters (no recording, no OBS, no card): a sample's
kind by the counter's progress (progress()), the change window a sample
is in by any of its frames, first to last (sample_window()), the sample
times (sample_times(): from 1.0 s, and the first change REC_SETTLE after
StartRecord, after the first sample's frames) and the verdict
(judge_samples()). The case that made them: G5 of daedff8
(logs/20261128-234740_6.8.0-151-generic_live.log), whose first sample, at
1.0 s, began 0.41 s before the first change's step (1 s of settle then)
and read its last three frames after it (a part-drawn frame and two of
another picture, after the player stopped: their bands read as counter
0), outside every window by its first frame.
Prints a RESULT line per check and FAILS N; exits 1 on any FAIL.

  tests/obs-events-check.py
"""
import importlib.util
import os
import sys

spec = importlib.util.spec_from_file_location(
    'obsevents', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'obs-events.py'))
oe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oe)

fails = 0
N, FPS = 31, 60.0		# a sample's frames at 60 Hz: 0.5 s
SPAN = (N - 1) / FPS
# G5's (1 s of settle), and with REC_SETTLE's 2 s one second later
G5_WINDOWS = [('res-720p', 1.41, 6.76), ('res-1080p', 6.91, 12.28)]
WINDOWS = [('res-720p', 2.41, 7.76), ('res-1080p', 7.91, 13.28)]
# the G5 sample at 1.0 s, as band_counters() read it from the kept
# recording: the player's last new frame (173) at 1.417 s, held twice, a
# part-drawn frame (the band dark, the rest of the pattern still there) at
# 1.467 s, then another picture (classify(): bad, err 255)
G5_SAMPLE = list(range(148, 167)) + [166] + list(range(168, 174)) + [173, 173, 0, 0, 0]


def check(name, good, text):
    global fails
    print(f"RESULT {name} {'PASS' if good else 'FAIL'} ({text})")
    if not good:
        fails += 1


def samples(kinds, t0, every, windows):
    """Made-up samples of KINDS from T0, EVERY s apart, each in the window
    its frames are in"""
    return [(t0 + i * every, k, 0, '', oe.sample_window(t0 + i * every, SPAN, windows))
            for i, k in enumerate(kinds)]


# ---- a sample's progress ----
k, text = oe.progress(G5_SAMPLE, N, 60, FPS)
check('progress-g5-sample', k == 'jumpy' and text.startswith('moved 65388 in 30 frames'),
      f"G5's sample at 1.0 s, its last three counters 0 after the player stopped: {k}, {text}")
k, text = oe.progress(list(range(100, 131)), N, 60, FPS)
check('progress-live', k == 'live', f'31 counters one apart: {k}, {text}')
k, text = oe.progress(list(range(148, 167)) + [166] + list(range(168, 179)), N, 60, FPS)
check('progress-live-repeat', k == 'live', f'one counter held and the next one skipped: {k}, {text}')
k, text = oe.progress([500] * N, N, 60, FPS)
check('progress-frozen', k == 'frozen', f'one counter throughout: {k}, {text}')
# negative control: a real old counter, a pattern frame with an earlier
# value after newer ones, is jumpy wherever it is
k, text = oe.progress(list(range(400, 430)) + [200], N, 60, FPS)
check('progress-old-counter', k == 'jumpy', f'30 counters one apart, then an earlier one (200): {k}, {text}')
k, text = oe.progress([None] * 20 + [300] + [None] * 10, N, 60, FPS)
check('progress-unreadable', k == 'unreadable', f'one counter read: {k}, {text}')
k, text = oe.progress(list(range(1000, 1031)), N, 59.94, FPS)
check('progress-rate', k == 'live', f'one apart, judged at 59.94 Hz: {k}, {text}')

# ---- the window a sample's frames are in ----
w = oe.sample_window(1.0, SPAN, G5_WINDOWS)
check('window-span-crosses-start', w is not None and w[0] == 'res-720p',
      f"G5's first sample, frames 1.00..1.50 s, res-720p from 1.41 s: {w}")
w = oe.sample_window(0.75, SPAN, G5_WINDOWS)
check('window-before', w is None, f'frames 0.75..1.25 s, the first window from 1.41 s: {w}')
w = oe.sample_window(6.5, SPAN, G5_WINDOWS)
check('window-inside', w is not None and w[0] == 'res-720p', f'frames 6.50..7.00 s: {w}')
w = oe.sample_window(6.77, SPAN, [('res-720p', 1.41, 6.76)])
check('window-after', w is None, f'frames 6.77..7.27 s, the window to 6.76 s: {w}')
w = oe.sample_window(12.5, SPAN, G5_WINDOWS)
check('window-after-last', w is None, f'frames 12.50..13.00 s, the last window to 12.28 s: {w}')
w = oe.sample_window(3.0, SPAN, [('res-720p', 1.41, None)])
check('window-none', w is None, f'a change without a window (not recovered by itself): {w}')

# ---- the sample times and the settle ----
t = oe.sample_times(18.0, 2)
check('times-default', t == [1.0, 3.0, 5.0, 7.0, 9.0, 11.0, 13.0, 15.0], f'18 s every 2 s: {t}')
t = oe.sample_times(18.0, 2, 0.75)
check('times-start', t[0] == 0.75 and len(t) == 8, f'--start 0.75 (a recording from before REC_SETTLE): {t}')
first = oe.sample_times(18.0, 2)[0]
check('settle-after-first-sample', first + SPAN < oe.REC_SETTLE,
      f'the first sample, frames {first:.2f}..{first + SPAN:.2f} s, ends before REC_SETTLE '
      f'({oe.REC_SETTLE} s), before which no change starts')

# ---- the verdict ----
good, text = oe.judge_samples(samples(['live', 'bad', 'bad', 'bad', 'black', 'bad', 'bad', 'live', 'live'], 1.0, 2,
                                      WINDOWS), WINDOWS)
check('judge-settle', good, f'with the 2 s settle: the first and last live, the others in a window: {good}, {text}')
good, text = oe.judge_samples(samples(['jumpy', 'bad', 'bad', 'bad', 'black', 'bad', 'live', 'live'], 1.0, 2,
                                      G5_WINDOWS), G5_WINDOWS)
check('judge-g5-from-1.0', not good,
      f"G5's samples from 1.0 s, by its log: the first in res-720p now, but not live: {good}, {text}")
good, text = oe.judge_samples(samples(['live', 'bad', 'bad', 'bad', 'black', 'bad', 'live', 'live'], 0.75, 2,
                                      G5_WINDOWS), G5_WINDOWS)
check('judge-g5-start-0.75', good, f"G5's timeline from 0.75 s (--start): {good}, {text}")
# negative control: a real old counter well outside any window fails
early = [('res-720p', 2.41, 4.0)]
good, text = oe.judge_samples(samples(['live', 'bad', 'live', 'jumpy', 'live'], 1.0, 2, early), early)
check('judge-old-counter-outside', not good,
      f'a jumpy sample at 7.0 s, the only window 2.41..4.00 s: {good}, {text}')
good, text = oe.judge_samples(samples(['live', 'bad', 'bad', 'bad', 'black', 'bad', 'bad', 'bad', 'live'], 1.0, 2,
                                      WINDOWS), WINDOWS)
check('judge-outside-after-window', not good, f'bad at 15.0 s, after the last window: {good}, {text}')
good, text = oe.judge_samples(samples(['jumpy', 'bad', 'live'], 1.0, 2, [('res-720p', 1.2, 4.0)]),
                              [('res-720p', 1.2, 4.0)])
check('judge-first-windowed', not good,
      f'the first sample in a window but not live: the start not shown live: {good}, {text}')
good, text = oe.judge_samples(samples(['live', 'bad', 'bad', 'bad', 'black', 'bad', 'bad', 'live', 'bad'], 1.0, 2,
                                      WINDOWS), WINDOWS)
check('judge-last-not-live', not good, f'the last sample bad: {good}, {text}')
nowin = [('res-720p', 2.41, None)]
good, text = oe.judge_samples(samples(['live', 'bad', 'live'], 1.0, 2, nowin), nowin)
check('judge-no-window', not good, f'bad after a change that did not recover by itself: {good}, {text}')
good, text = oe.judge_samples(samples(['live', 'live', 'live'], 1.0, 2, []), [])
check('judge-no-change', good, f'no changes, all live: {good}, {text}')
# ACROSS (obssoak) and plain (obs): as they were
good, text = oe.judge_samples(samples(['live', 'bad', 'live', 'black', 'live'], 1.0, 30, None), None, True)
check('judge-across', good, f'ACROSS, one not live at a time: {good}, {text}')
good, text = oe.judge_samples(samples(['live', 'bad', 'black', 'live'], 1.0, 30, None), None, True)
check('judge-across-two', not good, f'ACROSS, two in a row not live: {good}, {text}')
good, text = oe.judge_samples(samples(['live', 'live', 'frozen'], 1.0, 5, None), None)
check('judge-plain', not good, f'plain, one frozen: {good}, {text}')

print(f'FAILS {fails}')
sys.exit(1 if fails else 0)
