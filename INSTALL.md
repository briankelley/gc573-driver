# Installing the GC573 driver

There are three ways to install. Use only one: the package replaces an install made by the script, and the script refuses to run while the package is installed.

The release files are on the [Releases](https://github.com/briankelley/gc573-driver/releases) page:

| File | For |
|---|---|
| `gc573-dkms_1.0.0-1_all.deb` | Ubuntu 24.04 and 26.04, Linux Mint 22.x |
| `gc573-dkms-1.0.0-1.noarch.rpm` | Fedora 45, AlmaLinux and RHEL 9 and 10 |
| `gc573-1.0.0.tar.gz` | The source |
| `SHA256SUMS` | Checksums of the three files above |

To check a download, run `sha256sum -c --ignore-missing SHA256SUMS`. The packages aren't signed, so this is the check to make.

Whichever way you install, the driver is rebuilt by itself for each new kernel (DKMS). It loads by itself at boot only after it has taken the card once, so if that first load ever crashed the computer, a reboot gets you out. With Secure Boot on, there's one extra step: see [Secure Boot](#secure-boot).

## Install from your distribution's package manager

For most people.

**Ubuntu and Linux Mint:** open the `.deb` with your software installer, or run:

```
sudo apt install ./gc573-dkms_1.0.0-1_all.deb
```

It pulls in `dkms` and the kernel headers.

**Fedora:**

```
sudo dnf install ./gc573-dkms-1.0.0-1.noarch.rpm
```

**AlmaLinux and RHEL:** `dkms` comes from EPEL, so enable EPEL first. On AlmaLinux that's `sudo dnf install epel-release`; on RHEL, see the EPEL documentation. Then install as on Fedora.

The package builds the driver for every installed kernel that has headers, and the driver takes the card straight away.

**If you pass the card to a virtual machine** with a `driverctl` override, the package installs the driver but leaves the card alone. To take the card:
- `sudo /usr/share/gc573/install.sh --this-boot` takes it until the next reboot, which gives it back to the virtual machine.
- `sudo /usr/share/gc573/install.sh --permanent` takes it for good (it asks first). Removing the package puts the override back.

**If a program has the card open** during an update or a removal, the package changes nothing on the card and names the program. Close the program, then:
- after an install or update on Ubuntu or Mint: `sudo dpkg --configure -a`;
- after an install or update on Fedora, AlmaLinux or RHEL: `sudo /usr/share/gc573/install.sh`;
- after a removal: run the removal again.

## Install from source with the install script

For people who'd rather build from a clone, and keep the safety checks and automatic rebuilds.

```
git clone https://github.com/briankelley/gc573-driver.git
cd gc573-driver
sudo tools/install.sh
```

You need `dkms`, `make`, `gcc` and the headers for your running kernel. The script stops and names anything that's missing.

It does everything the package does. If a `driverctl` override passes the card to a virtual machine, the script asks what to do, or you can say up front:
- `--this-boot`: take the card until the next reboot;
- `--permanent`: remove the override for good (`--yes` skips the question);
- `--no-bind`: install only, and leave the card alone.

To update, run `git pull` and then `sudo tools/install.sh` again. It replaces any earlier version, 0.1 included.

## Install from source by hand

For people who want nothing installed, or want to read every step.

```
sha256sum -c --ignore-missing SHA256SUMS
tar xf gc573-1.0.0.tar.gz
cd gc573-1.0.0
make
sudo modprobe -a videobuf2-v4l2 v4l2-dv-timings snd-pcm
sudo insmod gc573.ko
```

This builds against the running kernel's headers and loads the driver until the next reboot. Nothing is installed and nothing loads at boot. `sudo rmmod gc573` unloads it.

The tarball is a `git archive` of the release commit. `tools/pkg/build.sh` rebuilds all three release files byte for byte; its header lists what it needs.

## Secure Boot

With Secure Boot on, the kernel loads only signed modules. DKMS signs the driver with a key that belongs to your computer, called a machine owner key (MOK). The kernel trusts that key once you've enrolled it, which takes one reboot.

1. **Queue the key:**
   - **Ubuntu and Mint, installing in a terminal:** the first time, a *Configuring Secure Boot* screen asks you to choose a password. That queues the key.
   - **Ubuntu and Mint, installing from a software installer:** nothing asks. Run `sudo mokutil --import /var/lib/shim-signed/mok/MOK.der` and choose a password.
   - **Fedora, AlmaLinux and RHEL:** run `sudo mokutil --import /var/lib/dkms/mok.pub` and choose a password.
2. **Reboot.** A blue *MOK management* screen appears. If it asks you to press a key, do so within 10 seconds. Choose *Enroll MOK*, *Continue* and *Yes*, type the password, then choose *Reboot*.
3. **Run `sudo /usr/share/gc573/install.sh` once** (or `sudo tools/install.sh` if you used the script). The driver takes the card, and loads by itself from then on.

Until step 3 the driver stays unloaded, and the install's message says what to do. The Ubuntu path was tested end to end with the card. The Fedora and AlmaLinux path hasn't been tested under Secure Boot.

## Uninstall

- **The package:** `sudo apt purge gc573-dkms` (Ubuntu, Mint) or `sudo dnf remove gc573-dkms` (Fedora, AlmaLinux, RHEL).
- **The script:** `sudo tools/uninstall.sh`.

Both unload the driver, remove it from DKMS for every kernel, and put back any `driverctl` override the install removed. Nothing of the driver is left behind. A Secure Boot key you enrolled stays enrolled, because DKMS signs every module it builds with it.
