# How the GC573 driver was tested

A capture driver runs inside the kernel, with a card that writes straight into the computer's memory, so a bug can do more than drop a frame. It can freeze the machine or corrupt memory. So 1.0 was tested with the card itself, with a live HDMI signal, on bare metal and on every kernel it claims, and every test's result is a committed log you can read.

**At a glance**
- **784 log files** in `tests/logs/`. Most are from runs with the real card; the rest are builds on every kernel and offline checks of the test tools themselves.
- **8 kernels, 6 distributions:** Ubuntu 24.04 / Linux Mint 22 on bare metal, plus AlmaLinux 9.9 and 10.3, Linux Mint 22.3, Ubuntu 26.04 and Fedora 45 in virtual machines, with kernels from 5.14 to 7.3.
- **A 24-hour recording** in OBS on bare metal: 1,033 forced source changes, all recovered, and 5,184,039 frames, none late.
- **A real HDCP source:** a Roku, through an HDCP splitter.
- **Every package, on every distribution it targets,** installed, upgraded, removed and rebooted with the card, Secure Boot included.

## The rigs

**Bare metal:** an Intel x86_64 workstation running Ubuntu 24.04 / Linux Mint 22 (kernel 6.8, NVIDIA GT 710). The GPU's second output is cabled to the card's HDMI input. That gives the tests a source they control completely: modes, frame rates, colour formats, signal on and off, and EDID hot-plugs. A test pattern carries a frame counter, a flash and an audio burst, so every captured frame and every audio sample can be checked exactly.

**Virtual machines:** one per distribution version, with the card passed through to it (VFIO). A crash there takes down a VM, not the host. That's where new code ran first.

| Virtual machine | Kernels tested with the card |
|---|---|
| AlmaLinux 9.9 | 5.14.0-741.26.1.el9_9 |
| AlmaLinux 10.3 | 6.12.0-264.20.1.el10_3 |
| Linux Mint 22.3 | 6.14.0-37 (HWE), 6.17.0-14 (Ubuntu 24.04's 6.17 HWE) |
| Ubuntu 26.04 | 7.0.0-44, 6.18.65 (the mainline 6.18 LTS) |
| Fedora 45 | 7.3.4-300.fc45 |
| Ubuntu 24.04 (the development VM) | 6.8.0, plus a debug build of 6.8.12 |
| Ubuntu 26.04 with Secure Boot | 7.0.0-44 |

**The debug kernel:** 6.8.12, built with the kernel's own bug detectors switched on: kmemleak (memory leaks), lockdep (locking mistakes), KASAN (memory corruption), UBSAN (undefined behaviour), DMA-API debugging (misused DMA mappings), atomic-sleep checks, and fault injection (allocations made to fail on purpose). 36 runs of the suite went through it.

**A Roku:** a real streaming box through an HDCP splitter. It's the setup the driver was built for: a program driving OBS to watch an app running on the box.

## What was tested

**The regression suite** (`tests/run.sh`, 30 cases in `tests/cases/`), run in the virtual machines:
- Bring-up:
  - the probe;
  - load and unload ×50;
  - the chip IDs on the card's I2C buses;
  - HDMI bring-up and EDIDs;
  - the DKMS build.
- Video:
  - capture in every format;
  - `v4l2-compliance`;
  - stress;
  - buffers returned on every path;
  - ioctl limits;
  - DMA channels disarmed.
- Audio:
  - capture;
  - unbinding while a sound program holds the card.
- Failure paths:
  - fault injection;
  - surprise removal;
  - a probe that fails or is cut off partway through;
  - I2C chips that stop answering;
  - a DMA stop that can't be confirmed (the "dead card" path, where the driver must leave the card alone rather than risk freezing the host);
  - system sleep refused at each layer.

**Live input** (`tests/live.sh`, with the test pattern), on bare metal and in the VMs:
- **Exact capture:** 1080p60, 1080p59.94 and 720p59.94, frame by frame. Every source frame arrives once, in order, with the right pixels in every format.
- **Every mode the card's EDID offers**, and 50 relocks between 60 and 59.94 Hz.
- **Source changes while streaming:** signal loss, resolution, frame rate, colour format and range, EDID changes and hot-plugs, and brief detours through other timings.
- **Audio:** channel order, sample rate against the system clock, no gaps or overruns, and A/V offset and drift measured from the flash and the burst.
- **100 source sleeps in a row**, and 50 driver reloads with the source active.
- **Programs:** OBS (by hand and through obs-websocket), ffmpeg, VLC and GStreamer, each checked from its own recording.
- **Simulated receiver faults**, to test the driver's recovery paths, including a source that stops its picture but keeps its HDMI clock running.

**Soaks:**
- **24 hours on bare metal:** OBS recording the whole time, with a source change every 3 minutes, rotating through resolution, frame rate, EDID changes and signal loss.
  - Every change recovered.
  - The recording has every frame, with no interval over 1.5 frame periods.
  - The driver's memory came back to zero, and the kernel log was clean.
- **30 minutes on each of the 7 distribution kernels:** the same rotation without OBS (171 checks each), plus the dead-card and cut-probe cases, each followed by a reboot.
- **2 hours in the development VM** in an earlier milestone, and **30 minutes on the debug kernel**, with no leak and no kernel warning.
- **30 minutes on the Roku:** OBS recording through hot-plugs, device reopens and the Roku's own power-off.

**Install and packages** (`tools/vms/install-test.sh`, `install-card-test.sh`, `pkg-test.sh`, `pkg-sb-test.sh`), with the card:
- the `.deb` on Ubuntu 26.04 and Mint 22.3, and the `.rpm` on Fedora 45 and AlmaLinux 9 and 10;
- fresh install, the first load, streaming, a reboot, reinstall, upgrades from 0.1, removal and purge leaving nothing behind;
- a program holding the card, a card passed to a virtual machine, an install crashed during the driver's first load, and a dead card;
- the `.deb` under Secure Boot, with the key enrolled at the boot screen.

**The code itself:**
- the build with every warning on (`W=1`), zero warnings, on every kernel;
- the kernel's style checker (`checkpatch --strict`), clean;
- the static analysers `sparse`, `smatch` and Coccinelle (72 semantic checks).

## How the tests keep themselves honest

- **Every bug fix ships with a test that failed before the fix.** The log of that failure is committed next to the passing one.
- **Every change to a test's pass/fail rule comes with negative controls.** Inputs that must fail are shown to fail, and deliberately broken copies of the rule are shown to be caught. For example, the rule that tolerates one known kernel warning has 60 such checks.
- **The tests don't trust the test source either.** When a frame looked wrong, the logs say whether the source or the driver was at fault, and how that was decided.
- **Failures are kept, not rerun away.** Each one is explained in the logs or listed in [KNOWN-ISSUES.md](KNOWN-ISSUES.md).
- **Card safety is part of the test procedure.** A card with DMA running is never cut off. Before any VM shuts down or the card moves, a check confirms the card is idle.

## Reading the logs

- `tests/logs/<date>_<kernel>.log`: a regression-suite run.
- `tests/logs/<date>_<kernel>_live.log`: a live-input run, with its `-events.log` of every change to the input.
- `tests/logs/matrix/`: builds on every kernel.
- `tests/logs/install/`: the install and package tests.

Each line starts `RESULT <check> PASS|FAIL|SKIP` with the numbers behind it, and each run ends with a `SUMMARY`. `tests/README.md` describes every case and how to run the suite.
