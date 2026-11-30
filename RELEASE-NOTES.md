# Release notes

## 1.0 (1080p): draft, not tagged yet

The first release: 1080p capture from the AVerMedia Live Gamer 4K (GC573) as a standard V4L2 video device and an ALSA audio device. It works with OBS and other V4L2/ALSA software, and needs no plugins.

### What it does

- **Video**
  - HDMI input up to 1080p60, at the input's own size.
  - Verified frame-exact against a test pattern at 1080p60, 1080p59.94 and 720p59.94.
  - 576p and 480p lock and capture.
  - Six capture formats: YUYV, UYVY, NV12, YVU420 (YV12), BGR24 and XBGR32.
  - Each frame is delivered once, in order, with its sequence number and timestamp.
- **Audio**
  - HDMI LPCM stereo at 48 kHz, through ALSA, in sync with the video.
  - The driver's own A/V offset holds through the stream restarts at source changes.
- **Source changes**
  - Covered: signal loss and return, a new resolution or frame rate, a colour format or range change, and EDID changes and hot-plugs.
  - The driver reports each one with a V4L2 source-change event. It holds a stream for up to 1 s across a brief detour through other timings.
  - A source that stops its picture but keeps its HDMI clock running is detected: the driver checks the input again before it reports a lock.
- **Safety**
  - The card's DMA is never cut off while it may be running. A card whose stop can't be confirmed is left alone until the next reboot, rather than risk a host hang.
  - System sleep (suspend or hibernate) is refused while a capture is running, while a card is in that state, or while a stop hasn't been confirmed.
- **Install**
  - DKMS packaging, with `tools/install.sh` and `tools/uninstall.sh`. The driver is rebuilt by itself for each new kernel.
  - The installer never lets a crash at first load repeat at boot.
  - The installer handles a card passed to a virtual machine through a driverctl override, with three choices: this boot only, permanently, or leave the card alone.
  - Sound servers and alsa-state that hold the card are released for an update and started again.

### Tested

All results are with the card in the machine and a live HDMI source. Logs are in `tests/logs/`.

| Distribution | Kernel | Tests |
|---|---|---|
| Ubuntu 24.04 / Linux Mint 22 (bare metal) | 6.8.0-151 | The full suite. A 24-hour OBS recording with 1,033 source changes, all recovered, and 5.18 million frames with none late. A Roku through an HDCP splitter: lock, V4L2 compliance, OBS, and a 30-minute OBS soak with hot-plugs, reopens and the Roku's own power-off. |
| AlmaLinux 9.9 | 5.14.0-741.26.1.el9_9 | A 30-minute driver soak, the dead-card and interrupted-start cases, and the install tests |
| AlmaLinux 10.3 | 6.12.0-264.20.1.el10_3 | The same (see *Known issues*: a harmless kernel warning) |
| Linux Mint 22.3 | 6.14.0-37 (HWE) | The same |
| Linux Mint 22.3 | 6.17.0-14 (Ubuntu 24.04's 6.17 HWE) | The same (see *Known issues*: a harmless kernel warning) |
| Ubuntu 26.04 | 7.0.0-44 | The same |
| Ubuntu 26.04 | 6.18.65 (mainline 6.18.y LTS) | The same |
| Fedora 45 | 7.3.4-300.fc45 | The same |

The distribution kernels were tested in virtual machines with the card passed through. Every row passed: the 30-minute soaks at 171 checks, 0 failures and 1 skip (kmemleak, which none of those kernels has), plus the teardown and probe-cut cases. Other kernels from 5.14 to 7.3 build, but only the kernels in this table are claimed.

v4l2-compliance: 55 of 55, no warnings, with the Roku's input.

### Not in 1.0

- **4K, HDR, scaling and picture controls:** planned next. 4K comes first.
- **Interlaced and deep-colour input, and audio beyond LPCM stereo at 48 kHz:** later work.
- **Suspend and resume:** sleep is refused while capturing. A suspend and resume with the card idle is untested on bare metal (see *Known issues*).
- **HDMI passthrough output, the front LEDs, and more than one card:** later work.

See [KNOWN-ISSUES.md](KNOWN-ISSUES.md).
