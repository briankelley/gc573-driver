# Using the GC573

The card shows up as two ordinary devices: a V4L2 video device and an ALSA sound card. Any program that can read a webcam and a sound card can read it, with no plugins.

Two device names never change, so use them rather than `/dev/videoN` or a card number, which can change from one boot to the next. `ls -l /dev/v4l/by-path/ /dev/snd/by-path/` shows yours.
- **Video:** `/dev/v4l/by-path/pci-<address>-video-index0`
- **Audio:** `hw:CARD=/dev/snd/by-path/pci-<address>,DEV=0`

Naming the audio by that path, rather than by the card's name `GC573`, matters. To find a card by its name, the ALSA library opens the control device of every sound card in the system, a webcam's microphone included.

**What happens when the input changes:**
- A signal loss and return, 60 ↔ 59.94 Hz, a colour change or an EDID change: the stream carries on.
- A change of resolution or frame rate: the driver ends the stream and sends a V4L2 source-change event, because the picture's format can't change under a program that's capturing. Most programs then need restarting, or a reopen of the device; see each one below.
- The driver repeats nothing and invents nothing. Each source frame is delivered once, with its own timestamp.

## OBS Studio

Tested with OBS 32, by hand and driven unattended through obs-websocket for 24 hours.

**Video:** add a *Video Capture Device (V4L2)* source and pick *AVerMedia Live Gamer 4K (GC573)*.
- Leave *Resolution* and *DV Timing* at *Leave Unchanged*: the driver follows the input.
- *Video Format*: YUYV is a good default. Avoid entries marked *(Emulated)*.
- Keep *Color Range* at *Default*.
- **Turn off *Use buffering*.** With it on, every short pause in the frames adds to the video's delay, for good, and the driver pauses 0.2–0.9 s at each source change.
- To use the fixed device name, set it through obs-websocket (`SetInputSettings`, `device_id`) or in the scene collection file. OBS's list shows only `/dev/videoN`.

**Audio:** add an *Audio Capture Device (ALSA)* source at 48000 Hz, with the custom PCM `hw:CARD=/dev/snd/by-path/pci-<address>,DEV=0`. With PipeWire, an *Audio Input Capture (PulseAudio)* source on *GC573 HDMI capture Stereo* works too.

**When the input changes resolution or frame rate,** OBS's source stops, because OBS ignores the driver's source-change event. Reopen the source:
- by hand, in the source's properties, change *Color Range* and change it back;
- through obs-websocket, send `SetInputSettings` with `{"color_range": 1}`, and `{"color_range": 0}` next time. For the YUV formats both values give the same picture. `tests/obsbridge.py` does this for you.

While OBS records, that reopen works only with the *Hybrid MP4* or *Hybrid MOV* recording format, which OBS 32 uses by default. The other formats run a helper that keeps the device busy until the recording stops.

**Other tips:**
- On a weak GPU, run OBS minimized to the tray while it records (`obs --minimize-to-tray`), so it doesn't draw a preview.
- Over a long recording, OBS's A/V offset wanders by up to about 70 ms, then snaps back. That's OBS's own timestamp smoothing, and it happens with any capture card; see [KNOWN-ISSUES.md](KNOWN-ISSUES.md).
- Expect OBS itself to crash now and then when it's driven by a program. On the test PC, 1 in 10 OBS starts crashed inside the NVIDIA OpenGL library, before any source had loaded. Watch the process and start it again.

## ffmpeg

Tested with ffmpeg 6.1: every frame, the right picture and sound, and A/V within 1 ms of the driver's own timestamps.

```
ffmpeg -f v4l2 -ts mono2abs -input_format yuyv422 -video_size 1920x1080 -framerate 60 \
  -i /dev/v4l/by-path/pci-<address>-video-index0 \
  -f alsa -channels 2 -sample_rate 48000 -i hw:CARD=/dev/snd/by-path/pci-<address>,DEV=0 \
  <output options>
```

`-ts mono2abs` puts the picture and the sound on the same clock. A signal loss, an EDID change or 60 ↔ 59.94 Hz: it carries on. At another resolution it stops taking frames, without an error: start it again.

## VLC

Tested with VLC 3.0: the right picture and sound, with A/V 14 ms later than the driver's. Recording 1080p60 with lossless x264, VLC itself dropped up to 36 of 1,490 frames after the driver had delivered them all.

```
cvlc "v4l2:///dev/videoN" --v4l2-dev=/dev/videoN --v4l2-chroma=YUYV \
  --v4l2-width=1920 --v4l2-height=1080 --v4l2-fps=60 \
  --input-slave="alsa://hw:CARD=/dev/snd/by-path/pci-<address>,DEV=0" --sout ...
```

Give VLC the `/dev/videoN` node that the fixed name points to (`readlink -f /dev/v4l/by-path/pci-<address>-video-index0`), not the fixed name itself. VLC takes everything after `v4l2://` up to the first `:` as the device, and the fixed name has colons in it. With nothing before that `:`, VLC opens `/dev/video0`, which may be a webcam.

It carries on through the same changes as ffmpeg. At another resolution it stops: start it again.

## GStreamer

Tested with GStreamer 1.24: every frame, the right picture and sound, with A/V within 10 ms of the driver's.

`v4l2src` listens to the driver's event. At each change it stops, sets its format again and starts again. A new frame rate or resolution changes its caps, though, and Matroska takes no caps change, so a recording ends there. To keep one recording through such changes, convert to fixed caps before the encoder:

```
gst-launch-1.0 -e v4l2src device=/dev/v4l/by-path/pci-<address>-video-index0 ! videorate ! videoscale ! videoconvert \
  ! video/x-raw,format=I420,width=1920,height=1080,framerate=60/1 ! <encoder> ! queue ! mux. \
  alsasrc device=hw:CARD=/dev/snd/by-path/pci-<address>,DEV=0 ! audioconvert ! queue ! mux. \
  matroskamux name=mux ! filesink location=capture.mkv
```

This was tested through 60 → 59.94 Hz → 720p → 1080p60: one recording, one video stream throughout. Note that GStreamer's v4l2 plugin opens every video device when it loads, webcams included, to see what each one is.

## Other software (not tested, expected to work)

These use the same interfaces as the programs above, so they should work. They haven't been tried with the card.
- **ffplay and mpv**, for a quick look: `ffplay -f v4l2 -input_format yuyv422 /dev/v4l/by-path/pci-<address>-video-index0`, or `mpv av://v4l2:/dev/v4l/by-path/pci-<address>-video-index0`. Both use the same capture code as ffmpeg.
- **arecord, Audacity, and any PipeWire or PulseAudio program,** for the sound. Name the device `hw:CARD=/dev/snd/by-path/pci-<address>,DEV=0`, or pick *GC573 HDMI capture Stereo* in PipeWire. The card's audio through PipeWire was tested with OBS.
- **v4l2-ctl** (from v4l-utils), to inspect the input:
  - `v4l2-ctl -d /dev/v4l/by-path/pci-<address>-video-index0 --query-dv-timings` shows what's coming in;
  - `--list-formats-ext` lists the formats. The driver passes `v4l2-compliance` with no failures.

**Browsers and video-call apps** that use the camera through PipeWire or V4L2 may well see the card as a camera. That's untested, though, and these apps often expect webcam sizes and formats, so treat it as a maybe.

The card's audio comes only as LPCM stereo at 48 kHz. Software that insists on another rate needs a resampler, which PipeWire provides by itself.
