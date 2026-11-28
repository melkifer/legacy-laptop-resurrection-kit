#!/usr/bin/env bash
#
# Tests for scripts/resurrect.sh
#
# They use FAKE hardware (made-up files that look like /sys) and FAKE system tools
# (systemctl, apt-get, tlp ...), so they never change your real system.
#
#   bash tests/run-tests.sh         runs everything that does not need root
#   sudo bash tests/run-tests.sh    also runs the "real run" tests (still only on fake files)
#
# Run these after EVERY change to resurrect.sh, especially to the safety checks:
# profile parsing, the undo path checks and the root/confirm rules.

set -u

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${HERE}/../scripts/resurrect.sh"
ORIG_PATH="$PATH"
T="$(mktemp -d)" || { echo "Cannot create a temporary folder. Nothing was run."; exit 2; }
if [[ -z "$T" || ! -d "$T" ]]; then echo "Cannot create a temporary folder. Nothing was run."; exit 2; fi
trap 'rm -rf "$T"' EXIT
W="${T}/w"
PASS=0; FAIL=0; SKIP=0

# ---------------------------------------------------------------- assertions
pass() { PASS=$(( PASS + 1 )); printf '  ok    %s\n' "$1"; }
fail() { FAIL=$(( FAIL + 1 )); printf '  FAIL  %s\n' "$1"; }
has() {
  if grep -qF -- "$2" <<<"$3"; then pass "$1"; else
    fail "$1  (missing: $2)"; sed 's/^/        | /' <<<"$3" | head -15
  fi
}
hasnt() { if grep -qF -- "$2" <<<"$3"; then fail "$1  (should not contain: $2)"; else pass "$1"; fi; }
file_has() { if [[ -f "$2" ]] && grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1  ($2 lacks: $3)"; fi; }
exists() { if [[ -e "$2" ]]; then pass "$1"; else fail "$1  (missing: $2)"; fi; }
absent() { if [[ -e "$2" ]]; then fail "$1  (should not exist: $2)"; else pass "$1"; fi; }
count_lines() { grep -c -- "$1" "$2" 2>/dev/null || true; }
need_root() {
  if [[ $EUID -ne 0 ]]; then SKIP=$(( SKIP + 1 )); printf '  skip  %s (needs root)\n' "$1"; return 1; fi
  return 0
}
rk() { bash "$SCRIPT" "$@" 2>&1; }

# ---------------------------------------------------------------- fake system tools
make_shims() {
  cat > "${W}/shimbin/systemctl" <<'SH'
#!/usr/bin/env bash
D="$SHIM_STATE"
echo "systemctl $*" >> "$D/calls.log"
cmd="${1:-}"; shift || true
unit="${*: -1}"
case "$cmd" in
  cat)        [[ -e "$D/units/$unit" ]] && exit 0 || exit 1 ;;
  is-enabled) if [[ -e "$D/enabled/$unit" ]]; then cat "$D/enabled/$unit"; echo; exit 0; else echo disabled; exit 1; fi ;;
  is-active)  if [[ -e "$D/active/$unit" ]]; then echo active; exit 0; else echo inactive; exit 3; fi ;;
  enable)     printf 'enabled' > "$D/enabled/$unit"; touch "$D/active/$unit" ;;
  disable)    rm -f "$D/enabled/$unit" "$D/active/$unit" ;;
  mask)       printf 'masked' > "$D/enabled/$unit"; rm -f "$D/active/$unit" ;;
  unmask)     rm -f "$D/enabled/$unit" ;;
esac
exit 0
SH
  cat > "${W}/shimbin/dpkg-query" <<'SH'
#!/usr/bin/env bash
pkg="${*: -1}"
if grep -qxF -- "$pkg" "$SHIM_STATE/installed.txt"; then printf 'ii '; exit 0; fi
exit 1
SH
  cat > "${W}/shimbin/apt-get" <<'SH'
#!/usr/bin/env bash
D="$SHIM_STATE"
echo "apt-get $*" >> "$D/calls.log"
if [[ "${1:-}" == "install" ]]; then
  shift
  for a in "$@"; do
    [[ "$a" == -* ]] && continue
    echo "$a" >> "$D/installed.txt"
    case "$a" in
      tlp)        touch "$D/units/tlp.service"; cp "$SHIM_BIN/tlp.real" "$SHIM_BIN/tlp" ;;
      thermald)   touch "$D/units/thermald.service" ;;
      zram-tools) touch "$D/units/zramswap.service" ;;
    esac
  done
fi
exit 0
SH
  cat > "${W}/shimbin/tlp.real" <<'SH'
#!/usr/bin/env bash
echo "tlp $*" >> "$SHIM_STATE/calls.log"
if [[ "${1:-}" == "--version" ]]; then echo "TLP ${SHIM_TLP_VERSION:-1.5.0}"; fi
exit 0
SH
  chmod +x "${W}"/shimbin/*
}

# ---------------------------------------------------------------- a fresh fake laptop
fresh() {
  rm -rf "$W"
  mkdir -p "$W"/{cpudir,state,etc,dmi,profiles,cpu,ps,thermal,block,pci,backlight,shimbin,shim/units,shim/enabled,shim/active}
  export RK_ETC_ROOT="$W/etc" RK_STATE_DIR="$W/state" RK_DMI_DIR="$W/dmi" RK_PROFILE_DIR="$W/profiles" \
         RK_CPUFREQ="$W/cpu" RK_POWER_SUPPLY="$W/ps" RK_THERMAL_DIR="$W/thermal" \
         RK_PLATFORM_PROFILE_CHOICES="$W/no-such-file" RK_BLOCK_DIR="$W/block" RK_MEMINFO="$W/meminfo" \
         RK_PCI_DIR="$W/pci" RK_BACKLIGHT_DIR="$W/backlight" RK_VGASWITCHEROO="$W/no-such-file-2" \
         RK_LSPCI_FILE="$W/lspci.txt" RK_MEASURE_INTERVAL=1 RK_CPU_DIR="$W/cpudir" RK_STRESS_WORKERS=1 RK_STRESS_INTERVAL=0.5 SHIM_STATE="$W/shim" SHIM_BIN="$W/shimbin"
  : > "$W/lspci.txt"; : > "$W/shim/calls.log"
  printf 'MemTotal:        8388608 kB\n' > "$W/meminfo"
  printf 'bash\n' > "$W/shim/installed.txt"
  touch "$W/shim/units/power-profiles-daemon.service" "$W/shim/units/fstrim.timer" "$W/shim/units/systemd-journald.service"
  printf 'enabled' > "$W/shim/enabled/power-profiles-daemon.service"
  touch "$W/shim/active/power-profiles-daemon.service"
  make_shims
  export PATH="$W/shimbin:$ORIG_PATH"
}
mk_cpu_pstate() {
  printf 'intel_pstate\n' > "$W/cpu/scaling_driver"
  printf 'performance powersave\n' > "$W/cpu/scaling_available_governors"
  printf 'powersave\n' > "$W/cpu/scaling_governor"
}
mk_cpu_acpi() {
  printf 'acpi-cpufreq\n' > "$W/cpu/scaling_driver"
  printf 'conservative ondemand powersave performance schedutil\n' > "$W/cpu/scaling_available_governors"
  printf 'ondemand\n' > "$W/cpu/scaling_governor"
}
mk_battery() { # status [power_in_microwatts]
  rm -rf "$W/ps"; mkdir -p "$W/ps/AC" "$W/ps/BAT0"
  printf 'Mains\n' > "$W/ps/AC/type"
  printf 'Battery\n' > "$W/ps/BAT0/type"; printf '1\n' > "$W/ps/BAT0/present"
  printf '%s\n' "$1" > "$W/ps/BAT0/status"
  if [[ "$1" == "Discharging" ]]; then printf '0\n' > "$W/ps/AC/online"; else printf '1\n' > "$W/ps/AC/online"; fi
  if [[ -n "${2:-}" ]]; then printf '%s\n' "$2" > "$W/ps/BAT0/power_now"; fi
  printf '30000000\n' > "$W/ps/BAT0/energy_full"
  printf '48000000\n' > "$W/ps/BAT0/energy_full_design"
}
mk_no_battery() { rm -rf "$W/ps"; mkdir -p "$W/ps/AC"; printf 'Mains\n' > "$W/ps/AC/type"; printf '1\n' > "$W/ps/AC/online"; }
mk_dmi() { printf '%s' "$1" > "$W/dmi/sys_vendor"; printf '%s' "$2" > "$W/dmi/product_name"; }
mk_pci() { # slot vendor class [runtime_status]
  mkdir -p "$W/pci/$1/power"
  printf '%s\n' "$2" > "$W/pci/$1/vendor"; printf '%s\n' "$3" > "$W/pci/$1/class"
  if [[ -n "${4:-}" ]]; then printf '%s\n' "$4" > "$W/pci/$1/power/runtime_status"; printf 'auto\n' > "$W/pci/$1/power/control"; fi
}
cfg_of() { grep '^    | ' <<<"$1" || true; }   # only the "settings that will be written" lines

# ============================================================================
echo "== basics"
fresh
has   "version prints"                    "0." "$(rk --version)"
has   "help lists battery"                "battery" "$(rk help)"
has   "unknown command refused"           "Unknown command" "$(rk bogus)"
has   "unknown option refused"            "Unknown option" "$(rk check --nope)"
has   "extra argument refused"            "Unexpected extra argument" "$(rk check extra)"

# ============================================================================
echo "== measure"
fresh; mk_cpu_pstate; mk_battery Discharging 14520000
mkdir -p "$W/backlight/bl0"; printf '150\n' > "$W/backlight/bl0/brightness"; printf '300\n' > "$W/backlight/bl0/max_brightness"
out="$(rk measure --seconds=2)"
has   "average power in watts"            "14.52 W" "$out"
has   "rough runtime from full capacity"  "about 2.0 hours" "$out"
has   "battery health shown"              "62% of original capacity" "$out"
has   "result line has screen brightness" "screen=50%" "$out"
has   "result line has governor"          "governor=powersave" "$out"
# If TLP is really installed on the machine running the tests, the script sees it too,
# so the exact word depends on that machine. The line must be there either way.
has   "result line has TLP state"         "tlp=" "$out"
if ! PATH="$ORIG_PATH" command -v tlp >/dev/null 2>&1; then
  has "TLP not installed is reported"     "tlp=not-installed" "$out"
fi

fresh; mk_cpu_pstate; mk_battery Discharging
rm -f "$W/ps/BAT0/energy_full" "$W/ps/BAT0/energy_full_design"
printf '1500000\n' > "$W/ps/BAT0/current_now"; printf '11100000\n' > "$W/ps/BAT0/voltage_now"
printf '3000000\n' > "$W/ps/BAT0/charge_full"; printf '4400000\n' > "$W/ps/BAT0/charge_full_design"
out="$(rk measure --seconds=2)"
has   "charge-based battery (mA x mV)"    "16.65 W" "$out"
has   "charge-based capacity in Wh"       "33.30 Wh" "$out"

printf -- '-1500000\n' > "$W/ps/BAT0/current_now"; printf '011100000\n' > "$W/ps/BAT0/voltage_now"
has   "negative current, leading zeros"   "16.65 W" "$(rk measure --seconds=2)"

mk_battery Charging 9000000
has   "refuses while charging"            "has to be discharging" "$(rk measure --seconds=2)"
mk_battery Discharging
has   "battery that reports nothing"      "does not report its power draw" "$(rk measure --seconds=2)"
mk_no_battery
has   "no battery"                        "No battery detected" "$(rk measure --seconds=2)"
for v in 1 601 abc -5; do
  has "bad --seconds=$v refused"          "--seconds must be a whole number" "$(rk measure --seconds=$v)"
done

# ============================================================================
echo "== stress"
fresh; mk_battery Charging
out="$(rk stress --seconds=3)"
has   "healthy laptop passes"             "PASS" "$out"
has   "reports zero sleep events"          "Sleep or freeze events 0" "$out"
hasnt "no FAIL on a healthy laptop"        "FAIL" "$out"
has   "dry run says nothing was changed"   "NOTHING was changed" "$(rk stress --dry-run)"
hasnt "dry run starts no workers"          "Starting." "$(rk stress --dry-run)"
has   "dry run offers a command without sudo" "To run it for real" "$(rk stress --dry-run)"
absent "stress leaves no state file"       "$W/state/changes.log"
has   "no systemctl change calls"          "0" "$(grep -cE 'systemctl (mask|unmask|enable|disable)' "$W/shim/calls.log" || true)"
# a laptop that sleeps: the clock jumps 120 s in one step
has   "sleep (clock jump) is a FAIL"       "FAIL" "$(RK_STRESS_JUMP=120 rk stress --seconds=3)"
hasnt "sleep is never a PASS"              "PASS" "$(RK_STRESS_JUMP=120 rk stress --seconds=3)"
# overheating
mkdir -p "$W/thermal/thermal_zone0"; printf '99000\n' > "$W/thermal/thermal_zone0/temp"
out="$(rk stress --seconds=30)"
has   "overheating aborts early"           "Stopped early: the temperature reached 99 C" "$out"
hasnt "overheating is never a PASS"        "PASS" "$out"
printf '60000\n' > "$W/thermal/thermal_zone0/temp"
has   "peak temperature shown"             "Peak temperature       60 C" "$(rk stress --seconds=3)"
# throttle counter rising during the run
mkdir -p "$W/cpudir/cpu0/thermal_throttle"; printf '5\n' > "$W/cpudir/cpu0/thermal_throttle/core_throttle_count"
out="$( ( sleep 1; printf '9\n' > "$W/cpudir/cpu0/thermal_throttle/core_throttle_count" ) & rk stress --seconds=3; wait )"
has   "throttling is reported"             "Throttle events        4" "$out"
has   "throttling explained to the user"   "slowed itself down" "$out"
# masked sleep.target makes the test meaningless
printf 'masked' > "$W/shim/enabled/sleep.target"
has   "masked sleep.target warned about"   "sleep.target is masked" "$(rk stress --dry-run)"
fresh
for v in 1 601 abc -5; do
  has "stress bad --seconds=$v refused"    "--seconds must be a whole number" "$(rk stress --seconds=$v)"
done
# the busy workers are copies of the script itself, so give this run a unique name and look for it
mkdir -p "$W/uniq"; cp "$SCRIPT" "$W/uniq/resurrect-$$.sh"
bash "$W/uniq/resurrect-$$.sh" stress --seconds=2 >/dev/null 2>&1
has   "workers are all gone afterwards"    "0" "$(pgrep -fc "resurrect-$$.sh" || true)"

# ============================================================================
echo "== shipped ASUS N53SN profile"
fresh; mk_cpu_pstate; mk_no_battery; mk_dmi "ASUSTeK Computer Inc." "N53SN"
export RK_PROFILE_DIR="${HERE}/../profiles"
out="$(rk power --dry-run)"
has   "real profile matches ASUSTeK N53SN"   "ASUS N53SN (battery removed, AC only)" "$out"
has   "status shown as maintainer-tested"    "maintainer-tested" "$out"
has   "sleep fix recorded in notes"          "no longer happens" "$out"
has   "profile AC lines applied"             "CPU_BOOST_ON_AC=1" "$out"
mk_dmi "ASUSTeK Computer Inc." "X99ZZ"
hasnt "other ASUS models do not match"       "N53SN" "$(rk power --dry-run)"
for f in "${HERE}"/../profiles/*.conf; do
  for k in NAME STATUS MATCH_VENDOR MATCH_PRODUCT TESTED_ON NOTES; do
    file_has "$(basename "$f") has $k" "$f" "${k}="
  done
done

# ============================================================================
echo "== check"
fresh; mk_cpu_pstate; mk_battery Discharging 12000000
out="$(rk check)"
has   "check shows power draw"            "12.00 W" "$out"
absent "check leaves no state file"       "$W/state/changes.log"
absent "check writes no config"           "$W/etc/tlp.d"

echo "== discrete GPU status"
fresh; mk_pci 0000:00:02.0 0x8086 0x030000; mk_pci 0000:01:00.0 0x10de 0x030200 suspended
out="$(rk check)"
has   "sleeping NVIDIA GPU is good news"  "NVIDIA GPU is asleep" "$out"
mk_pci 0000:01:00.0 0x10de 0x030200 active
out="$(rk check)"
has   "awake NVIDIA GPU is flagged"       "NVIDIA GPU is awake" "$out"
rm -rf "$W/pci/0000:00:02.0"
out="$(rk check)"
hasnt "no advice when NVIDIA is the only GPU" "is awake" "$out"
has   "but its state is still listed"     "active (power control: auto)" "$out"

# ============================================================================
echo "== battery (dry run)"
fresh; mk_cpu_pstate; mk_battery Discharging 12000000
out="$(rk battery --dry-run)"; cfg="$(cfg_of "$out")"
has   "intel_pstate: powersave on battery"  "CPU_SCALING_GOVERNOR_ON_BAT=powersave" "$cfg"
has   "intel_pstate: balance_power"         "CPU_ENERGY_PERF_POLICY_ON_BAT=balance_power" "$cfg"
has   "turbo off on battery"                "CPU_BOOST_ON_BAT=0" "$cfg"
hasnt "never touches AC settings"           "_ON_AC" "$cfg"
hasnt "balanced level has no speed cap"     "CPU_MAX_PERF" "$cfg"
has   "dry run says nothing was changed"    "NOTHING was changed" "$out"
hasnt "dry run does not claim 'Done'"       "== Done" "$out"
has   "dry run: power says so too"          "NOTHING was changed" "$(rk power --dry-run)"
has   "dry run: common says so too"         "NOTHING was changed" "$(rk common --dry-run)"
absent "dry run writes nothing"             "$W/etc/tlp.d/20-resurrection-battery.conf"
absent "dry run records nothing"            "$W/state/changes.log"

cfg="$(cfg_of "$(rk battery --dry-run --aggressive)")"
has   "aggressive: caps CPU speed"          "CPU_MAX_PERF_ON_BAT=60" "$cfg"
has   "aggressive: power energy policy"     "CPU_ENERGY_PERF_POLICY_ON_BAT=power" "$cfg"

mk_cpu_acpi
cfg="$(cfg_of "$(rk battery --dry-run)")"
has   "old driver: dynamic governor, not powersave" "CPU_SCALING_GOVERNOR_ON_BAT=conservative" "$cfg"

printf 'low-power balanced performance\n' > "$W/pp"; export RK_PLATFORM_PROFILE_CHOICES="$W/pp"
has   "platform profile used when offered"  "PLATFORM_PROFILE_ON_BAT=balanced" "$(cfg_of "$(rk battery --dry-run)")"
has   "aggressive uses low-power profile"   "PLATFORM_PROFILE_ON_BAT=low-power" "$(cfg_of "$(rk battery --dry-run --aggressive)")"

mk_no_battery
has   "no battery: explains and stops"      "No battery detected" "$(rk battery --dry-run)"

echo "== battery profiles"
fresh; mk_cpu_pstate; mk_battery Discharging 12000000; mk_dmi "ASUSTeK Computer Inc." "N53SN"
cat > "$W/profiles/asus-n53sn.conf" <<EOF
NAME="ASUS N53SN"
STATUS="draft"
MATCH_VENDOR="ASUS"
MATCH_PRODUCT="N53SN"
TLP="WIFI_PWR_ON_BAT=on"
TLP="CPU_BOOST_ON_AC=1"
TLP="CPU_BOOST_ON_BAT=0; touch $W/PWNED"
TLP="\$(touch $W/PWNED2)"
EVIL="touch $W/PWNED3"
EOF
out="$(rk battery --dry-run)"; cfg="$(cfg_of "$out")"
has   "profile matched by vendor/product"   "ASUS N53SN" "$out"
has   "draft profile is called unconfirmed" "NOT confirmed by anyone yet" "$out"
has   "profile battery setting included"    "WIFI_PWR_ON_BAT=on" "$cfg"
hasnt "profile AC setting left out"         "CPU_BOOST_ON_AC" "$cfg"
has   "injection attempt rejected"          "Rejected unsafe" "$out"
hasnt "injected command not in config"      "touch" "$cfg"
absent "injection 1 did not run"            "$W/PWNED"
absent "injection 2 did not run"            "$W/PWNED2"
absent "unknown key ignored, not run"       "$W/PWNED3"

# ============================================================================
echo "== battery (real run on fake system)"
if need_root "battery real run"; then
  fresh; mk_cpu_pstate; mk_battery Discharging 12000000
  out="$(rk battery --yes)"
  dropin="$W/etc/tlp.d/20-resurrection-battery.conf"
  state="$(cat "$W/state/changes.log" 2>/dev/null)"; calls="$(cat "$W/shim/calls.log")"
  exists "drop-in written"                    "$dropin"
  file_has "drop-in has battery settings"     "$dropin" "CPU_BOOST_ON_BAT=0"
  has   "TLP installed"                       "apt-get install -y tlp" "$calls"
  has   "TLP started"                         "tlp start" "$calls"
  has   "power-profiles-daemon masked"        "systemctl mask --now power-profiles-daemon.service" "$calls"
  has   "records install"                     "INSTALLED tlp" "$state"
  has   "records mask"                        "MASKED power-profiles-daemon.service" "$state"
  has   "records enable"                      "ENABLED tlp.service" "$state"
  has   "records the drop-in"                 "CREATED $dropin" "$state"

  rk battery --yes >/dev/null
  state="$(cat "$W/state/changes.log")"
  [[ "$(count_lines '^MASKED' "$W/state/changes.log")" == "1" ]] && pass "second run does not mask twice" || fail "second run masked twice"
  [[ "$(count_lines '^CREATED' "$W/state/changes.log")" == "1" ]] && pass "second run does not record twice" || fail "second run recorded twice"

  out="$(rk undo --yes)"; calls="$(cat "$W/shim/calls.log")"
  absent "undo removes the drop-in"           "$dropin"
  has   "undo unmasks power-profiles-daemon"  "systemctl unmask power-profiles-daemon.service" "$calls"
  has   "undo disables TLP service"           "systemctl disable --now tlp.service" "$calls"
  has   "undo says TLP stays installed"       "Installed packages were left in place: tlp" "$out"
  absent "undo retires the log"               "$W/state/changes.log"
  has   "second undo has nothing to do"       "Nothing to undo" "$(rk undo --yes)"

  fresh; mk_cpu_pstate; mk_battery Discharging 12000000
  mkdir -p "$W/etc/tlp.d"; printf 'USER_SETTING=1\n' > "$W/etc/tlp.d/20-resurrection-battery.conf"
  rk battery --yes >/dev/null
  exists "foreign file backed up"             "$W/etc/tlp.d/20-resurrection-battery.conf.pre-resurrection"
  rk undo --yes >/dev/null
  file_has "undo restores the foreign file"   "$W/etc/tlp.d/20-resurrection-battery.conf" "USER_SETTING=1"

  fresh; mk_cpu_pstate; mk_battery Discharging 12000000
  out="$(SHIM_TLP_VERSION=1.2.2 rk battery --yes)"
  has   "old TLP is refused with advice"      "older than 1.3" "$out"
  absent "old TLP: nothing written"           "$W/etc/tlp.d/20-resurrection-battery.conf"
fi

echo "== power and common (real run on fake system)"
if need_root "power/common real run"; then
  fresh; mk_cpu_pstate; mk_battery Discharging 12000000
  rk power --yes >/dev/null
  file_has "power: AC performance"            "$W/etc/tlp.d/10-resurrection.conf" "CPU_SCALING_GOVERNOR_ON_AC=performance"
  file_has "power: battery stays balanced"    "$W/etc/tlp.d/10-resurrection.conf" "CPU_SCALING_GOVERNOR_ON_BAT=powersave"
  has   "power: shared TLP setup ran"         "apt-get install -y" "$(cat "$W/shim/calls.log")"
  rk undo --yes >/dev/null
  absent "power: undo removes drop-in"        "$W/etc/tlp.d/10-resurrection.conf"

  fresh
  mkdir -p "$W/block/sda/queue"; printf '0\n' > "$W/block/sda/queue/rotational"; printf '0\n' > "$W/block/sda/removable"
  printf 'MemTotal:        3145728 kB\n' > "$W/meminfo"
  rk common --yes >/dev/null
  calls="$(cat "$W/shim/calls.log")"
  has   "common: SSD trim enabled"            "systemctl enable --now fstrim.timer" "$calls"
  has   "common: zram installed"              "zram-tools" "$calls"
  has   "common: zram enabled"                "systemctl enable --now zramswap.service" "$calls"
  file_has "common: log limit written"        "$W/etc/systemd/journald.conf.d/10-resurrection.conf" "SystemMaxUse=200M"
  rk undo --yes >/dev/null
  absent "common: undo removes log limit"     "$W/etc/systemd/journald.conf.d/10-resurrection.conf"
  has   "common: undo disables trim timer"    "systemctl disable --now fstrim.timer" "$(cat "$W/shim/calls.log")"
fi

# ============================================================================
echo "== safety rules"
if need_root "undo path checks"; then
  fresh
  printf 'keep\n' > "$W/victim.txt"; mkdir -p "$W/etc/tlp.d"
  cat > "$W/state/changes.log" <<EOF
CREATED $W/victim.txt
CREATED $W/etc/../victim.txt
CREATED $W/etc/tlp.d/ours.conf
MASKED evil; reboot
HELD bad pkg; rm -rf /
ENABLED ok.service
WEIRD something
EOF
  printf 'x\n' > "$W/etc/tlp.d/ours.conf"
  out="$(rk undo --yes)"
  exists "file outside /etc is not deleted"   "$W/victim.txt"
  absent "file under /etc is deleted"         "$W/etc/tlp.d/ours.conf"
  has   "odd path refused"                    "Refusing odd path" "$out"
  has   "odd unit name refused"               "Refusing odd unit name" "$out"
  has   "odd package name refused"            "Refusing odd package name" "$out"
  has   "unknown entry ignored"               "Unknown log entry ignored" "$out"
  hasnt "evil unit never reached systemctl"   "evil" "$(cat "$W/shim/calls.log")"
fi
fresh; mk_cpu_pstate; mk_battery Discharging 12000000
if [[ $EUID -ne 0 ]]; then
  has "real run without root is refused"      "needs administrator rights" "$(rk battery --yes)"
else
  SKIP=$(( SKIP + 1 )); printf '  skip  %s (you are root)\n' "real run without root is refused"
fi
bash "$SCRIPT" apply --dry-run >/dev/null 2>&1 && pass "apply --dry-run runs cleanly" || fail "apply --dry-run failed"

# ============================================================================
echo
printf 'passed: %d   failed: %d   skipped: %d\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL -eq 0 ]]
