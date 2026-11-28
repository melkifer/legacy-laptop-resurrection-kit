# Legacy Laptop Resurrection Kit

Give an old laptop a second life with lightweight Linux. A free, plain-language guide plus a safe, explained Bash script.

> **Status: early (v0.3.0).** Tested on **one** real laptop so far (ASUS N53SN, Linux Mint 21.3). Please read `profiles/README.md` for what "tested" means. Use `--dry-run` first, always.

## Quick start

```
git clone https://github.com/YOUR-USERNAME/legacy-laptop-resurrection-kit.git
cd legacy-laptop-resurrection-kit

./scripts/resurrect.sh check                 # read-only report, changes nothing
sudo ./scripts/resurrect.sh power --dry-run  # preview what would change
sudo ./scripts/resurrect.sh power            # apply, asks before each step
sudo ./scripts/resurrect.sh undo             # reverse everything the script did
```

## Commands

| Command | What it does |
|---|---|
| `check` | Read-only report about your laptop |
| `power` | TLP: maximum performance on AC, balanced on battery |
| `common` | SSD trim, zram on low RAM, log size limit |
| `battery` | Battery-only CPU settings (`--aggressive` for longer battery life) |
| `measure` | Measure battery power draw in watts |
| `stress` | Optional: full-load test for sleep, freezes, overheating (changes nothing) |
| `gpu` | Explains your NVIDIA situation (advice only) |
| `shield` | Holds kernel and GPU driver packages (apt only) |
| `apply` | power, common, gpu and shield in one go |
| `undo` | Reverses everything the script changed |

Every command accepts `--dry-run` and `--yes`. Everything the script changes is recorded so `undo` can reverse it.

## Documentation

- [Full guide](docs/guide.md)
- [Battery saving and measuring](docs/battery.md)
- [Stress test](docs/stress-test.md)
- [Tested-laptop profiles](profiles/README.md)

## Safety

- No command runs without being explained first, and `--dry-run` shows changes without making them.
- Profiles are treated as plain data and can never run commands.
- Tests run on fake hardware only: `bash tests/run-tests.sh`.
- Not covered yet: automatic legacy-NVIDIA driver patching. It is a possible optional module later, not part of this release.

## Support

Everything here is free. If it saved you time, you can say thanks with Pay-What-You-Want or a coffee. Supporters get no extra features.

[Buy me a coffee](https://buymeacoffee.com/melkifer)

## License

Code: MIT (`LICENSE`). Written guides: CC BY-SA 4.0 (`LICENSE-DOCS.md`).
