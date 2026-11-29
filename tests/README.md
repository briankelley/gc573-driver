# tests/

Regression suite for the GC573 driver. Runs on the machine that holds the card:
the `gc573-dev` VM during bring-up, the host only for release validation.

## Run
- From the host: `tools/vmbuild.sh test [CASE...]` syncs, builds (W=1, zero
  warnings), runs the suite in the VM as root, and saves the log as
  `tests/logs/<UTC stamp>_<kernel release>.log`.
- On the target: `sudo tests/run.sh [CASE...]` with `gc573.ko` built in the
  repo root.
- Env: `GC573_ITER` (load/unload cycles, default 50), `GC573_I2C_ROUNDS`
  (`04-i2c-reads` rounds per reader, default 200), `GC573_INPUT` (HDMI input
  source and mode for the log, default `none`), `GC573_KO` (module path).
- The no-input cases (`10`, `12`, `13`, `14`, `15`, `17`) take the HDMI input
  away first (`gc573_input_off`: `VIDIOC_S_EDID` with 0 blocks, then no lock
  for 1 s), so the suite runs with the loopback source on or off. Live-input
  checks are in `live.sh` (below).
- Leak, lockdep, KASAN and DMA-API gates need the debug kernel
  (`6.8.12-gc573dbg`); on other kernels the kmemleak result is SKIP. So do
  the sanitizer and fault-injection gates (UBSAN, `18-fault-inject`: SKIP
  without failslab and fail_page_alloc).
- `GC573_KLOG_LINES` (default 1000): a case kernel log longer than this is
  printed as its first and last 400 lines plus every line between that
  matches `KMSG_BAD` or `KMSG_DRV_BAD` or says `LOST` (at most 200, then a
  count). The check always reads the whole log.

## Case format
- `cases/NN-name.sh`: bash, run as root in numeric order, sourcing `lib.sh`.
- Exit 0 = PASS, 77 = SKIP, anything else = FAIL. Print what was checked.
- A case must leave the module unloaded (`run.sh` unloads it if not).
- `alsa-state.service` (EL9: alsactl keeps every card's control node open,
  and so the module loaded) is stopped for the run and started again at its
  end; without that, run.sh's first unload fails "Module gc573 is in use"
  (`logs/20261129-034104_5.14.0-741.26.1.el9_9.x86_64.log`).
- A desktop's PipeWire (WirePlumber) does the same unless a udev rule
  keeps it off the card (gc573-dev's `90-gc573-pulse-ignore.rules`,
  `tools/devvm/user-data.in`). Where WirePlumber runs and no such rule
  exists (gc573-mint223), run.sh puts the same rule in `/run/udev/rules.d`
  for the run. Then udev re-reads the sound devices and WirePlumber
  restarts for each of its users, which makes it let go of the card. At
  the end the rule goes and WirePlumber restarts again. Without that,
  the first unload fails in the same way
  (`logs/20261129-074014_6.14.0-37-generic.log`).
- `run.sh` marks the kernel log before each case and fails the case if its log
  holds a kernel warning, oops, KASAN/UBSAN, lockdep, atomic-sleep or DMA-API
  report, or a driver error/timeout/MISMATCH message (`KMSG_BAD`,
  `KMSG_DRV_BAD` in `lib.sh`). A case that provokes such a message on
  purpose appends a regex for it to the file `$GC573_KMSG_ALLOW`; matching
  lines are logged as expected instead. A kernel warning's report ("cut
  here" to "end trace") is allowed whole, its call trace and registers
  too, when its `WARNING:` line matches an allowed regex that itself names
  `WARNING:`; otherwise each of its lines is checked.
- One kernel warning is the kernel's own, not the driver's, and is allowed
  only in the steps that refuse a system sleep at gc573-sleep's prepare on
  purpose (case 22's backstop step, case 31's three backstop steps; a case
  names them with `kmsg_prepare_fail_step`, by the text of their
  `kmsg_mark`). It comes on kernels with upstream 35e4a69b2003f and
  12ffc3b1513e but not a8d51efb5929 (EL10's 6.12.0-264.20.1:
  `logs/20261129-064222_6.12.0-264.20.1.el10_3.x86_64.log`). There, a
  device's failed prepare logs `WARNING: ... at kernel/power/main.c:N
  pm_restore_gfp_mask` from `dpm_resume_end()` in
  `suspend_devices_and_enter()`: the GFP mask is restored without a
  restrict. The driver's normal refusal, by its PM notifiers, comes before
  any prepare and logs none. `kmsg-blocks.awk` (through `lib.sh`'s
  `kmsg_judge`) allows the report whole, as INFO kernel-known (and a NOTE
  in the summary), only when all of these hold:
  - the step's window, from its mark to the first `PM: suspend exit`, has
    one sleep entry, gc573-sleep's refusal, the PM core's -16 for it and
    "Some devices failed to suspend", and no other device's failed
    prepare;
  - the warning is that one, with RIP `pm_restore_gfp_mask`, and its call
    trace (reliable frames) is `dpm_resume_end`, `suspend_devices_and_enter`,
    then only the sysfs write's frames, with no module's frame;
  - it is the window's first, and the resume after it is normal: no fail,
    error or `returns -N` line before `PM: suspend exit`.
  The same warning anywhere else, a second one, and every other warning
  still fail the case.
- No DMA stop may stay counted (debugfs `gc573/stops`, the driver's count of
  stops whose verdict is not in, which refuses every system sleep while it
  is above 0; re-review of 5ec1a5a, R3): `gc573_unload` (`lib.sh`) reads it
  before each unload, and `run.sh` after the case when the module stays
  loaded; any count above 0 fails the case, with when it was seen.
- A case with the header line `# gc573-run: last` runs after all the
  others (`22-stop-fault`, `27-no-answer-dead`, `30-probe-entry`): it leaves the card dead
  until reboot (a stop the card did not confirm: the memory kept, bus
  mastering on, no driver, the module held, the card in the parameter
  `dead_cards`). Once a case has left the card dead, the cases after it
  SKIP, the module stays loaded, and a new suite refuses to start
  (exit 2) until a reboot. So each such case runs alone for its other
  choices (`GC573_TEST_STOP`, `GC573_TEST_NOANSWER`, `GC573_TEST_ENTRY`, which
  `tools/vmbuild.sh` passes on), and every one is followed by a reboot of
  the VM: `tools/devvm/dbg-boot.sh` reboots only once
  `tools/vms/card-idle.sh` says the card is idle. Under DMA-API debug a
  new suite also refuses to start while the card's device has DMA
  mappings and no driver.
- A case with the header line `# gc573-run: named; REASON` (`29-intx`)
  runs only when it is named (`tests/run.sh 29-intx`). The default suite
  lists it as SKIP, with REASON.
- Any use of the card's INTx is followed by a reboot (of the VM; on bare
  metal, of the host) before anything else runs on the card. That means
  a probe that took INTx: `exp_intx=2`, `exp_intx=1` without MSI, or a
  module from before the MSI-only default (6fc0e29) whose MSI request
  failed, as in a failing-before run. In `gc573-dev`, after such a use
  the card went on signalling INTx after later loads with MSI, until the
  reboot's reset. The host's line stormed (`irq 16: nobody cared`,
  `Disabling IRQ #16`) whenever the guest then went about a second
  without MSI, at an unload too (`logs/20261127-075711`,
  `spec/open-questions.md` #43).
- `run.sh` follows each case's kernel log while it runs
  (`tests/kmsg-tail.py` into a file, exported to the case as
  `GC573_KLOG_FILE`), so the log is complete even when the case writes more
  than dmesg's ring buffer holds (`18-fault-inject`). A log that is not
  complete fails the case (`kernel log INCOMPLETE`): the ring overran the
  follower (`LOST` lines), or, without python3, dmesg no longer has the
  case's mark.
- `run.sh` pauses kmemleak's automatic scan, reports and clears old leaks,
  and checks once after the last case: any unreferenced object fails the
  `kmemleak` result. kmemleak only reports an object after two consecutive
  scans found it unreferenced and unchanged, so every check scans twice
  (`kml_reset`, `kml_report` in `lib.sh`); a single scan reports no new leak.
  A case that injects a failure the kernel itself leaks after (not the
  driver) lists that leak in `$GC573_KMEMLEAK_ALLOW`, one line per task:
  comm, pid, size, and two functions that follow each other in the
  object's backtrace (tab-separated, then the reason). Such an object is
  printed as allowed, with its reason, and does not fail the result.
- DMA-API debug prints every error while the suite runs (`all_errors`, put
  back after it). A case's error count must rise by exactly the errors its
  log reports and allows; `debug-checkers`: lockdep must still be on
  (`debug_locks=1`) and the error count risen by no more than the cases
  allowed. Its FAIL names each checker that reported or is off, and
  for lockdep the case during which it turned itself off (at its first
  report, or at a taint that makes it unreliable, such as a KASAN
  report's); that case's log says so too.

## Log
Header: date, kernel, debug options, card IDs, module srcversion, source rev,
input. Per case: case output, its kernel log, `RESULT <case> PASS|FAIL|SKIP`.
Footer: kernel, card firmware (FPGA VERSION), input, all results, `SUMMARY`.

## Cases
| Case | Gate | Checks |
|---|---|---|
| `00-kmemleak-selftest` | harness | builds `kmemleak-canary/` (8 x 128 B leaked at load, 0xa5 fill); the suite's report step must list them; SKIP without kmemleak |
| `01-probe` | M0 | binds, MSI, FPGA VERSION logged, INT_ENABLE 0 after remove; setting `exp_stop_fault`, `exp_stop_domains`, `exp_probe_armed` and `exp_intx` (to their defaults) taints the kernel each time (fix review N7, delta review D1, D13); MSI only by default (`spec/open-questions.md` #43): with MSI disallowed for the device (sysfs `msi_bus` 0) the probe refuses the card with `MSI unavailable: INTx is untested on this card (exp_intx=1 allows it)` and requests no IRQ, INTx neither; with `msi_bus` 1 it binds with MSI again |
| `02-load-unload` | M0 | 50 load/unload cycles; each probe binds, logs VERSION and reads both chip IDs OK; each unload leaves bus mastering on (final review F1: the driver never turns it off) and the PCI enable count at 1, 2 while bound (the driver's own enable, taken once, so the count does not grow) |
| `03-chip-id` | M1 | bus 1 chip IDs: 0x90 `54 49 05 68`, 0x58 `54 49 63 66`; no I2C adapters by default, bus 1's alone with `i2c_bus1=1`, buses 0 and 2 alone with `i2c_bus02=1` |
| `04-i2c-reads` | M1 | with `i2c_bus1=1`: 2 parallel readers x 2000 read-only ID transfers via i2c-dev (`i2c-id-reads.py`), every byte checked, one IRQ per transfer (the driver's own transfer count read just before and after the interrupt count, in one process); plain read refused before hardware |
| `06-hdmi-bringup` | M3 | probe log: both chip IDs, the IT6805 factory trim, the splitter reference clock; EDID in both RAMs; `GC573_POLL_SECS` (default 5) of polling at >= 10 polls/s without I2C errors, retries, resyncs or poll errors (debugfs `hdmi`); with or without a source |
| `07-hdmi-edid` | M3 | `VIDIOC_G_EDID`: 256 bytes, LNX 0x5730 "GC573 Linux"; `edid-decode --check`: PASS, no warnings; `VIDIOC_S_EDID`: another serial number reads back, 3 blocks give E2BIG, the default restores, 0 blocks leave no EDID; SKIP without edid-decode |
| `05-dkms-build` | M0 | `dkms add` + `build` (never install) of a copy under a throwaway package name, for the running kernel |
| `10-video-capture` | M2 | no input, 6 formats x 120 frames at the default 1080p60, then 6 formats x 30 frames at every DV timing the default EDID offers (saved with `gc573-cap -t` before the EDID is cleared, swept with `-T @FILE`): every 32-byte block of every plane overwritten after a per-queueing pattern fill (`gc573-cap -p`); no sequence gaps; cadence mean 16.6-16.75 ms, every interval within half a period (8.4-25 ms: a lost or doubled frame fails); logs FPGA input registers 0x1004-0x1010 |
| `11-v4l2-compliance` | M2 | `v4l2-compliance -s`: 0 failures; SKIP if not installed |
| `12-video-stress` | M2 | `GC573_CYCLES` (default 100) start/stop cycles over the 6 formats with REQBUFS each cycle; underrun (all buffers held 500 ms, then requeued) and 1-buffer streaming, fully overwritten frames; I2C bus 1 IDs afterwards (i2c-dev, `i2c_bus1=1`) |
| `13-video-unbind` | M2 | unbind while streaming with mapped buffers: stream stops, unbind < 5 s, application exits; rebind probes and streams |
| `14-exp-slot-bits` | exp. | open question 8 result check via `exp_slot_mode` 1-5: ch0 CH_CTRL (run, slot-valid bits) gates all channels; ch1/ch2 CH_CTRL, even 0, has no visible effect |
| `15-video-returned-buffers` | M2 fix | `gc573-cap -R`: `GC573_RB_QBUFS` (default 6000) QBUFs at random points of the frame (NV12, 3 buffers, each dequeued buffer pattern-filled and held 0-20 ms): no DMA into a dequeued buffer, no completion for an unarmed slot |
| `16-probe-fail-hpd` | M3 review | a probe that fails after the HDMI chips came up (bpftrace overrides `gc573_video_init()` with -ENOMEM) leaves GPIO bit 2, the IT6805-side HPD, low (read through `resource0`); before that: bit 2 high while bound, low after a normal unbind. SKIP without bpftrace or function error injection |
| `18-fault-inject` | security review | debug kernel (failslab, fail_page_alloc, the stacktrace filter; SKIP without them). `gc573-fault` fails the N-th fault point of its own task (fail-nth), N = 1, 2, ... until the operation has no N-th point; only points with module code in the top 32 frames count (the filter from `_etext` up), none in the reject range there: in the load and bind sweeps ACPICA's text, by name in `/proc/kallsyms` (a probe runs it; a failure there can break ACPI's namespace for the boot, `logs/20261127-064813`), in the ioctl sweeps and the random cycles dma-debug's text, the span of its `debug_dma_*` and `dma_debug_*` symbols (a failure in its own allocations turns DMA-API debug off for the boot, `logs/20261127-083556`). First a load without a fault and an unload, so that the device's state is the driver's own: before any probe it is the boot's (bus mastering on in `gc573-dev`), which a failure before the probe leaves as it is (load n=1 in `logs/20261127-075711`). Load: `finit_module` (with `i2c_bus1=1 i2c_bus02=1`, so the I2C adapters' paths count; the later sweeps use that load) with every point to `GC573_FI_LOAD_FULL` (60), then every `GC573_FI_LOAD_STRIDE`-th (10). Bind: every point of the probe (`GC573_FI_BIND_FULL`, `GC573_FI_BIND_STRIDE`). After each: bound and a capture and audio read pass, or nothing of the device left (video node, sound card, debugfs directory, I2C adapters, IRQ, MSI vectors), the PCI enable count at 1 and bus mastering on (final review F1: the driver's own enable, kept from the first probe on, and bus mastering never turned off). The ioctls with the input off: open, REQBUFS, S_FMT, STREAMON, S_EDID, the PCM's open and hw_params; after each failure the step clean, a short stream, the driver's memory at 0. Random: `GC573_FI_CYCLES` (20) bind/capture/EDID/audio/unbind cycles with `GC573_FI_PROB` (5) % of the points under gc573's text failing in any task, except in the unbind and the bind (their remove and probe run ACPICA; the bind sweep has every probe point). Fails on a warning, oops, KASAN/UBSAN or lockdep report, a hung task (`hung_task_timeout_secs` 30; an operation over 120 s), a debugfs or sysfs name already present, a driver error that is not the injected -ENOMEM, an incomplete log. Each step's kernel log is checked after its unload or unbind, up to a mark the check writes. Every injected failure is printed with its stack (verbose 2, not rate-limited), and what a failure's own stack in the same step explains is allowed, each line alone and at most once per failure: `remove_proc_entry()`'s warning (from `unregister_irq_proc()`) for an entry of `/proc/irq/N` after a failure in `register_irq_proc()`, which ignores its failures (the kernel's fault, not the driver's); the probe's `error -EBUSY: cannot map BAR0` after a failure in `__request_region()` under the PCI core's region request, which gives -EBUSY when its allocation fails; the probe's `cannot allocate the interrupt vector` after a failure under `pci_alloc_irq_vectors()`, for which the MSI core gives -ENODEV or -ENOSPC (MSI only: the probe does not try INTx); the probe's `error -EINVAL: cannot register sound card` after a failure in `dev_set_name()` under `snd_ctl_create()` or `snd_pcm_new_stream()`, which ALSA ignores until `device_add()` fails on the nameless device; the probe's `error -EINVAL: cannot register video device` after a failure in `dev_set_name()` under `__video_register_device()`, which videodev ignores the same way; after a failure under `devtmpfs_create_node()`, a failed smoke while bound and sound nodes made directly in `/dev`: `device_get_devnode()` falls back to the bare name when the class's devnode name cannot be allocated, and `device_add()` ignores the node's failure (the case names them in a NOTE and, in a VM, removes them); for the kmemleak check, after a failure in `device_register()` inside `__video_register_device()`, that task's 8-byte video device name (`dev_set_name()`), which videodev leaks there (no `put_device()`, `v4l2-dev.c` lines 1040-1044 in 6.8). With a NUMA node the probe runs on a worker, out of fail-nth's reach: SKIP with a note |
| `19-surprise-remove` | security review | `GC573_REMOVE_ITER` (3) rounds: sysfs `remove` while `gc573-cap` (NV12, pattern check) and `gc573-aud` stream and two holders keep the video node and the ALSA control node open. The removal returns within 20 s with the files still held (else the holders are killed and the case fails), the device directory is gone, both tools exit with an error within 10 s, the holders' QUERYCAP and CARD_INFO get ENODEV (or EIO) and they close; `rescan` binds it again within 10 s with its nodes, a capture and an audio read pass, the driver's memory is 0. `hung_task_timeout_secs` 30 |
| `20-ioctl-limits` | security review | no input. SOURCE_CHANGE subscriptions (F2): id 0 subscribes, ids 1 and 0xffffffff fail with EINVAL, the control event subscribes. CREATE_BUFS (F1): the current size and 8294400 bytes (1920x1080 XBGR32) succeed, a byte more and 64 MiB fail with EINVAL; driver memory 0 after. In a `GC573_MEMCG_MB` (48) MiB memory cgroup, `nobody` with the node's group asks for 16 buffers of 8294400 bytes: it holds no more than the limit (fewer buffers, or ENOMEM), the cgroup is charged for what it holds, nothing is OOM-killed (`memory.events` oom_kill 0), driver memory 0 after (SKIP of that part without the cgroup v2 memory controller). `tests/gc573-sec.c` issues the ioctls |
| `21-i2c-bus1-policy` | security review | F8, through i2c-dev on bus 1 (`i2c_bus1=1`, `tests/i2c-xfer.py`): reads of 0x37 (DDC/CI) and 0x50 (EDID) fail with EPERM and the IT6805 ID still reads 54 49 05 68; only then writes to 0x37 and 0x50, which fail with EPERM too. A write of IT6805 0x0f = 1 (another bank) between the driver's sequences: debugfs hdmi `resyncs` goes up and the IT6805 is back in bank 0 0.5 s later |
| `22-stop-fault` | security review | F4, fix review N1, N6, N7, with the test parameter `exp_stop_fault` (setting it taints the kernel), no input; runs last and leaves the card dead until reboot. The parameter never stops a DMA itself: the stop is carried out and confirmed, and only then counted as failed (spec/pci.md). `GC573_TEST_STOP=streamoff` (default): STREAMOFF from `gc573-sec stopoff`, counted as without INT bit 0 and domain 0 reset; `teardown`: an unbind while video and audio stream, the teardown's check counting the audio DMA as still on, with `power/control` at auto from before the unbind (final review F4); `wakeup` (final review F2, F4): an unbind of the idle card with bit 6 (its stop starts 2 s late) and bit 2, `power/control` at auto from before it, and a system sleep (`pm_test` freezer) started in those 2 s, which the notifiers let through (no stop has begun): the death must stop it (the driver's wakeup event, which the freezer checks), so the write fails and the freezer never completes (SKIP without `pm_test`); `sleep` (delta review D4): the streamoff part with bit 4, which holds the failed stop for 2 s under the video lock, and a system sleep (`pm_test` freezer) started inside the hold (its `suspend entry` line between the hold's and the failed stop's), which the driver must refuse for the failed stop although the stream is off by then (SKIP without `pm_test`); `audio` (D6): an audio capture with bit 5 (a confirmed audio stop counted as without INT bit 4 and the DMA still on), stopped and held open 8 s before the close (`gc573-aud -H`, the driver syncs the stop at the close): a system sleep (`pm_test` freezer) in between must be refused for the stop not confirmed (by the card's notifier, or the module's for a stop whose verdict is not in), and the close must leave the card dead, 12 KiB kept (SKIP without `pm_test`). First the kernel log must say the stop was confirmed and BAR0 must read idle (VIP_CTRL output and DMA_RUN audio off), or the case stops there: no unbind, and no reboot. Then the failed stop's line, the size of the DMA memory kept until reboot, bus mastering still on (PCI_COMMAND bit 2), the card in `dead_cards`; streamoff: debugfs `dma_dead 1` and `mem kept` above 0, LOG_STATUS, G_EDID and S_EDID fail with ENODEV, REQBUFS 0 works, no video or audio stream starts; teardown: the unbind finishes and both programs end. After the unbind: the device still enabled with bus mastering on, the module not unloadable, no bind (ENODEV), with `power/control` at auto the card still runtime active (delta review D9c: its port cannot suspend under it), INTx disabled (PCI_COMMAND bit 10, D14), system sleep refused (`pm_test` freezer), and with the notifiers bypassed (`exp_pm` bit 0) refused by the sleep backstop alone (`pm_test` devices: `gc573-sleep`'s refusal for the dead card, no device's suspend; re-review of 5ec1a5a, R2). streamoff: a remove and rescan gives a new device, refused by the driver's record. It refuses a module whose `exp_stop_fault` is of the older kind, which turned bus mastering off under a running DMA |
| `23-channel-disarm` | security review | F4, no input: after a YV12 and an NV12 stream, and during and after a YUYV stream, the ch1/ch2 CH_CTRL values last written (debugfs) are 0; every stream pattern-checked |
| `24-unbind-alsa-held` | security review | F6: two processes hold the ALSA control node and the capture PCM; the unbind finishes within 20 s with them still running; once they close, the module references go to 0 and gc573 unloads |
| `25-card-release` | security review | F6, F7, fix review N3, N4, N5: `tools/card-release.sh` (synced by `tools/vmbuild.sh`) with gc573 loaded (`i2c_bus1=1`). `gc573_release --yes` refuses (status 1, the card still bound, the holder named) an i2c-dev holder of bus 1, an ALSA control holder, one that opened the node through a private bind mount, one whose comm is `wireplumber`, and one running another executable mounted over `/usr/bin/pipewire`; the desktop's WirePlumber is PipeWire; a regular file named `/dev/snd/controlC*` on a private tmpfs is no holder, nor is a file named `x<newline>1 /dev/videoN`; a video holder with escapes in its comm is named without control characters. `gc573_vfio_user` (a fake sysfs dir, the video node standing in for the VFIO device node) finds its holder 100 times out of 100 under /proc churn with a 20000-name command line, in a shell with `set -euo pipefail`. An i2c-dev node in flight in a unix socket: status 3 after 10 s, the unbind counts as pending (by its recorded writer, and without it from the card's MSI vectors), a second release refuses at once, nothing pending once the holder ends. Each release is bounded: after 30 s the case kills the holder and fails |
| `26-no-answer` | fix review | N2, with the test parameter `exp_mmio_ones` (setting it taints the kernel): register reads all-ones from a point of the probe on. 2, for 1.5 s after bus mastering: the probe waits and says so ("answers again, N ms"), the card works; the unbind before it leaves bus mastering on (final review F1). Mode 1 after an unbind leaves the card dead since the delta review's D1: `30-probe-entry` (`GC573_TEST_ENTRY=ones`) |
| `27-no-answer-dead` | fix review | N2, the `exp_mmio_ones` modes that leave the card dead until reboot, the card itself idle; runs last. `GC573_TEST_NOANSWER=3` (default): all-ones for 25 s after bus mastering, the probe gives up after 20 s; `4`: for good from that check, the FPGA init stops at the DDR check and the unwind's stop is not confirmed; `1`: from the probe's start, at the first probe of a boot (loaded with `exp_mmio_ones=1`; SKIP if bus mastering is off by then; nothing loaded unless BAR0 reads idle first): the card does not answer to the driver, so the probe's decision at its start leaves it dead at once, nothing written and bus mastering on (final review F1: its `probe entry` line). Each: the memory the card was given kept (3, 4: 12 KiB, the dummy list and audio buffers; 1: none given), bus mastering on and the device still enabled, the card in `dead_cards`, the module not unloadable, no bind (ENODEV), runtime active with `power/control` at auto (D9c), INTx disabled (D14), system sleep refused (`pm_test` freezer), BAR0 (read past the driver) idle |
| `28-sleep-guard` | fix | system sleep while the card streams: for a driver without PM callbacks the PCI core turns bus mastering off at a suspend (spec/pci.md). With `/sys/power/pm_test` at `freezer` (the notifiers run, the tasks freeze for 5 s and thaw; no device sees a suspend): `freeze` refused, with the driver's line, while a video stream and while an audio stream runs; with the card idle it goes through, and then a pattern-checked capture and an audio read work. No stop left counted (re-review of 5ec1a5a, R-F2-leak): after 20 audio streams started, stopped and closed, and one stopped and started every 0.5 s for 5 s, debugfs `gc573/stops` reads 0, and while a dropped stream is held open (`gc573-aud -H`) it reads 0 too and a sleep goes through. A stop whose count INT bit 4 leaves alone (`exp_pm` bit 4, R3: INT bit 4 lost, the DMA off), held open after the drop: counted, then 300 ms on the sleep's notifier finds DMA_RUN without the audio DMA and ends the count (its line, debugfs `audio` `stop_settled` + 1), the sleep goes through, 0 after the close. Then (final review F2, F4) an unbind with `exp_stop_fault` bit 7, which holds the teardown stop's verdict 2 s once the stop is done (confirmed), `power/control` at auto from before it: within the hold the card is runtime active, and a sleep is refused by the driver for the stop not confirmed yet; the unbind ends with the card not dead, bus mastering on, the enable count 1. SKIP without `pm_test` or the `freeze` state |
| `29-intx` | fix | INTx with MSI off (the test parameter `exp_intx=2`), no input. By default the driver takes MSI only; `exp_intx=1` allows the fallback to INTx, which is untested on the card (`spec/open-questions.md` #43). Loaded with `exp_intx=2`, then again after an unbind and a bind: `using INTx, irq N` (N the sysfs `irq`), no MSI vector, MSI Enable off, an IO-APIC line in `/proc/interrupts` with gc573 on it; the bus 1 chip IDs (its transfers complete by interrupt); YUYV and NV12, 120 frames each with `gc573-cap -p`, while 5 s of audio run: every block overwritten, no gaps, cadence as in `10-video-capture`, audio at 48 kHz +- 0.1 %, no overrun, a period every 10 ms; the line's count up by at least the frames and periods, at most 1 % unhandled (`/proc/irq/N/spurious`). No gc573 IRQ after the unbind and the unload, MSI again without the parameter, no `nobody cared` or `Disabling IRQ`. SKIP without an INTx pin or the alsa-lib headers. Bare metal only, with the user present: not in the default suite (`# gc573-run: named`), and SKIP in a virtual machine (`systemd-detect-virt --vm`, or the CPU's `hypervisor` flag). In `gc573-dev` every INTx bind failed its I2C transfers, and the line stormed in the guest (`irq 22: nobody cared`) and on the host (`irq 16: nobody cared`, `vfio_intx_handler`, `Disabling IRQ #16`; `logs/20261127-064813`, `logs/20261127-075711`). First a load with the default (MSI) and an unload, which routes the card's INTx: the case then lists the PCI devices whose sysfs `irq` is the card's and the handlers on that IRQ (`/proc/interrupts`), and SKIPs while there are handlers, unless `GC573_INTX_SHARED=1`. On the development host that IRQ (16) is shared with both NVMe drives, which use MSI-X. Once it has taken INTx, the case ends with a NOTE to reboot the host before anything else runs on the card (above) |
| `30-probe-entry` | delta review | D1, D10, final review F1: the probe's decision at its start, the card itself idle; runs last, and every mode but `fresh` leaves the card dead until reboot. Bus mastering turned off under a running DMA and on again by the next probe stalled a CPU for some 15 s and once hung the host (spec/pci.md), and the registers cannot tell that cut from a clean unbind: only RESET's sticky done bits (0x308) show a bring-up since the last device reset. So the driver never turns bus mastering off, and a probe that finds it off with those bits set, or with an engine on, writes no register and never turns it on; all-ones is dead too; with it on, the probe stops the engines and reads the stop back. Each probe logs its decision (`probe entry: ...`). `GC573_TEST_ENTRY=cut` (default): an unbind, which must leave bus mastering on and the enable count at 1, then setpci turns it off on the idle card with no driver, and the bind is refused for RESET's bits; `ones`: after the unbind, a bind with `exp_mmio_ones=1`, all-ones from the probe's start; `restop` (D10): after the unbind, a bind with `exp_stop_fault` bit 3, which counts the probe's stop, confirmed by DMA_RUN and VIP_CTRL read back idle, as the audio DMA still on; `armed`: the boot's first probe (RESET 0x001; SKIP otherwise), bus mastering off by setpci, loaded with `exp_probe_armed` (the probe's read of DMA_RUN shows the audio DMA on); `fresh`: the same without the parameter, which the probe takes (bus mastering on after it, a capture works, the unload leaves it on). Each parameter taints the kernel. Refused: ENODEV and the entry line's verdict; cut, armed: the refusal's line, none for a stop of the engines, no memory kept, "bus mastering stays off" and bus mastering off; ones, restop: "the card keeps bus mastering" and bus mastering on, restop 12 KiB kept (the dummy list and the audio buffers); each: the card in `dead_cards`, the module not unloadable, no bind, runtime active with `power/control` at auto (D9c), INTx disabled (D14), system sleep refused (`pm_test` freezer), BAR0 (read past the driver) idle |
| `31-sleep-backstop` | re-review of 5ec1a5a | R1, R2: the sleep backstop, the prepare of the module's own device `gc573-sleep`, which the PM core calls after the freezer, once the probes under way have ended, and before any device's suspend (`dpm_prepare()`); it refuses what the PM notifiers could not see (a card whose notifier came after theirs ran, a death or a stop after them). Idle states only, with the test parameter `exp_pm` (setting it taints the kernel), the card bound, BAR0 read idle before each sleep, no stream at any time: the device bound to the platform driver `gc573`, which has no bind or unbind file; bit 1 (a video stream found on, on every card listed), notifiers on, `pm_test` freezer: refused by the card's notifier; bit 0 (the notifiers let every sleep through) with bit 1, bit 2 (an audio stream) or bit 3 (one stop more not confirmed), `pm_test` devices: refused by the backstop (the card named for bits 1 and 2, the count for bit 3), the PM core's "not prepared" line for `gc573-sleep`, no notifier's refusal, no device's suspend (no `suspend debug` wait), bus mastering on (a wrong pass would suspend the idle card, and every other device of the VM: a virtio-gpu without freeze/restore, as on 6.8, comes back dead and the VM's poweroff hangs; then `tools/vms/card-idle.sh` first, and a forced power-off only on its "safe"); bit 0 alone, `pm_test` freezer: through (no sleep meant to go through goes past the freezer). Then debugfs `gc573/stops` 0. `pm_test_delay` 1 s meanwhile. SKIP without `pm_test`'s devices level or the `freeze` state |
| `17-audio` | M4 | no input: ALSA hw params (S16_LE, 2 channels, 48 kHz, periods from 480 frames); 3 s capture at 48 kHz +- 0.1 % against the clock, no overrun, all samples zero, every period silent, AUDIO_DONE in order (debugfs `audio`); 20 stop/start cycles (INT bit 4 each), audio across 3 video stream start/stops and across 30 video stop/start cycles in every format (while audio runs the video stop leaves out reset domain 8, which holds the audio DMA: no restart, nothing filled, AUDIO_DONE in order, rate within 0.1 %), rmmod refused while the PCM is open, unbind while capturing (< 5 s, the application exits), capture after the rebind. SKIP without the alsa-lib headers |

Experiment `exp-delivery.sh RATE [N] [TAG]` (host side like `live.sh`,
open question 33): a moving source (ffplay `testsrc2`) on the output at RATE,
then a capture with a hash of every frame and a BAR0 snapshot per completion
(`gc573-cap -F -M`); `exp-delivery.py` prints the completion rate, the repeat
pattern and which registers change with it. The driver's `exp_rate_fps` and
`exp_rate_bits` parameters set RATE_CTRL for such a stream. Result:
`logs/20261125-041700_6.8.0-151-generic_exp-delivery.log`.

Experiment `exp-reset.sh [-s MASK]` (in the VM as root, open question 13):
what each reset domain (RESET bits 0, 8, 9) resets and which one stops the
audio DMA. The driver's `exp_stop_domains` parameter sets the domains a
video stop resets (0: none, so a stream's configuration stays in the
registers), and its debugfs `exp_reset` file resets the domains written to
it (a mask) while video is idle. Per domain: the documented registers
before and after (`gc573-regs.c`), DMA_RUN and the audio periods with an
audio capture running; `-s MASK`: one audio capture across 3 video stops
resetting MASK. `exp-reset.py` summarises. Result:
`logs/20261125-075103_6.8.0-151-generic_exp-reset.log`.

Helpers: `gc573-aud.c` (ALSA capture tool, alsa-lib: per-read frame count and timestamp, raw samples, BAR0 snapshot, a V4L2 capture beside it for A/V timing, stop/start), `gc573-regs.c` (BAR0 registers through `resource0`, mapped read-only; documented offsets only), `gc573-cap.c` (V4L2 capture tool: pattern, cadence, DV timings sweep (`-T all`, or a list saved with `-t`), stop/start, underrun, wait and returned-buffer modes; live input: lock wait `-L`, frame save `-o`, input-change test `-X` (every event, the frames after them, the DQBUF or QBUF error, the last frame with `-o`; `-A` time after the last event, `-H` buffers held after STREAMOFF) with restart `-r`, per-frame log `-F`, keep the first frame and each whose signature changed `-K` with a STREAMON mark in the kernel log; built per case with gcc), `remnant-frames.py` (frames kept by `gc573-cap -K` against an earlier user's frame: expected, uniform, that frame, its picture in rows, other), `i2c-id-reads.py`, `kmemleak-canary/`, `live-compare.py` (saved frame vs `tools/testsrc/pattern.py`), `live-av.py` (a `gc573-aud` capture of `tools/testsrc/avsync.sh`: bursts, channel order and rate by frequency, frames against the clock, gaps, video cadence, A/V offset and drift; reads the samples through a memory map, hours of them fit; a line it cannot parse, as in a capture cut short, fails `lines` instead of ending it), `obsws.py` (minimal obs-websocket v5 client, standard library only: `obsws.py REQUEST [JSON]`), `obs-check.py` (OBS set-up, format screenshots, recording, reopen; see its docstring), `obs-av.py` (A/V offset and drift in a recording of `avsync.sh`, per-segment flash counts; OBS's own steps in the audio told apart by their size and by OBS's log, `--obs-log`; `--cache` keeps what it read from the file, for judging a recording again offline), `obs-run.sh` (starts OBS on the VM's desktop with a minimal profile and obs-websocket on port 4455 without a password, or stops it). Env: `GC573_FRAMES` (`10-video-capture` frames per format at the default timings, default 120), `GC573_SWEEP_FRAMES` (per format and timing, default 30), `GC573_CYCLES`.

`scrub-check.sh` (host or VM, no device touched): `tools/testsrc/scrub.py`
and `scrub.sh` on made-up device names. Every log writer passes its text
through them: guard.py, obs-events.py, and the event lines of live.sh,
show.sh and avsync.sh, route-check.sh and state-check.sh. The serial in a
udev or PipeWire USB name (`usb-<vendor>_<model>_<serial>-00`,
`...-video-index0`) becomes `<serial>`. PCI names, such as the GC573's,
and path-based USB names stay as they are. The Python filter and the bash
function must agree, and scrubbing twice must change nothing.

`kmsg-judge-check.sh` (host or VM, no device touched, no root): run.sh's
kernel-log judge (`lib.sh`'s `kmsg_judge`, `kmsg-blocks.awk`) on made-up
case logs, with each awk found of mawk, gawk and busybox's. Case 22's
backstop step with the kernel's known warning passes, and so do case 31's
three backstop steps. Each of these fails:

- the step not named, or the warning after another step's mark;
- another warning, also in the same file;
- a call trace with another frame, a module's frame or another caller;
- another RIP;
- a sleep not refused, or another device's failed prepare;
- an error after the warning, or a window that does not reach `PM:
  suspend exit`;
- the warning a second time;
- the warning in case 31's notifier step.

A warning the case's allow list allows still passes whole. The check also
confirms that cases 22 and 31 name their steps by their marks' text and
that run.sh passes each case's steps file on. Then it re-judges the
committed log of case 22 in gc573-alma10: PASS with the step named, and
without it the two lines that run failed on.
`logs/20261129T0702Z-kmsg-judge-check.log`.

`live-lib-check.sh` (host, no device touched): `live.sh` keeps its own
kernel-log helpers and never sources `lib.sh`; its `setup` puts into the
VM every module of this tree that the scripts it puts there import (such
as `tools/testsrc/scrub.py` for `obs-events.py`); and `av_results` fails
`STEP-check` when a checker gives no RESULT line, naming its error (a
recheck in the VM died that way and failed nothing:
`logs/20261127-094342_6.8.12-gc573dbg_live.log`); the `remnant` step's
helpers (frame runs, kept frames and their times) on made-up output; and
`soak_samples` gives its RESULT cpu and driver-counters lines with 0, 3
and 8 made-up samples (with fewer than 7 it gave INFO only, which
`av_results` failed as a dead checker:
`logs/20261127-175524_6.8.0-151-generic_live.log`). For the `drvsoak`
step: its relock budgets and rotation are obssoak's (`obs-events.py`'s
`WAIT_SELF` and `TIMEOUT`); its mode parser on `v4l2-ctl` output; and its
judges, run through its own functions on made-up input. A relock in time
passes; one after the budget, none, one in another mode and a res-* one
after its own budget fail, and a lock that does not hold does not count.
A made-up 20 s capture of `avsync.sh --pattern` through `ds_capture` and
the real `live-av.py` passes; with one frame lost (a sequence gap) its
video and exact checks fail; without its samples the checker dies and
`STEP-check` fails, and without gc573-aud's RESULT line the capture
fails. The stream across a change, on made-up `gc573-cap -X -r` output,
fails with a `DQBUF` error where the stream carries on, none where other
timings must end it, a hold too short, DMA outside the queued images, an
event where the driver does nothing, no RESULT line, and a restart with an
interval off or in another size. The stops count not 0, or unreadable,
fails; the counters fail with a late period, a video restart or none
readable; the memory verdict fails a 3 MB growth and too few samples.
The memory sampler's samples (from 35 s after the soak's start, every 60
s, on the clock) fall inside a segment's capture at 600/60 and at
1800/180. From +0 they did not: in G6 of daedff8 every sample came at a
segment's start, between captures, and the verdict could not judge
(`logs/20261129-010423_6.8.0-151-generic_live.log`). Run here for 5.5 s
from 1 s every 2 s, the sampler writes at +1, +3 and +5 s.
The relock's mode is the exact CTA mode (`ds_mode_ok`: totals, VIC,
pixel clock and the 1000/1001 flag, as `ds_mode_of` reads them, the
`CEA-861` spelling of `v4l2-ctl` 1.20 too): the lock on the 24 h host
soak's stale record (1650x745 at 73693834 Hz, no VIC: 59.95 Hz, within
the rate tolerance of 59.94) fails, as do another rate, the 1000/1001
clock without the flag and a lock without its VIC. The lock-time recheck
(`spec/hdmi-it6805.md` 7.8, open question 45): a re-entry counts as the
Q45 case only at a sleep whose signal bit stayed set through the off,
alone, after the output came back, with the relock to the exact mode; the
signal dropped, the re-entry before the return, two of them, another
change or no relock each fail. The no-spurious control (`lr_control`)
passes a step's own re-entries and fails one more, counters that can no
longer be read and a re-entry after a module reload; with debugfs hdmi
`locks` it reports the checks per lock (2; 4 with its NOTE, above 3; none
without a lock; those since a reload). The stream across the poison
step's FPGA gap (`ds_xkind` gap): no SOURCE_CHANGE, no DQBUF error and
frames to the end pass, with no restart judged; a lost lock or a DQBUF
error fails. `live-av.py`
on a capture that ends inside a V line (as the G5 avsync step of 2d7a3fa
read one that gc573-aud still wrote) fails `lines`, and on one with no A
line `duration`, both with status 1 and no traceback. `source-settle.py` and `ds_settle` on made-up looks: settled in the first look, after one restart of the player, never (a FAIL after 5 looks, a restart between each), the restart failing; and the judge on steps of 1 for 9.9 s only, an unreadable frame passed over, a sequence gap and a step back. Its INFO torn
reads a torn frame's two parts (`gc573-aud -P`'s `ct` and `cb`, the
bits' top and bottom rows): on made-up frames, one across the source's
scanout (bottom - top +1) and one as a buffer written into after its
dequeue would read (-4, NOT +1). `module_check`
(the run's module, VM mode) passes a loaded srcversion equal to the built
one and fails another (the first failing-before of da06b81 had run
2d7a3fa's module), unless `GC573_LIVE_LOADED_OK=1`, a NOTE. A stop
(`run_stop`): a made-up run with `live.sh`'s shape (its steps in the
subshell of `{ ...; } | tee`, `run_stop` first in the EXIT trap) gets a
TERM to its PID in a step's sleep: no later step's header or player start,
the subshell and its child gone, the trap run, our tools in the VM sent
one TERM and nothing harder; tools that do not exit are reported and left
as they are; a normal end stops nothing. On the `live.sh` before it, the
subshell and its child live on, as in the G5 run of 2d7a3fa. Of the `poison`
step's lock lines only 720p59.94's CTA lock is good (not the stale
record's DVI lock, not another mode's).

`obs-av-check.py` (host or VM, no device touched, no recording):
`obs-av.py`'s judging on made-up times. In the audio timeline an
interval 70 ms short within 1 ms is OBS's smoothing reset (INFO,
counted) and one within 1 s of OBS's "adding N milliseconds of audio
buffering ... (source: GC573 audio)" line is OBS's (INFO, with N); any
other fails: 68.5, 50 and 90 ms short, 70 ms long, and 91.3 ms short
with the buffering line 1.5 s after it or before it. OBS's log is read
from its "Recording Start" line on, across midnight, for the card's
source alone, and not after "Recording Stop". The segments' late
bound is BT.1359's +125 ms plus OBS's 70 ms and a canvas frame (+211.7
ms at 60 Hz): +211 passes, +215 and -50 fail, and INFO segments-offsets
names the segments past +125. The cross-check: 26 resets in 86400 s
imply +21.1 ppm, and a source's flashes give its ppm back, exact and
on OBS's 60 Hz canvas, at 60 and at 59.94 Hz (where most flashes are
60 canvas frames apart, so a median would take 1 s for the period).

`obs-events-check.py` (host or VM, no device touched, no recording):
`obs-events.py`'s recording judge (`recheck`, the `obsevents` step's
`obsrec-image`) on made-up samples and counters. A sample's kind by the
counter's progress over its 31 frames: one apart, one held and the next
skipped, and at 59.94 Hz are live; one value throughout is frozen; an
earlier counter after newer ones is jumpy, as is the G5 sample of
daedff8 (`logs/20261128-234740_6.8.0-151-generic_live.log`: 148 to 173,
then three frames after the player stopped, a part-drawn one and two of
another picture, whose bands read as counter 0). A sample is in a
change's window when any of its frames, first to last, is: the G5 sample
at 1.0 s, whose frames ran to 1.5 s, is in res-720p's window from 1.41
s; one that ends before a window, or starts after its end, is not, and a
change that did not recover by itself has none. The samples start at
1.0 s (the recording's first frames are over the pattern's tolerance,
to 0.4 s in G5's), and `REC_SETTLE` (2 s) keeps the first change after
the first sample's frames; `--start` judges again a recording made with
the 1 s before it. The verdict: the first and last samples live and the
others live or in a window pass; G5's samples by its log still fail (the
first one is in a window now, but the start is not shown live), an old
counter well outside any window fails, as do a sample not live after the
last window, the last one not live, and one after a change without a
window; ACROSS (`obssoak`) and the plain judge are as they were.

`card-release-check.sh` (root, in a VM; `tools/vms/install-test.sh` runs
it in every matrix VM): the checks `tools/install.sh` and `uninstall.sh`
make before they touch the card (`tools/card-release.sh`), in a PID and
mount namespace of its own, on its own processes (one holding `/dev/full`
open, one with an O_PATH descriptor of it) and a made-up sysfs tree. The
namespaces are checked, not trusted: the run inside must find another
mount namespace than its caller's and be PID 1, or it does nothing, and
mktemp's directory goes at the exit (final review F6). A
holder is found under another language (a catalog of its own for stat's
"character special file", in a tmpfs over `/usr/share/locale`, with
`LANGUAGE=xx`), and both scripts export `LC_ALL=C` first; an O_PATH
descriptor is no holder (checked once the helper has said which
descriptor it opened); a stat that hangs (a stand-in first in `PATH`)
ends the scan after `GC573_SCAN_TIMEOUT` s with status 2, which the
callers refuse on; so does any other failed scan (timeout or xargs
exiting other than 0 or 123, a scan that saw no open file) and a
`GC573_SCAN_TIMEOUT` that is not a whole number of seconds from 1 to 600
(final review F5); a card in gc573's `dead_cards`, or with
driver_override `gc573-dead-card`, is dead (delta review D2, D8, D16,
D5); `card-holders.sh`, which ends every `live.sh` run, names a made-up
card's holder. The system sound service (`alsa-state.service`'s alsactl,
which holds every card's control node on EL and Fedora), with a stand-in
alsactl and a stand-in systemctl: the release stops it before the unbind
and starts it again after, on every outcome and from the EXIT trap (then
the caller's own), touches it only while it holds the card's control
node, and refuses with the card's PCM node open in it or with an
alsactl that is not the service's MainPID; `card-holders.sh` prints it
apart, not counted. `logs/20261127-130828_6.8.0-151-generic_card-release-check.log`
is the scripts before the delta review's fixes,
`logs/20261127-154406_6.8.0-151-generic_card-release-check.log` before F5.

## Live input (`live.sh`, host)
`tests/live.sh [STEP...]` runs on the host: it drives the loopback output
(`DVI-D-0`, never the primary) with `tools/testsrc/show.sh`, `avsync.sh` and xrandr, and runs
the checks in `gc573-dev` over ssh with the module built there
(`tools/vmbuild.sh`). Log: `tests/logs/<UTC stamp>_<kernel>_live.log`; prints
`RESULT` lines and a `SUMMARY`; checks the kernel log as `run.sh` does
(`kernel-log`) and runs kmemleak over the whole run where the kernel has it
(`kmemleak`, the debug kernel); leaves the pattern off, and checks that no
ffplay of `show.sh` or `avsync.sh` is left running (`testsrc-closed`) and that
the driver holds no buffer memory any more (`driver-mem`: debugfs `video`
line `mem (live, all cards)`, buffers, pages, kernel mappings and descriptor
lists all 0; SKIP for a module built before it). With a driver that has the
lock-time recheck (`spec/hdmi-it6805.md` 7.8, open question 45), each step's
lock-time re-entries are counted (debugfs hdmi `lock_checks`,
`lock_reentries`; an INFO line per step): every lock gets exactly one entry,
so any re-entry beyond a step's own (the `poison` cases, the Q45 cases of
`drvsoak` and `sleepstress`) fails, and the run stops after that step for
its analysis (`lock-reentries`, PASS at the end otherwise; INFO and no
check for a module without the counters). A step that loads the module
again (`unload`, `reload`) is counted from its last load. With debugfs hdmi
`locks` each step's INFO line gives its checks per lock, and the run's
(a NOTE above 3: a lock normally takes 2). `live.sh` loads the module only
when none is loaded, so it refuses to start when the loaded gc573's
srcversion is not the one built in `~/$VMDIR` (`tools/vmbuild.sh load`
first; `GC573_LIVE_LOADED_OK=1` runs the loaded one, with a NOTE). A TERM
to the run's own PID ends its steps as well, not only the run's shell (its
steps run in the subshell of its log's pipeline, which went on in G5 of
2d7a3fa): the EXIT trap first ends that subshell and everything under it
(TERM, then KILL after 1 s, on the host), then sends our tools in the VM
one TERM, waits up to 10 s for them to end and reports any that do not,
and then cleans up as before.

Host-local mode (`GC573_LOCAL=1`): the driver runs on the host, bound by the
user (`tools/install.sh`), and the checks run there without ssh. `live.sh` never
loads, unloads, binds or unbinds the driver then (it refuses such commands),
leaves the GPU's colour settings and OBS's configuration alone, and runs only
the steps that allow that (`LOCAL_STEPS`; `obssoak` and `soak` on request).
sudo goes through `SUDO_ASKPASS`, or cached credentials. OBS is the user's:
`tests/obs-run.sh --keep-config` starts it minimized to the tray (no preview is
drawn) without writing its configuration, and `tests/obs-check.py verify`
checks the sources (setting them up would make OBS open every `/dev/video*`
node, cameras too). `GC573_OBS_BUFFERING` defaults to 0 there. The reopens
(`color_range` and `custom_pcm` toggled) change the user's sources, and OBS
saves them at exit. So OBS's start saves those settings
(`tests/obs-any.py settings-save`) and its stop puts them back
(`settings-restore`, RESULT `obs-settings` FAIL if they differ).
`tests/obs-any-check.py` checks that offline.

Roku mode (`GC573_SOURCE=roku GC573_LOCAL=1`, M6): the source is the Roku
through the HDCP filter. `tools/roku/ecp.py` drives it, and it plays
`tools/roku/pattern-video.sh`'s file, served by `tools/roku/serve.py` for the
run only. `DVI-D-0` is never touched. Actions on the Roku need
`GC573_ROKU_GO=1`; without it only `rokuwhich`, `rokulock`, `rokucompliance`,
`q25` and `q25back` run. On the saved Roku an action also needs it identified
as the one cabled to the card (`rokuwhich`). Its state before the run's first
action (the app in the foreground, the power mode) is saved for the record,
not restored (the user does that). The run's end only stops our video if
it still plays, and sends Home if a PowerOff of the run left the Roku
asleep. Steps that need no pattern judge the driver by its own numbers on
any picture: `gc573-aud -V` sequence numbers and intervals, the debugfs
frame-interrupt ring, the error counters. The default steps are `rokulock`,
`rokucompliance`, `rokusleep`, `rokumodes` and `rokuobsany`. Steps:
- `rokuwhich`: is the saved Roku the cabled one? No action; only the saved
  Roku is asked (`ecp.py survey --saved`, no SSDP): its ui-resolution
  follows a 720p-only EDID and back. `rokuwhichkey` (go; it surveys every
  Roku) was the fallback when two were candidates;
- `rokulock`: the lock, its timings and colour;
- `rokucompliance`;
- `rokucapture`: `live-av.py --exact` on the pattern video, the bursts'
  channels, the A/V offset, and the colour patches against BT.709 limited
  range;
- `rokuobs`: OBS screenshots, meters and a recording, with
  `tests/obs-events.py` in its Roku mode;
- `rokusleep` (any picture): PowerOff, then Home. It records what the card
  sees at each step and runs 10 s of `gc573-aud -V` before and after;
- `rokumodes` (any picture): EDID re-sets (720p only, another serial, the
  default), with the Roku's mode after each (INFO when it does not follow),
  the lock and 10 s of `gc573-aud -V`;
- `rokustart` (any picture): streams started at a fresh lock, 720p and
  1080p (`GC573_ROKU_TRIALS`, 6). Every interval must be within 10 % of
  IN_FRAME_PERIOD, and the first 40 at its rate within 0.05 %: the input's
  frames from the first frame after the published lock (`spec/hdmi-chips.md`
  "Lock policy", delivery settle). Each off interval is listed with its
  frames' phase, untouched blocks (`gc573-cap -p`), band signatures (`-B`),
  IN_FRAME_PERIOD (`-M`), the interrupt ring and the HDMI worker's activity
  (`tests/dbg-watch.py`). `GC573_ROKU_START_DELAY` starts the streams that
  many seconds after the lock. `GC573_ROKU_START_FIRST=serial` uses the
  other-serial EDID instead of the 720p one: streams started at a lock in
  the same timings;
- `rokurelock` (any picture): a stream across a relock in the same timings.
  The EDID alternates between the other serial and the default: setting
  the same EDID again brings no loss. From 0.1 s after the driver's live
  restart, the same checks. An INFO timeline from the stable entry gives
  the loss, the free-run restart, the published lock, the live restart,
  the FPGA's 0x1004/0x1010 changes, and the free-run frames' intervals
  between the stable entry and the live restart;
- `rokuobsany` (any picture): OBS through `tests/obs-any.py`. It takes
  screenshots, reads the meters and makes a 60 s recording, then deletes
  it. Alongside it checks the driver's stream, intervals and counters;
- `rokureboot` (`GC573_ROKU_REBOOT_KEYS`; SKIP without them: ECP has no
  restart, and menu keys would be blind navigation);
- `rokuobssoak`: obssoak with the Roku's pattern and changes;
- `rokusoakany` (any picture): the 2-hour soak without playback. OBS
  records while the Roku sleeps and wakes, the EDID is set again and OBS
  reopens its devices. At each change it checks the driver's stream,
  intervals, counters and memory, and OBS's counters and log;
- `q25` (the Roku without the filter: open question 25) and `q25back`.

Details are in `live.sh`'s header. The privacy rules are in AGENTS.md: no
identifiers, no pictures of what the Roku shows.

| Step | Checks |
|---|---|
| `bringup` | load; the host sees the output connected; its EDID (`xrandr --verbose`) equals `VIDIOC_G_EDID` byte for byte; `edid-decode --check` PASS |
| `lock` | 1080p60 and 1080p59.94 (1000/1001 flag): `QUERY_DV_TIMINGS` = CTA VIC 16 within `GC573_LOCK_MS` (4000; the delivery settle adds about 1 s to the 1.6-1.9 s before it) of the switch; `power_present` = 1; `SOURCE_CHANGE` on lock, loss and mode change |
| `relock` | `GC573_RELOCKS` (25) x 2 switches 1080p60 <-> 1080p59.94 through `show.sh`: each locks to the new rate within `GC573_LOCK_MS` |
| `fpgawait` | the lock policy (`spec/hdmi-chips.md` "Lock policy") with the FPGA's input measurement held not valid through the module parameter `exp_fpga_invalid` (0x1004[1:0] = 1 and 0x1010 = 0 for that many polls after each stable entry: the host's boot race of 2026-11-25): held for good, no lock and one `dev_warn` (debugfs hdmi `fpga_waits` + 1) (`fpgawait-no-lock`, `fpgawait-warning`); valid again, one lock within 3 s at CTA 1080p60 with an FPGA frame period (`fpgawait-lock`); valid 30 polls after the entry, one lock line, with a period (`fpgawait-late`). The self-heal (`fpgaheal`) is off for the step. VM only (it writes a module parameter) |
| `fpgaheal` | the self-heal of a measurement that stays not valid (`spec/hdmi-chips.md` "Lock policy", open question 40), with `exp_fpga_invalid` 4294967294 (not valid until the first attempt) and 4294967295 (never). The output is on without a test player, since the self-heal's hot-plugs can drop its mode. What the source sees: `monitor_present` in the ELD of the card's port (`/proc/asound`), every 50 ms. Valid after the first attempt: one receiver restart, logged at 90 polls, then one lock at CTA 1080p60; debugfs hdmi `fpga_heals` and `fpga_heal_fixes` + 1; no HPD drop (`fpgaheal-fixed`). Never valid: the restart, then two hot-plugs at least 20 s and 80 s after the attempt before, one `dev_warn` 5-20 s after the third, nothing more in 30 s, no lock; `fpga_heals` + 3, `fpga_heal_giveups` + 1; two HPD drops (`fpgaheal-never`). Valid again: one lock, which ends the session without a fix counted (`fpgaheal-never-lock`). `fpga_heal` 0: no attempt and no lock in 8 s; 1 again: the restart at once and the lock (`fpgaheal-off`). Through every case, in the VM: the splitter's 5 V (debugfs `rx 5v` and the published power, every 50 ms, each change logged: does the source drop 5 V at a hot-plug's HPD low?). Also a second handle's QUERY_DV_TIMINGS, G_FMT and G_EDID about 5 times a second. None may fail. QUERY_DV_TIMINGS and G_FMT must stay under 500 ms; G_EDID, which waits for a hot-plug's 500 ms toggle under the HDMI lock, must stay under 1500 ms. A driver without the self-heal fails every case: they are its failing-before test. About 4 min. VM only |
| `poison` | the lock-time recheck (`spec/hdmi-it6805.md` 7.8, open question 45: in the 24 h host soak a source stopped its timing and kept its clock, an entry measured the transition, and the next lock used it) against a stale record of the stable entry, made by experiments that change the driver's record only (the chip stays programmed as measured): `exp_entry_poison` 1, the next entry records what that entry did (VTotal 5 lines short, vsync and vfp 0, DVI, no AVI); `exp_record_poison` 1, the current record's VTotal 5 short, vsync and vfp 0, now. At 720p59.94: a poisoned entry at the source's return with the FPGA measuring, the check inside the delivery settle (`poison-first-*`); the same with `exp_fpga_invalid` 60 (not valid for 3 s from each entry, past the settle), the check and the lock in one window (`poison-outage-*`): `QUERY_DV_TIMINGS` gives 720p59.94's exact CTA timings, and every `HDMI: locked` line is its CTA clock, never the record's or DVI (`-mode`). A lock held through an `exp_fpga_invalid` outage (4294967295), its record poisoned in the outage after the lock's passing check: no `QUERY_DV_TIMINGS` other than the mode throughout (a gap without a lock at the new entry allowed), no lock-time check in the outage, the record (debugfs it6805 `mode`) the source's totals again once the FPGA measures (`poison-held-mode`, `-record`). Each case: one lock-time re-entry and at least one check (debugfs hdmi `lock_reentries`, `lock_checks`; `-recheck`). `exp_entry_poison` 3, every entry the check runs again poisoned too: two re-entries, then the give-up (the third difference locks on the latest entry, as designed: a source whose registers never read as its entry measured must still lock), debugfs `lock_check_giveups` + 1 and its warning; the give-up then holds for its entry, so that an FPGA gap neither runs the entry again before the lock nor drops the held lock (G5 of 2d7a3fa: a gap inside the settle had run it a third time). `persistent-settle`: with `exp_fpga_invalid` 4294967293 (one poll without a valid measurement, the give-up's own, inside the delivery settle), at least one check after the gap and the parameter back at 0, still two re-entries (`poison-persistent-settle-giveup`), and the lock with the record's 1650x745 (`-record`). `persistent-held`: the same give-up and lock (`poison-persistent-held-giveup`, `-record`), then under a stream (`gc573-cap -X`, as OBS's would run) `exp_fpga_invalid` 4294967292, one poll without a valid measurement at the next poll that holds the lock: the parameter back at 0, at least one check, no re-entry, no entry or loss in the kernel log (`-gap`), no SOURCE_CHANGE and no DQBUF error, frames to the stream's end (`-stream`); no restart after it, since the lock is on the poisoned record's custom timings, which `S_DV_TIMINGS` refuses (it takes the CTA and DMT presets only). After each, a clean entry and the exact mode (`poison-persistent-*-clean`). Each case starts from a fresh entry, so that none starts on the lock the one before it left (the held case on 2ecd07d did): the players closed, the EDID in use with another serial number and back (a hot-plug each), then 720p59.94's exact CTA timings held 2 s (`poison-*-start`). `GC573_POISON_CASES`: the cases, in order (default `first outage held persistent-settle persistent-held`). The self-heal is off for the step. A driver without the recheck fails every case: its failing-before test (the lock on the record, the record still stale, no counters); one without the experiments SKIPs. VM only (it writes module parameters) |
| `capture` | after the source has settled (90 identical, evenly spaced frames), 1080p60 and 1080p59.94, 6 formats x `GC573_LIVE_FRAMES` (600): last frame vs `pattern.py` (RGB 0..+1; YUV within 2 code values, chroma at flat sites), every frame identical (full-frame signature), no sequence gaps (`TAG-FMT`); G_PARM equal to the DV timings' nominal interval as an exact fraction, e.g. 1/60 and 1001/60000, and 1/60 for inputs below 59.5 Hz, which the card delivers at 60 Hz with repeated frames (`TAG-interval`; spec/video-pipeline.md "Delivery rate"); mean interval within 0.1 % of the interval G_PARM reports (`TAG-FMT-cadence`); the first frame of every stream dropped |
| `modes` | every mode the output offers (the card's EDID, as far as the GPU drives it), each entered from another, 1080p60 last: the lock within 15 s with the FPGA's measurement valid within 40 polls (debugfs hdmi `fpga_waits` unchanged; `fpga_rejects` gives the polls it took), the DV timings' rate against the mode's (within xrandr's rounding and 0.02 %: 60 and 59.94, 24 and 23.98 stay apart), and the same capture checks per format (`GC573_MODE_FRAMES`, 120: 2 s at the card's delivery rate) |
| `change` | input change while streaming (`gc573-cap -X`): `SOURCE_CHANGE` and no DMA outside the queued buffers every time; to other timings (1080p60 <-> 720p60) a `DQBUF` error (after the 1 s hold) and a restart at the new timings; 1080p60 -> 59.94 (the buffers still fit) the stream carries on, no error, frames after the last event; an application that never sets timings and keeps its buffers through a change to 720p (as OBS does) gets the new timings once its queue is free (`change-adopted`); every restart, which starts at the lock, has every interval within 10 % of the input's (`TAG-restart-intervals`: the delivery settle, `spec/hdmi-chips.md` "Lock policy") |
| `loss` | output off and on, idle and while streaming: the stream carries on through a loss, free-running limited-range black (`loss-streaming-black`: the last frame), and live again when the input returns in the stream's timings, from a free-running stream and through an output off and on (`loss-return-pattern`, `loss-off-on-pattern`: the last frame against `pattern.py`). TRY_FMT for every format, and G_FMT, keep the locked input's colorimetry while unlocked and after the relock (`loss-idle-colorimetry`, `loss-relock-colorimetry`), and so does G_FMT on a second handle while a stream runs unlocked (`loss-streaming-colorimetry`) |
| `colour` | RGB limited, YCbCr 4:4:4, YCbCr 4:2:2 (nvidia-settings): the published colour format and range follow the splitter RX's AVI copy; captures reported, not gating. The output's colour goes back to RGB full range at the end and on every exit (the EXIT trap, also at the guard's stop): read back, three tries, and the run stops if that fails (also in `avchange`) |
| `colorimetry` | VM only. The format's colorimetry follows the last input that locked (`spec/hdmi-chips.md` "Stream policy on input changes"). The source's colour is changed at runtime, on the test output only: RGB full range, YCbCr 4:4:4 limited, RGB limited. TRY_FMT for every format, and G_FMT, switch at each lock. A loss and the relock in RGB limited range keep them. Then RGB full range again, and 720x480 RGB (BT.601 by size) through a loss while streaming: G_FMT stays, and the free-run frames stay black through the RGB->YUV CSC in BT.601. Every output's colour settings are read before and after: the others unchanged, the test output back at RGB full range with dithering off |
| `audio` | `avsync.sh` (HDMI audio from the GPU, IT6805 audio state ON): 10 s capture; a burst a second; per burst the dominant frequency left 1 kHz and right 2 kHz within 1 %, the other tone >= 30 dB down (channel order and rate); 48 kHz +- 0.05 % against the clock; no gap (the per-second medians of the read timestamps, against a line, move < 3 ms from one second to the next: a lost period is a 10 ms step; the line's bend over the run, the clock's own rate changes, reported); no overrun |
| `exact` | frame by frame on the card: `GC573_EXACT_SECS` (60) of `gc573-aud -V -P` (the counter picture: flash box and 16-bit counter per frame) for `show.sh --counter` at 1080p60 and `avsync.sh --pattern` at 1080p60, 1080p59.94 and 720p59.94 (`live-av.py --exact`). FAIL only on a loss of the driver's: a sequence gap, or a frame interval outside half to one and a half periods. Counter repeats, skips and tears between regular frames are the source's: its player slips where its frame times cross the display's refresh. They go to `INFO source` with their clusters and their net against what the clocks predict, (source rate - capture rate) x duration. The source's rate is the nominal one on the system clock (show.sh), or times the audio rate over 48 kHz (avsync.sh, whose player follows the HDMI audio clock). The source is flagged `SOURCE BROKEN` when the net misses the prediction by more than 1.5 frames or the clusters outnumber the crossings |
| `avsync` | `GC573_AV_SECS` (600) of audio and video (1080p60 YUYV) together: no overrun, no gap, no video sequence gap or interval off by half a period; the driver's counters over the run: no interrupt late, no period out of turn (silent periods and source pauses filled reported); A/V offset = burst onset (ALSA timestamps) - flash frame (vb2 timestamp, end of frame), each flash moved by whole frames to the most common class, the classes counted from the offsets' common phase within a frame (ffplay shows a flash a frame or more early or late at times; raw offsets reported): within 1 ms of a line, drift < 10 ms (one audio period) over the run |
| `audioloss` | one 80 s audio capture across 5 video stream start/stops, an input loss while video streams (the stream carries on free-running), relock, video again, an idle loss and relock: no overrun, no stall (reads < 250 ms apart), no DMA restart at the video stops (they leave the audio DMA's reset domain alone), never a stop without INT bit 4, no gap and 48 kHz +- 0.05 % over the run (the driver fills the input losses' pauses with silence), 20 bursts with the right channels in the last 20 s |
| `obs` | OBS in `gc573-dev` (`obs-run.sh` starts it, `obs-check.py` drives it through obs-websocket; V4L2 source on the card's video device, ALSA source on its PCM at 48 kHz): every pixel format OBS offers for the device, a 1920x1080 source screenshot against `pattern.py` inside each flat region of the pattern (6 pixels in from its edges, below the corner markers): max error 6 code values for the YUV formats (OBS's conversion back to RGB), 2 for RGB |
| `obspw` | Not in the default steps. OBS with the card's audio through PipeWire, as on a desktop: lifts the VM's udev rule that keeps PipeWire off the card (`ACP_IGNORE`), restarts WirePlumber, and finds the card's PipeWire source; OBS records `GC573_PW_SECS` (120) of `avsync.sh` with an *Audio Input Capture (PulseAudio)* source on it (`obs-check.py pulse NODE`) in place of the ALSA source; `obs-av.py` as in `obsav`. Then the rule goes back, and nothing may hold the module (`refcnt` 0; PipeWire keeps the control device of a card it manages open). The `EXIT` trap puts the rule back too |
| `obsav` | `GC573_OBS_SECS` (600) of OBS recording `avsync.sh` (V4L2 source with OBS's defaults: buffering on, YUYV; ALSA source; MKV, x264, AAC): `obs-av.py` on the file: video intervals (OBS's 60 Hz canvas, none over 1.5 periods), every flash frame paired with a burst within 0.5 s (half the flash interval), A/V offset = burst onset - flash frame in the file's own times: mean within 45 ms (the ITU-R BT.1359 audio-lead detectability limit), std <= 10 ms (OBS shows a source frame in the next frame of its own canvas, so the offset takes two values a frame apart), drift: a line through the offsets moves less than a frame period over the run; OBS's skipped-frame counters reported; no `select timed out` or `failed to dequeue` in OBS's log. First, in the same `avsync.sh` session: 60 s of `gc573-aud -V` with `live-av.py` (`obsav-driver-*`: the source's own offset, which can move by whole frames between sessions), and the OBS offset minus it is printed |
| `obschange` | source changes while OBS records `avsync.sh`, the V4L2 source left alone: output off for 8 s and on again (`obschange-live-on`: flash frames in the recording after it, i.e. OBS live again by itself), then a change to 720p (`obschange-stopped-720p`: OBS's source stops, it ignores V4L2 source-change events); after the recording (whose muxer process holds the device too) the source reopened as a user would (`obs-check.py reopen`: Color Range changed and back) at 720p and again after a change to 1080p: the source at its new size against `pattern.py` |
| `soak` | not in the default steps: `GC573_SOAK_SECS` (7200) of audio and video (1080p60 YUYV) together with `avsync.sh`, the capture detached in the VM (`gc573-aud -V`): the `avsync` checks over the run (no overrun, no gap, no video sequence gap or interval off by half a period, channels, A/V drift) and the driver's period counters; every minute `/proc/meminfo` (MemAvailable, Slab, SUnreclaim) and the CPU time of the capture, of the driver's IRQ thread and of the VM: from minute 5 to the end SUnreclaim grows < 2 MB and Slab < 4 MB (`soak-memory`), CPU use reported |
| `drvsoak` | not in the default steps: the driver alone through obssoak's source changes, for the soak with the card that each kernel the release names gets, in its matrix VM (`VM=gc573-...`; no OBS there). `GC573_DRVSOAK_SECS` (1800) in segments of `GC573_DRVSOAK_EVERY` (180) s, each after the first opened by the next change of `GC573_DRVSOAK_ROTATION` (obssoak's: output off 8 s and on, 60 <-> 59.94 Hz, 1080p <-> 720p, EDID re-sets), made as `obs-events.py` makes it, under a stream as OBS's would run (`gc573-cap -X -r` from 3 s before the step, as in `change`): the stream policy's outcome (`dsK-NAME-stream`: it carries on through a loss and a lock in its size, sleep, rate-* and the hot-plugs; a `DQBUF` error 0.9-1.6 s after the lock in other timings, res-*, when the 1 s hold ends; nothing at all for edid-same, the driver's no-op), no DMA outside the queued images, and the restart at the new timings, every interval within 10 % of the input's (`dsK-NAME-restart`). Per segment: the loss reported within the 8 s off (`dsK-sleep-loss`); the relock, the new mode with its exact CTA timings (totals, VIC, pixel clock and the 1000/1001 flag: a lock on a stale record of the stable entry is not the mode) in `QUERY_DV_TIMINGS` held 2 s, from within obssoak's budget of the change's step (res-* 12 s, else 20 s), with nothing else done to the source (no recovery: a late lock fails, and without one the segment has no capture, which fails); `avsync.sh --pattern` in the mode; in segment 0, which follows the output's coming on, the source settled first (`ds0-start-settle`: looks of 12 s with `gc573-aud -V -P` until the counter steps by exactly 1 for 10 s straight, `source-settle.py`, the player started again after each look that has not; none within 60 s fails the segment: after the output came on, the player ran at half rate for 17 s and slipped frames for 94 s in alma9's 20261129-025225); one `gc573-aud -V -P` capture for the rest of the segment, never reopened, its lines kept in the VM (`$W/ds-dsK-NAME.txt`, for a read frame by frame after the run), judged by `live-av.py --exact pattern` (length, overruns, rate, audio gaps, bursts and channels, video sequence gaps, every interval within half to one and a half periods, the A/V offset with its drift); the driver's counters over it (audio late, order, bad_done and stop_missing +0; the input's restarts, stops and holds +0); after it the stops count (debugfs `gc573/stops`) 0 within 5 s and the driver's buffer memory 0. Over the run the memory a minute (`drvsoak-memory`: from minute 5 of the captures SUnreclaim < 2 MB and Slab < 4 MB of growth); at the end the EDID back to the default image and the stops count 0. Each change's lock-time rechecks are INFO (`dsK-NAME-recheck`: debugfs hdmi `lock_checks`, `lock_reentries`); a re-entry is INFO only as the Q45 case (`dsK-NAME-q45`: a sleep whose published signal bit, sampled through the off, stayed set, one re-entry after the output came back, the relock to the exact mode; the kernel log line with the entry against the registers), and any other fails and stops the soak (`dsK-NAME-reentry`) |
| `sleepstress` | not in the default steps: `GC573_SLEEPSTRESS_N` (100) sleeps of the source at 720p59.94, the mode of the 24 h host soak's stale entry (`spec/hdmi-it6805.md` 7.8, open question 45), back to back, each judged as `drvsoak`'s sleep segment without its A/V capture: the stream across it (`ssK-stream`, `ssK-restart`), the loss (`ssK-loss`), the relock to the exact CTA mode within 20 s (`ssK-relock`), the lock-time re-entries (INFO only as the Q45 case), the stops count and the live memory after it (`ssK-stops`, `ssK-mem`). The published signal bit is sampled about every 0.23 s through each 8 s off: how many sleeps kept the clock (the bit set throughout) and how many had no `HDMI: 5 V, no signal` line (INFO `sleepstress-clock`). About 30 s a sleep |
| `blip` | a short lock in other timings while streaming, as after a hot-plug when the GPU shows its preferred mode before the desktop's: 1080p60 -> 720p and back as soon as the driver has locked at 720p (`xrandr`, no player). The stream carries on (`blip-continue`: no `DQBUF` error, frames after the last event), the driver locked at 720p meanwhile (`blip-other-lock`), and debugfs counts a hold and no stop (`blip-held`). Then 720p for good: the `DQBUF` error comes 0.9-1.6 s after the lock (`blip-hold-ms`) |
| `obssoak` | not in the default steps: the event soak with OBS, `GC573_OBSSOAK_SECS` (7200) recorded, a change every `GC573_OBSSOAK_EVERY` (180) s (`obs-events.py soak`), a screenshot every 2 s; the recording (pattern, counter steps, A/V offset per segment between changes), memory and CPU. Host form (local mode): the rotation `GC573_OBSSOAK_ROTATION` (output off/on, 60 <-> 59.94 Hz, 1080p <-> 720p with OBS's reopen, EDID re-sets), the recording in `GC573_REC_DIR` (`~/gc573-rec`, deleted after the analysis), OBS minimized, a sample a minute (memory, CPU, the driver's debugfs counters, kernel log lines), the memory check from before OBS starts to after OBS has exited and the recording is deleted (the recording's page cache grows SUnreclaim meanwhile), no change skipped, the recovery led by the input (`tests/obsbridge.py`: after each source-change event and 2 s of a still input, a reopen when the timings differ from the stream's or the driver ended the stream; `obsev-bridge`: a reopen in every res-* change and in no other), the picture as the fallback (before a change, and a 10 s watchdog between changes: reopens with backoff, 5, 10, 20, 40, then every 60 s, until good; `obsev-recoveries` counts these and the bridge's reopens outside the changes), the recording judged by the counter's motion (a 720p source stretched to the 1080p canvas is read at its own size), and 60 s of `gc573-aud -V -P` in the source sessions of the first and last segments: OBS's own part of the A/V offset at both ends (`obs-own`: each from a frame period early to 70 ms plus a frame period late, -16.7 to +86.7 ms: libobs lays an audio source's samples back to back while they stay within 70 ms of their timestamps, so OBS's offset wanders with the source's audio clock and comes back by 70 ms at a time). In the recording, per source session from 15 s after a change, the bursts' period against the media period and every interval off it by 4 ms or more (`audio-timeline`: an interval 70 ms short within 1 ms is OBS's smoothing reset, and one within 1 s of OBS's own "adding N milliseconds of audio buffering" line for the card's source, in OBS's log of the run, is OBS's too, both INFO; any other step fails; `INFO audio-resets`, a cross-check: the source's clock against the system's that the resets imply, 70 ms x resets / the recording's length, beside the same from the flash frames' times). Each segment's mean offset from 45 ms early to 125 ms late (ITU-R BT.1359) plus OBS's share over a long run, its 70 ms smoothing and a canvas frame: +211.7 ms at 60 Hz (`INFO segments-offsets`: their distribution, the segments past BT.1359's own +125 ms named; the 24 h host soak had 19 of 480 there, `logs/20261128T2050Z-soak24-end.log`). Memory: the driver's own (`obssoak-memory`: debugfs `video` "mem" all 0 before OBS starts and after it has exited); the kmalloc caches' growth is `INFO memory-kmalloc`, every program's. `GC573_OBSSOAK_INJECT=T:MODE:RATE`: an outside change T s into the recording that the harness is not told of (a trial of the recovery; its player is retried until it has started). The rotation's kinds `idle`, `reopen-video` and `reopen-audio` act on OBS alone, so a soak of only those keeps one source session and OBS's own offset is known in every segment. `GC573_OBS_BRIDGE=0`: without the bridge |
| `apps` | not in the default steps: ffmpeg, GStreamer and VLC, each where present (GStreamer not on the host: its v4l2 plugin opens every /dev/video* node when it loads). Headless into a file, on the GC573's nodes named explicitly. Captures of `avsync.sh --pattern` with the card's audio, `GC573_APPS_SECS` (10) s: 1080p60 and 720p59.94 YUYV, 1080p60 NV12, checked by `tests/app-check.py` (counter steps and timestamp gaps, the pattern, channel order, the audio rate, the A/V offset from the file's timestamps against the driver's in the same source session). Then one of each change while it records 30 s: sleep/wake, a same-mode relock (EDID hot-plug), 60 -> 59.94 Hz, 1080p -> 720p. An `APP` line says whether it subscribed to events and dequeued any (strace, which does not decode the event type; the driver raises `V4L2_EVENT_SOURCE_CHANGE` at every change), carried on, errored out or froze, and whether a restart at the new mode brings it back. FAIL when it does not carry on through a change in the same timings, or a restart does not bring it back. GStreamer is judged at 60 -> 59.94 Hz as at a new resolution: the new frame rate is a caps change, which ends its Matroska file |
| `unload` | `rmmod` while streaming video and audio (refused, in use), unbind (< 5 s, both applications exit), rebind, lock |
| `reload` | `GC573_RELOADS` (50) unload/load cycles with the source on: host output back and input locked each time |
| `compliance` | `v4l2-compliance -s` with the live input |
| `remnant` | not in the default steps (security review, section 3 test 5): user A captures the pattern at 1080p60 (checked against `pattern.py`'s image), which fills the card's frame store; then each the first stream after it: with the source off, B's 60 frames, the first delivered one too, have one signature and the last is one 32-bit word repeated (`tests/frame-uniform.py`: the free-run black); with the source at 720p60, locked 3 s with no stream in between, each of B's 60 frames is the free-run black or the 720p pattern, the black only before the first pattern frame, every signature change kept, and the last frame is the 720p pattern. A black start is the card's after a mode change (about 1 s after STREAMON, with either module: `logs/20261127-103242_6.8.12-gc573dbg_live.log`, `-103652`): INFO with its length in frames and the first pattern frame's time after STREAMON and after the lock. B's streams keep their first frame and each frame whose signature changed (`gc573-cap -K`), listed with seq, time from STREAMON and (720p) from the driver's lock line; with more than one signature, the frame list as runs and the driver's stats. Each kept frame against A's (`tests/remnant-frames.py`): `remnant-noinput-a-content` and `remnant-720p-a-content` fail if any holds A's picture (A's bytes, or rows that match A's frame where it differs from the expected picture, under the store layouts crop, linear and exact row) |
| `stress` | VM only, not in the default steps: `gc573-stress` in the VM for `GC573_STRESS_SECS` (600), workers in random order: video (3: S_FMT, REQBUFS, mmap, STREAMON, frames, then STREAMOFF, REQBUFS 0 or close while streaming; DV timings, events, information ioctls), audio (2: one substream, so EBUSY for one; hw_params, start, reads, overrun recovery, drop, close), control (the ALSA control node, the video node, the debugfs files), EDID (S_EDID every 2-10 s: the default, another serial, none for a few seconds) and the bind role (unbind and bind every 15-45 s; `GC573_STRESS_BIND=0`: off), while the host sets `DVI-D-0` at random every 3-15 s with no test player: 1080p60, 1080p59.94, 720p60, 720p59.94 (streams hold, the hold expires), off for 2-6 s. VM `hung_task_timeout_secs` 30. PASS: no unexpected errno and no hang in the workers (an operation over 10 s, 30 s for unbind/bind; REQBUFS 0 while streaming must be refused with EBUSY, vb2's "streaming active", and the one after STREAMOFF must succeed), no `KMSG_BAD` line and no lost record in the VM's whole kernel log over the step (`kmsg-tail.py`; the driver's error lines INFO), a verified capture at 1080p60 after, the driver's memory at 0 |

## VM gates
Before a release, and after any change to the driver's teardown, DMA or
locking, with the card in `gc573-dev`:
1. `v4l2-compliance`: `tools/vmbuild.sh test 11-v4l2-compliance`, and
   `tests/live.sh compliance` with the live input.
2. The debug kernel (`tools/devvm/debug-kernel.sh`, or with the VM off
   `INSTALL=0` and later `INSTALL=only`; boot it once with
   `tools/devvm/dbg-boot.sh`): the whole suite, `tools/vmbuild.sh test`
   (load/unload x50 in `02-load-unload`; kmemleak, lockdep and DMA-API
   debug over all of it), with `18-fault-inject`, `19-surprise-remove` and
   the security cases `20-ioctl-limits` to `28-sleep-guard` and
   `31-sleep-backstop` in it.
   `22-stop-fault` leaves the card dead until reboot, and
   `27-no-answer-dead` SKIPs after it. Then each of the other choices
   alone, each after a reboot (`tools/devvm/dbg-boot.sh`, which waits for
   `tools/vms/card-idle.sh`): `GC573_TEST_STOP=teardown tools/vmbuild.sh
   test 22-stop-fault`, `GC573_TEST_STOP=sleep tools/vmbuild.sh test
   22-stop-fault`, `GC573_TEST_STOP=audio tools/vmbuild.sh test
   22-stop-fault`, `GC573_TEST_STOP=wakeup tools/vmbuild.sh test
   22-stop-fault`, `tools/vmbuild.sh test 27-no-answer-dead`,
   `GC573_TEST_NOANSWER=4 tools/vmbuild.sh test 27-no-answer-dead`,
   `tools/vmbuild.sh test 30-probe-entry` (cut),
   `GC573_TEST_ENTRY=ones tools/vmbuild.sh test 30-probe-entry` and
   `GC573_TEST_ENTRY=restop tools/vmbuild.sh test 30-probe-entry`; and
   each first after a reboot: `GC573_TEST_NOANSWER=1 tools/vmbuild.sh
   test 27-no-answer-dead`, `GC573_TEST_ENTRY=armed tools/vmbuild.sh
   test 30-probe-entry` and `GC573_TEST_ENTRY=fresh tools/vmbuild.sh
   test 30-probe-entry` (which leaves the card working); a reboot after
   the last one too.
3. On the debug kernel, `tests/live.sh blip fpgawait fpgaheal avchange
   obsevents remnant stress` (the last for `GC573_STRESS_SECS`, 600 s).
4. The same new gates again with the debug kernel booted with
   `threadirqs` (the hard IRQ handler in a thread too), booted with
   `tools/devvm/dbg-boot.sh threadirqs`: `18-fault-inject`,
   `19-surprise-remove`, `22-stop-fault` (last: then the card is dead
   until reboot), `24-unbind-alsa-held` and `live.sh stress`. Then
   `tools/devvm/dbg-boot.sh` again, or `tools/devvm/dbg-boot.sh
   --generic` for the generic kernel.

A fix's test should fail before the fix: build the module of the commit
before it (a scratch worktree), copy it to the VM, and run the new case
from the current tree against it, `sudo GC573_KO=/path/gc573.ko
tests/run.sh CASE`. `21-i2c-bus1-policy` stops before its writes and its
bank part on an older driver, which would otherwise change its chips;
`25-card-release` kills its holders after 30 s, which ends an unbind that
waits for them; `26-no-answer`, `27-no-answer-dead`, `28-sleep-guard`
and `29-intx` need what they test (a parameter, the driver's refusal) and
fail at once or at their first check. `22-stop-fault` refuses a module whose
`exp_stop_fault` is of the older kind: that one turned bus mastering off
under a running DMA (spec/pci.md), so a failed stop of an older driver is
shown by its code, never by a run. Neither is `01-probe`'s MSI-only check
run against a driver from before it: with MSI disallowed, that driver
falls back to INTx, which storms the card's line under VFIO
(`spec/open-questions.md` #43).
