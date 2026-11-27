// SPDX-License-Identifier: GPL-2.0
/*
 * AVerMedia Live Gamer 4K (GC573) PCIe HDMI capture card driver: PCI core.
 *
 * Probe brings the FPGA up per spec/init.md steps 1-11; remove quiesces it
 * per spec/init.md "Remove / quiesce". The card has no function-level reset
 * and keeps its register state across driver reloads (spec/pci.md), so
 * probe runs the full sequence every time and never assumes reset values,
 * and it stops the engines before it turns bus mastering on.
 *
 * Teardown is entirely devres-managed. Release order is the reverse of
 * probe: debugfs, HDMI polling (stopped), every DMA engine stopped and the
 * stop checked (gc573_dma_stop(), at the head of the ALSA card's release),
 * the ALSA card (disconnected; it goes with its last file), the video
 * device and its buffers, the HDMI workqueue, source HPD low, I2C
 * adapters, quiesce (interrupts off, reset domains), free IRQ, free
 * vectors, the DMA memory the card itself uses (audio buffers, the dummy
 * list), unmap BAR0, pcim's disable (the device stays enabled: the
 * driver's own enable), a dead card's INTx off, the probe's runtime PM
 * reference (kept for a dead card), the card's place in the list the
 * sleep backstop walks, and last the v4l2_device reference.
 * No DMA memory goes back before the engines were stopped, and
 * bus mastering never goes off: a probe that finds it off knows another
 * owner turned it off, maybe under running DMA (spec/pci.md). After a
 * stop that cannot be confirmed none of the memory the card was given
 * goes back at all: it is kept, mapped, until reboot (gc573_dma_dead()).
 * struct gc573 is freed when the last reference goes, which can be after
 * remove while a video or PCM file is still open.
 */

#include <linux/debugfs.h>
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/dma-mapping.h>
#include <linux/interrupt.h>
#include <linux/ktime.h>
#include <linux/list.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/notifier.h>
#include <linux/pci.h>
#include <linux/platform_device.h>
#include <linux/pm_runtime.h>
#include <linux/slab.h>
#include <linux/string.h>
#include <linux/suspend.h>

#include "compat.h"
#include "gc573.h"

/* spec/pci.md */
#define GC573_PCI_VENDOR		0x1461		/* AVerMedia */
#define GC573_PCI_DEVICE		0x0054
#define GC573_PCI_SUBDEVICE		0x5730

/* spec/init.md step 2: poll every 1 ms, at most 11 tries, then 30 ms */
#define GC573_RESET_POLL_US		1000
#define GC573_RESET_TRIES		11
#define GC573_RESET_SETTLE_MS		30

/* spec/init.md step 3: at most 3 recoveries, 2 s each */
#define GC573_DDR_RECOVER_TRIES		3
#define GC573_DDR_RECOVER_MS		2000

/* spec/init.md step 8: set, wait 5 ms, check; at most 21 tries */
#define GC573_GPIO_EN_WAIT_US		5000
#define GC573_GPIO_EN_TRIES		21

/*
 * spec/init.md step 11: at least 50 ms from the last chip-reset release to
 * the first bus-1 transfer (RD: 52.3-52.5 ms; the minimum is unverified)
 */
#define GC573_CHIP_RESET_SETTLE_MS	50

/* Tests only (tests/cases/22-stop-fault.sh): see GC573_STOP_FAULT_* */
unsigned int gc573_exp_stop_fault;
module_param_named_unsafe(exp_stop_fault, gc573_exp_stop_fault, uint, 0644);
MODULE_PARM_DESC(exp_stop_fault,
		 "Test only; setting it taints the kernel. A DMA stop the card confirmed then counts as failed, and the driver handles it as a real failure: the card is unusable until reboot. Read at each stop. Bit 0: a video stop's INT bit 0 counts as missing, bit 1: its reset of domain 0 counts as failed (with both, the video stop fails), bit 2: the teardown counts the audio DMA as still on, bit 3: the probe's stop counts the audio DMA as still on, bit 4: a video stop counted as failed by bits 0 and 1 is so only 2 s later, its lock held, bit 5: an audio stop counts as without INT bit 4 and the audio DMA still on, bit 6: the teardown's stop starts 2 s late, bit 7: the teardown's stop, once done, holds its verdict 2 s (0: off)");

/* Tests only (tests/cases/26-no-answer.sh): see GC573_MMIO_ONES_* */
static unsigned int exp_mmio_ones;
module_param_unsafe(exp_mmio_ones, uint, 0644);
MODULE_PARM_DESC(exp_mmio_ones,
		 "Test only; setting it taints the kernel. Register reads return all-ones, as from a card that does not answer; read at each probe. 1: from the start of the probe, 2: for 1.5 s once bus mastering is on, 3: for 25 s once it is on, 4: from the probe's check after that on, for good (0: off)");

/* Tests only (tests/cases/30-probe-entry.sh): see gc573_hw_stop_engines() */
static bool exp_probe_armed;
module_param_unsafe(exp_probe_armed, bool, 0644);
MODULE_PARM_DESC(exp_probe_armed,
		 "Test only; setting it taints the kernel. The probe's read of DMA_RUN before it stops the engines shows the audio DMA on, as a previous owner could leave it; the card itself is idle. Read at each probe (0: off)");

/*
 * Tests only (tests/cases/31-sleep-backstop.sh, 28-sleep-guard.sh): the
 * sleep backstop alone decides, on simulated state (gc573_sleep_prepare()),
 * and an audio stop's count is left to a settle (GC573_EXP_PM_*). The
 * cards stay idle, so a sleep the backstop let through by mistake would
 * suspend idle cards only
 */
unsigned int gc573_exp_pm;
module_param_named_unsafe(exp_pm, gc573_exp_pm, uint, 0644);
MODULE_PARM_DESC(exp_pm,
		 "Test only; setting it taints the kernel. Bit 0: the PM notifiers let every system sleep through, so that the sleep backstop (the gc573-sleep device's prepare) alone refuses one. Bits 1 to 3: the notifiers and the backstop find a video stream on (bit 1) or an audio stream on (bit 2) on every card bound or probing, and one DMA stop more not confirmed (bit 3). Nothing on the cards changes. Bit 4: an audio stop's INT bit 4 does not end its count, which is then left to the stop's sync or a sleep's settle (DMA_RUN read). Read at each sleep and each INT bit 4 (0: off)");

/*
 * Tests only (tests/cases/29-intx.sh, bare metal): the card's INTx is
 * untested, and under VFIO its line storms (spec/open-questions.md #43),
 * so by default the probe takes MSI or nothing
 */
static unsigned int exp_intx;
module_param_unsafe(exp_intx, uint, 0644);
MODULE_PARM_DESC(exp_intx,
		 "Test only; setting it taints the kernel. 0: MSI only, a probe without MSI fails (default); 1: MSI, else the shared legacy interrupt (INTx); 2: INTx even with MSI there; other values as 0. INTx is untested on this card. Read at each probe");

/* The interrupt types the probe may take (exp_intx) */
static unsigned int gc573_irq_types(void)
{
	switch (READ_ONCE(exp_intx)) {
	case 1:
		return PCI_IRQ_MSI | PCI_IRQ_INTX;
	case 2:
		return PCI_IRQ_INTX;
	default:
		return PCI_IRQ_MSI;
	}
}

/* gc573_rd(), with exp_mmio_ones on: all-ones now? */
bool gc573_mmio_ones_now(struct gc573 *gc)
{
	if (READ_ONCE(gc->mmio_ones_timed) &&
	    time_after_eq(jiffies, READ_ONCE(gc->mmio_ones_until))) {
		WRITE_ONCE(gc->mmio_ones, false);
		return false;
	}
	return true;
}

/* exp_mmio_ones: its reads start here if @mode is the one set */
static void gc573_mmio_ones_start(struct gc573 *gc, unsigned int mode)
{
	unsigned int ms = 0;

	if (READ_ONCE(exp_mmio_ones) != mode)
		return;
	if (mode == GC573_MMIO_ONES_BRIEF)
		ms = 1500;
	else if (mode == GC573_MMIO_ONES_LONG)
		ms = 25000;
	gc->mmio_ones_until = jiffies + msecs_to_jiffies(ms);
	gc->mmio_ones_timed = ms != 0;
	WRITE_ONCE(gc->mmio_ones, true);
	if (ms)
		dev_info(&gc->pdev->dev, "exp_mmio_ones %u: register reads return all-ones for %u ms\n",
			 mode, ms);
	else
		dev_info(&gc->pdev->dev, "exp_mmio_ones %u: register reads return all-ones from now on\n",
			 mode);
}

/*
 * GPIO (0x040) read-modify-write. Nothing is written when the read gives
 * all-ones: the card does not answer, and its every bit set is no state to
 * write back
 */
void gc573_gpio_update(struct gc573 *gc, u32 mask, u32 val)
{
	u32 v;

	spin_lock(&gc->gpio_lock);
	v = gc573_rd(gc, GC573_GPIO);
	if (v != U32_MAX)
		gc573_wr(gc, GC573_GPIO, (v & ~mask) | (val & mask));
	else
		dev_warn_once(&gc->pdev->dev, "GPIO update: the card does not answer (reads all-ones): not written\n");
	spin_unlock(&gc->gpio_lock);
}

/*
 * DMA_RUN (0x008): bit 1 runs the audio DMA, the other bits are unknown;
 * RD wrote the whole register only with video idle. Every change is a
 * read-modify-write under this lock (spec/audio.md "Driver notes"). An
 * all-ones read writes nothing: every run bit set is no state to write
 * back to a card that does not answer.
 */
void gc573_dma_run_update(struct gc573 *gc, u32 mask, u32 val)
{
	unsigned long flags;
	u32 v;

	spin_lock_irqsave(&gc->dma_run_lock, flags);
	v = gc573_rd(gc, GC573_DMA_RUN);
	if (v != U32_MAX)
		gc573_wr(gc, GC573_DMA_RUN, (v & ~mask) | (val & mask));
	else
		dev_warn_once(&gc->pdev->dev, "DMA_RUN update: the card does not answer (reads all-ones): not written\n");
	spin_unlock_irqrestore(&gc->dma_run_lock, flags);
}

/*
 * spec/init.md step 2, also the last step of a video stop and of the
 * quiesce: reset each domain in @mask in turn, in the spec's order (the
 * spec's sequence resets all three: gc573_reset_domains()). A domain's
 * bit reads back 1 once its reset is done. All-ones is no answer, not
 * done: -ENODEV at once.
 */
int gc573_reset_domain_mask(struct gc573 *gc, u32 mask)
{
	static const u32 domains[] = {
		GC573_RESET_DOMAIN_0, GC573_RESET_DOMAIN_8, GC573_RESET_DOMAIN_9,
	};
	struct device *dev = &gc->pdev->dev;
	unsigned int i, tries;
	int ret = 0;
	u32 v = 0;

	for (i = 0; i < ARRAY_SIZE(domains); i++) {
		if (!(mask & domains[i]))
			continue;
		gc573_wr(gc, GC573_RESET, domains[i]);
		for (tries = 1; tries <= GC573_RESET_TRIES; tries++) {
			fsleep(GC573_RESET_POLL_US);
			v = gc573_rd(gc, GC573_RESET);
			if (v == U32_MAX) {
				dev_err(dev, "reset domain %#x: the card does not answer (RESET reads all-ones)\n",
					domains[i]);
				return -ENODEV;
			}
			if (v & domains[i])
				break;
		}
		if (v & domains[i]) {
			dev_dbg(dev, "reset domain %#x done, %u poll(s), RESET=%#010x\n",
				domains[i], tries, v);
		} else {
			dev_err(dev, "reset domain %#x timeout, RESET=%#010x\n",
				domains[i], v);
			if (!ret)
				ret = -ETIMEDOUT;
		}
		msleep(GC573_RESET_SETTLE_MS);
	}
	return ret;
}

int gc573_reset_domains(struct gc573 *gc)
{
	return gc573_reset_domain_mask(gc, GC573_RESET_DOMAINS);
}

/* spec/init.md step 3 */
static int gc573_ddr_check(struct gc573 *gc)
{
	struct device *dev = &gc->pdev->dev;
	unsigned int recover;
	u32 v;

	for (recover = 0; ; recover++) {
		v = gc573_rd(gc, GC573_DDR_STATUS);
		if (v == U32_MAX) {
			dev_err(dev, "DDR check: the card does not answer (DDR_STATUS reads all-ones)\n");
			return -ENODEV;
		}
		if (v & GC573_DDR_READY)
			break;
		if (recover == GC573_DDR_RECOVER_TRIES) {
			dev_err(dev, "DDR not ready, DDR_STATUS=%#x\n", v);
			return -EIO;
		}
		dev_warn(dev, "DDR not ready, DDR_STATUS=%#x, recovery %u/%u\n",
			 v, recover + 1, GC573_DDR_RECOVER_TRIES);
		gc573_wr(gc, GC573_DDR_STATUS, GC573_DDR_RECOVER_1);
		gc573_wr(gc, GC573_DDR_STATUS, GC573_DDR_RECOVER_2);
		msleep(GC573_DDR_RECOVER_MS);
	}
	dev_dbg(dev, "DDR_STATUS=%#x\n", v);
	return 0;
}

/* spec/init.md step 8: set an enable bit until it reads back 1 */
static int gc573_gpio_enable(struct gc573 *gc, u32 bit)
{
	unsigned int tries;
	u32 v;

	for (tries = 1; tries <= GC573_GPIO_EN_TRIES; tries++) {
		gc573_gpio_update(gc, bit, bit);
		fsleep(GC573_GPIO_EN_WAIT_US);
		v = gc573_rd(gc, GC573_GPIO);
		if (v == U32_MAX) {
			dev_err(&gc->pdev->dev, "GPIO enable %#x: the card does not answer (GPIO reads all-ones)\n",
				bit);
			return -ENODEV;
		}
		if (v & bit)
			return 0;
	}
	dev_err(&gc->pdev->dev, "GPIO enable %#x timeout, GPIO=%#010x\n",
		bit, gc573_rd(gc, GC573_GPIO));
	return -ETIMEDOUT;
}

/* spec/init.md steps 10, 11: active-low reset pulse 1, 0, 1 */
static void gc573_gpio_reset_pulse(struct gc573 *gc, u32 bit,
				   unsigned long high_us, unsigned long low_us,
				   unsigned long settle_us)
{
	gc573_gpio_update(gc, bit, bit);
	fsleep(high_us);
	gc573_gpio_update(gc, bit, 0);
	fsleep(low_us);
	gc573_gpio_update(gc, bit, bit);
	fsleep(settle_us);
}

/* spec/interrupts.md "Enable / disable" */
static void gc573_irq_hw_enable(struct gc573 *gc)
{
	u32 status = gc573_rd(gc, GC573_INT_STATUS);

	gc573_wr(gc, GC573_INT_STATUS, status & GC573_INT_STALE_MASK);
	gc573_wr(gc, GC573_INT_ENABLE, GC573_INT_ENABLE_MASK);
}

static void gc573_irq_hw_disable(struct gc573 *gc)
{
	gc573_wr(gc, GC573_INT_ENABLE, 0);
	gc573_wr(gc, GC573_INT_STATUS, gc573_rd(gc, GC573_INT_STATUS));
}

static void gc573_card_dead(struct gc573 *gc, const char *why, bool locked);
static struct pci_driver gc573_pci_driver;

/*
 * DMA stops whose verdict is not in yet, every card's (final review F2):
 * the probe's (gc573_hw_stop_engines()), the teardown's (gc573_dma_stop())
 * and an audio stop from its write until INT bit 4, its sync or a settle
 * (gc573_audio.c). gc573_pm_dead_notify() and the sleep backstop
 * (gc573_sleep_prepare()) refuse a system sleep meanwhile, also where no
 * card's own notifier is there to (a probe, an unbind): a stop that fails
 * leaves the card dead, and a suspend would turn its bus mastering off.
 * Each counts from before its first write to after its verdict. Read only
 * in debugfs, gc573/stops (review R3: the tests check it is 0 after each
 * case).
 */
static atomic_t gc573_stops = ATOMIC_INIT(0);

void gc573_stop_begin(void)
{
	atomic_inc(&gc573_stops);
}

void gc573_stop_end(void)
{
	/* a death is recorded (gc573_dead_add()) before the count drops */
	smp_mb__before_atomic();
	atomic_dec(&gc573_stops);
}

/* The count as a system sleep sees it: exp_pm bit 3 adds one */
static int gc573_stops_now(unsigned int test)
{
	return atomic_read_acquire(&gc573_stops) +
	       !!(test & GC573_EXP_PM_STOP);
}

/*
 * Every card from its probe's start to its teardown's end (review R1),
 * dead or not: what the sleep backstop and gc573_pm_dead_notify() walk.
 * The card's own notifier comes later in the probe, and a sleep whose
 * notifiers ran before it does not see its streams. The struct outlives
 * its place here (gc573_card_leave() runs before the last v4l2_device
 * reference goes)
 */
static LIST_HEAD(gc573_cards);
static DEFINE_MUTEX(gc573_cards_lock);

/*
 * The probe's decision at its start, from reads alone, logged with what
 * it read (final review F1). Dead until reboot (gc573_card_dead()): no
 * register write, bus mastering untouched, and none of the driver's
 * memory given to the card. Only config space is written, harmlessly
 * (final review F7): pcim_enable_device() turns memory decode on and
 * clears Interrupt Disable, and gc573_dead_intx() sets it again at the
 * unwind. Dead are:
 * - a card that does not answer (all-ones): its DMA may run;
 * - bus mastering off with RESET's sticky done bits set: a driver brought
 *   the card up since its last device reset, and someone else turned bus
 *   mastering off after it, maybe under running DMA (this driver never
 *   does: an older gc573 letting go of the card, a kexec, a write to the
 *   card's sysfs enable file). The registers cannot tell that from a stop
 *   that was confirmed, and a card whose bus mastering went on again after
 *   such a cut read all-ones for some 15 s and stalled a CPU, and once hung
 *   the host (spec/pci.md). A device reset clears the bits (spec/init.md
 *   step 2): after a reboot, or a virtual machine's reset, the card is
 *   used again;
 * - bus mastering off and an engine on.
 * Bus mastering off on a card fresh from a device reset and idle, or on:
 * the engines are stopped and the stop read back (gc573_hw_stop_engines()).
 * Returns why the card is dead, or NULL. @run: DMA_RUN as read.
 */
static const char *gc573_entry_dead(struct gc573 *gc, u32 ver, u32 run, u32 vip)
{
	struct device *dev = &gc->pdev->dev;
	u32 rst = gc573_rd(gc, GC573_RESET);
	u32 gpio = gc573_rd(gc, GC573_GPIO);
	const char *verdict, *dead = NULL;
	bool off = gc->master_was_off;

	if (ver == U32_MAX || run == U32_MAX || vip == U32_MAX || rst == U32_MAX) {
		verdict = "dead until reboot, nothing written: the card does not answer";
		dead = "the card does not answer at the probe's start";
	} else if (off && (rst & GC573_RESET_STICKY)) {
		verdict = "dead until reboot, nothing written: bus mastering off after a bring-up";
		dead = "bus mastering off after a bring-up";
	} else if (off && ((run & GC573_DMA_RUN_AUDIO) || (vip & GC573_VIP_CTRL_OUT_EN))) {
		verdict = "dead until reboot, nothing written: bus mastering off and not idle";
		dead = "not idle at the probe's start with bus mastering off";
	} else if (off) {
		verdict = "brought up: bus mastering off, RESET as after a device reset, idle";
	} else {
		verdict = "the engines are stopped and checked";
	}
	dev_info(dev, "probe entry: bus mastering %s, RESET %#010x, GPIO %#010x, VERSION %08x, DMA_RUN %#010x, VIP_CTRL %#010x: %s\n",
		 off ? "off" : "on", rst, gpio, ver, run, vip, verdict);
	if (!dead)
		return NULL;
	if (ver == U32_MAX || run == U32_MAX || vip == U32_MAX || rst == U32_MAX)
		dev_err(dev, "the card does not answer (VERSION %08x DMA_RUN %#010x VIP_CTRL %#010x RESET %#010x): its DMA may run; nothing is written to the card\n",
			ver, run, vip, rst);
	else if (rst & GC573_RESET_STICKY)
		dev_err(dev, "bus mastering was off when the probe started, and RESET %#010x shows a bring-up since the card's last reset: another owner turned it off after that, maybe under running DMA (an older gc573 letting go of the card, a kexec, a write to the card's sysfs enable file), and on again it can stall the machine (spec/pci.md). Nothing is written to the card; a reboot resets it (in a virtual machine: a reboot of the virtual machine), and gc573 takes it then\n",
			rst);
	else
		dev_err(dev, "bus mastering was off when the probe started, and the card does not read idle (VERSION %08x DMA_RUN %#010x VIP_CTRL %#010x): a previous owner may have turned it off under running DMA, and on again it can stall the machine (spec/pci.md); nothing is written to the card\n",
			ver, run, vip);
	return dead;
}

/*
 * Probe, with MMIO only, before bus mastering goes on (spec/init.md step
 * 2, and what comes before it). The card keeps its registers from one
 * owner to the next (spec/pci.md), and RD leaves its DMA running when it
 * unloads (spec/init.md "Remove / quiesce"): an engine a previous owner
 * left armed (a driver, a virtual machine through VFIO, a crashed kernel)
 * would write to that owner's memory as soon as bus mastering is on. So
 * first the decision (gc573_entry_dead()); then interrupts off with their
 * status cleared, the audio DMA and the video output off as the spec's
 * stops do, every video channel disarmed, then step 2's domain resets.
 * VERSION is read again after the resets, for gc573_answer_check(), and
 * DMA_RUN and VIP_CTRL must read the engines stopped, as at the teardown
 * (gc573_dma_stop()). If the stop cannot be completed or confirmed once
 * the slots point at the dummy list, that list and the audio buffers are
 * kept (gc573_dma_dead()).
 */
static int gc573_hw_stop_engines(struct gc573 *gc)
{
	unsigned int fault = READ_ONCE(gc573_exp_stop_fault);
	struct device *dev = &gc->pdev->dev;
	const char *dead;
	u32 ver, run, vip;
	int ret;

	ver = gc573_rd(gc, GC573_VERSION);
	run = gc573_rd(gc, GC573_DMA_RUN);
	vip = gc573_rd(gc, GC573_VIP_CTRL);
	dev_dbg(dev, "state at probe: INT_ENABLE=%#010x INT_STATUS=%#010x\n",
		gc573_rd(gc, GC573_INT_ENABLE), gc573_rd(gc, GC573_INT_STATUS));
	/* tests only: an idle card, read as one a previous owner left busy */
	if (READ_ONCE(exp_probe_armed) && run != U32_MAX) {
		u32 armed = run | GC573_DMA_RUN_AUDIO;

		dev_warn(dev, "exp_probe_armed: DMA_RUN %#010x read as %#010x (the audio DMA on)\n",
			 run, armed);
		run = armed;
	}
	dead = gc573_entry_dead(gc, ver, run, vip);
	if (dead) {
		gc573_card_dead(gc, dead, true);
		return -ENODEV;
	}

	/* from the stop's first write to its verdict: no system sleep */
	gc573_stop_begin();
	gc573_irq_hw_disable(gc);
	if (run & GC573_DMA_RUN_AUDIO)
		gc573_dma_run_update(gc, GC573_DMA_RUN_AUDIO, 0);
	if (vip & GC573_VIP_CTRL_OUT_EN)
		gc573_wr(gc, GC573_VIP_CTRL, vip & ~GC573_VIP_CTRL_OUT_EN);
	gc573_video_disarm(gc);		/* every slot on the dummy list too */
	if ((run & GC573_DMA_RUN_AUDIO) || (vip & GC573_VIP_CTRL_OUT_EN))
		dev_info(dev, "DMA running at probe (DMA_RUN %#010x, VIP_CTRL %#010x): stopped before bus mastering\n",
			 run, vip);

	/* 2: reset domains */
	ret = gc573_reset_domains(gc);
	gc->fw_version = gc573_rd(gc, GC573_VERSION);
	if (!ret && gc->fw_version != ver) {
		dev_err(dev, "the card stopped answering during the resets (VERSION %08x, %08x before)\n",
			gc->fw_version, ver);
		ret = -ENODEV;
	}
	if (!ret) {
		/* the stop read back, as gc573_dma_stop() reads it */
		run = gc573_rd(gc, GC573_DMA_RUN);
		vip = gc573_rd(gc, GC573_VIP_CTRL);
		/* tests only: a stop confirmed, counted as failed */
		if ((fault & GC573_STOP_FAULT_PROBE) && run != U32_MAX &&
		    vip != U32_MAX && !(run & GC573_DMA_RUN_AUDIO) &&
		    !(vip & GC573_VIP_CTRL_OUT_EN)) {
			dev_warn(dev, "exp_stop_fault %#x: the probe stop was confirmed (DMA_RUN %#010x VIP_CTRL %#010x), counted as the audio DMA still on\n",
				 fault, run, vip);
			run |= GC573_DMA_RUN_AUDIO;
		}
		if (run == U32_MAX || vip == U32_MAX ||
		    (run & GC573_DMA_RUN_AUDIO) || (vip & GC573_VIP_CTRL_OUT_EN)) {
			dev_err(dev, "the stop of the engines at probe is not confirmed: %s, DMA_RUN %#010x VIP_CTRL %#010x\n",
				run == U32_MAX || vip == U32_MAX ?
				"the card does not answer" : "DMA still on", run, vip);
			ret = -ENODEV;
		}
	}
	if (ret)
		gc573_dma_dead(gc, "the stop of the engines at probe failed", true);
	else
		gc->master_unchecked = false;
	gc573_stop_end();
	return ret;
}

/*
 * Before the PCI enable: bus mastering as the card's last owner left it
 * (firmware leaves it on, too). Off: noted for gc573_entry_dead(), which
 * then has it turned on only for a card fresh from a device reset and
 * idle. On, with the card not reading idle (an engine on, all-ones, or
 * BAR0 not readable): a previous owner may have left DMA running, and
 * gc573_master_guard() must leave the card as one whose stop failed if the
 * probe ends before the stop was confirmed. Read through a mapping of its
 * own, so that nothing of the probe's can fail before the guard is in
 * place.
 */
static bool gc573_master_unchecked(struct gc573 *gc)
{
	struct pci_dev *pdev = gc->pdev;
	void __iomem *m;
	u32 run, vip;
	u16 cmd;

	pci_read_config_word(pdev, PCI_COMMAND, &cmd);
	gc->master_was_off = cmd != (u16)~0 && !(cmd & PCI_COMMAND_MASTER);
	if (gc->master_was_off)
		return false;
	/* tests only: exp_mmio_ones 1 has the card read all-ones from here */
	if (cmd == (u16)~0 || !(cmd & PCI_COMMAND_MEMORY) ||
	    READ_ONCE(exp_mmio_ones) == GC573_MMIO_ONES_PROBE)
		return true;
	m = pci_iomap_range(pdev, 0, 0, GC573_BAR0_SIZE);
	if (!m)
		return true;
	run = readl(m + GC573_DMA_RUN);
	vip = readl(m + GC573_VIP_CTRL);
	pci_iounmap(pdev, m);
	return run == U32_MAX || vip == U32_MAX ||
	       (run & GC573_DMA_RUN_AUDIO) || (vip & GC573_VIP_CTRL_OUT_EN);
}

/* After bus mastering goes on: up to this long for the card to answer */
#define GC573_ANSWER_WAIT_MS		20000
#define GC573_ANSWER_POLL_MS		100

/*
 * After bus mastering and the IRQ vectors: VERSION must read what it read
 * just before (gc573_hw_stop_engines()). A card whose bus mastering had
 * been turned off mid-transfer read all-ones for some 15 s once the next
 * probe turned it on again, and stalled a CPU meanwhile (spec/pci.md). So
 * wait for it, bounded, and say how long it took; a card that does not
 * answer again is left as one whose stop failed, and keeps the memory it
 * may target (gc573_dma_dead()).
 */
static int gc573_answer_check(struct gc573 *gc, unsigned long t_master)
{
	struct device *dev = &gc->pdev->dev;
	unsigned long end = t_master + msecs_to_jiffies(GC573_ANSWER_WAIT_MS);
	u32 v = gc573_rd(gc, GC573_VERSION);

	if (v == gc->fw_version)
		return 0;
	dev_warn(dev, "VERSION reads %08x since bus mastering went on (%08x before): the card is not ready; waiting up to %u s\n",
		 v, gc->fw_version, GC573_ANSWER_WAIT_MS / 1000);
	while (time_before(jiffies, end)) {
		msleep(GC573_ANSWER_POLL_MS);
		v = gc573_rd(gc, GC573_VERSION);
		if (v == gc->fw_version) {
			dev_warn(dev, "the card answers again, %u ms after bus mastering went on\n",
				 jiffies_to_msecs(jiffies - t_master));
			return 0;
		}
	}
	gc573_dma_dead(gc, "the card stopped answering after bus mastering was enabled",
		       true);
	return -ENODEV;
}

/*
 * spec/init.md steps 3-11. Step 1 (PCI) is done by the caller, step 2
 * before bus mastering (gc573_hw_stop_engines()).
 */
static int gc573_hw_init(struct gc573 *gc)
{
	struct device *dev = &gc->pdev->dev;
	int ret;

	/* 3: on-board DDR ready */
	ret = gc573_ddr_check(gc);
	if (ret)
		return ret;

	/* 4: version, read before bus mastering and checked after it */
	dev_info(dev, "FPGA version %08x\n", gc->fw_version);

	/* 5: I2C clocks: bus 0, bus 1, bus 2 */
	gc573_wr(gc, GC573_I2C0_BASE + GC573_OC_PRERLO, GC573_I2C0_PRESCALE);
	gc573_wr(gc, GC573_I2C0_BASE + GC573_OC_PRERHI, 0);
	gc573_wr(gc, GC573_I2C0_BASE + GC573_OC_CTR, GC573_OC_CTR_EN);
	gc573_wr(gc, GC573_I2C1_PRESCALE, GC573_I2C1_PRESCALE_VAL);
	gc573_wr(gc, GC573_I2C2_BASE + GC573_OC_PRERLO, GC573_I2C2_PRESCALE);
	gc573_wr(gc, GC573_I2C2_BASE + GC573_OC_PRERHI, 0);
	gc573_wr(gc, GC573_I2C2_BASE + GC573_OC_CTR, GC573_OC_CTR_EN);

	/* 6: clear stale interrupt status, enable interrupts */
	gc573_irq_hw_enable(gc);

	/* 7: scalers out of reset */
	gc573_wr(gc, GC573_SCALER_RESET, GC573_SCALER_RUN);

	/* 8: GPIO enables */
	ret = gc573_gpio_enable(gc, GC573_GPIO_EN4);
	if (!ret)
		ret = gc573_gpio_enable(gc, GC573_GPIO_EN6);
	if (ret)
		return ret;

	/* 9: clear GPIO bit 1 */
	fsleep(2000);
	gc573_gpio_update(gc, GC573_GPIO_BIT1, 0);
	fsleep(2000);

	/* 10, 11: on-board chip resets */
	gc573_gpio_reset_pulse(gc, GC573_GPIO_RST5_N, 5000, 10000, 5000);
	gc573_gpio_reset_pulse(gc, GC573_GPIO_RST8_N, 2000, 2000, 2000);
	msleep(GC573_CHIP_RESET_SETTLE_MS);

	dev_dbg(dev, "init done: GPIO=%#010x\n", gc573_rd(gc, GC573_GPIO));
	return 0;
}

/*
 * The cards whose DMA stop could not be confirmed in this boot, or that
 * were refused at the probe's start (gc573_card_dead(),
 * gc573_entry_dead()), by PCI domain, bus and function: never probed
 * again, also not as a new pci_dev after a remove and rescan. Once one is
 * here the module stays loaded, and with it this record.
 */
#define GC573_DEAD_MAX			8
static struct {
	int domain;
	unsigned int bus, devfn;
} gc573_dead[GC573_DEAD_MAX];
static unsigned int gc573_ndead;
static DEFINE_MUTEX(gc573_dead_lock);

static bool gc573_dead_has(struct pci_dev *pdev)
{
	bool found = false;
	unsigned int i;

	mutex_lock(&gc573_dead_lock);
	for (i = 0; i < gc573_ndead; i++)
		if (gc573_dead[i].domain == pci_domain_nr(pdev->bus) &&
		    gc573_dead[i].bus == pdev->bus->number &&
		    gc573_dead[i].devfn == pdev->devfn)
			found = true;
	mutex_unlock(&gc573_dead_lock);
	return found;
}

static void gc573_dead_add(struct pci_dev *pdev)
{
	mutex_lock(&gc573_dead_lock);
	if (gc573_ndead < GC573_DEAD_MAX) {
		gc573_dead[gc573_ndead].domain = pci_domain_nr(pdev->bus);
		gc573_dead[gc573_ndead].bus = pdev->bus->number;
		gc573_dead[gc573_ndead].devfn = pdev->devfn;
		gc573_ndead++;
	} else {
		dev_err(&pdev->dev, "more than %d cards whose stop failed: this one is not recorded, and after a remove and rescan it could be probed again\n",
			GC573_DEAD_MAX);
	}
	mutex_unlock(&gc573_dead_lock);
}

static unsigned int gc573_dead_count(void)
{
	unsigned int n;

	mutex_lock(&gc573_dead_lock);
	n = gc573_ndead;
	mutex_unlock(&gc573_dead_lock);
	return n;
}

static int gc573_dead_cards_get(char *buf, const struct kernel_param *kp)
{
	unsigned int i;
	int n = 0;

	mutex_lock(&gc573_dead_lock);
	for (i = 0; i < gc573_ndead; i++)
		n += scnprintf(buf + n, PAGE_SIZE - n, "%04x:%02x:%02x.%u\n",
			       gc573_dead[i].domain, gc573_dead[i].bus,
			       PCI_SLOT(gc573_dead[i].devfn),
			       PCI_FUNC(gc573_dead[i].devfn));
	mutex_unlock(&gc573_dead_lock);
	return n;
}

static int gc573_dead_cards_set(const char *val, const struct kernel_param *kp)
{
	return -EPERM;
}

static const struct kernel_param_ops gc573_dead_cards_ops = {
	.set = gc573_dead_cards_set,
	.get = gc573_dead_cards_get,
};
module_param_cb(dead_cards, &gc573_dead_cards_ops, NULL, 0444);
MODULE_PARM_DESC(dead_cards,
		 "Read only: the cards (PCI addresses) whose DMA stop could not be confirmed in this boot, or that were refused at the probe's start (bus mastering off after a bring-up). Each keeps bus mastering as it is and any memory it was given, and gets no driver, until reboot");

/*
 * The card's DMA may still run (spec/pci.md): leave the card as it is
 * until reboot, and never turn its bus mastering off; if it was off when
 * the probe started, it stays off (gc573_entry_dead()). Without MMIO, so
 * that gc573_master_guard() can use it too.
 * - An enable that is never undone, besides the probe's own: pcim's
 *   disable at the teardown then leaves the device enabled and bus
 *   mastering on (pci_disable_device() turns it off only with the last
 *   enable gone). A dead card is probed only once a boot, so it does not
 *   add up.
 * - A runtime PM usage count that is never put, with the card resumed if
 *   it was counted suspended, and the probe's own reference kept too
 *   (gc573_rpm_put()): with no driver and power/control at auto, the PCI
 *   core would count the card suspended while it stays in D0
 *   (pci_pm_runtime_suspend()), and the port above it could then suspend
 *   under its DMA.
 * - No driver takes the card again: not this one, and not vfio-pci, whose
 *   release (a VM's end) turns bus mastering off (gc573_block_drivers(),
 *   compat.h: complete where the kernel has pci_dev.match_driver, up to
 *   v6.15, weaker without it; modinfo's dead_block says which).
 *   A new pci_dev of it, after a remove and rescan, gets refused by this
 *   driver's record, but nothing keeps other drivers from that one
 *   (vfio-pci through new_id or driverctl, then a VM's end).
 * - The module stays loaded, and with it the record. A stop that fails
 *   while the module unloads cannot hold it: then only
 *   gc573_block_drivers() does.
 * No stream starts again; bus 1 and the HDMI poll stop too.
 * Process context. @locked: the caller holds the device lock, or runs
 * for a task that holds it and waits (probe, devres, shutdown); not an
 * ioctl, a worker or an ALSA callback (compat.h, gc573_block_drivers()).
 */
static void gc573_card_dead(struct gc573 *gc, const char *why, bool locked)
{
	struct pci_dev *pdev = gc->pdev;
	u16 cmd;

	WRITE_ONCE(gc->dma_dead, true);
	WRITE_ONCE(gc->vid.dead, true);
	WRITE_ONCE(gc->hdmi.polling, false);
	/*
	 * Never fails (review of the R fixes, S2): the probe's own enable is
	 * there, and the sysfs enable file refuses while a driver is bound.
	 * It makes root write 0 twice to a dead card's enable file, after the
	 * unbind, before the PCI core turns its bus mastering off
	 */
	if (pci_enable_device(pdev))
		dev_err(&pdev->dev, "cannot take a second enable: after the unbind, one write of 0 to the card's sysfs enable file would turn bus mastering off\n");
	/*
	 * Never put: no runtime suspend, of it or of the port above it. A
	 * card already counted suspended is resumed (final review F4)
	 */
	pm_runtime_get_sync(&pdev->dev);
	gc573_block_drivers(pdev, &gc573_pci_driver, locked);
	gc573_dead_add(pdev);
	/*
	 * A system sleep whose notifiers already ran (final review F2): its
	 * freezer and the device suspend after it stop at a wakeup event. One
	 * that comes between the notifiers and freeze_processes(), which
	 * clears such events, goes unseen there; the sleep backstop refuses
	 * that sleep at its prepare (gc573_sleep_prepare(); open question 44)
	 */
	pm_system_wakeup();
	__module_get(THIS_MODULE);
	pci_read_config_word(pdev, PCI_COMMAND, &cmd);
	if (cmd != (u16)~0 && !(cmd & PCI_COMMAND_MASTER))
		dev_err(&pdev->dev, "%s: bus mastering stays off, and the card gets no driver until reboot; reboot before using the card again\n",
			why);
	else
		dev_err(&pdev->dev, "%s: the card keeps bus mastering and gets no driver until reboot; reboot before using the card again\n",
			why);
}

/*
 * A DMA stop could not be confirmed (no INT bit 0 and no domain reset, an
 * engine still on after the teardown's stop, or a card that does not
 * answer): the audio DMA stopped as the quiesce does, then
 * gc573_card_dead(). The memory the card was given may still be written,
 * so it is kept for good, DMA-mapped, from here on: the buffers the card
 * was given (gc573_buf_cleanup()), their lists, the dummy list and the
 * audio buffers. A reboot gives it back. Called in process context;
 * @locked as for gc573_card_dead().
 */
void gc573_dma_dead(struct gc573 *gc, const char *why, bool locked)
{
	struct device *dev = &gc->pdev->dev;
	u32 run, vip;
	long kept;

	if (READ_ONCE(gc->dma_dead))
		return;
	gc573_audio_quiesce(gc);
	run = gc573_rd(gc, GC573_DMA_RUN);
	vip = gc573_rd(gc, GC573_VIP_CTRL);
	gc573_card_dead(gc, why, locked);
	kept = atomic_long_read(&gc->vid.exposed_bytes) + PAGE_SIZE +
	       GC573_AUD_BUF_BYTES;
	dev_warn(dev, "%ld KiB of DMA memory kept until reboot: the card did not confirm its DMA stopped (after the stop DMA_RUN %#010x VIP_CTRL %#010x)\n",
		 kept >> 10, run, vip);
}

/*
 * Devres, added right after pcim_enable_device() if bus mastering was on
 * when the probe started and the card did not read idle
 * (gc573_master_unchecked()): it runs after every other teardown action
 * and just before pcim's disable (which leaves bus mastering on: the
 * driver's own enable, gc573_probe()). A previous owner may have left DMA
 * running, so a probe that ends before gc573_hw_stop_engines() confirmed
 * the engines stopped leaves the card as one whose stop failed: no driver
 * may take it, and no system sleep. The card was given none of the
 * driver's memory before that point.
 */
static void gc573_master_guard(void *data)
{
	struct gc573 *gc = data;

	if (!gc->master_unchecked || READ_ONCE(gc->dma_dead))
		return;
	dev_warn(&gc->pdev->dev, "bus mastering was on when the probe started, and the card did not read idle: a previous owner may have left its DMA running\n");
	gc573_card_dead(gc, "the probe failed before the engines were stopped",
			true);
}

/*
 * Before any of the driver's DMA memory goes back (remove, a probe that
 * fails once the video device or the ALSA card exists): every engine
 * stopped for good, the domains reset (spec/init.md "Remove / quiesce"
 * steps 1 and 3), and the stop checked by what DMA_RUN and VIP_CTRL read
 * back. Interrupts stay on: the HDMI teardown still uses bus 1. Runs once,
 * from the first teardown action that frees DMA memory, under the device
 * lock (devres, shutdown).
 */
void gc573_dma_stop(struct gc573 *gc)
{
	unsigned int fault = READ_ONCE(gc573_exp_stop_fault);
	struct device *dev = &gc->pdev->dev;
	u32 run, vip;

	if (gc->dma_stopped)
		return;
	gc->dma_stopped = true;

	/* tests only: a stop that starts late; the DMA memory stays till then */
	if (fault & GC573_STOP_FAULT_LATE) {
		dev_warn(dev, "exp_stop_fault %#x: the teardown stop starts in %u ms\n",
			 fault, GC573_STOP_FAULT_SLOW_MS);
		msleep(GC573_STOP_FAULT_SLOW_MS);
	}

	/* from the stop's first write to its verdict: no system sleep */
	gc573_stop_begin();
	mutex_lock(&gc->vid.lock);
	gc->vid.dead = true;
	if (gc573_rd(gc, GC573_VIP_CTRL) & GC573_VIP_CTRL_OUT_EN)
		gc573_video_hw_stop(gc, true);
	mutex_unlock(&gc->vid.lock);
	/* a held stream's deadline: nothing queues it once dead is set */
	cancel_delayed_work_sync(&gc->vid.hold_work);
	gc573_audio_quiesce(gc);

	gc573_reset_domains(gc);
	run = gc573_rd(gc, GC573_DMA_RUN);
	vip = gc573_rd(gc, GC573_VIP_CTRL);
	/* tests only: the verdict held */
	if (fault & GC573_STOP_FAULT_HOLD) {
		dev_warn(dev, "exp_stop_fault %#x: the teardown stop holds its verdict for %u ms\n",
			 fault, GC573_STOP_FAULT_SLOW_MS);
		msleep(GC573_STOP_FAULT_SLOW_MS);
	}
	/* tests only: a confirmed stop, counted as failed */
	if ((fault & GC573_STOP_FAULT_AUDIO) && run != U32_MAX &&
	    vip != U32_MAX && !(run & GC573_DMA_RUN_AUDIO) &&
	    !(vip & GC573_VIP_CTRL_OUT_EN)) {
		dev_warn(dev, "exp_stop_fault %#x: the teardown stop was confirmed (DMA_RUN %#010x VIP_CTRL %#010x), counted as the audio DMA still on\n",
			 fault, run, vip);
		run |= GC573_DMA_RUN_AUDIO;
	}
	if ((run & GC573_DMA_RUN_AUDIO) || (vip & GC573_VIP_CTRL_OUT_EN)) {
		dev_err(dev, "teardown stop failed: %s, DMA_RUN %#010x VIP_CTRL %#010x\n",
			run == U32_MAX || vip == U32_MAX ?
			"the card does not answer" : "DMA still on", run, vip);
		gc573_dma_dead(gc, "teardown stop failed", true);
	}
	gc573_stop_end();
}

/*
 * spec/init.md "Remove / quiesce". Runs from devres on remove and on probe
 * failure, after the child devices are gone and before the IRQ is freed.
 */
static void gc573_quiesce(void *data)
{
	struct gc573 *gc = data;

	/* 1: stop video and audio, and never start them again */
	gc573_dma_stop(gc);

	/* 2: interrupts off, status cleared */
	gc573_irq_hw_disable(gc);

	/* 3: reset domains */
	gc573_reset_domains(gc);

	dev_dbg(&gc->pdev->dev, "quiesced: INT_ENABLE=%#010x INT_STATUS=%#010x RESET=%#010x\n",
		gc573_rd(gc, GC573_INT_ENABLE), gc573_rd(gc, GC573_INT_STATUS),
		gc573_rd(gc, GC573_RESET));

	/*
	 * A card that died under an ioctl, a worker or an ALSA callback (the
	 * ALSA card's disconnect, in gc573_audio_free(), runs sync_stop after
	 * gc573_dma_stop()) got its block from a work item, which waits for
	 * the device lock: here, under that lock, it is written in place
	 * before the unbind ends (gc573_block_drivers())
	 */
	if (READ_ONCE(gc->dma_dead))
		gc573_block_drivers(gc->pdev, &gc573_pci_driver, true);

	/* 4: IRQ, then the card's own DMA memory, go after this (devres) */
}

/*
 * Hard handler: claim and ack the enabled bits that are set. Audio is
 * serviced here: a period has to leave its DMA buffer within 10 ms, and
 * its timestamp is the interrupt's. The rest is deferred to the thread.
 * Acking here keeps a shared INTx line from staying asserted while the
 * thread runs. spec/interrupts.md.
 */
static irqreturn_t gc573_irq(int irq, void *data)
{
	struct gc573 *gc = data;
	u32 status, pending, audio, done = 0;
	u64 ns = 0;

	status = gc573_rd(gc, GC573_INT_STATUS);
	if (status == U32_MAX)		/* device not responding */
		return IRQ_NONE;
	atomic_or(status, &gc->irq_seen);

	pending = status & GC573_INT_ENABLE_MASK;
	if (!pending)
		return IRQ_NONE;

	/* frame and period timestamps as close to the event as they get */
	if (pending & (GC573_INT_VID_DONE | GC573_INT_AUD_DONE))
		ns = ktime_get_ns();
	if (pending & GC573_INT_VID_DONE)
		WRITE_ONCE(gc->vid.irq_ns, ns);
	/* RD reads AUDIO_DONE before the ack (spec/audio.md "Running") */
	if (pending & GC573_INT_AUD_DONE)
		done = gc573_rd(gc, GC573_AUDIO_DONE);

	/* write 1 to clear exactly the bits taken for service */
	gc573_wr(gc, GC573_INT_STATUS, pending);

	audio = pending & (GC573_INT_AUD_STOP | GC573_INT_AUD_DONE);
	if (audio)
		gc573_audio_irq(gc, audio, done, ns);
	pending &= ~audio;
	if (!pending)
		return IRQ_HANDLED;
	atomic_or(pending, &gc->irq_pending);
	return IRQ_WAKE_THREAD;
}

static irqreturn_t gc573_irq_thread(int irq, void *data)
{
	struct gc573 *gc = data;
	u32 pending = atomic_xchg(&gc->irq_pending, 0);

	/* bits 8, 9: enabled by the spec's sequence, meaning unknown: ack only */
	if (pending & (GC573_INT_UNK8 | GC573_INT_UNK9))
		dev_dbg_ratelimited(&gc->pdev->dev, "interrupt %#x (bits 8/9)\n",
				    pending);

	if (pending & GC573_INT_I2C1)
		gc573_i2c1_irq(gc);

	if (pending & GC573_INT_VID_DONE)
		gc573_video_irq_done(gc);
	if (pending & GC573_INT_VID_TERM)
		gc573_video_irq_term(gc);

	return IRQ_HANDLED;
}

static void gc573_release(struct v4l2_device *v4l2_dev)
{
	struct gc573 *gc = container_of(v4l2_dev, struct gc573, v4l2_dev);

	gc573_video_release(gc);
	kfree(gc);
}

static void gc573_v4l2_put(void *data)
{
	struct gc573 *gc = data;

	v4l2_device_unregister(&gc->v4l2_dev);
	v4l2_device_put(&gc->v4l2_dev);
}

/*
 * Devres, the teardown's last but two action: the runtime PM reference
 * the probe took (gc573_probe()), put once every stop is done and
 * confirmed. Never for a dead card (gc573_card_dead() takes one more).
 */
static void gc573_rpm_put(void *data)
{
	struct gc573 *gc = data;

	if (!READ_ONCE(gc->dma_dead))
		pm_runtime_put(&gc->pdev->dev);
}

/*
 * Devres, added before pcim_enable_device(), so after pcim's disable: a
 * dead card's INTx stays disabled. The MSI teardown enables it again
 * (pci_msi_shutdown()), and a wedged card that asserts it would hold a
 * line another driver may share until the kernel turns the line off for
 * all of them; the card may not honour INTx Disable at all
 * (spec/open-questions.md #43). Not written if config space reads
 * all-ones.
 */
static void gc573_dead_intx(void *data)
{
	struct gc573 *gc = data;
	u16 cmd;

	if (!READ_ONCE(gc->dma_dead))
		return;
	pci_read_config_word(gc->pdev, PCI_COMMAND, &cmd);
	if (cmd != (u16)~0)
		pci_intx(gc->pdev, 0);
}

/*
 * System sleep. With no PM callbacks of the driver's, the PCI core turns
 * bus mastering off for suspend, hibernation and the restore of an image
 * (pci_pm_default_suspend()), whatever the card does; spec/pci.md forbids
 * that while its DMA may run. So no sleep while a stream is on, and from
 * the notice of one to its end no stream starts. An idle card sleeps as
 * the core has it (and needs a rebind or a reboot after a sleep that cut
 * its power). Three guards refuse a sleep:
 * - gc573_pm_dead_notify(), from the module's load to its unload: a card
 *   dead, or a stop whose verdict is not in;
 * - gc573_pm_notify(), each card's, from before the card's nodes exist:
 *   its streams; and it keeps new ones from starting until the sleep ends;
 * - the sleep backstop, gc573_sleep_prepare(): all of that again, after
 *   the freezer, for what the notifiers could not see (review R1, R2).
 */

/*
 * Why @gc must not go to sleep now, or NULL; vid.lock and aud.lock held.
 * @test: exp_pm
 */
static const char *gc573_sleep_busy(struct gc573 *gc, unsigned int test)
{
	/*
	 * A stop that failed under vid.lock while gc573_pm_dead_notify(),
	 * which runs first, found no card dead yet: the stream is off by now
	 */
	if (READ_ONCE(gc->dma_dead))
		return "the card did not confirm its DMA stopped";
	if (vb2_is_streaming(&gc->vid.queue))
		return "a video stream is on";
	if (gc->aud.running)
		return "an audio stream is on";
	if (gc573_audio_stop_unconfirmed(gc))
		return "an audio stop is not confirmed (no INT bit 4, the audio DMA still on)";
	if (test & GC573_EXP_PM_VIDEO)
		return "exp_pm: a video stream counts as on";
	if (test & GC573_EXP_PM_AUDIO)
		return "exp_pm: an audio stream counts as on";
	return NULL;
}

static int gc573_pm_notify(struct notifier_block *nb, unsigned long action,
			   void *data)
{
	struct gc573 *gc = container_of(nb, struct gc573, pm_nb);
	unsigned int test = READ_ONCE(gc573_exp_pm);
	const char *busy = NULL;
	bool sleeping;

	switch (action) {
	case PM_SUSPEND_PREPARE:
	case PM_HIBERNATION_PREPARE:
	case PM_RESTORE_PREPARE:
		/* tests only: the backstop alone decides */
		if (test & GC573_EXP_PM_NOTIFY_OFF)
			return NOTIFY_DONE;
		sleeping = true;
		break;
	case PM_POST_SUSPEND:
	case PM_POST_HIBERNATION:
	case PM_POST_RESTORE:
		sleeping = false;
		break;
	default:
		return NOTIFY_DONE;
	}
	mutex_lock(&gc->vid.lock);
	spin_lock_irq(&gc->aud.lock);
	if (sleeping)
		busy = gc573_sleep_busy(gc, test);
	if (!busy)
		gc->sleeping = sleeping;
	spin_unlock_irq(&gc->aud.lock);
	mutex_unlock(&gc->vid.lock);
	if (!busy)
		return NOTIFY_DONE;
	dev_warn(&gc->pdev->dev, "system sleep refused: %s, and the PCI core would turn bus mastering off under its DMA\n",
		 busy);
	return notifier_from_errno(-EBUSY);
}

/* Counted audio stops INT bit 4 did not end, found confirmed (review R3) */
static void gc573_cards_settle(void)
{
	struct gc573 *gc;

	mutex_lock(&gc573_cards_lock);
	list_for_each_entry(gc, &gc573_cards, node)
		gc573_audio_stop_settle(gc);
	mutex_unlock(&gc573_cards_lock);
}

/*
 * The refusals no card's look is needed for: a card dead, or a stop whose
 * verdict is not in. -EBUSY with the reason in @why, or 0. @test: exp_pm
 */
static int gc573_sleep_refusal(unsigned int test, char *why, size_t len)
{
	unsigned int n;
	int stops;

	/* the count first: a stop's death is recorded before its count drops */
	stops = gc573_stops_now(test);
	n = gc573_dead_count();
	if (n) {
		snprintf(why, len,
			 "%u card(s) did not confirm their DMA stopped, or were refused at the probe's start (bus mastering off after a bring-up): see dead_cards. The PCI core would turn bus mastering off; reboot first",
			 n);
		return -EBUSY;
	}
	if (stops <= 0)
		return 0;
	snprintf(why, len,
		 "%d DMA stop(s) not confirmed yet (a probe, an unbind or an audio stop), and if one fails, the PCI core would turn bus mastering off under the card's DMA; try again in a moment",
		 stops);
	return -EBUSY;
}

/*
 * Every card's, from the module's load to its unload: a card dead, or a
 * stop whose verdict is not in (gc573_stops: in a probe or an unbind no
 * card's own notifier is there). A death after this ran calls
 * pm_system_wakeup() (gc573_card_dead()), and the backstop sees it.
 */
static int gc573_pm_dead_notify(struct notifier_block *nb,
				unsigned long action, void *data)
{
	unsigned int test = READ_ONCE(gc573_exp_pm);
	char why[256];

	if (action != PM_SUSPEND_PREPARE && action != PM_HIBERNATION_PREPARE &&
	    action != PM_RESTORE_PREPARE)
		return NOTIFY_DONE;
	if (test & GC573_EXP_PM_NOTIFY_OFF) {
		pr_warn("%s: exp_pm %#x: the PM notifiers let this system sleep through, and the sleep backstop alone decides\n",
			KBUILD_MODNAME, test);
		return NOTIFY_DONE;
	}
	gc573_cards_settle();
	if (!gc573_sleep_refusal(test, why, sizeof(why)))
		return NOTIFY_DONE;
	pr_warn("%s: system sleep refused: %s\n", KBUILD_MODNAME, why);
	return notifier_from_errno(-EBUSY);
}

static struct notifier_block gc573_pm_dead_nb = {
	.notifier_call = gc573_pm_dead_notify,
};

static void gc573_pm_unregister(void *data)
{
	struct gc573 *gc = data;

	unregister_pm_notifier(&gc->pm_nb);
}

/*
 * The sleep backstop (review R1, R2), the prepare of a device of the
 * module's own (gc573-sleep). The PM core calls every device's prepare
 * after the freezer, once the probes under way have ended, and before any
 * device's suspend or freeze callback (dpm_prepare()), where the PCI core
 * would turn a card's bus mastering off; an error ends the sleep there.
 * The notifiers refuse earlier and say why. This refuses what they could
 * not see: a card whose own notifier came after the chain ran (its nodes
 * appear before the freezer, and a program can start a stream), and a
 * death or a stop after the notifiers (under hibernation the filesystems'
 * sync between the two leaves seconds). User space is frozen and probing
 * blocked by now, so what this finds holds until the sleep ends.
 */
static int gc573_sleep_prepare(struct device *dev)
{
	unsigned int test = READ_ONCE(gc573_exp_pm);
	const char *busy = NULL;
	char card[32] = "";
	struct gc573 *gc;
	char why[256];

	mutex_lock(&gc573_cards_lock);
	list_for_each_entry(gc, &gc573_cards, node) {
		gc573_audio_stop_settle(gc);
		mutex_lock(&gc->vid.lock);
		spin_lock_irq(&gc->aud.lock);
		busy = gc573_sleep_busy(gc, test);
		spin_unlock_irq(&gc->aud.lock);
		mutex_unlock(&gc->vid.lock);
		if (busy) {
			strscpy(card, pci_name(gc->pdev), sizeof(card));
			break;
		}
	}
	mutex_unlock(&gc573_cards_lock);
	if (busy) {
		dev_warn(dev, "system sleep refused: card %s: %s, and the PCI core would turn bus mastering off under its DMA\n",
			 card, busy);
		return -EBUSY;
	}
	/*
	 * -EBUSY, not -EAGAIN: on -EAGAIN dpm_prepare() calls this prepare
	 * again at once, so a reason that lasts would spin there, not end the
	 * sleep
	 */
	if (!gc573_sleep_refusal(test, why, sizeof(why)))
		return 0;
	dev_warn(dev, "system sleep refused: %s\n", why);
	return -EBUSY;
}

static const struct dev_pm_ops gc573_sleep_pm = {
	.prepare = gc573_sleep_prepare,
};

static const struct platform_device_id gc573_sleep_ids[] = {
	{ .name = "gc573-sleep" },
	{ }
};

/* bound at the module's load, never unbound (platform_driver_probe()) */
static struct platform_driver gc573_sleep_driver = {
	.driver = {
		.name	= KBUILD_MODNAME,
		.pm	= &gc573_sleep_pm,
	},
	.id_table	= gc573_sleep_ids,
};

static struct platform_device *gc573_sleep_dev;

static int __init gc573_sleep_probe(struct platform_device *pdev)
{
	return 0;
}

/* gc573_cards, from the probe's start (review R1) */
static void gc573_card_join(struct gc573 *gc)
{
	mutex_lock(&gc573_cards_lock);
	list_add_tail(&gc->node, &gc573_cards);
	mutex_unlock(&gc573_cards_lock);
}

/*
 * Devres, the teardown's last but one action: out of gc573_cards, with
 * every stop done, before the last reference to the struct can go
 */
static void gc573_card_leave(void *data)
{
	struct gc573 *gc = data;

	mutex_lock(&gc573_cards_lock);
	list_del(&gc->node);
	mutex_unlock(&gc573_cards_lock);
}

static void gc573_debugfs_remove(void *data)
{
	struct gc573 *gc = data;

	debugfs_remove_recursive(gc->debugfs);
}

/* Bring-up and experiment state; removed before anything it reads */
static int gc573_debugfs_init(struct gc573 *gc)
{
	char name[32];

	snprintf(name, sizeof(name), "%s-%s", KBUILD_MODNAME,
		 pci_name(gc->pdev));
	gc->debugfs = debugfs_create_dir(name, NULL);
	gc573_video_debugfs(gc);
	gc573_hdmi_debugfs(gc);
	gc573_audio_debugfs(gc);
	return devm_add_action_or_reset(&gc->pdev->dev, gc573_debugfs_remove,
					gc);
}

static int gc573_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	struct device *dev = &pdev->dev;
	unsigned long t_master;
	unsigned int types;
	struct gc573 *gc;
	int ret;

	if (gc573_dead_has(pdev)) {
		dev_err(dev, "this card did not confirm its DMA stopped earlier in this boot, or was refused at the probe's start (bus mastering off after a bring-up): not used; reboot before using the card again\n");
		return -ENODEV;
	}

	/* refcounted through v4l2_dev: open file handles can outlive remove */
	gc = kzalloc(sizeof(*gc), GFP_KERNEL);
	if (!gc)
		return -ENOMEM;
	gc->pdev = pdev;
	spin_lock_init(&gc->gpio_lock);
	spin_lock_init(&gc->dma_run_lock);
	mutex_init(&gc->i2c_lock);
	init_completion(&gc->i2c1_done);
	gc573_video_early_init(gc);
	gc573_audio_early_init(gc);
	pci_set_drvdata(pdev, gc);

	gc->v4l2_dev.release = gc573_release;
	ret = v4l2_device_register(dev, &gc->v4l2_dev);
	if (ret) {
		kfree(gc);
		return dev_err_probe(dev, ret, "cannot register v4l2 device\n");
	}
	ret = devm_add_action_or_reset(dev, gc573_v4l2_put, gc);
	if (ret)
		return ret;
	/* the sleep backstop sees this card from here (review R1) */
	gc573_card_join(gc);
	ret = devm_add_action_or_reset(dev, gc573_card_leave, gc);
	if (ret)
		return ret;
	/*
	 * A runtime PM reference from here to the teardown's end (final
	 * review F4): the PCI core drops its own before the devres teardown
	 * (pci_device_remove(), and local_pci_probe() after a probe that
	 * fails), and with power/control at auto the card, and the port above
	 * it, could then runtime-suspend while the teardown stops its DMA. The
	 * card is active here (local_pci_probe() resumed it).
	 */
	pm_runtime_get_noresume(dev);
	ret = devm_add_action_or_reset(dev, gc573_rpm_put, gc);
	if (ret)
		return ret;

	if (pci_resource_len(pdev, 0) < GC573_BAR0_SIZE)
		return dev_err_probe(dev, -ENODEV, "BAR0 too small: %pR\n",
				     &pdev->resource[0]);

	/*
	 * 1: PCI enable, bus master, BAR0, MSI (spec/pci.md). Bus mastering
	 * never goes off (spec/pci.md): with it on and the card not idle, a
	 * probe that ends before the engines were stopped leaves the card dead
	 * (gc573_master_guard()); with it off, it goes on only over a card
	 * fresh from a device reset and idle (gc573_entry_dead()).
	 */
	gc->master_unchecked = gc573_master_unchecked(gc);
	ret = devm_add_action_or_reset(dev, gc573_dead_intx, gc);
	if (ret)
		return ret;
	/*
	 * An enable of the driver's own, taken once and never undone: pcim's
	 * disable at the teardown or the unwind then leaves the device
	 * enabled, and bus mastering as it is (pci_disable_device() turns it
	 * off with the last enable). So a probe that finds it off knows that
	 * another owner turned it off (final review F1). The next probe finds
	 * this enable still there: the count stays 1 while no driver has the
	 * card, 2 while this one has it.
	 */
	if (!pci_is_enabled(pdev)) {
		ret = pci_enable_device(pdev);
		if (ret)
			return dev_err_probe(dev, ret, "cannot enable device\n");
	}
	ret = pcim_enable_device(pdev);
	if (ret)
		return dev_err_probe(dev, ret, "cannot enable device\n");
	if (gc->master_unchecked) {
		ret = devm_add_action(dev, gc573_master_guard, gc);
		if (ret) {
			gc573_master_guard(gc);
			return ret;
		}
	}

	gc->mmio = gc573_pcim_iomap_region(pdev, 0, KBUILD_MODNAME);
	if (IS_ERR(gc->mmio))
		return dev_err_probe(dev, PTR_ERR(gc->mmio), "cannot map BAR0\n");

	/* 64-bit DMA is untested (spec/pci.md) */
	ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
	if (ret)
		return dev_err_probe(dev, ret, "no 32-bit DMA\n");
	/* one descriptor per segment: tell the DMA layer how long they get */
	dma_set_max_seg_size(dev, GC573_DMA_SEG_MAX);

	/* before the quiesce's action: devres frees these after it ran */
	ret = gc573_audio_alloc(gc);
	if (!ret)
		ret = gc573_video_alloc(gc);
	if (ret)
		return ret;

	/* no engine a previous owner left armed may write once this is on */
	gc573_mmio_ones_start(gc, GC573_MMIO_ONES_PROBE);
	ret = gc573_hw_stop_engines(gc);
	if (ret)
		return ret;
	/* right after the decision: every later failure leaves it on */
	pci_set_master(pdev);
	t_master = jiffies;
	gc573_mmio_ones_start(gc, GC573_MMIO_ONES_BRIEF);
	gc573_mmio_ones_start(gc, GC573_MMIO_ONES_LONG);

	types = gc573_irq_types();
	ret = pci_alloc_irq_vectors(pdev, 1, 1, types);
	/*
	 * -EINVAL: MSI is off (pci=nomsi, the device's msi_bus) or the device
	 * cannot use it. -ENOMEM, -ENOSPC, -ENODEV: an allocation failed
	 * (drivers/pci/msi in 6.8), which INTx would not cure
	 */
	if (ret == -EINVAL && types == PCI_IRQ_MSI)
		return dev_err_probe(dev, ret,
				     "MSI unavailable: INTx is untested on this card (exp_intx=1 allows it)\n");
	if (ret < 0)
		return dev_err_probe(dev, ret, "cannot allocate the interrupt vector\n");
	gc->irq = pci_irq_vector(pdev, 0);
	if (gc->irq < 0)
		return dev_err_probe(dev, gc->irq, "no IRQ number\n");

	/* the card answers as it did before bus mastering went on */
	ret = gc573_answer_check(gc, t_master);
	if (ret)
		return ret;
	gc573_mmio_ones_start(gc, GC573_MMIO_ONES_INIT);

	ret = devm_request_threaded_irq(dev, gc->irq, gc573_irq, gc573_irq_thread,
					pci_dev_msi_enabled(pdev) ? 0 : IRQF_SHARED,
					KBUILD_MODNAME, gc);
	if (ret)
		return dev_err_probe(dev, ret, "cannot request IRQ %d\n", gc->irq);
	dev_info(dev, "using %s, irq %d\n",
		 pci_dev_msi_enabled(pdev) ? "MSI" : "INTx", gc->irq);

	ret = devm_add_action_or_reset(dev, gc573_quiesce, gc);
	if (ret)
		return ret;

	ret = gc573_hw_init(gc);
	if (ret)
		return ret;

	/* I2C adapters: devres removes them before the quiesce above runs */
	ret = gc573_i2c_init(gc);
	if (ret)
		return ret;

	/* HDMI chips: IDs, init, default EDID (spec/hdmi-chips.md) */
	ret = gc573_hdmi_init(gc);
	if (ret)
		return dev_err_probe(dev, ret, "HDMI front-end bring-up failed\n");

	/*
	 * No system sleep while a stream runs, and no start during one
	 * (gc573_pm_notify()): there before the nodes are (review R1), and so
	 * gone only after them
	 */
	gc->pm_nb.notifier_call = gc573_pm_notify;
	ret = register_pm_notifier(&gc->pm_nb);
	if (ret)
		return dev_err_probe(dev, ret, "cannot register the PM notifier\n");
	ret = devm_add_action_or_reset(dev, gc573_pm_unregister, gc);
	if (ret)
		return ret;

	ret = gc573_video_init(gc);
	if (ret)
		return dev_err_probe(dev, ret, "cannot register video device\n");

	ret = gc573_audio_init(gc);
	if (ret)
		return dev_err_probe(dev, ret, "cannot register sound card\n");

	/* polling stops before the video device goes (devres order) */
	ret = gc573_hdmi_start(gc);
	if (ret)
		return ret;

	return gc573_debugfs_init(gc);
}

/*
 * Reboot, kexec: no DMA or interrupts may outlive this kernel. The DMA is
 * stopped and the stop checked (gc573_quiesce()); bus mastering stays on,
 * as everywhere (spec/pci.md): a reboot's platform reset stops the card.
 * A kexec does not wait for that: the PCI core turns bus mastering off on
 * every PCI device in D0 to D3hot, bound to a driver or not, after its
 * driver's shutdown (pci_device_shutdown(), the bus's shutdown, which
 * device_shutdown() calls for every device), a dead card's too. The next
 * kernel's gc573 then finds it off after a bring-up and leaves the card
 * dead until a reboot (gc573_entry_dead()).
 */
static void gc573_shutdown(struct pci_dev *pdev)
{
	struct gc573 *gc = pci_get_drvdata(pdev);

	gc573_hdmi_shutdown(gc);
	gc573_quiesce(gc);
}

static const struct pci_device_id gc573_pci_ids[] = {
	{ PCI_DEVICE_SUB(GC573_PCI_VENDOR, GC573_PCI_DEVICE,
			 GC573_PCI_VENDOR, GC573_PCI_SUBDEVICE) },
	{ }
};
MODULE_DEVICE_TABLE(pci, gc573_pci_ids);

static struct pci_driver gc573_pci_driver = {
	.name		= KBUILD_MODNAME,
	.id_table	= gc573_pci_ids,
	.probe		= gc573_probe,
	.shutdown	= gc573_shutdown,
};

static struct dentry *gc573_debugfs_root;

static int __init gc573_init(void)
{
	int ret;

	gc573_debugfs_root = debugfs_create_dir(KBUILD_MODNAME, NULL);
	debugfs_create_atomic_t("stops", 0444, gc573_debugfs_root,
				&gc573_stops);
	/* the sleep guards before any card can probe */
	gc573_sleep_dev = platform_device_register_simple("gc573-sleep",
							  PLATFORM_DEVID_NONE,
							  NULL, 0);
	if (IS_ERR(gc573_sleep_dev)) {
		ret = PTR_ERR(gc573_sleep_dev);
		goto err_debugfs;
	}
	/* -ENODEV unless it bound: the backstop is there or no module */
	ret = platform_driver_probe(&gc573_sleep_driver, gc573_sleep_probe);
	if (ret)
		goto err_sleep_dev;
	ret = register_pm_notifier(&gc573_pm_dead_nb);
	if (ret)
		goto err_sleep_drv;
	ret = pci_register_driver(&gc573_pci_driver);
	if (ret)
		goto err_nb;
	return 0;

err_nb:
	unregister_pm_notifier(&gc573_pm_dead_nb);
err_sleep_drv:
	platform_driver_unregister(&gc573_sleep_driver);
err_sleep_dev:
	platform_device_unregister(gc573_sleep_dev);
err_debugfs:
	debugfs_remove_recursive(gc573_debugfs_root);
	return ret;
}
module_init(gc573_init);

static void __exit gc573_exit(void)
{
	pci_unregister_driver(&gc573_pci_driver);
	unregister_pm_notifier(&gc573_pm_dead_nb);
	platform_driver_unregister(&gc573_sleep_driver);
	platform_device_unregister(gc573_sleep_dev);
	debugfs_remove_recursive(gc573_debugfs_root);
}
module_exit(gc573_exit);

MODULE_DESCRIPTION("AVerMedia Live Gamer 4K (GC573) HDMI capture driver");
MODULE_LICENSE("GPL");
/* how a dead card is kept from other drivers here (compat.h) */
MODULE_INFO(dead_block, GC573_DEAD_BLOCK);
