#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Offline checks of tests/obs-av.py's judging on made-up times (no
recording, no OBS, no card): the audio timeline's intervals off the media
period (70 ms short within 1 ms: OBS's smoothing reset, INFO; within 1 s
of OBS's audio buffering line for the card's source: OBS's, INFO; any
other: FAIL), the buffering lines read from an OBS log (the recording's
start, the next day, another source, after the recording's stop), the
segments' late bound (BT.1359's +125 ms plus OBS's 70 ms smoothing and a
canvas frame) and the cross-check's ppm (the resets', the flashes').
Prints a RESULT line per check and FAILS N; exits 1 on any FAIL.

  tests/obs-av-check.py
"""
import contextlib
import importlib.util
import io
import os
import sys

import numpy as np

spec = importlib.util.spec_from_file_location(
    'obsav', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'obs-av.py'))
oa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oa)

fails = 0


def check(name, good, text):
    global fails
    print(f"RESULT {name} {'PASS' if good else 'FAIL'} ({text})")
    if not good:
        fails += 1


def bursts(n=120, P=1.0, t0=10.0, jumps=()):
    """N burst times a media period P apart from T0; each (index, ms) of
    JUMPS moves that burst and every later one by ms"""
    t = t0 + P * np.arange(n)
    for i, ms in jumps:
        t[i:] += ms / 1e3
    return t


def judge(bt, buffering=(), dur=0.0):
    """obs-av.py's output for one session of burst times BT, and its
    audio-timeline verdict (True: PASS)"""
    verdict = []

    def result(name, good, text):
        verdict.append(good)
        print(f"RESULT {name} {'PASS' if good else 'FAIL'} ({text})")
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        oa.timeline_result(result, oa.timeline(bt, [(0, 0.0, 1e9)], buffering), dur)
    return out.getvalue(), verdict[0] if verdict else None


def line(out, prefix):
    return next((x for x in out.splitlines() if x.startswith(prefix)), '')


# the audio timeline: (name, jumps, buffering, PASS expected, text in the output)
cases = [
    ('clean', [], [], True, 'OBS\'s own: 0 resets'),
    ('reset70', [(50, -70.0)], [], True, 'INFO audio-timeline OBS\'s smoothing resets'),
    ('reset69.2', [(50, -69.2)], [], True, 'resets (70 ms short, within 1 ms): 1'),
    ('reset70.9', [(50, -70.9)], [], True, 'resets (70 ms short, within 1 ms): 1'),
    ('minus68.5', [(50, -68.5)], [], False, 'other intervals off the media period: 59.9 s -68.5 ms'),
    ('minus50', [(50, -50.0)], [], False, 'other intervals off the media period: 60.0 s -50.0 ms'),
    ('minus90', [(50, -90.0)], [], False, 'other intervals off the media period: 59.9 s -90.0 ms'),
    ('plus70', [(50, +70.0)], [], False, 'other intervals off the media period: 60.1 s +70.0 ms'),
    # the soak's case: -91.3 ms, the buffering line between the two bursts
    ('buffering', [(50, -91.3)], [(59.3, 42)], True, 'within 1 s of OBS adding 42 ms of audio buffering'),
    # the line 1 s after the interval's end, just inside; 1.5 s after it
    ('buffering-edge', [(50, -91.3)], [(60.9, 42)], True, 'OBS adding 42 ms'),
    ('buffering-far', [(50, -91.3)], [(61.5, 42)], False, 'other intervals off the media period: 59.9 s -91.3 ms'),
    ('buffering-before', [(50, -91.3)], [(57.5, 21)], False, 'other intervals'),
    # a reset and a buffering line in one session, and a loss after them
    ('mixed', [(30, -70.0), (60, -91.3), (90, -40.0)], [(69.4, 42)], False,
     'OBS\'s own: 1 reset at its 70 ms threshold, 1 at its audio buffering; other intervals off the '
     'media period: 99.8 s -40.0 ms'),
]
for name, jumps, buf, want, text in cases:
    out, got = judge(bursts(jumps=jumps), buf)
    check(f'obsav-timeline-{name}', got == want and text in out,
          f'{"PASS" if want else "FAIL"} expected, {"PASS" if got else "FAIL"}; '
          f'{"text found" if text in out else "no " + repr(text)}: {line(out, "RESULT")[:160]}')

# at 59.94 Hz: the media period 1.001 s
out, got = judge(bursts(P=1.001, jumps=[(40, -70.0)]))
check('obsav-timeline-1001', got and 'AUDIO 0 P=1.001' in out and 'resets=50.0:-70.0' in out,
      line(out, 'AUDIO'))

# the cross-check's implied ppm: 70 ms x 26 / 86400 s = +21.1 ppm
out, _ = judge(bursts(), dur=86400.0)
r26 = [(float(i), -70.0) for i in range(26)]
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    oa.timeline_result(lambda *a: None, [(0, 1.0, 100, 0.0, r26, [(5.0, -91.3, 42)], [])], 86400.0)
t = line(buf.getvalue(), 'INFO audio-resets')
check('obsav-resets-ppm', '26 resets of 70 ms in 86400 s: +21.1 ppm' in t and '+21.9 with the 1' in t, t[:200])

# OBS's log: the recording's start, the next day, another source, the
# recording's stop
log = """23:59:50.000: v4l2-input: Start capture
23:59:58.000: ==== Recording Start ===============================================
00:00:03.500: adding 42 milliseconds of audio buffering, total audio buffering is now 42 milliseconds (source: GC573 audio)
00:00:04.000: adding 21 milliseconds of audio buffering, total audio buffering is now 63 milliseconds (source: Mic/Aux)
00:00:03.900: an older line out of order
12:00:00.000: adding 21 milliseconds of audio buffering, total audio buffering is now 84 milliseconds (source: GC573 audio)
23:59:59.000: (the next day)
00:00:01.000: adding 21 milliseconds of audio buffering, total audio buffering is now 105 milliseconds (source: GC573 audio)
00:00:02.000: ==== Recording Stop ================================================
00:00:03.000: adding 21 milliseconds of audio buffering, total audio buffering is now 126 milliseconds (source: GC573 audio)
"""
got = oa.obs_buffering(log.splitlines(True))
want = [(5.5, 42), (43202.0, 21), (86403.0, 21)]
check('obsav-obslog', got == want, f'{got} (expected {want})')
check('obsav-obslog-none', oa.obs_buffering(['12:00:00.000: adding 42 milliseconds of audio buffering, '
                                             'total audio buffering is now 42 milliseconds (source: GC573 '
                                             'audio)\n']) == [],
      'a buffering line before any recording start counts for nothing')


# segments: a 60 Hz canvas, a flash and a burst every second, each
# segment's bursts at an offset of its own
def seg_judge(offs_ms, edges):
    per = 1 / 60
    vt = np.arange(0, edges[-1] + 1, per)
    ft = np.arange(1.0, edges[-1], 1.0)
    bt = ft.copy()
    for k in range(len(edges) - 1):
        sel = (ft >= edges[k]) & (ft < edges[k + 1])
        bt[sel] += offs_ms[k] / 1e3
    pairs = list(zip(ft, bt - ft))
    late = oa.BT1359_LATE_MS + oa.SMOOTHING_MS + per * 1e3
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        bad, _rec, _spans, offs = oa.segments(vt, ft, bt, pairs, edges, late)
        oa.segments_info(offs)
    return bad, late, out.getvalue()


bad, late, out = seg_judge([+60.0, +200.0, +211.0, +215.0, -50.0, -40.0], [0, 100, 200, 300, 400, 500, 600])
check('obsav-segments-bound', bad == [3, 4] and abs(late - 211.67) < 0.01,
      f'late bound {late:+.2f} ms; NOT OK: segments {bad} (expected [3, 4]: +215 and -50 ms)')
t = line(out, 'INFO segments-offsets')
check('obsav-segments-info', "past BT.1359's own +125 ms: 3 (segments 1, 2, 3)" in t and
      'before its -45 ms: 1 (segments 4)' in t, t[:220])


# the flashes' ppm: a source whose clock runs on through the sessions, a
# flash every media period P of it (1 s at 60 Hz, 1.001 s at 59.94), each
# exact or shown at the next frame of a 60 Hz canvas (OBS's quantisation);
# PPM: a value, or one per session
def flashes(ppm, n_sess=480, secs=165, gap=15, quant=True, P=1.0):
    ft, spans, s0 = [], [], 3.0
    for k in range(n_sess):
        p = ppm[k % len(ppm)] if isinstance(ppm, list) else ppm
        Pk = P[k % len(P)] if isinstance(P, list) else P
        f = (s0 + Pk * np.arange(secs)) / (1 + p * 1e-6) + 0.004
        if quant:
            f = np.ceil(f * 60) / 60
        ft.append(f)
        spans.append((k, f[0] - 0.5, f[-1] + 0.5))
        s0 += Pk * secs + gap
    return np.concatenate(ft), spans


ft, spans = flashes(24.0, n_sess=4, quant=False)
_per, (p, n) = oa.source_ppm(ft, spans)
check('obsav-ppm-exact', abs(p - 24.0) < 0.05 and n == 4, f'{p:+.3f} ppm over {n} sessions (+24 expected)')
ft, spans = flashes(24.0)
_per, (p, n) = oa.source_ppm(ft, spans)
check('obsav-ppm-canvas', abs(p - 24.0) < 3.0 and n == 480,
      f'{p:+.2f} ppm over {n} sessions of 165 s on a 60 Hz canvas (+24 expected, within 3)')
# 59.94 Hz on the 60 Hz canvas: most flashes 60 canvas frames apart (1.000
# s), every 17th 61; a median would take the period for 1 s
ft, spans = flashes(13.0, P=1.001)
per, (p, n) = oa.source_ppm(ft, spans)
check('obsav-ppm-5994', abs(p - 13.0) < 3.0 and list(per) == [1.001],
      f'{p:+.2f} ppm over {n} sessions at 59.94 Hz (+13 expected, within 3), periods {sorted(per)}')
# the soak's rotation: 60 and 59.94 Hz sessions in turn, +24 and +13 ppm
ft, spans = flashes([24.0, 13.0], P=[1.0, 1.001])
per, (p, n) = oa.source_ppm(ft, spans)
p60, p5994 = per.get(1.0, (float('nan'), 0))[0], per.get(1.001, (float('nan'), 0))[0]
check('obsav-ppm-mixed', abs(p60 - 24.0) < 4.0 and abs(p5994 - 13.0) < 4.0 and 13.0 < p < 24.0,
      f'{p:+.2f} ppm pooled; {p60:+.2f} at 60 Hz (+24), {p5994:+.2f} at 59.94 Hz (+13), within 4')

print(f'FAILS {fails}')
sys.exit(1 if fails else 0)
