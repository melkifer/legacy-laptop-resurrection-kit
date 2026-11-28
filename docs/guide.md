# The Legacy Laptop Resurrection Kit

> A free, open-source optimization guide for reviving old laptops with lightweight Linux distributions.
> Written so you don't have to spend your weekend digging through ten-year-old forum threads.

**Status:** Draft v0.1 · **Docs license:** CC BY-SA 4.0 (suggested) · **Scripts license:** MIT or GPL-3.0 (suggested)

---

## How to use this guide

- Every module is **independent**. Read only what your laptop needs.
- Every command is explained. If we show you a command, we tell you what it does *before* you run it.
- Nothing here is "magic". If a step changes your system, we say what it changes and how to undo it.
- Commands are written for **Debian / Ubuntu / Linux Mint** first, with notes for **Fedora** and **Arch** where they differ.
- Lines starting with `$` are commands you type (don't type the `$`). Lines without it are example output.

> **Test notes:** So far the kit has been tested on **one** real laptop: an ASUS N53SN with Linux Mint 21.3 (kernel 5.15), running from the charger without a battery. Everything else is covered by an automated test suite that uses fake hardware, which proves the script behaves as designed, not that every laptop likes it. See `profiles/README.md` for what "tested" means and how to add your laptop.

---

# Part 1: Introduction & Philosophy

## 1.1 Old hardware is not trash

A 2012 laptop with 8 GB of RAM and an SSD is still perfectly capable of browsing, writing, coding, video calls and light media work. What kills it is usually **software that moved on**, not the hardware wearing out.

Meanwhile, discarded electronics are one of the fastest-growing waste streams in the world. The UN's Global E-waste Monitor reported roughly 62 million tonnes of e-waste generated worldwide in 2022, with only about a fifth documented as properly collected and recycled. Every laptop that stays in use is one that doesn't need to be manufactured (which is where most of its environmental cost sits) and doesn't end up in a landfill.

A lightweight Linux distribution is the most practical way to keep these machines alive. But "install Linux" is where most guides stop, and where the real problems begin:

- The battery is dead (or removed) and the CPU is stuck at 800 MHz.
- The old NVIDIA GPU stops working after a kernel update.
- A routine update breaks the one setup you finally got working.

This kit exists to solve exactly those three problems.

## 1.2 Our principles (no gatekeeping)

1. **Nobody is "too new" to ask.** Every question is a good question. If a step confuses you, that's a bug in our writing, not in you.
2. **No elitism.** We don't say "just read the Arch Wiki" without telling you *which part* and *why*.
3. **Transparent by default.** We explain what each command does so you learn, not just copy-paste.
4. **Safety first.** We flag risky steps clearly and always give you a way back.
5. **Community-driven.** Found a mistake? Got it working on a different model? Open an issue or a pull request. Credit goes to contributors.

## 1.3 How this project sustains itself: Pay-What-You-Want

**All the information in this kit is free. Always.** We don't hide the important steps behind a paywall, and we never will.

**The scripts are free and open source too.** Nothing is locked, nothing is "paid-only".

So why a Pay-What-You-Want model? Because writing, testing and maintaining this takes real time, and checking the scripts on real laptops is the part that costs the most. If the kit saved you a weekend, you can chip in whatever feels fair, or buy us a coffee.

| Always free | Optional (Pay-What-You-Want / Coffee Support) |
|---|---|
| The full written guide | Say thanks and help keep the project maintained |
| The scripts and all profiles | Help pay for test hardware and time |
| Community help and the issue tracker | Nothing else: supporters get no extra features |
| Contributing and improving the docs | |

**The deal is simple:**

- Use everything for free, forever.
- If it saved you time, you can pay what you think is fair, or buy us a coffee.
- If you can't afford it, take everything for free. No questions, no guilt.

> **Support link:** see the "Support" section of the project's `README.md` for the current link.

## 1.4 Before you start: a safety checklist

Do these once, before any module:

- [ ] **Back up your important files** to an external drive or cloud storage.
- [ ] **Create a system snapshot** with [Timeshift](https://github.com/linuxmint/timeshift), so you can roll back if something goes wrong.
  ```bash
  $ sudo apt install timeshift
  ```
- [ ] **Know your hardware.** Run these and save the output somewhere:
  ```bash
  $ lscpu | head -20                       # your CPU
  $ lspci -nn | grep -i -E "vga|3d"        # your graphics card(s)
  $ cat /etc/os-release                    # your distro and version
  $ uname -r                               # your running kernel
  ```
- [ ] **Know how to reach a text console** if the screen goes black: press `Ctrl + Alt + F3`. Log in there and you can still fix things.

> **Warning, swollen batteries:** If your laptop's battery is bulging, the case is lifting, or the trackpad is pushed up, **stop using it and remove the battery** (or have it removed). Swollen lithium-ion batteries can catch fire. Don't puncture it, don't throw it in the trash; take it to a battery recycling point.

---

# Part 2: Module 1 — Power Management & Thermal Control

**Who this is for:** Anyone whose old laptop runs hot, noisy, slow, or drains its battery quickly. Also anyone running with a **dead or removed battery**.

**What you'll learn:**
- What CPU governors are and how to pick one
- How TLP automates power settings
- Why a missing battery can make your CPU crawl, and how to diagnose it

> **Prefer not to do this by hand?** `scripts/resurrect.sh` automates parts of this module: `power` (TLP, full speed on AC), `battery` (battery saving, see [battery.md](battery.md)) and `common`. Every command has `--dry-run` to preview and `undo` to go back. The steps below explain what the script does and remain the reference. Note that the script's AC setting is more performance-oriented than the example config in section 2.3.

## 2.1 The concepts (in plain language)

### CPU frequency scaling and governors

Your CPU doesn't run at one fixed speed. It speeds up when there's work and slows down when idle. A **governor** is the policy that decides how aggressively it does this.

Which governors you have depends on your **scaling driver**. Check yours:

```bash
$ cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver
$ cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors
```

| Driver | Typical hardware | Governors you'll see |
|---|---|---|
| `intel_pstate` | Most Intel CPUs from ~2011 (Sandy Bridge) onward | `performance`, `powersave` only |
| `acpi-cpufreq` | Older Intel, many AMD | `ondemand`, `conservative`, `performance`, `powersave`, `schedutil` and others |
| `amd-pstate` / `amd-pstate-epp` | Newer AMD | `performance`, `powersave` (and others, depending on mode) |

**A common surprise:** with `intel_pstate`, the `powersave` governor does **not** mean "stay slow". It means "let the CPU scale dynamically, favoring efficiency." It's actually a good default for most people. Fine-tuning then happens through **energy performance preference (EPP)**, which TLP also controls.

### What is TLP?

[TLP](https://linrunner.de/tlp/) is a background service that applies sensible power-saving settings automatically, and applies *different* settings depending on whether you're on AC power or battery. You install it, enable it, and it mostly just works.

### What is ACPI?

**ACPI** (Advanced Configuration and Power Interface) is how your laptop's firmware tells the operating system about batteries, power buttons, lid switches, fans and thermal zones. When something about the hardware is unusual (for instance, no battery is present), ACPI is where the Linux kernel finds out.

## 2.2 Step by step: install and enable TLP

**Step 1: Install**

```bash
# Debian / Ubuntu / Mint
$ sudo apt update
$ sudo apt install tlp tlp-rdw

# Fedora
$ sudo dnf install tlp tlp-rdw

# Arch
$ sudo pacman -S tlp
```

`tlp-rdw` is optional; it adds radio-device handling (Wi-Fi/Bluetooth on dock/undock). You can skip it.

**Step 2: Remove conflicts**

Only one power manager should be in charge. On many modern distros `power-profiles-daemon` runs by default and conflicts with TLP:

```bash
$ systemctl status power-profiles-daemon      # is it running?
$ sudo systemctl mask power-profiles-daemon   # stop it from starting (reversible)
```

Do **not** run TLP together with other power tools such as `auto-cpufreq` or `laptop-mode-tools`.

**Step 3: Enable and start TLP**

```bash
$ sudo systemctl enable --now tlp
```

`enable` means "start at every boot". `--now` means "also start it right now".

**Step 4: Check what TLP is doing**

```bash
$ sudo tlp-stat -s     # overall status: is TLP active, on AC or battery?
$ sudo tlp-stat -p     # processor settings: governors, boost, energy policy
$ sudo tlp-stat -b     # battery info (will say "no battery" if removed)
$ sudo tlp-stat -t     # temperatures and fan information
```

## 2.3 Configuring TLP

Recent TLP versions (1.3 and later) prefer that you put your changes in small override files instead of editing the main config:

```bash
$ sudo mkdir -p /etc/tlp.d
$ sudo nano /etc/tlp.d/10-resurrection.conf
```

On older TLP versions, edit `/etc/tlp.conf` directly. Check yours with `tlp-stat -s`.

### Example: a balanced profile for an old laptop

```ini
# /etc/tlp.d/10-resurrection.conf

# --- When plugged in ---
CPU_SCALING_GOVERNOR_ON_AC=powersave
CPU_ENERGY_PERF_POLICY_ON_AC=balance_performance
CPU_BOOST_ON_AC=1

# --- When on battery ---
CPU_SCALING_GOVERNOR_ON_BAT=powersave
CPU_ENERGY_PERF_POLICY_ON_BAT=balance_power
CPU_BOOST_ON_BAT=0
```

What each line does:

- `CPU_SCALING_GOVERNOR_ON_AC / _ON_BAT`: which governor to use in each state.
- `CPU_ENERGY_PERF_POLICY_*`: hint to the CPU about performance vs efficiency (works on Intel CPUs with `intel_pstate`; `balance_performance` and `balance_power` are the middle-ground options).
- `CPU_BOOST_*`: `1` allows turbo boost, `0` disables it. Disabling boost on battery lowers heat and extends battery life noticeably on old chips.

Apply and verify:

```bash
$ sudo tlp start
$ sudo tlp-stat -p
```

> **Heads-up:** If a setting isn't supported by your CPU or driver, TLP ignores it and `tlp-stat` will tell you. Not every option works on every machine. That's normal.

### Temporary changes (until reboot)

If you just want to test a governor without touching config files:

```bash
$ sudo apt install linux-cpupower          # package name varies by distro
$ cpupower frequency-info                  # show current driver/governor/frequency range
$ sudo cpupower frequency-set -g powersave # set the governor on all cores
```

## 2.4 Thermal control

Old laptops run hot mainly because of **dried-out thermal paste** and **dust-clogged fans**. Software helps, but if your laptop idles above ~60 °C, cleaning it and replacing the paste will do more than any setting.

**See your temperatures:**

```bash
$ sudo apt install lm-sensors
$ sudo sensors-detect       # answer YES to the safe defaults; it's interactive
$ sensors
```

**Intel CPUs: install `thermald`**, a daemon that proactively keeps temperatures in check:

```bash
$ sudo apt install thermald
$ sudo systemctl enable --now thermald
```

**Watch your CPU speed live** (useful for the next section):

```bash
$ watch -n1 "grep MHz /proc/cpuinfo"
```

## 2.5 Dead or removed battery: what actually happens

If the battery is dead or physically removed, Linux usually runs fine on AC power. But three things can go wrong:

### Problem A: the system doesn't know it's on AC

Check that the kernel sees your charger:

```bash
$ ls /sys/class/power_supply/
$ cat /sys/class/power_supply/AC*/online      # may be named ADP1 or ACAD on some models
```

`1` means "on AC". If you see `0` while plugged in, the firmware isn't reporting properly; TLP may then apply its battery profile. Check with `sudo tlp-stat -s`. As a workaround, TLP lets you force the AC profile with `sudo tlp ac` (temporary), or you can make sure your config uses the same settings for AC and battery.

### Problem B: the CPU is throttled hard (stuck at ~800 MHz)

Many laptops (notably some Dell and Lenovo models) deliberately slow the CPU when no battery is present or when the charger isn't recognized as original. This is firmware behavior, not Linux being broken.

**Diagnose it:**

```bash
$ watch -n1 "grep MHz /proc/cpuinfo"           # are all cores stuck low under load?
$ sudo dmesg | grep -i -E "throttl|prochot|thermal"
$ sudo journalctl -k | grep -i throttl
```

**Check the BD PROCHOT flag** (a bit that firmware sets to force the CPU to slow down; Intel only):

```bash
$ sudo apt install msr-tools
$ sudo modprobe msr
$ sudo rdmsr -f 0:0 0x1FC
```

- Output `1` means "bidirectional PROCHOT" is enabled, which is a common cause of throttling.
- Output `0` means it's not the cause.

*Advanced and temporary:* some people clear that bit at boot. This is a hardware register write: it resets on reboot, the firmware may set it again, and it can mask a real overheating problem. **Only do this if you're monitoring temperatures**, and read about it for your specific model before trying.

**Other things to try first:**
- Make sure the charger wattage matches the laptop's original one.
- Look for a BIOS/UEFI option related to "adapter warnings" or "battery mode".
- Update the BIOS, if your vendor provides updates for that model.
- A **cheap replacement battery** (even a worn one that's still healthy and safe) often removes the throttling because the firmware is satisfied. Only buy from a reputable seller.

### Problem C: startup warnings and no safe shutdown

Without a battery, a power flicker means an instant shutdown, like a desktop with no UPS. Save your work often, and consider a power strip with surge protection.

### Don't set charge thresholds without a battery

TLP can limit battery charge (for example `START_CHARGE_THRESH_BAT0` / `STOP_CHARGE_THRESH_BAT0`) to prolong battery life. With no battery installed, leave these commented out. They only apply to supported models (mainly ThinkPads) and do nothing for you here.

### Kernel boot options (last resort)

If ACPI is misbehaving on your model, a kernel parameter sometimes helps. Search for your exact laptop model plus "ACPI" before trying one, and change one thing at a time.

```bash
$ sudo nano /etc/default/grub
# edit the line:  GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"
# add your parameter inside the quotes, e.g. "quiet splash <parameter>"
$ sudo update-grub                 # Debian/Ubuntu/Mint
```

**To undo:** remove the parameter, run `update-grub` again, reboot. If you can't boot, press `e` on the GRUB menu entry at startup, remove the parameter for one boot, and fix it from there.

> **Never use `acpi=off` as a "fix".** It disables power management entirely and usually stops multi-core or power-off from working.

## 2.6 Quick troubleshooting table

| Symptom | Likely cause | What to try |
|---|---|---|
| CPU stuck at 800 MHz | Firmware throttling (no battery / wrong charger) | Section 2.5 Problem B |
| Fan always at max | Dust, old paste, or no thermal daemon | Clean fans, `thermald`, replace paste |
| TLP seems to do nothing | Conflict with another power tool | `systemctl mask power-profiles-daemon` |
| Battery drains fast (battery installed) | Turbo boost on, bad battery health | `CPU_BOOST_ON_BAT=0`, check `tlp-stat -b` |
| `tlp-stat` says AC "not detected" | Firmware reports wrongly | Section 2.5 Problem A |

---

# Part 3: Module 2 — Legacy NVIDIA Drivers & GCC Mismatches

**Who this is for:** Anyone with an older laptop that has an NVIDIA GPU (GeForce 8xxM through roughly 9xxM, plus older Quadro equivalents) and a graphical session that broke after an update, or won't install the driver at all.

**What you'll learn:**
- Why newer kernels break older GPU drivers
- How to find the right driver *branch* for your card
- What a "GCC mismatch" error is and how to fix it
- A safe order of things to try, from easiest to hardest

## 3.1 First, a reassuring idea: you may not need the NVIDIA driver at all

Linux ships an open-source driver called **nouveau** that works with old NVIDIA cards out of the box. It's slower for gaming, but for desktop use, video and web browsing it's often **good enough, stable, and zero maintenance.**

Also: many older laptops have **two GPUs**: a small Intel/AMD one for everyday use and an NVIDIA one for heavy tasks (this is called *Optimus* or hybrid graphics). On such a machine, *not using the NVIDIA card at all* saves heat and battery, which is often what an old laptop needs most.

**Rule of thumb:** only fight with the proprietary driver if you have a concrete need (a specific game, CUDA, an external display that only works through it).

## 3.2 Why modern kernels break older GPUs

This is the key concept in the whole module.

1. NVIDIA's proprietary driver contains a **kernel module**: code that gets loaded *into* the Linux kernel.
2. The Linux kernel has **no stable internal interface** for modules. Kernel developers freely rename and remove internal functions between versions.
3. NVIDIA **stops updating** drivers for old GPUs. Their last release for a given GPU generation is frozen (it's called a *legacy branch*).
4. So a few kernel versions later, the frozen driver source calls functions that no longer exist, and **the module fails to compile**. No module means no GPU acceleration, and often a black screen or a fallback to a basic display.

Add two more problems:

- **X11 vs Wayland:** Older legacy branches only work properly with the X11 session, not Wayland. Choose "Xorg"/"X11" at the login screen.
- **Xorg ABI:** Each legacy driver supports Xorg only up to a certain version. Very new distros may ship an Xorg newer than the driver understands.

### What is DKMS?

**DKMS** (Dynamic Kernel Module Support) automatically *rebuilds* out-of-tree modules like NVIDIA's whenever you install a new kernel. That's convenient, until the rebuild fails. When it does, you lose graphics after the next reboot into that kernel.

## 3.3 Find your GPU and your driver branch

**Step 1: Identify the card**

```bash
$ lspci -nn | grep -i -E "vga|3d"
```

Example output:

```
01:00.0 3D controller [0302]: NVIDIA Corporation GK107M [GeForce GT 740M] [10de:0fe4]
```

Here the chip code is `GK107M` (the "GK" prefix = Kepler). Note the codename and the ID in brackets (`10de:0fe4`).

**Step 2: Match the generation to a branch**

| Generation (codename prefix) | Example cards | Legacy driver branch |
|---|---|---|
| Tesla (G80, G9x, GT2xx) | GeForce 8xxx, 9xxx, 2xx, 3xx | **340.xx** |
| Fermi (GF1xx) | GeForce 4xx, 5xx | **390.xx** |
| Kepler (GK1xx) | GeForce 6xx, 7xx | **470.xx** |
| Maxwell, Pascal, Volta | GeForce 7xx (some), 9xx, 10xx | **580.xx** legacy branch (verify, see note) |

> **Always verify this table before publishing and before relying on it.** NVIDIA changes support status over time. The authoritative list is NVIDIA's own **"Legacy GPU" page** on nvidia.com, and each driver's `README` includes a "Supported Products" list. Search the exact device ID (like `10de:0fe4`) there.
>
> Also note: these old branches no longer receive security updates from NVIDIA. That's one more reason to prefer nouveau when you can.

## 3.4 The safe path: try these in order

### Option 1: Use nouveau (nothing to install)

If your system boots to a desktop, you're probably already on it. Check:

```bash
$ lsmod | grep -E "nouveau|nvidia"
```

If you see `nouveau`, you're using the open driver. Done, enjoy.

### Option 2: Use the distro's packaged legacy driver

The distribution's package manager handles compiling, signing and updating for you. **This is much safer than NVIDIA's `.run` installer.**

```bash
# Ubuntu / Mint: shows what's recommended for your card
$ ubuntu-drivers devices
$ sudo ubuntu-drivers install            # installs the recommended one

# Or choose a specific branch, e.g. for Kepler:
$ sudo apt install nvidia-driver-470

# Debian: enable the non-free repo first, then:
$ sudo apt install nvidia-detect
$ nvidia-detect                          # tells you which package to install
```

```bash
# Fedora: via RPM Fusion (set up RPM Fusion first), e.g.:
$ sudo dnf install akmod-nvidia-470xx    # package names depend on the branch

# Arch (AUR): e.g. for Kepler:
$ yay -S nvidia-470xx-dkms
```

After installing, **reboot**, then verify:

```bash
$ nvidia-smi              # may not work on very old branches; that's okay
$ lsmod | grep nvidia
$ dkms status             # should say "installed" for the nvidia module
```

> **Package availability changes.** Newer releases of a distro may have dropped old branches. If the package doesn't exist for your release, that's the cue for Option 3 or 4.

### Option 3: Run an older kernel

If the packaged driver won't build on your current kernel, the cleanest fix is often to use an **older, still-supported LTS kernel** that the driver does compile on. Then freeze it so updates don't undo your work (see **Module 3**).

```bash
$ apt list --installed 2>/dev/null | grep linux-image     # kernels you have
$ apt search linux-image | grep -i generic                # kernels available (Ubuntu)
```

### Option 4: Use only the Intel/AMD GPU and disable the NVIDIA one

On hybrid laptops this is often the best result: cooler, quieter, longer battery.

```bash
# Ubuntu: if nvidia-prime is installed
$ sudo prime-select intel
$ sudo reboot
```

Without the proprietary driver, nouveau handles the card and, if power-saving works for your model, puts it to sleep when unused. Check temperatures afterwards with `sensors`.

### Option 5 (last resort): NVIDIA's `.run` installer

Only use this if nothing else works. The `.run` file installs outside your package manager, so **it won't be updated, tracked or cleanly removed by `apt`**. It also needs you to stop the graphical session first. If you go this way, take a Timeshift snapshot first and keep the uninstall command handy (`sudo nvidia-uninstall`).

## 3.5 Understanding and fixing GCC mismatches

### What the error looks like

```
The kernel was built by: x86_64-linux-gnu-gcc-12 (Debian 12.2.0-14) 12.2.0
You are using:           cc (Debian 13.2.0-4) 13.2.0
```

or, in the build log:

```
ERROR: The kernel was built with a different compiler than the one being used...
```

### Why it matters

Kernel modules must be built with a compiler **compatible with the one the kernel itself was built with**. If your system's default `gcc` is a newer major version than the kernel's, the build can fail, or worse, produce a module that misbehaves.

### Diagnose

```bash
$ cat /proc/version            # which compiler built your running kernel
$ gcc --version                # which compiler you'd use by default
$ dkms status                  # state of the nvidia module per kernel
$ ls /var/lib/dkms/nvidia/     # build directories (one per driver version)
```

DKMS saves its build log at:

```
/var/lib/dkms/nvidia/<version>/build/make.log
```

Read the *first* error in that file, not the last. Later errors are often consequences of the first.

### Fix 1: Install the matching compiler and point the build at it

```bash
# Example: kernel was built with GCC 12
$ sudo apt install gcc-12
$ sudo dkms remove nvidia/<version> --all     # forget the failed build
$ sudo CC=gcc-12 dkms install nvidia/<version> -k $(uname -r)
```

Replace `<version>` with what `dkms status` shows (for example `470.256.02`), and `12` with your kernel's compiler version.

### Fix 2: Make it the default for the build (persistent)

```bash
$ sudo update-alternatives --install /usr/bin/gcc gcc /usr/bin/gcc-12 120
$ sudo update-alternatives --config gcc       # choose gcc-12
```

> This changes the compiler for *everything* on your system. Switch it back with the same `--config` command when you're done, or you may get surprises when building other software.

### Fix 3: The "ignore" switch (use with care)

For NVIDIA's own installer there's an override:

```bash
$ sudo IGNORE_CC_MISMATCH=1 ./NVIDIA-Linux-x86_64-<version>.run
```

This tells the installer "I know the compilers differ, build anyway." It *sometimes* works and *sometimes* produces a module that crashes the system. Treat it as an experiment, not a solution.

### Also check these common build blockers

- **Missing kernel headers**, the number one cause:
  ```bash
  $ sudo apt install linux-headers-$(uname -r) build-essential dkms
  ```
- **Secure Boot** rejects unsigned modules. Either enroll a signing key (your distro's installer usually offers it as "MOK enrollment" during driver install) or disable Secure Boot in firmware settings.
- **Conflict with nouveau**: when using the proprietary driver, nouveau must not load.
  ```bash
  $ echo -e "blacklist nouveau\noptions nouveau modeset=0" | sudo tee /etc/modprobe.d/blacklist-nouveau.conf
  $ sudo update-initramfs -u
  ```
  (Distro packages normally do this for you. Only do it manually for the `.run` method.)

## 3.6 Recovery: when you land on a black screen

1. Press `Ctrl + Alt + F3` to reach a text console and log in.
2. Remove the broken driver:
   ```bash
   $ sudo apt purge '^nvidia-.*'
   $ sudo apt autoremove
   $ sudo reboot
   ```
3. Still black? At the GRUB menu press `e`, add `nomodeset` at the end of the line starting with `linux`, then press `Ctrl + X` to boot once with basic graphics.
4. Restore the Timeshift snapshot if you took one.

## 3.7 Decision flow (summary)

```
Does the desktop work fine on nouveau?
├─ Yes → Stay. You're done.
└─ No / need NVIDIA features
     ├─ Is there a distro package for your branch? → Install it (Option 2)
     │     └─ Build fails? → check headers, GCC version, Secure Boot (3.5)
     ├─ Still failing? → Use an older LTS kernel and hold it (Option 3 + Module 3)
     ├─ Hybrid laptop? → Use the Intel/AMD GPU only (Option 4)
     └─ Nothing else works → .run installer with a snapshot taken first (Option 5)
```

---

# Part 4: Module 3 — Stability Shield & Kernel Hold

**Who this is for:** Anyone who finally got their old laptop working and wants it to **stay** that way.

**What you'll learn:**
- What a package hold is and what it protects
- How to hold your kernel and driver on apt, dnf and pacman systems
- How to stay safe while holding (it's a trade-off, and we'll be honest about it)

## 4.1 The problem

You spent a weekend getting your GPU driver working. Then a routine "Update" installs a new kernel, the NVIDIA module can't build against it, and next boot you're back to a black screen.

A **package hold** tells the package manager: "Don't change this package, no matter what else gets upgraded."

## 4.2 What to protect (the "Stability Shield" set)

Think of it as three layers:

| Layer | What to hold | Why |
|---|---|---|
| Kernel | The kernel image, its headers, and the *metapackage* that pulls in new kernels | A new kernel is the usual trigger for breakage |
| Driver | The GPU driver package | Prevents a driver upgrade or replacement |
| Compiler/DKMS (optional) | Only if a compiler change broke your build | Usually unnecessary; hold only if needed |

## 4.3 Debian / Ubuntu / Mint (apt)

### See what you're running

```bash
$ uname -r                                  # e.g. 5.15.0-130-generic
$ apt list --installed 2>/dev/null | grep -E "^linux-(image|headers|modules)"
```

### Hold the packages

Holding only the *specific* kernel isn't enough, because the **metapackage** (like `linux-image-generic` on Ubuntu or `linux-image-amd64` on Debian) will happily install a *new* kernel next to it and make it the default. Hold both.

**Ubuntu / Mint (example for kernel 5.15.0-130-generic):**

```bash
$ sudo apt-mark hold linux-image-generic linux-headers-generic
$ sudo apt-mark hold linux-image-5.15.0-130-generic
$ sudo apt-mark hold linux-headers-5.15.0-130-generic
$ sudo apt-mark hold linux-modules-5.15.0-130-generic
$ sudo apt-mark hold linux-modules-extra-5.15.0-130-generic
$ sudo apt-mark hold nvidia-driver-470        # your driver branch
```

**Debian (example):**

```bash
$ sudo apt-mark hold linux-image-amd64 linux-headers-amd64
$ sudo apt-mark hold linux-image-$(uname -r) linux-headers-$(uname -r)
$ sudo apt-mark hold nvidia-driver                # the actual package name may differ (e.g. nvidia-legacy-390xx-driver)
```

> Package names differ between distros and versions. Run the `apt list` command above to see the real names on *your* system. If a name doesn't exist, `apt-mark` prints an error; just remove that one from the command.

### Check, and undo

```bash
$ apt-mark showhold                                  # list everything on hold
$ sudo apt-mark unhold linux-image-generic           # release one package
```

### Stop automatic upgrades from sneaking around the hold

Held packages are skipped by `apt upgrade`, but double-check any **unattended-upgrades** setup:

```bash
$ sudo nano /etc/apt/apt.conf.d/50unattended-upgrades
```

Add the packages you want to exclude to the `Package-Blacklist` block:

```
Unattended-Upgrade::Package-Blacklist {
    "linux-image-";
    "linux-headers-";
    "nvidia-";
};
```

(Entries are matched as patterns against package names, so these cover the families.)

### Optional: pin which kernel GRUB boots

If an older kernel remains installed alongside a newer one, make sure GRUB defaults to the one you trust:

```bash
$ sudo nano /etc/default/grub
# set:  GRUB_DEFAULT=saved
# add:  GRUB_SAVEDEFAULT=true
$ sudo update-grub
$ grep -E "menuentry |submenu " /boot/grub/grub.cfg | cut -d"'" -f2   # list exact entry names
$ sudo grub-set-default "Advanced options for Ubuntu>Ubuntu, with Linux 5.15.0-130-generic"
```

Use the exact name your system prints. Names vary by distro.

## 4.4 Fedora (dnf)

```bash
$ sudo dnf install 'dnf-command(versionlock)'
$ sudo dnf versionlock add kernel kernel-core kernel-modules kernel-devel
$ sudo dnf versionlock list                      # show locks
$ sudo dnf versionlock delete kernel*            # remove them later
```

Fedora releases move fast and old releases reach end-of-life quickly. If you want a very stable base for an old laptop, consider a longer-lived distro instead of fighting Fedora's pace.

## 4.5 Arch (pacman)

In `/etc/pacman.conf`, under `[options]`:

```ini
IgnorePkg = linux linux-headers nvidia-470xx-dkms
```

> **Arch warning:** Arch does not support partial upgrades. Holding the kernel while upgrading the rest of the system can leave you with a kernel whose modules directory is missing or mismatched after a reboot. For Arch, the more robust approach is usually to **install the `linux-lts` kernel** (and `linux-lts-headers`) and use that, rather than holding a regular kernel.

## 4.6 The honest trade-off: holding means no kernel security updates

We want you to understand this clearly, not be told "just hold everything forever":

- A held kernel **does not get security fixes.** The longer you hold, the more known vulnerabilities pile up.
- It matters most if your laptop is used for **banking, work accounts, or exposes any services** to the network.
- It matters less on an offline or mostly-offline machine, or one used for casual browsing behind a normal home router. It still matters.

**A responsible way to use holds:**

1. **Prefer an LTS kernel.** Long-term-support kernels get backported security fixes for years. Hold *within* a supported series rather than freezing an unsupported version.
2. **Update on your schedule, not by surprise.** Once a month (or when a notable security update lands):
   ```bash
   $ sudo timeshift --create --comments "before monthly update"
   $ sudo apt-mark unhold linux-image-generic linux-headers-generic nvidia-driver-470
   $ sudo apt update && sudo apt upgrade
   $ sudo dkms status              # confirm the module built for the NEW kernel
   $ sudo reboot                   # test it. Keep the old kernel installed as a fallback
   ```
   If it works, re-hold. If it breaks, boot the old kernel from GRUB's "Advanced options" menu.
3. **Keep at least one known-good older kernel installed** as an escape hatch. Don't purge it.
4. **Hold as little as possible.** Kernel and GPU driver only. Everything else should keep updating, especially your browser.

## 4.7 A small "Stability Shield" checklist

Print it, pin it, or paste it into your notes:

- [ ] Snapshot taken before any change (Timeshift)
- [ ] Kernel and metapackage on hold (`apt-mark showhold`)
- [ ] GPU driver on hold
- [ ] A known-good older kernel is still installed
- [ ] Unattended upgrades won't override the holds
- [ ] Monthly "update window" on the calendar
- [ ] I know how to boot an older kernel from GRUB's Advanced options

---

# Part 5: Contributing & Community

## 5.1 How to help

- **Report what worked on your laptop:** model, distro, kernel, what you did. Even a short "Tested on ThinkPad T430, Debian 12, worked" is valuable.
- **Fix a typo or unclear sentence.** If it confused you, it will confuse the next person.
- **Translate** modules into your language.
- **Be kind.** No one here is "too much of a beginner". See our principles in Part 1.

## 5.2 Suggested repository structure

```
legacy-laptop-resurrection-kit/
├── README.md                  # what this is, and where to start
├── LICENSE                    # code license (MIT)
├── LICENSE-DOCS.md            # CC BY-SA 4.0 notice for the written guides
├── CONTRIBUTING.md            # how to help, in plain language
├── CODE_OF_CONDUCT.md         # be kind, no gatekeeping
├── SECURITY.md                # how to report a security problem
├── CHANGELOG.md
├── docs/
│   ├── guide.md               # the full guide
│   ├── battery.md             # battery saving and measuring
│   └── stress-test.md         # the stress test explained
├── profiles/                  # one file per tested laptop model
├── scripts/resurrect.sh       # the automation
├── tests/run-tests.sh         # tests on fake hardware
└── .github/workflows/tests.yml
```

## 5.3 Glossary

| Term | Meaning |
|---|---|
| **Kernel** | The core of Linux; it talks to your hardware. |
| **Kernel module** | A piece of code loaded into the kernel, such as a GPU driver. |
| **DKMS** | Tool that rebuilds out-of-tree modules for each new kernel. |
| **Governor** | The policy that decides how the CPU scales its speed. |
| **TLP** | A service that applies power-saving settings automatically. |
| **ACPI** | The firmware interface for power, battery and thermal info. |
| **Legacy driver branch** | A frozen driver release for older GPUs. |
| **nouveau** | The open-source driver for NVIDIA cards. |
| **Package hold** | An instruction to the package manager to leave a package alone. |
| **LTS** | Long-term support; a version that gets fixes for years. |
| **Optimus / hybrid graphics** | Laptops with both an integrated and an NVIDIA GPU. |

---

*This guide is a living document. Commands and package names change; when something here is out of date, please tell us.*
