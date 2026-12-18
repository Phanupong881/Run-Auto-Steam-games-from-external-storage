#!/usr/bin/env bash
# steam-usb-launch.sh (hardened version + dynamic + supports both Steam and non-Steam)
#
# Supports both:
#   1) Regular Steam games: steamapps/appmanifest_<APPID>.acf
#        -> automatically adds that media's storage (library) to Steam, then launches with steam://rungameid/<APPID>   (everything works as before)
#   2) Non-Steam games (non-Steam shortcuts) that have a prefix: compatdata/<number>
#      e.g. /run/media/$USER/4508340/steamapps/compatdata/2396002357 (at the media root, in a subfolder, or under steamapps)
#        -> creates a symlink  $STEAM_ROOT/steamapps/compatdata/<ID>  ->  the compatdata/<ID> folder on the media
#           (e.g. $HOME/.local/share/Steam/steamapps/compatdata/2396002357)
#        -> unplugging the media / eject = the symlink is removed (only symlinks created by the script itself; real data on the media is not touched)  plug in again = recreated
#        -> the game is launched with steam://rungameid/<64-bit game id> computed from the compatdata number: (ID<<32)|0x02000000
#           (no need to create a shortcut yourself: the script adds the shortcut + sets Proton in the Steam Library for you; the Target can be edited in shortcuts.json)
#
# Principle: a USB is touched only if its UUID is in the trust list that the user approved themselves
#          An unknown USB is never mounted, scanned or run in any way
#          (trust is always bound to the UUID, because a Label can be faked)

#
# Usage:
#   ./steam-usb-launch.sh [game name|ID]          launch a game (omitted = follow the default in games.conf, default value auto)
#   ./steam-usb-launch.sh --setup               trust the plugged-in USB (asks for confirmation), add the library to Steam, then launch the game immediately
#   ./steam-usb-launch.sh --preflight | --verify [name|ID] | --scan | --diag
#   ./steam-usb-launch.sh --trust [UUID|LABEL] | --untrust UUID | --trusted | --rebind UUID
#   ./steam-usb-launch.sh --list | --add name ID | --default auto|name|ID
#   ./steam-usb-launch.sh --provision [UUID|LABEL] [--yes] | --unprovision | --autotrust on|off | --strict on|off
#   ./steam-usb-launch.sh --link                create the compatdata symlinks of non-Steam games on trusted media right now (does not launch the game)
#   ./steam-usb-launch.sh --links               show the compatdata symlinks the script has created
#   ./steam-usb-launch.sh --unlink [UUID]       remove the compatdata symlinks the script has created (omitted = all; data on the media is not touched)
#   ./steam-usb-launch.sh --park | --wake | --eject [--force] | --status | --autopark on|off|seconds | --boot
#   (automatic) unplugging the USB while playing -> close the game + remove the compatdata symlinks ; after the game closes, standby (sync + standby) so it can be pulled out without eject
#   (automatic) every time the script starts, it also clears leftover symlinks of media that has already been unplugged
#   ./steam-usb-launch.sh --shortcuts           show shortcuts.json (the shortcut list + Target) and what the script has created in Steam
#   ./steam-usb-launch.sh --target ID "path"    edit the Target (.exe) of that shortcut (full path, or relative to drive_c)  ;  --edit-shortcuts = open the file to edit it yourself
#   ./steam-usb-launch.sh --approve-shortcuts   (optional) check + approve shortcuts.json on the SSD when approval mode is on (a file edited outside the script is not used until approved ; enable with shortcutsapproval=on in the config — by default no approval is needed)
#   ./steam-usb-launch.sh --start-in ID "path"  edit the Start in (starting folder) of that shortcut (empty = the .exe's folder)
#   Shortcut data is kept as separate JSON that travels with the media: shortcuts.json on the USB/SSD next to the copy of steam-usb-launch.sh  (per ID: Name, Target, Start in, Launch options, Proton, Disabled ; the old local files ~/.config/steam-usb-launch/shortcuts.conf|json are copied onto the SSD automatically)
#   ./steam-usb-launch.sh --unregister-steam    remove the compatdata symlinks, storage, shortcuts + Proton mappings the script added in Steam (install-autorun.sh --remove calls this)
#   (automatic) plugging in a new SSD that has compatdata/<ID> -> find the .exe in the prefix, record the Target in shortcuts.json, then create the shortcut + Proton in the Library
#               (Steam is closed temporarily the same way as when adding a storage; if a shortcut for that ID already exists its existing Exe is used, not overwritten; to disable the feature: conf shortcuts=off)
#   ./steam-usb-launch.sh --check               verify the script against GitHub (online) / the downloaded files (offline) and check the structure of shortcuts.json on the media
#   ./steam-usb-launch.sh --github-check block|warn|off   mismatch with GitHub = refuse to run (block, default) | warn and continue (warn) | no check (off)
#   (automatic) every time a game is launched: online = compare with GitHub ; offline = use the files the installer downloaded into the secure location as the reference ; shortcuts.json with a mismatching structure = that file is not used to create shortcuts
#   env: GH_CHECK=block|warn|off  GH_CHECK_TTL (seconds to remember the check result, default 900)  GH_REPO=user/repo  GH_REF=branch
#   env: SHORTCUT_MIN_ID (default 2147483648) = a compatdata number >= this value is treated as a non-Steam shortcut
#        ALLOWED_FS, GAME_MODE, STORAGE_WAIT, LAUNCH_DELAY, SYNC_EVERY, LAUNCH_VERIFY, LAUNCH_RETRIES, WATCH_INTERVAL

set -u

# Any user (not tied to deck): if $HOME is not set/has no folder (e.g. run through a service/cron), get the home directory from the system using the current user name
if [[ -z "${HOME:-}" || ! -d "${HOME:-}" ]]; then
  HOME="$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f6)"; export HOME
  [[ -n "$HOME" && -d "$HOME" ]] || { echo "Cannot find the home directory of user $(id -un)"; exit 1; }
fi
USER_NAME="$(id -un)"

# ---------- Find the Steam root for the current user ----------
if [[ -z "${STEAM_ROOT:-}" ]]; then
  for c in "${XDG_DATA_HOME:-$HOME/.local/share}/Steam" "$HOME/.local/share/Steam" "$HOME/.steam/steam" "$HOME/.steam/root"; do
    if [[ -f "$c/steamapps/libraryfolders.vdf" ]]; then STEAM_ROOT="$(realpath "$c")"; break; fi
  done
  STEAM_ROOT="${STEAM_ROOT:-${XDG_DATA_HOME:-$HOME/.local/share}/Steam}"
fi
VDF="$STEAM_ROOT/steamapps/libraryfolders.vdf"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/steam-usb-launch"
CONF="$CONF_DIR/games.conf"
TRUSTED="$CONF_DIR/trusted_uuids"
LINKS="$CONF_DIR/compat_links"                       # compatdata symlinks created by the script: UUID<TAB>ID<TAB>link<TAB>target
LINKS_LOCK="$CONF_DIR/compat_links.lock"
SHORTCUT_MIN_ID="${SHORTCUT_MIN_ID:-2147483648}"      # the appid of a non-Steam shortcut in Steam always has the highest bit set (>= 2^31)
ALLOWED_FS="${ALLOWED_FS:-ext4 btrfs xfs f2fs}"   # accepted filesystems (can be changed with env)
LOCK="${XDG_RUNTIME_DIR:-/tmp}/steam-usb-launch.lock"
DECLINED="${XDG_RUNTIME_DIR:-/tmp}/steam-usb-declined"   # USBs that were declined (cleared on reboot)

# ---------- Log to a file (view with: --log) ----------
LOGDIR="${XDG_STATE_HOME:-$HOME/.local/state}/steam-usb-launch"
LOGFILE="$LOGDIR/run.log"
mkdir -p "$LOGDIR" 2>/dev/null
[[ -f "$LOGFILE" && $(stat -c %s "$LOGFILE" 2>/dev/null || echo 0) -gt 524288 ]] && mv -f "$LOGFILE" "$LOGFILE.old" 2>/dev/null
dlog() { printf '%s [pid %s] %s\n' "$(date '+%F %T')" "$$" "$*" >> "$LOGFILE" 2>/dev/null; return 0; }
log() { dlog "$*"; echo "[steam-usb] $*"; return 0; }
notify() { if command -v notify-send >/dev/null 2>&1 && ! in_game_mode; then ( timeout 3 notify-send -t 5000 "Steam USB" "$*" >/dev/null 2>&1 & ) ; fi; return 0; }
logn() { log "$@"; notify "$@"; }
die() { log "$*"; [[ -n "${SETTLE_REF:-}" ]] && rm -f "$SETTLE_REF"; exit 1; }
die_n() { logn "$*"; [[ -n "${SETTLE_REF:-}" ]] && rm -f "$SETTLE_REF"; exit 1; }

# ---------- Game Mode (gamescope-session on CachyOS) ----------
in_game_mode() {
  case "${GAME_MODE:-auto}" in 1|yes|true) return 0 ;; 0|no|false) return 1 ;; esac
  pgrep -f 'gamescope-session' >/dev/null 2>&1 && return 0
  if pgrep -x 'gamescope|gamescope-wl' >/dev/null 2>&1 && pgrep -f '(^|/)steam .*-(steamdeck|gamepadui|steamos3)' >/dev/null 2>&1; then
    return 0
  fi
  return 1
}
wait_steam_ready() {
  local i
  pgrep -x steam >/dev/null && pgrep -f steamwebhelper >/dev/null && return 0
  for i in $(seq 1 360); do
    if pgrep -x steam >/dev/null && pgrep -f steamwebhelper >/dev/null; then sleep "${STEAM_READY_GRACE:-1}"; return 0; fi
    sleep 0.5
  done
  return 1
}
sysenv_get() { systemctl --user show-environment 2>/dev/null | sed -n "s/^$1=//p" | head -n1; }
import_sys_display() {
  local v val
  for v in DISPLAY WAYLAND_DISPLAY XAUTHORITY; do
    [[ -n "${!v:-}" ]] && continue
    val="$(sysenv_get "$v")"; [[ -n "$val" ]] && export "$v=$val"
  done
  return 0
}
wait_session() {
  local i
  [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && return 0
  in_game_mode && return 0
  pgrep -x steam >/dev/null && return 0
  dlog "session not ready yet (no DISPLAY, Game Mode/Steam not found) — waiting up to 150 seconds"
  for i in $(seq 1 150); do
    in_game_mode && { dlog "found Game Mode after waiting ${i}s"; return 0; }
    pgrep -x steam >/dev/null && { dlog "found Steam after waiting ${i}s"; return 0; }
    [[ -n "$(sysenv_get DISPLAY)$(sysenv_get WAYLAND_DISPLAY)" ]] && { import_sys_display; dlog "found DISPLAY in the systemd env after waiting ${i}s"; return 0; }
    sleep 1
  done
  return 1
}
import_steam_env() {
  local pid v val
  pid="$(pgrep -nx steam)" || pid=""
  if [[ -n "$pid" && -r "/proc/$pid/environ" ]]; then
    while IFS='=' read -r v val; do
      [[ -n "$v" ]] || continue
      case "$v" in
        DISPLAY|WAYLAND_DISPLAY|XAUTHORITY|XDG_RUNTIME_DIR|DBUS_SESSION_BUS_ADDRESS|XDG_SESSION_TYPE|XDG_CURRENT_DESKTOP|SteamGamepadUI|STEAM_*|GAMESCOPE_*)
          [[ -n "${!v:-}" && "${1:-}" != force ]] || export "$v=$val" ;;
      esac
    done < <(tr '\0' '\n' < "/proc/$pid/environ")
  fi
  if [[ -z "${DISPLAY:-}" ]]; then
    local x
    for x in /tmp/.X11-unix/X0 /tmp/.X11-unix/X1; do [[ -S "$x" ]] && { export DISPLAY=":${x##*/X}"; break; }; done
  fi
  dlog "import_steam_env: steam_pid=${pid:-none} DISPLAY=${DISPLAY:-} WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-} XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-}"
  return 0
}

# ---------- Validate input formats ----------
is_appid() { [[ "$1" =~ ^[0-9]{1,20}$ ]]; }
is_name()  { [[ "$1" =~ ^[A-Za-z0-9_.-]{1,64}$ ]]; }
is_uuid()  { [[ "$1" =~ ^[A-Fa-f0-9-]{4,64}$ ]]; }
is_key()   { [[ "$1" =~ ^[[:print:]]{1,64}$ ]]; }
clean()    { printf '%s' "$1" | tr -cd '[:alnum:] ._-' | cut -c1-60; }
fs_ok()    { [[ " $ALLOWED_FS " == *" $1 "* ]]; }
is_shortcut_id() { [[ "$1" =~ ^[0-9]{1,10}$ ]] && (( 10#$1 >= SHORTCUT_MIN_ID && 10#$1 <= 4294967295 )); }
shortcut_gameid() { printf '%u' $(( (10#$1 << 32) | 0x02000000 )); }   # shortcut appid -> the 64-bit game id that steam://rungameid/ requires

# ---------- Config files ----------
mkdir -p "$CONF_DIR" && chmod 700 "$CONF_DIR"
if [[ ! -f "$CONF" ]]; then
  cat > "$CONF" <<'EOF'
# Format: name=ID  (optional — the script finds games on trusted USBs by itself from appmanifest and compatdata/<number>)
default=auto
autotrust=on
EOF
fi
[[ -f "$TRUSTED" ]] || { echo "# UUIDs of approved USBs (manage with --trust / --untrust)" > "$TRUSTED"; }
chmod 600 "$CONF" "$TRUSTED"

conf_get() { awk -F= -v k="$1" 'tolower($1)==tolower(k){sub(/^[^=]*=/,""); print; exit}' "$CONF"; }
conf_set() {
  local tmp; tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")" || return 1
  awk -F= -v k="$1" -v v="$2" 'BEGIN{d=0} tolower($1)==tolower(k){print k"="v; d=1; next} {print} END{if(!d) print k"="v}' "$CONF" > "$tmp" \
    && mv "$tmp" "$CONF" && chmod 600 "$CONF"
}
is_trusted() { awk -v u="$1" '$1==u{f=1} END{exit !f}' "$TRUSTED"; }

# ---------- USB helper functions ----------
ext_bus() {
  local dev="$1" props disk t
  props="$(udevadm info -q property -n "$dev" 2>/dev/null)" || return 1
  if grep -qx 'ID_BUS=usb' <<<"$props" || grep -Eq '^(DEVPATH|ID_PATH)=.*(/usb[0-9]+/|-usb-)' <<<"$props"; then
    echo usb; return 0
  fi
  if grep -Eq '^DEVPATH=.*/mmc_host/' <<<"$props"; then
    disk="$(lsblk -dno PKNAME "$dev" 2>/dev/null | head -n1)"; [[ -n "$disk" ]] || disk="${dev##*/}"
    t="$(cat "/sys/block/$disk/device/type" 2>/dev/null)"
    [[ "$t" == "SD" ]] && { echo sd; return 0; }
  fi
  return 1
}
is_ext_dev() { ext_bus "$1" >/dev/null; }
usb_parts() {
  local dev fst uid
  while read -r dev fst uid; do
    [[ -n "$fst" && -n "$uid" ]] || continue
    is_ext_dev "$dev" || continue
    echo "$dev"
  done < <(lsblk -pnlo NAME,FSTYPE,UUID 2>/dev/null)
}
dev_info() { printf '%s  %s  %s  %s' "$(lsblk -dno UUID "$1")" "$(lsblk -dno FSTYPE "$1")" "$(lsblk -dno SIZE "$1")" "$(clean "$(lsblk -dno LABEL "$1")")"; }

# ---------- Find compatdata/<number> on the media ----------
compatdata_dirs() {   # $1=mount point -> print the real compatdata folder paths on that media (does not follow symlinks outside the media)
  local mp_real cd r
  mp_real="$(realpath -e "$1" 2>/dev/null)" || return 0
  for cd in \
    "$mp_real/compatdata" \
    "$mp_real"/*/compatdata \
    "$mp_real"/*/*/compatdata \
    "$mp_real/steamapps/compatdata" \
    "$mp_real"/*/steamapps/compatdata \
    "$mp_real"/*/*/steamapps/compatdata
  do
    [[ -d "$cd" && ! -L "$cd" ]] || continue
    r="$(realpath -e "$cd" 2>/dev/null)" || continue
    [[ "$r" == "$mp_real"/* ]] && echo "$r"
  done | sort -u
  return 0
}
compat_game_name() {   # $1=path of the compatdata/<id> folder $2=id -> the game name readable from the prefix, or a default name
  local pdir="$1" id="$2" n=""
  if [[ -f "$pdir/pfx/drive_c/users/steamuser/Desktop/game_name.txt" ]]; then
    n="$(head -n1 "$pdir/pfx/drive_c/users/steamuser/Desktop/game_name.txt" 2>/dev/null || true)"
  fi
  n="$(clean "$n")"
  [[ -n "$n" ]] && { echo "$n"; return 0; }
  echo "compatdata-$id"
}

# ---------- Unplugging the USB = leaving the game ----------
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
cd / 2>/dev/null || true
WATCH_INTERVAL="${WATCH_INTERVAL:-2}"
AUTOPARK_DEFAULT=3
if [[ "$(conf_get autopark)" == "180" ]]; then conf_set autopark "$AUTOPARK_DEFAULT" && dlog "migrated the old autopark value 180 -> $AUTOPARK_DEFAULT seconds"; fi
# >>> compat-links
# ---------- non-Steam: symlink compatdata/<ID> on the media -> $STEAM_ROOT/steamapps/compatdata/<ID> ----------
# Steam launches a non-Steam shortcut and looks for the prefix at $STEAM_ROOT/steamapps/compatdata/<ID>, but the real prefix is on the SSD, so a symlink is made for it
# and removed when the media is unplugged (so no dangling link is left/Steam does not create an empty prefix over it)
# Safety: only touches symlinks that point to a recorded target; never deletes a real folder that has data; never overwrites someone else's symlink
link_recorded() { awk -F'\t' -v l="$1" '$3==l{f=1} END{exit !f}' "$LINKS" 2>/dev/null; }
link_record() {   # $1=uuid $2=id $3=link $4=target
  local tmp
  tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")" || return 1
  { [[ -f "$LINKS" ]] && awk -F'\t' -v l="$3" '$3!=l' "$LINKS"; printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; } > "$tmp" \
    && mv "$tmp" "$LINKS" && chmod 600 "$LINKS"
}
link_compat() {   # $1=uuid $2=ID $3=the real compatdata/<ID> folder on the media ; 0 = a correct link exists and is ready
  local uuid="$1" id="$2" target="$3" dir link rc
  is_appid "$id" || return 1
  [[ -d "$target" && ! -L "$target" ]] || return 1
  [[ -d "$STEAM_ROOT/steamapps" ]] || { dlog "link: $STEAM_ROOT/steamapps not found — skipping creating link $id"; return 1; }
  dir="$STEAM_ROOT/steamapps/compatdata"; link="$dir/$id"
  mkdir -p "$dir" 2>/dev/null || return 1
  (
    flock -w 10 200 || exit 1
    if [[ -L "$link" ]]; then
      cur="$(readlink "$link")"
      if [[ "$cur" == "$target" ]]; then
        :   # already correct
      elif link_recorded "$link" || [[ ! -e "$link" ]]; then
        rm -f -- "$link" && ln -s -- "$target" "$link" || exit 1   # an old link from the script/a dangling link whose target is gone -> repoint it
        log "updated compatdata link $id -> $target"
      else
        logn "not creating compatdata link $id: $link is another symlink pointing to $cur (move/remove it yourself if you want it to point to $target)"; exit 2
      fi
    elif [[ -e "$link" ]]; then
      if [[ -d "$link" ]] && rmdir -- "$link" 2>/dev/null; then   # empty folder (e.g. left behind by Steam) -> can be replaced
        ln -s -- "$target" "$link" || exit 1
        log "created compatdata link $id -> $target (replacing an empty folder)"
      else
        logn "not creating compatdata link $id: $link is a real folder/file that has data (it will not be overwritten) — move or remove it yourself if you want to use the prefix on the media"; exit 3
      fi
    else
      ln -s -- "$target" "$link" || exit 1
      log "created compatdata link $id -> $target"
    fi
    link_record "$uuid" "$id" "$link" "$target"
  ) 200>"$LINKS_LOCK"
  rc=$?
  [[ $rc -eq 0 ]] || dlog "link: failed to create link $id (rc=$rc)"
  return $rc
}
unlink_compat() {   # $1=UUID (empty = all entries) ; remove the symlinks the script created (only those still pointing to the original target), then remove the entries
  [[ -s "$LINKS" ]] || return 0
  (
    flock -w 10 200 || exit 1
    tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")" || exit 1
    while IFS=$'\t' read -r u id link target; do
      [[ -n "$link" ]] || continue
      if [[ -z "$1" || "$u" == "$1" ]]; then
        if [[ -L "$link" && "$(readlink "$link")" == "$target" ]]; then
          rm -f -- "$link" && log "removed compatdata link $id (media unplugged/removal requested)"
        fi
      else
        printf '%s\t%s\t%s\t%s\n' "$u" "$id" "$link" "$target" >> "$tmp"
      fi
    done < "$LINKS"
    mv "$tmp" "$LINKS" && chmod 600 "$LINKS"
  ) 200>"$LINKS_LOCK"
  return 0
}
clean_stale_links() {   # remove links of media that was already unplugged but left behind (unplugged while no watcher was running/machine shut down) — called every time the script starts
  [[ -s "$LINKS" ]] || return 0
  local u id link target gone=" "
  while IFS=$'\t' read -r u id link target; do
    [[ -n "$u" ]] || continue
    [[ -e "${BYUUID:-/dev/disk/by-uuid}/$u" ]] && continue   # still plugged in (checked from by-uuid, does not touch the disk, does not wake the SSD)
    [[ "$gone" == *" $u "* ]] && continue
    gone+="$u "
    dlog "link: media UUID $u has been unplugged — clearing the leftover link"
    unlink_compat "$u"
  done < "$LINKS"
  return 0
}
# <<< compat-links
# >>> shortcuts
# ---------- non-Steam: automatically create/update shortcuts in the Steam Library (the Target is easy to edit in shortcuts.json) ----------
# Plug in an SSD that has compatdata/<ID> (ID >= SHORTCUT_MIN_ID) -> the script adds a shortcut (appid = ID) to Steam's shortcuts.vdf
#   and also sets Proton in config.vdf (CompatToolMapping) ; the ID is the same number as the compatdata folder, so the prefix on the SSD is used directly
# The Target (.exe) is auto-detected from the prefix and recorded in shortcuts.json — you can edit the Target in that file directly (or --target ID "path")
#   If a shortcut for this ID already exists in Steam, its existing Exe is used and not overwritten
# Steam must be closed while the files are edited (uses the same procedure as adding a storage) and this is done only when something really needs to change
# When the SSD is unplugged, the shortcut is not removed from the Library (remove it yourself in Steam or uninstall with install-autorun.sh --remove)
SC_APPROVED="$CONF_DIR/shortcuts.approved"        # hashes (sha256) of shortcuts.json files that were approved — a file on the USB/SSD whose hash does not match is not used until --approve-shortcuts
SHORTCUTS_LOCAL="$CONF_DIR/shortcuts.json"      # previous-generation file (local to the machine) — used only as a source to copy values onto the media
SHORTCUTS_OLD="$CONF_DIR/shortcuts.conf"        # old-format file (INI) — converted to JSON automatically, once
SHORTCUTS="$SHORTCUTS_LOCAL"                    # the real path is decided per media (sc_file_for): shortcuts.json lives on the USB/SSD next to the copy of steam-usb-launch.sh
SC_CREATED="$CONF_DIR/created_shortcuts"       # ID<TAB>shortcut(0/1)<TAB>proton-mapping(0/1) : what the script created itself (used on removal)
DEFAULT_PROTON="${DEFAULT_PROTON:-proton_experimental}"
NEED_SC=0; SC_SPEC_FILE=""
SC_NAME=""; SC_EXE=""; SC_DIR=""; SC_DIRX=0; SC_OPT=""; SC_PROTON=""
declare -A SC_EXISTING=()
declare -A SC_EXISTING_SD=()
declare -A SC_APPR=()   # result of the shortcuts.json approval check per file (this run)
declare -A SC_RESETCHK=()   # shortcuts.json files already checked for whether they are the GitHub example (this run)
declare -A SC_VCACHE=()   # result of the shortcuts.json structure check per file (this run)

sc_py() {   # sc_py check|apply|list|remove STEAM_ROOT SPEC|- [CREATED_FILE]
  SC_BAKDIR="$CONF_DIR/backup" python3 -I - "$@" <<'PY'
import os, re, sys, struct, time, shutil

mode = sys.argv[1]
root = sys.argv[2]
arg3 = sys.argv[3] if len(sys.argv) > 3 else "-"
created_path = sys.argv[4] if len(sys.argv) > 4 else ""
bakdir = os.environ.get("SC_BAKDIR", "")
PROTON_RE = re.compile(r'^[A-Za-z0-9._+-]{1,64}$')

def fail(msg, code=2):
    print(msg)
    sys.exit(code)

# ---------- binary VDF (shortcuts.vdf) ----------
def parse_obj(b, i):
    items = []
    while True:
        t = b[i]; i += 1
        if t == 8:
            return items, i
        j = b.index(b"\0", i); key = b[i:j]; i = j + 1
        if t == 0:
            sub, i = parse_obj(b, i); items.append((0, key, sub))
        elif t == 1:
            j = b.index(b"\0", i); items.append((1, key, b[i:j])); i = j + 1
        elif t == 2:
            items.append((2, key, struct.unpack_from("<I", b, i)[0])); i += 4
        else:
            raise ValueError("unsupported type %d" % t)

def dump_obj(items):
    out = bytearray()
    for t, k, v in items:
        out.append(t); out += k + b"\0"
        if t == 0: out += dump_obj(v)
        elif t == 1: out += v + b"\0"
        else: out += struct.pack("<I", v)
    out.append(8)
    return bytes(out)

def load_shortcuts(path):
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return [(0, b"shortcuts", [])]
    b = open(path, "rb").read()
    items, _ = parse_obj(b, 0)
    if not items or items[0][1].lower() != b"shortcuts" or items[0][0] != 0:
        raise ValueError("unexpected shortcuts.vdf layout")
    return items

def userdata_dir():
    ud = os.path.join(root, "userdata")
    if not os.path.isdir(ud): return None
    ids = [d for d in os.listdir(ud) if d.isdigit() and d != "0" and os.path.isdir(os.path.join(ud, d, "config"))]
    if not ids: return None
    forced = os.environ.get("STEAM_USERID", "")
    if forced in ids: return os.path.join(ud, forced)
    try:
        s = open(os.path.join(root, "config", "loginusers.vdf"), encoding="utf-8", errors="replace").read()
        for m in re.finditer(r'"(\d{17})"\s*\{(.*?)\n\t\}', s, re.S):
            if re.search(r'"MostRecent"\s+"1"', m.group(2)):
                acc = str(int(m.group(1)) - 76561197960265728)
                if acc in ids: return os.path.join(ud, acc)
    except Exception:
        pass
    ids.sort(key=lambda d: os.path.getmtime(os.path.join(ud, d, "config")), reverse=True)
    return os.path.join(ud, ids[0])

def unq(b):
    s = b.decode("utf-8", "replace") if isinstance(b, bytes) else b
    return s[1:-1] if len(s) >= 2 and s[0] == '"' and s[-1] == '"' else s

def ffind(fields, name):
    for i, (t, k, v) in enumerate(fields):
        if k.lower() == name: return i
    return -1

def fset(fields, name, canon, t, v):
    i = ffind(fields, name)
    if i >= 0:
        fields[i] = (t, fields[i][1], v)
    else:
        fields.append((t, canon, v))

def entry_appid(e):
    i = ffind(e[2], b"appid")
    return e[2][i][2] if i >= 0 and e[2][i][0] == 2 else None

def new_entry(sp, sd):
    return [(2, b"appid", sp["id"]), (1, b"AppName", sp["name"].encode()),
            (1, b"Exe", ('"%s"' % sp["exe"]).encode()), (1, b"StartDir", ('"%s"' % sd).encode()),
            (1, b"icon", b""), (1, b"ShortcutPath", b""), (1, b"LaunchOptions", sp["opt"].encode()),
            (2, b"IsHidden", 0), (2, b"AllowDesktopConfig", 1), (2, b"AllowOverlay", 1),
            (2, b"OpenVR", 0), (2, b"Devkit", 0), (1, b"DevkitGameID", b""),
            (2, b"DevkitOverrideAppID", 0), (2, b"LastPlayTime", 0), (1, b"FlatpakAppID", b""),
            (0, b"tags", [])]

def sync_entry(shorts, sp, do):
    """Returns (the items that changed, whether it was newly created)"""
    sd = sp["sd"] or os.path.dirname(sp["exe"])
    target = None
    for e in shorts:
        if entry_appid(e) == sp["id"]:
            target = e; break
    if target is None:
        if do:
            keys = [int(e[1]) for e in shorts if e[1].isdigit()]
            shorts.append((0, str(max(keys) + 1 if keys else 0).encode(), new_entry(sp, sd)))
        return ["add"], True
    f = target[2]; ch = []
    i = ffind(f, b"exe")
    exe_changed = (i < 0) or unq(f[i][2]) != sp["exe"]
    if exe_changed:
        ch.append("exe")
        if do: fset(f, b"exe", b"Exe", 1, ('"%s"' % sp["exe"]).encode())
    j = ffind(f, b"startdir")
    cur_sd = unq(f[j][2]).rstrip("/") if j >= 0 else None
    if exe_changed or (sp["sdx"] and cur_sd != sd.rstrip("/")):
        if cur_sd != sd.rstrip("/"):
            ch.append("startdir")
            if do: fset(f, b"startdir", b"StartDir", 1, ('"%s"' % sd).encode())
    if sp["opt"]:
        k = ffind(f, b"launchoptions")
        cur = f[k][2].decode("utf-8", "replace") if k >= 0 else None
        if cur != sp["opt"]:
            ch.append("options")
            if do: fset(f, b"launchoptions", b"LaunchOptions", 1, sp["opt"].encode())
    return ch, False

# ---------- text VDF (config.vdf) ----------
def find_close(s, o):
    depth = 0; i = o; inq = False
    while i < len(s):
        c = s[i]
        if inq:
            if c == "\\": i += 1
            elif c == '"': inq = False
        else:
            if c == '"': inq = True
            elif c == "{": depth += 1
            elif c == "}":
                depth -= 1
                if depth == 0: return i
        i += 1
    return -1

def block(s, name, lo, hi):
    m = re.compile(r'"%s"\s*\{' % re.escape(name), re.I).search(s, lo, hi)
    if not m: return None
    o = m.end() - 1
    c = find_close(s, o)
    return (o, c) if c > 0 else None

def steam_block(s):
    r = block(s, "Software", 0, len(s))
    if not r: return None
    v = block(s, "Valve", r[0], r[1])
    if not v: return None
    return block(s, "Steam", v[0], v[1])

def mapping_has(s, sid):
    st = steam_block(s)
    if not st: return False
    m = block(s, "CompatToolMapping", st[0], st[1])
    return bool(m and re.search(r'"%d"\s*\{' % sid, s[m[0]:m[1]]))

def add_mapping(s, sid, proton):
    st = steam_block(s)
    if not st: return None
    def ent(ind):
        return '%s"%d"\n%s{\n%s\t"name"\t\t"%s"\n%s\t"config"\t\t""\n%s\t"priority"\t\t"250"\n%s}\n' % (ind, sid, ind, ind, proton, ind, ind, ind)
    m = block(s, "CompatToolMapping", st[0], st[1])
    if m:
        c = m[1]; ls = s.rfind("\n", 0, c) + 1
        if s[ls:c].strip() == "":
            return s[:ls] + ent(s[ls:c] + "\t") + s[ls:]
        return s[:c] + "\n" + ent("\t") + s[c:]
    c = st[1]; ls = s.rfind("\n", 0, c) + 1
    if s[ls:c].strip() == "":
        ind = s[ls:c]
        blk = '%s\t"CompatToolMapping"\n%s\t{\n%s%s\t}\n' % (ind, ind, ent(ind + "\t\t"), ind)
        return s[:ls] + blk + s[ls:]
    blk = '\t"CompatToolMapping"\n\t{\n%s\t}\n' % ent("\t\t")
    return s[:c] + "\n" + blk + s[c:]

def remove_mapping(s, sid):
    st = steam_block(s)
    if not st: return s, False
    m = block(s, "CompatToolMapping", st[0], st[1])
    if not m: return s, False
    mm = re.compile(r'"%d"\s*\{' % sid).search(s, m[0], m[1])
    if not mm: return s, False
    c = find_close(s, mm.end() - 1)
    ls = s.rfind("\n", 0, mm.start()) + 1
    le = s.find("\n", c) + 1
    if le == 0: le = len(s)
    return s[:ls] + s[le:], True

# ---------- Helper files ----------
def backup(path):
    if not bakdir or not os.path.exists(path): return
    os.makedirs(bakdir, exist_ok=True)
    base = os.path.basename(path)
    shutil.copy2(path, os.path.join(bakdir, base + "." + time.strftime("%Y%m%d-%H%M%S")))
    old = sorted(f for f in os.listdir(bakdir) if f.startswith(base + "."))
    for f in old[:-5]:
        os.remove(os.path.join(bakdir, f))

def write_atomic(path, data):
    tmp = path + ".usb-tmp"
    with open(tmp, "wb") as fh:
        fh.write(data); fh.flush(); os.fsync(fh.fileno())
    try: shutil.copymode(path, tmp)
    except OSError: pass
    os.replace(tmp, path)

def load_spec():
    spec = []
    for line in open(arg3, encoding="utf-8"):
        p = line.rstrip("\n").split("\t")
        p += [""] * (7 - len(p))
        sid, name, exe, sd, sdx, opt, proton = p[:7]
        if not sid.isdigit() or not exe: continue
        if not PROTON_RE.match(proton or ""): proton = "proton_experimental"
        spec.append(dict(id=int(sid), name=name or ("compatdata-" + sid), exe=exe, sd=sd, sdx=(sdx == "1"), opt=opt, proton=proton))
    return spec

def read_created():
    d = {}
    if created_path and os.path.exists(created_path):
        for line in open(created_path, encoding="utf-8"):
            p = line.rstrip("\n").split("\t")
            if len(p) >= 3 and p[0].isdigit(): d[int(p[0])] = [p[1] == "1", p[2] == "1"]
    return d

def write_created(d):
    if not created_path: return
    if not d:
        if os.path.exists(created_path): os.remove(created_path)
        return
    with open(created_path, "w", encoding="utf-8") as fh:
        for k in sorted(d):
            fh.write("%d\t%d\t%d\n" % (k, 1 if d[k][0] else 0, 1 if d[k][1] else 0))
    os.chmod(created_path, 0o600)

# ---------- main ----------
ud = userdata_dir()
if ud is None:
    fail("no-userdata: Steam userdata not found (log in to Steam at least once first)", 4)
sc_path = os.path.join(ud, "config", "shortcuts.vdf")
cfg_path = os.path.join(root, "config", "config.vdf")
try:
    items = load_shortcuts(sc_path)
except Exception as ex:
    fail("parse-error: cannot read shortcuts.vdf (%s) — file not touched" % ex, 2)
shorts = items[0][2]

if mode == "list":
    for e in shorts:
        a = entry_appid(e)
        if a is None: continue
        f = e[2]
        i = ffind(f, b"exe"); j = ffind(f, b"startdir"); k = ffind(f, b"appname")
        exe = unq(f[i][2]) if i >= 0 else ""
        sd = unq(f[j][2]) if j >= 0 else ""
        nm = f[k][2].decode("utf-8", "replace") if k >= 0 else ""
        print("\x1f".join([str(a)] + [x.replace("\x1f", " ").replace("\n", " ") for x in (exe, sd, nm)]))
    sys.exit(0)

if mode == "remove":
    created = read_created()
    if not created: sys.exit(0)
    changed = False
    keep = []
    for e in shorts:
        a = entry_appid(e)
        if a in created and created[a][0]:
            changed = True
            print("%d shortcut removed" % a)
        else:
            keep.append(e)
    if changed:
        shorts[:] = keep
        backup(sc_path)
        write_atomic(sc_path, dump_obj(items))
    if os.path.exists(cfg_path) and any(v[1] for v in created.values()):
        s = open(cfg_path, encoding="utf-8").read(); s0 = s
        for k, v in created.items():
            if v[1]:
                s, ok = remove_mapping(s, k)
                if ok: print("%d mapping removed" % k)
        if s != s0:
            backup(cfg_path)
            write_atomic(cfg_path, s.encode("utf-8"))
    write_created({})
    sys.exit(0)

spec = load_spec()
cfg = None
if os.path.exists(cfg_path):
    cfg = open(cfg_path, encoding="utf-8").read()
changes = []
added = {}
for sp in spec:
    ch, was_added = sync_entry(shorts, sp, mode == "apply")
    for c in ch: changes.append("%d shortcut %s" % (sp["id"], c))
    if was_added: added[sp["id"]] = True
    if cfg is not None and not mapping_has(cfg, sp["id"]):
        changes.append("%d proton-mapping %s" % (sp["id"], sp["proton"]))

if mode == "check":
    for c in changes: print(c)
    sys.exit(10 if changes else 0)

# mode == apply
rc = 0
if any(" shortcut " in c for c in changes):
    os.makedirs(os.path.dirname(sc_path), exist_ok=True)
    backup(sc_path)
    write_atomic(sc_path, dump_obj(items))
    for c in changes:
        if " shortcut " in c: print(c)
created = read_created()
map_added = set()
if cfg is None:
    print("no-config: config.vdf not found — cannot set Proton for the shortcut (set it yourself in Steam: Properties > Compatibility)")
    rc = 3
else:
    s = cfg
    for sp in spec:
        if mapping_has(s, sp["id"]): continue
        ns = add_mapping(s, sp["id"], sp["proton"])
        if ns is None:
            print("no-steam-block: config.vdf has no Steam section — cannot set Proton for %d" % sp["id"]); rc = 3; continue
        s = ns; map_added.add(sp["id"])
        print("%d proton-mapping %s" % (sp["id"], sp["proton"]))
    if s != cfg:
        backup(cfg_path)
        write_atomic(cfg_path, s.encode("utf-8"))
for sid in set(added) | map_added:
    cur = created.get(sid, [False, False])
    created[sid] = [cur[0] or added.get(sid, False), cur[1] or (sid in map_added)]
write_created(created)
sys.exit(rc)
PY
}

SC_FS=$'\x1f'   # field separator when reading the list from JSON (not whitespace, so empty fields are not collapsed)
sc_json() {   # works on the $SHORTCUTS file: get ID | add ID NAME TARGET STARTIN OPTIONS PROTON | set ID FIELD VALUE | import ID SRC.json | migrate
  python3 -I - "$SHORTCUTS" "$SHORTCUTS_OLD" "$SC_APPROVED" "$@" <<'PY'
import hashlib, json, os, re, sys

try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass

path, old, approved, mode = sys.argv[1:5]
args = sys.argv[5:]
FS = "\x1f"
BAD = re.compile(r'[\t\r\n"]')
HEADER = ("Shortcuts that the script creates in the Steam Library (non-Steam games / .exe via Proton) — this file lives on the USB/SSD next to the copy of steam-usb-launch.sh, so it moves with that SSD; keys in shortcuts = the compatdata/<ID> folder number. "
          "Edit Target / Start in freely, then plug the SSD in again (or run steam-usb-launch.sh while the SSD is plugged in) and Steam will be restarted once to update. "
          "Name: the name shown in the Library (used at first creation; it can be changed later in Steam and will not be overwritten). "
          "Target: the full path of the .exe, or a short path relative to drive_c, e.g. Program Files/GameDir/Launcher.exe (Windows-style paths starting with C:/ are also accepted); it must be an .exe and must be inside this ID's prefix (you can use ~ or $HOME instead of /home/<user> ; a path starting with another user/machine but of the form .../steamapps/compatdata/<ID>/... is converted to this machine's path automatically). "
          "Start in: the game's starting folder; it must match the .exe's folder (empty = the .exe's folder). "
          "Launch options: empty = leave the value set in Steam untouched. "
          "Proton: empty = proton_experimental (e.g. proton_9, GE-Proton9-20); used at creation, it does not overwrite a choice already made in Steam. "
          "Disabled: true = do not create/update the shortcut for this ID.")
NORM = {"name": "Name", "target": "Target", "startin": "Start in", "startdir": "Start in",
        "options": "Launch options", "launchoptions": "Launch options",
        "proton": "Proton", "disabled": "Disabled"}

def canon(k):
    return NORM.get(re.sub(r"[\s_]+", "", str(k).lower()))

def fail(msg, code=2):
    print(msg)
    sys.exit(code)

def truthy(v):
    return v is True or str(v).strip().lower() in ("1", "yes", "true", "on")

def load():
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return {"_comment": HEADER, "shortcuts": {}}
    try:
        with open(path, encoding="utf-8") as fh:
            d = json.load(fh)
    except Exception as ex:
        fail("cannot read %s (invalid JSON: %s)" % (path, ex))
    if not isinstance(d, dict) or not isinstance(d.get("shortcuts"), dict):
        fail('%s must contain a "shortcuts" object' % path)
    return d

def fhash(p):
    try:
        with open(p, "rb") as fh:
            return hashlib.sha256(fh.read()).hexdigest()
    except Exception:
        return None

def approved_set():
    hs = []
    try:
        with open(approved, encoding="utf-8") as fh:
            for line in fh:
                t = line.split()
                if t and not t[0].startswith("#"):
                    hs.append(t[0])
    except Exception:
        pass
    return hs

def record(h):   # record the hash of a shortcuts.json that the user/script has approved (kept on this machine, not on the USB/SSD)
    hs = approved_set()
    if h in hs:
        return
    hs.append(h)
    hs = hs[-300:]
    os.makedirs(os.path.dirname(approved) or ".", exist_ok=True)
    tmp = approved + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write("# sha256 of approved shortcuts.json files (managed with steam-usb-launch.sh --approve-shortcuts)\n")
        fh.write("\n".join(hs) + "\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, approved)

SAFE_WRAP = {"gamemoderun", "mangohud", "gamescope"}
BAD_ENV = re.compile(r"^(LD_|PATH$|BASH|ENV$|IFS$|SHELL$|PYTHON|PERL|RUBY|NODE_|GCONV|HOSTALIASES|SDL_DYNAMIC_API|"
                     r"WINELOADER|WINESERVER|WINEDLLPATH|VK_|LIBGL_|__EGL|XDG_|HOME$|LOCPATH|NLSPATH|MALLOC|GLIBC|STEAM_COMPAT_TOOL)", re.I)

def opts_problem(o):   # None = safe, otherwise return the reason (Launch options are run through a shell by Steam, so only safe forms are allowed)
    o = o or ""
    if not o.strip():
        return None
    if len(o) > 300:
        return "longer than 300 characters"
    toks = o.split()
    pre = toks[:toks.index("%command%")] if "%command%" in toks else []
    post = toks[len(pre) + 1:] if "%command%" in toks else toks
    if toks.count("%command%") > 1:
        return "contains more than one %command%"
    seen_wrap = False
    for t in pre:
        if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_.,:+@=-]*", t):
            if BAD_ENV.match(t.split("=", 1)[0]):
                return "variable %s is not allowed" % t.split("=", 1)[0]
        elif t in SAFE_WRAP:
            seen_wrap = True
        elif seen_wrap and re.fullmatch(r"[A-Za-z0-9_.,:+@-]+", t):
            pass
        else:
            return "the part before %%command%% is not allowed: %s (only VAR=value and gamemoderun/mangohud/gamescope are allowed)" % t
    for t in post:
        if not re.fullmatch(r"[A-Za-z0-9_.,:/+@=-]+", t) or ".." in t.split("/"):
            return "argument not allowed: %s" % t
    return None

def save(d, force=False):
    pre = fhash(path) if os.path.exists(path) else None
    pre_ok = force or pre is None or pre in approved_set() or os.path.getsize(path) == 0
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(d, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
        fh.flush()
        os.fsync(fh.fileno())
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)
    if pre_ok:   # approve only if the file passed approval before the edit — so the script's own edits cannot approve something someone else secretly modified
        try:
            record(fhash(path))
        except Exception:
            pass

def entry_of(d, sid):
    e = d["shortcuts"].get(sid)
    return e if isinstance(e, dict) else None

def field(e, name):
    for k, v in e.items():
        if canon(k) == name:
            return v
    return None

def setfield(e, name, value):
    for k in list(e):
        if canon(k) == name:
            e[k] = value
            return
    e[name] = value

def new_entry(name, target, startin, opts, proton):
    return {"Name": name, "Target": target, "Start in": startin,
            "Launch options": opts, "Proton": proton, "Disabled": False}

if mode == "get":
    d = load()
    e = entry_of(d, args[0])
    if e is None:
        sys.exit(1)
    def s(name):
        v = field(e, name)
        return "" if v is None else str(v)
    tgt, sd = s("Target").strip(), s("Start in").strip()
    if BAD.search(tgt) or BAD.search(sd):
        fail('Target/Start in in %s contains forbidden characters (tab, newline or the " character)' % path, 3)
    name = BAD.sub("", s("Name")).strip()
    opts = re.sub(r"[\t\r\n]", "", s("Launch options"))
    why = opts_problem(opts)
    if why:
        fail("Launch options in %s are not safe (%s)" % (path, why), 4)
    print(FS.join([name, tgt, sd, opts, s("Proton").strip(), "1" if truthy(field(e, "Disabled")) else "0"]))
    sys.exit(0)

if mode == "add":
    sid, name, target, startin, opts, proton = (args + [""] * 6)[:6]
    d = load()
    if entry_of(d, sid) is None:
        d["shortcuts"][sid] = new_entry(name, target, startin, opts, proton)
        save(d)
    sys.exit(0)

if mode == "set":
    sid, key, value = args[0], args[1], args[2]
    name = canon(key)
    if name is None:
        fail("unknown field '%s' (allowed: Name, Target, Start in, Launch options, Proton, Disabled)" % key)
    if name == "Disabled":
        value = truthy(value)
    d = load()
    e = entry_of(d, sid)
    if e is None:
        e = new_entry("", "", "", "", "")
        d["shortcuts"][sid] = e
    setfield(e, name, value)
    save(d)
    sys.exit(0)

if mode == "import":   # copy the entry for an ID from another JSON file (the old file in ~/.config) into this file, if it is not there yet
    sid, src = args[0], args[1]
    try:
        with open(src, encoding="utf-8") as fh:
            sd = json.load(fh)
        se = sd["shortcuts"].get(sid)
    except Exception:
        sys.exit(0)
    if not isinstance(se, dict):
        sys.exit(0)
    d = load()
    if entry_of(d, sid) is None:
        d["shortcuts"][sid] = se
        save(d)
        print("imported")
    sys.exit(0)

if mode == "migrate":   # convert shortcuts.conf (the old INI) -> shortcuts.json, once
    if os.path.exists(path) or not os.path.exists(old):
        sys.exit(0)
    d = {"_comment": HEADER, "shortcuts": {}}
    cur = None
    with open(old, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            t = line.strip()
            if not t or t[0] in "#;":
                continue
            m = re.match(r"^\[(\d+)\]$", t)
            if m:
                cur = new_entry("", "", "", "", "")
                d["shortcuts"][m.group(1)] = cur
                continue
            if cur is None or "=" not in t:
                continue
            k, v = t.split("=", 1)
            n = canon(k.strip())
            if n is None:
                continue
            v = v.strip()
            cur[n] = truthy(v) if n == "Disabled" else v
    save(d)
    os.replace(old, old + ".migrated")
    print("migrated the values from shortcuts.conf to shortcuts.json (%d entries)" % len(d["shortcuts"]))
    sys.exit(0)

if mode == "reset-example":   # the file matches the example from GitHub (no real games entered yet) -> replace it with an empty JSON, so the script builds the game list anew
    ref = args[0] if args else ""
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        sys.exit(1)
    try:
        with open(path, encoding="utf-8") as fh:
            cur = json.load(fh)
        cs = cur["shortcuts"]
        assert isinstance(cs, dict)
    except Exception:
        sys.exit(1)
    def norm(sc):
        return json.dumps(sc, sort_keys=True, ensure_ascii=False)
    same = False
    if ref and os.path.isfile(ref):
        try:
            with open(ref, encoding="utf-8") as fh:
                rs = json.load(fh)["shortcuts"]
            same = isinstance(rs, dict) and norm(cs) == norm(rs)
        except Exception:
            same = False
    if not same:   # no reference: use the characteristics of the standard example (only the key "Example", which is not a numeric ID)
        same = len(cs) > 0 and all((not str(k).isdigit()) and isinstance(v, dict) and str(v.get("Name", "")) == "Example" for k, v in cs.items())
    if not same:
        sys.exit(1)
    save({"_comment": HEADER, "shortcuts": {}}, force=True)
    print("reset")
    sys.exit(0)

if mode == "verify":   # 0 = this file (this hash) has passed approval
    h = fhash(path)
    sys.exit(0 if h and h in approved_set() else 1)

if mode == "approve":
    h = fhash(path)
    if not h:
        fail("cannot read file: %s" % path, 1)
    record(h)
    print("approved")
    sys.exit(0)

if mode == "lint":   # show the risky points of every entry (so the user can look before approving)
    d = load()
    n = 0
    for sid, e in d["shortcuts"].items():
        if not isinstance(e, dict):
            continue
        t = str(field(e, "Target") or "").strip()
        o = str(field(e, "Launch options") or "")
        w = opts_problem(o)
        if w:
            print("[%s] Launch options are not safe: %s" % (sid, w)); n += 1
        if t and not t.lower().endswith(".exe"):
            print("[%s] Target is not an .exe: %s" % (sid, t)); n += 1
    sys.exit(1 if n else 0)

fail("sc_json: invalid mode: %s" % mode)
PY
}
# The location of shortcuts.json = the same folder as the copy of steam-usb-launch.sh on the USB/SSD (no copy = the media root)
sc_file_for() {   # $1=real root of the media -> print the path
  local mp="$1" c r
  for c in "$mp/$LAUNCHER_NAME" "$mp"/*/"$LAUNCHER_NAME" "$mp"/*/*/"$LAUNCHER_NAME"; do
    [[ -f "$c" && ! -L "$c" ]] || continue
    r="$(realpath -e "$c" 2>/dev/null)" || continue
    [[ "$r" == "$mp"/* ]] || continue
    echo "${r%/*}/shortcuts.json"; return 0
  done
  echo "$mp/shortcuts.json"
}
# Previous-generation file: ~/.config/steam-usb-launch/shortcuts.conf (INI) -> converted to a local shortcuts.json (once), then when an SSD is plugged in
# the entry for that ID is copied into the file on the SSD automatically (the local file is not deleted)
if [[ -f "$SHORTCUTS_OLD" && ! -e "$SHORTCUTS_LOCAL" ]] && command -v python3 >/dev/null 2>&1; then
  _mig="$(SHORTCUTS="$SHORTCUTS_LOCAL" sc_json migrate 2>&1)" && [[ -n "$_mig" ]] && log "$_mig"
fi


sc_abs_target() {   # $1=ID $2=target (full / relative to drive_c / C:\... / ~ / $HOME / $USER) -> the full path on the current user's Steam side
  local t="$2" base="$STEAM_ROOT/steamapps/compatdata/$1/pfx/drive_c" me="${USER_NAME:-$(id -un)}"
  [[ -n "$t" ]] || return 1
  if [[ "$t" =~ ^[Cc]:[\\/](.*)$ ]]; then t="${BASH_REMATCH[1]//\\//}"; fi
  # Supported variables (substituted directly, not through eval): $HOME ${HOME} $USER ${USER}
  t="${t//\$\{HOME\}/$HOME}"; t="${t//\$HOME/$HOME}"; t="${t//\$\{USER\}/$me}"; t="${t//\$USER/$me}"
  case "$t" in
    "~/"*) t="$HOME/${t#\~/}" ;;
    /*)    # a full path written with another user/machine (e.g. /home/deck/.../steamapps/compatdata/<ID>/...) -> converted to this machine's compatdata/<ID>
           if [[ "$t" == */steamapps/compatdata/"$1"/* ]]; then t="$STEAM_ROOT/steamapps/compatdata/$1/${t#*/steamapps/compatdata/"$1"/}"; fi ;;
    *)     t="$base/${t#./}" ;;
  esac
  printf '%s' "$t"
}
sc_portable() {   # $1=ID $2=full path -> if it is under this ID's drive_c, print the short form relative to drive_c (portable across machines/users), otherwise print it unchanged
  local b="$STEAM_ROOT/steamapps/compatdata/$1/pfx/drive_c/"
  if [[ "$2" == "$b"* ]]; then printf '%s' "${2#"$b"}"; else printf '%s' "$2"; fi
}
sc_target_ok() {   # $1=ID $2=full path $3=media root -> 0 if, once resolved, it is inside compatdata/<ID> or on trusted media
  local root media rt
  root="$(realpath -m "$STEAM_ROOT/steamapps/compatdata/$1" 2>/dev/null)" || return 1
  media="$(realpath -m "$3" 2>/dev/null)" || return 1
  rt="$(realpath -m "$2" 2>/dev/null)" || return 1
  [[ "$rt" == "$root"/* ]] && return 0
  case "$(conf_get sctargetmedia | tr 'A-Z' 'a-z')" in   # allow targets outside the prefix (on the SSD) only when the user enables it themselves: sctargetmedia=on in the config
    on|yes|true|1) [[ "$rt" == "$media"/* ]]; return ;;
  esac
  return 1
}
sc_detect_exe() {   # $1=compatdata/<ID> folder on the media -> print the path of the .exe relative to drive_c (the one most likely to be the game's launcher)
  local dc="$1/pfx/drive_c" f rel b bl p b2 c pick="" cands=()
  [[ -d "$dc" ]] || return 1
  while IFS= read -r -d '' f; do
    rel="${f#"$dc"/}"
    case "${rel,,}" in
      windows/*|users/*|programdata/*|*/common\ files/*|*/internet\ explorer/*|*/windows\ */*|*/microsoft*/*|*/windowsapps/*) continue ;;
    esac
    b="${rel##*/}"; bl="${b,,}"
    case "$bl" in
      unins*|uninst*|setup*|vc_redist*|vcredist*|dxsetup*|dxwebsetup*|dotnet*|ndp*|oalinst*|*crash*|*updater*|*helper*|*redist*|*installer*|*webview*|*cef*) continue ;;
    esac
    cands+=("$rel")
  done < <(find "$dc" -maxdepth 4 -type f -iname '*.exe' -print0 2>/dev/null | sort -z)
  [[ ${#cands[@]} -gt 0 ]] || return 1
  for c in "${cands[@]}"; do b="${c##*/}"; [[ "${b,,}" == *launcher*.exe ]] && { pick="$c"; break; }; done
  if [[ -z "$pick" ]]; then
    for c in "${cands[@]}"; do
      p="${c%/*}"; p="${p##*/}"; b="${c##*/}"; b2="${b%.[eE][xX][eE]}"
      [[ "${b2,,}" == "${p,,}" ]] && { pick="$c"; break; }
    done
  fi
  [[ -n "$pick" ]] || pick="${cands[0]}"
  [[ ${#cands[@]} -gt 1 ]] && dlog "shortcut: found ${#cands[@]} .exe files in $1, chose '$pick' (if that is wrong, edit the Target in $SHORTCUTS)"
  printf '%s' "$pick"
}
sc_load_existing() {   # read the shortcut that already exists in Steam (reuse its Exe / Start in, do not overwrite)
  local id exe sdir name
  SC_EXISTING=(); SC_EXISTING_SD=()
  while IFS="$SC_FS" read -r id exe sdir name; do
    [[ "$id" =~ ^[0-9]+$ ]] || continue
    SC_EXISTING[$id]="$exe"$'\t'"$name"
    SC_EXISTING_SD[$id]="$sdir"
  done < <(sc_py list "$STEAM_ROOT" - 2>/dev/null)
  return 0
}
sc_resolve() {   # $1=ID $2=the real compatdata/<ID> folder on the media $3=media root ; sets SC_* ; 0 = usable
  local id="$1" dir="$2" mp="$3" t="" name="" sd="" opt="" pr="" dis="0" has=0 ex rec rc rel p gn
  SC_NAME=""; SC_EXE=""; SC_DIR=""; SC_DIRX=0; SC_OPT=""; SC_PROTON=""
  rec="$(sc_json get "$id" 2>&1)"; rc=$?
  if [[ $rc -eq 1 && -f "$SHORTCUTS_LOCAL" && "$SHORTCUTS_LOCAL" != "$SHORTCUTS" ]] \
     && [[ "$(sc_json import "$id" "$SHORTCUTS_LOCAL" 2>/dev/null)" == imported ]]; then
    log "migrated the values of shortcut $id from $SHORTCUTS_LOCAL onto the media: $SHORTCUTS"
    rec="$(sc_json get "$id" 2>&1)"; rc=$?
  fi
  case $rc in
    0) has=1
       IFS="$SC_FS" read -r name t sd opt pr dis <<<"$rec"
       if [[ "$dis" == 1 ]]; then dlog "shortcut $id: Disabled in $SHORTCUTS"; return 1; fi ;;
    1) has=0 ;;
    *) logn "shortcut $id: $rec — skipping"; return 1 ;;
  esac
  if [[ -z "$t" ]]; then
    ex="${SC_EXISTING[$id]:-}"
    if [[ -n "$ex" ]]; then
      t="${ex%%$'\t'*}"; [[ -n "$name" ]] || name="${ex#*$'\t'}"
      [[ -n "$sd" ]] || sd="${SC_EXISTING_SD[$id]:-}"
    elif rel="$(sc_detect_exe "$dir")" && [[ -n "$rel" ]]; then
      t="$STEAM_ROOT/steamapps/compatdata/$id/pfx/drive_c/$rel"
      # The entry exists in the file but the Target is empty: record the detected value in the file so it is visible/editable later (does not overwrite values the user entered)
      if [[ $has -eq 1 ]]; then
        sc_json set "$id" Target "$(sc_portable "$id" "$t")" >/dev/null 2>&1 && log "recorded the detected Target in $SHORTCUTS: [$id] $(sc_portable "$id" "$t")"
        [[ -n "$sd" ]] || sc_json set "$id" "Start in" "$(sc_portable "$id" "${t%/*}")" >/dev/null 2>&1 || true
      fi
    else
      # No .exe found: still record the entry (compatdata id + name) in shortcuts.json automatically, then let the user enter the Target themselves
      if [[ $has -eq 0 ]]; then
        name="$(compat_game_name "$dir" "$id")"
        if sc_json add "$id" "$name" "" "" "" ""; then
          log "recorded compatdata id $id in $SHORTCUTS (no .exe found yet — enter the Target yourself, or: $0 --target $id \"path\")"
        else
          dlog "shortcut $id: failed to write $SHORTCUTS"
        fi
      fi
      dlog "shortcut $id: no .exe found in the prefix — skipping shortcut creation (enter the Target yourself in $SHORTCUTS)"; return 1
    fi
  fi
  SC_EXE="$(sc_abs_target "$id" "$t")" || return 1
  if [[ "$SC_EXE" == *[$'\t\r\n"']* ]]; then logn "shortcut $id: Target contains forbidden characters — skipping"; return 1; fi
  if ! sc_target_ok "$id" "$SC_EXE" "$mp"; then logn "shortcut $id: the Target must be inside this ID's compatdata/<ID> (or enable sctargetmedia=on in the config) — skipping ($SC_EXE)"; return 1; fi
  if [[ "${SC_EXE,,}" != *.exe ]]; then logn "shortcut $id: the Target must be an .exe file — skipping ($SC_EXE)"; return 1; fi
  if [[ -f "$SC_EXE" && ! -L "$SC_EXE" ]] && [[ "$(head -c2 "$SC_EXE" 2>/dev/null)" != MZ ]]; then logn "shortcut $id: the Target is not a real Windows executable (no MZ header) — skipping ($SC_EXE)"; return 1; fi
  if [[ ! -f "$SC_EXE" ]]; then logn "shortcut $id: Target file not found — edit the Target in $SHORTCUTS ($SC_EXE)"; return 1; fi
  if [[ -z "$name" ]]; then
    gn="$dir/pfx/drive_c/users/steamuser/Desktop/game_name.txt"
    [[ -f "$gn" ]] && name="$(head -n1 "$gn" 2>/dev/null | tr -d '\r\t"')"
    if [[ -z "$name" ]]; then p="${SC_EXE%/*}"; p="${p##*/}"; [[ -n "$p" && "$p" != drive_c ]] && name="$p" || name="compatdata-$id"; fi
  fi
  SC_NAME="${name//[$'\t\r\n"']/}"; SC_NAME="${SC_NAME:0:100}"
  # New entry: put Start in into the file so it is visible (the existing value from Steam if there is one, otherwise the .exe's folder)
  if [[ -z "$sd" && $has -eq 0 ]]; then sd="${SC_EXE%/*}"; fi
  if [[ -n "$sd" ]]; then
    SC_DIR="$(sc_abs_target "$id" "$sd")"; SC_DIRX=1
    if [[ "$SC_DIR" == *[$'\t\r\n"']* ]] || ! sc_target_ok "$id" "$SC_DIR" "$mp"; then
      logn "shortcut $id: Start in is invalid/outside compatdata/<ID> — skipping ($SC_DIR)"; return 1
    fi
  fi
  [[ -n "$SC_DIR" ]] || SC_DIR="${SC_EXE%/*}"
  # Start in must always match the Target's (.exe's) folder — mismatch = the shortcut is not created
  if [[ "$(realpath -m "$SC_DIR" 2>/dev/null)" != "$(realpath -m "${SC_EXE%/*}" 2>/dev/null)" ]]; then
    logn "shortcut $id: Start in must match the Target's folder (${SC_EXE%/*}) but is '$SC_DIR' — edit it in $SHORTCUTS (or leave it empty to use the .exe's folder) — skipping"; return 1
  fi
  SC_OPT="${opt//[$'\t\r\n']/}"
  [[ "$pr" =~ ^[A-Za-z0-9._+-]{1,64}$ ]] || pr=""
  SC_PROTON="${pr:-$DEFAULT_PROTON}"
  [[ "$SC_PROTON" =~ ^[A-Za-z0-9._+-]{1,64}$ ]] || SC_PROTON="proton_experimental"
  if [[ $has -eq 0 ]]; then
    if sc_json add "$id" "$SC_NAME" "$(sc_portable "$id" "$SC_EXE")" "$(sc_portable "$id" "$SC_DIR")" "" ""; then
      log "recorded a new shortcut in $SHORTCUTS: [$id] $SC_NAME (Target: $SC_EXE | Start in: $SC_DIR) — you can edit it in that file"
    else
      dlog "shortcut $id: failed to write $SHORTCUTS (the shortcut is still created from the detected values)"
    fi
  fi
  return 0
}

sc_approve_file() {   # $1=shortcuts.json on the media : show the content + risky points, then ask the user before approving (must be run in a terminal)
  local f="$1" ans
  [[ -s "$f" ]] || { echo "No file/the file is empty: $f"; return 0; }
  SHORTCUTS="$f"
  echo "File: $f"; echo "-----"; cat "$f"; echo "-----"
  if ! sc_validate "$f"; then echo "Structure does not match (compared with $SC_REF_SRC) — not approving:"; echo "$SC_PROBLEMS" | sed 's/^/  - /'; return 1; fi
  if ! _lint="$(sc_json lint 2>&1)"; then echo "Risky points found — not approving (fix the file first):"; echo "$_lint" | sed 's/^/  - /'; return 1; fi
  [[ -t 0 ]] || { echo "Must be run in a terminal to ask for confirmation"; return 1; }
  read -rp "Is the content above your own and safe? Approve this file [y/N] " ans
  [[ "$ans" =~ ^[Yy]$ ]] || { echo "Not approved"; return 1; }
  sc_json approve >/dev/null && echo "Approved (hash stored in $SC_APPROVED)"
}

sc_code_verified() {   # 0 = the running code matches GitHub (online) or matches the copy the installer stored in root's secure location (offline)
  [[ "$(gh_mode)" == off ]] && return 0
  [[ "${GH_STATE:-}" == ok ]] && return 0
  [[ "${GH_STATE:-}" == mismatch ]] && return 1
  [[ "$(ref_hash 2>/dev/null)" == "$(sha_of "$SELF")" ]]
}

sc_prepare() {   # build the spec of every non-Steam compatdata on trusted media, then check whether Steam needs to be changed -> NEED_SC
  NEED_SC=0; SC_SPEC_FILE=""
  case "$(printf '%s' "${SC_AUTO:-$(conf_get shortcuts)}" | tr 'A-Z' 'a-z')" in off|no|false|0) return 0 ;; esac
  command -v python3 >/dev/null 2>&1 || return 0
  [[ ${#COMPAT_DIR_OF[@]} -gt 0 ]] || return 0
  # Works on any machine without approving anything: shortcuts are created automatically only when the script code matches what install-autorun.sh installed (or matches GitHub)
  if ! sc_code_verified; then
    logn "not creating shortcuts: the script does not match what install-autorun.sh installed / GitHub (run install-autorun.sh on this machine first)"; return 0
  fi
  local id n=0 spec out rc
  spec="$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-sc.XXXXXX")" || return 0
  sc_load_existing
  for id in "${!COMPAT_DIR_OF[@]}"; do
    is_shortcut_id "$id" || continue
    [[ -L "$STEAM_ROOT/steamapps/compatdata/$id" ]] || { dlog "shortcut $id: no compatdata symlink yet — skipping"; continue; }
    SHORTCUTS="$(sc_file_for "${LIB_OF_APP[$id]}")"   # shortcuts.json of the media this ID is on
    if [[ -s "$SHORTCUTS" && -z "${SC_RESETCHK["$SHORTCUTS"]:-}" ]]; then   # the file is still the example from GitHub -> replace it with an empty file, then create the real game entries anew
      SC_RESETCHK["$SHORTCUTS"]=1
      _ref=""
      if [[ -n "${GH_JSON_REF:-}" && -s "$GH_JSON_REF" ]]; then _ref="$GH_JSON_REF"
      elif ref_json_ok && gh_json_valid "$REF_JSON"; then _ref="$REF_JSON"; fi
      if [[ "$(sc_json reset-example "$_ref" 2>/dev/null)" == reset ]]; then
        SC_VCACHE=()
        log "shortcuts.json matches the example from GitHub — replaced it with a new file and building the game entries from this media: $SHORTCUTS"
      fi
    fi
    if [[ -s "$SHORTCUTS" ]]; then   # approval: a file on the media that was edited/created outside the script (its hash is not in the approved list) is not used until the user inspects and confirms it
      if [[ -z "${SC_APPR["$SHORTCUTS"]:-}" ]]; then
        case "$(conf_get shortcutsapproval | tr 'A-Z' 'a-z')" in
          on|yes|true|1) if [[ "$(sc_json verify 2>/dev/null; echo $?)" == 0 ]]; then SC_APPR["$SHORTCUTS"]=ok
             else SC_APPR["$SHORTCUTS"]=no
               logn "shortcuts.json has not been approved (a new file or edited outside the script) — not used to create shortcuts: $SHORTCUTS  inspect the content, then run: $0 --approve-shortcuts"
             fi ;;
          *) SC_APPR["$SHORTCUTS"]=ok ;;   # default: no approval needed (edit the file freely) — Target/Start in/Launch options are checked every time instead
        esac
      fi
      [[ "${SC_APPR["$SHORTCUTS"]}" == ok ]] || continue
    fi
    if [[ -s "$SHORTCUTS" ]]; then   # check the file structure before use (against GitHub / the downloaded file) — mismatch = this file is not used
      if [[ -z "${SC_VCACHE["$SHORTCUTS"]:-}" ]]; then
        sc_validate "$SHORTCUTS"; SC_VCACHE["$SHORTCUTS"]=$?
        if [[ "${SC_VCACHE["$SHORTCUTS"]}" != 0 ]]; then
          logn "shortcuts.json structure does not match (compared with $SC_REF_SRC) — not used to create shortcuts: $SHORTCUTS"
          while IFS= read -r _l; do [[ -n "$_l" ]] && log "  - $_l"; done <<<"$SC_PROBLEMS"
        fi
      fi
      [[ "${SC_VCACHE["$SHORTCUTS"]}" == 0 ]] || continue
    fi
    sc_resolve "$id" "${COMPAT_DIR_OF[$id]}" "${LIB_OF_APP[$id]}" || continue
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$SC_NAME" "$SC_EXE" "$SC_DIR" "$SC_DIRX" "$SC_OPT" "$SC_PROTON" >> "$spec"
    n=$((n+1))
  done
  if [[ $n -eq 0 ]]; then rm -f "$spec"; return 0; fi
  out="$(sc_py check "$STEAM_ROOT" "$spec" 2>&1)"; rc=$?
  case $rc in
    10) NEED_SC=1; SC_SPEC_FILE="$spec"; log "need to create/update shortcuts in Steam: $(tr '\n' ';' <<<"$out")" ;;
    0)  rm -f "$spec"; dlog "shortcut: Steam already has all the shortcuts and they match shortcuts.json" ;;
    *)  rm -f "$spec"; logn "shortcut: failed to check Steam (rc=$rc): $out" ;;
  esac
  return 0
}
sc_apply() {   # must be called only when Steam is completely closed
  [[ -n "$SC_SPEC_FILE" && -s "$SC_SPEC_FILE" ]] || return 0
  local out rc
  out="$(sc_py apply "$STEAM_ROOT" "$SC_SPEC_FILE" "$SC_CREATED" 2>&1)"; rc=$?
  [[ -n "$out" ]] && while IFS= read -r l; do log "shortcut: $l"; done <<<"$out"
  rm -f "$SC_SPEC_FILE"; SC_SPEC_FILE=""
  return $rc
}
# <<< shortcuts


clean_stale_state() {
  local f u rd="${XDG_RUNTIME_DIR:-/tmp}"
  for f in "$rd"/steam-usb-parked-* "$rd"/steam-usb-watch-*.lock; do
    [[ -e "$f" ]] || continue
    u="${f##*/}"; u="${u#steam-usb-parked-}"; u="${u#steam-usb-watch-}"; u="${u%.lock}"
    [[ -e "${BYUUID:-/dev/disk/by-uuid}/$u" ]] && continue
    if [[ "$f" == *.lock ]]; then flock -n "$f" true 2>/dev/null || continue; fi
    rm -f "$f"; dlog "clearing leftover state of an unplugged USB: ${f##*/}"
  done
  return 0
}
clean_stale_state
clean_stale_links
STARTUP_GRACE="${STARTUP_GRACE:-300}"
PARK_RETRY="${PARK_RETRY:-60}"

game_roots() {
  pgrep -u "$(id -u)" -f "SteamLaunch AppId=$1( |\$)" 2>/dev/null
}
descendants() {
  local p="$1" c
  echo "$p"
  for c in $(pgrep -P "$p" 2>/dev/null); do descendants "$c"; done
}
kill_game() {
  local appid="$1" grace="${2:-8}" roots pids p i
  roots="$(game_roots "$appid")"
  [[ -n "$roots" ]] || return 1
  pids=""
  for p in $roots; do pids+=" $(descendants "$p")"; done
  dlog "watch: closing game appid=$appid pids=$pids"
  kill -TERM $pids 2>/dev/null
  for i in $(seq 1 "$grace"); do
    [[ -n "$(game_roots "$appid")" ]] || return 0
    sleep 1
  done
  pids=""
  for p in $(game_roots "$appid"); do pids+=" $(descendants "$p")"; done
  dlog "watch: the game has not closed yet, sending SIGKILL pids=$pids"
  kill -KILL $pids 2>/dev/null
  return 0
}

# ---------- Standby (park) and safe removal (eject) ----------
BYUUID="${BYUUID:-/dev/disk/by-uuid}"
parked_mark() { echo "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-parked-$1"; }
autopark_secs() {
  local v; v="${AUTOPARK:-$(conf_get autopark)}"; v="${v:-$AUTOPARK_DEFAULT}"
  case "${v,,}" in
    off|no|false|0) echo 0 ;;
    on|yes|true) echo "$AUTOPARK_DEFAULT" ;;
    *) if [[ "$v" =~ ^[0-9]{1,6}$ ]]; then [[ $v -lt 1 ]] && v=1; echo "$v"; else echo "$AUTOPARK_DEFAULT"; fi ;;
  esac
}
dev_by_uuid() { local d; d="$(readlink -f "$BYUUID/$1" 2>/dev/null)"; [[ -b "$d" ]] || return 1; echo "$d"; }
mount_of()    { lsblk -dno MOUNTPOINT "$1" 2>/dev/null | head -n1; }
disk_of() {
  local d; d="$(lsblk -snpo NAME,TYPE "$1" 2>/dev/null | awk '$2=="disk"{print $1; exit}')"
  if [[ -n "$d" ]]; then echo "$d"; else echo "$1"; fi
}
steamapps_dirs() {
  local mp_real sa r
  mp_real="$(realpath -e "$1" 2>/dev/null)" || return 0
  for sa in "$mp_real/steamapps" "$mp_real"/*/steamapps "$mp_real"/*/*/steamapps; do
    [[ -d "$sa" && ! -L "$sa" ]] || continue
    r="$(realpath -e "$sa")" || continue
    [[ "$r" == "$mp_real"/* ]] && echo "$r"
  done
  return 0
}
running_ids() {
  pgrep -u "$(id -u)" -af 'SteamLaunch AppId=' 2>/dev/null | sed -n 's/.*SteamLaunch AppId=\([0-9][0-9]*\).*/\1/p' | sort -u
}
lib_running() {   # $1=library or mount point -> 0 if a game from this location is running (checks both appmanifest and compatdata/<id>)
  local id cd
  for id in $(running_ids); do
    [[ -f "$1/steamapps/appmanifest_$id.acf" ]] && return 0
    while read -r cd; do
      [[ -d "$cd/$id" ]] && return 0
    done < <(compatdata_dirs "$1")
  done
  return 1
}
lib_downloading() {
  local d="$1/steamapps/downloading"
  [[ -d "$d" && -n "$(ls -A "$d" 2>/dev/null)" ]]
}
mount_holders() {
  local mp="$1" out=""
  if command -v lsof >/dev/null 2>&1; then
    out="$(timeout 10 lsof +f -- "$mp" 2>/dev/null | awk 'NR>1{print $1"(pid "$2")"}' | sort -u | tr '\n' ' ')"
  elif command -v fuser >/dev/null 2>&1; then
    out="$(timeout 10 fuser -vm "$mp" 2>&1 | tail -n +2 | tr -s ' ' | tr '\n' ' ')"
  fi
  [[ -n "$out" ]] && echo "$out"
  return 0
}
safe_unmount() {
  local dev="$1" tries="${2:-3}" mp i h
  mp="$(mount_of "$dev")"; [[ -n "$mp" ]] || return 0
  sync -f "$mp" 2>/dev/null || sync
  for i in $(seq 1 "$tries"); do
    udisksctl unmount -b "$dev" >/dev/null 2>&1
    [[ -z "$(mount_of "$dev")" ]] && { sync; return 0; }
    sleep 2
  done
  h="$(mount_holders "$mp")"
  logn "cannot unmount $dev — a program is still using it${h:+: $h}"
  return 1
}
stop_watcher() { pkill -TERM -u "$(id -u)" -f -- "--watch $1 " 2>/dev/null; return 0; }

POWER_HELPER="/usr/local/libexec/steam-usb-power"
SYSBLOCK="${SYSBLOCK:-/sys/block}"
power_helper() {
  [[ -x "$POWER_HELPER" ]] && command -v sudo >/dev/null 2>&1 || return 1
  local hu hm; read -r hu hm < <(stat -c '%u %a' "$POWER_HELPER" 2>/dev/null) || return 1
  [[ "$hu" == 0 ]] && (( (8#$hm & 8#022) == 0 )) && [[ ! -L "$POWER_HELPER" ]] || { dlog "power_helper: $POWER_HELPER is not owned by root/can be modified by others — not calling it"; return 1; }
  timeout 60 sudo -n "$POWER_HELPER" "$1" "$2" >/dev/null 2>&1
}
disk_of_mount() {
  local src; src="$(findmnt -no SOURCE --target "$1" 2>/dev/null | head -n1)"
  src="${src%%\[*}"
  [[ -b "$src" ]] || return 1
  disk_of "$src"
}
disk_for_uuid() {
  local dev mp d
  dev="$(dev_by_uuid "$1")" || return 1
  mp="$(mount_of "$dev")"
  if [[ -n "$mp" ]] && d="$(disk_of_mount "$mp")"; then echo "$d"; return 0; fi
  disk_of "$dev"
}
io_snap() {
  local disk r w
  disk="$(disk_for_uuid "$1")" || return 1
  read -r r _ _ _ w _ < "$SYSBLOCK/${disk##*/}/stat" 2>/dev/null || return 1
  echo "$r $w"
}
wake_device() {
  local disk
  rm -f "$(parked_mark "$1")"
  disk="$(disk_for_uuid "$1")" || return 1
  power_helper wake "$disk"
}
is_parked() {
  local m; m="$(parked_mark "$1")"
  [[ -f "$m" ]] && [[ "$(head -n1 "$m")" == "$(io_snap "$1")" ]]
}

PARK_HOW=""; PARK_DISK=""
park_device() {
  local uuid="$1" dev disk mp sa lib cd rc=0
  PARK_HOW=""; PARK_DISK=""
  dev="$(dev_by_uuid "$uuid")" || return 1
  mp="$(mount_of "$dev")"; [[ -n "$mp" ]] || return 1
  exec 7>"$LOCK" || return 5
  flock -n 7 || { exec 7>&-; return 5; }
  while read -r sa; do
    lib="$(dirname "$sa")"
    if lib_running "$lib"; then rc=2
    elif lib_downloading "$lib" && [[ $rc -eq 0 ]]; then rc=3
    fi
  done < <(steamapps_dirs "$mp")
  if [[ $rc -eq 0 ]] && lib_running "$mp"; then rc=2; fi
  if [[ $rc -eq 0 ]]; then
    sync -f "$mp" 2>/dev/null || sync
    disk="$(disk_of_mount "$mp")" || disk="$(disk_of "$dev")"
    PARK_HOW="sync"; PARK_DISK="$disk"
    power_helper standby "$disk" && PARK_HOW="standby"
    { io_snap "$uuid"; echo "$PARK_HOW"; } > "$(parked_mark "$uuid")"
  fi
  exec 7>&-
  return $rc
}

select_trusted() {
  local d u l
  while read -r d; do
    u="$(lsblk -dno UUID "$d")"; is_trusted "$u" || continue
    l="$(lsblk -dno LABEL "$d")"
    [[ -z "$1" || "$u" == "$1" || "$l" == "$1" ]] && echo "$d"
  done < <(usb_parts)
  return 0
}
eject_disk() {
  local disk="$1" force="$2" p mp sa lib cd entry id u i
  local parts=() mounted=()
  while read -r p; do
    parts+=("$p"); [[ -n "$(mount_of "$p")" ]] && mounted+=("$p")
  done < <(lsblk -lnpo NAME "$disk" 2>/dev/null)
  for p in "${mounted[@]}"; do
    mp="$(mount_of "$p")"
    while read -r sa; do
      lib="$(dirname "$sa")"
      if lib_downloading "$lib" && [[ "$force" != "1" ]]; then
        echo "Steam is downloading/updating a game onto $lib — stop the download in Steam first (or use --force, but the game files may be corrupted)"
        return 1
      fi
    done < <(steamapps_dirs "$mp")
  done
  for p in "${parts[@]}"; do u="$(lsblk -dno UUID "$p" 2>/dev/null)"; [[ -n "$u" ]] && stop_watcher "$u"; done
  for p in "${mounted[@]}"; do
    mp="$(mount_of "$p")"
    while read -r sa; do
      for acf in "$sa"/appmanifest_*.acf; do
        [[ -f "$acf" ]] || continue
        id="${acf##*/appmanifest_}"; id="${id%.acf}"; is_appid "$id" || continue
        if [[ -n "$(game_roots "$id")" ]]; then log "closing game $id before removal (waiting up to 25 seconds for the game to save/close by itself)"; kill_game "$id" 25; fi
      done
    done < <(steamapps_dirs "$mp")
    while read -r cd; do
      for entry in "$cd"/*; do
        [[ -d "$entry" ]] || continue
        id="$(basename "$entry")"; is_appid "$id" || continue
        if [[ -n "$(game_roots "$id")" ]]; then log "closing compatdata game $id before removal (waiting up to 25 seconds for the game to save/close by itself)"; kill_game "$id" 25; fi
      done
    done < <(compatdata_dirs "$mp")
  done
  for p in "${mounted[@]}"; do
    safe_unmount "$p" 8 || { echo "Cannot remove yet: $p is still in use (close the program using it and try again)"; return 1; }
  done
  for p in "${parts[@]}"; do u="$(lsblk -dno UUID "$p" 2>/dev/null)"; [[ -n "$u" ]] && { rm -f "$(parked_mark "$u")"; unlink_compat "$u"; }; done
  sync
  if udisksctl power-off -b "$disk" >/dev/null 2>&1; then
    for i in $(seq 1 10); do [[ -b "$disk" ]] || break; sleep 1; done
    logn "safely removed ($disk) — you can pull it out now"
  else
    logn "unmounted successfully, but cannot power off $disk (the device/card reader does not support power-off) — you can pull it out when the status light stops blinking"
  fi
  return 0
}
do_eject() {
  local key="$1" force="$2" d disk rc=0
  local parts=() disks=()
  local -A seen=()
  while read -r d; do parts+=("$d"); done < <(select_trusted "$key")
  [[ ${#parts[@]} -gt 0 ]] || { echo "No trusted media ${key:+matching '$key' }is plugged in (see: $0 --status)"; return 1; }
  exec 9>"$LOCK"; flock -w 30 9 || { echo "The script is busy with something else, try again"; return 1; }
  for d in "${parts[@]}"; do disk="$(disk_of "$d")"; [[ -n "${seen[$disk]:-}" ]] || { seen[$disk]=1; disks+=("$disk"); }; done
  for disk in "${disks[@]}"; do eject_disk "$disk" "$force" || rc=1; done
  return $rc
}

watch_usb() {
  local uuid="$1" appid="$2" lib="$3" i now start seen=0 idle=0 pk next=0 rc mark was_parked lastsync=0
  mark="$(parked_mark "$uuid")"
  exec 8>"${XDG_RUNTIME_DIR:-/tmp}/steam-usb-watch-$uuid.lock"
  flock -w 5 8 || { dlog "watch: a watcher for $uuid already exists"; exit 0; }
  trap 'dlog "watch: told to stop (uuid=$uuid)"; exit 0' TERM INT
  pk="$(autopark_secs)"
  start="$(date +%s)"
  dlog "watch: started watching USB uuid=$uuid appid=$appid lib=$lib disk=$(disk_for_uuid "$uuid" 2>/dev/null || echo ?) autopark=${pk}s grace=${STARTUP_GRACE}s"
  while :; do
    if [[ $seen -eq 1 && $idle -eq 0 ]]; then sleep 0.5; else sleep "$WATCH_INTERVAL"; fi
    now="$(date +%s)"
    [[ -e "$BYUUID/$uuid" ]] || break
    if [[ -f "$mark" ]]; then
      if lib_running "$lib"; then
        wake_device "$uuid"; seen=1; idle=0
        log "woke up: a game was launched"
      elif [[ "$(head -n1 "$mark" 2>/dev/null)" != "$(io_snap "$uuid")" ]]; then
        rm -f "$mark"; seen=1; idle=0
        dlog "watch: media was read/written, treating it as awake — will go to standby again after ${pk}s of idle time"
      fi
      continue
    fi
    if ! timeout 3 test -d "$lib"; then
      sleep 2; [[ -f "$mark" ]] && continue
      break
    fi
    if lib_running "$lib"; then
      seen=1; idle=0
      if (( now-lastsync >= ${SYNC_EVERY:-20} )); then lastsync="$now"; timeout 15 sync -f "$lib" 2>/dev/null; fi
      continue
    fi
    [[ $pk -gt 0 ]] || continue
    if [[ $seen -eq 0 && $((now-start)) -lt $STARTUP_GRACE ]]; then continue; fi
    if [[ $idle -eq 0 ]]; then idle="$now"; timeout 15 sync -f "$lib" 2>/dev/null; fi
    [[ $((now-idle)) -ge $pk ]] || continue
    [[ $now -ge $next ]] || continue
    park_device "$uuid"; rc=$?
    case $rc in
      0) if [[ "$PARK_HOW" == "standby" ]]; then
           log "standby ($PARK_DISK): sync + standby (no unmount) — can be pulled out without eject; launching a game or any activity wakes it by itself"
         else
           log "standby ($PARK_DISK): sync done, no pending writes (this device cannot be put into standby, or hdparm/the helper is not installed) — can be pulled out"
         fi
         idle=0 ;;
      2) idle=0 ;;
      3) next=$((now+PARK_RETRY)); dlog "watch: Steam is downloading/updating a game onto the USB — postponing standby" ;;
      *) next=$((now+PARK_RETRY)); dlog "watch: cannot go to standby yet (rc=$rc), will retry in ${PARK_RETRY}s" ;;
    esac
  done
  unlink_compat "$uuid"   # media is gone: remove the compatdata symlinks immediately (before closing the game) so Steam does not find a dangling link
  was_parked=0; [[ -f "$mark" ]] && was_parked=1
  rm -f "$mark"
  if [[ $was_parked -eq 1 ]]; then
    log "USB was unplugged while in standby (synced, no game running) — safe; cleared the standby state"
    dlog "watch: finished (unplugged while in standby)"
    rm -f "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-watch-$uuid.lock"
    exit 0
  fi
  logn "USB unplugged — closing the game (ID $appid)"
  for i in $(seq 1 12); do
    kill_game "$appid" && { sleep 1; [[ -n "$(game_roots "$appid")" ]] || break; }
    sleep 1
  done
  rm -f "$mark" "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-watch-$uuid.lock"
  dlog "watch: finished"
  exit 0
}

# ---------- Plug and play (autotrust) ----------
SAFE_DIR="/usr/local/lib/steam-usb-launch"
REF_SH="$SAFE_DIR/reference.sh"
REF_SUM="$SAFE_DIR/reference.sha256"
LAUNCHER_NAME="steam-usb-launch.sh"
PROV_LIST="$CONF_DIR/provisioned"
sha_of() { sha256sum < "$1" 2>/dev/null | awk '{print $1}'; }
ref_hash() {
  local f u m want
  for f in "$SAFE_DIR" "$REF_SH" "$REF_SUM"; do
    [[ -e "$f" && ! -L "$f" ]] || return 1
    read -r u m < <(stat -c '%u %a' "$f" 2>/dev/null) || return 1
    [[ "$u" == 0 ]] && (( (8#$m & 8#022) == 0 )) || return 1
  done
  want="$(awk 'NR==1{print $1; exit}' "$REF_SUM" 2>/dev/null)"
  [[ "$want" =~ ^[0-9a-f]{64}$ && "$(sha_of "$REF_SH")" == "$want" ]] || return 1
  echo "$want"
}
autotrust_on() {
  case "$(printf '%s' "${AUTOTRUST:-$(conf_get autotrust)}" | tr '[:upper:]' '[:lower:]')" in off|no|false|0) return 1 ;; esac
  return 0
}
usb_has_game() {   # $1=real mount point -> 0 if a Steam game (appmanifest_<ID>.acf) or a non-Steam game (compatdata/<number>) is found on the media
  local mp="$1" sa acf cd entry
  while read -r sa; do
    for acf in "$sa"/appmanifest_*.acf; do
      [[ -f "$acf" && ! -L "$acf" ]] && return 0
    done
  done < <(steamapps_dirs "$mp")
  while read -r cd; do
    for entry in "$cd"/*; do
      [[ -d "$entry" && ! -L "$entry" ]] || continue
      is_appid "$(basename "$entry")" && return 0
    done
  done < <(compatdata_dirs "$mp")
  return 1
}
usb_launcher_matches() {
  local mp="$1" want="$2" c r
  for c in "$mp/$LAUNCHER_NAME" "$mp"/*/"$LAUNCHER_NAME" "$mp"/*/*/"$LAUNCHER_NAME"; do
    [[ -f "$c" && ! -L "$c" ]] || continue
    r="$(realpath -e "$c" 2>/dev/null)" || continue
    [[ "$r" == "$mp"/* ]] || continue
    [[ "$(stat -c %s "$r" 2>/dev/null || echo 0)" -le 1048576 ]] || continue
    [[ "$(sha_of "$r")" == "$want" ]] && return 0
  done
  return 1
}
mount_ro_check() {
  udisksctl mount -b "$1" --options ro,nosuid,nodev,noexec >/dev/null 2>&1 || udisksctl mount -b "$1" --options nosuid,nodev >/dev/null 2>&1
}
autotrust_verify() {
  local dev="$1" uuid="$2" label want mp mpr here=0 ok=1 i
  autotrust_on || return 1
  [[ $PREFLIGHT -eq 0 ]] || return 1
  grep -qx "$uuid" "$DECLINED" 2>/dev/null && return 1
  want="$(ref_hash)" || { dlog "autotrust: the secure location ($SAFE_DIR) is not ready or has been modified — not trusting automatically"; return 1; }
  mp="$(mount_of "$dev")"
  if [[ -z "$mp" ]]; then
    mount_ro_check "$dev" || return 1
    mp="$(mount_of "$dev")"; here=1
  else
    here=0
  fi
  label="$(clean "$(lsblk -dno LABEL "$dev")")"
  if [[ -n "$mp" && -d "$mp" ]] && mpr="$(realpath -e "$mp" 2>/dev/null)" \
     && usb_has_game "$mpr" "$label" && usb_launcher_matches "$mpr" "$want"; then ok=0; fi
  if [[ $here -eq 1 ]]; then
    for i in 1 2 3; do udisksctl unmount -b "$dev" >/dev/null 2>&1; [[ -z "$(mount_of "$dev")" ]] && break; sleep 1; done
    [[ -z "$(mount_of "$dev")" ]] || { dlog "autotrust: cannot unmount $dev after checking — not trusting"; return 1; }
  fi
  [[ $ok -eq 0 ]] || { dlog "autotrust: $dev did not pass (no game/compatdata, or the copy of $LAUNCHER_NAME does not match the original)"; return 1; }
  echo "$uuid  # ${label:-compatdata} $(date +%F) (auto: $LAUNCHER_NAME matches the original)" >> "$TRUSTED"
  dlog "autotrust: trusted $dev uuid=$uuid label=$label (the copy of $LAUNCHER_NAME matches the original sha256=$want)"
  return 0
}
record_prov() { mkdir -p "$CONF_DIR"; grep -qxF "$1"$'\t'"$2" "$PROV_LIST" 2>/dev/null || printf '%s\t%s\n' "$1" "$2" >> "$PROV_LIST"; chmod 600 "$PROV_LIST" 2>/dev/null; return 0; }
do_provision() {
  local key="$1" yes="$2" want d u l fs mp mpr sa dir target dst tmp ans n=0 rc=0
  local dirs=()
  want="$(ref_hash)" || { echo "There is no original in the secure location ($SAFE_DIR) or it has been modified — run install-autorun.sh again"; return 1; }
  while read -r d; do
    u="$(lsblk -dno UUID "$d")"; l="$(clean "$(lsblk -dno LABEL "$d")")"; fs="$(lsblk -dno FSTYPE "$d")"
    [[ -z "$key" || "$u" == "$key" || "$l" == "$key" ]] || continue
    fs_ok "$fs" || { [[ -n "$key" ]] && echo "Skipping $d: filesystem '$fs' is not in the allowed list"; continue; }
    mp="$(mount_of "$d")"
    if [[ -z "$mp" ]]; then
      udisksctl mount -b "$d" --options nosuid,nodev >/dev/null 2>&1 || { echo "cannot mount $d"; rc=1; continue; }
      mp="$(mount_of "$d")"
    fi
    mpr="$(realpath -e "$mp" 2>/dev/null)" || continue
    usb_has_game "$mpr" "$l" || { echo "Skipping $d: no Steam game or compatdata/<number> found on the USB"; continue; }
    n=$((n+1))
    if usb_launcher_matches "$mpr" "$want"; then echo "A copy matching the original is already on $d"; continue; fi
    if [[ "$yes" != "1" ]]; then
      echo "USB: $(dev_info "$d")"
      read -rp "Write $LAUNCHER_NAME (the verified original) to this USB so it can be plugged in and played immediately? [y/N] " ans </dev/tty || { rc=1; continue; }
      [[ "$ans" == [yY]* ]] || { echo "Skipping $d"; continue; }
    fi
    dirs=("$mpr"); while read -r sa; do dirs+=("$(dirname "$sa")"); done < <(steamapps_dirs "$mpr")
    target=""; for dir in "${dirs[@]}"; do [[ -d "$dir" && -w "$dir" && ! -L "$dir" ]] && { target="$dir"; break; }; done
    [[ -n "$target" ]] || { echo "Cannot write to $d (no writable folder)"; rc=1; continue; }
    dst="$target/$LAUNCHER_NAME"; tmp="$target/.$LAUNCHER_NAME.tmp.$$"
    if cp -- "$REF_SH" "$tmp" 2>/dev/null && chmod 644 "$tmp" && mv -f -- "$tmp" "$dst" && [[ "$(sha_of "$dst")" == "$want" ]]; then
      sync -f "$mpr" 2>/dev/null || sync
      record_prov "$u" "${dst#"$mpr"/}"
      echo "Created: $dst"
    else
      rm -f -- "$tmp"; echo "Failed to write to $d"; rc=1
    fi
  done < <(usb_parts)
  [[ $n -gt 0 ]] || { echo "No eligible game USB is plugged in"; return 1; }
  return $rc
}
do_unprovision() {
  local u rel d mp mpr p h here refh selfh
  [[ -s "$PROV_LIST" ]] || return 0
  refh="$(ref_hash 2>/dev/null)" || refh=""; selfh="$(sha_of "$SELF")"
  while IFS=$'\t' read -r u rel; do
    [[ "$u" =~ ^[A-Fa-f0-9-]{4,64}$ && -n "$rel" && "$rel" != /* && "$rel" != *..* ]] || continue
    if ! d="$(dev_by_uuid "$u")"; then echo "A copy remains on the USB with UUID $u ($rel) which is not plugged in — you can remove it yourself (small file)"; continue; fi
    here=0; mp="$(mount_of "$d")"
    if [[ -z "$mp" ]]; then
      udisksctl mount -b "$d" --options nosuid,nodev >/dev/null 2>&1 && { mp="$(mount_of "$d")"; here=1; }
    fi
    if [[ -n "$mp" ]] && mpr="$(realpath -e "$mp" 2>/dev/null)"; then
      p="$mpr/$rel"
      if [[ -f "$p" && ! -L "$p" ]]; then
        h="$(sha_of "$p")"
        if [[ -n "$h" && ( "$h" == "$refh" || "$h" == "$selfh" ) ]]; then
          rm -f -- "$p" && echo "Removed the copy: $p"; sync -f "$mpr" 2>/dev/null || sync
        else
          echo "Not removing $p (the file was modified from the original) — remove it yourself if you do not want it"
        fi
      fi
    else
      echo "cannot mount USB UUID $u — the copy ($rel) is still there, you can remove it yourself"
    fi
    [[ $here -eq 1 ]] && { udisksctl unmount -b "$d" >/dev/null 2>&1 || true; }
  done < "$PROV_LIST"
  return 0
}

# ---------- Security gates ----------
refuse_run() { logn "refusing to run: $1 — if you modified the script on purpose, run install-autorun.sh again"; exit 1; }
integrity_gate() {
  local want
  [[ "${1:-}" == --preflight ]] && return 0
  [[ -e "$SAFE_DIR" ]] || return 0
  want="$(ref_hash)" || refuse_run "the secure location ($SAFE_DIR) has been modified or is incomplete"
  [[ "$(sha_of "$SELF")" == "$want" ]] || refuse_run "the running script ($SELF) does not match the original in the secure location"
  return 0
}
integrity_gate "${1:-}"
strict_on() { case "$(printf '%s' "$(conf_get strict)" | tr '[:upper:]' '[:lower:]')" in off|no|false|0) return 1 ;; esac; return 0; }
USB_COPY_WHY=""
usb_copy_check() {
  local mp="$1" want c r seen=0
  USB_COPY_WHY=""
  [[ -e "$SAFE_DIR" ]] || return 0
  want="$(ref_hash)" || { USB_COPY_WHY="the secure location has been modified"; return 1; }
  for c in "$mp/$LAUNCHER_NAME" "$mp"/*/"$LAUNCHER_NAME" "$mp"/*/*/"$LAUNCHER_NAME"; do
    [[ -e "$c" || -L "$c" ]] || continue
    seen=1
    if [[ -f "$c" && ! -L "$c" ]] && r="$(realpath -e "$c" 2>/dev/null)" && [[ "$r" == "$mp"/* ]] \
       && [[ "$(stat -c %s "$r" 2>/dev/null || echo 0)" -le 1048576 ]] && [[ "$(sha_of "$r")" == "$want" ]]; then return 0; fi
  done
  if [[ $seen -eq 1 ]]; then USB_COPY_WHY="the copy of $LAUNCHER_NAME on the USB does not match the original (modified/an old version)"; return 1; fi
  strict_on || return 0
  USB_COPY_WHY="the USB has no verifiable copy of $LAUNCHER_NAME (strict mode)"; return 1
}

# ---------- Bind the USB to the hardware serial ----------
SERIALS="$CONF_DIR/trusted_serials"
serial_of() {
  udevadm info -q property -n "$1" 2>/dev/null | sed -n 's/^ID_SERIAL_SHORT=//p' | head -n1 | tr -cd '[:alnum:]._-' | cut -c1-64
}
SERIAL_WHY=""
serial_check() {
  local dev="$1" uuid="$2" now old
  SERIAL_WHY=""
  now="$(serial_of "$dev")"
  [[ -n "$now" ]] || { dlog "serial: $dev reports no serial — skipping hardware binding"; return 0; }
  old="$(awk -F'\t' -v u="$uuid" '$1==u{print $2; exit}' "$SERIALS" 2>/dev/null)"
  if [[ -z "$old" ]]; then
    printf '%s\t%s\n' "$uuid" "$now" >> "$SERIALS"; chmod 600 "$SERIALS" 2>/dev/null
    dlog "serial: recorded the binding uuid=$uuid with serial=$now"; return 0
  fi
  [[ "$old" == "$now" ]] && return 0
  SERIAL_WHY="the hardware serial does not match the one that was trusted (same UUID but a different device — it may be a cloned disk; if you changed the enclosure/disk yourself, run --rebind $uuid)"
  return 1
}

# ---------- Close Steam / remove what the script added in Steam (moved from install-autorun.sh) ----------
steam_procs_up() { pgrep -x steam >/dev/null || pgrep -x steamwebhelper >/dev/null || pgrep -f 'ubuntu12_32/steam( |$)' >/dev/null; }
steam_gone_within() {
  local end=$((SECONDS+$1))
  while (( SECONDS < end )); do steam_procs_up || return 0; sleep 0.2; done
  steam_procs_up || return 0
  return 1
}
stop_steam() {
  steam_procs_up || return 0
  pgrep -x steam >/dev/null && steam -shutdown >/dev/null 2>&1
  steam_gone_within 40 && return 0
  pkill -TERM -x steam 2>/dev/null; pkill -TERM -x steamwebhelper 2>/dev/null
  steam_gone_within 15
}
unregister_steam() {   # remove the compatdata symlinks + the storages added to libraryfolders.vdf (only the recorded ones) + the shortcuts/Proton mappings that were created + the .bak files the script created itself ; does not touch game data on the USB
  local rec="$CONF_DIR/added_libraries" bakflag="$CONF_DIR/vdf_bak_created"
  unlink_compat ""
  [[ -s "$rec" || -e "$bakflag" || -s "$SC_CREATED" ]] || return 0
  command -v python3 >/dev/null 2>&1 || { echo "python3 is not available — skipping removal of storage/shortcuts in Steam (remove them yourself at Steam > Settings > Storage and in the Library)"; return 0; }
  if [[ ! -f "$VDF" ]]; then echo "libraryfolders.vdf not found — skipping removal of storage/shortcuts in Steam"; return 0; fi
  if steam_procs_up; then
    if [[ -n "$(running_ids)" ]]; then
      echo "A game is running — Steam is not closed, to avoid corrupting saves; skipping removal of storage/shortcuts in Steam: close the game and run the uninstall again, or remove them yourself in Steam"
      return 0
    fi
    if in_game_mode; then
      echo "Game Mode: closing Steam to remove the storage/shortcuts that were added — the Game Mode screen will restart for a moment"
    else
      echo "Closing Steam to remove the storage/shortcuts that were added..."
    fi
    stop_steam || { echo "Failed to close Steam — skipping removal of storage/shortcuts in Steam (remove them yourself in Steam)"; return 0; }
  fi
  if [[ -s "$rec" ]]; then
    python3 -I - "$VDF" "$rec" <<'PY' || echo "Failed to edit libraryfolders.vdf — remove the storage yourself at Steam > Settings > Storage"
import re, sys
vdf, rec = sys.argv[1], sys.argv[2]
paths = {l.rstrip("\n") for l in open(rec, encoding="utf-8") if l.strip()}
s = open(vdf, encoding="utf-8").read()
pat = re.compile(r'^\t"\d+"[ \t]*\n\t\{\n.*?^\t\}[ \t]*\n', re.M | re.S)
def drop(m):
    blk = m.group(0)
    pm = re.search(r'^\t\t"path"\s+"([^"]*)"', blk, re.M)
    return "" if pm and pm.group(1) in paths else blk
new = pat.sub(drop, s)
if new != s:
    open(vdf, "w", encoding="utf-8").write(new)
    print("Removed the USB storages that were added from Steam")
PY
  fi
  if [[ -s "$SC_CREATED" ]]; then
    sc_py remove "$STEAM_ROOT" "$SC_CREATED" "$SC_CREATED" || echo "Failed to remove the shortcuts the script created in Steam — you can remove them yourself in the Steam Library"
  fi
  [[ -e "$bakflag" ]] && rm -f "$VDF.bak"
  return 0
}

sc_media_files() {   # path of shortcuts.json on every media that is trusted and mounted
  local d mp mpr
  while read -r d; do
    mp="$(mount_of "$d")"; [[ -n "$mp" ]] || continue
    mpr="$(realpath -e "$mp" 2>/dev/null)" || continue
    sc_file_for "$mpr"
  done < <(select_trusted "")
  return 0
}
sc_media_file_for_id() {   # $1=ID -> path of shortcuts.json on the trusted media that has compatdata/<ID> ; 1 = not found
  local d mp mpr cd
  while read -r d; do
    mp="$(mount_of "$d")"; [[ -n "$mp" ]] || continue
    mpr="$(realpath -e "$mp" 2>/dev/null)" || continue
    while read -r cd; do
      [[ -d "$cd/$1" ]] && { sc_file_for "$mpr"; return 0; }
    done < <(compatdata_dirs "$mpr")
  done < <(select_trusted "")
  return 1
}

# >>> github-check
# ---------- Verify against GitHub (online) / the downloaded files (offline) + check the shortcuts.json structure ----------
# The checker has 2 layers:
#   offline : use the files the installer downloaded/verified against GitHub and stored in root's secure location ($SAFE_DIR: reference.sh + reference-shortcuts.json)
#   online  : fetch the file from GitHub and compare the sha256 of the running script (the verified result is remembered for GH_CHECK_TTL seconds, so it does not slow down every plug-in)
#             mismatch = block (refuse to run) or warn (warn and continue) according to the githubcheck value ; cannot reach GitHub = fall back to the offline layer
# The shortcuts.json structure (values are not compared, only keys/data types) is compared with shortcuts.json on GitHub (online) or the downloaded reference (offline)
GH_REPO="${GH_REPO:-Phanupong881/Run-Auto-Steam-games-from-external-storage}"
GH_REF="${GH_REF:-main}"
GH_CACHE="$CONF_DIR/github_check"
GH_TTL="${GH_CHECK_TTL:-900}"
REF_JSON="$SAFE_DIR/reference-shortcuts.json"
GH_JSON_REF=""; GH_STATE="unknown"; GH_REMOTE_HASH=""; SC_PROBLEMS=""; SC_REF_SRC=""
trap '[[ -n "${GH_JSON_REF:-}" ]] && rm -f "$GH_JSON_REF"' EXIT

gh_mode() {   # block (default) | warn | off
  local v; v="${GH_CHECK:-$(conf_get githubcheck)}"
  case "${v,,}" in off|no|false|0) echo off ;; warn) echo warn ;; *) echo block ;; esac
}
gh_get() {   # $1=file name in the repo $2=destination ; short timeout, so plugging in an SSD does not hang when there is no internet
  local url="https://raw.githubusercontent.com/$GH_REPO/$GH_REF/$1?nocache=$(date +%s)"
  if   command -v curl >/dev/null 2>&1; then curl -fsL --proto '=https' --tlsv1.2 --connect-timeout "${GH_CONNECT:-3}" --max-time "${GH_MAXTIME:-8}" -o "$2" "$url"
  elif command -v wget >/dev/null 2>&1; then wget -q --https-only --timeout="${GH_MAXTIME:-8}" -O "$2" "$url"
  else return 127; fi
}
gh_looks_like_script() {   # guard against a captive portal/error page that answers 200 but is not the script
  [[ -s "$1" && "$(head -n1 "$1" 2>/dev/null)" == '#!/usr/bin/env bash' ]] && grep -q -m1 '^# steam-usb-launch.sh' "$1" 2>/dev/null
}
gh_json_valid() {
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
sys.exit(0 if isinstance(d,dict) and isinstance(d.get("shortcuts"),dict) else 1)' "$1" 2>/dev/null
}
ref_json_ok() {   # reference-shortcuts.json in the secure location: owned by root, not a symlink, cannot be modified by others
  local f u m
  for f in "$SAFE_DIR" "$REF_JSON"; do
    [[ -e "$f" && ! -L "$f" ]] || return 1
    read -r u m < <(stat -c '%u %a' "$f" 2>/dev/null) || return 1
    [[ "$u" == 0 ]] && (( (8#$m & 8#022) == 0 )) || return 1
  done
  return 0
}
gh_check() {   # $1=1 force a new check (do not use the remembered result) ; sets GH_STATE = ok | mismatch | offline
  local tmp lh rh now key c_ts="" c_st="" c_lh="" c_rh=""
  GH_STATE="offline"; GH_REMOTE_HASH=""
  lh="$(sha_of "$SELF")"; now="$(date +%s)"
  key="$lh@$GH_REPO@$GH_REF"   # the remembered result is valid only for the same script + the same repo/branch
  if [[ "${1:-0}" != 1 && -r "$GH_CACHE" ]]; then
    IFS=$'\t' read -r c_ts c_st c_lh c_rh < "$GH_CACHE" || true
    if [[ "$c_ts" =~ ^[0-9]+$ && "$c_lh" == "$key" && ( "$c_st" == ok || "$c_st" == mismatch ) ]] && (( now - c_ts < GH_TTL )); then
      GH_STATE="$c_st"; GH_REMOTE_HASH="$c_rh"; dlog "github: using the result checked $((now-c_ts)) seconds ago ($c_st)"; return 0
    fi
  fi
  tmp="$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-gh.XXXXXX")" || return 0
  if gh_get steam-usb-launch.sh "$tmp" && gh_looks_like_script "$tmp"; then
    rh="$(sha_of "$tmp")"; GH_REMOTE_HASH="$rh"
    if [[ "$rh" == "$lh" ]]; then GH_STATE=ok; else GH_STATE=mismatch; fi
    printf '%s\t%s\t%s\t%s\n' "$now" "$GH_STATE" "$key" "$rh" > "$GH_CACHE" 2>/dev/null && chmod 600 "$GH_CACHE" 2>/dev/null
    # Also take shortcuts.json from GitHub as the structure reference for this run (if that fails/it is not usable JSON = use the downloaded reference)
    if gh_get shortcuts.json "$tmp" && gh_json_valid "$tmp"; then
      GH_JSON_REF="$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-ghref.XXXXXX")" && cp -f "$tmp" "$GH_JSON_REF" || GH_JSON_REF=""
    fi
  fi
  rm -f "$tmp"
  return 0
}
gh_gate() {   # called before touching the USB every time a game is launched
  local mode lh; mode="$(gh_mode)"
  if [[ "$mode" == off ]]; then dlog "github: check disabled (githubcheck=off)"; return 0; fi
  gh_check 0
  lh="$(sha_of "$SELF")"
  case "$GH_STATE" in
    ok) dlog "github: the script matches GitHub (sha256 ${lh:0:16})" ;;
    mismatch)
      if [[ "$mode" == block ]]; then
        die_n "not running: the script does not match the one on GitHub (machine ${lh:0:12}… / GitHub ${GH_REMOTE_HASH:0:12}…) — update with install-autorun.sh or, if you trust this version: $0 --github-check warn"
      else
        logn "warning: the script does not match the one on GitHub (machine ${lh:0:12}… / GitHub ${GH_REMOTE_HASH:0:12}…) — continuing because githubcheck=warn; update with install-autorun.sh"
      fi ;;
    *)
      if ref_hash >/dev/null 2>&1; then log "offline (cannot reach GitHub): using the downloaded files in $SAFE_DIR as the reference"
      else log "offline and there are no downloaded files to verify against — using only the local checks (run install-autorun.sh while online)"; fi ;;
  esac
  return 0
}
sc_validate() {   # $1=shortcuts.json ; 0 = structure matches, 1 = mismatch, 2 = cannot read ; details in SC_PROBLEMS, the reference used in SC_REF_SRC
  local ref="" rc
  SC_PROBLEMS=""; SC_REF_SRC="the standard structure built into the script"
  command -v python3 >/dev/null 2>&1 || return 0
  if [[ -n "$GH_JSON_REF" && -s "$GH_JSON_REF" ]]; then ref="$GH_JSON_REF"; SC_REF_SRC="shortcuts.json on GitHub"
  elif ref_json_ok && gh_json_valid "$REF_JSON"; then ref="$REF_JSON"; SC_REF_SRC="the downloaded shortcuts.json (offline)"; fi
  SC_PROBLEMS="$(python3 -I - "$1" "$ref" <<'PY'
import json, sys
try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass
path, ref = sys.argv[1], sys.argv[2]
BUILTIN_TOP = {"shortcuts": "object"}
BUILTIN_ENTRY = {"Name": "string", "Target": "string", "Start in": "string",
                 "Launch options": "string", "Proton": "string", "Disabled": "boolean"}
def typ(v):
    if isinstance(v, bool): return "boolean"
    if isinstance(v, str): return "string"
    if isinstance(v, dict): return "object"
    if isinstance(v, list): return "array"
    if v is None: return "null"
    return "number"
def load(p):
    with open(p, encoding="utf-8") as fh:
        return json.load(fh)
try:
    doc = load(path)
except Exception as ex:
    print("cannot read JSON: %s" % ex); sys.exit(2)
if not isinstance(doc, dict):
    print("the root of the file must be an object"); sys.exit(1)
top, entry = dict(BUILTIN_TOP), dict(BUILTIN_ENTRY)
if ref:
    try:
        r = load(ref)
        if isinstance(r, dict) and isinstance(r.get("shortcuts"), dict):
            top = {k: typ(v) for k, v in r.items() if k != "_comment"}
            for v in r["shortcuts"].values():
                if isinstance(v, dict) and v:
                    entry = {k: typ(x) for k, x in v.items()}
                    break
    except Exception:
        pass
probs = []
for k, t in top.items():
    if k not in doc: probs.append('missing top-level key "%s"' % k)
    elif typ(doc[k]) != t: probs.append('"%s" must be %s but is %s' % (k, t, typ(doc[k])))
for k in doc:
    if k != "_comment" and k not in top: probs.append('unknown top-level key "%s"' % k)
sc = doc.get("shortcuts")
if isinstance(sc, dict):
    for sid, e in sc.items():
        if not sid.isdigit(): probs.append('key "%s" must be a compatdata folder number' % sid); continue
        if not isinstance(e, dict): probs.append("[%s] must be an object" % sid); continue
        for k, t in entry.items():
            if k not in e: probs.append('[%s] missing field "%s"' % (sid, k))
            elif typ(e[k]) != t: probs.append('[%s] "%s" must be %s but is %s' % (sid, k, t, typ(e[k])))
        for k in e:
            if k not in entry: probs.append('[%s] unknown field "%s"' % (sid, k))
for p in probs[:20]: print(p)
if len(probs) > 20: print("... and %d more" % (len(probs) - 20))
sys.exit(1 if probs else 0)
PY
)"; rc=$?
  return $rc
}
# <<< github-check

# ---------- Management commands ----------
VERIFY=0; SCAN_ONLY=0; SETUP=0; PREFLIGHT=0; BOOT=0; LINK_ONLY=0
case "${1:-}" in
  --watch)
    [[ $# -eq 4 ]] && is_uuid "$2" && is_appid "$3" && [[ -d "$4" ]] || { echo "Usage: $0 --watch UUID APPID LIBRARY_PATH (called by the script itself)"; exit 1; }
    watch_usb "$2" "$3" "$4" ;;
  --preflight)
    [[ $# -eq 1 ]] || { echo "Usage: $0 --preflight"; exit 1; }
    [[ -t 0 ]] || { echo "Must be run in a terminal (USB confirmation prompts are needed)"; exit 1; }
    PREFLIGHT=1; shift ;;
  --eject)
    shift; key=""; force=0
    for a in "$@"; do case "$a" in --force) force=1 ;; *) key="$a" ;; esac; done
    [[ -z "$key" ]] || is_key "$key" || die "invalid UUID/Label format"
    do_eject "$key" "$force"; exit $? ;;
  --park)
    key="${2:-}"; [[ -z "$key" ]] || is_key "$key" || die "invalid UUID/Label format"
    n=0; rc=0
    while read -r d; do
      n=1; u="$(lsblk -dno UUID "$d")"
      park_device "$u"; r=$?
      case $r in
        0) if [[ "$PARK_HOW" == "standby" ]]; then echo "In standby: $d (disk $PARK_DISK) — sync + standby (no unmount), can be pulled out without eject"
           else echo "In standby: $d (disk $PARK_DISK) — sync done (cannot issue standby), can be pulled out"; fi ;;
        1) echo "Skipping $d: not mounted"; rc=1 ;;
        2) echo "Cannot go to standby yet: a game is running from $d — close the game first"; rc=1 ;;
        3) echo "Cannot go to standby yet: Steam is downloading/updating a game onto $d"; rc=1 ;;
        5) echo "Another script is running, try again"; rc=1 ;;
        *) echo "Failed to go to standby ($d) — see: $0 --log"; rc=1 ;;
      esac
    done < <(select_trusted "$key")
    [[ $n -eq 1 ]] || { echo "No trusted media is plugged in (see: $0 --status)"; rc=1; }
    exit $rc ;;
  --wake)
    key="${2:-}"; [[ -z "$key" ]] || is_key "$key" || die "invalid UUID/Label format"
    n=0
    while read -r d; do
      n=1; u="$(lsblk -dno UUID "$d")"
      if wake_device "$u"; then echo "Woken: $d (disk $(disk_for_uuid "$u"))"; else echo "Cleared the standby state: $d (no wake helper)"; fi
    done < <(select_trusted "$key")
    [[ $n -eq 1 ]] || { echo "No trusted media is plugged in (see: $0 --status)"; exit 1; }
    exit 0 ;;
  --status)
    echo "User: $USER_NAME   Auto standby: $(autopark_secs) seconds (0 = off)   Standby helper: $([[ -x "$POWER_HELPER" ]] && echo ready || echo "not installed (run install-autorun.sh)")"
    echo "Plug and play (autotrust): $(autotrust_on && echo on || echo off)   Original in the secure location: $(ref_hash >/dev/null 2>&1 && echo ready || echo "not ready (run install-autorun.sh)")"
    n=0
    while read -r d; do
      n=1; u="$(lsblk -dno UUID "$d")"; mp="$(mount_of "$d")"
      if [[ -z "$mp" ]]; then
        st="not mounted (safe to pull out)"
      elif is_parked "$u"; then
        how="$(sed -n 2p "$(parked_mark "$u")" 2>/dev/null)"
        st="in standby (sync$([[ "$how" == standby ]] && echo " + standby" || echo " only"), still mounted — can be pulled out without eject; launching a game/any activity wakes it by itself)"
      else
        st="active (mounted at $mp)"
        lib_running "$mp" && st+=" — a game is running (do not pull it out)"
      fi
      echo "  $(dev_info "$d")  [disk $(disk_for_uuid "$u")]  =>  $st"
    done < <(select_trusted "")
    [[ $n -eq 1 ]] || echo "  (no trusted media is plugged in)"
    exit 0 ;;
  --autopark)
    [[ $# -eq 2 ]] || { echo "Usage: $0 --autopark on|off|seconds   (currently: $(autopark_secs) seconds, 0 = off)"; exit 1; }
    v="${2,,}"
    case "$v" in on|off) ;; *) [[ "$v" =~ ^[0-9]{1,6}$ ]] || { echo "Usage: $0 --autopark on|off|seconds"; exit 1; } ;; esac
    conf_set autopark "$v" && echo "Set auto standby to $v (takes effect the next time a game is launched; minimum 1 second)"; exit 0 ;;
  --provision)
    shift; key=""; yes=0
    for a in "$@"; do case "$a" in --yes) yes=1 ;; *) key="$a" ;; esac; done
    [[ -z "$key" ]] || is_key "$key" || die "invalid UUID/Label format"
    do_provision "$key" "$yes"; exit $? ;;
  --unprovision) do_unprovision; exit 0 ;;
  --strict)
    [[ $# -eq 2 ]] || { echo "Usage: $0 --strict on|off   (currently: $(strict_on && echo on || echo off))"; exit 1; }
    case "${2,,}" in
      on)  conf_set strict on  && echo "Strict mode on: a trusted USB must have a copy of $LAUNCHER_NAME that is byte-for-byte identical to the original every time it is plugged in before a game will launch (place the copy: $0 --provision)" ;;
      off) conf_set strict off && echo "Strict mode off: a USB without a copy can launch (but a copy that does not match the original is always refused)" ;;
      *)   echo "Usage: $0 --strict on|off"; exit 1 ;;
    esac
    exit 0 ;;
  --autotrust)
    [[ $# -eq 2 ]] || { echo "Usage: $0 --autotrust on|off   (currently: $(autotrust_on && echo on || echo off))"; exit 1; }
    case "${2,,}" in
      on)  conf_set autotrust on  && echo "Automatic trust on: a USB that has a game/compatdata and a copy of $LAUNCHER_NAME matching the original can be played immediately without asking" ;;
      off) conf_set autotrust off && echo "Automatic trust off: a new USB will ask for approval as before" ;;
      *)   echo "Usage: $0 --autotrust on|off"; exit 1 ;;
    esac
    exit 0 ;;
  --links)
    if [[ -s "$LINKS" ]]; then
      echo "compatdata symlinks the script has created (UUID  ID  link -> target):"
      while IFS=$'\t' read -r u id link target; do
        st="gone"
        if [[ -L "$link" ]]; then if [[ -e "$link" ]]; then st="in use"; else st="dangling (target missing — media unplugged)"; fi; fi
        echo "  $u  $id  $link -> $target  [$st]"
      done < "$LINKS"
    else
      echo "There are no compatdata symlinks created by the script yet"
    fi
    exit 0 ;;
  --unlink)
    [[ $# -le 2 ]] || { echo "Usage: $0 --unlink [UUID]"; exit 1; }
    [[ -z "${2:-}" ]] || is_uuid "$2" || { echo "Usage: $0 --unlink [UUID]"; exit 1; }
    unlink_compat "${2:-}"; echo "Removed the compatdata symlinks ${2:+of $2 }(only symlinks the script created itself; data on the media is not touched)"; exit 0 ;;
  --shortcuts)
    n=0
    while read -r f; do
      n=1; echo "Shortcut file on the media (you can edit Target / Start in): $f"
      if [[ -s "$f" ]]; then
        cat "$f"
        echo
        echo "Full paths on this machine (user: $USER_NAME, home: $HOME) — ready to copy:"
        while IFS=$'\x1f' read -r _id _tg _si; do
          [[ -n "$_id" && -n "$_tg" ]] || continue
          _abs="$(sc_abs_target "$_id" "$_tg")"
          if [[ -n "$_si" ]]; then _dir="$(sc_abs_target "$_id" "$_si")"; else _dir="${_abs%/*}"; fi
          echo "  [$_id] Target:   $_abs"
          echo "  [$_id] Start in: $_dir"
        done < <(python3 -I -c 'import json,sys
try:
    d=json.load(open(sys.argv[1],encoding="utf-8"))["shortcuts"]
    for k,v in d.items():
        if isinstance(v,dict) and str(k).isdigit(): print("\x1f".join([str(k),str(v.get("Target","")),str(v.get("Start in",""))]))
except Exception:
    pass' "$f" 2>/dev/null)
      else echo "(does not exist yet — it will be created automatically when a game is launched from this media)"; fi
      echo
    done < <(sc_media_files)
    [[ $n -eq 1 ]] || echo "No trusted media is plugged in (shortcuts.json lives on the USB/SSD next to the copy of $LAUNCHER_NAME)"
    if [[ -s "$SC_CREATED" ]]; then echo "Shortcuts the script created in Steam (ID  shortcut  proton-mapping):"; sed 's/^/  /' "$SC_CREATED"; fi
    exit 0 ;;
  --target|--start-in)
    if [[ $# -lt 3 ]] || ! is_appid "$2"; then
      if [[ "$1" == --target ]]; then
        echo "Usage: $0 --target ID \"path of the .exe\"   (full path, or relative to drive_c, e.g. Program Files/Game/Launcher.exe)"
      else
        echo "Usage: $0 --start-in ID \"path of the starting folder\"   (full path, or relative to drive_c ; empty = the .exe's folder)"
      fi
      exit 1
    fi
    sc_field="Target"; [[ "$1" == --start-in ]] && sc_field="Start in"
    sid="$2"; shift 2; tgt="$*"
    [[ "$tgt" != *[$'\t\r\n"']* ]] || { echo "The path contains forbidden characters"; exit 1; }
    SHORTCUTS="$(sc_media_file_for_id "$sid")" || { echo "No trusted media that has compatdata/$sid is plugged in (plug in this game's SSD first)"; exit 1; }
    sc_json set "$sid" "$sc_field" "$tgt" || exit 1
    echo "Set $sc_field of $sid = $tgt (file: $SHORTCUTS) — run $0 while the SSD is plugged in (or plug it in again) to let Steam update (Steam will restart once)"
    exit 0 ;;
  --approve-shortcuts)
    n=0
    while read -r f; do n=1; sc_approve_file "$f" || true; echo; done < <(sc_media_files)
    [[ $n -eq 1 ]] || echo "No trusted media is plugged in"
    exit 0 ;;
  --edit-shortcuts)   # [ID]
    if [[ -n "${2:-}" ]]; then
      is_appid "$2" || { echo "Usage: $0 --edit-shortcuts [ID]"; exit 1; }
      SHORTCUTS="$(sc_media_file_for_id "$2")" || { echo "No trusted media that has compatdata/$2 is plugged in"; exit 1; }
    else
      SHORTCUTS="$(sc_media_files | head -n1)"
      [[ $(sc_media_files | wc -l) -le 1 ]] || echo "Several media are plugged in — opening the first file (specify an ID to choose: $0 --edit-shortcuts ID)"
    fi
    [[ -f "$SHORTCUTS" ]] || { echo "There is no shortcuts.json on the media yet (it will be created when a game is launched from media that has compatdata/<ID>)"; exit 1; }
    for ed in "${VISUAL:-}" "${EDITOR:-}" kate kwrite nano xdg-open; do
      if [[ -n "$ed" ]] && command -v "$ed" >/dev/null 2>&1; then
        "$ed" "$SHORTCUTS"; echo
        sc_approve_file "$SHORTCUTS" || echo "The file has not been approved — the script will not use it until you run: $0 --approve-shortcuts"
        exit 0
      fi
    done
    echo "No text editor found — open and edit it yourself: $SHORTCUTS"; exit 1 ;;
  --unregister-steam)   # used by install-autorun.sh --remove (or run it yourself): remove the compatdata symlinks, storage, shortcuts + Proton mappings the script added in Steam
    unregister_steam; exit 0 ;;
  --unshortcut-offline)   # used by install-autorun.sh --remove (Steam must already be completely closed) : remove the shortcuts + Proton mappings the script created
    [[ -s "$SC_CREATED" ]] || exit 0
    command -v python3 >/dev/null 2>&1 || { echo "python3 is not available — remove the shortcuts in Steam yourself"; exit 1; }
    sc_py remove "$STEAM_ROOT" "$SC_CREATED" "$SC_CREATED"; exit $? ;;
  --list)    cat "$CONF"; exit 0 ;;
  --log)     cat "$LOGFILE" 2>/dev/null || echo "No log yet ($LOGFILE)"; exit 0 ;;
  --trusted) cat "$TRUSTED"; exit 0 ;;
  --add)
    [[ $# -eq 3 ]] && is_name "$2" && is_appid "$3" || { echo "Usage: $0 --add name(A-Z a-z 0-9 _ . -) ID(digits)"; exit 1; }
    conf_set "$2" "$3" && echo "Added/updated $2=$3"; exit 0 ;;
  --default)
    [[ $# -eq 2 ]] && { is_name "$2" || is_appid "$2"; } || { echo "Usage: $0 --default auto|name|ID"; exit 1; }
    conf_set default "$2" && echo "Set default to $2"; exit 0 ;;
  --untrust)
    [[ $# -eq 2 ]] && is_uuid "$2" || { echo "Usage: $0 --untrust UUID"; exit 1; }
    tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")"
    awk -v u="$2" '$1!=u' "$TRUSTED" > "$tmp" && mv "$tmp" "$TRUSTED" && chmod 600 "$TRUSTED"
    [[ -f "$SERIALS" ]] && { tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")"; awk -F'\t' -v u="$2" '$1!=u' "$SERIALS" > "$tmp" && mv "$tmp" "$SERIALS" && chmod 600 "$SERIALS"; }
    echo "Removed trust for $2"; exit 0 ;;
  --rebind)
    [[ $# -eq 2 ]] && is_uuid "$2" || { echo "Usage: $0 --rebind UUID"; exit 1; }
    is_trusted "$2" || { echo "This UUID is not trusted yet"; exit 1; }
    read -rp "Confirm this is your own USB/SSD and that you want to clear the previous serial binding of $2? [y/N] " ans </dev/tty || exit 1
    [[ "$ans" == [yY]* ]] || { echo "Cancelled"; exit 1; }
    [[ -f "$SERIALS" ]] && { tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")"; awk -F'\t' -v u="$2" '$1!=u' "$SERIALS" > "$tmp" && mv "$tmp" "$SERIALS" && chmod 600 "$SERIALS"; }
    echo "Cleared the serial binding of $2 — plug it in again to record the new value"; exit 0 ;;
  --trust)
    key="${2:-}"
    if [[ -z "$key" ]]; then
      echo "User: $USER_NAME   Plugged-in USBs (UUID  FS  SIZE  LABEL):"
      while read -r d; do echo "  $(dev_info "$d")"; done < <(usb_parts)
      echo "Approve with: $0 --trust UUID   (or --trust LABEL if the label is unique)"; exit 0
    fi
    is_key "$key" || die "invalid UUID/Label format"
    found=""; matches=()
    while read -r d; do
      [[ "$(lsblk -dno UUID "$d")" == "$key" ]] && found="$d"
      [[ "$(lsblk -dno LABEL "$d")" == "$key" ]] && matches+=("$d")
    done < <(usb_parts)
    if [[ -z "$found" ]]; then
      [[ ${#matches[@]} -le 1 ]] || die "${#matches[@]} USBs use the same label '$key' — use the UUID instead (run: $0 --trust)"
      [[ ${#matches[@]} -eq 1 ]] && found="${matches[0]}"
    fi
    [[ -n "$found" ]] || die "No plugged-in USB with this UUID/Label was found (it must be plugged in before it can be trusted)"
    uuid="$(lsblk -dno UUID "$found")"; fs="$(lsblk -dno FSTYPE "$found")"
    fs_ok "$fs" || die "filesystem '$fs' is not in the allowed list ($ALLOWED_FS)"
    is_trusted "$uuid" && { echo "Already trusted"; exit 0; }
    echo "About to trust: $(dev_info "$found")"
    read -rp "Confirm this is your own USB? [y/N] " ans
    [[ "$ans" == [yY]* ]] || { echo "Cancelled"; exit 1; }
    echo "$uuid  # $(clean "$(lsblk -dno LABEL "$found")") $(date +%F)" >> "$TRUSTED"
    echo "Trusted (bound to UUID $uuid)"; exit 0 ;;
  --diag)
    echo "user=$USER_NAME home=$HOME steam_root=$STEAM_ROOT"
    printf '%-16s %-7s %-6s %-8s %-9s %s\n' DEV FS BUS TRUSTED NOSUID/DEV "UUID  LABEL  MOUNT"
    while read -r d; do
      fs="$(lsblk -dno FSTYPE "$d" 2>/dev/null)"; [[ -n "$fs" ]] || continue
      uuid="$(lsblk -dno UUID "$d")"
      bus="$(ext_bus "$d")" || bus="$(udevadm info -q property -n "$d" 2>/dev/null | sed -n 's/^ID_BUS=//p')"
      tr="no"; is_trusted "$uuid" && tr="yes"
      mp="$(lsblk -dno MOUNTPOINT "$d" | head -n1)"
      sd="-"
      if [[ -n "$mp" ]]; then
        o=",$(findmnt -no OPTIONS --target "$mp" 2>/dev/null),"
        [[ "$o" == *,nosuid,* && "$o" == *,nodev,* ]] && sd="ok" || sd="MISSING"
      fi
      printf '%-16s %-7s %-6s %-8s %-9s %s  [%s]  %s\n' "$d" "$fs" "${bus:--}" "$tr" "$sd" "$uuid" "$(clean "$(lsblk -dno LABEL "$d")")" "${mp:--}"
    done < <(lsblk -pnlo NAME)
    echo
    echo "Every condition must pass before a device is scanned: BUS=usb or sd (SD card), FS in [$ALLOWED_FS], TRUSTED=yes, NOSUID/DEV=ok"
    exit 0 ;;
  --check)
    echo "User: $USER_NAME   GitHub check mode: $(gh_mode)"; chk_rc=0
    if rh="$(ref_hash 2>/dev/null)"; then
      echo "Downloaded files (secure location $SAFE_DIR): ready, sha256 ${rh:0:16}…"
      if [[ "$(sha_of "$SELF")" == "$rh" ]]; then echo "  ✓ the running script matches the downloaded file"; else echo "  ✗ the running script does not match the downloaded file"; chk_rc=1; fi
    else
      echo "Downloaded files: none yet/not ready (run install-autorun.sh while online)"
    fi
    gh_check 1
    case "$GH_STATE" in
      ok)       echo "GitHub: ✓ matches GitHub ($GH_REPO @ $GH_REF)" ;;
      mismatch) echo "GitHub: ✗ mismatch (machine $(sha_of "$SELF" | cut -c1-12)… / GitHub ${GH_REMOTE_HASH:0:12}…) — update with install-autorun.sh"; chk_rc=1 ;;
      *)        echo "GitHub: cannot connect (offline) — using the downloaded files as the reference" ;;
    esac
    n=0
    while read -r f; do
      n=1; echo "shortcuts.json: $f"
      if [[ ! -s "$f" ]]; then echo "  (does not exist yet/is empty — it will be created automatically when a game is launched from this media)"; continue; fi
      sc_validate "$f"; r=$?
      if [[ $r -eq 0 ]]; then echo "  ✓ structure matches $SC_REF_SRC"
      else echo "  ✗ structure does not match (compared with $SC_REF_SRC):"; sed 's/^/      - /' <<<"$SC_PROBLEMS"; chk_rc=1; fi
    done < <(sc_media_files)
    [[ $n -eq 1 ]] || echo "(no trusted media is plugged in — skipping the shortcuts.json check)"
    exit $chk_rc ;;
  --github-check)
    [[ $# -eq 2 ]] || { echo "Usage: $0 --github-check block|warn|off   (currently: $(gh_mode))"; exit 1; }
    case "${2,,}" in
      block) conf_set githubcheck block && echo "Mismatch with GitHub = refuse to run (offline, the downloaded files are used for the check)" ;;
      warn)  conf_set githubcheck warn  && echo "Mismatch with GitHub = warn and continue" ;;
      off)   conf_set githubcheck off   && echo "GitHub check disabled (the check against the locally downloaded files continues as before)" ;;
      *)     echo "Usage: $0 --github-check block|warn|off"; exit 1 ;;
    esac
    exit 0 ;;
  --setup)  SETUP=1; shift ;;
  --verify) VERIFY=1; shift ;;
  --scan)   SCAN_ONLY=1; shift ;;
  --boot)   BOOT=1; shift ;;
  --link)   LINK_ONLY=1; shift ;;
esac

dump_state() {
  local gs gw st
  dlog "================ started ================"
  dlog "args=[$*] user=$USER_NAME uid=$(id -u) tty=$([[ -t 0 ]] && echo yes || echo no) ppid_cmd=$(ps -o comm= -p $PPID 2>/dev/null)"
  dlog "env: DISPLAY=${DISPLAY:-} WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-} XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-} XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-} XDG_CURRENT_DESKTOP=${XDG_CURRENT_DESKTOP:-} XDG_SESSION_ID=${XDG_SESSION_ID:-} DBUS=${DBUS_SESSION_BUS_ADDRESS:-}"
  dlog "steam_root=$STEAM_ROOT vdf_exists=$([[ -f "$VDF" ]] && echo yes || echo no) steam_bin=$(command -v steam || echo none)"
  gs="$(pgrep -af 'gamescope' | cut -c1-160 | tr '\n' '|')"
  st="$(pgrep -af '(^|/)steam( |$)' | cut -c1-200 | tr '\n' '|')"
  gw="$(pgrep -f steamwebhelper | wc -l)"
  dlog "gamescope procs: ${gs:-none}"
  dlog "steam procs: ${st:-none}  steamwebhelper_count=$gw"
  dlog "usb partitions: $(usb_parts | while read -r d; do echo -n "[$d $(dev_info "$d") mp=$(lsblk -dno MOUNTPOINT "$d" | head -n1) trusted=$(is_trusted "$(lsblk -dno UUID "$d")" && echo yes || echo no)] "; done)"
}
case "$SETUP$VERIFY$SCAN_ONLY$PREFLIGHT$BOOT" in *1*|00000) dump_state "$@" ;; esac

if [[ $BOOT -eq 1 ]]; then
  for _ in $(seq 1 90); do in_game_mode && break; sleep 1; done
  in_game_mode || exit 0
fi

# ---------- Choose the game to launch ----------
APPID=""; WANT_NAME=""
arg="${1:-default}"
[[ "$arg" == "default" ]] && arg="$(conf_get default)"
[[ "$arg" == "auto" || $PREFLIGHT -eq 1 ]] && arg=""
if [[ -n "$arg" ]]; then
  if is_appid "$arg"; then
    APPID="$arg"
  else
    is_name "$arg" || die "invalid game name"
    mapped="$(conf_get "$arg")"
    if is_appid "$mapped"; then APPID="$mapped"; else WANT_NAME="$arg"; fi
  fi
fi

# ---------- Prevent concurrent runs ----------
exec 9>"$LOCK"
flock -n 9 || { log "already running"; exit 0; }

# ---------- Verify against GitHub / the downloaded files before touching the USB ----------
[[ $PREFLIGHT -eq 1 ]] || gh_gate

# ---------- 1) Mount only trusted USBs + check the filesystem/mount options ----------
FRESH_MOUNT=0
declare -A LIB_OF_APP=() NAME_OF_APP=() USB_OF_APP=() UUID_OF_APP=() LABEL_OF_APP=() KIND_OF_APP=() COMPAT_DIR_OF=() LIBS=()
untrusted=0; refused=0

ask_trust() {
  local dev="$1" uuid="$2" label size msg rc ans
  label="$(clean "$(lsblk -dno LABEL "$dev")")"; size="$(lsblk -dno SIZE "$dev")"
  if [[ $PREFLIGHT -eq 1 ]]; then
    echo
    echo "USB found:  $(dev_info "$dev")"
    read -rp "Is this your own USB, and do you allow it to be mounted so the games/compatdata on it can be checked? [y/N] " ans </dev/tty || return 1
    [[ "$ans" == [yY]* ]]; return
  fi
  if [[ $SETUP -eq 1 ]]; then
    if [[ -n "${STEAM_USB_PREAPPROVED:-}" && "$STEAM_USB_PREAPPROVED" == "$uuid" ]]; then
      echo "$uuid  # ${label:-compatdata} $(date +%F) (install)" >> "$TRUSTED"
      return 0
    fi
    echo
    echo "Found a USB that is not trusted yet:  $(dev_info "$dev")"
    read -rp "Confirm this is your own USB and that you want to trust it so games can be launched from it? [y/N] " ans </dev/tty || return 1
    [[ "$ans" == [yY]* ]] || return 1
    echo "$uuid  # ${label:-compatdata} $(date +%F) (setup)" >> "$TRUSTED"
    return 0
  fi
  if in_game_mode; then
    log "found a new USB that is not trusted yet ($label) — Game Mode does not ask for approval, do it in Desktop Mode: ~/.local/bin/steam-usb-launch.sh --trust"
    return 1
  fi
  [[ "${TRUST_PROMPT:-1}" == "1" ]] || return 1
  grep -qx "$uuid" "$DECLINED" 2>/dev/null && return 1
  [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]] || return 1
  msg="Found a new USB that has never been approved"$'\n'"Name: $label"$'\n'"Size: $size"$'\n'"UUID: $uuid"$'\n\n'"Is this your own USB, and do you want to trust it so games can be launched from it?"
  if command -v kdialog >/dev/null 2>&1; then
    kdialog --warningyesno "$msg" --yes-label "Trust" --no-label "No"; rc=$?
  elif command -v zenity >/dev/null 2>&1; then
    zenity --question --text="$msg" --ok-label="Trust" --cancel-label="No"; rc=$?
  else
    return 1
  fi
  if [[ $rc -eq 0 ]]; then
    echo "$uuid  # ${label:-compatdata} $(date +%F) (approved via dialog)" >> "$TRUSTED"
    return 0
  fi
  [[ $rc -eq 1 ]] && echo "$uuid" >> "$DECLINED"
  return 1
}
show_found() {
  local id l
  [[ ${untrusted:-0} -gt 0 ]] && echo "There are $untrusted USB(s) that are not trusted yet"
  echo "Games/compatdata found on allowed USBs (ID  name  type  [USB LABEL]  location):"
  for id in "${!LIB_OF_APP[@]}"; do
    echo "  $id  ${NAME_OF_APP[$id]}  [${KIND_OF_APP[$id]}]  [${USB_OF_APP[$id]}]  (${LIB_OF_APP[$id]})"
  done
  for l in "${!LIBS[@]}"; do
    [[ -d "$l/steamapps/common" ]] || continue
    echo "Folders in $l/steamapps/common:"
    ls -1 "$l/steamapps/common" 2>/dev/null | sed 's/^/  /'
  done
}

while read -r dev; do
  uuid="$(lsblk -dno UUID "$dev")"; fs="$(lsblk -dno FSTYPE "$dev")"
  ulabel="$(clean "$(lsblk -dno LABEL "$dev")")"
  dlog "usb: dev=$dev uuid=$uuid fs=$fs label=$ulabel trusted=$(is_trusted "$uuid" && echo yes || echo no)"
  if ! is_trusted "$uuid"; then
    if fs_ok "$fs" && { autotrust_verify "$dev" "$uuid" || ask_trust "$dev" "$uuid"; }; then :
    else untrusted=$((untrusted+1)); continue; fi
  fi
  fs_ok "$fs" || { log "skipping $dev: filesystem '$fs' is not in the allowed list"; continue; }
  if [[ $PREFLIGHT -eq 0 ]] && ! serial_check "$dev" "$uuid"; then
    logn "not touching $dev ($ulabel): $SERIAL_WHY"; refused=$((refused+1)); continue
  fi

  mp="$(lsblk -dno MOUNTPOINT "$dev" | head -n1)"
  if [[ -z "$mp" ]]; then
    FRESH_MOUNT=1
    for _t in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
      udisksctl mount -b "$dev" --options nosuid,nodev >/dev/null 2>&1 || udisksctl mount -b "$dev" >/dev/null 2>&1
      mp="$(lsblk -dno MOUNTPOINT "$dev" | head -n1)"
      [[ -n "$mp" ]] && break
      sleep 0.5
    done
  fi
  [[ -n "$mp" && -d "$mp" ]] || continue
  if [[ -f "$(parked_mark "$uuid")" ]]; then
    wake_device "$uuid"; log "woke up: woke $dev before launching the game"
  elif [[ $FRESH_MOUNT -eq 1 ]]; then
    ( wake_device "$uuid" || true ) 9>&- &
    dlog "usb: woke $dev after a fresh mount (in the background)"
  fi

  opts=",$(findmnt -no OPTIONS --target "$mp" 2>/dev/null),"
  if [[ "$opts" != *,nosuid,* || "$opts" != *,nodev,* ]]; then
    if udisksctl unmount -b "$dev" >/dev/null 2>&1 && udisksctl mount -b "$dev" --options nosuid,nodev >/dev/null 2>&1; then
      mp="$(lsblk -dno MOUNTPOINT "$dev" | head -n1)"
      [[ -n "$mp" && -d "$mp" ]] || continue
      opts=",$(findmnt -no OPTIONS --target "$mp" 2>/dev/null),"
    fi
  fi
  if [[ "$opts" != *,nosuid,* || "$opts" != *,nodev,* ]]; then
    log "skipping $mp: not mounted with nosuid,nodev"; continue
  fi
  if [[ "$opts" == *,ro,* ]]; then
    dlog "usb: $dev was mounted read-only (opts=$opts) — trying to remount it read-write"
    if udisksctl unmount -b "$dev" >/dev/null 2>&1 && udisksctl mount -b "$dev" --options nosuid,nodev >/dev/null 2>&1; then
      mp="$(lsblk -dno MOUNTPOINT "$dev" | head -n1)"
      [[ -n "$mp" && -d "$mp" ]] || continue
      opts=",$(findmnt -no OPTIONS --target "$mp" 2>/dev/null),"
    fi
    if [[ "$opts" == *,ro,* ]]; then
      log "skipping $mp: the USB is mounted read-only"; continue
    fi
  fi
  dlog "usb: $dev mount=$mp opts=$opts"
  mp_real="$(realpath -e "$mp")" || continue
  if [[ $PREFLIGHT -eq 0 ]] && ! usb_copy_check "$mp_real"; then
    logn "not launching a game from $dev ($ulabel): $USB_COPY_WHY — place the correct copy: steam-usb-launch.sh --provision $uuid"
    refused=$((refused+1))
    [[ $FRESH_MOUNT -eq 1 ]] && udisksctl unmount -b "$dev" >/dev/null 2>&1
    continue
  fi

  # ---------- 2) Find games from appmanifest_<ID>.acf and compatdata/<number> ----------
  for sa in "$mp_real/steamapps" "$mp_real"/*/steamapps "$mp_real"/*/*/steamapps; do
    [[ -d "$sa" && ! -L "$sa" ]] || continue
    r="$(realpath -e "$sa")" || continue
    [[ "$r" == "$mp_real"/* ]] || continue
    LIBS["$(dirname "$r")"]=1
    for acf in "$r"/appmanifest_*.acf; do
      [[ -f "$acf" && ! -L "$acf" ]] || continue
      id="$(basename "$acf" .acf)"; id="${id#appmanifest_}"
      is_appid "$id" || continue
      idir="$(grep -m1 '"installdir"' "$acf" | sed 's/.*"installdir"[[:space:]]*"\(.*\)"/\1/')"
      if [[ -n "$idir" && ( "$idir" == */* || "$idir" == *..* || -L "$r/common/$idir" ) ]]; then
        log "skipping game APPID $id on $dev: installdir '$idir' is not safe"; refused=$((refused+1)); continue
      fi
      name="$(grep -m1 '"name"' "$acf" | sed 's/.*"name"[[:space:]]*"\(.*\)"/\1/')"
      LIB_OF_APP[$id]="$(dirname "$r")"
      NAME_OF_APP[$id]="$(clean "${name:-$id}")"
      KIND_OF_APP[$id]="steam"
      USB_OF_APP[$id]="${ulabel:-$uuid}"
      LABEL_OF_APP[$id]="$ulabel"
      UUID_OF_APP[$id]="$uuid"
    done
  done

  for cd in \
    "$mp_real/compatdata" \
    "$mp_real"/*/compatdata \
    "$mp_real"/*/*/compatdata \
    "$mp_real/steamapps/compatdata" \
    "$mp_real"/*/steamapps/compatdata \
    "$mp_real"/*/*/steamapps/compatdata
  do
    [[ -d "$cd" && ! -L "$cd" ]] || continue
    r="$(realpath -e "$cd" 2>/dev/null)" || continue
    [[ "$r" == "$mp_real"/* ]] || continue
    for entry in "$r"/*; do
      [[ -e "$entry" || -L "$entry" ]] || continue
      id="$(basename "$entry")"
      is_appid "$id" || continue
      if [[ -L "$entry" ]]; then
        er="$(realpath -e "$entry" 2>/dev/null || true)"
        if [[ -z "$er" || "$er" != "$mp_real"/* ]]; then
          log "skipping compatdata $id on $dev: the symlink points outside the media"; refused=$((refused+1)); continue
        fi
      fi
      [[ -d "$entry" ]] || continue
      if [[ -z "${LIB_OF_APP[$id]:-}" ]]; then
        LIB_OF_APP[$id]="$mp_real"
        NAME_OF_APP[$id]="$(compat_game_name "$entry" "$id")"
        KIND_OF_APP[$id]="compatdata"
        COMPAT_DIR_OF[$id]="$(realpath -e "$entry" 2>/dev/null)"   # the target of the symlink that will be created in Steam
        USB_OF_APP[$id]="${ulabel:-$uuid}"
        LABEL_OF_APP[$id]="$ulabel"
        UUID_OF_APP[$id]="$uuid"
      fi
    done
  done
done < <(usb_parts)

if [[ $SCAN_ONLY -eq 1 ]]; then show_found; exit 0; fi

# ---------- preflight mode ----------
# Passes when a Steam game and/or a non-Steam game (compatdata/<number>) is found on the same media (there may be several, as long as they are on one USB/SSD)
if [[ $PREFLIGHT -eq 1 ]]; then
  pf_id=""; pf_uuid=""; pf_multi=0; pf_steam=0; pf_compat=0
  for id in $(printf '%s\n' "${!LIB_OF_APP[@]}" | sort -n); do
    [[ -n "$pf_uuid" && "$pf_uuid" != "${UUID_OF_APP[$id]}" ]] && pf_multi=1
    [[ -n "$pf_uuid" ]] || pf_uuid="${UUID_OF_APP[$id]}"
    if [[ "${KIND_OF_APP[$id]}" == "steam" ]]; then pf_steam=$((pf_steam+1)); else pf_compat=$((pf_compat+1)); fi
    if [[ -z "$pf_id" ]] || { [[ "${LABEL_OF_APP[$id]}" == "$id" && "${LABEL_OF_APP[$pf_id]}" != "$pf_id" ]]; }; then pf_id="$id"; fi
  done
  if [[ -z "$pf_id" ]]; then
    echo "No Steam game or compatdata/<number> folder found on the USB — cancelling the installation"
    [[ $untrusted -gt 0 ]] && echo "($untrusted USB(s) that were not allowed were not touched)"
    exit 2
  fi
  if [[ $pf_multi -eq 1 ]]; then echo "Games found on more than one USB/SSD — cannot tell which, cancelling (plug in one at a time)"; show_found; exit 3; fi
  [[ -f "$VDF" ]] || { echo "$VDF not found — open Steam and log in at least once before installing (or set STEAM_ROOT)"; exit 4; }
  command -v python3 >/dev/null 2>&1 || { echo "python3 is required to add a library to Steam"; exit 4; }
  echo "Target found: ${NAME_OF_APP[$pf_id]} (ID $pf_id, ${KIND_OF_APP[$pf_id]}) on USB Label '${LABEL_OF_APP[$pf_id]}'  [$pf_steam Steam game(s), $pf_compat non-Steam]"
  [[ -n "${PREFLIGHT_OUT:-}" ]] && printf '%s\t%s\t%s\n' "${UUID_OF_APP[$pf_id]}" "$pf_id" "${NAME_OF_APP[$pf_id]}" > "$PREFLIGHT_OUT"
  exit 0
fi

if [[ ${#LIB_OF_APP[@]} -eq 0 ]]; then
  if [[ $untrusted -gt 0 ]]; then
    die "Found USB(s) that are not trusted yet ($untrusted), so nothing was touched — if they are yours, run: $0 --setup"
  fi
  [[ $refused -gt 0 ]] && die_n "not launching: a trusted USB failed the security checks ($refused item(s)) — see the reasons with: $0 --log"
  die "No Steam game or compatdata/<number> found on a trusted USB (try: $0 --diag)"
fi

# ---------- 2b) non-Steam: create the symlink compatdata/<ID> -> $STEAM_ROOT/steamapps/compatdata/<ID> (plug in again = recreated) ----------
# Only for IDs that are non-Steam shortcuts (>= SHORTCUT_MIN_ID) — the prefixes of regular Steam games (small appids) are not touched
for id in "${!COMPAT_DIR_OF[@]}"; do
  is_shortcut_id "$id" || continue
  [[ -n "${COMPAT_DIR_OF[$id]}" ]] || continue
  link_compat "${UUID_OF_APP[$id]}" "$id" "${COMPAT_DIR_OF[$id]}"
done
if [[ $LINK_ONLY -eq 1 ]]; then
  if [[ -s "$LINKS" ]]; then cut -f2,3,4 "$LINKS" | sed 's/\t/  /; s/\t/ -> /'; else echo "No non-Steam games (compatdata/<ID> that are shortcuts) found on trusted media"; fi
  exit 0
fi

# ---------- 2c) non-Steam: prepare the shortcut in the Library (Target from shortcuts.json / auto-detected) ----------
sc_prepare

# ---------- 3) Choose the game ----------
if [[ -z "$APPID" && -n "$WANT_NAME" ]]; then
  want="${WANT_NAME,,}"
  for id in "${!NAME_OF_APP[@]}"; do
    n="${NAME_OF_APP[$id]}"; n="${n,,}"
    if [[ "$n" == "${want//_/ }" || "${n// /_}" == "$want" ]]; then APPID="$id"; break; fi
  done
  [[ -n "$APPID" ]] || { show_found; die "No game named '$WANT_NAME' found on a trusted USB"; }
fi
if [[ -z "$APPID" ]]; then
  m=""; mc=0
  for id in "${!LIB_OF_APP[@]}"; do
    [[ "${LABEL_OF_APP[$id]}" == "$id" ]] && { m="$id"; mc=$((mc+1)); }
  done
  [[ $mc -eq 1 ]] && APPID="$m"
fi
if [[ -z "$APPID" ]]; then
  if [[ ${#LIB_OF_APP[@]} -eq 1 ]]; then
    APPID="${!LIB_OF_APP[@]}"
  else
    if in_game_mode; then show_found; die "Several games were found on the USB and Game Mode cannot ask you to choose — set it with: $0 --default name|ID"; fi
    list=(); for id in "${!LIB_OF_APP[@]}"; do list+=("$id" "${NAME_OF_APP[$id]} [${KIND_OF_APP[$id]} | ${USB_OF_APP[$id]}]"); done
    if command -v kdialog >/dev/null && [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then APPID="$(kdialog --menu "Choose a game" "${list[@]}")"
    elif command -v zenity >/dev/null && [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then APPID="$(zenity --list --column=ID --column=Game "${list[@]}")"
    else printf '%s\n' "${list[@]}" | paste - -; read -rp "ID: " APPID </dev/tty; fi
  fi
fi
is_appid "$APPID" || die "invalid ID"
[[ -v "LIB_OF_APP[$APPID]" ]] || { show_found; die "ID $APPID was not found on a trusted USB (try: $0 --diag)"; }
LIB="${LIB_OF_APP[$APPID]}"
if [[ "$LIB" == *\"* || "$LIB" == *\\* || "$LIB" == *$'\n'* ]]; then
  die "the path contains forbidden characters, refusing for safety"
fi
log "found ${NAME_OF_APP[$APPID]} (${KIND_OF_APP[$APPID]}) on USB '${USB_OF_APP[$APPID]}' at $LIB (user $USER_NAME)"

wait_storage_ready() {
  local lib="$1" id="$2" i max="${STORAGE_WAIT:-30}" t0=$SECONDS
  for ((i=0; i<max*10; i++)); do
    if timeout 5 test -d "$lib"; then
      if [[ -f "$lib/steamapps/appmanifest_$id.acf" || -d "$lib/compatdata/$id" || -d "$lib/steamapps/compatdata/$id" ]]; then
        dlog "storage ready (waited $((SECONDS-t0)) seconds)"; return 0
      fi
      if find "$lib" -maxdepth 3 -type d -path "*/compatdata/$id" 2>/dev/null | head -n1 | grep -q .; then
        dlog "storage ready (waited $((SECONDS-t0)) seconds)"; return 0
      fi
    fi
    sleep 0.1
  done
  dlog "storage still unreadable after waiting ${max} seconds"
  return 1
}
wait_storage_ready "$LIB" "$APPID" || log "warning: the game/compatdata paths were still not fully readable within ${STORAGE_WAIT:-30} seconds — will try launching the game anyway"

launch_bg() {
  if command -v setsid >/dev/null 2>&1; then setsid -f "$@" >>"$LOGFILE" 2>&1 9>&-
  else "$@" >>"$LOGFILE" 2>&1 9>&- &
  fi
}
SETTLE_REF=""
steam_settle() {
  local i found=no max="${STEAM_SETTLE:-15}" f="$LIB/steamapps/libraryfolder.vdf"
  for ((i=0; i<max*10; i++)); do
    if [[ -f "$f" && ( -z "$SETTLE_REF" || "$f" -nt "$SETTLE_REF" ) ]]; then found=yes; break; fi
    sleep 0.1
  done
  [[ $found == yes ]] && sleep "${STEAM_SETTLE_GRACE:-1}"
  dlog "settle: new libraryfolder.vdf=$found (waited ${i} rounds x0.1s)"
}

# ---------- 4) Register the library in Steam ----------
lib_registered() {
  [[ -d "$LIB/steamapps" ]] || return 0
  grep -qF "\"$LIB\"" "$VDF" 2>/dev/null
}

add_library_vdf() {
  local bak_pre=0
  lib_registered && return 0
  [[ -e "$VDF.bak" ]] && bak_pre=1
  cp -n "$VDF" "$VDF.bak" 2>/dev/null
  [[ $bak_pre -eq 0 && -e "$VDF.bak" ]] && : > "$CONF_DIR/vdf_bak_created"
  python3 - "$VDF" "$LIB" <<'PY' || return 1
import re, sys
vdf, lib = sys.argv[1], sys.argv[2]
s = open(vdf, encoding="utf-8").read()
idx = [int(x) for x in re.findall(r'^\t"(\d+)"\s*$', s, re.M)]
n = max(idx) + 1 if idx else 0
block = f'\t"{n}"\n\t{{\n\t\t"path"\t\t"{lib}"\n\t\t"label"\t\t""\n\t\t"apps"\n\t\t{{\n\t\t}}\n\t}}\n'
i = s.rstrip().rfind("}")
open(vdf, "w", encoding="utf-8").write(s[:i] + block + s[i:])
PY
  lib_registered || return 1
  grep -qxF "$LIB" "$CONF_DIR/added_libraries" 2>/dev/null || echo "$LIB" >> "$CONF_DIR/added_libraries"
  return 0
}
[[ -f "$VDF" ]] || die "$VDF not found — open Steam and log in at least once first (or set STEAM_ROOT)"
[[ -t 0 ]] || wait_session || die_n "the session is not ready (Game Mode, Steam or DISPLAY not found), so Steam is not started by the script"
GAME_MODE_ON=0; in_game_mode && GAME_MODE_ON=1
import_sys_display; import_steam_env
if [[ $GAME_MODE_ON -eq 1 ]]; then wait_steam_ready || die_n "timed out waiting for Steam in Game Mode to start"; import_steam_env; fi
if [[ -d "$LIB/steamapps" || $NEED_SC -eq 1 ]]; then
  if lib_registered && [[ $NEED_SC -eq 0 ]]; then
    log "Steam already has this USB's storage"
  else
    if pgrep -x steam >/dev/null && [[ -n "$(running_ids)" ]]; then
      die_n "another game is running — Steam is not closed, to avoid corrupting the game/saves; close the game and plug this USB in again"
    fi
    for attempt in 1 2; do
      SETTLE_REF="$(mktemp)"; sleep 0.05
      if steam_procs_up; then
        if [[ $GAME_MODE_ON -eq 1 ]]; then
          logn "Game Mode: after adding the USB's storage/shortcuts Steam must be restarted — the Game Mode screen will restart for a moment (attempt $attempt)"
        else
          logn "closing Steam to add the USB's storage/shortcuts, then reopening it (attempt $attempt)..."
        fi
        stop_steam || die_n "failed to close Steam, so libraryfolders.vdf is not edited"
      fi
      if ! lib_registered; then
        add_library_vdf || die_n "failed to edit libraryfolders.vdf (a backup file exists at $VDF.bak)"
        log "added the USB's storage ($LIB) to Steam"
      fi
      if [[ $NEED_SC -eq 1 ]]; then
        sc_apply && log "added/updated shortcuts in the Steam Library" || logn "creating the shortcuts in Steam was incomplete — see: $0 --log"
      fi
      if [[ $GAME_MODE_ON -eq 1 ]]; then
        dlog "Game Mode: waiting for the session to start a new Steam"
        sleep 1
        wait_steam_ready || die_n "Steam did not come back after adding the storage"
        import_steam_env force
      else
        steam_procs_up && die_n "Steam was started before it was reopened — close Steam yourself and plug the USB in again"
        log "reopening Steam to load the new storage..."
        launch_bg steam -silent
        wait_steam_ready || log "warning: timed out waiting for Steam to start"
      fi
      [[ $NEED_SC -eq 1 || -d "$LIB/steamapps" ]] || die_n "no library found on the USB after Steam restarted"
      [[ -d "$LIB/steamapps" ]] && steam_settle
      [[ $NEED_SC -eq 1 ]] && sleep "${SC_SETTLE:-3}"
      rm -f "$SETTLE_REF"; SETTLE_REF=""
      if lib_registered; then log "Steam has loaded the new storage"; break; fi
      [[ $attempt -eq 2 ]] && die_n "Steam overwrote libraryfolders.vdf until the storage was lost (tried 2 rounds)"
      log "the storage disappeared from libraryfolders.vdf after Steam restarted — trying one more round"
    done
  fi
fi

# ---------- 5) Launch (or verify) ----------
action="rungameid"; [[ $VERIFY -eq 1 ]] && action="validate"
# Steam game: use the APPID directly (as before) | non-Steam game: the compatdata number is the shortcut's appid -> converted to a 64-bit game id
LAUNCH_ID="$APPID"
if [[ "${KIND_OF_APP[$APPID]}" == "compatdata" ]] && is_shortcut_id "$APPID"; then
  [[ $VERIFY -eq 0 ]] || die "non-Steam games cannot use --verify (there are no game files in Steam to verify)"
  LAUNCH_ID="$(shortcut_gameid "$APPID")"
fi
dlog "launch: action=$action id=$APPID launch_id=$LAUNCH_ID kind=${KIND_OF_APP[$APPID]} game_mode_on=${GAME_MODE_ON:-0}"
launch_steam_game() {
  if [[ $GAME_MODE_ON -eq 1 ]]; then
    import_steam_env
    launch_bg steam -ifrunning "steam://$action/$LAUNCH_ID"
  elif pgrep -x steam >/dev/null; then
    launch_bg steam "steam://$action/$LAUNCH_ID"
  else
    launch_bg steam -silent "steam://$action/$LAUNCH_ID"
  fi
}
[[ $FRESH_MOUNT -eq 1 && "${LAUNCH_DELAY:-0}" != "0" ]] && sleep "$LAUNCH_DELAY"
launch_steam_game
log "$action ${NAME_OF_APP[$APPID]} ($APPID) [${KIND_OF_APP[$APPID]}]${LAUNCH_ID:+ -> steam://$action/$LAUNCH_ID}"

if [[ $VERIFY -eq 0 ]]; then
  stop_watcher "${UUID_OF_APP[$APPID]}"
  launch_bg bash "$SELF" --watch "${UUID_OF_APP[$APPID]}" "$APPID" "$LIB"
  dlog "started the watcher that closes the game when the USB is unplugged (uuid=${UUID_OF_APP[$APPID]})"
fi

if [[ $VERIFY -eq 0 && "${LAUNCH_VERIFY:-20}" != "0" ]]; then
  _tries=0
  while :; do
    _up=0
    for ((_i=0; _i<${LAUNCH_VERIFY:-20}*4; _i++)); do
      [[ -n "$(game_roots "$APPID")" ]] && { _up=1; break; }
      [[ -e "/dev/disk/by-uuid/${UUID_OF_APP[$APPID]}" ]] || break 2
      sleep 0.25
    done
    [[ $_up -eq 1 ]] && { dlog "launch: the game is up (launch attempt $((_tries+1)))"; break; }
    [[ $_tries -ge ${LAUNCH_RETRIES:-2} ]] && { log "warning: the game is still not up after $((_tries+1)) launch attempts — see the cause: $0 --log"; break; }
    _tries=$((_tries+1))
    log "the game is not up yet — launching again, attempt $_tries"
    wait_storage_ready "$LIB" "$APPID" || true
    sleep 0.5
    launch_steam_game
  done
fi
