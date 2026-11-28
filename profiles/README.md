# Tested-laptop profiles

A **profile** tells `resurrect.sh` how to treat one specific laptop model: which extra power settings
to apply, and how much we actually know it works.

## Why profiles exist

The generic settings in the script are conservative, but every laptop's firmware behaves a little
differently. Profiles let the community record "this exact model needed this tweak" so the next
owner of the same laptop doesn't have to rediscover it.

## Honesty rule

The script only reports a laptop as tested if its profile says so:

| STATUS | Meaning |
|---|---|
| `draft` | Written but not confirmed on real hardware. The script says so out loud. |
| `community-tested` | At least one person ran it on this model and reported success (see `TESTED_ON`). |
| `maintainer-tested` | A project maintainer verified it on real hardware. |

There is one profile so far, `asus-n53sn.conf`: **maintainer-tested** on a real ASUS N53SN with the battery removed (AC only). Battery use on that model was not tested. Other models still need their first real test run.

## How to add yours

1. Run `./scripts/resurrect.sh check` and note the machine line and the BIOS version.
2. Copy `_template.conf.example` to `profiles/<vendor>-<model>.conf`.
3. Run `sudo ./scripts/resurrect.sh power --dry-run`, then the real run, and check the results with
   `sudo tlp-stat -p` and `watch -n1 "grep MHz /proc/cpuinfo"`.
4. Open a pull request with the profile and what you observed.

## Safety

TLP reads its config files as shell scripts, so the script treats profiles as plain data: unknown keys
are ignored, and only a short allow-list of TLP setting names with plain values is accepted.
A profile can never run commands.
