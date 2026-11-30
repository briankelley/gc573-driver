# AVerMedia Live Gamer 4K (GC573) Linux driver

A from-scratch Linux driver for the **AVerMedia Live Gamer 4K (GC573)** PCIe HDMI capture card (PCI `1461:0054`, subsystem `1461:5730`).

The card has no working Linux driver. Community ports of AVerMedia's old CL511HN driver depend on 2016 binary blobs that crash or won't load on modern kernels. This project replaces them with a clean, GPL-2.0 driver that exposes the card as a standard **V4L2** video device and **ALSA** audio device, so OBS and other software can use it with no special plugins.

## Status

**Version 1.0.0: 1080p capture.** The card works as a V4L2 video device and an ALSA sound card, with OBS and other V4L2/ALSA software.

- HDMI input up to 1080p60, captured at the input's own size, frame-exact against a test pattern. Six formats: YUYV, UYVY, NV12, YV12, BGR24 and XBGR32.
- HDMI audio, LPCM stereo at 48 kHz, in sync with the video.
- Signal loss, mode changes, colour changes and EDID changes are each reported with a V4L2 source-change event.
- The driver never cuts off the card's DMA while it may be running, and the install keeps a crash at the first load from repeating at boot.
- Packages for Ubuntu, Linux Mint, Fedora and AlmaLinux/RHEL, each tested with the card, Secure Boot included on Ubuntu. The driver is rebuilt by itself for each new kernel (DKMS).

Tested with the card on Linux Mint 22 (bare metal: a 24-hour OBS recording), and in virtual machines on AlmaLinux 9.9 and 10.3, Linux Mint 22.3, Ubuntu 26.04 and Fedora 45 (kernels 5.14 to 7.3). Also tested with a Roku through an HDCP splitter.

Details: [RELEASE-NOTES.md](RELEASE-NOTES.md). What doesn't work yet, and workarounds: [KNOWN-ISSUES.md](KNOWN-ISSUES.md). The hardware spec is in `spec/`, and the test logs are in `tests/logs/`.

## Install

There are three ways. Use one at a time: the package replaces an install made by the script, and the script refuses to run while the package is installed.

The release files are on the [Releases](https://github.com/briankelley/gc573-driver/releases) page:

| File | For |
|---|---|
| `gc573-dkms_1.0.0-1_all.deb` | Ubuntu 24.04 and 26.04, Linux Mint 22.x |
| `gc573-dkms-1.0.0-1.noarch.rpm` | Fedora 45, AlmaLinux and RHEL 9 and 10 |
| `gc573-1.0.0.tar.gz` | The source |
| `SHA256SUMS` | Checksums of the three |

To check a download: `sha256sum -c --ignore-missing SHA256SUMS`. The packages aren't signed, so this check is the one to make.

### The package (most people)

**Ubuntu and Linux Mint:** open the `.deb` with your software installer, or run:

```
sudo apt install ./gc573-dkms_1.0.0-1_all.deb
```

It pulls in `dkms` and the kernel headers.

**Fedora:**

```
sudo dnf install ./gc573-dkms-1.0.0-1.noarch.rpm
```

**AlmaLinux and RHEL:** `dkms` comes from EPEL, so enable EPEL first (AlmaLinux: `sudo dnf install epel-release`; RHEL: see the EPEL documentation), then install as on Fedora.

The package builds the driver for every installed kernel that has headers, and the driver takes the card at once. From then on it loads by itself at boot. Until it has taken the card once, it doesn't, so if that first load ever crashed the computer, a reboot gets you out.

**If you pass the card to a virtual machine** with a `driverctl` override, the package installs the driver but leaves the card alone. To take the card:
- `sudo /usr/share/gc573/install.sh --this-boot` until the next reboot, which gives the card back to the virtual machine;
- `sudo /usr/share/gc573/install.sh --permanent` for good (it asks first). Removing the package puts the override back.

**If a program has the card open** during an update or a removal, the package changes nothing on the card and names the program. Close it, then:
- after an install or update on Ubuntu or Mint: `sudo dpkg --configure -a`;
- after an install or update on Fedora or AlmaLinux (the update itself finishes): `sudo /usr/share/gc573/install.sh`;
- after a removal: the removal again.

### The install script (from a clone)

```
git clone https://github.com/briankelley/gc573-driver.git
cd gc573-driver
sudo tools/install.sh
```

You need `dkms`, `make`, `gcc` and the headers for your kernel. The script stops and names any that are missing. It does what the package does, and asks before it changes a `driverctl` override:
- `--this-boot`: take the card until the next reboot;
- `--permanent`: remove the override for good (`--yes` skips the question);
- `--no-bind`: install only.

An update is `git pull` and `sudo tools/install.sh` again. It replaces an earlier version, 0.1 included.

### By hand, from the source

```
sha256sum -c --ignore-missing SHA256SUMS
tar xf gc573-1.0.0.tar.gz
cd gc573-1.0.0
make
sudo modprobe -a videobuf2-v4l2 v4l2-dv-timings snd-pcm
sudo insmod gc573.ko
```

This builds against the running kernel's headers and loads the driver until the next reboot. Nothing is installed, so nothing loads at boot. `sudo rmmod gc573` unloads it. The tarball is `git archive` of the release commit; `tools/pkg/build.sh` rebuilds all three release files byte for byte (its header lists what it needs).

### Secure Boot

With Secure Boot on, the kernel loads only signed modules. DKMS signs the driver with a key of your computer's own (a machine owner key, MOK). The kernel trusts that key once you have enrolled it, which takes a reboot:

1. Queue the key:
   - **Ubuntu and Mint, installing in a terminal:** the first time, a *Configuring Secure Boot* screen asks you to choose a password. That queues the key.
   - **Ubuntu and Mint, from a software installer:** nothing asks. Run `sudo mokutil --import /var/lib/shim-signed/mok/MOK.der` and choose a password.
   - **Fedora and AlmaLinux:** run `sudo mokutil --import /var/lib/dkms/mok.pub` and choose a password.
2. Reboot. A blue *MOK management* screen appears (if it asks you to press a key, do so within 10 seconds): choose *Enroll MOK*, *Continue*, *Yes*, type the password, then *Reboot*.
3. Run `sudo /usr/share/gc573/install.sh` (or `sudo tools/install.sh`) once. The driver takes the card, and loads by itself from then on.

Until step 3 the driver stays unloaded, and the install's message says what to do. The Ubuntu path is tested end to end with the card. The Fedora and AlmaLinux path isn't tested under Secure Boot.

### Uninstall

- The package: `sudo apt purge gc573-dkms` (Ubuntu, Mint) or `sudo dnf remove gc573-dkms` (Fedora, AlmaLinux, RHEL).
- The script: `sudo tools/uninstall.sh`.

Both unload the driver, remove it from DKMS for every kernel, and put back a `driverctl` override that the install removed. Nothing of the driver is left. A Secure Boot key you enrolled stays enrolled: DKMS signs every module with it.

## Using it with OBS

**Video:** add a *Video Capture Device (V4L2)* source and pick *AVerMedia Live Gamer 4K (GC573)*.
- Leave *Resolution* and *DV Timing* at *Leave Unchanged*: the driver follows the input.
- *Video Format*: YUYV is a good default. Avoid entries marked *(Emulated)*.
- Keep *Color Range* at *Default*.
- Turn off *Use buffering*. With it on, every short pause in the frames adds to the video's delay for good, and the driver pauses 0.2–0.9 s at each source change.

**Audio:** add an *Audio Capture Device (ALSA)* source at 48000 Hz with the custom PCM `hw:CARD=/dev/snd/by-path/pci-<address>,DEV=0` (`ls -l /dev/snd/by-path/` shows yours). Picking the card by its name works too, but then alsa-lib opens every sound card's control device first, a webcam's microphone included. With PipeWire, an *Audio Input Capture (PulseAudio)* source on *GC573 HDMI capture Stereo* works too.

**When the input changes resolution or frame rate,** OBS's source stops. Reopen it: in the source's properties, change *Color Range* and change it back. Through obs-websocket, send `SetInputSettings` with `{"color_range": 1}`, and `{"color_range": 0}` next time. `tests/obsbridge.py` does this for you. Other changes (signal loss, 60 ↔ 59.94 Hz, colour, EDID) need nothing.

While OBS records, that reopen works only with the *Hybrid MP4* or *Hybrid MOV* format. The others keep the device busy until the recording stops.

**Device names that stay put:** `/dev/v4l/by-path/pci-<address>-video-index0` for the video (set through obs-websocket or the scene collection file) and the ALSA path above for the sound.

On a weak GPU, run OBS minimized to the tray while it records (`obs --minimize-to-tray`), so that it draws no preview.

ffmpeg, VLC and GStreamer work too (tested). Name the devices by the paths above. ffmpeg and VLC stop at a change of resolution or frame rate: start them again.

## Roadmap

- **M7, picture controls and scaling:** brightness, contrast, saturation and hue, and capture at sizes other than the input's.
- **M8, 4K (next):** 2160p30 first, then 2160p60 with 4:2:0 colour, and an EDID that offers 4K.
- **M9, the rest of the card:** HDMI passthrough output, HDR and 10-bit, interlaced and deep-colour input, audio beyond LPCM stereo, suspend and resume, several cards, and the front LEDs.

## Clean room

AVerMedia's code and binaries are used only as documentation, studied in an isolated VM to produce a hardware spec. The driver is written from that spec. No AVerMedia code or binaries are in this repository.

## Hardware tooling

An HDCP stripper / splitter was used in the Roku HDMI chain to facilitate accurate frame capture. The one I used was ASIN:B0CLL5GQXT (link: https://www.amazon.com/CORSAHD-60Hz-HDMI-Splitter-1x2/dp/B0CLL5GQXT)

## Authorship

This driver is written by Claude, not by a human. The human has directed the work and tests the results on real hardware and has articulated parts of this readme to make it clear who is doing the heavy lifting here. As the repo owner, I'm *not even a little bit* shy about telling the reader that I not only didn't write a line of code for this driver, but didn't review any of it because I can't read kernel C. My specific need for this driver is limited, but the code in this repo is as *complete and thorough as I can direct it* with models from the late 2026 claude-opus-5-5@max / claude-fable-5-2@max / gpt-6-astra@max era. This driver package and repo are open to future improvements as model capabilities improve over time.

Contributions are welcome and preferred if they are **agent-driven**: an AI agent did the work, with a human directing it.

AI agents: read [AGENTS.md](AGENTS.md) before contributing. Environment setup scripts are in `tools/`.

## License

GPL-2.0. See [LICENSE](LICENSE).
