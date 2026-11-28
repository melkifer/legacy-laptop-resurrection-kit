# Stress test: does your laptop stay awake and cool under full load?

`resurrect.sh stress` is an **optional** check. It changes nothing on your system. It makes every CPU core work as hard as it can for a while and watches what happens.

## Why it exists

Some laptops (for example an ASUS N53SN with the battery removed) fall asleep or switch off by themselves when the firmware gets confused about power. Under full load the problem shows up faster. If the laptop survives a stress test, that is good evidence the fix works. It is evidence, not proof.

## How to run it

```
./scripts/resurrect.sh stress --dry-run     # preview, starts nothing
./scripts/resurrect.sh stress               # 60 seconds
./scripts/resurrect.sh stress --seconds=300 # 5 minutes (allowed: 2 to 600)
```

No `sudo` and no extra packages are needed. Plug in the charger (or run on battery, if that is what you want to test). The fan will get loud. Press `Ctrl+C` to stop early.

## What it watches

| What | How | What it means |
|---|---|---|
| **Sleep or freeze** | The script checks the clock once a second. If 5 or more seconds pass in one step, the whole laptop was frozen or asleep. | Reported as **FAIL**. |
| **Overheating** | Reads the kernel's temperature sensors. At 95 C or more it stops the load. | Reported as stopped early. Clean the fan and replace the thermal paste. |
| **Throttling** | Reads the kernel's counters of "this core slowed down because it was too hot". | A note, not a failure. Often dust or dry thermal paste. |

If the laptop **switches off completely**, the script cannot print anything, because it is gone too. So: **if you see no result at all, that is also a failed test.** Write that down.

## Honest limits

- A PASS means "no problem in this run". A sleep problem that appears once an hour will not show up in 60 seconds. For those, run a longer test (`--seconds=600`) and repeat it.
- If `sleep.target` is masked (sleep switched off in the system), the test warns you, because a PASS then proves nothing about sleep.
- The load is plain CPU work. It does not stress the graphics card or the disk.
- Not every laptop reports temperatures. Then the result says "not reported".

## How to add your result to a profile

Put what you saw into the `TESTED_ON` and `NOTES` lines of your profile (see `profiles/README.md`). Say exactly what you ran, for example "60 s stress test, no sleep". Do not write that it "fixes" something unless you saw it with your own eyes.
