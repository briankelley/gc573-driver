# Known issues (1.0.0)

## Video

- **Up to 1080p60 only.** There's no 4K, HDR or scaling: you capture at the input's size. 4K is the next milestone.
- **Inputs below 59.5 Hz** (50, 30, 25 and 24 Hz) are delivered at 60 frames per second, with frames repeated (`spec/open-questions.md`, question 33).
- **The RGB formats** (BGR24, XBGR32) are exact only for a full-range RGB input, which is what a PC sends.
  - A limited-range RGB input stays limited range in them, so it looks washed out.
  - With a YCbCr input, which most consoles and streaming boxes send, they are off by up to 4 codes.
  - The YUV formats (YUYV, UYVY, NV12, YVU420) are right with every input tested. Use one of those.
- **OBS doesn't follow a change of resolution or frame rate by itself.**
  - The driver ends the stream and sends a V4L2 source-change event, which OBS ignores, so its source stops.
  - Reopen the source: change its *Color Range* setting and change it back. Through obs-websocket, send `SetInputSettings` with `{"color_range": 1}`, and `{"color_range": 0}` next time. For the YUV formats both values give the same picture.
  - Changes at the same resolution and rate (signal loss, 60 ↔ 59.94 Hz, colour format, EDID) are followed without a reopen.
- **OBS's *Use buffering* option** (on by default) adds every short pause in the frames to the video's delay, for good. The driver pauses 0.2–0.9 s at each source change. Turn buffering off (`"buffering": false` through obs-websocket).
- **A brief stall when a source powers itself off (under investigation).** When a Roku began its automatic power-off, the picture went black, and one frame arrived 909 ms after the one before, while the driver still reported a lock. Seconds later the signal dropped, and the driver reported that at once. No frame arrived out of order. The cause, the source stalling or a frame missed, is not yet known.
- **The card's measurement of the input sometimes doesn't start at boot** (question 40). The card then shows no signal although the source is on.
  - The driver repairs this by itself. The kernel log (`sudo dmesg | grep HDMI`) shows each step:
    - after about 2 s, a receiver restart;
    - then up to two hot-plugs, 20 s and 100 s later, which look to the source like an unplug and a replug.
  - A source the card can't measure (interlaced, deep colour, 4K) gets the same steps each time it's plugged in.
  - To turn this off: `options gc573 fpga_heal=0` in a file in `/etc/modprobe.d/`.
- **Unloading the driver doesn't look like an unplug to the source.** An NVIDIA PC kept its output on, with the card's EDID in use.

## Audio

- **LPCM stereo at 48 kHz only.** When the signal drops, the gap is filled with silence.
- **OBS's sawtooth.** Over a long recording, OBS's own A/V offset wanders by up to about 70 ms, then OBS snaps back. This comes from libobs's 70 ms timestamp smoothing, and it happens with any capture source whose clock differs from the computer's.
  - The card's audio runs on the source's clock. In the 24-hour test it snapped back about every 48 minutes.
  - The driver's own timestamps don't drift: less than 0.1 ms over 10 minutes.
- **Use OBS's ALSA source,** with the custom PCM `hw:CARD=/dev/snd/by-path/pci-<address>,DEV=0`. Naming the card `GC573` instead makes alsa-lib open every sound card's control device before it, a webcam's microphone included.

## System and kernel

- **A harmless kernel warning on some kernels.**
  - **Which kernels:** those that have upstream commits 35e4a69b2003f and 12ffc3b1513e but not the fix, a8d51efb5929. Today that is AlmaLinux/RHEL 10's 6.12.0-264.x and Ubuntu 24.04's 6.17 HWE kernel.
  - **When:** a system sleep is refused by the driver's last-line safety check. That happens only when a card died, or a stop went unconfirmed, just as the sleep began.
  - **What it logs:** `WARNING: ... kernel/power/main.c ... pm_restore_gfp_mask`.
  - **Impact:** none. The sleep is refused as it should be, and the system carries on normally. The driver's normal refusal doesn't trigger it. The warning goes away once the distribution picks up a8d51efb5929.
- **The card is refused until a reboot after any of these:**
  - a kexec;
  - writing 0 to the card's sysfs `enable` file;
  - an update from a pre-release build up to 34066fe, while the card's `power/control` is `on`. With `auto`, the default, the update takes the card at once.

  In each case the driver can't tell the card's state from a cut under running DMA, so it stays away. `install.sh` says so. A reboot clears it.
- **Kernels outside the tested table.** The build picks how a dead card is kept away from other drivers from the kernel's headers. On an untested kernel it may pick a weaker way without an error. `modinfo gc573 | grep dead_block` shows which, and the kernel log names it at the first dead card.
- **Before kernel 6.16,** a kexec-jump that the driver refuses leaves device probing deferred until the next suspend and resume. This is a kernel bug, fixed in 6.16.
- **Suspend and resume.** Sleep is refused while a capture runs. A suspend and resume with the card idle is untested on bare metal.

## Install

- **The packages aren't signed.** Check them against `SHA256SUMS` from the release page. `dnf` installs a local unsigned package without asking.
- **Secure Boot needs a reboot before the first use.** DKMS signs the driver with your computer's own key, and the key has to be enrolled at a reboot first ([INSTALL.md, *Secure Boot*](INSTALL.md#secure-boot)). Until then the driver stays unloaded.
  - From a software installer on Ubuntu or Mint, nothing asks for the key's password: run `sudo mokutil --import /var/lib/shim-signed/mok/MOK.der` yourself. A software installer doesn't show the package's messages either; `sudo /usr/share/gc573/install.sh` shows them again.
  - On Fedora, AlmaLinux and RHEL the Secure Boot path is untested. DKMS signs with `/var/lib/dkms/mok.pub` there.
- **On Fedora, AlmaLinux and RHEL, an update with the card in use finishes without the new driver taking the card.** rpm can't undo a transaction from its last step, so the update goes through and the message says to run `sudo /usr/share/gc573/install.sh` once the program is closed. On Ubuntu and Mint the update stops instead, and `sudo dpkg --configure -a` finishes it.
- **The driver has no version in `modinfo`.** The DKMS version (`dkms status gc573`) and the package version are 1.0.0.

## Sources

- **HDCP.** The driver makes no HDCP decisions. It was tested with a Roku through an HDCP splitter (ASIN B0CLL5GQXT). Other consoles and streaming boxes are untested.
- **A Roku on an unattended capture rig.**
  - The Roku tested (4850X) ignores the network power-off command and keeps its picture on.
  - After its own automatic power-off it stops answering the network (ECP), so a program can't wake it: someone has to press the remote.
  - For unattended capture, turn off the Roku's automatic power-off.
