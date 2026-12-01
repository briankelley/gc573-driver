# Release notes

## 1.0.0 (1080p): draft, not tagged yet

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
  - Packages: `gc573-dkms_1.0.0-1_all.deb` (Ubuntu 24.04 and 26.04, Linux Mint 22.x) and `gc573-dkms-1.0.0-1.noarch.rpm` (Fedora 45, AlmaLinux and RHEL 9 and 10). They depend on `dkms` and the kernel headers, and install from a terminal or a software installer. The one question is the Secure Boot key's password, below.
  - Or from the source: `tools/install.sh` and `tools/uninstall.sh`, or a plain `make` and `insmod`. The source is `gc573-1.0.0.tar.gz`, with `SHA256SUMS` for all three files. `tools/pkg/build.sh` rebuilds them byte for byte.
  - The driver is rebuilt by itself for each new kernel (DKMS).
  - A crash at the first load never repeats at boot. The driver loads by itself only after it has taken the card once.
  - A card passed to a virtual machine through a driverctl override: the script offers three choices (this boot only, permanently, or leave the card alone); the package leaves the card alone and says how to take it.
  - Sound servers and alsa-state that hold the card are released for an update and started again. Another program that holds the card stops an update or a removal, by name.
  - Removal puts back what the install changed, and leaves nothing of the driver.
  - Every path updates an install of 0.1 (`tools/install.sh` before this release).
  - Secure Boot: DKMS signs the driver with the computer's own key, which has to be enrolled at a reboot. On Ubuntu and Mint, an install at a terminal asks for a password and queues the key; elsewhere the message gives the `mokutil` command ([INSTALL.md, *Secure Boot*](INSTALL.md#secure-boot)).

### Since 0.1

0.1 is `tools/install.sh` from the repository before this release. Fixed since:
- `install.sh` now writes its crash records to disk before the first load. Before, a crash in that first load within a few seconds could boot without the no-autoload entry, and the crash would repeat at every boot.
- On Ubuntu and Mint with Secure Boot on and no DKMS key yet, an install at a terminal waited for an answer to a question it never showed. It now asks for the key's password on the terminal.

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

#### The packages

Each package was tested with the card, in the virtual machines above (`tools/vms/pkg-test.sh`; logs in `tests/logs/install/`), installing without a terminal as a software installer does: install, the driver's first load, streaming, a reboot, reinstall, a program holding the card (an update and a removal stop and name it), removal and purge leaving nothing, updates over 0.1 (by the package and by `install.sh`), a card kept for a virtual machine by a driverctl override (this boot only, permanent, and over 0.1), an install interrupted in its first load (after the reboot the driver stays off and the package's retry leaves the card alone), and a card the driver has given up on (removal refused until a reboot).

| Package | Distribution | Kernel | dkms | Steps passed |
|---|---|---|---|---|
| `.deb` | Ubuntu 26.04 | 7.0.0-44 (also built for 7.0.0-43 and 6.18.65) | 3.2.2 | 20 of 20 |
| `.deb` | Linux Mint 22.3 | 6.14.0-37 (also built for 6.17.0-14) | 3.0.11 | 20 of 20 |
| `.rpm` | Fedora 45 | 7.3.4-300.fc45 | 3.4.4 | 19 of 19 |
| `.rpm` | AlmaLinux 9.9 | 5.14.0-741.26.1.el9_9 | 3.4.4 (EPEL) | 19 of 19 |
| `.rpm` | AlmaLinux 10.3 | 6.12.0-264.20.1.el10_3 | 3.4.4 (EPEL) | 19 of 19 |

Ubuntu 24.04 is covered by Linux Mint 22.3, which is built on it. The `.deb` runs also installed the package through PackageKit, the service behind software installers. On Fedora and AlmaLinux, `dkms` loads a module as soon as it has installed it; a plain DKMS package there made the driver's first load itself, without the crash guard (`tests/pkg-control`, the control runs in the same logs). The packages make that first load themselves, with the guard in place.

The `.deb` was also tested under Secure Boot (Ubuntu 26.04, `tools/vms/pkg-sb-test.sh`): through PackageKit, at a terminal, and with a preseeded password; the key's enrollment at the MOK manager after a reboot; then the first load, streaming, a reboot and the removal. All 11 steps passed.

### Not in 1.0

- **4K, HDR, scaling and picture controls:** planned next. 4K comes first.
- **Interlaced and deep-colour input, and audio beyond LPCM stereo at 48 kHz:** later work.
- **Suspend and resume:** sleep is refused while capturing. A suspend and resume with the card idle is untested on bare metal (see *Known issues*).
- **HDMI passthrough output, the front LEDs, and more than one card:** later work.

See [KNOWN-ISSUES.md](KNOWN-ISSUES.md).
