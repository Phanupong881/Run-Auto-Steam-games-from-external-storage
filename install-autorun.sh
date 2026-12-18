#!/usr/bin/env bash
# install-autorun.sh (hardened version + dynamic + supports both Steam games and non-Steam games)
# Usage: ./install-autorun.sh                  install (plug in the game USB first)
#        - Supports both Steam games (appmanifest_<APPID>.acf) and non-Steam games (compatdata/<ID>, e.g. 2396002357)
#        - Installs, trusts the USB, adds the storage to Steam (if not already added), and launches the game immediately
#        - Non-Steam games: automatically creates the symlink $HOME/.local/share/Steam/steamapps/compatdata/<ID> -> compatdata/<ID> on the SSD
#          Unplug SSD/eject = remove the symlink, plug in again = recreate it ; the game is launched through a shortcut in Steam (steam://rungameid/<64-bit game id>)
#          Automatically creates the shortcut + sets Proton in the Steam Library (appid = compatdata folder number) ; the Target (.exe) is auto-detected and can be edited in shortcuts.json on the USB/SSD (next to the copy of steam-usb-launch.sh)
#          A new game SSD that has compatdata/<ID> = a new shortcut is created for it the same way (Steam restarts once when it is added)
#      ./install-autorun.sh --remove      Remove everything, leaving nothing behind: script, udev rule, service, root helper, sudo rule, config files, trust list, log,
#                                         the secure store (original + hash), copies of the script on currently plugged-in USBs, storages added to Steam, and the programs
#                                         the installer installed that nothing else uses any more (e.g. hdparm lsof udisks2; python/base programs, or anything other software still needs, are not removed)
#      ./install-autorun.sh --remove --yes   Same as above, but without asking for confirmation
# Plug in and play immediately: during installation a copy of the original steam-usb-launch.sh + sha256 is stored in a secure location (/usr/local/lib/steam-usb-launch, owned by root)
#   and a copy is also placed on this game USB — for the next game: a USB whose game/copy is "byte-for-byte identical to the original" is trusted automatically, with no prompt and no notification
#   Create a copy on a new game USB:  ~/.local/bin/steam-usb-launch.sh --provision   (or copy the original file to the root of the USB yourself)
# Supports Game Mode (gamescope-session) on CachyOS: installing/trusting works in both Desktop Mode and Game Mode (same order: fully shut down Steam -> add storage -> reopen -> launch the game), and from then on, plugging in a USB in Game Mode launches the game automatically
#   (including when the machine boots into Game Mode with the USB left plugged in — an extra login-time service is provided for this)
#   For the next game USB/SSD (copy identical to the original): it is trusted automatically and its storage is added to Steam automatically, in both Desktop Mode and Game Mode
#   (Game Mode: Steam restarts once, the Game Mode screen restarts, then the game launches automatically; if another game is currently running, Steam is not shut down)
# Supported external media: USB flash, USB-SATA, M.2 to USB, SD card
# Standby: after the game is closed it goes to standby immediately (or when plugged in but not played) -> sync + put the SSD into standby without unmounting, so it can be pulled out without ejecting;
#   when the game runs again/there is activity = it wakes by itself   (the installer installs missing required programs such as hdparm udisks2 python lsof, and places the root helper + a sudo rule for this helper only)
#   The disk that is put into standby/woken is the disk that actually holds the game (detected from the library mount at run time, not tied to the /dev/sdX name or to a USB port)
#   Usage: ./install-autorun.sh --yes   install missing programs without asking again
#   Full eject when needed:  ~/.local/bin/steam-usb-launch.sh --eject
# Verifying files against GitHub: before installing anything, the installer fetches install-autorun.sh and steam-usb-launch.sh from
#   https://github.com/Phanupong881/Run-Auto-Steam-games-from-external-storage (branch main) and compares their sha256 with the files being run
#   - Mismatch = abort immediately (the installed file becomes the root-owned original that the whole system trusts, so it must be certain it is identical to the one on GitHub)
#   - Cannot reach GitHub = warn, then ask whether to continue (--yes = continue with the warning)
#   - If you edited the files yourself/use a fork: push to GitHub first, or use --skip-github-check (or env GH_REPO=user/repo GH_REF=branch)
# Verification when running a game (steam-usb-launch.sh): online = compare with GitHub ; offline = use the files the installer downloaded and stored in the secure location (reference.sh + reference-shortcuts.json)
#   and also check the structure of shortcuts.json against the shortcuts.json from GitHub (see: steam-usb-launch.sh --check)
# System check: on SteamOS it runs sudo steamos-readonly disable before install/remove, and steamos-readonly enable again when the work that writes to the system is done
#   (it is re-enabled only if the installer was the one that disabled it; if the script fails/is interrupted, it is always re-enabled)
# steam-usb-launch.sh must be placed in the same folder, and the script must be run as a normal user (not root)
# Every path is based on the Linux user running the script ($HOME / id -un); no user name (e.g. deck) is hard-coded in the file — works with any user name

set -eu
[[ $EUID -ne 0 ]] || { echo "Do not run as root/sudo — the script calls sudo itself, only for the parts that need it"; exit 1; }
# Any user: if $HOME is not set/has no folder (e.g. run through a service/cron), get the home directory from the system using the current user name
if [[ -z "${HOME:-}" || ! -d "${HOME:-}" ]]; then
  HOME="$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f6)"; export HOME
  [[ -n "$HOME" && -d "$HOME" ]] || { echo "Cannot find the home directory of user $(id -un)"; exit 1; }
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
SELF_PATH="$(readlink -f "$0" 2>/dev/null || echo "$HERE/$(basename "$0")")"   # must be resolved before cd (if $0 is a ./-style path it cannot be found after cd)
cd "$HOME"   # keep processes created by the installer from holding their cwd on external media (which would prevent ejecting)
BIN="$HOME/.local/bin/steam-usb-launch.sh"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT="$UNIT_DIR/steam-usb-launch.service"
BOOT_UNIT="$UNIT_DIR/steam-usb-launch-boot.service"
RULE="/etc/udev/rules.d/99-steam-usb-launch.rules"
HELPER="/usr/local/libexec/steam-usb-power"            # root helper: standby/wake for external devices only
SUDOERS="/etc/sudoers.d/steam-usb-launch"             # lets this user call only this helper without a password
FS_MATCH="${FS_MATCH:-ext4|btrfs|xfs|f2fs}"   # must be consistent with ALLOWED_FS in the main script
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/steam-usb-launch"
LOGDIR_MAIN="${XDG_STATE_HOME:-$HOME/.local/state}/steam-usb-launch"
SAFE_DIR="/usr/local/lib/steam-usb-launch"            # secure location (root-owned): copy of the original + sha256 + list of packages installed by the installer
REF_SH="$SAFE_DIR/reference.sh"
REF_SUM="$SAFE_DIR/reference.sha256"
REF_JSON="$SAFE_DIR/reference-shortcuts.json"          # shortcuts.json downloaded from GitHub, used to compare the structure when offline
PKG_MANIFEST="$SAFE_DIR/installed-pkgs"
PKG_PROTECTED=" sudo util-linux coreutils procps procps-ng systemd udev systemd-udev gawk python python3 "   # base programs/may be used by other things: never removed even if the installer installed them

ASSUME_YES=0; SKIP_GH=0
for _a in "$@"; do
  case "$_a" in
    --yes)               ASSUME_YES=1 ;;
    --skip-github-check) SKIP_GH=1 ;;
  esac
done

have() { command -v "$1" >/dev/null 2>&1 || [[ -x "/usr/sbin/$1" || -x "/sbin/$1" ]]; }
if   command -v pacman  >/dev/null 2>&1; then PM=pacman
elif command -v apt-get >/dev/null 2>&1; then PM=apt
elif command -v dnf     >/dev/null 2>&1; then PM=dnf
elif command -v zypper  >/dev/null 2>&1; then PM=zypper
else PM=""; fi
pkg_installed() {   # $1=package name -> 0 if installed
  case "$PM" in
    pacman)     pacman -Qq "$1" >/dev/null 2>&1 ;;
    apt)        dpkg -s "$1" >/dev/null 2>&1 ;;
    dnf|zypper) rpm -q "$1" >/dev/null 2>&1 ;;
    *)          return 1 ;;
  esac
}
pkg_removable() {   # $1=package name -> 0 if no other installed package needs this one (removing it breaks nothing)
  case "$PM" in
    pacman)     [[ "$(LC_ALL=C pacman -Qi "$1" 2>/dev/null | sed -n 's/^Required By *: *//p')" == "None" ]] ;;
    apt)        [[ -z "$(LC_ALL=C apt-get -s remove "$1" 2>/dev/null | awk -v p="$1" '/^Remv/ && $2!=p {print $2}')" ]] ;;
    dnf|zypper) ! rpm -q --whatrequires "$1" >/dev/null 2>&1 ;;
    *)          return 1 ;;
  esac
}
record_pkgs() {   # record the packages that "the installer itself installed" in the secure location, so they can be removed on --remove (packages that were already present are not touched)
  local p
  sudo install -d -m 755 -o root -g root "$SAFE_DIR" || return 0
  for p in "$@"; do
    grep -qxF "$p" "$PKG_MANIFEST" 2>/dev/null || printf '%s\n' "$p" | sudo tee -a "$PKG_MANIFEST" >/dev/null
  done
  sudo chmod 644 "$PKG_MANIFEST" 2>/dev/null || true
  return 0
}
PLAN_RM=(); PLAN_KEEP=()
plan_pkgs() {   # pick the removable packages: installed + not a base program + no other package needs it
  local p
  PLAN_RM=(); PLAN_KEEP=()
  [[ -r "$PKG_MANIFEST" && -n "$PM" ]] || return 0
  while read -r p; do
    [[ "$p" =~ ^[A-Za-z0-9._+-]+$ ]] || continue
    pkg_installed "$p" || continue
    if [[ "$PKG_PROTECTED" == *" $p "* ]]; then PLAN_KEEP+=("$p (base program, may be used by other things)")
    elif ! pkg_removable "$p"; then PLAN_KEEP+=("$p (still needed by other programs)")
    else PLAN_RM+=("$p"); fi
  done < "$PKG_MANIFEST"
  return 0
}
remove_unused_pkgs() {
  local p
  for p in "${PLAN_RM[@]:-}"; do
    [[ -n "$p" ]] || continue
    case "$PM" in
      pacman) sudo pacman -Rs --noconfirm "$p" ;;
      apt)    sudo apt-get remove -y "$p" ;;
      dnf)    sudo dnf remove -y "$p" ;;
      zypper) sudo zypper --non-interactive remove "$p" ;;
    esac && echo "Removed program that is no longer used: $p" || echo "Failed to remove $p — you can remove it yourself later"
  done
  for p in "${PLAN_KEEP[@]:-}"; do [[ -n "$p" ]] && echo "Not removing: $p"; done
  return 0
}
unregister_steam_inst() {   # the remover for the compatdata links / storage / shortcuts + Proton mapping in Steam has moved into steam-usb-launch.sh (--unregister-steam)
  if [[ -x "$BIN" ]] && grep -q -- '--unregister-steam' "$BIN" 2>/dev/null; then
    "$BIN" --unregister-steam || echo "Failed to remove storage/shortcuts from Steam — remove them yourself at Steam > Settings > Storage and in the Library"
  elif [[ -s "$CONF_DIR/added_libraries" || -s "$CONF_DIR/created_shortcuts" || -s "$CONF_DIR/compat_links" ]]; then
    echo "The installed script is an old version (no --unregister-steam) — skipping removal of storage/shortcuts/links in Steam: remove them yourself in Steam"
  fi
  return 0
}

# ---------- System check: SteamOS (root filesystem is read-only; must be unlocked before writing to /usr /etc) ----------
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
OS_NAME="unknown"; IS_STEAMOS=0; STEAMOS_RO_DISABLED=0
detect_os() {
  local id="" idlike="" pretty="" sep=$'\x1f'
  if [[ -r "$OS_RELEASE_FILE" ]]; then
    IFS="$sep" read -r id idlike pretty < <( . "$OS_RELEASE_FILE" >/dev/null 2>&1; printf '%s\x1f%s\x1f%s\n' "${ID:-}" "${ID_LIKE:-}" "${PRETTY_NAME:-}" ) || true
  fi
  OS_NAME="${pretty:-${id:-unknown}}"
  IS_STEAMOS=0
  case " ${id,,} ${idlike,,} " in
    *" steamos "*)
      if command -v steamos-readonly >/dev/null 2>&1; then IS_STEAMOS=1
      else echo "Warning: the system is SteamOS but the steamos-readonly command was not found — skipping the read-only unlock"; fi ;;
  esac
  return 0
}
steamos_unlock() {   # SteamOS: sudo steamos-readonly disable before writing to the system (if it was already unlocked beforehand = not ours, do not re-enable it)
  [[ $IS_STEAMOS -eq 1 && $STEAMOS_RO_DISABLED -eq 0 ]] || return 0
  local st
  st="$(sudo steamos-readonly status 2>/dev/null | head -n1 | tr -d '[:space:]')"
  if [[ "$st" == disabled ]]; then
    echo "SteamOS: read-only was already disabled — it will not be re-enabled (it was not the installer that disabled it)"
    return 0
  fi
  echo "SteamOS detected ($OS_NAME) — running: sudo steamos-readonly disable"
  sudo steamos-readonly disable || { echo "Failed to disable read-only — aborting (set a user password with passwd first if you have never set one)"; exit 1; }
  STEAMOS_RO_DISABLED=1
  return 0
}
steamos_lock() {   # re-enable read-only (can be called multiple times, only acts if we were the one that disabled it)
  [[ $STEAMOS_RO_DISABLED -eq 1 ]] || return 0
  if sudo steamos-readonly enable; then
    STEAMOS_RO_DISABLED=0
    echo "SteamOS: read-only re-enabled (steamos-readonly enable)"
  else
    echo "Warning: failed to re-enable read-only — run it yourself: sudo steamos-readonly enable"
  fi
  return 0
}
trap steamos_lock EXIT                 # whether it ends normally, fails (exit 1) or is interrupted, read-only is re-enabled
trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
detect_os

# ---------- Verify files against GitHub ----------
GH_REPO="${GH_REPO:-Phanupong881/Run-Auto-Steam-games-from-external-storage}"
GH_REF="${GH_REF:-main}"
gh_fetch() {   # $1=file name in the repo  $2=destination file
  local url="https://raw.githubusercontent.com/$GH_REPO/$GH_REF/$1?nocache=$(date +%s)"
  if   command -v curl >/dev/null 2>&1; then curl -fsL --proto '=https' --tlsv1.2 --connect-timeout 10 --max-time 40 -o "$2" "$url"
  elif command -v wget >/dev/null 2>&1; then wget -q --https-only --timeout=15 -O "$2" "$url"
  else return 127; fi
}
github_verify() {   # 0 = passed/user chose to continue ; 1 = files do not match GitHub
  local pair f src tmp want got ok=0 bad=0 unreach=0 ans
  local -a pairs=("install-autorun.sh|$SELF_PATH" "steam-usb-launch.sh|$HERE/steam-usb-launch.sh")
  if [[ $SKIP_GH -eq 1 ]]; then echo "Skipping the file check against GitHub (--skip-github-check)"; return 0; fi
  echo "Checking files against GitHub: $GH_REPO ($GH_REF)"
  tmp="$(mktemp)"
  for pair in "${pairs[@]}"; do
    f="${pair%%|*}"; src="${pair#*|}"
    if ! gh_fetch "$f" "$tmp" || [[ ! -s "$tmp" ]]; then
      echo "  ? $f: could not fetch from GitHub (no internet/this file is not in the repo)"; unreach=$((unreach+1)); continue
    fi
    want="$(sha256sum < "$tmp" | awk '{print $1}')"; got="$(sha256sum < "$src" | awk '{print $1}')"
    if [[ "$want" == "$got" ]]; then
      echo "  ✓ $f matches GitHub (sha256 ${got:0:16}…)"; ok=$((ok+1))
    else
      echo "  ✗ $f does not match GitHub  (this machine ${got:0:16}…  GitHub ${want:0:16}…)"; bad=$((bad+1))
    fi
  done
  rm -f "$tmp"
  if [[ $bad -gt 0 ]]; then
    echo "Files do not match the ones on GitHub — they may have been modified, incompletely downloaded, or be a different version, so aborting before touching the system"
    echo "If you edited them on purpose: push the edited files to GitHub first, or run with --skip-github-check"
    return 1
  fi
  if [[ $unreach -gt 0 ]]; then
    echo "Warning: the check against GitHub is incomplete ($unreach file(s)) — the integrity of the files cannot be confirmed"
    if [[ $ASSUME_YES -eq 1 ]]; then echo "--yes: continuing without a complete check"; return 0; fi
    read -rp "Continue without checking against GitHub? [y/N] " ans
    [[ "$ans" == [yY]* ]] || { echo "Cancelled"; return 1; }
    return 0
  fi
  echo "Check passed: all files match GitHub"
  return 0
}

if [[ "${1:-}" == "--remove" ]]; then
  have sudo || { echo "sudo not found — sudo is required to remove system files; install/configure sudo first"; exit 1; }
  RUNTIME="${XDG_RUNTIME_DIR:-/tmp}"
  TARGETS=("$UNIT" "$BOOT_UNIT" "$BIN" "$RULE" "$HELPER" "$SUDOERS" "$SAFE_DIR" "$CONF_DIR" "$LOGDIR_MAIN" "$RUNTIME/steam-usb-launch.lock" "$RUNTIME/steam-usb-declined")
  plan_pkgs
  echo "The following will all be removed (including the trusted USB list, the game list in games.conf, logs, and the original in the secure location):"
  for t in "${TARGETS[@]}"; do [[ -e "$t" ]] && echo "  $t"; done
  [[ -s "$CONF_DIR/provisioned" ]] && echo "  Copies of steam-usb-launch.sh created on USBs (only USBs currently plugged in)"
  [[ -s "$CONF_DIR/added_libraries" ]] && echo "  USB storages added to Steam (if Steam is open in Desktop Mode it will be closed before editing)"
  [[ -s "$CONF_DIR/created_shortcuts" ]] && echo "  Shortcuts + Proton mappings the script created in the Steam Library (if Steam is open it will be closed before editing)"
  [[ -s "$CONF_DIR/compat_links" ]] && echo "  Compatdata symlinks of non-Steam games in Steam that were created (only the symlinks are removed; data on the SSD is not touched)"
  [[ ${#PLAN_RM[@]} -eq 0 ]] || echo "  Programs the installer installed that nothing uses any more (will be removed): ${PLAN_RM[*]}"
  [[ ${#PLAN_KEEP[@]} -eq 0 ]] || echo "  (Not removed: ${PLAN_KEEP[*]})"
  [[ $IS_STEAMOS -eq 0 ]] || echo "  System: SteamOS — read-only will be disabled (sudo steamos-readonly disable) while system files are removed, then re-enabled when done"
  if [[ "${2:-}" != "--yes" ]]; then
    read -rp "Confirm removing everything? [y/N] " ans
    [[ "$ans" == [yY]* ]] || { echo "Cancelled"; exit 1; }
  fi
  systemctl --user stop steam-usb-launch.service 2>/dev/null || true
  systemctl --user disable steam-usb-launch.service 2>/dev/null || true
  systemctl --user stop steam-usb-launch-boot.service 2>/dev/null || true
  systemctl --user disable steam-usb-launch-boot.service 2>/dev/null || true
  pkill -f 'steam-usb-launch.sh --watch' 2>/dev/null || true   # stop any lingering watcher
  # Remove the script copies that were placed on USBs (must be done before removing the main script and config files, because it uses the recorded list)
  if [[ -x "$BIN" ]] && grep -q -- '--unprovision' "$BIN" 2>/dev/null; then "$BIN" --unprovision || true; fi
  unregister_steam_inst
  rm -f "$UNIT" "$BOOT_UNIT" "$BIN" "$RUNTIME/steam-usb-launch.lock" "$RUNTIME/steam-usb-declined" "$RUNTIME"/steam-usb-watch-*.lock "$RUNTIME"/steam-usb-parked-*
  rm -rf "$CONF_DIR" "$LOGDIR_MAIN"
  steamos_unlock   # SteamOS: disable read-only before removing system files/uninstalling packages
  sudo chattr -i "$REF_SH" "$REF_SUM" "$REF_JSON" 2>/dev/null || true
  sudo rm -rf "$SAFE_DIR"
  sudo rm -f "$RULE" "$HELPER" "$SUDOERS"
  sudo rmdir "$(dirname "$HELPER")" 2>/dev/null || true   # remove only if empty
  systemctl --user daemon-reload
  sudo udevadm control --reload
  remove_unused_pkgs
  steamos_lock     # finished the work that writes to the system: re-enable read-only
  left=0
  for t in "${TARGETS[@]}"; do [[ -e "$t" ]] && { echo "Still remaining: $t"; left=1; }; done
  if [[ $left -eq 0 ]]; then echo "Fully uninstalled; no files from this system remain"; fi
  echo
  echo "Note: game files on the USB were not touched (including shortcuts.json on the USB), nor were Steam itself and the original files in the folder where you placed them"
  exit 0
fi

if pgrep -f gamescope-session >/dev/null 2>&1; then
  echo "Currently in Game Mode — the installer behaves like Desktop Mode: if a new storage needs to be added, Steam will be closed and the session will restart (the Game Mode screen restarts once), then the game will launch automatically"
  echo "If you run the installer from a terminal opened inside Game Mode itself, that terminal will be closed together with Steam — it is recommended to run it over SSH or in Desktop Mode"
  if [[ $ASSUME_YES -ne 1 ]]; then
    read -rp "Continue in Game Mode? [y/N] " ans
    [[ "$ans" == [yY]* ]] || { echo "Cancelled"; exit 1; }
  fi
fi
[[ -f "$HERE/steam-usb-launch.sh" ]] || { echo "steam-usb-launch.sh not found next to this file"; exit 1; }
bash -n "$HERE/steam-usb-launch.sh" || { echo "The main script has a syntax error"; exit 1; }
[[ -t 0 ]] || { echo "Must be run in a terminal (USB confirmation prompts are needed)"; exit 1; }

github_verify || exit 1   # verify the files against GitHub before touching anything on the system

echo "User: $(id -un)  (home: $HOME)"
echo "System: $OS_NAME$([[ $IS_STEAMOS -eq 1 ]] && echo '  [SteamOS: read-only will be disabled during installation, then re-enabled when done]')"

# 0) Install required programs (only those that are missing) — sudo, hdparm to put the SSD into standby, udisks2 for mount/unmount,
#    python to add libraries to Steam, lsof to tell which program is holding the media, util-linux/procps/udev for basic commands
have sudo || { echo "sudo not found — install it first with root privileges (Arch/CachyOS: su -c 'pacman -S sudo' then add the user to the wheel group), then run the installer again"; exit 1; }
steamos_unlock   # SteamOS: sudo steamos-readonly disable before installing packages/writing system files (re-enabled after step 3b)
pkg_name() {   # $1=missing command -> package name for the package manager in use
  case "$1" in
    hdparm)   echo hdparm ;;
    udisksctl) echo udisks2 ;;
    lsof)     echo lsof ;;
    python3)  [[ "$PM" == pacman ]] && echo python || echo python3 ;;
    lsblk|blockdev|flock|findmnt|setsid) echo util-linux ;;
    sudo|visudo) echo sudo ;;
    awk)      echo gawk ;;
    pgrep|pkill) case "$PM" in dnf) echo procps-ng ;; pacman) echo procps-ng ;; *) echo procps ;; esac ;;
    udevadm)  case "$PM" in pacman) echo systemd ;; apt) echo udev ;; dnf) echo systemd-udev ;; *) echo systemd ;; esac ;;
    timeout|sync|realpath|mktemp) echo coreutils ;;
  esac
}
MISSING_CMDS=(); MISSING_PKGS=()
for c in hdparm udisksctl python3 lsof lsblk blockdev flock findmnt setsid pgrep pkill udevadm timeout sudo visudo awk realpath mktemp; do
  have "$c" && continue
  MISSING_CMDS+=("$c")
  p="$(pkg_name "$c")"; [[ -n "$p" && " ${MISSING_PKGS[*]:-} " != *" $p "* ]] && MISSING_PKGS+=("$p")
done
if [[ ${#MISSING_CMDS[@]} -eq 0 ]]; then
  echo "All required programs are present"
elif [[ -z "$PM" ]]; then
  echo "Warning: unknown package manager on this system — install these yourself: ${MISSING_CMDS[*]}"
else
  echo "Missing programs: ${MISSING_CMDS[*]}  ->  packages to install ($PM): ${MISSING_PKGS[*]}"
  PRE_INSTALLED=(); for p in "${MISSING_PKGS[@]}"; do if pkg_installed "$p"; then PRE_INSTALLED+=("$p"); fi; done   # already present = not ours, not removed on --remove
  if [[ $ASSUME_YES -eq 1 ]]; then ans=y; else read -rp "Install with sudo now? [Y/n] " ans; fi
  if [[ "$ans" != [nN]* ]]; then
    install_pkgs() {
      case "$PM" in
        pacman) sudo pacman -S --needed --noconfirm "${MISSING_PKGS[@]}" ;;
        apt)    sudo apt-get install -y "${MISSING_PKGS[@]}" ;;
        dnf)    sudo dnf install -y "${MISSING_PKGS[@]}" ;;
        zypper) sudo zypper --non-interactive install "${MISSING_PKGS[@]}" ;;
      esac
    }
    inst_rc=0
    install_pkgs || inst_rc=$?
    if [[ $inst_rc -ne 0 && "$PM" == pacman && $IS_STEAMOS -eq 1 ]]; then   # SteamOS: the pacman keyring is often not prepared yet
      echo "SteamOS: preparing the pacman keyring, then trying the installation again"
      { sudo pacman-key --init && sudo pacman-key --populate archlinux holo && install_pkgs; } && inst_rc=0
    fi
    [[ $inst_rc -eq 0 ]] || echo "Warning: package installation failed (Arch/CachyOS try: sudo pacman -Syu then run the installer again; SteamOS: the installer already disabled read-only — check the internet connection and run again)"
    # Record the packages the installer installed itself (only those just installed successfully) in the secure location — on --remove only these will be removed, and only if nothing else uses them
    NEW_PKGS=()
    for p in "${MISSING_PKGS[@]}"; do
      pkg_installed "$p" || continue
      [[ " ${PRE_INSTALLED[*]:-} " == *" $p "* ]] || NEW_PKGS+=("$p")
    done
    [[ ${#NEW_PKGS[@]} -eq 0 ]] || record_pkgs "${NEW_PKGS[@]}"
    for c in "${MISSING_CMDS[@]}"; do have "$c" || echo "Still missing: $c"; done
  else
    echo "Skipping package installation — features that need those programs may not work (e.g. without hdparm = standby by sync only)"
  fi
fi
for c in python3 udisksctl lsblk; do have "$c" || { echo "$c is required — install it and run again"; exit 1; }; done
echo
echo "Before installing, a check will look for a Steam game or a compatdata/<number> folder on the plugged-in USB"

# Check before installing anything (sudo is not called yet, no trust is written yet)
CONF_DIR_PRE="${XDG_CONFIG_HOME:-$HOME/.config}/steam-usb-launch"
conf_existed=0; [[ -e "$CONF_DIR_PRE" ]] && conf_existed=1
PF_OUT="$(mktemp)"
if ! PREFLIGHT_OUT="$PF_OUT" bash "$HERE/steam-usb-launch.sh" --preflight; then
  rm -f "$PF_OUT"
  [[ $conf_existed -eq 1 ]] || rm -rf "$CONF_DIR_PRE"
  echo
  echo "Installation cancelled: the script was not installed and nothing was trusted (packages installed in the earlier step remain — remove them with: $0 --remove)"
  exit 1
fi
IFS=$'\t' read -r PF_UUID PF_APPID PF_TITLE < "$PF_OUT" || true
rm -f "$PF_OUT"
[[ -n "${PF_UUID:-}" && -n "${PF_APPID:-}" ]] || { echo "The check result is incomplete; cancelling the installation"; exit 1; }
echo "Check passed: '$PF_TITLE' ID $PF_APPID  UUID $PF_UUID"
echo

# 1) Install the script (only the owner can modify it)
mkdir -p "$HOME/.local/bin" "$UNIT_DIR"
# (the script that the service/udev actually run is the root-owned original in the secure location — step 1b below; $BIN will be a symlink to it)

# 1b) Store a copy of the original + sha256 in the secure location (root-owned, nobody else can modify it, locked with chattr +i if the filesystem supports it)
#     Used to compare against the copy on the next game USB: byte-for-byte identical to the original => trusted automatically and playable immediately
sum_tmp="$(mktemp)"
sudo install -d -m 755 -o root -g root "$SAFE_DIR"
sudo chattr -i "$REF_SH" "$REF_SUM" "$REF_JSON" 2>/dev/null || true
sudo install -m 755 -o root -g root "$HERE/steam-usb-launch.sh" "$REF_SH"
REF_HASH="$(sha256sum "$REF_SH" | awk '{print $1}')"
printf '%s\n' "$REF_HASH" > "$sum_tmp"
sudo install -m 644 -o root -g root "$sum_tmp" "$REF_SUM"
rm -f "$sum_tmp"
# Reference for the shortcuts.json structure: download from GitHub (not the local file, which the user may have edited/filled with values) ; if it cannot be reached = use the shortcuts.json next to the installer if its structure is valid
json_tmp="$(mktemp)"; json_src=""
if [[ $SKIP_GH -eq 0 ]] && gh_fetch shortcuts.json "$json_tmp" && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and isinstance(d.get("shortcuts"),dict) else 1)' "$json_tmp" 2>/dev/null; then
  json_src="GitHub"
elif [[ -f "$HERE/shortcuts.json" ]] && cp -f "$HERE/shortcuts.json" "$json_tmp" && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and isinstance(d.get("shortcuts"),dict) else 1)' "$json_tmp" 2>/dev/null; then
  json_src="local file ($HERE/shortcuts.json)"
fi
if [[ -n "$json_src" ]]; then
  sudo install -m 644 -o root -g root "$json_tmp" "$REF_JSON" && echo "Stored the shortcuts.json structure reference (from $json_src): $REF_JSON"
else
  sudo rm -f "$REF_JSON"; echo "Warning: no reference shortcuts.json to store (no internet/no file) — when offline, the standard structure built into the script will be used for comparison instead"
fi
rm -f "$json_tmp"
sudo chattr +i "$REF_SH" "$REF_SUM" 2>/dev/null || true
[[ -f "$REF_JSON" ]] && { sudo chattr +i "$REF_JSON" 2>/dev/null || true; }
# $BIN = symlink to the root-owned original (chattr +i): users/user-level malware cannot modify the file that the service runs (to modify the script, edit your own original and run the installer again)
rm -f "$BIN"; ln -s "$REF_SH" "$BIN"
[[ "$(sha256sum "$BIN" | awk '{print $1}')" == "$REF_HASH" ]] || { echo "Error: the installed script does not match the stored original — aborting"; exit 1; }
echo "Stored the original in the secure location: $SAFE_DIR (sha256 $REF_HASH)"

# 2) systemd user service (%h = home of the user running the service)
cat > "$UNIT" <<'EOF'
[Unit]
Description=Launch Steam/compatdata game from trusted USB drive

[Service]
Type=oneshot
# No fixed sleep wait: the script mounts by itself immediately and retries if the desktop automounter mounts at the same time
ExecStart=%h/.local/bin/steam-usb-launch.sh
# Game Mode: may need to wait for Steam to finish starting (up to ~3 minutes) and for Steam to restart when adding the storage of a new USB
TimeoutStartSec=420
# Do not kill Steam/the launched game when the script ends
KillMode=process
EOF
chmod 644 "$UNIT"

# Login-time service: boot into Game Mode with the USB left plugged in (there is no udev event to catch) — in Desktop Mode it ends quietly and does nothing
cat > "$BOOT_UNIT" <<'EOF'
[Unit]
Description=Launch Steam/compatdata game from trusted USB at login (Game Mode only)

[Service]
Type=oneshot
ExecStartPre=/bin/sleep 2
ExecStart=%h/.local/bin/steam-usb-launch.sh --boot
TimeoutStartSec=400
KillMode=process

[Install]
WantedBy=default.target
EOF
chmod 644 "$BOOT_UNIT"
systemctl --user daemon-reload
systemctl --user enable steam-usb-launch-boot.service >/dev/null 2>&1 || echo "Warning: failed to enable the login-time service (autorun at boot in Game Mode will not work, but plugging in a USB later still works)"

# 3) udev rule (file owned by root): only for external devices that have a filesystem in the allow-list
#    Line 1 = connected through USB (flash drive / USB-SATA / M.2 to USB / USB card reader)
#    Line 2 = SD card in the machine's built-in card reader slot (mmc of type SD; internal eMMC does not match)
tmp="$(mktemp)"
cat > "$tmp" <<EOF
ACTION=="add", SUBSYSTEM=="block", SUBSYSTEMS=="usb", ENV{ID_FS_USAGE}=="filesystem", ENV{ID_FS_TYPE}=="$FS_MATCH", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}="steam-usb-launch.service"
ACTION=="add", SUBSYSTEM=="block", SUBSYSTEMS=="mmc", ATTRS{type}=="SD", ENV{ID_FS_USAGE}=="filesystem", ENV{ID_FS_TYPE}=="$FS_MATCH", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}="steam-usb-launch.service"
EOF
sudo install -m 644 -o root -g root "$tmp" "$RULE"
rm -f "$tmp"
sudo udevadm control --reload

# 3b) standby/wake helper (runs as root) + a sudo rule for this helper only
#     The helper itself checks that the target is a whole external disk (USB/SD), never touches disks holding / /boot or swap, and only accepts the commands standby|wake
#     standby uses hdparm -y (ATA STANDBY IMMEDIATE over USB-SATA), from which the device wakes by itself on I/O, rather than sending a SCSI STOP UNIT
#     because some devices do not wake by themselves and then the game cannot read its files
tmp="$(mktemp)"
cat > "$tmp" <<'HELPER_EOF'
#!/bin/bash
# steam-usb-power: installed by install-autorun.sh (root-owned) — called through sudo -n from steam-usb-launch.sh
#   steam-usb-power standby /dev/DISK   sync + flush, then put the device into standby (still mounted)
#   steam-usb-power wake    /dev/DISK   do a real 1-block read to wake the device
set -u
PATH=/usr/sbin:/usr/bin:/sbin:/bin
act="${1:-}"; dev="${2:-}"
[[ "$act" == standby || "$act" == wake ]] || { echo "usage: $0 standby|wake /dev/DISK" >&2; exit 2; }
[[ "$dev" =~ ^/dev/(sd[a-z]{1,2}|mmcblk[0-9]{1,2}|nvme[0-9]{1,2}n[0-9]{1,2})$ ]] || { echo "Not a supported whole disk" >&2; exit 2; }
[[ -b "$dev" && "$(readlink -f "$dev")" == "$dev" ]] || exit 2
name="${dev##*/}"
props="$(udevadm info -q property -n "$dev" 2>/dev/null)" || exit 2
ext=0
grep -qx 'ID_BUS=usb' <<<"$props" && ext=1
grep -Eq '^(DEVPATH|ID_PATH)=.*(/usb[0-9]+/|-usb-)' <<<"$props" && ext=1
if grep -Eq '^DEVPATH=.*/mmc_host/' <<<"$props" && [[ "$(cat "/sys/block/$name/device/type" 2>/dev/null)" == "SD" ]]; then ext=1; fi
[[ $ext -eq 1 ]] || { echo "Not an external device" >&2; exit 3; }
# Never touch system disks (/, /boot*, swap)
if awk -v d="$dev" 'index($1,d)==1 && ($2=="/" || $2 ~ /^\/boot/) {f=1} END{exit !f}' /proc/mounts; then exit 3; fi
if awk -v d="$dev" 'index($1,d)==1 {f=1} END{exit !f}' /proc/swaps 2>/dev/null; then exit 3; fi
ok=0
if [[ "$act" == "standby" ]]; then
  sync
  blockdev --flushbufs "$dev" 2>/dev/null
  command -v hdparm >/dev/null 2>&1 && hdparm -y "$dev" >/dev/null 2>&1 && ok=1
else
  dd if="$dev" of=/dev/null bs=4096 count=1 skip=$((RANDOM % 64)) iflag=direct 2>/dev/null && ok=1
fi
[[ $ok -eq 1 ]]
HELPER_EOF
sudo install -m 755 -o root -g root -D "$tmp" "$HELPER"
cat > "$tmp" <<SUDOERS_EOF
# steam-usb-launch: lets user $(id -un) (uid $(id -u)) put external disks into standby/wake them through a single helper (the helper also checks the device itself as an extra layer)
# The user is referenced by uid (#number), not by name, so it works with any user name (names containing dots/dashes/leading digits/domains) without sudoers misinterpreting them
#$(id -u) ALL=(root) NOPASSWD: $HELPER standby /dev/*, $HELPER wake /dev/*
SUDOERS_EOF
if sudo visudo -cf "$tmp" >/dev/null 2>&1; then
  sudo install -m 440 -o root -g root "$tmp" "$SUDOERS"
else
  echo "Warning: failed to create the sudo rule (visudo check failed) — auto standby will only sync and will not issue a standby command"
fi
rm -f "$tmp"
have hdparm || echo "Warning: hdparm is not installed — standby by sync only (install hdparm and run the installer again to enable SSD standby)"

# The work that writes to the system is finished (steps 4-6 only write under $HOME/USB): on SteamOS, re-enable read-only first
# (done here rather than at the very end, because Game Mode may restart Steam/the terminal during step 6)
steamos_lock

echo
echo "Installation finished  script sha256: $(sha256sum "$BIN" | cut -d' ' -f1)"
echo

# 4) Automatic game-selection mode: automatically choose from Label=ID or compatdata/<number> on the USB
"$BIN" --default auto >/dev/null

# 5) Place a copy of the original (taken from the secure location) on this game USB first — so it can be verified as identical to the original; the next games do the same with: $BIN --provision
echo "== Placing a copy of steam-usb-launch.sh on this game USB =="
"$BIN" --provision "$PF_UUID" --yes || echo "Warning: failed to place the copy on the USB — try again: $BIN --provision"
echo

# 6) Trust the verified USB + add the USB's storage to Steam (if not already added) + launch the game immediately, no need to unplug/replug
echo "== Trusting the USB, adding the storage to Steam and launching the game immediately =="
echo "(If a new storage must be added, Steam will be shut down completely and reopened, then it waits for the new storage to finish loading, and only then launches the game)"
if STEAM_USB_PREAPPROVED="$PF_UUID" "$BIN" --setup; then
  echo "Done"
else
  echo "Installed successfully but failed to launch the game — try again: $BIN --setup   or see the cause: $BIN --diag   and: $BIN --log"
fi
echo
echo "Game Mode (CachyOS): switch to Game Mode and plug in the USB (or boot with it left plugged in) and the game launches by itself — Game Mode does not ask about trust (the next game USB that passes the check is trusted automatically)"
echo "Unplugging the USB while playing = the game is closed automatically (in both Desktop Mode and Game Mode; Steam stays open)"
echo "Auto standby: after the game is closed it goes to standby immediately (3-second delay so saving can finish; or when plugged in but not played) -> sync + put the SSD into standby without unmounting, so it can be pulled out without ejecting; launching the game again/activity = it wakes by itself (the disk that actually holds the game is detected automatically, not tied to a name/USB port)"
echo "Current auto standby setting: $("$BIN" --status 2>/dev/null | head -n1)"
echo "Status: $BIN --status    Standby/wake now: $BIN --park / --wake    Adjust the delay: $BIN --autopark off|<seconds>"
echo "Full eject when needed (close the game + sync + unmount + power off the device):  $BIN --eject"
echo "From now on, just plug in a trusted USB and the game launches by itself   View the log: journalctl --user -u steam-usb-launch.service -f"
echo "Steam games: the USB/SSD storage is added to Steam automatically, then launched by APPID (as before)"
echo "Non-Steam games (compatdata/<ID>): automatically creates the symlink  ~/.local/share/Steam/steamapps/compatdata/<ID>  ->  compatdata/<ID> on the SSD"
echo "  Unplug SSD/eject = remove the symlink (only symlinks created by the script are removed) ; plug in again = recreate it ; view/manage: $BIN --links | --link | --unlink"
echo "  Automatically creates the shortcut + sets Proton in the Steam Library (appid = compatdata folder number) ; edit the Target (.exe): $BIN --target <ID> \"path\" / $BIN --start-in <ID> \"path\"  or edit shortcuts.json on the USB/SSD (next to the copy of steam-usb-launch.sh)  (see: $BIN --shortcuts)"
echo "Optional extras (not required): kdialog or zenity = a dialog asking to approve a new USB on the Desktop, libnotify = Desktop notifications"
echo "To trust another USB:  $BIN --trust  (shows the list)  then  $BIN --trust <UUID|LABEL>"
echo "Uninstall everything (including removing programs the installer installed that are no longer used):  $0 --remove"
