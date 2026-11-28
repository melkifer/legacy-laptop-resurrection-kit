# How to help

You do not need to be an expert. The most useful contribution is **a real test report**.

## Report that it worked (or did not)

Open an issue with: laptop model (`./scripts/resurrect.sh check` prints it), Linux distro and version, kernel version (`uname -r`), the commands you ran, and what happened. A short "Tested on ThinkPad T430, Debian 12, worked" is valuable.

## Add a laptop profile

See `profiles/README.md`. Only claim what you saw with your own eyes. New profiles start as `community-tested` at best.

## Change the script

1. Make your change.
2. Run `bash tests/run-tests.sh`. Everything must pass.
3. If you add a feature, add a test for it.
4. Open a pull request and explain the change in plain words.

## Fix the docs

If a sentence confused you, it will confuse the next person. Fix it.

By contributing you agree your work is released under the licenses in `LICENSE` and `LICENSE-DOCS.md`.
