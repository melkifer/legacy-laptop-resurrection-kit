#!/usr/bin/env bash
#
# resurrect.sh — Legacy Laptop Resurrection Kit
#
# One script that automates the three modules of the guide (docs/guide.md):
#   Module 1  power    TLP + sane CPU governor settings (+ dead-battery safety)
#   Module 2  gpu      Legacy NVIDIA diagnosis (advice only, never auto-installs)
#   Module 3  shield   Hold the kernel and GPU driver so updates can't break them
#
# Design rules (read these before contributing):
#   1. Look before touching: `check` never changes anything.
#   2. Preview before changing: every command supports --dry-run.
#   3. Ask before changing: each step asks for a yes unless you pass --yes.
#   4. Everything we change is written to a log, so `undo` can reverse it.
#   5. Be honest: a machine is only called "tested" if a profile file says so.
#
# License: MIT (suggested). See the repository LICENSE file.

set -Eeuo pipefail

readonly VERSION="0.3.0"
readonly STATE_DIR="${RK_STATE_DIR:-/var/lib/resurrection-kit}"
readonly STATE_FILE="${STATE_DIR}/changes.log"
readonly ETC_ROOT="${RK_ETC_ROOT:-/etc}"   # only changed by the test suite
readonly TLP_DIR="${ETC_ROOT}/tlp.d"
readonly TLP_DROPIN="${TLP_DIR}/10-resurrection.conf"
readonly TLP_BATTERY_DROPIN="${TLP_DIR}/20-resurrection-battery.conf"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
# The two overrides below exist so the script can be tested without real hardware.
readonly PROFILE_DIR="${RK_PROFILE_DIR:-${SCRIPT_DIR}/../profiles}"
readonly DMI_DIR="${RK_DMI_DIR:-/sys/class/dmi/id}"

DRY_RUN=0
ASSUME_YES=0
AGGRESSIVE=0
MEASURE_SECS=30
STRESS_SECS=60
CMD=""
PM="unknown"
DISTRO_NAME="unknown"
MATCHED_PROFILE=""

# ----------------------------------------------------------------------------
# Output helpers
# ----------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_B=$'\033[1m'; C_G=$'\033[32m'; C_Y=$'\033[33m'; C_R=$'\033[31m'; C_0=$'\033[0m'
else
  C_B=""; C_G=""; C_Y=""; C_R=""; C_0=""
fi

info() { printf '%s\n' "$*"; }
ok()   { printf '%s[ok]%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
die()  { printf '%s[error]%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
step() { printf '\n%s== %s ==%s\n' "$C_B" "$*" "$C_0"; }
why()  { printf '    why: %s\n' "$*"; }
kv()   { printf '  %-22s %s\n' "$1" "$2"; }

trap 'warn "Stopped unexpectedly near line ${LINENO}. Run \"$0 undo --dry-run\" to see what was recorded so far."' ERR

# ----------------------------------------------------------------------------
# Small utilities
# ----------------------------------------------------------------------------

# Read a file if it exists; print nothing otherwise (never fails).
rd() {
  if [[ -r "$1" ]]; then
    cat -- "$1" 2>/dev/null || true
  fi
  return 0
}

# Run a command, or only print it in --dry-run mode.
run() {
  if (( DRY_RUN )); then
    printf '    [dry-run] %s\n' "$*"
    return 0
  fi
  printf '    $ %s\n' "$*"
  "$@"
}

# Like run, but a failure is only a warning (used by undo so one failure
# doesn't stop the remaining steps).
try() {
  run "$@" || warn "Step failed (continuing): $*"
  return 0
}

confirm() {
  local prompt="$1" reply
  if (( ASSUME_YES || DRY_RUN )); then
    return 0
  fi
  if ! (exec </dev/tty) 2>/dev/null; then
    die "No terminal available to ask: \"${prompt}\". Re-run with --yes if you are sure."
  fi
  read -r -p "${prompt} [y/N] " reply </dev/tty
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# In a dry run, finish with a clear message so nobody thinks something was changed.
# Returns 0 (true) when it was a dry run, so callers can stop there.
finish_dry_run() {
  if (( DRY_RUN )); then
    step "Dry run finished: NOTHING was changed"
    if [[ "${2:-}" == "plain" ]]; then
      info "  To run it for real:  $0 $1"
    else
      info "  To apply this for real, run:  sudo $0 $1"
    fi
    return 0
  fi
  return 1
}

require_root() {
  if (( DRY_RUN )); then
    return 0
  fi
  if [[ $EUID -ne 0 ]]; then
    die "This step changes your system, so it needs administrator rights. Run:  sudo $0 ${CMD}   (add --dry-run to preview without changing anything)"
  fi
  return 0
}

# Remember a change so `undo` can reverse it. Does nothing in --dry-run.
record() {
  if (( DRY_RUN )); then
    return 0
  fi
  mkdir -p "$STATE_DIR"
  printf '%s\n' "$*" >> "$STATE_FILE"
}

already_recorded() {
  [[ -f "$STATE_FILE" ]] && grep -qxF -- "$*" "$STATE_FILE"
}

# Strip anything unusual from text that came from a profile file before showing it.
clean_text() {
  printf '%s' "${1//[^A-Za-z0-9 ._()+,-]/}"
}

version_ge() { # version_ge 1.5.0 1.3  → true when $1 >= $2
  printf '%s\n%s\n' "$2" "$1" | sort -V -C
}

# ----------------------------------------------------------------------------
# System detection
# ----------------------------------------------------------------------------
detect_distro() {
  # We READ /etc/os-release instead of sourcing it: sourcing would run it as code
  # and its VERSION=... line would clash with this script's own variables.
  local line
  DISTRO_NAME="unknown"
  if [[ -r /etc/os-release ]]; then
    while IFS= read -r line; do
      if [[ "$line" == PRETTY_NAME=* ]]; then
        line="${line#PRETTY_NAME=}"
        line="${line#\"}"
        line="${line%\"}"
        DISTRO_NAME="$line"
        break
      fi
    done < /etc/os-release
  fi
  return 0
}

detect_pm() {
  if command -v apt-get >/dev/null 2>&1; then PM="apt"
  elif command -v dnf >/dev/null 2>&1; then PM="dnf"
  elif command -v pacman >/dev/null 2>&1; then PM="pacman"
  else PM="unknown"
  fi
  return 0
}

pkg_installed() {
  local s
  case "$PM" in
    apt)
      s="$(dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null || true)"
      [[ "$s" == ii* ]] ;;
    dnf)    rpm -q "$1" >/dev/null 2>&1 ;;
    pacman) pacman -Qi "$1" >/dev/null 2>&1 ;;
    *)      return 1 ;;
  esac
}

pm_install() {
  case "$PM" in
    apt)
      run apt-get update
      run env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
    dnf)    run dnf install -y "$@" ;;
    pacman) run pacman -S --needed --noconfirm "$@" ;;
    *)      die "Unsupported package manager. Please follow the manual steps in docs/guide.md." ;;
  esac
}

dmi() { rd "${DMI_DIR}/$1" | tr -d '\n'; }

cpu_model()  { awk -F': *' '/^model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null || true; }
cpu_vendor() { awk -F': *' '/^vendor_id/ {print $2; exit}' /proc/cpuinfo 2>/dev/null || true; }

CPUFREQ="${RK_CPUFREQ:-/sys/devices/system/cpu/cpu0/cpufreq}"
POWER_SUPPLY="${RK_POWER_SUPPLY:-/sys/class/power_supply}"
scaling_driver()      { rd "${CPUFREQ}/scaling_driver" | tr -d '\n'; }
available_governors() { rd "${CPUFREQ}/scaling_available_governors" | tr -d '\n'; }

# Print the first governor from the argument list that this CPU supports.
pick_governor() {
  local avail g
  avail=" $(available_governors) "
  for g in "$@"; do
    if [[ "$avail" == *" ${g} "* ]]; then
      printf '%s' "$g"
      return 0
    fi
  done
  return 1
}

# A battery counts as present if the kernel lists one and the bay isn't empty.
has_battery() {
  local t d
  for t in "${POWER_SUPPLY}"/*/type; do
    [[ -r "$t" ]] || continue
    if [[ "$(<"$t")" == "Battery" ]]; then
      d="$(dirname "$t")"
      if [[ "$(rd "${d}/present" | tr -d '\n')" != "0" ]]; then
        return 0
      fi
    fi
  done
  return 1
}

ac_online() {
  local t d
  for t in "${POWER_SUPPLY}"/*/type; do
    [[ -r "$t" ]] || continue
    if [[ "$(<"$t")" == "Mains" ]]; then
      d="$(dirname "$t")"
      rd "${d}/online" | tr -d '\n'
      return 0
    fi
  done
  return 1
}

# Print "NN" = battery health in percent (full capacity vs. design capacity).
battery_health() {
  local t d full design
  for t in "${POWER_SUPPLY}"/*/type; do
    [[ -r "$t" ]] || continue
    [[ "$(<"$t")" == "Battery" ]] || continue
    d="$(dirname "$t")"
    full="$(rd "${d}/energy_full" | tr -d '\n')"
    design="$(rd "${d}/energy_full_design" | tr -d '\n')"
    if [[ -z "$full" || -z "$design" ]]; then
      full="$(rd "${d}/charge_full" | tr -d '\n')"
      design="$(rd "${d}/charge_full_design" | tr -d '\n')"
    fi
    if [[ "$full" =~ ^[0-9]+$ && "$design" =~ ^[0-9]+$ && "$design" -gt 0 ]]; then
      printf '%d' $(( full * 100 / design ))
      return 0
    fi
  done
  return 1
}

THERMAL_DIR="${RK_THERMAL_DIR:-/sys/class/thermal}"
PLATFORM_PROFILE_CHOICES="${RK_PLATFORM_PROFILE_CHOICES:-/sys/firmware/acpi/platform_profile_choices}"

# Highest temperature the kernel reports, in whole degrees C (prints nothing if unknown).
max_temp_c() {
  local f t max=-1
  for f in "${THERMAL_DIR}"/thermal_zone*/temp; do
    [[ -r "$f" ]] || continue
    t="$(<"$f")"
    if [[ "$t" =~ ^[0-9]+$ ]] && (( t / 1000 > max )); then
      max=$(( t / 1000 ))
    fi
  done
  if (( max >= 0 )); then
    printf '%d' "$max"
  fi
  return 0
}

# Does this laptop's firmware offer the given platform profile (e.g. "performance")?
platform_profile_supports() {
  local choices
  choices=" $(rd "$PLATFORM_PROFILE_CHOICES" | tr -d '\n') "
  [[ "$choices" == *" $1 "* ]]
}

# ----------------------------------------------------------------------------
# GPU detection
# ----------------------------------------------------------------------------
gpu_lines() {
  local src=""
  if [[ -n "${RK_LSPCI_FILE:-}" ]]; then
    src="$(cat -- "$RK_LSPCI_FILE")"
  elif command -v lspci >/dev/null 2>&1; then
    src="$(lspci -nn 2>/dev/null || true)"
  fi
  grep -iE 'vga|3d controller|display controller' <<<"$src" || true
}

# From an lspci line, print the chip codename (e.g. GK107M).
nvidia_codename() {
  local re='NVIDIA Corporation ([A-Z]{1,2}[0-9]{2,3}[A-Z]*)'
  if [[ "$1" =~ $re ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  fi
  return 0
}

# Print "family|branch|kind" for a codename. This is a hint, not a promise:
# always confirm on NVIDIA's own "Legacy GPU" page (see docs/guide.md §3.3).
nvidia_family() {
  case "$1" in
    GK1*)                     printf 'Kepler|470.xx|legacy' ;;
    GF1*)                     printf 'Fermi|390.xx|legacy' ;;
    GM*|GP*|GV*)              printf 'Maxwell/Pascal/Volta|580.xx|legacy' ;;
    GT2*|G[0-9]*)             printf 'Tesla|340.xx|legacy' ;;
    TU*|GA*|AD*|GB*)          printf 'Turing or newer|current|current' ;;
    *)                        printf 'unknown||unknown' ;;
  esac
}

# ----------------------------------------------------------------------------
# Tested-laptop profiles
#
# A profile is a small text file in profiles/*.conf. It is DATA, never code:
# we parse it line by line and accept only known keys and a strict whitelist of
# TLP settings, because TLP reads its config files as shell scripts.
# ----------------------------------------------------------------------------
reset_profile() {
  P_NAME=""; P_STATUS=""; P_VENDOR=""; P_PRODUCT=""; P_TESTED_ON=""; P_NOTES=""
  P_TLP=()
}

valid_tlp_setting() {
  [[ "$1" =~ ^(CPU_|PLATFORM_PROFILE_|PCIE_ASPM_|RUNTIME_PM_|WIFI_PWR_|SATA_LINKPWR_|USB_AUTOSUSPEND)[A-Z0-9_]*=[A-Za-z0-9_.:+-]*$ ]]
}

parse_profile() {
  local file="$1" line key val
  local re='^([A-Z_]+)="([^"]*)"$'
  reset_profile
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ -z "$line" || "$line" == \#* ]]; then
      continue
    fi
    if [[ ! "$line" =~ $re ]]; then
      warn "Ignoring malformed line in ${file##*/}: ${line}"
      continue
    fi
    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"
    case "$key" in
      NAME)          P_NAME="$(clean_text "$val")" ;;
      STATUS)        P_STATUS="$(clean_text "$val")" ;;
      MATCH_VENDOR)  P_VENDOR="$val" ;;
      MATCH_PRODUCT) P_PRODUCT="$val" ;;
      TESTED_ON)     P_TESTED_ON="$(clean_text "$val")" ;;
      NOTES)         P_NOTES="$(clean_text "$val")" ;;
      TLP)
        if valid_tlp_setting "$val"; then
          P_TLP+=("$val")
        else
          warn "Rejected unsafe or unsupported TLP setting in ${file##*/}: ${val}"
        fi ;;
      *) warn "Unknown key '${key}' in ${file##*/} (ignored)" ;;
    esac
  done < "$file"
  return 0
}

# Look for a profile whose vendor/product text appears in this machine's DMI info.
find_profile() {
  local f vendor products
  MATCHED_PROFILE=""
  reset_profile
  vendor="$(dmi sys_vendor)"
  products="$(dmi product_name) $(dmi product_version) $(dmi board_name)"
  if [[ ! -d "$PROFILE_DIR" ]]; then
    return 0
  fi
  for f in "$PROFILE_DIR"/*.conf; do
    [[ -e "$f" ]] || continue
    parse_profile "$f"
    if [[ -z "$P_VENDOR" || -z "$P_PRODUCT" ]]; then
      continue
    fi
    if grep -qiF -- "$P_VENDOR" <<<"$vendor" && grep -qiF -- "$P_PRODUCT" <<<"$products"; then
      MATCHED_PROFILE="$f"
      return 0
    fi
  done
  reset_profile
  return 0
}

describe_profile() {
  local status="${P_STATUS:-unknown}"
  case "$status" in
    maintainer-tested|community-tested) ;;
    *) status="${status} (NOT confirmed by anyone yet)" ;;
  esac
  kv "Profile" "${P_NAME:-unnamed}"
  kv "Test status" "$status"
  if [[ -n "$P_TESTED_ON" ]]; then kv "Tested on" "$P_TESTED_ON"; fi
  if [[ -n "$P_NOTES" ]]; then kv "Notes" "$P_NOTES"; fi
  return 0
}

# ----------------------------------------------------------------------------
# Module 1: power
# ----------------------------------------------------------------------------
build_tlp_config() {
  local drv gov_ac="" gov_bat="" battery="yes" boost_bat=0
  drv="$(scaling_driver)"
  if ! has_battery; then
    battery="no"
    boost_bat=1
  fi

  printf '# Managed by the Legacy Laptop Resurrection Kit v%s\n' "$VERSION"
  printf '# Undo everything with:  sudo resurrect.sh undo\n'
  printf '# Mode: MAXIMUM PERFORMANCE on AC power, balanced on battery.\n'
  printf '# Detected CPU scaling driver: %s\n' "${drv:-none}"
  printf '# Battery present: %s\n' "$battery"
  if [[ "$battery" == "no" ]]; then
    printf '# No battery: battery-mode values are made equal to AC values, so a wrongly\n'
    printf '# detected AC state can never throttle the CPU.\n'
  fi
  printf '# Want it cooler or quieter? Change "performance" below to "powersave" (or\n'
  printf '# delete this file) and run: sudo tlp start\n'
  printf '\n'

  case "$drv" in
    intel_pstate|amd-pstate-epp)
      # These drivers only offer performance/powersave.
      #   AC:      "performance" = highest speed, hint the CPU to favour speed.
      #   Battery: "powersave" still scales up when needed; the hint favours efficiency.
      printf 'CPU_SCALING_GOVERNOR_ON_AC=performance\n'
      printf 'CPU_ENERGY_PERF_POLICY_ON_AC=performance\n'
      if [[ "$battery" == "yes" ]]; then
        printf 'CPU_SCALING_GOVERNOR_ON_BAT=powersave\n'
        printf 'CPU_ENERGY_PERF_POLICY_ON_BAT=balance_power\n'
      else
        printf 'CPU_SCALING_GOVERNOR_ON_BAT=performance\n'
        printf 'CPU_ENERGY_PERF_POLICY_ON_BAT=performance\n'
      fi
      ;;
    "")
      printf '# No CPU frequency control found (virtual machine?). CPU settings skipped.\n'
      ;;
    *)
      # Older drivers (acpi-cpufreq etc.). On battery we avoid "powersave": with
      # these drivers it would pin the CPU to its LOWEST speed.
      gov_ac="$(pick_governor performance schedutil ondemand)" || gov_ac=""
      gov_bat="$(pick_governor conservative schedutil ondemand)" || gov_bat=""
      if [[ "$battery" == "no" ]]; then gov_bat="$gov_ac"; fi
      if [[ -n "$gov_ac" ]];  then printf 'CPU_SCALING_GOVERNOR_ON_AC=%s\n'  "$gov_ac";  fi
      if [[ -n "$gov_bat" ]]; then printf 'CPU_SCALING_GOVERNOR_ON_BAT=%s\n' "$gov_bat"; fi
      ;;
  esac

  if [[ -n "$drv" ]]; then
    printf 'CPU_BOOST_ON_AC=1\n'
    printf 'CPU_BOOST_ON_BAT=%s\n' "$boost_bat"
  fi

  # Many newer laptops also have a firmware "platform profile" (fan curve and power
  # limits). Only written when this laptop actually offers the profile.
  if platform_profile_supports performance; then
    printf 'PLATFORM_PROFILE_ON_AC=performance\n'
    if [[ "$battery" == "no" ]]; then
      printf 'PLATFORM_PROFILE_ON_BAT=performance\n'
    elif platform_profile_supports balanced; then
      printf 'PLATFORM_PROFILE_ON_BAT=balanced\n'
    fi
  fi

  if [[ -n "$MATCHED_PROFILE" && ${#P_TLP[@]} -gt 0 ]]; then
    local s
    printf '\n# --- Profile: %s (status: %s) ---\n' "${P_NAME:-unnamed}" "${P_STATUS:-unknown}"
    for s in "${P_TLP[@]}"; do
      # Without a battery, battery-only settings would undo the safety rule above.
      if [[ "$battery" == "no" && "${s%%=*}" == *_ON_BAT* ]]; then
        printf '# skipped (no battery installed): %s\n' "$s"
      else
        printf '%s\n' "$s"
      fi
    done
  fi
  return 0
}

# Install TLP (plus any extra packages given as arguments), check that its version
# supports drop-in config files, and move conflicting power managers out of its way.
prepare_tlp() {
  local pkgs=(tlp "$@") to_install=() p
  for p in "${pkgs[@]}"; do
    if ! pkg_installed "$p"; then to_install+=("$p"); fi
  done
  if [[ ${#to_install[@]} -gt 0 ]]; then
    pm_install "${to_install[@]}"
    for p in "${to_install[@]}"; do record "INSTALLED ${p}"; done
  else
    ok "TLP is already installed."
  fi

  # TLP must support /etc/tlp.d (TLP 1.3+)
  if (( ! DRY_RUN )); then
    local out ver=""
    out="$(tlp --version 2>/dev/null || true)"
    local vre='([0-9]+\.[0-9]+(\.[0-9]+)?)'
    if [[ "$out" =~ $vre ]]; then ver="${BASH_REMATCH[1]}"; fi
    if [[ -z "$ver" ]] || ! version_ge "$ver" "1.3"; then
      die "Installed TLP version '${ver:-unknown}' is older than 1.3 and does not support /etc/tlp.d. Please follow the manual steps in docs/guide.md §2.3."
    fi
    ok "TLP ${ver} supports drop-in config files."
  fi

  # Two power managers fight each other, so move the usual one aside.
  if command -v systemctl >/dev/null 2>&1 && systemctl cat power-profiles-daemon.service >/dev/null 2>&1; then
    local ppd_state
    ppd_state="$(systemctl is-enabled power-profiles-daemon.service 2>/dev/null || true)"
    if [[ "$ppd_state" != "masked" ]]; then
      why "power-profiles-daemon and TLP both manage CPU power; running both causes confusing results."
      run systemctl mask --now power-profiles-daemon.service
      record "MASKED power-profiles-daemon.service"
      warn "The desktop 'Power mode' switcher may disappear. 'undo' brings it back."
    fi
  fi
  if command -v systemctl >/dev/null 2>&1 && [[ "$(systemctl is-active auto-cpufreq.service 2>/dev/null || true)" == "active" ]]; then
    warn "auto-cpufreq is running and conflicts with TLP. Please disable it yourself: sudo systemctl disable --now auto-cpufreq"
  fi
  return 0
}

cmd_power() {
  detect_distro; detect_pm
  step "Module 1: Power & thermal (TLP)"
  info "This step will:"
  info "  1. install TLP (an automatic power manager)$( [[ "$(cpu_vendor)" == "GenuineIntel" && "$PM" != "pacman" ]] && printf ' and thermald (Intel heat control)' )"
  info "  2. switch off power-profiles-daemon if present (two power managers fight each other)"
  info "  3. write ${TLP_DROPIN} with settings chosen for THIS machine:"
  info "     maximum performance on AC power, balanced (cooler, longer battery) on battery"
  info "  Nothing is touched until you confirm. Undo later with: sudo $0 undo"

  local temp
  info ""
  warn "Maximum performance means more heat and fan noise. The CPU still protects itself by slowing down when too hot, but laptops with dried-out thermal paste or dusty fans will run hot. Cleaning the fan first helps a lot (guide section 2.4)."
  temp="$(max_temp_c)"
  if [[ -n "$temp" ]]; then
    info "    Current temperature: ${temp} C"
    if (( temp >= 70 )); then
      warn "That is already high for a mostly idle machine. Clean the fan / renew the paste before relying on performance mode."
    fi
  fi

  find_profile
  if [[ -n "$MATCHED_PROFILE" ]]; then
    info ""
    info "A profile matches this laptop:"
    describe_profile
  else
    info ""
    warn "No tested profile matches this laptop ($(dmi sys_vendor) $(dmi product_name)). Using generic settings."
    info "    These are conservative, but they have not been verified on your exact model."
  fi

  local cfg
  cfg="$(build_tlp_config)"
  info ""
  info "Settings that will be written:"
  sed 's/^/    | /' <<<"$cfg"
  info ""

  require_root
  if ! confirm "Apply these changes?"; then
    info "Skipped. Nothing was changed."
    return 0
  fi

  # 1-3. Install TLP, check its version, get conflicting power managers out of the way
  if [[ "$(cpu_vendor)" == "GenuineIntel" && "$PM" != "pacman" ]]; then
    prepare_tlp thermald
  else
    prepare_tlp
  fi

  # 4. Write the config (back up anything that was there and is not ours)
  step "Writing ${TLP_DROPIN}"
  if (( ! DRY_RUN )) && [[ -e "$TLP_DROPIN" ]] && ! grep -q "Legacy Laptop Resurrection Kit" "$TLP_DROPIN"; then
    run cp -a -- "$TLP_DROPIN" "${TLP_DROPIN}.pre-resurrection"
    record "BACKUP ${TLP_DROPIN}"
  fi
  if ! already_recorded "CREATED ${TLP_DROPIN}"; then
    record "CREATED ${TLP_DROPIN}"
  fi
  if (( DRY_RUN )); then
    info "    [dry-run] would write ${TLP_DROPIN}"
  else
    mkdir -p "$TLP_DIR"
    printf '%s\n' "$cfg" > "$TLP_DROPIN"
    chmod 644 "$TLP_DROPIN"
    ok "Wrote ${TLP_DROPIN}"
  fi

  # 5. Start services
  if command -v systemctl >/dev/null 2>&1; then
    local tlp_state
    tlp_state="$(systemctl is-enabled tlp.service 2>/dev/null || true)"
    if [[ "$tlp_state" != "enabled" ]]; then
      run systemctl enable --now tlp.service
      record "ENABLED tlp.service"
    fi
    if pkg_installed thermald || (( DRY_RUN )); then
      if [[ "$(cpu_vendor)" == "GenuineIntel" && "$PM" != "pacman" ]]; then
        local th_state
        th_state="$(systemctl is-enabled thermald.service 2>/dev/null || true)"
        if [[ "$th_state" != "enabled" ]]; then
          run systemctl enable --now thermald.service
          record "ENABLED thermald.service"
        fi
      fi
    fi
  fi
  run tlp start

  if finish_dry_run power; then return 0; fi
  step "Done. How to check it worked"
  info "  sudo tlp-stat -s     # is TLP active?"
  info "  sudo tlp-stat -p     # the CPU settings TLP applied"
  info "  watch -n1 \"grep MHz /proc/cpuinfo\"   # live CPU speed (Ctrl+C to stop)"
  if ! has_battery; then
    info ""
    info "No battery detected. If the CPU is still stuck at a low speed under load, the cause is"
    info "usually firmware throttling, not software. See docs/guide.md §2.5 (Problem B)."
  fi
  return 0
}

# ----------------------------------------------------------------------------
# Common optimizations: safe on every laptop, independent of GPU and kernel
# ----------------------------------------------------------------------------
BLOCK_DIR="${RK_BLOCK_DIR:-/sys/block}"
MEMINFO="${RK_MEMINFO:-/proc/meminfo}"
readonly JOURNALD_DROPIN="${ETC_ROOT}/systemd/journald.conf.d/10-resurrection.conf"

ram_mb() {
  local kb
  kb="$(awk '/^MemTotal:/ {print $2; exit}' "$MEMINFO" 2>/dev/null || true)"
  if [[ "$kb" =~ ^[0-9]+$ ]]; then
    printf '%d' $(( kb / 1024 ))
  fi
  return 0
}

# True if at least one internal (non-removable) disk is an SSD.
has_ssd() {
  local d name
  for d in "$BLOCK_DIR"/*; do
    [[ -d "$d" ]] || continue
    name="${d##*/}"
    case "$name" in
      loop*|ram*|zram*|sr*|dm-*|md*|fd*) continue ;;
    esac
    if [[ "$(rd "${d}/removable" | tr -d '\n')" == "1" ]]; then
      continue
    fi
    if [[ "$(rd "${d}/queue/rotational" | tr -d '\n')" == "0" ]]; then
      return 0
    fi
  done
  return 1
}

# Write a file this script manages: back up a foreign file, record it for undo.
write_managed_file() {
  local path="$1" content="$2"
  if (( DRY_RUN )); then
    info "    [dry-run] would write ${path}"
    return 0
  fi
  if [[ -e "$path" ]] && ! grep -q "Legacy Laptop Resurrection Kit" "$path"; then
    cp -a -- "$path" "${path}.pre-resurrection"
    record "BACKUP ${path}"
  fi
  if ! already_recorded "CREATED ${path}"; then
    record "CREATED ${path}"
  fi
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "$content" > "$path"
  chmod 644 "$path"
  ok "Wrote ${path}"
}

unit_state() { # prints enabled/disabled/... or nothing if the unit does not exist
  if command -v systemctl >/dev/null 2>&1 && systemctl cat "$1" >/dev/null 2>&1; then
    systemctl is-enabled "$1" 2>/dev/null || printf 'disabled'
  fi
  return 0
}

cmd_common() {
  detect_distro; detect_pm
  step "Common optimizations (safe on every laptop)"
  why "These help almost any old laptop and don't depend on your GPU or kernel."

  local ram trim_state do_trim=0 do_zram=0 do_journal=0
  ram="$(ram_mb)"

  info ""
  info "What I found, and what I would do:"

  # 1. SSD trim
  if has_ssd; then
    trim_state="$(unit_state fstrim.timer)"
    if [[ -z "$trim_state" ]]; then
      info "  - SSD found, but no fstrim.timer on this system: skipping."
    elif [[ "$trim_state" == "enabled" ]]; then
      info "  - SSD found, weekly TRIM already enabled: nothing to do."
    else
      do_trim=1
      info "  - SSD found: enable the weekly TRIM timer (keeps the SSD fast as it ages)."
    fi
  else
    info "  - No SSD detected: TRIM not needed."
  fi

  # 2. zram (compressed RAM swap) for small-memory machines
  if [[ -z "$ram" ]]; then
    info "  - Could not read the amount of RAM: skipping zram."
  elif (( ram > 4096 )); then
    info "  - ${ram} MB RAM: enough, zram not needed."
  elif [[ -e "${BLOCK_DIR}/zram0" ]]; then
    info "  - ${ram} MB RAM, zram already active: nothing to do."
  elif [[ "$PM" != "apt" ]]; then
    info "  - ${ram} MB RAM: zram would help, but automatic setup is only implemented for apt systems."
  else
    do_zram=1
    info "  - ${ram} MB RAM: enable zram (compressed swap in RAM; fewer slowdowns when memory runs out)."
  fi

  # 3. Limit the system log size
  if command -v systemctl >/dev/null 2>&1; then
    if [[ -e "$JOURNALD_DROPIN" ]] && grep -q "Legacy Laptop Resurrection Kit" "$JOURNALD_DROPIN"; then
      info "  - Log size limit already set: nothing to do."
    else
      do_journal=1
      info "  - Limit the system log to 200 MB (old disks are often small)."
    fi
  fi

  info ""
  info "Deliberately NOT done: turning off the CPU's security protections (mitigations=off)."
  info "That gives some speed but leaves known security holes open. If you want it, do it yourself and read about the risk first."

  if (( do_trim + do_zram + do_journal == 0 )); then
    ok "Nothing to change."
    return 0
  fi
  info ""

  require_root
  if ! confirm "Apply these changes?"; then
    info "Skipped. Nothing was changed."
    return 0
  fi

  if (( do_trim )); then
    run systemctl enable --now fstrim.timer
    record "ENABLED fstrim.timer"
  fi

  if (( do_zram )); then
    if ! pkg_installed zram-tools; then
      pm_install zram-tools
      record "INSTALLED zram-tools"
    fi
    if [[ "$(unit_state zramswap.service)" != "enabled" ]]; then
      run systemctl enable --now zramswap.service
      record "ENABLED zramswap.service"
    fi
  fi

  if (( do_journal )); then
    write_managed_file "$JOURNALD_DROPIN" "# Managed by the Legacy Laptop Resurrection Kit v${VERSION}
# Undo with: sudo resurrect.sh undo
[Journal]
SystemMaxUse=200M"
    run systemctl restart systemd-journald
  fi

  if finish_dry_run common; then return 0; fi
  step "Done"
  info "  swapon --show          # shows zram if it was enabled"
  info "  journalctl --disk-usage"
  return 0
}

# ----------------------------------------------------------------------------
# Battery: helpers, and the `battery` and `measure` commands
# ----------------------------------------------------------------------------
BACKLIGHT_DIR="${RK_BACKLIGHT_DIR:-/sys/class/backlight}"
PCI_DIR="${RK_PCI_DIR:-/sys/bus/pci/devices}"
VGASWITCHEROO="${RK_VGASWITCHEROO:-/sys/kernel/debug/vgaswitcheroo/switch}"

# Directory of the first battery that is really in the laptop (prints nothing if none).
battery_dir() {
  local t d
  for t in "${POWER_SUPPLY}"/*/type; do
    [[ -r "$t" ]] || continue
    if [[ "$(<"$t")" == "Battery" ]]; then
      d="$(dirname "$t")"
      if [[ "$(rd "${d}/present" | tr -d '\n')" != "0" ]]; then
        printf '%s' "$d"
        return 0
      fi
    fi
  done
  return 0
}

# Read a number from a sysfs file. Prints it without a minus sign or leading zeros;
# prints nothing if the file is missing or does not hold a number.
num() {
  local v
  v="$(rd "$1" | tr -d '\n')"
  v="${v#-}"
  if [[ "$v" =~ ^[0-9]+$ ]]; then
    while [[ "$v" == 0?* ]]; do v="${v#0}"; done
    printf '%s' "$v"
  fi
  return 0
}

# Power the battery is delivering right now, in microwatts (nothing if it doesn't say).
battery_power_uw() {
  local d="$1" p c v
  p="$(num "${d}/power_now")"
  if [[ -n "$p" ]] && (( p > 0 )); then
    printf '%s' "$p"
    return 0
  fi
  c="$(num "${d}/current_now")"
  v="$(num "${d}/voltage_now")"
  if [[ -n "$c" && -n "$v" ]] && (( c > 0 && v > 0 )); then
    printf '%s' $(( c * v / 1000000 ))
  fi
  return 0
}

# Battery energy in microwatt-hours. $2 is "now" (what is left) or "full" (capacity).
battery_energy_uwh() {
  local d="$1" kind="$2" e c v
  e="$(num "${d}/energy_${kind}")"
  if [[ -n "$e" ]] && (( e > 0 )); then
    printf '%s' "$e"
    return 0
  fi
  c="$(num "${d}/charge_${kind}")"
  v="$(num "${d}/voltage_now")"
  if [[ -n "$c" && -n "$v" ]] && (( c > 0 && v > 0 )); then
    printf '%s' $(( c * v / 1000000 ))
  fi
  return 0
}

# Millionths to a readable number with two decimals: 14520000 -> 14.52
fmt2() {
  printf '%d.%02d' $(( $1 / 1000000 )) $(( ($1 % 1000000) / 10000 ))
}

# Screen brightness in percent (nothing if unknown). It changes the result a lot,
# so measurements are only comparable at the same brightness.
screen_brightness_pct() {
  local d b m
  for d in "${BACKLIGHT_DIR}"/*; do
    [[ -d "$d" ]] || continue
    b="$(num "${d}/brightness")"
    m="$(num "${d}/max_brightness")"
    if [[ -n "$b" && -n "$m" ]] && (( m > 0 )); then
      printf '%d' $(( b * 100 / m ))
      return 0
    fi
  done
  return 0
}

# One word: not-installed, or what systemd says about the tlp service.
tlp_state() {
  local s=""
  if ! command -v tlp >/dev/null 2>&1; then
    printf 'not-installed'
    return 0
  fi
  if command -v systemctl >/dev/null 2>&1; then
    s="$(systemctl is-active tlp.service 2>/dev/null || true)"
  fi
  printf '%s' "${s:-unknown}"
  return 0
}

# Is a discrete NVIDIA GPU awake? A sleeping one saves a lot of battery.
# This reads the kernel's own status files, which does not wake the GPU. Call it
# BEFORE anything that runs lspci: lspci can wake a sleeping GPU and spoil the answer.
report_discrete_gpu() {
  local d vendor class rs ctl igpu=0 found=0 awake=0
  for d in "${PCI_DIR}"/*; do
    [[ -d "$d" ]] || continue
    class="$(rd "${d}/class" | tr -d '\n')"
    if [[ "$class" != 0x03* ]]; then continue; fi
    vendor="$(rd "${d}/vendor" | tr -d '\n')"
    case "$vendor" in
      0x8086) igpu=1 ;;
      0x10de)
        found=1
        rs="$(rd "${d}/power/runtime_status" | tr -d '\n')"
        ctl="$(rd "${d}/power/control" | tr -d '\n')"
        kv "NVIDIA GPU ${d##*/}" "${rs:-unknown} (power control: ${ctl:-unknown})"
        if [[ "$rs" == "active" ]]; then awake=1; fi
        ;;
    esac
  done
  if (( found )) && [[ -r "$VGASWITCHEROO" ]]; then
    info "  GPU switch state:"
    sed 's/^/    /' "$VGASWITCHEROO" 2>/dev/null || true
  fi
  if (( found && igpu )); then
    if (( awake )); then
      warn "The NVIDIA GPU is awake. On a laptop that also has Intel graphics, an awake NVIDIA GPU is often one of the biggest battery drains. That is normal while a game or 3D program uses it; if nothing needs it, see docs/battery.md (section 'The discrete GPU')."
    else
      ok "The NVIDIA GPU is asleep, which is what you want on battery."
    fi
  fi
  return 0
}

# The battery-only TLP settings. Printed to stdout.
build_battery_config() {
  local drv gov_bat="" s
  drv="$(scaling_driver)"
  printf '# Managed by the Legacy Laptop Resurrection Kit v%s\n' "$VERSION"
  printf '# Battery-saving settings. They apply only while running on battery.\n'
  printf '# Undo everything with:  sudo resurrect.sh undo\n'
  printf '# Detected CPU scaling driver: %s\n' "${drv:-none}"
  if (( AGGRESSIVE )); then
    printf '# Level: aggressive (CPU speed is capped on battery)\n'
  else
    printf '# Level: balanced\n'
  fi
  printf '\n'

  case "$drv" in
    intel_pstate|amd-pstate-epp)
      printf 'CPU_SCALING_GOVERNOR_ON_BAT=powersave\n'
      if (( AGGRESSIVE )); then
        printf 'CPU_ENERGY_PERF_POLICY_ON_BAT=power\n'
        printf 'CPU_MAX_PERF_ON_BAT=60\n'
      else
        printf 'CPU_ENERGY_PERF_POLICY_ON_BAT=balance_power\n'
      fi
      ;;
    "")
      printf '# No CPU frequency control found (virtual machine?). CPU settings skipped.\n'
      ;;
    *)
      # With older drivers "powersave" pins the CPU to its LOWEST speed, so use a dynamic governor.
      gov_bat="$(pick_governor conservative schedutil ondemand)" || gov_bat=""
      if [[ -n "$gov_bat" ]]; then printf 'CPU_SCALING_GOVERNOR_ON_BAT=%s\n' "$gov_bat"; fi
      ;;
  esac

  if [[ -n "$drv" ]]; then
    printf 'CPU_BOOST_ON_BAT=0\n'
  fi

  # Newer laptops also offer a firmware "platform profile". Only used if offered.
  if (( AGGRESSIVE )) && platform_profile_supports low-power; then
    printf 'PLATFORM_PROFILE_ON_BAT=low-power\n'
  elif platform_profile_supports balanced; then
    printf 'PLATFORM_PROFILE_ON_BAT=balanced\n'
  fi

  # Settings from a matching profile, but only the battery ones: this command
  # never changes how the laptop behaves on AC power.
  if [[ -n "$MATCHED_PROFILE" && ${#P_TLP[@]} -gt 0 ]]; then
    local shown=0
    for s in "${P_TLP[@]}"; do
      if [[ "${s%%=*}" == *_ON_BAT* ]]; then
        if (( ! shown )); then
          printf '\n# --- Profile: %s (status: %s) ---\n' "${P_NAME:-unnamed}" "${P_STATUS:-unknown}"
          shown=1
        fi
        printf '%s\n' "$s"
      fi
    done
  fi
  return 0
}

cmd_battery() {
  detect_distro; detect_pm
  step "Battery optimization"
  local d status p health
  d="$(battery_dir)"
  if [[ -z "$d" ]]; then
    warn "No battery detected. This command saves power while running on battery."
    info "  Running without a battery? See docs/guide.md section 2.5, and: $0 power"
    return 0
  fi

  step "What I see"
  # Read the GPU status first on purpose (see report_discrete_gpu).
  report_discrete_gpu
  status="$(rd "${d}/status" | tr -d '\n')"
  kv "Battery" "${d##*/} (${status:-unknown})"
  if health="$(battery_health)"; then
    kv "Battery health" "${health}% of original capacity"
    if (( health < 60 )); then
      warn "This battery has lost a lot of its capacity. No setting brings that back; a new battery helps more than any tweak. If it is swollen or bulging, stop using it and remove it (guide section 1.4)."
    fi
  fi
  p="$(battery_power_uw "$d")"
  if [[ "$status" == "Discharging" && -n "$p" ]]; then
    kv "Power draw now" "$(fmt2 "$p") W"
  fi
  local drv
  drv="$(scaling_driver)"
  kv "CPU scaling driver" "${drv:-none}"
  kv "TLP" "$(tlp_state)"

  step "What I would do"
  info "  1. install TLP (an automatic power manager) if it is missing"
  info "  2. switch off power-profiles-daemon if present (two power managers fight each other)"
  info "  3. write ${TLP_BATTERY_DROPIN} with battery-only CPU settings"
  info ""
  info "  How you use the laptop on AC power does not change. TLP's own defaults already handle"
  info "  disk, Wi-Fi, USB, audio and PCIe power saving on battery; this adds the CPU part."
  info "  Nothing is touched until you confirm. Undo later with: sudo $0 undo"

  find_profile
  if [[ -n "$MATCHED_PROFILE" ]]; then
    info ""
    info "A profile matches this laptop:"
    describe_profile
  else
    info ""
    warn "No tested profile matches this laptop ($(dmi sys_vendor) $(dmi product_name)). Using generic settings."
    info "    They are conservative, but they have not been verified on your exact model."
  fi

  local cfg
  cfg="$(build_battery_config)"
  info ""
  info "Settings that will be written:"
  sed 's/^/    | /' <<<"$cfg"
  info ""

  require_root
  if ! confirm "Apply these changes?"; then
    info "Skipped. Nothing was changed."
    return 0
  fi

  prepare_tlp

  step "Writing ${TLP_BATTERY_DROPIN}"
  write_managed_file "$TLP_BATTERY_DROPIN" "$cfg"

  if command -v systemctl >/dev/null 2>&1; then
    local tlp_enabled
    tlp_enabled="$(systemctl is-enabled tlp.service 2>/dev/null || true)"
    if [[ "$tlp_enabled" != "enabled" ]]; then
      run systemctl enable --now tlp.service
      record "ENABLED tlp.service"
    fi
  fi
  run tlp start

  if finish_dry_run battery; then return 0; fi
  step "Done. How to check it worked"
  info "  sudo tlp-stat -s     # TLP should report that it is enabled"
  info "  sudo tlp-stat -p     # the CPU settings TLP applied"
  info "  $0 measure           # unplug the charger first; compare with your 'before' number"
  info ""
  info "These settings apply while the charger is unplugged; TLP switches by itself."
  info "To go back: sudo $0 undo"
  return 0
}

cmd_measure() {
  local d status secs interval elapsed=0 n=0 sum=0 p avg full hours10 health scr gov
  step "Battery measurement"
  d="$(battery_dir)"
  if [[ -z "$d" ]]; then
    warn "No battery detected, so there is nothing to measure."
    return 0
  fi
  status="$(rd "${d}/status" | tr -d '\n')"
  kv "Battery" "${d##*/}"
  kv "Status" "${status:-unknown}"
  if [[ "$status" != "Discharging" ]]; then
    warn "The battery has to be discharging to measure real consumption. Unplug the charger, wait about a minute, then run this again."
    return 0
  fi

  secs="$MEASURE_SECS"
  interval="${RK_MEASURE_INTERVAL:-2}"
  info ""
  info "Measuring for ${secs} seconds. Please leave the laptop alone. Use the same screen"
  info "brightness and the same open programs as in your other measurement, or the numbers"
  info "can't be compared."

  while (( elapsed < secs )); do
    status="$(rd "${d}/status" | tr -d '\n')"
    if [[ "$status" != "Discharging" ]]; then
      warn "The charger was plugged in during the measurement. Please start again."
      return 0
    fi
    p="$(battery_power_uw "$d")"
    if [[ -n "$p" ]]; then
      sum=$(( sum + p ))
      n=$(( n + 1 ))
    fi
    sleep "$interval"
    elapsed=$(( elapsed + interval ))
  done

  if (( n == 0 )); then
    warn "This battery does not report its power draw, so it can't be measured here."
    return 0
  fi
  avg=$(( sum / n ))

  info ""
  kv "Average power draw" "$(fmt2 "$avg") W  (${n} readings)"
  full="$(battery_energy_uwh "$d" full)"
  if [[ -n "$full" ]] && (( avg > 0 )); then
    hours10=$(( full * 10 / avg ))
    kv "Full-charge capacity" "$(fmt2 "$full") Wh"
    kv "Rough runtime" "about $(( hours10 / 10 )).$(( hours10 % 10 )) hours from full at this draw"
  fi
  if health="$(battery_health)"; then
    kv "Battery health" "${health}% of original capacity"
  fi
  scr="$(screen_brightness_pct)"
  gov="$(rd "${CPUFREQ}/scaling_governor" | tr -d '\n')"
  info ""
  info "Copy this line so you can compare before and after:"
  printf '  RESULT %s  %s W  screen=%s%%  governor=%s  tlp=%s\n' \
    "$(date '+%Y-%m-%d %H:%M')" "$(fmt2 "$avg")" "${scr:-?}" "${gov:-?}" "$(tlp_state)"
  return 0
}

# ----------------------------------------------------------------------------
# stress: prove the laptop stays awake and cool under full load
# ----------------------------------------------------------------------------
CPU_DIR="${RK_CPU_DIR:-/sys/devices/system/cpu}"

# Clock reading in whole seconds. RK_STRESS_JUMP (test only) pretends the clock jumped
# forward, which is exactly what a laptop that slept looks like to this script.
STRESS_SKEW=0
stress_now() {
  printf '%d' $(( $(date +%s) + STRESS_SKEW ))
}

# Sum of the kernel's "this CPU core was slowed down because it got too hot" counters.
throttle_total() {
  local f v sum=0
  for f in "${CPU_DIR}"/cpu*/thermal_throttle/core_throttle_count; do
    [[ -r "$f" ]] || continue
    v="$(<"$f")"
    [[ "$v" =~ ^[0-9]+$ ]] && sum=$(( sum + v ))
  done
  printf '%d' "$sum"
}

STRESS_PIDS=()
stress_stop_workers() {
  local pid
  for pid in "${STRESS_PIDS[@]:-}"; do
    [[ -n "$pid" ]] || continue
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  STRESS_PIDS=()
}

cmd_stress() {
  step "Stress test: full CPU load, watching for sleep, shutdown and overheating"
  why "If the laptop wrongly goes to sleep or overheats under load, this shows it. It changes NOTHING on your system."

  local secs="$STRESS_SECS" workers interval max_temp
  workers="${RK_STRESS_WORKERS:-$(nproc 2>/dev/null || echo 1)}"
  [[ "$workers" =~ ^[0-9]+$ ]] && (( workers >= 1 && workers <= 256 )) || workers=1
  interval="${RK_STRESS_INTERVAL:-1}"
  [[ "$interval" =~ ^[0-9]+(\.[0-9]+)?$ ]] || interval=1
  max_temp="${RK_STRESS_MAX_TEMP:-95}"
  [[ "$max_temp" =~ ^[0-9]{2,3}$ ]] || max_temp=95

  local ac sleep_state
  ac="$(ac_online || true)"
  kv "Power source" "$([[ "$ac" == "1" ]] && echo "charger (AC)" || echo "battery or unknown")"
  kv "Load" "${workers} busy worker(s) for ${secs} seconds"
  kv "Abort above" "${max_temp} C"

  if command -v systemctl >/dev/null 2>&1; then
    sleep_state="$(systemctl is-enabled sleep.target 2>/dev/null || true)"
    if [[ "$sleep_state" == "masked" ]]; then
      warn "sleep.target is masked, so this laptop can NOT go to sleep at all."
      warn "A pass would prove nothing about the sleep problem. Unmask it first (sudo systemctl unmask sleep.target suspend.target) and test again."
    fi
  fi

  if (( DRY_RUN )); then
    info ""
    info "    [dry-run] would start ${workers} CPU-burning worker(s) for ${secs} s and watch the clock and temperature."
    finish_dry_run stress plain
    return 0
  fi

  info ""
  info "Starting. The fan will get loud. Do not touch the laptop. Press Ctrl+C to stop early."

  local t0 now last end tick_gap peak=0 temp slept=0 hot=0 i start_throttle end_throttle interrupted=0
  start_throttle="$(throttle_total)"
  trap 'interrupted=1' INT TERM
  for (( i = 0; i < workers; i++ )); do
    ( while :; do :; done ) &
    STRESS_PIDS+=("$!")
  done

  STRESS_SKEW=0
  t0="$(stress_now)"; last="$t0"; end=$(( t0 + secs ))
  local tick=0
  while :; do
    sleep "$interval" || true
    tick=$(( tick + 1 ))
    if [[ -n "${RK_STRESS_JUMP:-}" && "${RK_STRESS_JUMP}" =~ ^[0-9]{1,5}$ && $tick -eq 2 ]]; then
      STRESS_SKEW=$(( STRESS_SKEW + RK_STRESS_JUMP ))
    fi
    now="$(stress_now)"
    tick_gap=$(( now - last ))
    # The loop wakes up about every second. A gap of 5 s or more means the whole machine
    # was frozen in between, which is what sleep (suspend) looks like from the inside.
    if (( tick_gap >= 5 )); then
      slept=$(( slept + 1 ))
      warn "The clock jumped ${tick_gap} s in one step: the laptop was asleep or frozen."
    fi
    last="$now"
    temp="$(max_temp_c)"
    if [[ -n "$temp" ]]; then
      (( temp > peak )) && peak="$temp"
      if (( temp >= max_temp )); then hot=1; break; fi
    fi
    if (( interrupted )); then break; fi
    if (( now >= end )); then break; fi
  done

  stress_stop_workers
  trap - INT TERM
  end_throttle="$(throttle_total)"

  step "Stress test result"
  kv "Peak temperature" "$([[ $peak -gt 0 ]] && echo "${peak} C" || echo "not reported by this laptop")"
  kv "Sleep or freeze events" "$slept"
  kv "Throttle events" "$(( end_throttle - start_throttle ))"
  local bad=0
  if (( interrupted )); then
    warn "Stopped early by you, so the result is incomplete."; bad=1
  fi
  if (( hot )); then
    warn "Stopped early: the temperature reached ${peak} C. Clean the fan and heatsink and replace the thermal paste before you try again."; bad=1
  fi
  if (( slept > 0 )); then
    warn "FAIL: the laptop went to sleep or froze ${slept} time(s) under load."; bad=1
  fi
  if (( end_throttle > start_throttle )); then
    warn "Note: the CPU slowed itself down to cool off ${end_throttle} time(s) more than before. Dust or old thermal paste is likely."
  fi
  if (( bad == 0 )); then
    ok "PASS: ${secs} s at full load with no sleep, no freeze and no overheating."
    info "  If the laptop had shut itself off, this message would never have appeared."
  fi
  return 0
}

# ----------------------------------------------------------------------------
# Module 2: GPU (advice only)
# ----------------------------------------------------------------------------
cmd_gpu() {
  detect_distro; detect_pm
  step "Module 2: Graphics diagnosis (advice only)"
  why "Installing a legacy NVIDIA driver can leave you with a black screen, and we can't test it for you here. So this step explains your situation and gives exact commands; it changes nothing."

  local lines line code fam family branch kind found_nvidia=0 found_other=0
  lines="$(gpu_lines)"
  if [[ -z "$lines" ]]; then
    warn "No graphics device found (is 'lspci' installed? On Debian/Ubuntu: sudo apt install pciutils)."
    return 0
  fi

  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    info ""
    info "  ${line}"
    if grep -qi 'nvidia' <<<"$line"; then
      found_nvidia=1
      code="$(nvidia_codename "$line")"
      fam="$(nvidia_family "$code")"
      IFS='|' read -r family branch kind <<<"$fam"
      kv "Chip codename" "${code:-unknown}"
      kv "Generation" "$family"
      case "$kind" in
        legacy)
          kv "Likely driver branch" "${branch} (VERIFY on NVIDIA's 'Legacy GPU' page)"
          kv "Kernel limits" "Old branches may fail to build on new kernels (guide §3.2)" ;;
        current)
          kv "Driver" "Supported by NVIDIA's current drivers; the legacy advice does not apply." ;;
        *)
          kv "Driver" "Could not classify this chip. Search its device ID on NVIDIA's site." ;;
      esac
    else
      found_other=1
    fi
  done <<<"$lines"

  if (( found_nvidia == 0 )); then
    info ""
    ok "No NVIDIA GPU found. Module 2 does not apply to this laptop."
    return 0
  fi

  info ""
  info "Try these in order (details in docs/guide.md §3.4):"
  info "  1. Stay on the open-source 'nouveau' driver if your desktop works. Check: lsmod | grep -E 'nouveau|nvidia'"
  info "  2. Use your distro's packaged driver, never NVIDIA's .run file first:"
  case "$PM" in
    apt)
      info "       Ubuntu/Mint:  ubuntu-drivers devices      (then: sudo ubuntu-drivers install)"
      info "       Debian:       nvidia-detect               (needs the non-free repo enabled)" ;;
    dnf)    info "       Fedora:       RPM Fusion packages named akmod-nvidia-<branch>xx" ;;
    pacman) info "       Arch (AUR):   nvidia-<branch>xx-dkms" ;;
    *)      info "       Use your distro's driver tool." ;;
  esac
  if (( found_other )); then
    info "  3. Hybrid laptop (Intel/AMD + NVIDIA)? Using only the Intel/AMD GPU is often cooler, quieter and lasts longer on battery."
  fi
  info "  4. Build failing? Check headers, GCC version and Secure Boot (see the 'check' command)."
  info "  5. Still failing? Use an older LTS kernel, then run:  sudo $0 shield"
  return 0
}

# ----------------------------------------------------------------------------
# Module 3: shield (apt only for now)
# ----------------------------------------------------------------------------
shield_candidates_apt() {
  local kver p listing
  kver="$(uname -r)"

  for p in "linux-image-${kver}" "linux-image-unsigned-${kver}" "linux-headers-${kver}" \
           "linux-modules-${kver}" "linux-modules-extra-${kver}"; do
    if pkg_installed "$p"; then printf '%s\n' "$p"; fi
  done

  # Metapackages are what silently pull in the NEXT kernel, so hold those too.
  listing="$(dpkg-query -W -f='${Package} ${db:Status-Abbrev}\n' 'linux-image-*' 'linux-headers-*' 2>/dev/null || true)"
  awk '$2=="ii" && $1 ~ /^linux-(image|headers)-(generic|lowlatency|amd64|686|686-pae|rt-amd64|generic-hwe-[0-9.]+|lowlatency-hwe-[0-9.]+)$/ {print $1}' <<<"$listing"

  # Keep the GPU driver pieces at matching versions.
  listing="$(dpkg-query -W -f='${Package} ${db:Status-Abbrev}\n' 'nvidia-*' 'libnvidia-*' 'xserver-xorg-video-nvidia*' 2>/dev/null || true)"
  awk '$2=="ii" && $1 ~ /^(nvidia-(driver|kernel|dkms|utils|compute-utils|settings|legacy)|libnvidia-|xserver-xorg-video-nvidia)/ {print $1}' <<<"$listing"
  return 0
}

cmd_shield() {
  detect_distro; detect_pm
  step "Module 3: Stability Shield (kernel + GPU driver hold)"
  why "A routine update can install a kernel your GPU driver can't build for, and the next boot gives a black screen. A 'hold' tells the package manager to leave specific packages alone."
  warn "Run this only AFTER your laptop works the way you want. A held kernel gets no security fixes; plan a monthly update window (guide §4.6)."

  if [[ "$PM" != "apt" ]]; then
    info ""
    warn "Automatic holds are only implemented for apt-based systems (Debian, Ubuntu, Mint) so far."
    case "$PM" in
      dnf)    info "  Fedora: see docs/guide.md §4.4 (dnf versionlock)." ;;
      pacman) info "  Arch:   use the linux-lts kernel instead of holding; see docs/guide.md §4.5." ;;
      *)      info "  See docs/guide.md §4 for manual steps." ;;
    esac
    return 0
  fi

  local cands=() held_now p
  mapfile -t cands < <(shield_candidates_apt | sort -u)
  if [[ ${#cands[@]} -eq 0 ]]; then
    warn "Found no kernel or NVIDIA packages to hold."
    return 0
  fi
  held_now="$(apt-mark showhold 2>/dev/null || true)"

  local tohold=() already=()
  for p in "${cands[@]}"; do
    if grep -qxF -- "$p" <<<"$held_now"; then
      already+=("$p")
    else
      tohold+=("$p")
    fi
  done

  info ""
  info "Running kernel: $(uname -r)"
  if [[ ${#already[@]} -gt 0 ]]; then
    info "Already on hold (left as they are): ${already[*]}"
  fi
  if [[ ${#tohold[@]} -eq 0 ]]; then
    ok "Everything relevant is already on hold."
    return 0
  fi
  info "Will put on hold:"
  printf '    - %s\n' "${tohold[@]}"
  info ""
  info "Also keep at least one older, known-good kernel installed as a fallback."

  require_root
  if ! confirm "Hold these packages?"; then
    info "Skipped. Nothing was changed."
    return 0
  fi
  run apt-mark hold "${tohold[@]}"
  for p in "${tohold[@]}"; do record "HELD ${p}"; done

  if finish_dry_run shield; then return 0; fi
  step "Done. How to check and release"
  info "  apt-mark showhold                      # list everything on hold"
  info "  sudo $0 undo                           # release what this script held"
  return 0
}

# ----------------------------------------------------------------------------
# check: read-only report
# ----------------------------------------------------------------------------
cmd_check() {
  detect_distro; detect_pm
  step "System"
  kv "Distro" "$DISTRO_NAME"
  kv "Kernel" "$(uname -r)"
  kv "Package manager" "$PM"
  kv "Machine" "$(dmi sys_vendor) $(dmi product_name) $(dmi product_version)"

  step "CPU & power"
  local drv cur max thr
  drv="$(scaling_driver)"
  kv "CPU" "$(cpu_model)"
  kv "Scaling driver" "${drv:-not available (virtual machine?)}"
  if [[ -n "$drv" ]]; then
    kv "Governors available" "$(available_governors)"
    kv "Governor in use" "$(rd "${CPUFREQ}/scaling_governor" | tr -d '\n')"
    cur="$(rd "${CPUFREQ}/scaling_cur_freq" | tr -d '\n')"
    max="$(rd "${CPUFREQ}/cpuinfo_max_freq" | tr -d '\n')"
    if [[ "$cur" =~ ^[0-9]+$ && "$max" =~ ^[0-9]+$ ]]; then
      kv "Speed now / max" "$(( cur / 1000 )) MHz / $(( max / 1000 )) MHz"
    fi
  fi
  local tnow
  tnow="$(max_temp_c)"
  if [[ -n "$tnow" ]]; then
    kv "Temperature now" "${tnow} C (highest sensor)"
  fi
  thr="$(rd /sys/devices/system/cpu/cpu0/thermal_throttle/core_throttle_count | tr -d '\n')"
  if [[ -n "$thr" ]]; then
    kv "Thermal throttle count" "$thr (since boot; a big number means it overheats)"
  fi
  local health ac
  if has_battery; then
    kv "Battery" "present"
    local bd bs bp
    bd="$(battery_dir)"
    bs="$(rd "${bd}/status" | tr -d '\n')"
    kv "Battery status" "${bs:-unknown}"
    bp="$(battery_power_uw "$bd")"
    if [[ "$bs" == "Discharging" && -n "$bp" ]]; then
      kv "Power draw now" "$(fmt2 "$bp") W"
    fi
    if health="$(battery_health)"; then
      kv "Battery health" "${health}% of original capacity"
      if (( health < 40 )); then
        warn "Battery is badly worn. If it is swollen or bulging, stop using it and remove it (guide §1.4)."
      fi
    fi
  else
    kv "Battery" "none detected (running on AC only)"
  fi
  if ac="$(ac_online)"; then
    kv "AC adapter online" "$( [[ "$ac" == "1" ]] && echo yes || echo "no (or not reported)" )"
  fi
  if command -v tlp >/dev/null 2>&1; then
    kv "TLP" "installed ($(systemctl is-active tlp.service 2>/dev/null || echo unknown))"
  else
    kv "TLP" "not installed"
  fi
  if command -v systemctl >/dev/null 2>&1 && systemctl cat power-profiles-daemon.service >/dev/null 2>&1; then
    kv "power-profiles-daemon" "$(systemctl is-enabled power-profiles-daemon.service 2>/dev/null || echo unknown)"
  fi
  if [[ "$(cpu_vendor)" == "GenuineIntel" && $EUID -eq 0 ]] && command -v rdmsr >/dev/null 2>&1; then
    modprobe msr 2>/dev/null || true
    kv "BD PROCHOT flag" "$(rdmsr -f 0:0 0x1FC 2>/dev/null || echo unreadable)  (1 = firmware may be throttling the CPU)"
  fi

  # The GPU sleep status is read before "Graphics" on purpose: lspci can wake a sleeping GPU.
  report_discrete_gpu

  step "Graphics"
  local gl
  gl="$(gpu_lines)"
  if [[ -n "$gl" ]]; then
    sed 's/^/  /' <<<"$gl"
  else
    info "  (none listed; install pciutils to see them)"
  fi
  if command -v mokutil >/dev/null 2>&1; then
    kv "Secure Boot" "$(mokutil --sb-state 2>/dev/null | head -n1 || echo unknown)"
  fi
  local kg dg=""
  local gre='gcc[^ ]* \([^)]*\) ([0-9]+)\.'
  kg=""
  if [[ "$(rd /proc/version)" =~ $gre ]]; then kg="${BASH_REMATCH[1]}"; fi
  if command -v gcc >/dev/null 2>&1; then
    dg="$(gcc -dumpversion 2>/dev/null || true)"; dg="${dg%%.*}"
  fi
  kv "Kernel built with GCC" "${kg:-unknown}"
  kv "Installed GCC" "${dg:-not installed}"
  if [[ -n "$kg" && -n "$dg" && "$kg" != "$dg" ]]; then
    warn "Compiler versions differ (kernel ${kg}, system ${dg}). Driver builds may fail. See guide §3.5."
  fi

  step "Held packages"
  if [[ "$PM" == "apt" ]]; then
    local h
    h="$(apt-mark showhold 2>/dev/null || true)"
    if [[ -n "$h" ]]; then sed 's/^/  /' <<<"$h"; else info "  none"; fi
  else
    info "  (hold listing is implemented for apt only)"
  fi

  step "Profile"
  find_profile
  if [[ -n "$MATCHED_PROFILE" ]]; then
    describe_profile
  else
    info "  No profile matches this laptop yet. Generic settings will be used."
    info "  You can help: see profiles/README.md"
  fi

  step "Suggested next steps"
  info "  sudo $0 power --dry-run    # preview power/thermal setup"
  info "  sudo $0 common --dry-run   # preview the safe extras"
  info "  $0 measure                 # battery power draw in watts (unplug the charger first)"
  info "  sudo $0 battery --dry-run  # preview the battery-saving setup"
  info "  $0 gpu                     # explain your graphics situation"
  info "  sudo $0 shield --dry-run   # later, once everything works"
  return 0
}

# ----------------------------------------------------------------------------
# apply / undo
# ----------------------------------------------------------------------------
cmd_apply() {
  cmd_power
  cmd_common
  cmd_gpu
  cmd_shield
  return 0
}

cmd_undo() {
  step "Undo"
  if [[ ! -s "$STATE_FILE" ]]; then
    info "Nothing to undo: no changes are recorded."
    return 0
  fi
  info "These recorded changes will be reversed (newest first):"
  tac "$STATE_FILE" | sed 's/^/    - /'
  info ""
  require_root
  if ! confirm "Undo all of these?"; then
    info "Skipped. Nothing was changed."
    return 0
  fi

  local line kind arg installed=()
  while IFS= read -r line; do
    kind="${line%% *}"
    arg="${line#* }"
    case "$kind" in
      CREATED)
        if [[ "$arg" == "${ETC_ROOT}"/* && "$arg" != *..* ]]; then try rm -f -- "$arg"; else warn "Refusing odd path: $arg"; fi ;;
      BACKUP)
        if [[ "$arg" == "${ETC_ROOT}"/* && "$arg" != *..* && -e "${arg}.pre-resurrection" ]]; then
          try mv -f -- "${arg}.pre-resurrection" "$arg"
        fi ;;
      MASKED)
        if [[ "$arg" =~ ^[A-Za-z0-9_.@-]+$ ]]; then try systemctl unmask "$arg"; else warn "Refusing odd unit name: $arg"; fi ;;
      ENABLED)
        if [[ "$arg" =~ ^[A-Za-z0-9_.@-]+$ ]]; then try systemctl disable --now "$arg"; else warn "Refusing odd unit name: $arg"; fi ;;
      HELD)
        if [[ "$arg" =~ ^[a-z0-9][a-z0-9+.:-]*$ ]]; then try apt-mark unhold "$arg"; else warn "Refusing odd package name: $arg"; fi ;;
      INSTALLED)
        installed+=("$arg") ;;
      *) warn "Unknown log entry ignored: $line" ;;
    esac
  done < <(tac "$STATE_FILE")

  if (( ! DRY_RUN )); then
    mv -- "$STATE_FILE" "${STATE_FILE}.$(date +%Y%m%d-%H%M%S).done"
  fi
  ok "Undo finished."
  if [[ ${#installed[@]} -gt 0 ]]; then
    info "Installed packages were left in place: ${installed[*]}"
    info "Remove them yourself if you want, e.g. on Debian/Ubuntu: sudo apt remove ${installed[*]}"
  fi
  return 0
}

# ----------------------------------------------------------------------------
# Help & entry point
# ----------------------------------------------------------------------------
usage() {
  cat <<EOF
Legacy Laptop Resurrection Kit ${VERSION}

Usage: $0 <command> [--dry-run] [--yes]

Commands:
  check     Read-only report about your laptop (safe, changes nothing)
  power     Module 1: TLP with maximum performance on AC, balanced on battery (needs sudo)
  common    Safe extras for every laptop: SSD trim, zram on low RAM, log size limit (needs sudo)
  battery   Save battery: CPU settings that apply only while unplugged (needs sudo)
  measure   Measure the battery's power draw in watts (unplug the charger first; changes nothing)
  stress    Optional: full CPU load for 60 s, checks for sleep, freezes and overheating (changes nothing)
  gpu       Module 2: explain your NVIDIA situation (advice only)
  shield    Module 3: hold kernel + GPU driver packages (apt only, needs sudo)
  apply     power, common, gpu and shield in one go, asking before each step
  undo      Reverse everything this script changed (needs sudo)
  help      Show this text

Options:
  -n, --dry-run   Show what WOULD happen without changing anything
  -y, --yes       Don't ask for confirmation (for scripts)
      --version   Print the version
      --aggressive    battery: also cap the CPU speed on battery (slower, longer battery life)
      --seconds=N     measure or stress: how long it runs, 2 to 600 seconds (default 30 / 60)

Start here:   $0 check
Then:         sudo $0 power --dry-run
EOF
}

main() {
  local arg want_help=0 SECS_ARG="" SECS_GIVEN=0
  for arg in "$@"; do
    case "$arg" in
      -n|--dry-run) DRY_RUN=1 ;;
      -y|--yes)     ASSUME_YES=1 ;;
      -h|--help)    want_help=1 ;;
      --aggressive) AGGRESSIVE=1 ;;
      --seconds=*)  SECS_ARG="${arg#--seconds=}"; SECS_GIVEN=1 ;;
      --version)    CMD="version" ;;
      -*)           die "Unknown option: ${arg} (try --help)" ;;
      *)
        if [[ -z "$CMD" ]]; then CMD="$arg"; else die "Unexpected extra argument: ${arg}"; fi ;;
    esac
  done
  if (( want_help )); then CMD="help"; fi
  if (( SECS_GIVEN )); then
    if [[ ! "$SECS_ARG" =~ ^[0-9]{1,4}$ ]] || (( 10#$SECS_ARG < 2 || 10#$SECS_ARG > 600 )); then
      die "--seconds must be a whole number between 2 and 600"
    fi
    MEASURE_SECS=$(( 10#$SECS_ARG )); STRESS_SECS=$(( 10#$SECS_ARG ))
  fi

  case "${CMD:-help}" in
    check)   cmd_check ;;
    power)   cmd_power ;;
    common)  cmd_common ;;
    battery) cmd_battery ;;
    measure) cmd_measure ;;
    stress)  cmd_stress ;;
    gpu)     cmd_gpu ;;
    shield)  cmd_shield ;;
    apply)   cmd_apply ;;
    undo)    cmd_undo ;;
    version) printf '%s\n' "$VERSION" ;;
    help)    usage ;;
    *)       die "Unknown command: ${CMD} (try: $0 help)" ;;
  esac
}

main "$@"
