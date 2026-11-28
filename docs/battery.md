# Battery Optimization

> Make an old laptop last longer on battery, and **measure** whether it worked.
> Part of the [Legacy Laptop Resurrection Kit](guide.md). Read-only commands first, one small change after that, and an `undo` for everything.

**Status:** v0.2 · Tested only on *fake* hardware so far (see [Results](#results-from-real-laptops)). Real-laptop reports are what this page needs most.

---

## In one minute

```bash
./scripts/resurrect.sh check                    # look at your laptop (changes nothing)
./scripts/resurrect.sh measure                  # BEFORE: unplug the charger first, then run
sudo ./scripts/resurrect.sh battery --dry-run   # preview: shows exactly what would change
sudo ./scripts/resurrect.sh battery             # apply (asks you to confirm)
./scripts/resurrect.sh measure                  # AFTER: unplug, wait a minute, run again
sudo ./scripts/resurrect.sh undo                # go back to how it was
```

Lines starting with `sudo` change your system. Everything else only reads.

---

## What it does, and what it does not

**Honest summary:** [TLP](https://linrunner.de/tlp/), the tool we build on, already does most battery-saving work out of the box (disks, SATA links, Wi-Fi, USB, audio, PCIe). Exact defaults differ between TLP versions; `sudo tlp-stat -c` shows what your version does. So this command is **not magic**. What it adds:

1. **Makes sure TLP is really in charge.** Two power managers fighting each other (TLP and `power-profiles-daemon`) is a common reason "I installed TLP and nothing changed".
2. **Battery-only CPU settings that suit older CPUs.** The right governor depends on the CPU driver (see the table below). Picking wrongly can pin an old CPU to its slowest speed.
3. **Turbo boost off on battery.** Less heat and power; bursts of work are a bit slower.
4. **Checks the discrete GPU** on hybrid laptops (see [The discrete GPU](#the-discrete-gpu)), often the biggest single drain.
5. **`measure`:** shows the real power draw in watts, so you can compare before and after instead of guessing.

**What it can't fix:** a worn-out battery, a bright screen, a dusty fan, a browser with 40 tabs. These usually matter more than any setting. See [Bigger than any setting](#bigger-than-any-setting).

**How much will you save?** It depends on the laptop, and we have no measured results yet. Use `measure` to find out for *your* machine. That is the point of the command.

### What the command changes (the complete list)

| Change | When | How to reverse |
|---|---|---|
| Installs TLP | only if it is missing | `sudo apt remove tlp` (undo leaves packages alone) |
| Masks `power-profiles-daemon` | only if it exists | `undo` unmasks it |
| Writes `/etc/tlp.d/20-resurrection-battery.conf` | always | `undo` deletes it (and restores a file it replaced) |
| Enables the `tlp` service | only if it was not enabled | `undo` disables it |

It never touches your AC-power behaviour, your kernel, your drivers or your bootloader.

---

## Requirements

- Linux with systemd.
- **TLP 1.3 or newer** (it needs the `/etc/tlp.d` folder). For example Ubuntu 20.04+, Linux Mint 20+, Debian 11+, current Fedora. The script stops with a clear message if yours is older.
- The script can install TLP itself on apt, dnf and pacman systems.
- A battery. (No battery? See [guide §2.5](guide.md) and `resurrect.sh power`.)

---

## Measuring properly

`measure` reads the battery's own power meter for 30 seconds (change with `--seconds=60`) and prints the average, a rough runtime, and a `RESULT` line you can copy:

```
RESULT 2026-11-28 15:10  14.52 W  screen=50%  governor=powersave  tlp=active
```

For a fair comparison:

1. **Unplug the charger and wait about a minute.** It only works while the battery is discharging, and readings settle after a short while.
2. **Same screen brightness** both times. The script prints it in the `RESULT` line.
3. **Same programs open**, ideally doing nothing. Close the browser or keep the same tabs.
4. **Measure twice** each time. Small differences between runs are probably noise.
5. "Before" means *your laptop as it is today*. If TLP was already running, the difference will be smaller than from a completely untuned system.

> Rough runtime is `full-charge capacity ÷ average draw`. It uses the capacity your *worn* battery really has, but real use varies, so treat it as a guide, not a promise. Some batteries report their power draw poorly; compare numbers from the same laptop only.

---

## What each setting does

| Setting (battery only) | Effect | Trade-off |
|---|---|---|
| `CPU_SCALING_GOVERNOR_ON_BAT` | How the CPU chooses its speed. `powersave` for `intel_pstate` / `amd-pstate-epp` (still scales up when needed). `conservative` (or `schedutil`/`ondemand`) for older drivers like `acpi-cpufreq`, where `powersave` would mean "always slowest". | Slightly less snappy |
| `CPU_ENERGY_PERF_POLICY_ON_BAT=balance_power` | Tells the CPU to favour efficiency over speed. TLP applies it only where the CPU supports it; `sudo tlp-stat -p` shows whether it took effect. If unsupported the line simply has no effect. | None expected |
| `CPU_BOOST_ON_BAT=0` | Turbo boost off. | Short bursts are slower |
| `PLATFORM_PROFILE_ON_BAT` | Firmware fan/power profile, written **only** on laptops that offer one (mostly newer ones). | Depends on firmware |

### `--aggressive`

```bash
sudo ./scripts/resurrect.sh battery --aggressive
```

Adds `CPU_MAX_PERF_ON_BAT=60` (the CPU may use at most 60% of its performance range on battery), the `power` energy policy, and the `low-power` platform profile where offered. Longer battery, visibly slower laptop. Try the normal level first, and `measure` both.

---

## The discrete GPU

Many laptops from the 2010s have two graphics chips: a small Intel/AMD one for everyday use and an NVIDIA one for demanding programs ("hybrid" or Optimus graphics). When the NVIDIA chip is **awake** but nothing needs it, it can be the biggest battery drain in the laptop.

`check` and `battery` read the kernel's own status for it:

| You see | Meaning |
|---|---|
| `suspended` | Asleep. This is what you want on battery. |
| `active` | Awake. Fine while a game or 3D program runs; wasteful if nothing needs it. |
| `unsupported` | The driver in use can't put it to sleep. |

If it stays awake with nothing using it, the options (easiest first) are in [guide §3.4](guide.md): stay on the open-source `nouveau` driver, or run on the Intel/AMD graphics only (for example `sudo prime-select intel` on Ubuntu-based systems).

> **Tip:** tools like `lspci` can briefly wake a sleeping GPU just by looking at it. The script reads the status *before* it runs anything like that. If you check by hand, look at `/sys/bus/pci/devices/*/power/runtime_status` rather than running `lspci` first.

---

## Bigger than any setting

Roughly in order of how much they usually matter:

1. **Screen brightness.** Turn it down. Try 30-50% indoors.
2. **The battery's age.** `check` shows its health. Below about 40-60% no software will fix it; a new battery will. A swollen or bulging battery is a safety hazard. Stop using it and see [guide §1.4](guide.md).
3. **What is running.** Video, many browser tabs, indexing and sync tools. `sudo powertop` (the *Overview* tab) shows what wakes the CPU most.
4. **Wi-Fi and Bluetooth** you don't use.
5. **Dust and old thermal paste**: a hot laptop spins its fan harder and throttles ([guide §2.4](guide.md)).

> **About `powertop --auto-tune`:** it flips every setting to "Good" at once, including USB autosuspend, which can make mice and keyboards misbehave. TLP already covers most of it more carefully, so use powertop to *look*, not to *apply*.

---

## Troubleshooting

**TLP doesn't seem active.** Run `sudo tlp-stat -s`. It should say TLP is enabled. If another power tool runs too (`auto-cpufreq`, `laptop-mode-tools`), disable it.

**A USB mouse or keyboard lags or disconnects on battery.** USB autosuspend is the usual cause. Find the device ID with `lsusb` (the part like `046d:c077`), then create `/etc/tlp.d/30-local.conf` with:

```
USB_DENYLIST="046d:c077"
```

(Older TLP versions call it `USB_BLACKLIST`.) Then run `sudo tlp start`.

**The laptop feels too slow on battery.** That is the trade-off. Run without `--aggressive`, or `sudo ./scripts/resurrect.sh undo`. You can also edit the file by hand: it is plain text with comments.

**`measure` says the battery doesn't report its power draw.** Some firmware doesn't. You can still compare runtimes by hand: note the percentage, use the laptop the same way for 30 minutes, and compare.

**`measure` says it must be discharging.** Unplug the charger and wait about a minute. A battery that is full and "Not charging" counts as not discharging.

**Charge limits (stop at 80%).** Not part of this script. TLP supports them only on certain laptops (mostly some ThinkPads and a few other brands), and most laptops of this age don't have them.

---

## Undo

```bash
sudo ./scripts/resurrect.sh undo
```

Reverses everything the script recorded: removes the config file, restores any file it replaced, unmasks `power-profiles-daemon`, disables the TLP service it enabled. **Installed packages stay**; the script tells you the command to remove them.

---

## Results from real laptops

No community results yet. If you try this, please share:

```
Laptop:            (brand, model, year)
Distro / kernel:   (cat /etc/os-release | head -2 ; uname -r)
TLP version:       (tlp --version)
Level:             balanced | aggressive
Before:            RESULT line from `measure`
After:             RESULT line from `measure`
Output of:         ./scripts/resurrect.sh check
Problems:          (anything odd? mouse lag, slowness, errors)
```

Open an issue or a pull request. If it worked well, you can turn it into a profile for your model: see [profiles/README.md](../profiles/README.md).

---

## For contributors

The tests use fake hardware and fake system tools, so they never touch a real system:

```bash
bash tests/run-tests.sh        # most tests
sudo bash tests/run-tests.sh   # also the "real run" tests (still only on fake files)
```

Please run them after every change, especially to the profile parsing and the `undo` path checks. Those protect people from a bad profile or log file running commands as root.
