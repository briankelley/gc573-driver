#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""OBS as an unattended consumer of the GC573 (M5): source changes, the
screenshot and level-meter interface and an event soak, all through
obs-websocket (tests/obsws.py) and with no clicking. Runs on the host,
against OBS in gc573-dev (tests/live.sh starts OBS and sets up its sources
with tests/obs-check.py), so that the host's source changes and the
screenshots share one clock. Needs only PIL on the host.

The test source is tools/testsrc/avsync.sh --pattern: pattern.py's
exact-value pattern with a 16-bit frame counter and a flash box in its
bottom band, and a tone burst with each flash. Each screenshot of the V4L2
source (GetSourceScreenshot, PNG at the source's own size) is classified:
  good    the pattern within TOL codes in every flat region, and a counter
          other than the last one seen: a new frame
  stale   the pattern, with the counter seen last: no new frame
  black   the frame is black (the driver free-runs without an input)
  bad     anything else (a wrong picture, or a counter it cannot read)
Time to first good frame (TTFGF): from the change (or from the step that
ends it, such as the output going on again) to the first good screenshot;
the screenshot after it must be good too.

  obs-events.py [--host H] shots N
      N screenshots each way (PNG and JPG at the source's size, PNG and
      JPG at 960x540): request time and the classification
  obs-events.py [--host H] meters SECS
      InputVolumeMeters events for the audio source over SECS seconds: the
      bursts (a peak over -30 dBFS on both channels, then silence below
      -60 dBFS) and their spacing
  obs-events.py [--host H] events [--reps N] [--only NAME,...] [--record]
                [--no-bridge]
      each source change in turn, N times (default 2); one EVENT line each
      and a RESULT line per kind (below). --record: OBS records across the
      changes (in the format OBS was started with: tests/obs-run.sh)
  obs-events.py [--host H] soak SECS [--every S] [--shot S] [--rotation A,B,..]
                [--keep-source] [--no-restore] [--rec-dir DIR] [--no-bridge]
                [--inject T:MODE:RATE]
      the event soak: a recording across SECS seconds, a screenshot every
      --shot seconds (default 2), and every --every seconds (default 180)
      the next change from a rotation (default: of all kinds; --rotation
      gives it); one EVENT line per change, SHOT lines for every screenshot
      that is not good, and RESULT lines at the end. Prints RECORDING
      <file> (the recording, where OBS runs). No change is ever skipped:
      if the picture is not good before one, it is recovered first, and
      the change runs anyway. Between changes a watchdog recovers it after
      WATCHDOG seconds without a good screenshot (and none since the
      bridge's last reopen, below). A recovery reopens the
      source while the driver reports a lock, and again after 5, 10, 20,
      40, then every 60 s while the picture stays not good, until it is
      good or its time runs out (60 s before a change; the watchdog's: to
      the next change); one RECOVER line per attempt. RESULT
      obsev-recoveries fails if any was needed.
      --keep-source: the test
      source that runs (avsync.sh --pattern at 1080p60) is not restarted
      before the recording, and --no-restore leaves the last one running
      after it, so that the driver's A/V offset can be measured in the
      same source sessions as the recording's first and last segments.
      --rec-dir: OBS records to DIR (SetRecordDirectory), and gets its
      directory back after the recording. The V4L2 source's color_range
      is put back as it was (the reopens toggle it). --inject: T seconds
      into the recording, a change the harness is not told of (a trial of
      the recovery): avsync.sh --pattern in MODE at RATE, from a thread,
      retried until its player has started (window mapped by place.so,
      audio linked: avsync.sh exits 0) as for every source start. An
      INJECT line says on which attempt, or that it never did; each
      failed attempt is in the event log with avsync.sh's reason
  obs-events.py recheck FILE [--every S] [--across]
      where OBS runs, on a recording of the counter pattern: every S
      seconds (default 10) a frame against the pattern and the counter's
      progress over the next 0.5 s of recording ('live': it moved by
      about as many frames as were recorded, 80-120 %; 'frozen': it did
      not move; 'jumpy': anything else), and the counter's steps from one
      recorded frame to the next in three runs of 120 frames. Every frame
      is decoded once (-fps_mode passthrough). A frozen pattern is not a
      good picture. Each frame is read at its own size, else as each other
      size of SIZES stretched to it (OBS stretches a 720p source to its
      1080p canvas) --across: the recording spans source changes; the
      first and last samples must be live, and no two samples in a row
      anything else
  obs-events.py selftest
      the classifier on frames rendered offline from counter-graph.sh, and
      their timestamps: frame n at n/FPS within 1 us (the player shows each
      frame at its time; a coarse time base bunches them)
Every run of events or soak writes an event log (UTC, ms; --events-log or
GC573_EVENT_LOG) and runs tools/testsrc/guard.py on itself, unless
GC573_GUARDED says a caller's guard (live.sh) already watches it.

The bridge (events and soak; --no-bridge: without it): tests/obsbridge.py
where the driver runs (here in host-local mode; in gc573-dev over ssh from
GC573_BRIDGE_PATH, default /tmp/gc573-live/obsbridge.py, where live.sh puts
it with tests/obsws.py). It reopens
the source from the input's timings, not from the picture: once the input
has been still for 2 s, when its timings differ from the stream's or the
driver has failed the stream. It is the first trigger; the screenshots
only fall back to a reopen (res-*: after WAIT_SELF s, the watchdog, before
a change). Its lines go to the event log ("bridge ..."); each EVENT line
lists its reopens in that change, and
  RESULT obsev-bridge  PASS: the bridge reopened in every res-* change,
                       in no change of the same timings, and each reopen
                       for new timings was adopted (G_DV_TIMINGS took the
                       input's: OBS closed the device). Its reopens
                       outside the changes count in obsev-recoveries

Changes (host side, on the loopback output; the VM side through ssh):
  sleep        output off for 8 s, then on in the same mode (a source
               sleeping and waking); TTFGF from "on"
  rate-59.94   1080p60 -> 1080p59.94; rate-60 back
  res-720p     1080p -> 720p (59.94 Hz, the only 720p rates the EDID
               lists are 59.94 and 50); res-1080p back. OBS cannot follow
               a change of the frame size by itself: the bridge reopens the
               source; without good frames at the new size after WAIT_SELF
               seconds the step reopens it itself (reopen below) and
               reports TTFGF from that
  colour-*     the GPU's colour format at the same timings: rgb-limited,
               ycbcr444, ycbcr422, then rgb-full (nvidia-settings
               ColorSpace and ColorRange, runtime only)
  idle         nothing (a control for the next two)
  reopen-video OBS's V4L2 source reopened (reopen below), the input and the
               test source left as they are
  reopen-audio OBS's ALSA source reopened: custom_pcm (device_id
               __custom__) between two names of the same PCM, with and
               without ",DEV=0" (hw:CARD=/dev/snd/by-path/pci-BDF,DEV=0),
               so OBS closes and opens the device. A name by the card's id
               (hw:CARD=GC573) is refused: alsa-lib would open the control
               node of every card before it (snd_card_get_index);
               its settings are put back after a soak. With only these
               three in a soak's rotation and --keep-source, one source
               session runs from the driver's first capture to its last,
               so OBS's own part of the A/V offset is known in every
               segment
  edid-same    VIDIOC_S_EDID with the image in place: no hot-plug
  edid-new     VIDIOC_S_EDID with another serial number: a hot-plug pulse.
               The GPU drops the link; the test source is started again
               once the output reports "connected". edid-default puts the
               default image back the same way
reopen: SetInputSettings toggling color_range between 0 (Default) and 1
(Partial), the same for YUV formats. OBS 32 sets its V4L2 source up again
(closes and reopens the device) only when a setting it compares changes;
the device then has the new timings.

Host-local mode (GC573_VM=local): the driver runs on this machine, and OBS
too (--host defaults to 127.0.0.1; tests/obsws.py takes the websocket
password from OBS's own settings). The driver's side then runs here and
not over ssh: v4l2-ctl for the EDID, and the debugfs reads through sudo -A
(SUDO_ASKPASS) or sudo -n. Changes that only work with the driver in the
VM have no host-local form; leave the colour changes out of --rotation
where the GPU's settings must stay as they are.
"""
import argparse
import base64
import io
import math
import os
import re
import shlex
import subprocess
import sys
import threading
import time

from PIL import Image, ImageChops, ImageStat

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from obsws import OBS  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'tools', 'testsrc'))
from scrub import scrub  # noqa: E402
AVSYNC = os.path.join(ROOT, 'tools', 'testsrc', 'avsync.sh')
SHOW = os.path.join(ROOT, 'tools', 'testsrc', 'show.sh')
VSRC, ASRC = 'GC573 video', 'GC573 audio'
OUT = os.environ.get('GC573_OUT', 'DVI-D-0')
VM = os.environ.get('GC573_VM', 'gc573-dev')
LOCAL = VM == 'local'
VDEV = os.environ.get('GC573_VDEV', '/dev/v4l/by-path/pci-0000:07:00.0-video-index0')
TOL = 8
WAIT_SELF = 12
# GC573_SOURCE: pc, the PC loopback (show.sh and avsync.sh on OUT); roku,
# the Roku playing tools/roku/pattern-video.sh's file through
# tools/roku/ecp.py (the URL in GC573_ROKU_URL_FILE, from
# tools/roku/serve.py; actions need GC573_ROKU_GO=1). With the Roku the
# host's outputs are never touched. Its picture is that file's six patches
# on grey, with the same counter and flash box, read with a coarser
# tolerance (H.264, and the Roku's own conversion to its HDMI format)
SOURCE = os.environ.get('GC573_SOURCE', 'pc')
ROKU = SOURCE == 'roku'
if ROKU:
    TOL = 24
ECP = os.path.join(ROOT, 'tools', 'roku', 'ecp.py')
TIMEOUT = 20
WATCHDOG = 10	# s without a good screenshot between changes: reopen
LIVE_FOR = 1.0	# s OBS shows the counter live before a recording starts
LIVE_WAIT = 10	# s from the restore for that, at most
# s from StartRecord's return to the first change: the recording's first
# sample (recheck, 1.0 to 1.5 s) then ends before the first change's step.
# With 1 s the steps came at +1.41 to +1.43 s, inside it, and the sample
# read the frames after the player stopped (G5 of daedff8)
REC_SETTLE = 2

BARS = [(255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0),
        (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0)]
MARKS = [(16, 16, 16), (235, 235, 235), (16, 128, 128), (128, 16, 240),
         (240, 128, 16), (1, 2, 3), (254, 253, 252), (100, 150, 200)]


# ---- the picture -------------------------------------------------------

ROKU_PATCHES = [(0, 0, 0), (255, 255, 255), (128, 128, 128), (255, 0, 0),
                (0, 255, 0), (0, 0, 255)]
ROKU_GREY = (80, 80, 80)


def roku_regions(W, H, m=6):
    """tools/roku/pattern-video.sh's patches (x0, y0, x1, y1, rgb), m pixels
    inside their edges, and an area of its grey below them"""
    pw, ph, py = W // 8, H // 4, H // 8
    out = []
    for i, c in enumerate(ROKU_PATCHES):
        x = W // 16 + i * (pw + W // 32)
        out.append((x + m, py + m, x + pw - m, py + ph - m, c))
    out.append((W // 16 + m, H // 2 + m, W * 15 // 16 - m, H * 3 // 4 - m, ROKU_GREY))
    return out


def regions(W, H, m=6):
    """Flat regions of pattern.py (x0, y0, x1, y1, rgb), m pixels inside
    their edges; the colour bars start below the 8-pixel corner markers.
    With the Roku: those of its video (roku_regions())"""
    if ROKU:
        return roku_regions(W, H, m)
    h1, h2, h3 = H * 4 // 10, H * 6 // 10, H * 8 // 10
    out = []
    for i, c in enumerate(BARS):
        out.append((i * W // 8 + m, 8 + m, (i + 1) * W // 8 - m, h1 - m, c))
    for i in range(16):
        v = i * 17
        out.append((i * W // 16 + m, h1 + m, (i + 1) * W // 16 - m, h2 - m, (v, v, v)))
    for i, c in enumerate(MARKS):
        out.append((i * W // 8 + m, h2 + m, (i + 1) * W // 8 - m, h3 - m, c))
    return out


def geometry(W, H):
    """avsync.sh --pattern's counter and flash box (see its header)"""
    B = H // 27
    p = B * 3 // 2
    x0 = W // 16
    y0 = H * 4 // 5 + (H - H * 4 // 5 - B) // 2
    m = B // 4
    q = B // 4
    bits = [(x0 + k * p + q, y0 + q, x0 + k * p + B - q, y0 + B - q) for k in range(16)]
    gaps = [(x0 + k * p + B + 1, y0 + q, x0 + (k + 1) * p - 1, y0 + B - q) for k in range(15)]
    flash = (W * 11 // 16 + 2 * m, y0, W * 15 // 16 - 2 * m, y0 + B)
    return bits, gaps, flash


# the source sizes of the changes: a recording of OBS's 1920x1080 canvas
# holds a 1280x720 source stretched to it (obs-check.py: OBS_BOUNDS_STRETCH)
SIZES = [(1920, 1080), (1280, 720)]


def scale_box(b, sx, sy):
    """a box at the source's size in the frame's pixels, rounded inwards"""
    x0, y0, x1, y1 = b[:4]
    return (math.ceil(x0 * sx), math.ceil(y0 * sy), math.floor(x1 * sx), math.floor(y1 * sy)) + tuple(b[4:])


def regions_for(W, H, src=None):
    w, h = src or (W, H)
    return [scale_box(r, W / w, H / h) for r in regions(w, h)]


def geometry_for(W, H, src=None):
    w, h = src or (W, H)
    bits, gaps, flash = geometry(w, h)
    sx, sy = W / w, H / h
    return ([scale_box(b, sx, sy) for b in bits], [scale_box(g, sx, sy) for g in gaps],
            scale_box(flash, sx, sy))


def luma(img, box):
    return ImageStat.Stat(img.crop(box).convert('L')).mean[0]


def classify_any(img):
    """classify() at the frame's own size, else at each other size of
    SIZES with the frame's aspect, stretched to it: the first that reads a
    counter, else the frame's own result; and the size used (None: its own)"""
    first = classify(img)
    if first[0] == 'pattern' and first[2] is not None:
        return first + (None,)
    W, H = img.size
    for w, h in SIZES:
        if (w, h) != (W, H) and w * H == h * W:
            r = classify(img, (w, h))
            if r[0] == 'pattern' and r[2] is not None:
                return r + ((w, h),)
    return first + (None,)


def classify(img, src=None):
    """kind (pattern, black, bad), max error, counter (None: unreadable),
    flash. SRC: the pattern's own size, if the frame is it stretched"""
    W, H = img.size
    err = 0
    for x0, y0, x1, y1, c in regions_for(W, H, src):
        crop = img.crop((x0, y0, x1, y1))
        ex = ImageChops.difference(crop, Image.new('RGB', crop.size, c)).getextrema()
        err = max(err, max(e[1] for e in ex))
    if err > TOL:
        if ImageStat.Stat(img.convert('L')).mean[0] < 12:
            return 'black', err, None, False
        return 'bad', err, None, False
    bits, gaps, flash = geometry_for(W, H, src)
    counter = 0
    for k, b in enumerate(bits):
        y = luma(img, b)
        if 64 <= y <= 192:
            counter = None
            break
        counter |= (y > 128) << k
    if counter is not None and any(luma(img, g) > 64 for g in gaps):
        counter = None
    return 'pattern', err, counter, luma(img, flash) > 128


# ---- OBS ---------------------------------------------------------------

class Source:
    """The V4L2 source in OBS: screenshots, classification, reopen"""

    def __init__(self, obs):
        self.obs = obs
        self.last = None	# the last counter read from a pattern frame
        self.t_ref = None	# the last wait_good()'s reference time

    def shot(self, w=None, h=None, fmt='png'):
        kw = {'imageWidth': w, 'imageHeight': h} if w else {}
        t0 = time.monotonic()
        d = self.obs.call('GetSourceScreenshot', sourceName=VSRC, imageFormat=fmt,
                          **kw)['imageData']
        t1 = time.monotonic()
        img = Image.open(io.BytesIO(base64.b64decode(d.split(',', 1)[1]))).convert('RGB')
        return img, t0, t1

    def sample(self):
        """One screenshot at the source's size: (time, state, error,
        counter, size)"""
        img, t0, t1 = self.shot()
        kind, err, counter, _ = classify(img)
        state = kind
        if kind == 'pattern':
            if counter is None:
                state = 'bad'
            elif counter != self.last:
                state = 'good'
            else:
                state = 'stale'
            if counter is not None:
                self.last = counter
        return (t0 + t1) / 2, state, err, counter, img.size

    def reopen(self):
        s = self.obs.call('GetInputSettings', inputName=VSRC)['inputSettings']
        cr = 0 if s.get('color_range', 0) else 1
        ev(f'obs reopen: SetInputSettings color_range {cr} (OBS closes and reopens the device)')
        self.obs.call('SetInputSettings', inputName=VSRC, inputSettings={'color_range': cr})


def scan_free(pcm):
    """True if alsa-lib opens PCM's card alone: hw:N,..., hw:CARD=N or
    hw:CARD=/dev/snd/...; a card id (hw:CARD=GC573, hw:GC573,0) is looked
    up by opening the control node of every card before it
    (snd_card_get_index), a webcam's among them"""
    m = re.match(r'^(?:plug)?hw:(?:CARD=)?([^,]+)', pcm or '')
    return bool(m) and (m.group(1).isdigit() or m.group(1).startswith('/'))


def other_name(pcm):
    """the same PCM by another name: hw:N,M as hw:CARD=N,DEV=M, else with
    or without ',DEV=0'"""
    m = re.match(r'^hw:(\d+),(\d+)$', pcm)
    if m:
        return f'hw:CARD={m.group(1)},DEV={m.group(2)}'
    return pcm[:-len(',DEV=0')] if pcm.endswith(',DEV=0') else pcm + ',DEV=0'


def reopen_audio(obs):
    """OBS closes and opens its ALSA device: custom_pcm between two names
    of the same PCM (device_id __custom__)"""
    s = obs.call('GetInputSettings', inputName=ASRC)['inputSettings']
    cur = s.get('custom_pcm') if s.get('device_id') == '__custom__' else s.get('device_id')
    if not scan_free(cur):
        raise RuntimeError(f'the ALSA source names its PCM {cur!r}: not reopened (a card id makes '
                           f'alsa-lib open every card before it; use hw:CARD=/dev/snd/by-path/pci-BDF,DEV=0)')
    new = other_name(cur)
    ev(f'obs audio reopen: device_id __custom__, custom_pcm {new} (was {cur})')
    obs.call('SetInputSettings', inputName=ASRC, inputSettings={'device_id': '__custom__', 'custom_pcm': new})
    return f'custom_pcm {cur} -> {new}'


def wait_good(src, t_ref, secs, log=None):
    """Screenshots until two good ones in a row, or secs after t_ref.
    Returns (TTFGF or None, states as 'state duration' runs, last size)"""
    runs = []
    first = None
    size = None
    src.t_ref = t_ref	# the TTFGF reference, for Runner.record()
    while time.monotonic() - t_ref < secs:
        t, state, err, counter, size = src.sample()
        if log:
            log(t - t_ref, state, err, counter, size)
        if runs and runs[-1][0] == state:
            runs[-1][2] = t
        else:
            runs.append([state, t, t])
        if state == 'good':
            if first is not None:
                return first - t_ref, runs, size
            first = t
        else:
            first = None
    return None, runs, size


def fmt_runs(runs, t_ref):
    return ', '.join(f'{s} {a - t_ref:+.2f}..{b - t_ref:+.2f}' for s, a, b in runs)


def wait_live(src, rate, t_ref, live_for=LIVE_FOR, bound=LIVE_WAIT):
    """Screenshots until OBS has shown the counter live for LIVE_FOR s, at
    most BOUND s after T_REF: every screenshot in that span the pattern
    with a readable counter, each one on from the one before and by no
    more than the time between them allows, and from the first to the
    last the counter moved by RATE x the time between them, within 10 %.
    Returns (seconds after T_REF or None, the states seen as runs: moving,
    stale (the same counter again), jump, bad, black)"""
    run, runs = [], []	# run: (time, counter) of the current moving span
    while time.monotonic() - t_ref < bound:
        img, a, b = src.shot()
        t = (a + b) / 2
        kind, _, counter, _ = classify(img)
        state = kind if kind != 'pattern' else 'bad' if counter is None else 'moving'
        if state == 'moving' and run:
            step = (counter - run[-1][1]) % 65536
            if step == 0:
                state = 'stale'
            elif step > rate * (t - run[-1][0]) * 1.5 + 2:
                state = 'jump'
        if runs and runs[-1][0] == state:
            runs[-1][2] = t
        else:
            runs.append([state, t, t])
        if state != 'moving':
            run = [(t, counter)] if state in ('stale', 'jump') else []
            continue
        run.append((t, counter))
        while len(run) > 2 and run[-1][0] - run[1][0] >= live_for:
            run.pop(0)
        span = run[-1][0] - run[0][0]
        if span >= live_for:
            moved = sum((y[1] - x[1]) % 65536 for x, y in zip(run, run[1:]))
            if 0.9 <= moved / (rate * span) <= 1.1:
                return t - t_ref, runs
    return None, runs


# ---- the host's source changes ------------------------------------------

ENV = dict(os.environ, DISPLAY=os.environ.get('DISPLAY', ':0'),
           XAUTHORITY=os.environ.get('XAUTHORITY', os.path.expanduser('~/.Xauthority')))
GUARD = os.path.join(ROOT, 'tools', 'testsrc', 'guard.py')
BRIDGE = os.path.join(ROOT, 'tests', 'obsbridge.py')
# in gc573-dev: where live.sh puts it (its work directory)
BRIDGE_VM = os.environ.get('GC573_BRIDGE_PATH', '/tmp/gc573-live/obsbridge.py')
EV_LOCK = threading.Lock()	# the bridge's reader thread logs too


def ev(text):
    """A line in the run's event log (GC573_EVENT_LOG; UTC, ms): every action
    that changes the card's input or its streams. show.sh and avsync.sh log
    their own mode sets and players there"""
    f = ENV.get('GC573_EVENT_LOG')
    if f:
        import datetime
        t = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%f')[:-3] + 'Z'
        with EV_LOCK, open(f, 'a') as fh:
            fh.write(f'{t} obs-events {scrub(text)}\n')


def start_guard(log):
    """tools/testsrc/guard.py on this run, writing to the event log: a test
    window outside the output, or test audio on any sink but the NVIDIA HDMI
    one, stops the run"""
    ENV['GC573_EVENT_LOG'] = log
    return subprocess.Popen([sys.executable, GUARD, '--pid', str(os.getpid()), '--log', log,
                             '--output', OUT], env=ENV, start_new_session=True)


def sh(*cmd, timeout=60):
    return subprocess.run(cmd, env=ENV, capture_output=True, text=True, timeout=timeout)


def vm(cmd, timeout=60):
    """CMD where the driver runs: gc573-dev over ssh, or here (GC573_VM=local),
    where sudo asks SUDO_ASKPASS or uses cached credentials, never a tty"""
    if LOCAL:
        how = '-A' if os.environ.get('SUDO_ASKPASS') else '-n'
        return subprocess.run(['bash', '-c', f'sudo() {{ command sudo {how} "$@"; }}; {cmd}'],
                              stdin=subprocess.DEVNULL, capture_output=True, text=True,
                              timeout=timeout)
    return subprocess.run(['ssh', '-n', '-o', 'BatchMode=yes', VM, cmd],
                          capture_output=True, text=True, timeout=timeout)


def roku(*args, timeout=30):
    """tools/roku/ecp.py ARGS"""
    return subprocess.run([sys.executable, ECP, *args], env=ENV, capture_output=True,
                          text=True, timeout=timeout)


def roku_keys(var, default):
    """The keypresses of GC573_ROKU_<VAR> (default DEFAULT), a second apart;
    False if one was refused"""
    keys = os.environ.get(f'GC573_ROKU_{var}', default).split()
    r = roku('key', '--gap', '1', *keys, timeout=30 + 2 * len(keys)) if keys else None
    if r is not None and r.returncode:
        ev(f'roku keys {var}: ' + ' '.join(r.stderr.split())[:200])
    return bool(keys) and r.returncode == 0


def roku_play():
    """The pattern video playing on the Roku (from its start): ecp.py play
    with the URL tools/roku/serve.py wrote"""
    with open(os.environ['GC573_ROKU_URL_FILE']) as f:
        url = f.read().strip()
    r = roku('play', url)
    if r.returncode:
        ev('roku play: ' + ' '.join(r.stderr.split())[:200])
    return r.returncode == 0


def src_on(mode, rate):
    """The output on in MODE at RATE with the counter pattern (show.sh
    --counter, picture only), retried while the output comes back. Every
    test player is closed first: no test window may exist while the output
    changes mode (show.sh does the same). With the Roku: its video played
    again, in the mode the Roku chooses"""
    if ROKU:
        return roku_play()
    src_stop()
    for _ in range(40):
        if sh(SHOW, '--counter', OUT, mode, rate).returncode == 0:
            return True
        time.sleep(0.25)
    return False


def av_on(mode, rate, tries=30):
    """avsync.sh --pattern, the picture with the bursts, once the HDMI audio
    port has a valid ELD again (a moment after a mode change). Each failed
    start goes to the event log with avsync.sh's reason. Returns the
    attempt that started (1 ...), or 0. With the Roku: its video, which has
    the bursts, played again"""
    if ROKU:
        return 1 if roku_play() else 0
    for i in range(tries):
        r = sh(AVSYNC, '--pattern', OUT, mode, rate)
        if r.returncode == 0:
            return i + 1
        ev(f'avsync.sh --pattern {mode} {rate}: attempt {i + 1} failed (exit {r.returncode}): '
           + ' '.join(r.stderr.split())[:400])
        time.sleep(0.5)
    return 0


def src_stop():
    """The test source closed before the output goes off or is unplugged:
    the desktop could otherwise move its window to the main screen. With
    the Roku there is none"""
    if ROKU:
        return
    sh(AVSYNC, '--off')
    sh(SHOW, '--off')


def connected():
    if ROKU:
        return True
    return any(line.startswith(f'{OUT} connected')
               for line in sh('xrandr', '--current').stdout.splitlines())


def colour(cs, cr):
    if ROKU:
        raise RuntimeError('colour changes are the PC loopback\'s')
    ev(f'colour {OUT} ColorSpace={cs} ColorRange={cr}')
    sh('nvidia-settings', '--no-write-config', '-a', f'[DPY:{OUT}]/ColorSpace={cs}',
       '-a', f'[DPY:{OUT}]/ColorRange={cr}')


def host_counter():
    """The counter as the host's X server shows it on OUT (ffmpeg x11grab of
    that output's area, read only): tells a frozen test source from a frozen
    capture. None if unreadable, and with the Roku"""
    if ROKU:
        return None
    import re
    line = next((x for x in sh('xrandr', '--current').stdout.splitlines()
                 if x.startswith(f'{OUT} connected')), '')
    m = re.search(r'(\d+)x(\d+)\+(\d+)\+(\d+)', line)
    if not m:
        return None
    w, h, x, y = (int(v) for v in m.groups())
    r = subprocess.run(['ffmpeg', '-v', 'quiet', '-f', 'x11grab', '-video_size', f'{w}x{h}',
                        '-i', f'{ENV["DISPLAY"]}+{x},{y}', '-frames:v', '1', '-f', 'image2pipe',
                        '-vcodec', 'png', '-'], env=ENV, capture_output=True, timeout=20)
    if r.returncode or not r.stdout:
        return None
    kind, err, counter, _ = classify(Image.open(io.BytesIO(r.stdout)).convert('RGB'))
    return counter


def host_live():
    """Two reads of the host's counter 0.3 s apart: 'source live' when it
    moves, 'source frozen' when not, 'source unreadable'"""
    if ROKU:
        st = roku('state')
        return 'Roku: ' + (st.stdout.strip() or ' '.join(st.stderr.split())[:120])
    a = host_counter()
    time.sleep(0.3)
    b = host_counter()
    if a is None or b is None:
        return 'source unreadable'
    return f'source live ({a} -> {b})' if a != b else f'source frozen ({a})'


def driver_state():
    """The driver's view: input line of the HDMI debugfs file and the video
    stream's restart and stop counters"""
    r = vm("sudo sh -c 'd=$(ls -d /sys/kernel/debug/gc573-* | head -1); "
           "grep -E \"^input:\" $d/hdmi | grep -o -E \"colour [0-9] vic [0-9]+ full_range [01]\"; "
           "grep -o -E \"input_restarts [0-9]+ input_stops [0-9]+\" $d/video'")
    return ', '.join(x for x in r.stdout.split('\n') if x)


def driver_locked():
    """The driver's input locked (HDMI debugfs), or None if unreadable"""
    r = vm("sudo sh -c 'd=$(ls -d /sys/kernel/debug/gc573-* | head -1); "
           "grep -E \"^input:\" $d/hdmi'")
    m = re.search(r' locked ([01])', r.stdout)
    return None if not m else m.group(1) == '1'


class BridgeProc:
    """tests/obsbridge.py where the driver runs, its lines read as they
    come: (monotonic arrival time, text) and into the event log"""

    def __init__(self):
        args = ['--device', VDEV, '--source', VSRC]
        if LOCAL:
            cmd = [sys.executable, '-u', BRIDGE, '--host', HOST] + args
        else:
            # its pid first: the shell's, which exec makes the bridge's
            cmd = ['ssh', '-o', 'BatchMode=yes', VM, f'echo "BRIDGEPID $$"; exec python3 -u '
                   f'{shlex.quote(BRIDGE_VM)} --host 127.0.0.1 ' + ' '.join(shlex.quote(a) for a in args)]
        self.p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True, bufsize=1, start_new_session=True)
        self.rpid = None	# the bridge's pid in the VM
        self.lines = []
        self.lock = threading.Lock()
        self.up = threading.Event()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.p.stdout:
            line = line.rstrip('\n')
            m = re.fullmatch(r'BRIDGEPID (\d+)', line)
            if m and self.rpid is None:
                self.rpid = int(m.group(1))
                ev(f'bridge pid {self.rpid} in {VM}')
                continue
            text = line.split(' ', 2)[2] if line.startswith('BRIDGE ') and line.count(' ') >= 2 else line
            with self.lock:
                self.lines.append((time.monotonic(), text))
            if text.startswith('start '):
                self.up.set()
            ev(f'bridge {text}')
        self.up.set()

    def started(self, timeout=10):
        self.up.wait(timeout)
        with self.lock:
            return any(x.startswith('start ') for _, x in self.lines) and self.p.poll() is None

    def since(self, t0, t1=None, prefix=''):
        with self.lock:
            return [(t, x) for t, x in self.lines
                    if t >= t0 and (t1 is None or t <= t1) and x.startswith(prefix)]

    def reopens(self, t0=0.0, t1=None):
        """the reopen attempts (times)"""
        return [t for t, _ in self.since(t0, t1, 'reopen: ')]

    def last_reopen(self):
        r = self.reopens()
        return r[-1] if r else 0.0

    def stop(self):
        """The process the harness started ends: terminate, wait, then
        kill. In the VM that is the ssh client, whose end leaves the
        bridge running there with the card's video node open (no
        terminal, so no hangup): the bridge is ended by its own pid in the
        same way, once checked to be the bridge still"""
        if self.p.poll() is None:
            self.p.terminate()
            try:
                self.p.wait(5)
            except subprocess.TimeoutExpired:
                self.p.kill()
                self.p.wait(5)
        if LOCAL:
            return
        if self.rpid is None:
            ev('bridge: no pid from the VM, so it cannot be ended there')
            print('BRIDGE no pid from the VM: not ended there (tests/card-holders.sh at the run\'s end)',
                  flush=True)
            return
        p = self.rpid
        r = vm(f'grep -qa obsbridge /proc/{p}/cmdline 2>/dev/null || exit 0; kill {p}; '
               f'for i in $(seq 50); do kill -0 {p} 2>/dev/null || exit 0; sleep 0.1; done; '
               f'kill -9 {p}; sleep 0.5; ! kill -0 {p} 2>/dev/null')
        ev(f'bridge pid {p} ended in {VM}' if r.returncode == 0 else f'bridge pid {p}: still running')
        if r.returncode != 0:
            print(f'BRIDGE pid {p} in {VM} still runs after SIGKILL', flush=True)


def bridge_summary(bridge, windows, out=print):
    """RESULT obsev-bridge (see the header); returns its verdict and the
    reopens outside the changes as (time, the settle line)"""
    if bridge is None:
        return True, []
    lines = bridge.since(0.0)
    settles = [(t, x) for t, x in lines if x.startswith('settled ') and ': reopen (' in x]
    per, outside = {}, []
    for t, x in settles:
        w = next((name for t0, t1, name in reversed(windows) if t0 <= t <= t1 + 3), None)
        if w is None:
            outside.append((t, x))
        else:
            per.setdefault(w, []).append(x)
    res = sorted({name for _, _, name in windows if name.startswith('res-')})
    missing = [name for name in res if not any(n == name for n in per)
               or sum(1 for t0, t1, n in windows if n == name) > len(per.get(name, []))]
    wrong = {n: v for n, v in per.items() if not n.startswith('res-') and n != 'restore'}
    unadopted = sum(1 for _, x in lines if x.startswith('not adopted'))
    errors = [x for _, x in lines if x.startswith(('reopen failed', 'Traceback')) or 'Error' in x]
    ok = bridge.started(0) or bool(lines)
    ok = ok and not missing and not wrong and not errors
    out(f"RESULT obsev-bridge {'PASS' if ok else 'FAIL'} (reopens in the changes: "
        + (', '.join(f'{n} x{len(v)}' for n, v in sorted(per.items())) or 'none')
        + f"; res-* changes without one: {', '.join(missing) or 'none'}; in changes of the same timings: "
        + (', '.join(f'{n}: {v[0]}' for n, v in wrong.items()) or 'none')
        + f'; not adopted at first: {unadopted}; outside the changes: {len(outside)}'
        + (f"; errors: {'; '.join(errors[:3])}" if errors else '') + ')', flush=True)
    return ok, outside


EDID_TMP = '/tmp/gc573-obs-events'


def edid_prepare():
    """The default image (read back now) and one with another serial number"""
    vm(f"mkdir -p {EDID_TMP} && v4l2-ctl -d {VDEV} --get-edid=file={EDID_TMP}/default.bin,format=raw >/dev/null && "
       f"python3 -c \"import sys; d=bytearray(open(sys.argv[1],'rb').read()); d[0x0c]^=0x5a; "
       f"d[0x7f]=-sum(d[0:0x7f]) & 0xff; open(sys.argv[2],'wb').write(d)\" {EDID_TMP}/default.bin {EDID_TMP}/other.bin")


def edid_set(name):
    ev(f'edid set: {name} image')
    return vm(f"v4l2-ctl -d {VDEV} --set-edid=file={EDID_TMP}/{name}.bin,format=raw").returncode == 0


# ---- the changes -------------------------------------------------------

class Runner:
    """The changes. TTFGF counts from the host step that brings the picture
    back. Where that step restarts the test source (a new mode, the output
    on again, a hot-plug), its own start is in the time: event "restart"
    measures that alone. audio: the soak's source, avsync.sh --pattern with
    the bursts, started once the picture is back"""

    def __init__(self, obs, audio=False, out=print, colours=True, bridge=None):
        self.src = Source(obs)
        self.bridge = bridge
        self.windows = []	# (start, end, name) of each change
        self.t_change = None
        self.t_step = None	# the change's own step (after its baseline)
        # (name, step, TTFGF reference, TTFGF or None, recovered by itself,
        # the mode after it) of each change, for a recording's check
        self.marks = []
        self.obs = obs
        self.audio = audio
        self.out = out
        self.colours = colours	# False: the GPU's colour settings are left alone
        self.mode = ('1920x1080', '60')
        self.edid = 'default'
        self.results = {}
        self.recoveries = []	# (why, attempts, good, seconds to good or None)

    def audio_on(self):
        if self.audio:
            av_on(*self.mode)

    def baseline(self):
        """Good frames before a change; starts the test source once"""
        t = time.monotonic()
        ttf, runs, _ = wait_good(self.src, t, 6)
        if ttf is None:
            src_on(*self.mode)
            self.audio_on()
            t = time.monotonic()
            ttf, runs, _ = wait_good(self.src, t, 15)
        return ttf is not None, fmt_runs(runs, t)

    def record(self, name, ttf, detail, ok=None, own=True):
        """OWN: recovered without the step's own reopen of the source (the
        bridge's, as a user's OBS would have it, counts as its own)"""
        good = ttf is not None if ok is None else ok
        if self.t_step is not None:
            self.marks.append((name, self.t_step, self.src.t_ref, ttf, good and own, self.mode))
        if self.bridge and self.t_change is not None:
            r = self.bridge.reopens(self.t_change)
            detail += (' bridge: reopen at ' + ', '.join(f'{t - self.t_change:+.2f} s' for t in r)
                       if r else ' bridge: no reopen')
        if not good:
            detail += f' [{host_live()}; driver: {driver_state()}]'
        self.results.setdefault(name, []).append((good, ttf))
        self.out(f"EVENT {name} {'recovered' if good else 'NOT-RECOVERED'} "
                 f"ttfgf={'%.2f' % ttf if ttf is not None else '-'} {detail}", flush=True)

    def ev_restart(self):
        t0 = time.monotonic()
        src_on(*self.mode)
        ttf, runs, size = wait_good(self.src, t0, TIMEOUT)
        self.audio_on()
        self.record('restart', ttf, f'(the test source alone: {fmt_runs(runs, t0)})')

    def ev_sleep(self):
        if ROKU:
            return self.ev_roku_sleep()
        src_stop()
        t_off = time.monotonic()
        ev(f'output off {OUT}')
        sh('xrandr', '--output', OUT, '--off')
        _, runs_off, _ = wait_good(self.src, t_off, 8)
        t_on = time.monotonic()
        src_on(*self.mode)
        ttf, runs, size = wait_good(self.src, t_on, TIMEOUT)
        self.audio_on()
        self.record('sleep', ttf, f'(off: {fmt_runs(runs_off, t_off)}; on: {fmt_runs(runs, t_on)}; '
                    f'source {size[0]}x{size[1]})')

    def ev_roku_sleep(self):
        """The Roku to sleep (GC573_ROKU_SLEEP_KEYS, default PowerOff) for 8 s,
        woken (GC573_ROKU_WAKE_KEYS, default Home), its video played again"""
        t_off = time.monotonic()
        slept = roku_keys('SLEEP_KEYS', 'PowerOff')
        _, runs_off, _ = wait_good(self.src, t_off, 8)
        t_on = time.monotonic()
        woke = roku_keys('WAKE_KEYS', 'Home')
        for _ in range(30):
            if driver_locked():
                break
            time.sleep(0.5)
        roku_play()
        ttf, runs, size = wait_good(self.src, t_on, 2 * TIMEOUT)
        self.record('sleep', ttf, f'(Roku asleep 8 s: {fmt_runs(runs_off, t_off)}; woken: '
                    f'{fmt_runs(runs, t_on)}; source {size[0]}x{size[1]}'
                    f'{"" if slept and woke else "; a keypress was refused"})',
                    ok=ttf is not None and slept and woke)

    def ev_roku_reboot(self):
        """The Roku restarted (GC573_ROKU_REBOOT_KEYS: the keypresses to its
        System restart; ECP has no command for it), then its video played
        again once the input is back: up to 3 minutes"""
        t0 = time.monotonic()
        if not roku_keys('REBOOT_KEYS', ''):
            self.record('roku-reboot', None, '(no GC573_ROKU_REBOOT_KEYS, or a keypress refused)')
            return
        for _ in range(120):		# the input goes when the Roku restarts
            if not driver_locked():
                break
            time.sleep(0.5)
        t_lost = time.monotonic()
        for _ in range(360):
            if driver_locked() and roku('info').returncode == 0:
                break
            time.sleep(0.5)
        t_back = time.monotonic()
        time.sleep(10)			# the Roku's home screen settles
        roku_play()
        ttf, runs, size = wait_good(self.src, t_back, 2 * TIMEOUT)
        self.record('roku-reboot', ttf, f'(input lost {t_lost - t0:+.1f} s, back {t_back - t0:+.1f} s; '
                    f'TTFGF from the input back: {fmt_runs(runs, t_back)}; source {size[0]}x{size[1]})')

    def ev_rate(self, rate):
        self.mode = (self.mode[0], rate)
        t0 = time.monotonic()
        src_on(*self.mode)
        ttf, runs, size = wait_good(self.src, t0, TIMEOUT)
        self.audio_on()
        self.record(f'rate-{rate}', ttf, f'({fmt_runs(runs, t0)}; source {size[0]}x{size[1]})')

    def ev_res(self, mode, rate):
        name = 'res-' + mode.split('x')[1] + 'p'
        self.mode = (mode, rate)
        want = tuple(int(x) for x in mode.split('x'))
        t0 = time.monotonic()
        src_on(*self.mode)
        ttf, runs, size = wait_good(self.src, t0, WAIT_SELF)
        if ttf is not None and size == want:
            self.audio_on()
            how = "after the bridge's reopen" if self.bridge and self.bridge.reopens(t0) else 'by itself'
            self.record(name, ttf, f'({how}: {fmt_runs(runs, t0)}; source {size[0]}x{size[1]})')
            return
        self_runs = fmt_runs(runs, t0)
        t1 = time.monotonic()
        self.src.reopen()
        ttf, runs, size = wait_good(self.src, t1, TIMEOUT)
        self.audio_on()
        ok = ttf is not None and size == want
        self.record(name, ttf, f'(not by itself in {WAIT_SELF} s: {self_runs}; TTFGF from the reopen at '
                    f'{t1 - t0:+.2f}: {fmt_runs(runs, t1)}; source {size[0]}x{size[1]})', ok=ok,
                    own=False)

    def ev_obs_side(self, name):
        """idle, reopen-video, reopen-audio: the picture through it"""
        t0 = time.monotonic()
        what = 'nothing'
        if name == 'reopen-video':
            self.src.reopen()
            what = 'video source reopened'
        elif name == 'reopen-audio':
            what = 'audio source reopened: ' + reopen_audio(self.obs)
        ttf, runs, size = wait_good(self.src, t0, TIMEOUT)
        self.record(name, ttf, f'({what}: {fmt_runs(runs, t0)}; source {size[0]}x{size[1]})')

    def ev_colour(self, name, cs, cr):
        """The picture is not restarted: every screenshot for 5 s; TTFGF is
        the first good one after the last one that was not (0 if none)"""
        before = driver_state()
        t0 = time.monotonic()
        self.src.t_ref = t0
        colour(cs, cr)
        runs = []
        samples = []
        while time.monotonic() - t0 < 5:
            t, state, err, counter, size = self.src.sample()
            samples.append((t, state, err))
            if runs and runs[-1][0] == state:
                runs[-1][2] = t
            else:
                runs.append([state, t, t])
        after = driver_state()
        last_bad = max((i for i, x in enumerate(samples) if x[1] != 'good'), default=-1)
        good_after = [x for x in samples[last_bad + 1:]]
        ttf = good_after[0][0] - t0 if len(good_after) >= 2 else None
        if ttf is not None and last_bad < 0:
            ttf = 0.0
        err = max((x[2] for x in good_after), default=-1)
        self.record(f'colour-{name}', ttf, f'({fmt_runs(runs, t0)}; max error after {err}; '
                    f'driver before: {before}; after: {after})')

    def ev_edid(self, name):
        target = {'edid-same': self.edid, 'edid-new': 'other', 'edid-default': 'default'}[name]
        changed = target != self.edid
        if changed:
            src_stop()
        t0 = time.monotonic()
        if not edid_set(target):
            self.record(name, None, '(S_EDID failed)', ok=False)
            return
        self.edid = target
        if changed:
            # the hot-plug pulse (HPD low 500 ms): the test source is started
            # again once the output reports connected
            time.sleep(1)
            for _ in range(100):
                if connected():
                    break
                time.sleep(0.1)
            src_on(*self.mode)
        ttf, runs, size = wait_good(self.src, t0, TIMEOUT)
        self.audio_on()
        self.record(name, ttf, f'({"hot-plug" if changed else "no change"}: {fmt_runs(runs, t0)}; '
                    f'source {size[0]}x{size[1]})')

    def recover(self, why, detail, budget=60):
        """The picture is not good. With the driver locked, OBS has lost
        the stream (it does not reopen by itself): reopen the source and
        wait for good frames, 5 s; while it stays not good, again after
        10, 20, 40, then 60 s, until it is good or BUDGET seconds are
        used. Without a lock nothing is reopened; the next attempt looks
        again. One RECOVER line per attempt; the episode counts in
        RESULT obsev-recoveries"""
        t0 = time.monotonic()
        wait, n, ttf = 5, 0, None
        while True:
            n += 1
            locked = driver_locked()
            t1 = time.monotonic()
            if locked:
                ev(f'recover {why}: reopen (attempt {n})')
                self.src.reopen()
            ttf, runs, size = wait_good(self.src, t1, wait)
            how = 'reopened' if locked else \
                ('not locked' if locked is False else 'lock unreadable') + ', no reopen'
            self.out(f'RECOVER {why} attempt {n} at +{t1 - t0:.1f} s: '
                     f'{detail if n == 1 else "still not good"}; {how}, '
                     f'{"good after %.2f s" % ttf if ttf is not None else "not good in %d s" % wait} '
                     f'({fmt_runs(runs, t1)}; source {size[0]}x{size[1]}) [{driver_state()}]', flush=True)
            if ttf is not None or time.monotonic() - t0 + min(wait * 2, 60) > budget:
                break
            wait = min(wait * 2, 60)
        took = time.monotonic() - t0 if ttf is not None else None
        self.recoveries.append((why, n, ttf is not None, took))
        if ttf is None:
            self.out(f'RECOVER {why}: still not good after {n} attempts, {time.monotonic() - t0:.0f} s',
                     flush=True)
        return ttf is not None

    def run(self, name):
        """One change. Never skipped: a picture that is not good before it
        is recovered first if it can be (a skipped change leaves the input
        as it is, and every later change would be skipped too)"""
        ev(f'change {name}')
        self.t_change = time.monotonic()
        try:
            self._run(name)
        finally:
            self.windows.append((self.t_change, time.monotonic(), name))
            self.t_change = None
            self.t_step = None

    def _run(self, name):
        ok, base = self.baseline()
        if not ok:
            self.recover(f'before {name}', f'no good frames ({base})')
        self.t_step = time.monotonic()
        {
            'restart': self.ev_restart,
            'sleep': self.ev_sleep,
            'rate-59.94': lambda: self.ev_rate('59.94'),
            'rate-60': lambda: self.ev_rate('60'),
            'res-720p': lambda: self.ev_res('1280x720', '59.94'),
            'res-1080p': lambda: self.ev_res('1920x1080', '60'),
            'colour-rgb-limited': lambda: self.ev_colour('rgb-limited', 0, 1),
            'colour-ycbcr444': lambda: self.ev_colour('ycbcr444', 2, 1),
            'colour-ycbcr422': lambda: self.ev_colour('ycbcr422', 1, 1),
            'colour-rgb-full': lambda: self.ev_colour('rgb-full', 0, 0),
            'edid-same': lambda: self.ev_edid('edid-same'),
            'edid-new': lambda: self.ev_edid('edid-new'),
            'edid-default': lambda: self.ev_edid('edid-default'),
            'idle': lambda: self.ev_obs_side('idle'),
            'reopen-video': lambda: self.ev_obs_side('reopen-video'),
            'reopen-audio': lambda: self.ev_obs_side('reopen-audio'),
            'roku-reboot': self.ev_roku_reboot,
        }[name]()

    def restore(self):
        t0 = time.monotonic()
        try:
            self._restore()
        finally:
            self.windows.append((t0, time.monotonic(), 'restore'))

    def _restore(self):
        if self.colours and not ROKU:
            colour(0, 0)
        if self.edid != 'default':
            src_stop()
            edid_set('default')
            self.edid = 'default'
            time.sleep(2)
        self.mode = ('1920x1080', '60')
        src_on(*self.mode)
        self.audio_on()


ORDER = ['restart', 'sleep', 'rate-59.94', 'rate-60', 'res-720p', 'res-1080p',
         'colour-rgb-limited', 'colour-ycbcr444', 'colour-ycbcr422', 'colour-rgb-full',
         'edid-same', 'edid-new', 'edid-default', 'idle', 'reopen-video', 'reopen-audio']
# with the Roku: its own sleep, EDID re-sets (its mode set again), OBS's
# reopens and, with GC573_ROKU_REBOOT_KEYS, its restart. Its frame rate and
# size are its display type's, and the colour is its own
ROKU_ORDER = ['restart', 'sleep', 'edid-same', 'edid-new', 'edid-default', 'idle',
              'reopen-video', 'reopen-audio', 'roku-reboot']
if ROKU:
    ORDER = ROKU_ORDER


def summary(results, out=print, recoveries=None, bridge=None, windows=(), t_start=None):
    ok, outside = bridge_summary(bridge, windows, out)
    if recoveries is not None:
        good = not recoveries and not outside
        what = '; '.join([f'{w}: {n} attempt{"s" if n > 1 else ""}, '
                          + (f'good after {t:.2f} s' if g else 'not good')
                          for w, n, g, t in recoveries]
                         + [f"bridge at {t - (t_start or t):.1f} s: {x.split(': ', 1)[-1]}"
                            for t, x in outside])
        recoveries = list(recoveries) + outside
        ok &= good
        out(f"RESULT obsev-recoveries {'PASS' if good else 'FAIL'} ({len(recoveries)} times the "
            f"picture was not good outside a change's own recovery" + (f': {what}' if what else '') + ')')
    for name in ORDER:
        if name not in results:
            continue
        r = results[name]
        t = [x[1] for x in r if x[0] and x[1] is not None]
        good = all(x[0] for x in r)
        ok &= good
        out(f"RESULT obsev-{name} {'PASS' if good else 'FAIL'} ({sum(x[0] for x in r)}/{len(r)} "
            f"recovered" + (f"; TTFGF min {min(t):.2f} s, max {max(t):.2f} s" if t else '') + ')')
    return ok


# ---- commands ----------------------------------------------------------

def cmd_shots(obs, n):
    src = Source(obs)
    for label, w, h, fmt in (('png native', None, None, 'png'), ('jpg native', None, None, 'jpg'),
                             ('png 960x540', 960, 540, 'png'), ('jpg 960x540', 960, 540, 'jpg')):
        ts, kinds, errs = [], {}, []
        for _ in range(n):
            img, t0, t1 = src.shot(w, h, fmt)
            ts.append((t1 - t0) * 1e3)
            kind, err, counter, _ = classify(img)
            kinds[kind] = kinds.get(kind, 0) + 1
            errs.append(err)
        ts.sort()
        print(f'SHOTS {label}: {img.width}x{img.height}, request {ts[0]:.1f} / {ts[len(ts) // 2]:.1f} / '
              f'{ts[-1]:.1f} ms (min/median/max); {kinds}; max error {max(errs)}')
    img, _, _ = src.shot()
    kind, err, counter, _ = classify(img)
    good = kind == 'pattern' and counter is not None
    print(f"RESULT obsws-screenshot {'PASS' if good else 'FAIL'} (native {img.width}x{img.height} PNG: "
          f"{kind}, max error {err} (limit {TOL}), counter {counter})")
    return good


def cmd_meters(secs):
    import math
    obs = OBS(host=HOST, events=1 << 16)
    t_end = time.monotonic() + secs
    peaks = []	# (time, left dB, right dB)
    n = 0
    while time.monotonic() < t_end:
        ev = obs.next_event(1.0)
        if not ev or ev.get('eventType') != 'InputVolumeMeters':
            continue
        n += 1
        for inp in ev['eventData']['inputs']:
            if inp.get('inputName') != ASRC or not inp.get('inputLevelsMul'):
                continue
            lv = inp['inputLevelsMul']
            db = [20 * math.log10(ch[1]) if ch[1] > 0 else -200 for ch in lv[:2]]
            peaks.append((time.monotonic(), db[0], db[1] if len(db) > 1 else db[0]))
    obs.close()
    # bursts: a run of meter updates over -30 dBFS on both channels
    bursts, quiet, inb = [], 0, False
    for t, l, r in peaks:
        if l > -30 and r > -30:
            if not inb:
                bursts.append(t)
            inb = True
        elif l < -60 and r < -60:
            quiet += 1
            inb = False
    gaps = [b - a for a, b in zip(bursts, bursts[1:])]
    # every spacing a whole number of the 1 s burst period (bursts that fell
    # between two samples are missing, not misplaced)
    off = [abs(g - round(g)) for g in gaps]
    other = len(peaks) - quiet - sum(1 for _, l, r in peaks if l > -30 and r > -30)
    good = len(bursts) >= 0.3 * secs and all(round(g) >= 1 for g in gaps) and max(off, default=1) < 0.1 \
        and other == 0
    print(f"RESULT obsws-meters {'PASS' if good else 'FAIL'} ({n} InputVolumeMeters events in {secs} s, "
          f"{len(peaks)} with the audio source: {len(bursts)} show a burst (peak over -30 dBFS on both "
          f"channels), {quiet} silence (below -60 dBFS), {other} anything else; spacing between seen bursts "
          f"a whole number of seconds within {max(off, default=0) * 1e3:.0f} ms. obs-websocket sends the last "
          f"audio tick's levels every 50 ms, so a one-frame burst (17 ms) shows in about half the samples)")
    return good


def record_start(obs):
    """StartRecord, in the format OBS was started with (tests/obs-run.sh,
    GC573_OBS_RECFORMAT): hybrid_mp4 is OBS's own muxer, in OBS's process;
    mkv and the other ffmpeg formats run the obs-ffmpeg-mux helper, which
    inherits OBS's file descriptors, the V4L2 device's too. Prints which.
    Returns after REC_SETTLE, with the time StartRecord returned"""
    fmt = obs.call('GetProfileParameter', parameterCategory='SimpleOutput',
                   parameterName='RecFormat2').get('parameterValue')
    ev(f'recording start (StartRecord, {fmt})')
    obs.call('StartRecord')
    t0 = time.monotonic()
    time.sleep(REC_SETTLE)
    mux = vm('pgrep -x obs-ffmpeg-mux').stdout.split()
    print(f"RECFORMAT {fmt}; muxer: {'obs-ffmpeg-mux (pid ' + ' '.join(mux) + ')' if mux else 'in OBS'}",
          flush=True)
    return t0


def record_stop(obs):
    """StopRecord, and the output's end: the file is complete, and the
    profile's output settings can change (OBS refuses while it stops)"""
    out = obs.call('StopRecord')
    ev('recording stop (StopRecord)')
    for _ in range(300):
        if not obs.call('GetRecordStatus').get('outputActive'):
            break
        time.sleep(0.1)
    print(f"RECORDING {out.get('outputPath', '')}", flush=True)


def start_bridge(use):
    if not use:
        return None
    b = BridgeProc()
    if not b.started():
        print(f'BRIDGE did not start: {"; ".join(x for _, x in b.since(0.0))[:300]}', flush=True)
    return b


def rec_marks(r, t_rec, mode0):
    """For the recording's check (recheck --windows, --rates), in seconds of
    the recording (from StartRecord's return):
    RECWINDOW NAME START END: from the change's step to its first good
    frame, only for a change that recovered by itself (the bridge's reopen
    counts) within its own budget, the bound its EVENT and the soak's
    results use (res-*: WAIT_SELF, else TIMEOUT). A slower recovery, or
    one through the step's own reopen, gets no window ('-'), so a sample
    there that is not live fails.
    RECRATE START RATE: the source's frame rate from the start and from
    each change's step on"""
    print(f'RECRATE +0.00 {mode0[1]}', flush=True)
    for name, step, t_ref, ttf, own, mode in r.marks:
        budget = WAIT_SELF if name.startswith('res-') else TIMEOUT
        a = step - t_rec
        if own and ttf is not None and t_ref is not None and ttf <= budget:
            line = (f'RECWINDOW {name} {a:+.2f} {t_ref + ttf - t_rec:+.2f} (TTFGF {ttf:.2f} s, '
                    f'by itself, budget {budget} s)')
        else:
            line = (f'RECWINDOW {name} {a:+.2f} - (not recovered by itself within its budget, '
                    f'{budget} s: no window)')
        print(line, flush=True)
        ev(line)
        print(f'RECRATE {a:+.2f} {mode[1]}', flush=True)


def cmd_events(obs, reps, only, record=False, bridge=True):
    ev(f'events start: reps {reps}, {",".join(only) if only else "all"}'
       + (', recording' if record else ''))
    bridge = start_bridge(bridge)
    r = Runner(obs, bridge=bridge)
    r.restore()
    edid_prepare()
    names = only or ORDER
    t_rec = mode0 = None
    if record:
        if not ROKU:
            # the restore has just started the test source again, and OBS's
            # video runs about 1 s behind it (buffering): without this the
            # recording's first second would show the player's start
            t_b = time.monotonic()
            t_live, runs = wait_live(r.src, float(r.mode[1]), t_b)
            what = (f'OBS showed the counter live for {LIVE_FOR:.1f} s, {t_live:.2f} s after the restore'
                    if t_live is not None else
                    f'OBS did not show the counter live for {LIVE_FOR:.1f} s within {LIVE_WAIT} s')
            ev(f'recording baseline: {what}')
            print(f"RESULT obsrec-baseline {'PASS' if t_live is not None else 'FAIL'} ({what}: "
                  f"{fmt_runs(runs, t_b)})", flush=True)
        mode0 = r.mode
        t_rec = record_start(obs)
    try:
        for _ in range(reps):
            for name in names:
                r.run(name)
        if record:
            time.sleep(6)	# the recording shows the source after the last change too
    finally:
        if record:
            record_stop(obs)
            rec_marks(r, t_rec, mode0)
        r.restore()
        if bridge:
            time.sleep(3)	# its settle after the restore
            bridge.stop()
    return summary(r.results, recoveries=r.recoveries, bridge=bridge, windows=r.windows)


SOAK_ROT = ['sleep', 'rate-59.94', 'colour-ycbcr444', 'edid-same', 'rate-60', 'colour-rgb-limited',
            'res-720p', 'colour-rgb-full', 'edid-new', 'sleep', 'res-1080p', 'colour-ycbcr422',
            'edid-default', 'colour-rgb-full']


class Inject(threading.Thread):
    """soak --inject: the outside change, its player checked"""

    def __init__(self, spec):
        super().__init__(daemon=True)
        t, self.mode, self.rate = spec.split(':')
        self.at = float(t)
        self.result = None

    def run(self):
        ev(f'inject: avsync.sh --pattern {self.mode} {self.rate} (the harness is not told)')
        t0 = time.monotonic()
        n = av_on(self.mode, self.rate)
        self.result = (f'avsync.sh --pattern {self.mode} {self.rate}: '
                       + (f'player started on attempt {n}, {time.monotonic() - t0:.1f} s' if n else
                          f'no player in 30 attempts ({time.monotonic() - t0:.0f} s): see the event log'))
        print(f'INJECT at {self.at:.1f} s: {self.result}', flush=True)


def cmd_soak(obs, secs, every, shot_every, rot=None, keep_source=False, restore=True,
             rec_dir=None, bridge=True, inject=None):
    rot = rot or SOAK_ROT
    inject = Inject(inject) if inject else None
    bridge = start_bridge(bridge)
    r = Runner(obs, audio=True, colours=any(k.startswith('colour-') for k in rot), bridge=bridge)
    if not keep_source:
        r.restore()
    edid_prepare()
    ok, base = r.baseline()
    print(f'BASELINE {"good" if ok else "NOT GOOD"} ({base})')
    cr0 = obs.call('GetInputSettings', inputName=VSRC)['inputSettings'].get('color_range', 0)
    a0 = obs.call('GetInputSettings', inputName=ASRC)['inputSettings']
    a0 = {k: a0.get(k) for k in ('device_id', 'custom_pcm')}
    old_dir = None
    if rec_dir:
        old_dir = obs.call('GetRecordDirectory')['recordDirectory']
        obs.call('SetRecordDirectory', recordDirectory=rec_dir)
        print(f'RECDIR {rec_dir} (OBS had {old_dir})', flush=True)
    counts = {}
    try:
        t_start = record_start(obs)
        try:
            next_ev = t_start + every
            k = 0
            t_good = time.monotonic()
            while time.monotonic() - t_start < secs:
                now = time.monotonic()
                if inject and not inject.is_alive() and inject.result is None and \
                        now - t_start >= inject.at:
                    inject.start()
                if now >= next_ev:
                    if inject and inject.is_alive():
                        inject.join()	# no change while its player starts
                    print(f'MARK {now - t_start:.1f}', flush=True)
                    ev(f'event {rot[k % len(rot)]}')
                    r.run(rot[k % len(rot)])
                    k += 1
                    next_ev += every
                    t_good = time.monotonic()
                    continue
                t, state, err, counter, size = r.src.sample()
                counts[state] = counts.get(state, 0) + 1
                if state != 'good':
                    print(f'SHOT {t - t_start:.1f} {state} err={err} counter={counter} '
                          f'size={size[0]}x{size[1]}', flush=True)
                if state == 'good':
                    t_good = t
                elif t - max(t_good, bridge.last_reopen() if bridge else 0.0) > WATCHDOG:
                    # the watchdog: OBS stopped getting frames between
                    # changes; attempts until good or the next change
                    r.recover(f'watchdog at {t - t_start:.1f} s',
                              f'no good screenshot for {t - t_good:.0f} s (last: {state})',
                              budget=max(10, next_ev - time.monotonic() - 5))
                    t_good = time.monotonic()
                time.sleep(max(0, shot_every - (time.monotonic() - now)))
        finally:
            record_stop(obs)
    finally:
        if old_dir is not None:
            obs.call('SetRecordDirectory', recordDirectory=old_dir)
    print(f'SHOTS {counts}')
    cr = obs.call('GetInputSettings', inputName=VSRC)['inputSettings'].get('color_range', 0)
    if cr != cr0:
        ev(f'obs: SetInputSettings color_range {cr0} (as before the soak; OBS reopens the device)')
        obs.call('SetInputSettings', inputName=VSRC, inputSettings={'color_range': cr0})
    a1 = obs.call('GetInputSettings', inputName=ASRC)['inputSettings']
    if {k: a1.get(k) for k in a0} != a0:
        ev(f'obs: SetInputSettings {a0} on the audio source (as before the soak; OBS reopens the PCM)')
        obs.call('SetInputSettings', inputName=ASRC, inputSettings={k: v for k, v in a0.items() if v is not None})
    if restore:
        r.restore()
    if bridge:
        time.sleep(3)
        bridge.stop()
    return summary(r.results, recoveries=r.recoveries, bridge=bridge, windows=r.windows,
                   t_start=t_start)


def counter_band(img, W, H, src=None):
    """The counter from a frame cropped to its bottom fifth (rows 4H/5..H);
    SRC as for classify()"""
    bits, gaps, _ = geometry_for(W, H, src)
    dy = H * 4 // 5
    counter = 0
    for k, (x0, y0, x1, y1) in enumerate(bits):
        y = luma(img, (x0, y0 - dy, x1, y1 - dy))
        if 64 <= y <= 192:
            return None
        counter |= (y > 128) << k
    return counter


def band_counters(path, start, n, W, H, src=None):
    """The counter of each of N recorded frames from START (s), each frame
    decoded once; None where unreadable; SRC as for classify()"""
    r = subprocess.run(['ffmpeg', '-v', 'quiet', '-ss', f'{start:.3f}', '-i', path, '-frames:v', str(n),
                        '-fps_mode', 'passthrough',
                        '-vf', f'crop={W}:{H - H * 4 // 5}:0:{H * 4 // 5}', '-pix_fmt', 'rgb24',
                        '-f', 'rawvideo', '-'], capture_output=True)
    k = W * (H - H * 4 // 5) * 3
    return [counter_band(Image.frombytes('RGB', (W, H - H * 4 // 5), r.stdout[i * k:(i + 1) * k]), W, H,
                         src) for i in range(len(r.stdout) // k)]


def parse_windows(spec):
    """recheck --windows: NAME:START:END,... (END '-': no window)"""
    out = []
    for w in (x for x in (spec or '').split(',') if x):
        name, a, b = w.split(':')
        out.append((name, float(a), None if b == '-' else float(b)))
    return out


def parse_rates(spec):
    """recheck --rates: START:RATE,... in time order"""
    return [(float(a), float(r)) for a, r in (x.split(':') for x in (spec or '').split(',') if x)]


def progress(counters, n_prog, rate, fps):
    """A pattern sample's kind by the counter's progress over its N_PROG
    frames (COUNTERS: band_counters()'s, None where unreadable; a torn
    frame can leave one so), from the first readable counter to the last:
    'live' (it moved by 80-120 % of the source's frames in that time, at
    RATE, the recording at FPS), 'frozen' (not at all), 'jumpy' (anything
    else, an earlier counter last too) or 'unreadable' (under two read,
    or under half the sample between them); and the text"""
    c = [(i, x) for i, x in enumerate(counters) if x is not None]
    if len(c) < 2 or c[-1][0] - c[0][0] < (n_prog - 1) // 2:
        return 'unreadable', f'{len(c)} of {n_prog} counters read'
    moved = (c[-1][1] - c[0][1]) % 65536
    frames = c[-1][0] - c[0][0]
    want = frames * rate / fps	# the source's frames in that time
    prog = f'moved {moved} in {frames} frames ({want:.1f} at {rate:g} Hz)'
    if moved == 0:
        return 'frozen', prog
    if 0.8 * want <= moved <= 1.2 * want:
        return 'live', prog
    return 'jumpy', prog


def sample_times(dur, every, start=1.0):
    """Each sample's first frame, EVERY s apart from START up to 1.5 s
    before the end (DUR). 1.0 s: a recording's first frames are over TOL
    (to 0.40 s in G5's of daedff8, err 9 to 12), and its first change's
    step comes after REC_SETTLE, so the first sample ends before it"""
    t = start
    out = []
    while t < dur - 1.5:
        out.append(t)
        t += every
    return out


def sample_window(t, span, windows):
    """The change window (NAME, START, END) that any of a sample's frames
    is in, its first (at T) to its last (T + SPAN), or None; a change
    without a window (END None) has none. By its first frame alone, a
    sample that began 0.41 s before a change's step was outside every
    window, while its last frames came after the step: the player stopped,
    a part-drawn frame, then another picture, whose bands read as counter
    0 (G5 of daedff8, logs/20261128-234740_6.8.0-151-generic_live.log)"""
    return next((w for w in windows or [] if w[2] is not None and w[1] <= t + span and t <= w[2]),
                None)


def judge_samples(samples, windows=None, across=False):
    """The verdict and its text for a recording's SAMPLES [(time, kind,
    error, progress, window)], the pattern's error aside. WINDOWS (a list,
    an empty one too): the first and last samples live, and every other
    one live or in a change's window; else ACROSS: the first and last
    live, and never two in a row not; else every one live"""
    seq = [s[1] for s in samples]
    runs = []
    for k in seq:
        if runs and runs[-1][0] == k:
            runs[-1][1] += 1
        else:
            runs.append([k, 1])
    in_order = '; in order: ' + ', '.join(f'{k} x{n}' for k, n in runs)
    if windows is not None:
        outside = [s for s in samples[1:-1] if s[1] != 'live' and not s[4]]
        good = len(seq) >= 2 and seq[0] == 'live' and seq[-1] == 'live' and not outside
        what = ('first and last samples live, every other one live or in a change window'
                if good else 'NOT live at the start and end, or a sample not live outside every '
                'change window' + (f' ({len(outside)}: at ' + ', '.join(f'{s[0]:.2f}' for s in outside)
                                   + ' s)' if outside else '')) + in_order + \
            '; change windows (from the step to the first good frame): ' + \
            (', '.join(f'{n} ' + (f'{a:+.2f}..{b:+.2f}' if b is not None else 'none') for n, a, b in windows)
             or 'no changes')
    elif across:
        good = len(seq) >= 2 and seq[0] == 'live' and seq[-1] == 'live' and \
            not any(a != 'live' and b != 'live' for a, b in zip(seq, seq[1:]))
        what = ('first and last samples live, never two in a row not' if good else
                'NOT live at the start and end, or two samples in a row not live') + in_order
    else:
        kinds = {}
        for k in seq:
            kinds[k] = kinds.get(k, 0) + 1
        good = kinds.get('live', 0) and not set(kinds) - {'live'}
        what = f'{kinds}'
    return bool(good), what


def cmd_recheck(path, every, across=False, windows=None, rates=None, start=1.0):
    """A recording of the counter pattern (where OBS runs, next to it): a
    sample every EVERY seconds, judged by the picture and by the counter's
    progress, and three runs of 120 frames for the counter's steps from
    one recorded frame to the next. ACROSS: the recording spans source
    changes, so samples between them may be black or other pictures; the
    first and last samples must be live, and no two in a row anything
    else. WINDOWS (events --record's RECWINDOW lines, parse_windows()):
    instead of that, a sample that is not live passes only if any of its
    frames, its first to its last, is in a change's window, from the
    change's step to its first good frame (sample_window()); a change
    without one (not recovered by itself within its budget) allows none.
    START: the first sample (sample_times(); another than 1.0 s only to
    judge again a recording made before REC_SETTLE was 2 s, whose first
    change came at +1.41 to +1.43 s). RATES (RECRATE): each sample's progress is judged
    against the source's frame rate at its time, not the recording's.
    Every sample that is not live, and with ACROSS or WINDOWS the first
    and last, gets a SAMPLE line with its progress"""
    import json
    info = json.loads(subprocess.run(['ffprobe', '-v', 'error', '-show_entries',
                                      'format=duration:stream=width,height,duration,avg_frame_rate',
                                      '-select_streams', 'v:0', '-of', 'json', path],
                                     capture_output=True, text=True, check=True).stdout)
    st = info['streams'][0]
    dur = float(info.get('format', {}).get('duration') or st.get('duration') or 0)
    if not dur:
        # a Matroska file from OBS can carry no duration: the last packet's time
        dur = float(subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                                    'packet=pts_time', '-of', 'csv=p=0', path], capture_output=True,
                                   text=True, check=True).stdout.split()[-1])
    W, H = st['width'], st['height']
    num, den = (int(x) for x in st.get('avg_frame_rate', '60/1').split('/'))
    fps = num / den if den and num else 60.0
    n_prog = max(2, round(fps / 2)) + 1	# frames over 0.5 s
    span = (n_prog - 1) / fps	# a sample's first frame to its last
    errs, sizes = [], {}
    samples = []	# (time, kind, error, progress, the window it is in)
    for t in sample_times(dur, every, start):
        r = subprocess.run(['ffmpeg', '-v', 'quiet', '-ss', f'{t:.3f}', '-i', path, '-frames:v', '1',
                            '-f', 'image2pipe', '-vcodec', 'png', '-'], capture_output=True)
        if r.stdout:
            kind, err, counter, _, src = classify_any(Image.open(io.BytesIO(r.stdout)).convert('RGB'))
            if src:
                sizes[src] = sizes.get(src, 0) + 1
            rate = next((x for a, x in reversed(rates or []) if a <= t), fps)
            prog = ''
            if kind == 'pattern':
                errs.append(err)
                kind, prog = progress(band_counters(path, t, n_prog, W, H, src), n_prog, rate, fps)
            samples.append((t, kind, err, prog, sample_window(t, span, windows)))
    for i, (ts, kind, err, prog, win) in enumerate(samples):
        if kind != 'live' or ((across or windows is not None) and i in (0, len(samples) - 1)):
            where = ''
            if windows is not None:
                where = (f'; in {win[0]} ({win[1]:+.2f}..{win[2]:+.2f})' if win else
                         '; outside every change window')
            print(f'SAMPLE {ts:.2f} {kind}' + (f': {prog}' if prog else '') + f'; err={err}{where}')
    steps = {}
    for start in (dur * 0.1, dur * 0.5, max(0, dur * 0.9 - 2.5)):
        prev = None
        # the run at the size that reads more of its counters
        runs = [band_counters(path, start, 120, W, H, src) for src in
                [None] + [x for x in SIZES if x != (W, H) and x[0] * H == x[1] * W]]
        for c in max(runs, key=lambda cs: sum(x is not None for x in cs)):
            if c is not None and prev is not None:
                d = (c - prev) % 65536
                steps[d] = steps.get(d, 0) + 1
            prev = c
    good, what = judge_samples(samples, windows, across)
    good = good and max(errs, default=0) <= TOL
    print(f"RESULT obsrec-image {'PASS' if good else 'FAIL'} ({len(samples)} samples every "
          f"{every} s over {dur:.0f} s at {W}x{H}, the counter's progress over {n_prog - 1} frames each: "
          f"{what}; max error in the pattern frames {max(errs, default=-1)} (limit {TOL})"
          + ''.join(f'; {n} read as {w}x{h} stretched' for (w, h), n in sizes.items()) + ')')
    print(f'INFO obsrec-counter steps from one recorded frame to the next (step: count): '
          + ', '.join(f'{k}: {v}' for k, v in sorted(steps.items())))
    return bool(good)


def cmd_selftest():
    """The classifier on frames from counter-graph.sh, rendered by ffmpeg,
    and the frames' timestamps"""
    import fractions
    import tempfile
    ok = True
    for w, h, fps in ((1920, 1080, '60'), (1280, 720, '60000/1001')):
        with tempfile.TemporaryDirectory() as d:
            png = os.path.join(d, 'pattern.png')
            subprocess.run([os.path.join(ROOT, 'tools', 'testsrc', 'pattern.py'), png, str(w), str(h)],
                           check=True, capture_output=True)
            g = subprocess.run([os.path.join(ROOT, 'tools', 'testsrc', 'counter-graph.sh'), png, str(w),
                                str(h), fps, '60'], check=True, capture_output=True, text=True).stdout.strip()
            subprocess.run(['ffmpeg', '-v', 'quiet', '-f', 'lavfi', '-i', g, '-fps_mode', 'passthrough',
                            '-frames:v', '70', os.path.join(d, 'f%04d.png')], check=True)
            bad = 0
            for i in range(70):
                img = Image.open(os.path.join(d, f'f{i + 1:04d}.png')).convert('RGB')
                kind, err, counter, flash = classify(img)
                if not (kind == 'pattern' and err == 0 and counter == i and flash == (i % 60 == 0)):
                    bad += 1
                    print(f'{w}x{h} frame {i}: {kind} err {err} counter {counter} flash {flash}')
            ok &= bad == 0
            # the times ffplay shows the frames at: n / fps
            r = subprocess.run(['ffprobe', '-v', 'error', '-f', 'lavfi', '-i', g, '-read_intervals', '%+#130',
                                '-show_entries', 'frame=pts_time', '-of', 'csv=p=0'],
                               capture_output=True, text=True, check=True)
            t = [float(x) for x in r.stdout.split()]
            f = fractions.Fraction(fps)
            late = [(i, x) for i, x in enumerate(t) if abs(x - i / f) > 1e-6]
            if len(t) < 130 or late:
                ok = False
                print(f'{w}x{h} at {fps}: {len(t)} frames, {len(late)} not at n/{fps} s: '
                      + ', '.join(f'{i}: {x:.6f}' for i, x in late[:6]))
    # 1280x720 stretched to 1920x1080 (bilinear), as OBS records a 720p
    # source in its canvas: read as that size, the counter in the band too
    with tempfile.TemporaryDirectory() as d:
        png = os.path.join(d, 'pattern.png')
        subprocess.run([os.path.join(ROOT, 'tools', 'testsrc', 'pattern.py'), png, '1280', '720'],
                       check=True, capture_output=True)
        g = subprocess.run([os.path.join(ROOT, 'tools', 'testsrc', 'counter-graph.sh'), png, '1280', '720',
                            '60000/1001', '60'], check=True, capture_output=True, text=True).stdout.strip()
        subprocess.run(['ffmpeg', '-v', 'quiet', '-f', 'lavfi', '-i', g, '-vf', 'scale=1920:1080:flags=bilinear',
                        '-fps_mode', 'passthrough', '-frames:v', '70', os.path.join(d, 'f%04d.png')], check=True)
        bad = 0
        for i in range(70):
            img = Image.open(os.path.join(d, f'f{i + 1:04d}.png')).convert('RGB')
            kind, err, counter, flash, src = classify_any(img)
            band = counter_band(img.crop((0, 1080 * 4 // 5, 1920, 1080)), 1920, 1080, src)
            if not (kind == 'pattern' and err <= TOL and counter == i and band == i
                    and flash == (i % 60 == 0)):
                bad += 1
                print(f'1280x720 stretched, frame {i}: {kind} err {err} counter {counter} band {band} '
                      f'as {src} flash {flash}')
        # high counters (bits the canvas geometry misses), drawn on frame 1
        # at 1280x720 the way counter-graph.sh draws them (B x B squares)
        from PIL import ImageDraw
        base = Image.open(os.path.join(d, 'f0002.png')).convert('RGB').resize((1280, 720), Image.BILINEAR)
        bits720, _, _ = geometry(1280, 720)
        B = 720 // 27
        q = B // 4
        for v in (0xffff, 0xa5c3, 0x8000, 0x7ffe):
            img = base.copy()
            dr = ImageDraw.Draw(img)
            for k, (x0, y0, x1, y1) in enumerate(bits720):
                dr.rectangle((x0 - q, y0 - q, x0 - q + B - 1, y0 - q + B - 1),
                             fill=(255, 255, 255) if v >> k & 1 else (0, 0, 0))
            big = img.resize((1920, 1080), Image.BILINEAR)
            kind, err, counter, flash, src = classify_any(big)
            native = classify(big)[2]
            band = counter_band(big.crop((0, 1080 * 4 // 5, 1920, 1080)), 1920, 1080, src)
            if not (kind == 'pattern' and counter == v and band == v and src == (1280, 720)
                    and native in (None, v)):
                bad += 1
                print(f'1280x720 stretched, counter {v:#06x}: {kind} err {err} counter {counter} band {band} '
                      f'as {src}; at the canvas geometry {native}')
        ok &= bad == 0
    print(f"RESULT selftest {'PASS' if ok else 'FAIL'} (70 frames at 1920x1080 and 1280x720: pattern exact, "
          "counter = frame index, flash on frames 0 and 60; 130 frames each at n/fps within 1 us; 70 frames "
          "of 1280x720 stretched to 1920x1080 and 4 high counters drawn on one: counter and band right, "
          "high counters only as 1280x720 stretched, never misread at the canvas geometry)")
    return ok


HOST = '127.0.0.1'


def main():
    global HOST
    ap = argparse.ArgumentParser()
    ap.add_argument('--host', default=os.environ.get('OBS_HOST',
                                                     '127.0.0.1' if LOCAL else '192.168.122.40'))
    ap.add_argument('--events-log', default=os.environ.get('GC573_EVENT_LOG'),
                    help='the event log (UTC, ms); also the guard\'s log (events, soak)')
    sub = ap.add_subparsers(dest='cmd', required=True)
    p = sub.add_parser('shots')
    p.add_argument('n', type=int)
    p = sub.add_parser('meters')
    p.add_argument('secs', type=int)
    p = sub.add_parser('events')
    p.add_argument('--reps', type=int, default=2)
    p.add_argument('--only', default='')
    p.add_argument('--record', action='store_true', help='record across the changes')
    p.add_argument('--no-bridge', action='store_true', help='without tests/obsbridge.py')
    p = sub.add_parser('soak')
    p.add_argument('secs', type=int)
    p.add_argument('--every', type=int, default=180)
    p.add_argument('--shot', type=float, default=2)
    p.add_argument('--rotation', default='', help='the changes, in order (default: all kinds)')
    p.add_argument('--keep-source', action='store_true',
                   help='record the test source that runs; do not restart it first')
    p.add_argument('--no-restore', action='store_true', help='leave the last source running')
    p.add_argument('--rec-dir', default='', help='OBS records here, for this soak only')
    p.add_argument('--no-bridge', action='store_true', help='without tests/obsbridge.py')
    p.add_argument('--inject', default='', help='T:MODE:RATE, an outside change T s into the recording')
    sub.add_parser('selftest')
    p = sub.add_parser('recheck')
    p.add_argument('file')
    p.add_argument('--every', type=float, default=10)
    p.add_argument('--across', action='store_true')
    p.add_argument('--windows', default=None,
                   help="NAME:START:END,... (events --record's RECWINDOW lines; END '-': none)")
    p.add_argument('--rates', default=None, help="START:RATE,... (events --record's RECRATE lines)")
    p.add_argument('--start', type=float, default=1.0,
                   help="the first sample (s); another than 1.0 only for a recording made before "
                   "REC_SETTLE was 2 s")
    a = ap.parse_args()
    HOST = a.host
    if a.cmd == 'selftest':
        return 0 if cmd_selftest() else 1
    if a.cmd == 'recheck':
        return 0 if cmd_recheck(a.file, a.every, a.across,
                                None if a.windows is None else parse_windows(a.windows),
                                parse_rates(a.rates), a.start) else 1
    if a.cmd == 'meters':
        return 0 if cmd_meters(a.secs) else 1
    guard = None
    if a.cmd in ('events', 'soak'):
        log = a.events_log or os.path.join('/tmp', f'gc573-obs-events-{os.getpid()}.log')
        if os.environ.get('GC573_GUARDED'):
            ENV['GC573_EVENT_LOG'] = log	# live.sh's guard watches this run
        else:
            guard = start_guard(log)
        print(f'EVENTS {log}', flush=True)
    obs = OBS(host=HOST)
    try:
        if a.cmd == 'shots':
            ok = cmd_shots(obs, a.n)
        elif a.cmd == 'events':
            ok = cmd_events(obs, a.reps, [x for x in a.only.split(',') if x], a.record, not a.no_bridge)
        else:
            rot = [x for x in a.rotation.split(',') if x]
            bad = [x for x in rot if x not in ORDER]
            if bad:
                sys.exit(f'unknown changes in --rotation: {bad} (known: {ORDER})')
            ok = cmd_soak(obs, a.secs, a.every, a.shot, rot, a.keep_source, not a.no_restore,
                          a.rec_dir or None, not a.no_bridge, a.inject or None)
    finally:
        obs.close()
        if guard:
            guard.terminate()
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
