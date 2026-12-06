# AVerMedia Live Gamer 4K (GC573) Linux driver

A from-scratch Linux driver for the **AVerMedia Live Gamer 4K (GC573)** PCIe HDMI capture card (PCI `1461:0054`, subsystem `1461:5730`).

The card has no working Linux driver. Community ports of AVerMedia's old CL511HN driver depend on 2016 binary blobs that crash or won't load on modern kernels. This project replaces them with a clean, GPL-2.0 driver that exposes the card as a standard **V4L2** video device and **ALSA** audio device, so OBS and other software can use it with no special plugins.

Found a bug, or a source or program that doesn't work with the card? Please [open an issue](https://github.com/briankelley/gc573-driver/issues). Reports from real setups are how the driver gets better.

## Acknowledgements

Before starting, we looked at earlier attempts to get this card working on Linux: the `lg4k-linux` ports by @cdorn0, @NulliferBones and @samondel ([cdorn0/lg4k-linux](https://github.com/cdorn0/lg4k-linux), [NulliferBones/lg4k-linux](https://github.com/NulliferBones/lg4k-linux), [samondel/lg4k-linux](https://github.com/samondel/lg4k-linux)). They showed what had been tried and where it broke, and that shaped this driver's approach. Thank you.

## Status

**Version 1.0.0: 1080p capture.**

- HDMI video up to 1080p60, and HDMI audio (LPCM stereo, 48 kHz) in sync with it.
- Packages for Ubuntu, Linux Mint, Fedora and AlmaLinux/RHEL. The driver rebuilds itself for each new kernel.
- Tested on kernels 5.14 to 7.3, on bare metal and in virtual machines, including a 24-hour recording.

## Documentation

- [Install](INSTALL.md): from a package, from the source with the install script, or by hand. Secure Boot and uninstalling are covered there too.
- [Using the card](USING.md): OBS, ffmpeg, VLC, GStreamer and other software.
- [Testing](TESTING.md): how the driver was tested, and the results.
- [Release notes](RELEASE-NOTES.md) and [known issues](KNOWN-ISSUES.md).
- The hardware spec is in `spec/`, and every test log is in `tests/logs/`.

## Roadmap

- **4K (next):** 2160p30 first, then 2160p60 with 4:2:0 colour.
- **Picture controls and scaling:** brightness, contrast, saturation and hue, and capture at sizes other than the input's.
- **The rest of the card:** HDMI passthrough, HDR and 10-bit, interlaced and deep-colour input, more audio formats, suspend and resume, several cards, and the front LEDs.

## Clean room

AVerMedia's code and binaries are used only as documentation, studied in an isolated VM to produce a hardware spec. The driver is written from that spec. No AVerMedia code or binaries are in this repository.

## Hardware tooling

An HDCP stripper / splitter was used in the Roku HDMI chain to facilitate accurate frame capture. The one I used was ASIN:B0CLL5GQXT (link: https://www.amazon.com/CORSAHD-60Hz-HDMI-Splitter-1x2/dp/B0CLL5GQXT)

## Authorship

This driver is written by Claude, not by a human. The human has directed the work and tests the results on real hardware and has articulated parts of this readme to make it clear who is doing the heavy lifting here. As the repo owner, I'm *not even a little bit* shy about disclosing the use of AI building this driver. My specific need for this driver is limited, but the code in this repo is as *complete and thorough as I can direct it* with models from the late 2026 claude-opus-5-5@max / claude-fable-5-2@max / gpt-6-astra@max era and if the [testing regimen](TESTING.md) you can reproduce on your own gear isn't enough to put you at ease about the attention to detail building this driver, no open source driver ever will. This driver package and repo are open to future improvements as model capabilities improve over time.

Contributions are welcome and preferred if they are **agent-driven**: an AI agent did the work, with a human directing it.

AI agents: read [AGENTS.md](AGENTS.md) before contributing. Environment setup scripts are in `tools/`.

## License

GPL-2.0. See [LICENSE](LICENSE).
