#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""A/V offset in a recording of tools/testsrc/avsync.sh (an OBS recording
of the GC573 sources, tests/live.sh step obsav): the time of each flash
frame in the file against the onset of its tone burst in the file.

  obs-av.py FILE [--min-secs S] [--segments T1,T2,..] [--box X0,Y0,X1,Y1] [--ref MS]
            [--obs-log LOG] [--cache NPZ]

Times are the file's own: the video frame's presentation time, and for
audio the decoded frame's presentation time plus the sample's place in it
(so AAC priming and any gap the muxer recorded count as they play).
Prints RESULT lines:
  flashes   flash frames found (luma) and how many have a burst within
            0.5 s, half the flash interval, so an offset of any size shows
            in "offset" (PASS: all but the first and last)
  video     frame intervals: count and largest gap (PASS: no interval over
            1.5 frame periods)
  offset    burst onset - flash frame: mean, std, min, max (PASS: |mean| <=
            45 ms, the ITU-R BT.1359 audio-lead detectability limit, and std
            <= 10 ms). OBS shows a source frame in the next frame of its own
            60 Hz canvas, and the two clocks differ a little, so the offset
            takes two values a frame period apart in changing proportion
  drift     slope of a line through the offsets, and the means per minute
            (PASS: the line moves less than one frame period over the run;
            SKIP under 5 min: OBS's canvas beats against the source's rate,
            which steps the offset by a frame period every few minutes)
--ref MS: the source's own offset in this avsync.sh session, measured with
the driver's timestamps just before (tests/live.sh step obsav). The source's
offset depends on the host's audio path and changes from one session to the
next (PipeWire backend: +24 to +45 ms, audio late), so "offset" then judges
the recording's mean minus MS, OBS's own part, against the same limits.
--box: the flash is a box at these fractions of the frame (avsync.sh
--pattern: 0.70,0.88,0.92,0.92), not the whole frame.
  audio-timeline  the bursts' intervals in the file, per source session
            (from where the pairs come back after a change, + 3 s): each a
            whole number of media periods (n/fps: 1 s at 60 Hz, 1.001 s at
            59.94) within 4 ms. OBS lays an ALSA source's samples back to
            back while their timestamps stay within 70 ms of where it
            expects them (libobs TS_SMOOTHING_THRESHOLD), so the bursts keep
            the media period exactly, while the source's audio clock runs
            against the host's (the HDMI audio clock, about +25 ppm here)
            and OBS's own A/V offset grows by that difference. Once it is
            70 ms, libobs places a packet at its own timestamp again: 70 ms
            of audio are overwritten, and one interval comes 70 ms short (a
            reset: 70 ms short within 1 ms, INFO and counted). An interval
            off by anything else within 1 s of OBS's own log line "adding N
            milliseconds of audio buffering ... (source: GC573 audio)"
            (--obs-log) is OBS's too: INFO, with N (the 24 h host soak's
            first reset came with OBS's one buffering line, -91.3 ms:
            tests/logs/20261128T2050Z-soak24-end.log). Any other
            interval off the media period FAILs: audio lost or added in a
            session, which the driver must not do (its stream keeps time
            through input changes). Per session a line
  AUDIO K P=S bursts=N ppm=+X resets=T:MS,.. buffering=T:MS:N,.. other=T:MS,..
            (ppm: the bursts' period against the media period; 0 when OBS
            lays the samples back to back). Then INFO audio-resets, a
            cross-check (not judged): the source's clock against the
            system's that the resets imply, 70 ms x resets / the file's
            length, beside the same measured from the flash frames' times
            (the whole media periods from each session's first flash to its
            last against the time between them, summed over the sessions:
            OBS's canvas puts each flash on its next 60 Hz frame, a frame at
            most at either end, which a long run averages out)
With --segments (seconds from the first video frame): per segment a line
  SEGMENT K START END flashes=N bursts=N back=+S pairs_after=N offset=MS ok
(back: where flashes and bursts pair again after the change) and a RESULT
segments line: each segment paired again, with at least every other
second's flash paired from there (OBS without buffering drops a one-frame
flash at times), and a mean offset within ITU-R BT.1359's detectability
limits widened by OBS's own share over a long run: audio at most 45 ms
early, and late at most 125 ms plus libobs's 70 ms smoothing threshold plus
one frame of OBS's canvas (16.7 ms at 60 Hz). INFO segments-offsets: their
distribution, with those past BT.1359's own +125 ms. Flashes, offset and
drift are then not judged over the whole file (the source restarts at each
change, with an offset of its own).
--obs-log LOG: OBS's log of the run (its lines from before the recording's
start on): the buffering lines' times, from the "==== Recording Start" line
(the file's start). --cache NPZ: the times taken from the file (the slow
part: every frame decoded) are saved there and read back on the next run
with the same FILE and --box, for re-judging a recording offline.
"""
import argparse
import json
import os
import re
import subprocess
import sys

import numpy as np

# libobs's TS_SMOOTHING_THRESHOLD: a reset puts the audio 70 ms back
RESET_MS, RESET_TOL_MS = -70.0, 1.0
# an interval this near (s) a buffering line for the card's source is OBS's
BUFFERING_NEAR_S = 1.0
AUDIO_SOURCE = 'GC573 audio'	# tests/obs-check.py's name for the ALSA source
# ITU-R BT.1359: audio at most 45 ms early and 125 ms late; a segment may
# be late by libobs's smoothing threshold and one canvas frame more
BT1359_EARLY_MS, BT1359_LATE_MS, SMOOTHING_MS = -45.0, 125.0, 70.0


def run(cmd):
    return subprocess.run(cmd, check=True, capture_output=True).stdout


def video(path, box=None):
    """Each frame's presentation time and mean luma (of the box). The times
    come from the packets, sorted (no decode: a second decode of a 2-hour
    recording would double the time), unless their count differs from the
    decoded frames'; then from ffprobe's frames"""
    vf = 'scale=32:18,format=gray'
    if box:
        x0, y0, x1, y1 = box
        vf = f'crop=iw*{x1 - x0}:ih*{y1 - y0}:iw*{x0}:ih*{y0},' + vf
    raw = run(['ffmpeg', '-v', 'error', '-i', path, '-map', '0:v:0', '-fps_mode',
               'passthrough', '-vf', vf, '-f', 'rawvideo', '-'])
    y = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 32 * 18).mean(axis=1)
    t = np.sort(np.array([float(v) for v in run(['ffprobe', '-v', 'error', '-select_streams', 'v:0',
                                                  '-show_entries', 'packet=pts_time', '-of', 'csv=p=0',
                                                  path]).split() if v and v != b'N/A']))
    if len(t) != len(y):
        fr = json.loads(run(['ffprobe', '-v', 'error', '-select_streams', 'v:0',
                             '-show_entries', 'frame=best_effort_timestamp_time',
                             '-of', 'json', path]))['frames']
        t = np.array([float(f['best_effort_timestamp_time']) for f in fr])
    n = min(len(t), len(y))
    return t[:n], y[:n]


def envelopes(path, chunk=48000 * 60):
    """|left| + |right| of the decoded audio, a minute at a time (a 2-hour
    recording is 1.4 GB of samples: never all in memory)"""
    p = subprocess.Popen(['ffmpeg', '-v', 'error', '-i', path, '-map', '0:a:0', '-f', 's16le',
                          '-ac', '2', '-ar', '48000', '-'], stdout=subprocess.PIPE)
    while True:
        b = p.stdout.read(chunk * 4)
        if not b:
            break
        x = np.frombuffer(b[:len(b) // 4 * 4], dtype=np.int16).reshape(-1, 2).astype(np.int32)
        yield np.abs(x).sum(axis=1)
    p.wait()


def audio(path):
    """Sample count, burst onsets (sample indices), and each decoded frame's
    presentation time and first sample"""
    fr = json.loads(run(['ffprobe', '-v', 'error', '-select_streams', 'a:0',
                         '-show_entries', 'frame=pts_time,nb_samples', '-of', 'json',
                         path]))['frames']
    pts = np.array([float(f['pts_time']) for f in fr])
    ns = np.array([int(f['nb_samples']) for f in fr])
    start = np.concatenate([[0], np.cumsum(ns)[:-1]])
    peak = max((int(e.max()) for e in envelopes(path) if len(e)), default=0)
    n, on = 0, []
    thr, last = max(0.1 * peak, 500), -10 ** 9
    for e in envelopes(path):
        for i in np.flatnonzero(e > thr) + n:
            if i - last > 48000 // 5:
                on.append(int(i))
            last = i
        n += len(e)
    return n, np.array(on, dtype=np.int64), pts, start


def sample_time(i, pts, start, rate=48000):
    k = np.searchsorted(start, i, side='right') - 1
    return pts[k] + (i - start[k]) / rate


def extract(path, box, cache=''):
    """video() and audio() of PATH, through the cache file CACHE when given
    (kept only for the same file, size and box)"""
    key = f'{os.path.abspath(path)} {os.path.getsize(path)} {box}'
    if cache and os.path.exists(cache):
        z = np.load(cache)
        if str(z['key']) == key:
            return z['vt'], z['vy'], int(z['nsamp']), z['on'], z['apts'], z['astart']
    vt, vy = video(path, [float(x) for x in box.split(',')] if box else None)
    nsamp, on, apts, astart = audio(path)
    if cache:
        np.savez(cache, key=key, vt=vt, vy=vy, nsamp=nsamp, on=on, apts=apts, astart=astart)
    return vt, vy, nsamp, on, apts, astart


OBS_LINE = re.compile(r'^(\d\d):(\d\d):(\d\d)\.(\d\d\d): (.*)$')
OBS_BUFFERING = re.compile(r'adding (\d+) milliseconds of audio buffering, total audio buffering '
                           r'is now \d+ milliseconds \(source: (.*)\)\s*$')


def obs_buffering(lines, source=AUDIO_SOURCE):
    """[(time, N ms)] of OBS's "adding N milliseconds of audio buffering"
    lines for SOURCE in OBS's log LINES while it recorded, in seconds from
    the "==== Recording Start" line before them. The log has the time of
    day only: one more than 12 h earlier than the line before it is the
    next day's"""
    out, start, day, prev = [], None, 0, None
    for line in lines:
        m = OBS_LINE.match(line.rstrip('\r\n'))
        if not m:
            continue
        tod = int(m[1]) * 3600 + int(m[2]) * 60 + int(m[3]) + int(m[4]) / 1000
        if prev is not None and tod < prev - 43200:
            day += 1
        prev = tod
        t, text = day * 86400 + tod, m[5]
        if text.startswith('==== Recording Start'):
            start = t
        elif text.startswith('==== Recording Stop'):
            start = None
        elif start is not None:
            b = OBS_BUFFERING.search(text)
            if b and b[2] == source:
                out.append((round(t - start, 3), int(b[1])))
    return out


def timeline(bt, spans, buffering=()):
    """[(K, media period, bursts, ppm, resets, bufs, other)] for each span
    (K, t0, t1) of burst times BT (s): the media period (1 s or 1.001 s, by
    the median interval), the bursts' period against it over the regular
    intervals (ppm), and the intervals off a whole number of media periods
    by 4 ms or more, as (time, deviation in ms): resets (70 ms short within
    1 ms: libobs placing a packet at its own timestamp again), bufs (as
    (time, deviation, N): any other within BUFFERING_NEAR_S of one of
    BUFFERING's (time, N ms), OBS adding audio buffering for the card's
    source) and other"""
    out = []
    for k, t0, t1 in spans:
        b = bt[(bt >= t0) & (bt < t1)]
        if len(b) < 10:
            continue
        P = 1.001 if abs(float(np.median(np.diff(b))) - 1.001) < 0.0005 else 1.0
        n = np.round(np.diff(b) / P)
        d = np.diff(b) - P * n
        reg = np.abs(d) < 0.004
        ppm = float(d[reg].sum() / (P * n[reg].sum()) * 1e6) if n[reg].sum() else 0.0
        resets, bufs, other = [], [], []
        for i in np.flatnonzero(~reg):
            t, ms = float(b[i + 1]), float(d[i] * 1e3)
            near = [x for tb, x in buffering
                    if b[i] - BUFFERING_NEAR_S <= tb <= b[i + 1] + BUFFERING_NEAR_S]
            if abs(ms - RESET_MS) <= RESET_TOL_MS:
                resets.append((t, ms))
            elif near:
                bufs.append((t, ms, near[0]))
            else:
                other.append((t, ms))
        out.append((k, P, len(b), ppm, resets, bufs, other))
    return out


def source_ppm(ft, spans):
    """The source's clock against the file's (the system's), from the flash
    times FT in each span (K, t0, t1): the whole media periods from its
    first flash to its last against the time between them, summed over the
    spans (OBS's 60 Hz canvas puts each flash on its next frame, an error of
    a frame at most at either end). {media period: (ppm, spans)} and the
    pooled (ppm, spans); ppm > 0: the source runs fast. The media period by
    the mean interval under 1.5 s (a missed flash left out): at 59.94 Hz the
    canvas shows most flashes 60 frames apart, 1.000 s, and every 17th 61"""
    acc = {}
    for _k, t0, t1 in spans:
        f = ft[(ft >= t0) & (ft < t1)]
        d = np.diff(f)
        d = d[d < 1.5]
        if len(f) < 10 or not len(d):
            continue
        P = 1.001 if abs(float(d.mean()) - 1.001) < 0.0005 else 1.0
        span = float(f[-1] - f[0])
        s = acc.setdefault(P, [0.0, 0.0, 0])
        s[0] += round(span / P) * P
        s[1] += span
        s[2] += 1

    def ppm(nominal, measured):
        return (nominal / measured - 1) * 1e6 if measured > 0 else float('nan')
    per = {P: (ppm(s[0], s[1]), s[2]) for P, s in acc.items()}
    return per, (ppm(sum(s[0] for s in acc.values()), sum(s[1] for s in acc.values())),
                 sum(s[2] for s in acc.values()))


def timeline_result(result, tl, dur=0.0, src=None):
    """the AUDIO, INFO and RESULT audio-timeline lines from timeline()'s
    list; DUR (s) and SRC (source_ppm()'s) for INFO audio-resets"""
    for k, P, n, ppm, resets, bufs, other in tl:
        print(f'AUDIO {k} P={P:.3f} bursts={n} ppm={ppm:+.2f} '
              f'resets={",".join(f"{t:.1f}:{x:+.1f}" for t, x in resets) or "-"} '
              f'buffering={",".join(f"{t:.1f}:{x:+.1f}:{nb}" for t, x, nb in bufs) or "-"} '
              f'other={",".join(f"{t:.1f}:{x:+.1f}" for t, x in other) or "-"}')
    if not tl:
        print('RESULT audio-timeline SKIP (no source session with 10 bursts or more)')
        return
    allr = [x for *_, r, _b, _o in tl for x in r]
    allb = [x for *_, b, _o in tl for x in b]
    allo = [x for *_, o in tl for x in o]
    ppms = [x[3] for x in tl]
    if allr:
        print(f"INFO audio-timeline OBS's smoothing resets (70 ms short, within {RESET_TOL_MS:.0f} ms): "
              f"{len(allr)}: {', '.join(f'{t:.1f} s {x:+.1f} ms' for t, x in allr)}")
    for t, x, nb in allb:
        print(f"INFO audio-timeline OBS's audio buffering: the interval at {t:.1f} s, {x:+.1f} ms, "
              f"within {BUFFERING_NEAR_S:.0f} s of OBS adding {nb} ms of audio buffering ({AUDIO_SOURCE})")
    result('audio-timeline', not allo,
           f'{len(tl)} source session{"s" if len(tl) > 1 else ""}: the bursts\' period against the media '
           f'period {min(ppms):+.2f} to {max(ppms):+.2f} ppm (0: OBS lays the samples back to back); '
           f'OBS\'s own: {len(allr)} reset{"" if len(allr) == 1 else "s"} at its 70 ms threshold, '
           f'{len(allb)} at its audio buffering'
           + (f"; other intervals off the media period: "
              f"{', '.join(f'{t:.1f} s {x:+.1f} ms' for t, x in allo[:10])}"
              + (f' (+{len(allo) - 10} more)' if len(allo) > 10 else '') if allo else ''))
    if dur > 0:
        def imp(c):
            return -RESET_MS * 1e-3 * c / dur * 1e6
        text = (f'{len(allr)} reset{"" if len(allr) == 1 else "s"} of 70 ms in {dur:.0f} s: '
                f'{imp(len(allr)):+.1f} ppm, the source against the system clock that they imply'
                + (f' ({imp(len(allr) + len(allb)):+.1f} with the {len(allb)} at OBS\'s buffering)' if allb else ''))
        if src:
            per, (pall, nall) = src
            byp = ', '.join(f'{p:+.1f} ppm at {1 / P * 60:.2f} Hz ({n} sessions)'
                            for P, (p, n) in sorted(per.items()))
            text += (f'; from the flash frames\' times: {pall:+.1f} ppm over {nall} '
                     f'session{"" if nall == 1 else "s"}' + (f' ({byp})' if len(per) > 1 else ''))
        print(f'INFO audio-resets {text} (a cross-check, not judged)')


def segments(vt, ft, bt, pairs, edges, late_ms):
    """Per segment (from one change to the next, EDGES in seconds from the
    first video frame): where the pictures and sound come back paired (the
    pair after the longest gap between pairs, counted from the segment's
    start), and from there at least every other second's flash paired, with
    a mean offset from BT1359_EARLY_MS to LATE_MS. The source restarts at
    each change with an offset of its own. Prints a SEGMENT line each;
    returns (bad segments, the times paired again after a change, the audio
    timeline's spans, [(K, mean offset ms)])"""
    bad_segs, rec, spans, offs = [], [], [], []
    for k in range(len(edges) - 1):
        lo, hi = vt[0] + edges[k], vt[0] + edges[k + 1]
        f = ft[(ft >= lo) & (ft < hi)] - vt[0]
        b = bt[(bt >= lo) & (bt < hi)] - vt[0]
        pk = [(t - vt[0], o) for t, o in pairs if lo <= t < hi]
        back = None
        if pk:
            times = [edges[k]] + [t for t, _ in pk]
            gaps = np.diff(times)
            g = int(np.argmax(gaps))
            # the longest gap is the change's only if it is longer than
            # one missed flash: OBS's 60 Hz canvas skips a frame of a
            # 60.0016 Hz source every 10.75 min, now and then a flash
            # (the obsside run of 2026-11-26: seg 4 "back" +58.9 s)
            back = times[g + 1] if g == 0 or gaps[g] > 2.5 else times[1]
            pk = [x for x in pk if x[0] >= back]
        po = [o for _, o in pk]
        steady = edges[k + 1] - back if back is not None else 0
        mean = float(np.mean(po)) * 1e3 if po else None
        good = bool(pk) and len(pk) >= steady / 2 and BT1359_EARLY_MS <= mean <= late_ms
        if k > 0 and back is not None:
            rec.append(back - edges[k])
        # the audio timeline from 15 s after the change (the source has
        # restarted by then), whether or not flashes pair yet
        spans.append((k, vt[0] + edges[k] + (15 if k else 3), vt[0] + edges[k + 1] - 1))
        if not good:
            bad_segs.append(k)
        if mean is not None:
            offs.append((k, mean))
        print(f'SEGMENT {k} {edges[k]:.1f} {edges[k + 1]:.1f} flashes={len(f)} bursts={len(b)} '
              f'back={f"+{back - edges[k]:.2f}" if back is not None else "-"} pairs_after={len(po)} '
              f'offset={f"{mean:+.1f}" if po else "-"} {"ok" if good else "NOT OK"}')
    return bad_segs, rec, spans, offs


def segments_info(offs):
    """INFO segments-offsets: the segments' mean offsets, and which are past
    BT.1359's own limits"""
    if not offs:
        return
    m = np.array([o for _, o in offs])
    late = [k for k, o in offs if o > BT1359_LATE_MS]
    early = [k for k, o in offs if o < BT1359_EARLY_MS]
    q = np.percentile(m, [5, 25, 50, 75, 95])
    print(f'INFO segments-offsets {len(m)} segments\' mean offsets: {m.min():+.1f} to {m.max():+.1f} ms '
          f'(5/25/50/75/95th percentiles {" ".join(f"{x:+.1f}" for x in q)}); past BT.1359\'s own '
          f'{BT1359_LATE_MS:+.0f} ms: {len(late)}' + (f' (segments {", ".join(map(str, late))})' if late else '')
          + f', before its {BT1359_EARLY_MS:+.0f} ms: {len(early)}'
          + (f' (segments {", ".join(map(str, early))})' if early else ''))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('file')
    ap.add_argument('--min-secs', type=float, default=0)
    ap.add_argument('--segments', default='')
    ap.add_argument('--box', default='')
    ap.add_argument('--ref', type=float, default=None)
    ap.add_argument('--obs-log', default='')
    ap.add_argument('--cache', default='')
    a = ap.parse_args()
    ok = True

    def result(name, good, text):
        nonlocal ok
        ok &= good
        print(f"RESULT {name} {'PASS' if good else 'FAIL'} ({text})")

    buffering = []
    if a.obs_log:
        with open(a.obs_log, errors='replace') as fh:
            buffering = obs_buffering(fh)
        print(f'OBSLOG {len(buffering)} audio buffering line{"" if len(buffering) == 1 else "s"} for '
              f'{AUDIO_SOURCE} while it recorded'
              + (f": {', '.join(f'{t:.1f} s +{n} ms' for t, n in buffering)}" if buffering else ''))
    vt, vy, nsamp, on, apts, astart = extract(a.file, a.box, a.cache)
    dur = vt[-1] - vt[0] if len(vt) > 1 else 0
    result('duration', dur >= a.min_secs, f'{dur:.1f} s of video, {nsamp / 48000:.1f} s of audio')
    d = np.diff(vt)
    per = float(np.median(d)) if len(d) else 0
    big = int(np.sum(d > 1.5 * per)) if per else 0
    result('video', per > 0 and big == 0,
           f'{len(vt)} frames, period {per * 1e3:.3f} ms, largest interval {d.max() * 1e3:.1f} ms, {big} over 1.5 periods')
    lo, hi = np.percentile(vy, 5), np.percentile(vy, 99.9)
    fl = np.flatnonzero(vy > (lo + hi) / 2)
    # one flash per run of bright frames: its first frame
    fl = fl[np.concatenate([[True], np.diff(fl) > 1])] if len(fl) else fl
    ft = vt[fl]
    bt = np.array([sample_time(i, apts, astart) for i in on])
    pairs = []
    for t in ft:
        if len(bt):
            j = int(np.argmin(np.abs(bt - t)))
            if abs(bt[j] - t) < 0.5:
                pairs.append((t, bt[j] - t))
    paired = {p[0] for p in pairs}
    lone = [t - vt[0] for t in ft if t not in paired]
    result('flashes', len(pairs) >= max(1, len(ft) - 2) or bool(a.segments),
           f'{len(ft)} flash frames, {len(bt)} burst onsets, {len(pairs)} paired within 0.5 s' +
           (f"; unpaired at {', '.join(f'{x:.1f}' for x in lone[:10])} s" if lone else ''))
    if a.segments:
        end = vt[-1] - vt[0]
        edges = [0.0] + [float(x) for x in a.segments.split(',')] + [end]
        late = BT1359_LATE_MS + SMOOTHING_MS + per * 1e3
        bad_segs, rec, spans, offs = segments(vt, ft, bt, pairs, edges, late)
        rel = [(k, a0 - vt[0], a1 - vt[0]) for k, a0, a1 in spans]
        timeline_result(result, timeline(bt - vt[0], rel, buffering), dur, source_ppm(ft - vt[0], rel))
        segments_info(offs)
        result('segments', not bad_segs,
               f'{len(edges) - 1} segments between changes, each paired again, with at least every other '
               f'second\'s flash paired from there and a mean offset from {BT1359_EARLY_MS:+.0f} to '
               f'{late:+.1f} ms (BT.1359\'s {BT1359_LATE_MS:+.0f} ms late plus OBS\'s {SMOOTHING_MS:.0f} ms '
               f'smoothing and one canvas frame, {per * 1e3:.1f} ms)' +
               (f'; not: segments {", ".join(map(str, bad_segs))}' if bad_segs else '') +
               (f'; paired again after a change: median +{np.median(rec):.2f} s, max +{max(rec):.2f} s '
                f'from the change' if rec else ''))
    if not a.segments:
        # one source session: from 3 s in to 1 s before the end
        rel = [(0, 3.0, vt[-1] - vt[0] - 1)]
        timeline_result(result, timeline(bt - vt[0], rel, buffering), dur, source_ppm(ft - vt[0], rel))
    if len(pairs) < 3:
        result('offset', False, 'too few flash/burst pairs')
        return 1
    t, off = (np.array(x) for x in zip(*pairs))
    m, sd = off.mean() * 1e3, off.std() * 1e3
    own = m - a.ref if a.ref is not None else m
    text = (f'burst onset - flash frame: mean {m:+.2f} ms, std {sd:.2f}, min {off.min() * 1e3:+.2f}, '
            f'max {off.max() * 1e3:+.2f} over {len(off)} flashes (positive: audio late)'
            + (f'; the source\'s own {a.ref:+.2f} ms taken out: OBS {own:+.2f} ms' if a.ref is not None else ''))
    if a.segments:
        # one source session per segment, each with an offset of its own:
        # the segments are judged one by one above
        print(f'RESULT offset SKIP ({text}; over all segments)')
    else:
        result('offset', abs(own) <= 45 and sd <= 10, text)
    mins = (t - t[0]) / 60
    slope = np.polyfit(mins, off * 1e3, 1)[0] if len(t) > 2 else 0
    total = slope * mins[-1]
    per_min = [off[(mins >= k) & (mins < k + 1)].mean() * 1e3
               for k in range(int(mins[-1]) + 1) if np.any((mins >= k) & (mins < k + 1))]
    text = (f'{slope:+.3f} ms/min = {total:+.2f} ms over {mins[-1]:.1f} min (one frame period: '
            f'{per * 1e3:.1f} ms); means per minute ' + ' '.join(f'{x:+.1f}' for x in per_min))
    if a.segments:
        print(f'RESULT drift SKIP ({text}; the source restarts at each change)')
    elif mins[-1] < 5:
        # OBS shows each source frame in the next frame of its own 60 Hz
        # canvas: the offset steps by a frame period as the two rates beat
        # (60.006 against 60.000 Hz on the loopback: about every 2.8 min),
        # so a line through a shorter run measures where in that cycle it
        # fell, not drift
        print(f'RESULT drift SKIP ({text}; under 5 min, shorter than two cycles of the canvas beat)')
    else:
        result('drift', abs(total) < per * 1e3, text)
    hist = np.round(off * 1e3 / per / 1e3).astype(int) if per else []
    if len(hist):
        u, c = np.unique(hist, return_counts=True)
        print('  offset in frame periods (count):', ', '.join(f'{x:+d}: {n}' for x, n in zip(u, c)))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
