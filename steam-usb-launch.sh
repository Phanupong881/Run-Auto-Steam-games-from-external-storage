#!/usr/bin/env bash
# steam-usb-launch.sh (เวอร์ชันเสริมความปลอดภัย + dynamic + รองรับทั้ง Steam และ non-Steam)
#
# รองรับทั้ง:
#   1) เกม Steam ปกติ: steamapps/appmanifest_<APPID>.acf
#        -> เพิ่ม storage (library) ของสื่อนั้นลง Steam ให้เอง แล้วรันด้วย steam://rungameid/<APPID>   (ทำงานเหมือนเดิมทุกอย่าง)
#   2) เกมนอก Steam (non-Steam shortcut) ที่มี prefix: compatdata/<ตัวเลข>
#      เช่น /run/media/deck/4508340/steamapps/compatdata/2396002357 (ที่รากสื่อ, โฟลเดอร์ย่อย หรือใต้ steamapps)
#        -> สร้าง symlink  $STEAM_ROOT/steamapps/compatdata/<ID>  ->  โฟลเดอร์ compatdata/<ID> บนสื่อ
#           (เช่น /home/deck/.local/share/Steam/steamapps/compatdata/2396002357)
#        -> ถอดสื่อ / eject = ลบ symlink ให้ (ลบเฉพาะ symlink ที่สคริปต์สร้างเอง ไม่แตะข้อมูลจริงบนสื่อ)  เสียบใหม่ = สร้างใหม่
#        -> รันเกมด้วย steam://rungameid/<game id 64 บิต> ที่คำนวณจากเลข compatdata: (ID<<32)|0x02000000
#           (ไม่ต้องสร้าง shortcut เอง: สคริปต์เพิ่ม shortcut + ตั้ง Proton ใน Steam Library ให้เอง; Target แก้ได้ใน shortcuts.json)
#
# หลักการ: จะแตะต้อง USB ก็ต่อเมื่อ UUID ของมันอยู่ในรายการ trust ที่ผู้ใช้อนุมัติเอง
#          USB แปลกหน้าจะไม่ถูก mount, สแกน หรือรันอะไรทั้งสิ้น
#          (การ trust ผูกกับ UUID เสมอ เพราะ Label ปลอมได้)

#
# ใช้:
#   ./steam-usb-launch.sh [ชื่อเกม|ID]          รันเกม (ไม่ใส่ = ตาม default ใน games.conf, ค่าเริ่มต้น auto)
#   ./steam-usb-launch.sh --setup               trust USB ที่เสียบอยู่ (ถามยืนยัน) เพิ่ม library เข้า Steam แล้วรันเกมทันที
#   ./steam-usb-launch.sh --preflight | --verify [ชื่อ|ID] | --scan | --diag
#   ./steam-usb-launch.sh --trust [UUID|LABEL] | --untrust UUID | --trusted | --rebind UUID
#   ./steam-usb-launch.sh --list | --add ชื่อ ID | --default auto|ชื่อ|ID
#   ./steam-usb-launch.sh --provision [UUID|LABEL] [--yes] | --unprovision | --autotrust on|off | --strict on|off
#   ./steam-usb-launch.sh --link                สร้าง symlink compatdata ของเกม non-Steam บนสื่อที่ trust ทันที (ไม่รันเกม)
#   ./steam-usb-launch.sh --links               ดู symlink compatdata ที่สคริปต์สร้างไว้
#   ./steam-usb-launch.sh --unlink [UUID]       ลบ symlink compatdata ที่สคริปต์สร้างไว้ (ไม่ระบุ = ทั้งหมด; ไม่แตะข้อมูลบนสื่อ)
#   ./steam-usb-launch.sh --park | --wake | --eject [--force] | --status | --autopark on|off|วินาที | --boot
#   (อัตโนมัติ) ถอด USB ขณะเล่น -> ปิดเกม + ลบ symlink compatdata ; ปิดเกมแล้วพัก (sync + standby) ดึงออกได้โดยไม่ต้อง eject
#   (อัตโนมัติ) ทุกครั้งที่สคริปต์เริ่ม จะเคลียร์ symlink ของสื่อที่ถอดไปแล้วแต่ยังตกค้างอยู่ด้วย
#   ./steam-usb-launch.sh --shortcuts           ดู shortcuts.json (รายการ shortcut + Target) และของที่สคริปต์สร้างไว้ใน Steam
#   ./steam-usb-launch.sh --target ID "path"    แก้ Target (.exe) ของ shortcut นั้น (path เต็ม หรือเทียบจาก drive_c)  ;  --edit-shortcuts = เปิดไฟล์แก้เอง
#   ./steam-usb-launch.sh --start-in ID "path"  แก้ Start in (โฟลเดอร์เริ่มต้น) ของ shortcut นั้น (ว่าง = โฟลเดอร์ของ .exe)
#   ข้อมูล shortcut เก็บแยกเป็น JSON ไปกับสื่อ: shortcuts.json บน USB/SSD ข้างสำเนา steam-usb-launch.sh  (ต่อ ID: Name, Target, Start in, Launch options, Proton, Disabled ; ไฟล์เก่าในเครื่อง ~/.config/steam-usb-launch/shortcuts.conf|json คัดลอกขึ้น SSD ให้เอง)
#   ./steam-usb-launch.sh --unregister-steam    ถอน symlink compatdata, storage, shortcut + Proton mapping ที่สคริปต์เพิ่มไว้ใน Steam (install-autorun.sh --remove เรียกใช้ตัวนี้)
#   (อัตโนมัติ) เสียบ SSD ใหม่ที่มี compatdata/<ID> -> หา .exe ใน prefix จด Target ลง shortcuts.json แล้วสร้าง shortcut + Proton ใน Library
#               (ปิด Steam ชั่วคราวแบบเดียวกับตอนเพิ่ม storage; ถ้ามี shortcut ของ ID นั้นอยู่แล้วจะใช้ Exe เดิม ไม่ทับ; ปิดฟีเจอร์: conf shortcuts=off)
#   ./steam-usb-launch.sh --check               ตรวจสคริปต์เทียบกับ GitHub (ออนไลน์) / ไฟล์ที่ดาวน์โหลดไว้ (ออฟไลน์) และตรวจโครงสร้าง shortcuts.json บนสื่อ
#   ./steam-usb-launch.sh --github-check block|warn|off   ไม่ตรงกับ GitHub = ปฏิเสธรัน (block, ค่าเริ่มต้น) | เตือนแล้วรันต่อ (warn) | ไม่ตรวจ (off)
#   (อัตโนมัติ) ทุกครั้งที่รันเกม: ออนไลน์ = เทียบกับ GitHub ; ออฟไลน์ = ใช้ไฟล์ที่ตัวติดตั้งดาวน์โหลดไว้ในที่ปลอดภัยเป็นตัวตรวจ ; shortcuts.json โครงสร้างไม่ตรง = ไม่ใช้ไฟล์นั้นสร้าง shortcut
#   env: GH_CHECK=block|warn|off  GH_CHECK_TTL (วินาที จำผลตรวจ, ค่าเริ่มต้น 900)  GH_REPO=user/repo  GH_REF=branch
#   env: SHORTCUT_MIN_ID (ค่าเริ่มต้น 2147483648) = เลข compatdata ที่ >= ค่านี้ ถือเป็น shortcut non-Steam
#        ALLOWED_FS, GAME_MODE, STORAGE_WAIT, LAUNCH_DELAY, SYNC_EVERY, LAUNCH_VERIFY, LAUNCH_RETRIES, WATCH_INTERVAL

set -u

USER_NAME="$(id -un)"

# ---------- หา Steam root ตามผู้ใช้ที่รันอยู่ ----------
if [[ -z "${STEAM_ROOT:-}" ]]; then
  for c in "$HOME/.local/share/Steam" "$HOME/.steam/steam" "$HOME/.steam/root"; do
    if [[ -f "$c/steamapps/libraryfolders.vdf" ]]; then STEAM_ROOT="$(realpath "$c")"; break; fi
  done
  STEAM_ROOT="${STEAM_ROOT:-$HOME/.local/share/Steam}"
fi
VDF="$STEAM_ROOT/steamapps/libraryfolders.vdf"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/steam-usb-launch"
CONF="$CONF_DIR/games.conf"
TRUSTED="$CONF_DIR/trusted_uuids"
LINKS="$CONF_DIR/compat_links"                       # symlink compatdata ที่สคริปต์สร้าง: UUID<TAB>ID<TAB>link<TAB>target
LINKS_LOCK="$CONF_DIR/compat_links.lock"
SHORTCUT_MIN_ID="${SHORTCUT_MIN_ID:-2147483648}"      # appid ของ shortcut non-Steam ใน Steam มี bit สูงสุดเปิดเสมอ (>= 2^31)
ALLOWED_FS="${ALLOWED_FS:-ext4 btrfs xfs f2fs}"   # filesystem ที่ยอมรับ (แก้ได้ด้วย env)
LOCK="${XDG_RUNTIME_DIR:-/tmp}/steam-usb-launch.lock"
DECLINED="${XDG_RUNTIME_DIR:-/tmp}/steam-usb-declined"   # USB ที่กดปฏิเสธ (หายเมื่อรีบูต)

# ---------- log ลงไฟล์ (ดูด้วย: --log) ----------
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

# ---------- Game Mode (gamescope-session บน CachyOS) ----------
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
  dlog "session ยังไม่พร้อม (ไม่มี DISPLAY, ไม่พบ Game Mode/Steam) — รอสูงสุด 150 วินาที"
  for i in $(seq 1 150); do
    in_game_mode && { dlog "พบ Game Mode หลังรอ ${i}s"; return 0; }
    pgrep -x steam >/dev/null && { dlog "พบ Steam หลังรอ ${i}s"; return 0; }
    [[ -n "$(sysenv_get DISPLAY)$(sysenv_get WAYLAND_DISPLAY)" ]] && { import_sys_display; dlog "พบ DISPLAY ใน systemd env หลังรอ ${i}s"; return 0; }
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

# ---------- ตรวจรูปแบบ input ----------
is_appid() { [[ "$1" =~ ^[0-9]{1,20}$ ]]; }
is_name()  { [[ "$1" =~ ^[A-Za-z0-9_.-]{1,64}$ ]]; }
is_uuid()  { [[ "$1" =~ ^[A-Fa-f0-9-]{4,64}$ ]]; }
is_key()   { [[ "$1" =~ ^[[:print:]]{1,64}$ ]]; }
clean()    { printf '%s' "$1" | tr -cd '[:alnum:] ._-' | cut -c1-60; }
fs_ok()    { [[ " $ALLOWED_FS " == *" $1 "* ]]; }
is_shortcut_id() { [[ "$1" =~ ^[0-9]{1,10}$ ]] && (( 10#$1 >= SHORTCUT_MIN_ID && 10#$1 <= 4294967295 )); }
shortcut_gameid() { printf '%u' $(( (10#$1 << 32) | 0x02000000 )); }   # appid ของ shortcut -> game id 64 บิตที่ steam://rungameid/ ต้องใช้

# ---------- ไฟล์ตั้งค่า ----------
mkdir -p "$CONF_DIR" && chmod 700 "$CONF_DIR"
if [[ ! -f "$CONF" ]]; then
  cat > "$CONF" <<'EOF'
# รูปแบบ: ชื่อ=ID  (ไม่ต้องใส่ก็ได้ สคริปต์ค้นหาเกมจาก appmanifest และ compatdata/<ตัวเลข> บน USB ที่ trust ให้เอง)
default=auto
autotrust=on
EOF
fi
[[ -f "$TRUSTED" ]] || { echo "# UUID ของ USB ที่อนุมัติแล้ว (จัดการด้วย --trust / --untrust)" > "$TRUSTED"; }
chmod 600 "$CONF" "$TRUSTED"

conf_get() { awk -F= -v k="$1" 'tolower($1)==tolower(k){sub(/^[^=]*=/,""); print; exit}' "$CONF"; }
conf_set() {
  local tmp; tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")" || return 1
  awk -F= -v k="$1" -v v="$2" 'BEGIN{d=0} tolower($1)==tolower(k){print k"="v; d=1; next} {print} END{if(!d) print k"="v}' "$CONF" > "$tmp" \
    && mv "$tmp" "$CONF" && chmod 600 "$CONF"
}
is_trusted() { awk -v u="$1" '$1==u{f=1} END{exit !f}' "$TRUSTED"; }

# ---------- ฟังก์ชันช่วยเรื่อง USB ----------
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

# ---------- ค้นหา compatdata/<ตัวเลข> บนสื่อ ----------
compatdata_dirs() {   # $1=mount point -> พิมพ์ path โฟลเดอร์ compatdata จริงบนสื่อนั้น (ไม่ตาม symlink ออกนอกสื่อ)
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
compat_game_name() {   # $1=path โฟลเดอร์ compatdata/<id> $2=id -> ชื่อเกมที่อ่านได้จาก prefix หรือชื่อเริ่มต้น
  local pdir="$1" id="$2" n=""
  if [[ -f "$pdir/pfx/drive_c/users/steamuser/Desktop/game_name.txt" ]]; then
    n="$(head -n1 "$pdir/pfx/drive_c/users/steamuser/Desktop/game_name.txt" 2>/dev/null || true)"
  fi
  n="$(clean "$n")"
  [[ -n "$n" ]] && { echo "$n"; return 0; }
  echo "compatdata-$id"
}

# ---------- ถอด USB = ออกจากเกม ----------
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
cd / 2>/dev/null || true
WATCH_INTERVAL="${WATCH_INTERVAL:-2}"
AUTOPARK_DEFAULT=3
if [[ "$(conf_get autopark)" == "180" ]]; then conf_set autopark "$AUTOPARK_DEFAULT" && dlog "ย้ายค่า autopark เก่า 180 -> $AUTOPARK_DEFAULT วินาที"; fi
# >>> compat-links
# ---------- non-Steam: symlink compatdata/<ID> บนสื่อ -> $STEAM_ROOT/steamapps/compatdata/<ID> ----------
# Steam เปิด shortcut non-Steam แล้วหา prefix ที่ $STEAM_ROOT/steamapps/compatdata/<ID> แต่ prefix จริงอยู่บน SSD จึงทำ symlink ไว้ให้
# และลบเมื่อสื่อถูกถอด (ไม่ให้เหลือ link ค้าง/Steam สร้าง prefix เปล่าทับ)
# ความปลอดภัย: แตะเฉพาะ symlink ที่ชี้ไปที่ target ที่จดไว้ ไม่ลบโฟลเดอร์จริงที่มีข้อมูล ไม่ทับ symlink ของคนอื่น
link_recorded() { awk -F'\t' -v l="$1" '$3==l{f=1} END{exit !f}' "$LINKS" 2>/dev/null; }
link_record() {   # $1=uuid $2=id $3=link $4=target
  local tmp
  tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")" || return 1
  { [[ -f "$LINKS" ]] && awk -F'\t' -v l="$3" '$3!=l' "$LINKS"; printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; } > "$tmp" \
    && mv "$tmp" "$LINKS" && chmod 600 "$LINKS"
}
link_compat() {   # $1=uuid $2=ID $3=โฟลเดอร์ compatdata/<ID> จริงบนสื่อ ; 0 = มี link ที่ถูกต้องพร้อมใช้
  local uuid="$1" id="$2" target="$3" dir link rc
  is_appid "$id" || return 1
  [[ -d "$target" && ! -L "$target" ]] || return 1
  [[ -d "$STEAM_ROOT/steamapps" ]] || { dlog "link: ไม่พบ $STEAM_ROOT/steamapps — ข้ามการสร้าง link $id"; return 1; }
  dir="$STEAM_ROOT/steamapps/compatdata"; link="$dir/$id"
  mkdir -p "$dir" 2>/dev/null || return 1
  (
    flock -w 10 200 || exit 1
    if [[ -L "$link" ]]; then
      cur="$(readlink "$link")"
      if [[ "$cur" == "$target" ]]; then
        :   # ถูกต้องอยู่แล้ว
      elif link_recorded "$link" || [[ ! -e "$link" ]]; then
        rm -f -- "$link" && ln -s -- "$target" "$link" || exit 1   # link เก่าของสคริปต์/link ค้างที่ปลายทางหาย -> ชี้ใหม่
        log "อัปเดต link compatdata $id -> $target"
      else
        logn "ไม่สร้าง link compatdata $id: $link เป็น symlink อื่นที่ชี้ไป $cur (ย้าย/ลบเองถ้าต้องการให้ชี้ไป $target)"; exit 2
      fi
    elif [[ -e "$link" ]]; then
      if [[ -d "$link" ]] && rmdir -- "$link" 2>/dev/null; then   # โฟลเดอร์ว่าง (เช่น Steam สร้างทิ้งไว้) -> แทนที่ได้
        ln -s -- "$target" "$link" || exit 1
        log "สร้าง link compatdata $id -> $target (แทนโฟลเดอร์ว่าง)"
      else
        logn "ไม่สร้าง link compatdata $id: $link เป็นโฟลเดอร์/ไฟล์จริงที่มีข้อมูล (ไม่ทับให้) — ย้ายหรือลบเองถ้าต้องการใช้ prefix บนสื่อ"; exit 3
      fi
    else
      ln -s -- "$target" "$link" || exit 1
      log "สร้าง link compatdata $id -> $target"
    fi
    link_record "$uuid" "$id" "$link" "$target"
  ) 200>"$LINKS_LOCK"
  rc=$?
  [[ $rc -eq 0 ]] || dlog "link: สร้าง link $id ไม่สำเร็จ (rc=$rc)"
  return $rc
}
unlink_compat() {   # $1=UUID (ว่าง = ทุกรายการ) ; ลบ symlink ที่สคริปต์สร้างไว้ (เฉพาะที่ยังชี้ไป target เดิม) แล้วลบรายการ
  [[ -s "$LINKS" ]] || return 0
  (
    flock -w 10 200 || exit 1
    tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")" || exit 1
    while IFS=$'\t' read -r u id link target; do
      [[ -n "$link" ]] || continue
      if [[ -z "$1" || "$u" == "$1" ]]; then
        if [[ -L "$link" && "$(readlink "$link")" == "$target" ]]; then
          rm -f -- "$link" && log "ลบ link compatdata $id (สื่อถูกถอด/สั่งลบ)"
        fi
      else
        printf '%s\t%s\t%s\t%s\n' "$u" "$id" "$link" "$target" >> "$tmp"
      fi
    done < "$LINKS"
    mv "$tmp" "$LINKS" && chmod 600 "$LINKS"
  ) 200>"$LINKS_LOCK"
  return 0
}
clean_stale_links() {   # ลบ link ของสื่อที่ถอดไปแล้วแต่ยังตกค้าง (ถอดตอนไม่มี watcher/ปิดเครื่อง) — เรียกทุกครั้งที่สคริปต์เริ่ม
  [[ -s "$LINKS" ]] || return 0
  local u id link target gone=" "
  while IFS=$'\t' read -r u id link target; do
    [[ -n "$u" ]] || continue
    [[ -e "${BYUUID:-/dev/disk/by-uuid}/$u" ]] && continue   # ยังเสียบอยู่ (ตรวจจาก by-uuid ไม่แตะดิสก์ ไม่ปลุก SSD)
    [[ "$gone" == *" $u "* ]] && continue
    gone+="$u "
    dlog "link: สื่อ UUID $u ถูกถอดไปแล้ว — เคลียร์ link ตกค้าง"
    unlink_compat "$u"
  done < "$LINKS"
  return 0
}
# <<< compat-links
# >>> shortcuts
# ---------- non-Steam: สร้าง/อัปเดต shortcut ใน Steam Library ให้เอง (แก้ Target ง่าย ๆ ใน shortcuts.json) ----------
# เสียบ SSD ที่มี compatdata/<ID> (ID >= SHORTCUT_MIN_ID) -> สคริปต์เพิ่ม shortcut (appid = ID) ลง shortcuts.vdf ของ Steam
#   พร้อมตั้ง Proton ให้ใน config.vdf (CompatToolMapping) ; เลข ID เดียวกับโฟลเดอร์ compatdata จึงใช้ prefix บน SSD ตรง ๆ
# Target (.exe) ตรวจเจอเองจาก prefix แล้วจดไว้ใน shortcuts.json — แก้ Target ในไฟล์นั้นได้เลย (หรือ --target ID "path")
#   ถ้ามี shortcut ของ ID นี้ใน Steam อยู่แล้ว จะใช้ Exe เดิมของมัน ไม่ทับ
# ต้องปิด Steam ระหว่างแก้ไฟล์ (ใช้ขั้นตอนเดียวกับการเพิ่ม storage) และทำเฉพาะเมื่อมีอะไรต้องเปลี่ยนจริง
# ตอนถอด SSD จะไม่ลบ shortcut ออกจาก Library (ลบเองใน Steam หรือถอนด้วย install-autorun.sh --remove)
SHORTCUTS_LOCAL="$CONF_DIR/shortcuts.json"      # ไฟล์รุ่นก่อน (อยู่ในเครื่อง) — ใช้เป็นแหล่งคัดลอกค่าไปไว้บนสื่อเท่านั้น
SHORTCUTS_OLD="$CONF_DIR/shortcuts.conf"        # ไฟล์รูปแบบเก่า (INI) — แปลงเป็น JSON ให้เองครั้งเดียว
SHORTCUTS="$SHORTCUTS_LOCAL"                    # path จริงถูกกำหนดต่อสื่อ (sc_file_for): shortcuts.json อยู่บน USB/SSD ข้างสำเนา steam-usb-launch.sh
SC_CREATED="$CONF_DIR/created_shortcuts"       # ID<TAB>shortcut(0/1)<TAB>proton-mapping(0/1) : ของที่สคริปต์สร้างเอง (ใช้ตอนถอน)
DEFAULT_PROTON="${DEFAULT_PROTON:-proton_experimental}"
NEED_SC=0; SC_SPEC_FILE=""
SC_NAME=""; SC_EXE=""; SC_DIR=""; SC_DIRX=0; SC_OPT=""; SC_PROTON=""
declare -A SC_EXISTING=()
declare -A SC_EXISTING_SD=()
declare -A SC_RESETCHK=()   # ไฟล์ shortcuts.json ที่ตรวจแล้วว่าเป็นตัวอย่างจาก GitHub หรือไม่ (รอบนี้)
declare -A SC_VCACHE=()   # ผลตรวจโครงสร้าง shortcuts.json ต่อไฟล์ (รอบนี้)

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
    """คืน (รายการที่เปลี่ยน, สร้างใหม่หรือไม่)"""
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

# ---------- ไฟล์ช่วย ----------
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
    fail("no-userdata: ไม่พบ userdata ของ Steam (ล็อกอิน Steam อย่างน้อยหนึ่งครั้งก่อน)", 4)
sc_path = os.path.join(ud, "config", "shortcuts.vdf")
cfg_path = os.path.join(root, "config", "config.vdf")
try:
    items = load_shortcuts(sc_path)
except Exception as ex:
    fail("parse-error: อ่าน shortcuts.vdf ไม่ได้ (%s) — ไม่แตะไฟล์" % ex, 2)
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
    print("no-config: ไม่พบ config.vdf — ตั้ง Proton ให้ shortcut ไม่ได้ (ตั้งเองใน Steam: Properties > Compatibility)")
    rc = 3
else:
    s = cfg
    for sp in spec:
        if mapping_has(s, sp["id"]): continue
        ns = add_mapping(s, sp["id"], sp["proton"])
        if ns is None:
            print("no-steam-block: config.vdf ไม่มีส่วน Steam — ตั้ง Proton ให้ %d ไม่ได้" % sp["id"]); rc = 3; continue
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

SC_FS=$'\x1f'   # ตัวคั่นฟิลด์ตอนอ่านรายการจาก JSON (ไม่ใช่ whitespace เพื่อให้ฟิลด์ว่างไม่ถูกยุบ)
sc_json() {   # ทำงานกับไฟล์ $SHORTCUTS: get ID | add ID NAME TARGET STARTIN OPTIONS PROTON | set ID FIELD VALUE | import ID SRC.json | migrate
  python3 -I - "$SHORTCUTS" "$SHORTCUTS_OLD" "$@" <<'PY'
import json, os, re, sys

try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass

path, old, mode = sys.argv[1], sys.argv[2], sys.argv[3]
args = sys.argv[4:]
FS = "\x1f"
BAD = re.compile(r'[\t\r\n"]')
HEADER = ("shortcut ที่สคริปต์สร้างให้ใน Steam Library (เกมนอก Steam / .exe ผ่าน Proton) — ไฟล์นี้อยู่บน USB/SSD ข้างสำเนา steam-usb-launch.sh จึงย้ายไปกับ SSD ตัวนั้น; key ใน shortcuts = เลขโฟลเดอร์ compatdata/<ID>. "
          "แก้ Target / Start in ได้ตามสบาย แล้วเสียบ SSD ใหม่ (หรือรัน steam-usb-launch.sh ตอน SSD เสียบอยู่) Steam จะถูกรีสตาร์ท 1 ครั้งเพื่ออัปเดตให้. "
          "Name: ชื่อที่โชว์ใน Library (ใช้ตอนสร้างครั้งแรก เปลี่ยนทีหลังในหน้า Steam ได้ ไม่ถูกทับ). "
          "Target: path เต็มของ .exe หรือเขียนสั้น ๆ เทียบจาก drive_c เช่น Program Files/GameDir/Launcher.exe (รับ path แบบ Windows ที่ขึ้นต้น C:/ ด้วย) ต้องอยู่ใน prefix ของ ID นี้ หรือบน SSD ตัวเดียวกัน. "
          "Start in: โฟลเดอร์เริ่มต้นของเกม (ว่าง = โฟลเดอร์ของ .exe). "
          "Launch options: ว่าง = ไม่แตะค่าที่ตั้งใน Steam. "
          "Proton: ว่าง = proton_experimental (เช่น proton_9, GE-Proton9-20) ใช้ตอนสร้าง ไม่ทับค่าที่เลือกไว้ใน Steam แล้ว. "
          "Disabled: true = ไม่สร้าง/ไม่อัปเดต shortcut ของ ID นี้.")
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
        fail("อ่าน %s ไม่ได้ (JSON ไม่ถูกต้อง: %s)" % (path, ex))
    if not isinstance(d, dict) or not isinstance(d.get("shortcuts"), dict):
        fail('%s ต้องมี object "shortcuts"' % path)
    return d

def save(d):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(d, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
        fh.flush()
        os.fsync(fh.fileno())
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)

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
        fail('Target/Start in ใน %s มีอักขระต้องห้าม (แท็บ ขึ้นบรรทัดใหม่ หรือเครื่องหมาย ")' % path, 3)
    name = BAD.sub("", s("Name")).strip()
    opts = re.sub(r"[\t\r\n]", "", s("Launch options"))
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
        fail("ไม่รู้จักฟิลด์ '%s' (ใช้ได้: Name, Target, Start in, Launch options, Proton, Disabled)" % key)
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

if mode == "import":   # คัดลอกรายการ ID จาก JSON อีกไฟล์ (ไฟล์เดิมใน ~/.config) มาไว้ในไฟล์นี้ ถ้ายังไม่มี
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

if mode == "migrate":   # แปลง shortcuts.conf (INI เดิม) -> shortcuts.json ครั้งเดียว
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
    print("ย้ายค่าจาก shortcuts.conf มาเป็น shortcuts.json แล้ว (%d รายการ)" % len(d["shortcuts"]))
    sys.exit(0)

if mode == "reset-example":   # ไฟล์ตรงกับตัวอย่างจาก GitHub (ยังไม่เคยใส่เกมจริง) -> แทนที่ด้วย JSON เปล่า ให้สคริปต์สร้างรายการเกมใหม่เอง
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
    if not same:   # ไม่มี reference: ใช้ลักษณะของตัวอย่างมาตรฐาน (มีแค่คีย์ "Example" ที่ไม่ใช่เลข ID)
        same = len(cs) > 0 and all((not str(k).isdigit()) and isinstance(v, dict) and str(v.get("Name", "")) == "Example" for k, v in cs.items())
    if not same:
        sys.exit(1)
    save({"_comment": HEADER, "shortcuts": {}})
    print("reset")
    sys.exit(0)

fail("sc_json: โหมดไม่ถูกต้อง: %s" % mode)
PY
}
# ที่อยู่ของ shortcuts.json = โฟลเดอร์เดียวกับสำเนา steam-usb-launch.sh บน USB/SSD (ไม่มีสำเนา = รากของสื่อ)
sc_file_for() {   # $1=root จริงของสื่อ -> พิมพ์ path
  local mp="$1" c r
  for c in "$mp/$LAUNCHER_NAME" "$mp"/*/"$LAUNCHER_NAME" "$mp"/*/*/"$LAUNCHER_NAME"; do
    [[ -f "$c" && ! -L "$c" ]] || continue
    r="$(realpath -e "$c" 2>/dev/null)" || continue
    [[ "$r" == "$mp"/* ]] || continue
    echo "${r%/*}/shortcuts.json"; return 0
  done
  echo "$mp/shortcuts.json"
}
# ไฟล์รุ่นก่อน: ~/.config/steam-usb-launch/shortcuts.conf (INI) -> แปลงเป็น shortcuts.json ในเครื่อง (ครั้งเดียว) แล้วตอนเสียบ SSD
# จะคัดลอกรายการของ ID นั้นไปไว้ในไฟล์บน SSD ให้เอง (ไฟล์ในเครื่องไม่ถูกลบ)
if [[ -f "$SHORTCUTS_OLD" && ! -e "$SHORTCUTS_LOCAL" ]] && command -v python3 >/dev/null 2>&1; then
  _mig="$(SHORTCUTS="$SHORTCUTS_LOCAL" sc_json migrate 2>&1)" && [[ -n "$_mig" ]] && log "$_mig"
fi


sc_abs_target() {   # $1=ID $2=target (เต็ม / เทียบจาก drive_c / C:\...) -> path เต็มฝั่ง Steam
  local t="$2" base="$STEAM_ROOT/steamapps/compatdata/$1/pfx/drive_c"
  [[ -n "$t" ]] || return 1
  if [[ "$t" =~ ^[Cc]:[\\/](.*)$ ]]; then t="${BASH_REMATCH[1]//\\//}"; fi
  case "$t" in
    "~/"*) t="$HOME/${t#\~/}" ;;
    /*)    ;;
    *)     t="$base/${t#./}" ;;
  esac
  printf '%s' "$t"
}
sc_target_ok() {   # $1=ID $2=path เต็ม $3=root ของสื่อ -> 0 ถ้า resolve แล้วอยู่ใน compatdata/<ID> หรือบนสื่อที่ trust
  local root media rt
  root="$(realpath -m "$STEAM_ROOT/steamapps/compatdata/$1" 2>/dev/null)" || return 1
  media="$(realpath -m "$3" 2>/dev/null)" || return 1
  rt="$(realpath -m "$2" 2>/dev/null)" || return 1
  [[ "$rt" == "$root"/* || "$rt" == "$media"/* ]]
}
sc_detect_exe() {   # $1=โฟลเดอร์ compatdata/<ID> บนสื่อ -> พิมพ์ path ของ .exe เทียบจาก drive_c (ตัวที่น่าจะเป็นตัวรันเกมที่สุด)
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
  [[ ${#cands[@]} -gt 1 ]] && dlog "shortcut: พบ .exe ${#cands[@]} ตัวใน $1 เลือก '$pick' (ถ้าไม่ใช่ แก้ Target ใน $SHORTCUTS)"
  printf '%s' "$pick"
}
sc_load_existing() {   # อ่าน shortcut ที่มีอยู่แล้วใน Steam (เอา Exe / Start in เดิมมาใช้ ไม่ทับ)
  local id exe sdir name
  SC_EXISTING=(); SC_EXISTING_SD=()
  while IFS="$SC_FS" read -r id exe sdir name; do
    [[ "$id" =~ ^[0-9]+$ ]] || continue
    SC_EXISTING[$id]="$exe"$'\t'"$name"
    SC_EXISTING_SD[$id]="$sdir"
  done < <(sc_py list "$STEAM_ROOT" - 2>/dev/null)
  return 0
}
sc_resolve() {   # $1=ID $2=โฟลเดอร์ compatdata/<ID> จริงบนสื่อ $3=root ของสื่อ ; ตั้ง SC_* ; 0 = ใช้ได้
  local id="$1" dir="$2" mp="$3" t="" name="" sd="" opt="" pr="" dis="0" has=0 ex rec rc rel p gn
  SC_NAME=""; SC_EXE=""; SC_DIR=""; SC_DIRX=0; SC_OPT=""; SC_PROTON=""
  rec="$(sc_json get "$id" 2>&1)"; rc=$?
  if [[ $rc -eq 1 && -f "$SHORTCUTS_LOCAL" && "$SHORTCUTS_LOCAL" != "$SHORTCUTS" ]] \
     && [[ "$(sc_json import "$id" "$SHORTCUTS_LOCAL" 2>/dev/null)" == imported ]]; then
    log "ย้ายค่า shortcut $id จาก $SHORTCUTS_LOCAL ไปไว้บนสื่อ: $SHORTCUTS"
    rec="$(sc_json get "$id" 2>&1)"; rc=$?
  fi
  case $rc in
    0) has=1
       IFS="$SC_FS" read -r name t sd opt pr dis <<<"$rec"
       if [[ "$dis" == 1 ]]; then dlog "shortcut $id: Disabled ใน $SHORTCUTS"; return 1; fi ;;
    1) has=0 ;;
    *) logn "shortcut $id: $rec — ข้าม"; return 1 ;;
  esac
  if [[ -z "$t" ]]; then
    ex="${SC_EXISTING[$id]:-}"
    if [[ -n "$ex" ]]; then
      t="${ex%%$'\t'*}"; [[ -n "$name" ]] || name="${ex#*$'\t'}"
      [[ -n "$sd" ]] || sd="${SC_EXISTING_SD[$id]:-}"
    elif rel="$(sc_detect_exe "$dir")" && [[ -n "$rel" ]]; then
      t="$STEAM_ROOT/steamapps/compatdata/$id/pfx/drive_c/$rel"
      # รายการมีอยู่ในไฟล์แต่ Target ว่าง: จดค่าที่ตรวจเจอลงไฟล์ให้เห็น/แก้ต่อได้ (ไม่ทับค่าที่ผู้ใช้ใส่เอง)
      if [[ $has -eq 1 ]]; then
        sc_json set "$id" Target "$t" >/dev/null 2>&1 && log "จด Target ที่ตรวจเจอลง $SHORTCUTS: [$id] $t"
        [[ -n "$sd" ]] || sc_json set "$id" "Start in" "${t%/*}" >/dev/null 2>&1 || true
      fi
    else
      # ไม่พบ .exe: ยังจดรายการ (รหัส compatdata + ชื่อ) ลง shortcuts.json ให้อัตโนมัติ แล้วให้ผู้ใช้ใส่ Target เอง
      if [[ $has -eq 0 ]]; then
        name="$(compat_game_name "$dir" "$id")"
        if sc_json add "$id" "$name" "" "" "" ""; then
          log "จดรหัส compatdata $id ลง $SHORTCUTS แล้ว (ยังไม่พบ .exe — ใส่ Target เอง หรือ: $0 --target $id \"path\")"
        else
          dlog "shortcut $id: เขียน $SHORTCUTS ไม่สำเร็จ"
        fi
      fi
      dlog "shortcut $id: ไม่พบ .exe ใน prefix — ข้ามการสร้าง shortcut (ใส่ Target เองใน $SHORTCUTS)"; return 1
    fi
  fi
  SC_EXE="$(sc_abs_target "$id" "$t")" || return 1
  if [[ "$SC_EXE" == *[$'\t\r\n"']* ]]; then logn "shortcut $id: Target มีอักขระต้องห้าม — ข้าม"; return 1; fi
  if ! sc_target_ok "$id" "$SC_EXE" "$mp"; then logn "shortcut $id: Target ต้องอยู่ใน prefix ของ ID นี้หรือบน SSD ที่ trust — ข้าม ($SC_EXE)"; return 1; fi
  if [[ ! -f "$SC_EXE" ]]; then logn "shortcut $id: ไม่พบไฟล์ Target — แก้ Target ใน $SHORTCUTS ($SC_EXE)"; return 1; fi
  if [[ -z "$name" ]]; then
    gn="$dir/pfx/drive_c/users/steamuser/Desktop/game_name.txt"
    [[ -f "$gn" ]] && name="$(head -n1 "$gn" 2>/dev/null | tr -d '\r\t"')"
    if [[ -z "$name" ]]; then p="${SC_EXE%/*}"; p="${p##*/}"; [[ -n "$p" && "$p" != drive_c ]] && name="$p" || name="compatdata-$id"; fi
  fi
  SC_NAME="${name//[$'\t\r\n"']/}"; SC_NAME="${SC_NAME:0:100}"
  # รายการใหม่: ใส่ Start in ให้เห็นในไฟล์ (ค่าเดิมจาก Steam ถ้ามี ไม่งั้นโฟลเดอร์ของ .exe)
  if [[ -z "$sd" && $has -eq 0 ]]; then sd="${SC_EXE%/*}"; fi
  if [[ -n "$sd" ]]; then
    SC_DIR="$(sc_abs_target "$id" "$sd")"; SC_DIRX=1
    if [[ "$SC_DIR" == *[$'\t\r\n"']* ]] || ! sc_target_ok "$id" "$SC_DIR" "$mp"; then
      logn "shortcut $id: Start in ไม่ถูกต้อง/อยู่นอกสื่อ — ใช้โฟลเดอร์ของ .exe แทน"; SC_DIR=""; SC_DIRX=0
    fi
  fi
  [[ -n "$SC_DIR" ]] || SC_DIR="${SC_EXE%/*}"
  SC_OPT="${opt//[$'\t\r\n']/}"
  [[ "$pr" =~ ^[A-Za-z0-9._+-]{1,64}$ ]] || pr=""
  SC_PROTON="${pr:-$DEFAULT_PROTON}"
  [[ "$SC_PROTON" =~ ^[A-Za-z0-9._+-]{1,64}$ ]] || SC_PROTON="proton_experimental"
  if [[ $has -eq 0 ]]; then
    if sc_json add "$id" "$SC_NAME" "$SC_EXE" "$SC_DIR" "" ""; then
      log "จด shortcut ใหม่ลง $SHORTCUTS: [$id] $SC_NAME (Target: $SC_EXE | Start in: $SC_DIR) — แก้ได้ในไฟล์นั้น"
    else
      dlog "shortcut $id: เขียน $SHORTCUTS ไม่สำเร็จ (ยังสร้าง shortcut ให้ตามค่าที่ตรวจเจอ)"
    fi
  fi
  return 0
}

sc_prepare() {   # สร้าง spec ของทุก non-Steam compatdata บนสื่อที่ trust แล้วตรวจว่าต้องแก้ Steam ไหม -> NEED_SC
  NEED_SC=0; SC_SPEC_FILE=""
  case "$(printf '%s' "${SC_AUTO:-$(conf_get shortcuts)}" | tr 'A-Z' 'a-z')" in off|no|false|0) return 0 ;; esac
  command -v python3 >/dev/null 2>&1 || return 0
  [[ ${#COMPAT_DIR_OF[@]} -gt 0 ]] || return 0
  local id n=0 spec out rc
  spec="$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-sc.XXXXXX")" || return 0
  sc_load_existing
  for id in "${!COMPAT_DIR_OF[@]}"; do
    is_shortcut_id "$id" || continue
    [[ -L "$STEAM_ROOT/steamapps/compatdata/$id" ]] || { dlog "shortcut $id: ยังไม่มี symlink compatdata — ข้าม"; continue; }
    SHORTCUTS="$(sc_file_for "${LIB_OF_APP[$id]}")"   # shortcuts.json ของสื่อที่ ID นี้อยู่
    if [[ -s "$SHORTCUTS" && -z "${SC_RESETCHK["$SHORTCUTS"]:-}" ]]; then   # ไฟล์ยังเป็นตัวอย่างจาก GitHub -> แทนที่ด้วยไฟล์เปล่า แล้วสร้างรายการเกมจริงใหม่
      SC_RESETCHK["$SHORTCUTS"]=1
      _ref=""
      if [[ -n "${GH_JSON_REF:-}" && -s "$GH_JSON_REF" ]]; then _ref="$GH_JSON_REF"
      elif ref_json_ok && gh_json_valid "$REF_JSON"; then _ref="$REF_JSON"; fi
      if [[ "$(sc_json reset-example "$_ref" 2>/dev/null)" == reset ]]; then
        SC_VCACHE=()
        log "shortcuts.json ตรงกับตัวอย่างจาก GitHub — แทนที่ด้วยไฟล์ใหม่แล้วสร้างรายการเกมจากสื่อนี้: $SHORTCUTS"
      fi
    fi
    if [[ -s "$SHORTCUTS" ]]; then   # ตรวจโครงสร้างไฟล์ก่อนใช้ (เทียบ GitHub / ไฟล์ที่ดาวน์โหลดไว้) — ไม่ตรง = ไม่ใช้ไฟล์นี้
      if [[ -z "${SC_VCACHE["$SHORTCUTS"]:-}" ]]; then
        sc_validate "$SHORTCUTS"; SC_VCACHE["$SHORTCUTS"]=$?
        if [[ "${SC_VCACHE["$SHORTCUTS"]}" != 0 ]]; then
          logn "shortcuts.json โครงสร้างไม่ตรง (เทียบกับ $SC_REF_SRC) — ไม่ใช้ไฟล์นี้สร้าง shortcut: $SHORTCUTS"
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
    10) NEED_SC=1; SC_SPEC_FILE="$spec"; log "ต้องสร้าง/อัปเดต shortcut ใน Steam: $(tr '\n' ';' <<<"$out")" ;;
    0)  rm -f "$spec"; dlog "shortcut: Steam มี shortcut ครบและตรงกับ shortcuts.json แล้ว" ;;
    *)  rm -f "$spec"; logn "shortcut: ตรวจ Steam ไม่สำเร็จ (rc=$rc): $out" ;;
  esac
  return 0
}
sc_apply() {   # ต้องเรียกตอน Steam ปิดสนิทแล้วเท่านั้น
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
    rm -f "$f"; dlog "เคลียร์สถานะตกค้างของ USB ที่ถอดแล้ว: ${f##*/}"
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
  dlog "watch: ปิดเกม appid=$appid pids=$pids"
  kill -TERM $pids 2>/dev/null
  for i in $(seq 1 "$grace"); do
    [[ -n "$(game_roots "$appid")" ]] || return 0
    sleep 1
  done
  pids=""
  for p in $(game_roots "$appid"); do pids+=" $(descendants "$p")"; done
  dlog "watch: เกมยังไม่ปิด ส่ง SIGKILL pids=$pids"
  kill -KILL $pids 2>/dev/null
  return 0
}

# ---------- พัก (park) และถอดอย่างปลอดภัย (eject) ----------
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
lib_running() {   # $1=library หรือ mount point -> 0 ถ้ามีเกมจากพื้นที่นี้กำลังรัน (ตรวจทั้ง appmanifest และ compatdata/<id>)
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
  logn "unmount $dev ไม่ได้ — ยังมีโปรแกรมใช้งานอยู่${h:+: $h}"
  return 1
}
stop_watcher() { pkill -TERM -u "$(id -u)" -f -- "--watch $1 " 2>/dev/null; return 0; }

POWER_HELPER="/usr/local/libexec/steam-usb-power"
SYSBLOCK="${SYSBLOCK:-/sys/block}"
power_helper() {
  [[ -x "$POWER_HELPER" ]] && command -v sudo >/dev/null 2>&1 || return 1
  local hu hm; read -r hu hm < <(stat -c '%u %a' "$POWER_HELPER" 2>/dev/null) || return 1
  [[ "$hu" == 0 ]] && (( (8#$hm & 8#022) == 0 )) && [[ ! -L "$POWER_HELPER" ]] || { dlog "power_helper: $POWER_HELPER ไม่ใช่ของ root/มีคนแก้ไขได้ — ไม่เรียก"; return 1; }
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
        echo "Steam กำลังโหลด/อัปเดตเกมลง $lib — หยุดงานโหลดใน Steam ก่อน (หรือใช้ --force แต่ไฟล์เกมอาจเสียหาย)"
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
        if [[ -n "$(game_roots "$id")" ]]; then log "ปิดเกม $id ก่อนถอด (รอเกมบันทึก/ปิดเอง สูงสุด 25 วินาที)"; kill_game "$id" 25; fi
      done
    done < <(steamapps_dirs "$mp")
    while read -r cd; do
      for entry in "$cd"/*; do
        [[ -d "$entry" ]] || continue
        id="$(basename "$entry")"; is_appid "$id" || continue
        if [[ -n "$(game_roots "$id")" ]]; then log "ปิดเกม compatdata $id ก่อนถอด (รอเกมบันทึก/ปิดเอง สูงสุด 25 วินาที)"; kill_game "$id" 25; fi
      done
    done < <(compatdata_dirs "$mp")
  done
  for p in "${mounted[@]}"; do
    safe_unmount "$p" 8 || { echo "ยังถอดไม่ได้: $p ยังถูกใช้งานอยู่ (ปิดโปรแกรมที่ใช้งานแล้วลองใหม่)"; return 1; }
  done
  for p in "${parts[@]}"; do u="$(lsblk -dno UUID "$p" 2>/dev/null)"; [[ -n "$u" ]] && { rm -f "$(parked_mark "$u")"; unlink_compat "$u"; }; done
  sync
  if udisksctl power-off -b "$disk" >/dev/null 2>&1; then
    for i in $(seq 1 10); do [[ -b "$disk" ]] || break; sleep 1; done
    logn "ถอดอย่างปลอดภัยแล้ว ($disk) — ดึงออกได้เลย"
  else
    logn "unmount เรียบร้อยแล้ว แต่ปิดไฟ $disk ไม่ได้ (อุปกรณ์/ช่องอ่านการ์ดไม่รองรับ power-off) — ดึงออกได้เมื่อไฟแสดงสถานะหยุดกระพริบ"
  fi
  return 0
}
do_eject() {
  local key="$1" force="$2" d disk rc=0
  local parts=() disks=()
  local -A seen=()
  while read -r d; do parts+=("$d"); done < <(select_trusted "$key")
  [[ ${#parts[@]} -gt 0 ]] || { echo "ไม่พบสื่อที่ trust ${key:+ตรงกับ '$key' }ที่เสียบอยู่ (ดู: $0 --status)"; return 1; }
  exec 9>"$LOCK"; flock -w 30 9 || { echo "สคริปต์กำลังทำงานอื่นอยู่ ลองใหม่อีกครั้ง"; return 1; }
  for d in "${parts[@]}"; do disk="$(disk_of "$d")"; [[ -n "${seen[$disk]:-}" ]] || { seen[$disk]=1; disks+=("$disk"); }; done
  for disk in "${disks[@]}"; do eject_disk "$disk" "$force" || rc=1; done
  return $rc
}

watch_usb() {
  local uuid="$1" appid="$2" lib="$3" i now start seen=0 idle=0 pk next=0 rc mark was_parked lastsync=0
  mark="$(parked_mark "$uuid")"
  exec 8>"${XDG_RUNTIME_DIR:-/tmp}/steam-usb-watch-$uuid.lock"
  flock -w 5 8 || { dlog "watch: มี watcher ของ $uuid อยู่แล้ว"; exit 0; }
  trap 'dlog "watch: ถูกสั่งหยุด (uuid=$uuid)"; exit 0' TERM INT
  pk="$(autopark_secs)"
  start="$(date +%s)"
  dlog "watch: เริ่มเฝ้า USB uuid=$uuid appid=$appid lib=$lib disk=$(disk_for_uuid "$uuid" 2>/dev/null || echo ?) autopark=${pk}s grace=${STARTUP_GRACE}s"
  while :; do
    if [[ $seen -eq 1 && $idle -eq 0 ]]; then sleep 0.5; else sleep "$WATCH_INTERVAL"; fi
    now="$(date +%s)"
    [[ -e "$BYUUID/$uuid" ]] || break
    if [[ -f "$mark" ]]; then
      if lib_running "$lib"; then
        wake_device "$uuid"; seen=1; idle=0
        log "ตื่นตัวแล้ว: มีเกมถูกรัน"
      elif [[ "$(head -n1 "$mark" 2>/dev/null)" != "$(io_snap "$uuid")" ]]; then
        rm -f "$mark"; seen=1; idle=0
        dlog "watch: มีการอ่าน/เขียนสื่อ ถือว่าตื่นแล้ว — จะพักใหม่เมื่อว่างครบ ${pk}s"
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
           log "พักแล้ว ($PARK_DISK): sync + standby (ไม่ unmount) — ดึงออกได้โดยไม่ต้อง eject; เปิดเกมหรือมีการใช้งานจะตื่นเอง"
         else
           log "พักแล้ว ($PARK_DISK): sync เรียบร้อย ไม่มีข้อมูลค้างเขียน (อุปกรณ์นี้สั่ง standby ไม่ได้ หรือยังไม่ได้ติดตั้ง hdparm/ตัวช่วย) — ดึงออกได้"
         fi
         idle=0 ;;
      2) idle=0 ;;
      3) next=$((now+PARK_RETRY)); dlog "watch: Steam กำลังโหลด/อัปเดตเกมลง USB — เลื่อนการพัก" ;;
      *) next=$((now+PARK_RETRY)); dlog "watch: ยังพักไม่ได้ (rc=$rc) จะลองใหม่ใน ${PARK_RETRY}s" ;;
    esac
  done
  unlink_compat "$uuid"   # สื่อหายแล้ว: ลบ symlink compatdata ทันที (ก่อนปิดเกม) กัน Steam เจอ link ค้าง
  was_parked=0; [[ -f "$mark" ]] && was_parked=1
  rm -f "$mark"
  if [[ $was_parked -eq 1 ]]; then
    log "ถอด USB ขณะพักอยู่ (sync แล้ว ไม่มีเกมรัน) — ปลอดภัย; เคลียร์สถานะพักแล้ว"
    dlog "watch: จบ (ถอดขณะพัก)"
    rm -f "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-watch-$uuid.lock"
    exit 0
  fi
  logn "ถอด USB แล้ว — ปิดเกม (ID $appid)"
  for i in $(seq 1 12); do
    kill_game "$appid" && { sleep 1; [[ -n "$(game_roots "$appid")" ]] || break; }
    sleep 1
  done
  rm -f "$mark" "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-watch-$uuid.lock"
  dlog "watch: จบ"
  exit 0
}

# ---------- เสียบแล้วเล่นทันที (autotrust) ----------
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
usb_has_game() {   # $1=mount point จริง -> 0 ถ้าพบเกม Steam (appmanifest_<ID>.acf) หรือ non-Steam (compatdata/<ตัวเลข>) บนสื่อ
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
  want="$(ref_hash)" || { dlog "autotrust: ที่ปลอดภัย ($SAFE_DIR) ไม่พร้อมหรือถูกแก้ไข — ไม่ trust อัตโนมัติ"; return 1; }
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
    [[ -z "$(mount_of "$dev")" ]] || { dlog "autotrust: unmount $dev หลังตรวจไม่ได้ — ไม่ trust"; return 1; }
  fi
  [[ $ok -eq 0 ]] || { dlog "autotrust: $dev ไม่ผ่าน (ไม่มีเกม/compatdata หรือสำเนา $LAUNCHER_NAME ไม่ตรงต้นฉบับ)"; return 1; }
  echo "$uuid  # ${label:-compatdata} $(date +%F) (auto: $LAUNCHER_NAME ตรงต้นฉบับ)" >> "$TRUSTED"
  dlog "autotrust: trust $dev uuid=$uuid label=$label (สำเนา $LAUNCHER_NAME ตรงต้นฉบับ sha256=$want)"
  return 0
}
record_prov() { mkdir -p "$CONF_DIR"; grep -qxF "$1"$'\t'"$2" "$PROV_LIST" 2>/dev/null || printf '%s\t%s\n' "$1" "$2" >> "$PROV_LIST"; chmod 600 "$PROV_LIST" 2>/dev/null; return 0; }
do_provision() {
  local key="$1" yes="$2" want d u l fs mp mpr sa dir target dst tmp ans n=0 rc=0
  local dirs=()
  want="$(ref_hash)" || { echo "ยังไม่มีต้นฉบับในที่ปลอดภัย ($SAFE_DIR) หรือถูกแก้ไข — รัน install-autorun.sh ใหม่"; return 1; }
  while read -r d; do
    u="$(lsblk -dno UUID "$d")"; l="$(clean "$(lsblk -dno LABEL "$d")")"; fs="$(lsblk -dno FSTYPE "$d")"
    [[ -z "$key" || "$u" == "$key" || "$l" == "$key" ]] || continue
    fs_ok "$fs" || { [[ -n "$key" ]] && echo "ข้าม $d: filesystem '$fs' ไม่อยู่ในรายการที่อนุญาต"; continue; }
    mp="$(mount_of "$d")"
    if [[ -z "$mp" ]]; then
      udisksctl mount -b "$d" --options nosuid,nodev >/dev/null 2>&1 || { echo "mount $d ไม่ได้"; rc=1; continue; }
      mp="$(mount_of "$d")"
    fi
    mpr="$(realpath -e "$mp" 2>/dev/null)" || continue
    usb_has_game "$mpr" "$l" || { echo "ข้าม $d: ไม่พบเกม Steam หรือ compatdata/<ตัวเลข> บน USB"; continue; }
    n=$((n+1))
    if usb_launcher_matches "$mpr" "$want"; then echo "มีสำเนาที่ตรงต้นฉบับอยู่แล้วบน $d"; continue; fi
    if [[ "$yes" != "1" ]]; then
      echo "USB: $(dev_info "$d")"
      read -rp "เขียน $LAUNCHER_NAME (ต้นฉบับที่ตรวจแล้ว) ลง USB นี้ เพื่อให้เสียบแล้วเล่นได้ทันที? [y/N] " ans </dev/tty || { rc=1; continue; }
      [[ "$ans" == [yY]* ]] || { echo "ข้าม $d"; continue; }
    fi
    dirs=("$mpr"); while read -r sa; do dirs+=("$(dirname "$sa")"); done < <(steamapps_dirs "$mpr")
    target=""; for dir in "${dirs[@]}"; do [[ -d "$dir" && -w "$dir" && ! -L "$dir" ]] && { target="$dir"; break; }; done
    [[ -n "$target" ]] || { echo "เขียนลง $d ไม่ได้ (ไม่มีโฟลเดอร์ที่เขียนได้)"; rc=1; continue; }
    dst="$target/$LAUNCHER_NAME"; tmp="$target/.$LAUNCHER_NAME.tmp.$$"
    if cp -- "$REF_SH" "$tmp" 2>/dev/null && chmod 644 "$tmp" && mv -f -- "$tmp" "$dst" && [[ "$(sha_of "$dst")" == "$want" ]]; then
      sync -f "$mpr" 2>/dev/null || sync
      record_prov "$u" "${dst#"$mpr"/}"
      echo "สร้างแล้ว: $dst"
    else
      rm -f -- "$tmp"; echo "เขียนลง $d ไม่สำเร็จ"; rc=1
    fi
  done < <(usb_parts)
  [[ $n -gt 0 ]] || { echo "ไม่พบ USB เกมที่เข้าเงื่อนไขที่เสียบอยู่"; return 1; }
  return $rc
}
do_unprovision() {
  local u rel d mp mpr p h here refh selfh
  [[ -s "$PROV_LIST" ]] || return 0
  refh="$(ref_hash 2>/dev/null)" || refh=""; selfh="$(sha_of "$SELF")"
  while IFS=$'\t' read -r u rel; do
    [[ "$u" =~ ^[A-Fa-f0-9-]{4,64}$ && -n "$rel" && "$rel" != /* && "$rel" != *..* ]] || continue
    if ! d="$(dev_by_uuid "$u")"; then echo "ยังเหลือสำเนาบน USB UUID $u ($rel) ที่ไม่ได้เสียบ — ลบเองได้ (ไฟล์เล็ก)"; continue; fi
    here=0; mp="$(mount_of "$d")"
    if [[ -z "$mp" ]]; then
      udisksctl mount -b "$d" --options nosuid,nodev >/dev/null 2>&1 && { mp="$(mount_of "$d")"; here=1; }
    fi
    if [[ -n "$mp" ]] && mpr="$(realpath -e "$mp" 2>/dev/null)"; then
      p="$mpr/$rel"
      if [[ -f "$p" && ! -L "$p" ]]; then
        h="$(sha_of "$p")"
        if [[ -n "$h" && ( "$h" == "$refh" || "$h" == "$selfh" ) ]]; then
          rm -f -- "$p" && echo "ลบสำเนาแล้ว: $p"; sync -f "$mpr" 2>/dev/null || sync
        else
          echo "ไม่ลบ $p (ไฟล์ถูกแก้ไขจากต้นฉบับ) — ลบเองได้ถ้าไม่ต้องการ"
        fi
      fi
    else
      echo "mount USB UUID $u ไม่ได้ — สำเนา ($rel) ยังอยู่ ลบเองได้"
    fi
    [[ $here -eq 1 ]] && { udisksctl unmount -b "$d" >/dev/null 2>&1 || true; }
  done < "$PROV_LIST"
  return 0
}

# ---------- ด่านความปลอดภัย ----------
refuse_run() { logn "ปฏิเสธการทำงาน: $1 — ถ้าตั้งใจแก้สคริปต์ ให้รัน install-autorun.sh ใหม่"; exit 1; }
integrity_gate() {
  local want
  [[ "${1:-}" == --preflight ]] && return 0
  [[ -e "$SAFE_DIR" ]] || return 0
  want="$(ref_hash)" || refuse_run "ที่ปลอดภัย ($SAFE_DIR) ถูกแก้ไขหรือไม่สมบูรณ์"
  [[ "$(sha_of "$SELF")" == "$want" ]] || refuse_run "สคริปต์ที่กำลังรัน ($SELF) ไม่ตรงต้นฉบับในที่ปลอดภัย"
  return 0
}
integrity_gate "${1:-}"
strict_on() { case "$(printf '%s' "$(conf_get strict)" | tr '[:upper:]' '[:lower:]')" in off|no|false|0) return 1 ;; esac; return 0; }
USB_COPY_WHY=""
usb_copy_check() {
  local mp="$1" want c r seen=0
  USB_COPY_WHY=""
  [[ -e "$SAFE_DIR" ]] || return 0
  want="$(ref_hash)" || { USB_COPY_WHY="ที่ปลอดภัยถูกแก้ไข"; return 1; }
  for c in "$mp/$LAUNCHER_NAME" "$mp"/*/"$LAUNCHER_NAME" "$mp"/*/*/"$LAUNCHER_NAME"; do
    [[ -e "$c" || -L "$c" ]] || continue
    seen=1
    if [[ -f "$c" && ! -L "$c" ]] && r="$(realpath -e "$c" 2>/dev/null)" && [[ "$r" == "$mp"/* ]] \
       && [[ "$(stat -c %s "$r" 2>/dev/null || echo 0)" -le 1048576 ]] && [[ "$(sha_of "$r")" == "$want" ]]; then return 0; fi
  done
  if [[ $seen -eq 1 ]]; then USB_COPY_WHY="สำเนา $LAUNCHER_NAME บน USB ไม่ตรงต้นฉบับ (ถูกแก้ไข/เป็นเวอร์ชันเก่า)"; return 1; fi
  strict_on || return 0
  USB_COPY_WHY="USB ไม่มีสำเนา $LAUNCHER_NAME ที่ตรวจได้ (โหมดเข้มงวด)"; return 1
}

# ---------- ผูก USB กับ serial ของฮาร์ดแวร์ ----------
SERIALS="$CONF_DIR/trusted_serials"
serial_of() {
  udevadm info -q property -n "$1" 2>/dev/null | sed -n 's/^ID_SERIAL_SHORT=//p' | head -n1 | tr -cd '[:alnum:]._-' | cut -c1-64
}
SERIAL_WHY=""
serial_check() {
  local dev="$1" uuid="$2" now old
  SERIAL_WHY=""
  now="$(serial_of "$dev")"
  [[ -n "$now" ]] || { dlog "serial: $dev ไม่รายงาน serial — ข้ามการผูกฮาร์ดแวร์"; return 0; }
  old="$(awk -F'\t' -v u="$uuid" '$1==u{print $2; exit}' "$SERIALS" 2>/dev/null)"
  if [[ -z "$old" ]]; then
    printf '%s\t%s\n' "$uuid" "$now" >> "$SERIALS"; chmod 600 "$SERIALS" 2>/dev/null
    dlog "serial: จดผูก uuid=$uuid กับ serial=$now"; return 0
  fi
  [[ "$old" == "$now" ]] && return 0
  SERIAL_WHY="serial ฮาร์ดแวร์ไม่ตรงกับที่เคย trust (UUID เดิมแต่ตัวเครื่องคนละตัว — อาจเป็นดิสก์ที่โคลนมา; ถ้าเปลี่ยนกล่อง/ดิสก์เองให้รัน --rebind $uuid)"
  return 1
}

# ---------- ปิด Steam / ถอนของที่สคริปต์เคยเพิ่มใน Steam (ย้ายมาจาก install-autorun.sh) ----------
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
unregister_steam() {   # ลบ symlink compatdata + storage ที่เคยเพิ่มใน libraryfolders.vdf (เฉพาะที่จดไว้) + shortcut/Proton mapping ที่สร้างไว้ + .bak ที่สคริปต์สร้างเอง ; ไม่แตะข้อมูลเกมบน USB
  local rec="$CONF_DIR/added_libraries" bakflag="$CONF_DIR/vdf_bak_created"
  unlink_compat ""
  [[ -s "$rec" || -e "$bakflag" || -s "$SC_CREATED" ]] || return 0
  command -v python3 >/dev/null 2>&1 || { echo "ไม่มี python3 — ข้ามการลบ storage/shortcut ใน Steam (ลบเองที่ Steam > Settings > Storage และใน Library)"; return 0; }
  if [[ ! -f "$VDF" ]]; then echo "ไม่พบ libraryfolders.vdf — ข้ามการลบ storage/shortcut ใน Steam"; return 0; fi
  if steam_procs_up; then
    if [[ -n "$(running_ids)" ]]; then
      echo "มีเกมกำลังรันอยู่ — ไม่ปิด Steam เพื่อกันเซฟเสียหาย ข้ามการลบ storage/shortcut ใน Steam: ปิดเกมแล้วรันถอนใหม่ หรือลบเองใน Steam"
      return 0
    fi
    if in_game_mode; then
      echo "Game Mode: ปิด Steam เพื่อลบ storage/shortcut ที่เพิ่มไว้ — หน้าจอ Game Mode จะเริ่มใหม่ครู่หนึ่ง"
    else
      echo "ปิด Steam เพื่อลบ storage/shortcut ที่เพิ่มไว้..."
    fi
    stop_steam || { echo "ปิด Steam ไม่สำเร็จ — ข้ามการลบ storage/shortcut ใน Steam (ลบเองใน Steam)"; return 0; }
  fi
  if [[ -s "$rec" ]]; then
    python3 -I - "$VDF" "$rec" <<'PY' || echo "แก้ libraryfolders.vdf ไม่สำเร็จ — ลบ storage เองที่ Steam > Settings > Storage"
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
    print("ลบ storage ของ USB ที่เพิ่มไว้ออกจาก Steam แล้ว")
PY
  fi
  if [[ -s "$SC_CREATED" ]]; then
    sc_py remove "$STEAM_ROOT" "$SC_CREATED" "$SC_CREATED" || echo "ลบ shortcut ที่สคริปต์สร้างไว้ใน Steam ไม่สำเร็จ — ลบเองใน Steam Library ได้"
  fi
  [[ -e "$bakflag" ]] && rm -f "$VDF.bak"
  return 0
}

sc_media_files() {   # path shortcuts.json ของทุกสื่อที่ trust และ mount อยู่
  local d mp mpr
  while read -r d; do
    mp="$(mount_of "$d")"; [[ -n "$mp" ]] || continue
    mpr="$(realpath -e "$mp" 2>/dev/null)" || continue
    sc_file_for "$mpr"
  done < <(select_trusted "")
  return 0
}
sc_media_file_for_id() {   # $1=ID -> path shortcuts.json บนสื่อที่ trust ที่มี compatdata/<ID> ; 1 = ไม่พบ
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
# ---------- ตรวจกับ GitHub (ออนไลน์) / ไฟล์ที่ดาวน์โหลดไว้ (ออฟไลน์) + ตรวจโครงสร้าง shortcuts.json ----------
# ตัวตรวจมี 2 ชั้น:
#   ออฟไลน์ : ใช้ไฟล์ที่ตัวติดตั้งดาวน์โหลด/ตรวจกับ GitHub แล้วเก็บไว้ในที่ปลอดภัยของ root ($SAFE_DIR: reference.sh + reference-shortcuts.json)
#   ออนไลน์ : ดึงไฟล์จาก GitHub มาเทียบ sha256 ของสคริปต์ที่กำลังรัน (ผลที่ตรวจแล้วจำไว้ GH_CHECK_TTL วินาที ไม่ถ่วงทุกครั้งที่เสียบ)
#             ไม่ตรง = block (ปฏิเสธรัน) หรือ warn (เตือนแล้วรันต่อ) ตามค่า githubcheck ; ต่อ GitHub ไม่ได้ = ถอยไปใช้ชั้นออฟไลน์
# โครงสร้าง shortcuts.json (ไม่เทียบค่า เทียบแค่คีย์/ชนิดข้อมูล) เทียบกับ shortcuts.json บน GitHub (ออนไลน์) หรือ reference ที่ดาวน์โหลดไว้ (ออฟไลน์)
GH_REPO="${GH_REPO:-Phanupong881/Run-Auto-Steam-games-from-external-storage}"
GH_REF="${GH_REF:-main}"
GH_CACHE="$CONF_DIR/github_check"
GH_TTL="${GH_CHECK_TTL:-900}"
REF_JSON="$SAFE_DIR/reference-shortcuts.json"
GH_JSON_REF=""; GH_STATE="unknown"; GH_REMOTE_HASH=""; SC_PROBLEMS=""; SC_REF_SRC=""
trap '[[ -n "${GH_JSON_REF:-}" ]] && rm -f "$GH_JSON_REF"' EXIT

gh_mode() {   # block (ค่าเริ่มต้น) | warn | off
  local v; v="${GH_CHECK:-$(conf_get githubcheck)}"
  case "${v,,}" in off|no|false|0) echo off ;; warn) echo warn ;; *) echo block ;; esac
}
gh_get() {   # $1=ชื่อไฟล์ใน repo $2=ปลายทาง ; timeout สั้น ไม่ให้เสียบ SSD แล้วค้างตอนไม่มีเน็ต
  local url="https://raw.githubusercontent.com/$GH_REPO/$GH_REF/$1?nocache=$(date +%s)"
  if   command -v curl >/dev/null 2>&1; then curl -fsL --proto '=https' --tlsv1.2 --connect-timeout "${GH_CONNECT:-3}" --max-time "${GH_MAXTIME:-8}" -o "$2" "$url"
  elif command -v wget >/dev/null 2>&1; then wget -q --https-only --timeout="${GH_MAXTIME:-8}" -O "$2" "$url"
  else return 127; fi
}
gh_looks_like_script() {   # กัน captive portal/หน้า error ที่ตอบ 200 แต่ไม่ใช่สคริปต์
  [[ -s "$1" && "$(head -n1 "$1" 2>/dev/null)" == '#!/usr/bin/env bash' ]] && grep -q -m1 '^# steam-usb-launch.sh' "$1" 2>/dev/null
}
gh_json_valid() {
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
sys.exit(0 if isinstance(d,dict) and isinstance(d.get("shortcuts"),dict) else 1)' "$1" 2>/dev/null
}
ref_json_ok() {   # reference-shortcuts.json ในที่ปลอดภัย: ของ root, ไม่ใช่ symlink, คนอื่นแก้ไม่ได้
  local f u m
  for f in "$SAFE_DIR" "$REF_JSON"; do
    [[ -e "$f" && ! -L "$f" ]] || return 1
    read -r u m < <(stat -c '%u %a' "$f" 2>/dev/null) || return 1
    [[ "$u" == 0 ]] && (( (8#$m & 8#022) == 0 )) || return 1
  done
  return 0
}
gh_check() {   # $1=1 บังคับเช็กใหม่ (ไม่ใช้ผลที่จำไว้) ; ตั้ง GH_STATE = ok | mismatch | offline
  local tmp lh rh now key c_ts="" c_st="" c_lh="" c_rh=""
  GH_STATE="offline"; GH_REMOTE_HASH=""
  lh="$(sha_of "$SELF")"; now="$(date +%s)"
  key="$lh@$GH_REPO@$GH_REF"   # ผลที่จำไว้ใช้ได้เฉพาะสคริปต์ตัวเดิม + repo/branch เดิม
  if [[ "${1:-0}" != 1 && -r "$GH_CACHE" ]]; then
    IFS=$'\t' read -r c_ts c_st c_lh c_rh < "$GH_CACHE" || true
    if [[ "$c_ts" =~ ^[0-9]+$ && "$c_lh" == "$key" && ( "$c_st" == ok || "$c_st" == mismatch ) ]] && (( now - c_ts < GH_TTL )); then
      GH_STATE="$c_st"; GH_REMOTE_HASH="$c_rh"; dlog "github: ใช้ผลที่ตรวจไว้เมื่อ $((now-c_ts)) วินาทีก่อน ($c_st)"; return 0
    fi
  fi
  tmp="$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-gh.XXXXXX")" || return 0
  if gh_get steam-usb-launch.sh "$tmp" && gh_looks_like_script "$tmp"; then
    rh="$(sha_of "$tmp")"; GH_REMOTE_HASH="$rh"
    if [[ "$rh" == "$lh" ]]; then GH_STATE=ok; else GH_STATE=mismatch; fi
    printf '%s\t%s\t%s\t%s\n' "$now" "$GH_STATE" "$key" "$rh" > "$GH_CACHE" 2>/dev/null && chmod 600 "$GH_CACHE" 2>/dev/null
    # แถม shortcuts.json จาก GitHub ไว้เป็นตัวเทียบโครงสร้างรอบนี้ (ถ้าไม่ได้/ไม่ใช่ JSON ที่ใช้ได้ = ใช้ reference ที่ดาวน์โหลดไว้)
    if gh_get shortcuts.json "$tmp" && gh_json_valid "$tmp"; then
      GH_JSON_REF="$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/steam-usb-ghref.XXXXXX")" && cp -f "$tmp" "$GH_JSON_REF" || GH_JSON_REF=""
    fi
  fi
  rm -f "$tmp"
  return 0
}
gh_gate() {   # เรียกก่อนแตะ USB ทุกครั้งที่รันเกม
  local mode lh; mode="$(gh_mode)"
  if [[ "$mode" == off ]]; then dlog "github: ปิดการตรวจ (githubcheck=off)"; return 0; fi
  gh_check 0
  lh="$(sha_of "$SELF")"
  case "$GH_STATE" in
    ok) dlog "github: สคริปต์ตรงกับ GitHub (sha256 ${lh:0:16})" ;;
    mismatch)
      if [[ "$mode" == block ]]; then
        die_n "ไม่รัน: สคริปต์ไม่ตรงกับบน GitHub (เครื่อง ${lh:0:12}… / GitHub ${GH_REMOTE_HASH:0:12}…) — อัปเดตด้วย install-autorun.sh หรือถ้าเชื่อใจเวอร์ชันนี้: $0 --github-check warn"
      else
        logn "เตือน: สคริปต์ไม่ตรงกับบน GitHub (เครื่อง ${lh:0:12}… / GitHub ${GH_REMOTE_HASH:0:12}…) — รันต่อเพราะ githubcheck=warn; อัปเดตด้วย install-autorun.sh"
      fi ;;
    *)
      if ref_hash >/dev/null 2>&1; then log "ออฟไลน์ (ต่อ GitHub ไม่ได้): ใช้ไฟล์ที่ดาวน์โหลดไว้ใน $SAFE_DIR เป็นตัวตรวจ"
      else log "ออฟไลน์ และยังไม่มีไฟล์ที่ดาวน์โหลดไว้ใช้ตรวจ — ใช้การตรวจในเครื่องเท่านั้น (รัน install-autorun.sh ตอนมีอินเทอร์เน็ต)"; fi ;;
  esac
  return 0
}
sc_validate() {   # $1=shortcuts.json ; 0 = โครงสร้างตรง, 1 = ไม่ตรง, 2 = อ่านไม่ได้ ; รายละเอียดใน SC_PROBLEMS, ตัวเทียบใน SC_REF_SRC
  local ref="" rc
  SC_PROBLEMS=""; SC_REF_SRC="โครงสร้างมาตรฐานในสคริปต์"
  command -v python3 >/dev/null 2>&1 || return 0
  if [[ -n "$GH_JSON_REF" && -s "$GH_JSON_REF" ]]; then ref="$GH_JSON_REF"; SC_REF_SRC="shortcuts.json บน GitHub"
  elif ref_json_ok && gh_json_valid "$REF_JSON"; then ref="$REF_JSON"; SC_REF_SRC="shortcuts.json ที่ดาวน์โหลดไว้ (ออฟไลน์)"; fi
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
    print("อ่าน JSON ไม่ได้: %s" % ex); sys.exit(2)
if not isinstance(doc, dict):
    print("รากของไฟล์ต้องเป็น object"); sys.exit(1)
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
    if k not in doc: probs.append('ขาดคีย์ระดับบน "%s"' % k)
    elif typ(doc[k]) != t: probs.append('"%s" ต้องเป็น %s แต่เป็น %s' % (k, t, typ(doc[k])))
for k in doc:
    if k != "_comment" and k not in top: probs.append('มีคีย์ระดับบนที่ไม่รู้จัก "%s"' % k)
sc = doc.get("shortcuts")
if isinstance(sc, dict):
    for sid, e in sc.items():
        if not sid.isdigit(): probs.append('key "%s" ต้องเป็นเลขโฟลเดอร์ compatdata' % sid); continue
        if not isinstance(e, dict): probs.append("[%s] ต้องเป็น object" % sid); continue
        for k, t in entry.items():
            if k not in e: probs.append('[%s] ขาดฟิลด์ "%s"' % (sid, k))
            elif typ(e[k]) != t: probs.append('[%s] "%s" ต้องเป็น %s แต่เป็น %s' % (sid, k, t, typ(e[k])))
        for k in e:
            if k not in entry: probs.append('[%s] มีฟิลด์ที่ไม่รู้จัก "%s"' % (sid, k))
for p in probs[:20]: print(p)
if len(probs) > 20: print("... และอีก %d รายการ" % (len(probs) - 20))
sys.exit(1 if probs else 0)
PY
)"; rc=$?
  return $rc
}
# <<< github-check

# ---------- คำสั่งจัดการ ----------
VERIFY=0; SCAN_ONLY=0; SETUP=0; PREFLIGHT=0; BOOT=0; LINK_ONLY=0
case "${1:-}" in
  --watch)
    [[ $# -eq 4 ]] && is_uuid "$2" && is_appid "$3" && [[ -d "$4" ]] || { echo "ใช้: $0 --watch UUID APPID LIBRARY_PATH (เรียกโดยสคริปต์เอง)"; exit 1; }
    watch_usb "$2" "$3" "$4" ;;
  --preflight)
    [[ $# -eq 1 ]] || { echo "ใช้: $0 --preflight"; exit 1; }
    [[ -t 0 ]] || { echo "ต้องรันในเทอร์มินัล (ต้องถามยืนยัน USB)"; exit 1; }
    PREFLIGHT=1; shift ;;
  --eject)
    shift; key=""; force=0
    for a in "$@"; do case "$a" in --force) force=1 ;; *) key="$a" ;; esac; done
    [[ -z "$key" ]] || is_key "$key" || die "รูปแบบ UUID/Label ไม่ถูกต้อง"
    do_eject "$key" "$force"; exit $? ;;
  --park)
    key="${2:-}"; [[ -z "$key" ]] || is_key "$key" || die "รูปแบบ UUID/Label ไม่ถูกต้อง"
    n=0; rc=0
    while read -r d; do
      n=1; u="$(lsblk -dno UUID "$d")"
      park_device "$u"; r=$?
      case $r in
        0) if [[ "$PARK_HOW" == "standby" ]]; then echo "พักแล้ว: $d (ดิสก์ $PARK_DISK) — sync + standby (ไม่ unmount) ดึงออกได้โดยไม่ต้อง eject"
           else echo "พักแล้ว: $d (ดิสก์ $PARK_DISK) — sync เรียบร้อย (สั่ง standby ไม่ได้) ดึงออกได้"; fi ;;
        1) echo "ข้าม $d: ไม่ได้ mount"; rc=1 ;;
        2) echo "ยังพักไม่ได้: มีเกมกำลังรันจาก $d — ปิดเกมก่อน"; rc=1 ;;
        3) echo "ยังพักไม่ได้: Steam กำลังโหลด/อัปเดตเกมลง $d"; rc=1 ;;
        5) echo "สคริปต์อื่นกำลังทำงานอยู่ ลองใหม่อีกครั้ง"; rc=1 ;;
        *) echo "พักไม่สำเร็จ ($d) — ดู: $0 --log"; rc=1 ;;
      esac
    done < <(select_trusted "$key")
    [[ $n -eq 1 ]] || { echo "ไม่พบสื่อที่ trust ที่เสียบอยู่ (ดู: $0 --status)"; rc=1; }
    exit $rc ;;
  --wake)
    key="${2:-}"; [[ -z "$key" ]] || is_key "$key" || die "รูปแบบ UUID/Label ไม่ถูกต้อง"
    n=0
    while read -r d; do
      n=1; u="$(lsblk -dno UUID "$d")"
      if wake_device "$u"; then echo "ปลุกแล้ว: $d (ดิสก์ $(disk_for_uuid "$u"))"; else echo "ล้างสถานะพักแล้ว: $d (ไม่มีตัวช่วย wake)"; fi
    done < <(select_trusted "$key")
    [[ $n -eq 1 ]] || { echo "ไม่พบสื่อที่ trust ที่เสียบอยู่ (ดู: $0 --status)"; exit 1; }
    exit 0 ;;
  --status)
    echo "ผู้ใช้: $USER_NAME   พักอัตโนมัติ: $(autopark_secs) วินาที (0 = ปิด)   ตัวช่วย standby: $([[ -x "$POWER_HELPER" ]] && echo พร้อม || echo "ยังไม่ได้ติดตั้ง (รัน install-autorun.sh)")"
    echo "เสียบแล้วเล่นทันที (autotrust): $(autotrust_on && echo เปิด || echo ปิด)   ต้นฉบับในที่ปลอดภัย: $(ref_hash >/dev/null 2>&1 && echo พร้อม || echo "ไม่พร้อม (รัน install-autorun.sh)")"
    n=0
    while read -r d; do
      n=1; u="$(lsblk -dno UUID "$d")"; mp="$(mount_of "$d")"
      if [[ -z "$mp" ]]; then
        st="ไม่ได้ mount (ดึงออกได้)"
      elif is_parked "$u"; then
        how="$(sed -n 2p "$(parked_mark "$u")" 2>/dev/null)"
        st="พักอยู่ (sync$([[ "$how" == standby ]] && echo " + standby" || echo " เท่านั้น"), ยัง mount อยู่ — ดึงออกได้โดยไม่ต้อง eject; เปิดเกม/มีการใช้งานจะตื่นเอง)"
      else
        st="ทำงาน (mount ที่ $mp)"
        lib_running "$mp" && st+=" — มีเกมกำลังรัน (อย่าดึงออก)"
      fi
      echo "  $(dev_info "$d")  [ดิสก์ $(disk_for_uuid "$u")]  =>  $st"
    done < <(select_trusted "")
    [[ $n -eq 1 ]] || echo "  (ไม่พบสื่อที่ trust ที่เสียบอยู่)"
    exit 0 ;;
  --autopark)
    [[ $# -eq 2 ]] || { echo "ใช้: $0 --autopark on|off|วินาที   (ตอนนี้: $(autopark_secs) วินาที, 0 = ปิด)"; exit 1; }
    v="${2,,}"
    case "$v" in on|off) ;; *) [[ "$v" =~ ^[0-9]{1,6}$ ]] || { echo "ใช้: $0 --autopark on|off|วินาที"; exit 1; } ;; esac
    conf_set autopark "$v" && echo "ตั้งพักอัตโนมัติเป็น $v (มีผลกับการรันเกมครั้งถัดไป; ต่ำสุด 1 วินาที)"; exit 0 ;;
  --provision)
    shift; key=""; yes=0
    for a in "$@"; do case "$a" in --yes) yes=1 ;; *) key="$a" ;; esac; done
    [[ -z "$key" ]] || is_key "$key" || die "รูปแบบ UUID/Label ไม่ถูกต้อง"
    do_provision "$key" "$yes"; exit $? ;;
  --unprovision) do_unprovision; exit 0 ;;
  --strict)
    [[ $# -eq 2 ]] || { echo "ใช้: $0 --strict on|off   (ตอนนี้: $(strict_on && echo on || echo off))"; exit 1; }
    case "${2,,}" in
      on)  conf_set strict on  && echo "เปิดโหมดเข้มงวด: USB ที่ trust แล้วต้องมีสำเนา $LAUNCHER_NAME ตรงต้นฉบับทุกไบต์ทุกครั้งที่เสียบ ถึงจะรันเกม (วางสำเนา: $0 --provision)" ;;
      off) conf_set strict off && echo "ปิดโหมดเข้มงวด: USB ที่ไม่มีสำเนาจะรันได้ (แต่ถ้ามีสำเนาที่ไม่ตรงต้นฉบับ ยังปฏิเสธเสมอ)" ;;
      *)   echo "ใช้: $0 --strict on|off"; exit 1 ;;
    esac
    exit 0 ;;
  --autotrust)
    [[ $# -eq 2 ]] || { echo "ใช้: $0 --autotrust on|off   (ตอนนี้: $(autotrust_on && echo on || echo off))"; exit 1; }
    case "${2,,}" in
      on)  conf_set autotrust on  && echo "เปิด trust อัตโนมัติ: USB ที่มีเกม/compatdata และสำเนา $LAUNCHER_NAME ตรงต้นฉบับ จะเล่นได้ทันทีโดยไม่ถาม" ;;
      off) conf_set autotrust off && echo "ปิด trust อัตโนมัติ: USB ใหม่จะถามอนุมัติตามเดิม" ;;
      *)   echo "ใช้: $0 --autotrust on|off"; exit 1 ;;
    esac
    exit 0 ;;
  --links)
    if [[ -s "$LINKS" ]]; then
      echo "symlink compatdata ที่สคริปต์สร้างไว้ (UUID  ID  link -> target):"
      while IFS=$'\t' read -r u id link target; do
        st="หายไปแล้ว"
        if [[ -L "$link" ]]; then if [[ -e "$link" ]]; then st="ใช้งานได้"; else st="ค้าง (ปลายทางไม่อยู่ — สื่อถูกถอด)"; fi; fi
        echo "  $u  $id  $link -> $target  [$st]"
      done < "$LINKS"
    else
      echo "ยังไม่มี symlink compatdata ที่สคริปต์สร้างไว้"
    fi
    exit 0 ;;
  --unlink)
    [[ $# -le 2 ]] || { echo "ใช้: $0 --unlink [UUID]"; exit 1; }
    [[ -z "${2:-}" ]] || is_uuid "$2" || { echo "ใช้: $0 --unlink [UUID]"; exit 1; }
    unlink_compat "${2:-}"; echo "ลบ symlink compatdata ${2:+ของ $2 }แล้ว (เฉพาะ symlink ที่สคริปต์สร้างเอง ไม่แตะข้อมูลบนสื่อ)"; exit 0 ;;
  --shortcuts)
    n=0
    while read -r f; do
      n=1; echo "ไฟล์ shortcut บนสื่อ (แก้ Target / Start in ได้): $f"
      if [[ -s "$f" ]]; then cat "$f"; else echo "(ยังไม่มี — จะสร้างให้เองเมื่อรันเกมจากสื่อนี้)"; fi
      echo
    done < <(sc_media_files)
    [[ $n -eq 1 ]] || echo "ไม่พบสื่อที่ trust ที่เสียบอยู่ (shortcuts.json อยู่บน USB/SSD ข้างสำเนา $LAUNCHER_NAME)"
    if [[ -s "$SC_CREATED" ]]; then echo "shortcut ที่สคริปต์สร้างไว้ใน Steam (ID  shortcut  proton-mapping):"; sed 's/^/  /' "$SC_CREATED"; fi
    exit 0 ;;
  --target|--start-in)
    if [[ $# -lt 3 ]] || ! is_appid "$2"; then
      if [[ "$1" == --target ]]; then
        echo "ใช้: $0 --target ID \"path ของ .exe\"   (path เต็ม หรือเทียบจาก drive_c เช่น Program Files/Game/Launcher.exe)"
      else
        echo "ใช้: $0 --start-in ID \"path ของโฟลเดอร์เริ่มต้น\"   (path เต็ม หรือเทียบจาก drive_c ; ว่าง = โฟลเดอร์ของ .exe)"
      fi
      exit 1
    fi
    sc_field="Target"; [[ "$1" == --start-in ]] && sc_field="Start in"
    sid="$2"; shift 2; tgt="$*"
    [[ "$tgt" != *[$'\t\r\n"']* ]] || { echo "path มีอักขระต้องห้าม"; exit 1; }
    SHORTCUTS="$(sc_media_file_for_id "$sid")" || { echo "ไม่พบสื่อที่ trust ที่เสียบอยู่และมี compatdata/$sid (เสียบ SSD ของเกมนี้ก่อน)"; exit 1; }
    sc_json set "$sid" "$sc_field" "$tgt" || exit 1
    echo "ตั้ง $sc_field ของ $sid = $tgt แล้ว (ไฟล์: $SHORTCUTS) — รัน $0 ตอน SSD เสียบอยู่ (หรือเสียบใหม่) เพื่อให้ Steam อัปเดต (Steam จะรีสตาร์ท 1 ครั้ง)"
    exit 0 ;;
  --edit-shortcuts)   # [ID]
    if [[ -n "${2:-}" ]]; then
      is_appid "$2" || { echo "ใช้: $0 --edit-shortcuts [ID]"; exit 1; }
      SHORTCUTS="$(sc_media_file_for_id "$2")" || { echo "ไม่พบสื่อที่ trust ที่เสียบอยู่และมี compatdata/$2"; exit 1; }
    else
      SHORTCUTS="$(sc_media_files | head -n1)"
      [[ $(sc_media_files | wc -l) -le 1 ]] || echo "มีหลายสื่อที่เสียบอยู่ — เปิดไฟล์แรก (ระบุ ID เพื่อเลือก: $0 --edit-shortcuts ID)"
    fi
    [[ -f "$SHORTCUTS" ]] || { echo "ยังไม่มี shortcuts.json บนสื่อ (จะสร้างเมื่อรันเกมจากสื่อที่มี compatdata/<ID>)"; exit 1; }
    for ed in "${VISUAL:-}" "${EDITOR:-}" kate kwrite nano xdg-open; do
      [[ -n "$ed" ]] && command -v "$ed" >/dev/null 2>&1 && exec "$ed" "$SHORTCUTS"
    done
    echo "ไม่พบโปรแกรมแก้ไขข้อความ — เปิดแก้เอง: $SHORTCUTS"; exit 1 ;;
  --unregister-steam)   # ใช้โดย install-autorun.sh --remove (หรือรันเอง): ถอน symlink compatdata, storage, shortcut + Proton mapping ที่สคริปต์เพิ่มไว้ใน Steam
    unregister_steam; exit 0 ;;
  --unshortcut-offline)   # ใช้โดย install-autorun.sh --remove (Steam ต้องปิดสนิทอยู่แล้ว) : ลบ shortcut + Proton mapping ที่สคริปต์สร้างไว้
    [[ -s "$SC_CREATED" ]] || exit 0
    command -v python3 >/dev/null 2>&1 || { echo "ไม่มี python3 — ลบ shortcut ใน Steam เอง"; exit 1; }
    sc_py remove "$STEAM_ROOT" "$SC_CREATED" "$SC_CREATED"; exit $? ;;
  --list)    cat "$CONF"; exit 0 ;;
  --log)     cat "$LOGFILE" 2>/dev/null || echo "ยังไม่มี log ($LOGFILE)"; exit 0 ;;
  --trusted) cat "$TRUSTED"; exit 0 ;;
  --add)
    [[ $# -eq 3 ]] && is_name "$2" && is_appid "$3" || { echo "ใช้: $0 --add ชื่อ(A-Z a-z 0-9 _ . -) ID(ตัวเลข)"; exit 1; }
    conf_set "$2" "$3" && echo "เพิ่ม/แก้ไข $2=$3"; exit 0 ;;
  --default)
    [[ $# -eq 2 ]] && { is_name "$2" || is_appid "$2"; } || { echo "ใช้: $0 --default auto|ชื่อ|ID"; exit 1; }
    conf_set default "$2" && echo "ตั้งค่า default เป็น $2"; exit 0 ;;
  --untrust)
    [[ $# -eq 2 ]] && is_uuid "$2" || { echo "ใช้: $0 --untrust UUID"; exit 1; }
    tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")"
    awk -v u="$2" '$1!=u' "$TRUSTED" > "$tmp" && mv "$tmp" "$TRUSTED" && chmod 600 "$TRUSTED"
    [[ -f "$SERIALS" ]] && { tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")"; awk -F'\t' -v u="$2" '$1!=u' "$SERIALS" > "$tmp" && mv "$tmp" "$SERIALS" && chmod 600 "$SERIALS"; }
    echo "ถอน trust $2 แล้ว"; exit 0 ;;
  --rebind)
    [[ $# -eq 2 ]] && is_uuid "$2" || { echo "ใช้: $0 --rebind UUID"; exit 1; }
    is_trusted "$2" || { echo "UUID นี้ยังไม่ได้ trust"; exit 1; }
    read -rp "ยืนยันว่าเป็น USB/SSD ของคุณเอง และต้องการล้างการผูก serial เดิมของ $2? [y/N] " ans </dev/tty || exit 1
    [[ "$ans" == [yY]* ]] || { echo "ยกเลิก"; exit 1; }
    [[ -f "$SERIALS" ]] && { tmp="$(mktemp "$CONF_DIR/.tmp.XXXXXX")"; awk -F'\t' -v u="$2" '$1!=u' "$SERIALS" > "$tmp" && mv "$tmp" "$SERIALS" && chmod 600 "$SERIALS"; }
    echo "ล้างการผูก serial ของ $2 แล้ว — เสียบใหม่เพื่อจดค่าใหม่"; exit 0 ;;
  --trust)
    key="${2:-}"
    if [[ -z "$key" ]]; then
      echo "ผู้ใช้: $USER_NAME   USB ที่เสียบอยู่ (UUID  FS  SIZE  LABEL):"
      while read -r d; do echo "  $(dev_info "$d")"; done < <(usb_parts)
      echo "อนุมัติด้วย: $0 --trust UUID   (หรือ --trust LABEL ถ้า label ไม่ซ้ำ)"; exit 0
    fi
    is_key "$key" || die "รูปแบบ UUID/Label ไม่ถูกต้อง"
    found=""; matches=()
    while read -r d; do
      [[ "$(lsblk -dno UUID "$d")" == "$key" ]] && found="$d"
      [[ "$(lsblk -dno LABEL "$d")" == "$key" ]] && matches+=("$d")
    done < <(usb_parts)
    if [[ -z "$found" ]]; then
      [[ ${#matches[@]} -le 1 ]] || die "มี USB ${#matches[@]} ตัวที่ใช้ label '$key' ซ้ำกัน — ใช้ UUID แทน (รัน: $0 --trust)"
      [[ ${#matches[@]} -eq 1 ]] && found="${matches[0]}"
    fi
    [[ -n "$found" ]] || die "ไม่พบ USB UUID/Label นี้ที่เสียบอยู่ (ต้องเสียบก่อนจึงจะ trust ได้)"
    uuid="$(lsblk -dno UUID "$found")"; fs="$(lsblk -dno FSTYPE "$found")"
    fs_ok "$fs" || die "filesystem '$fs' ไม่อยู่ในรายการที่อนุญาต ($ALLOWED_FS)"
    is_trusted "$uuid" && { echo "trust อยู่แล้ว"; exit 0; }
    echo "จะ trust: $(dev_info "$found")"
    read -rp "ยืนยันว่านี่คือ USB ของคุณเอง? [y/N] " ans
    [[ "$ans" == [yY]* ]] || { echo "ยกเลิก"; exit 1; }
    echo "$uuid  # $(clean "$(lsblk -dno LABEL "$found")") $(date +%F)" >> "$TRUSTED"
    echo "trust แล้ว (ผูกกับ UUID $uuid)"; exit 0 ;;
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
    echo "ต้องผ่านทุกข้อจึงจะถูกสแกน: BUS=usb หรือ sd (SD card), FS อยู่ใน [$ALLOWED_FS], TRUSTED=yes, NOSUID/DEV=ok"
    exit 0 ;;
  --check)
    echo "ผู้ใช้: $USER_NAME   โหมดตรวจ GitHub: $(gh_mode)"; chk_rc=0
    if rh="$(ref_hash 2>/dev/null)"; then
      echo "ไฟล์ที่ดาวน์โหลดไว้ (ที่ปลอดภัย $SAFE_DIR): พร้อม sha256 ${rh:0:16}…"
      if [[ "$(sha_of "$SELF")" == "$rh" ]]; then echo "  ✓ สคริปต์ที่รันตรงกับไฟล์ที่ดาวน์โหลดไว้"; else echo "  ✗ สคริปต์ที่รันไม่ตรงกับไฟล์ที่ดาวน์โหลดไว้"; chk_rc=1; fi
    else
      echo "ไฟล์ที่ดาวน์โหลดไว้: ยังไม่มี/ไม่พร้อม (รัน install-autorun.sh ตอนมีอินเทอร์เน็ต)"
    fi
    gh_check 1
    case "$GH_STATE" in
      ok)       echo "GitHub: ✓ ตรงกับ GitHub ($GH_REPO @ $GH_REF)" ;;
      mismatch) echo "GitHub: ✗ ไม่ตรง (เครื่อง $(sha_of "$SELF" | cut -c1-12)… / GitHub ${GH_REMOTE_HASH:0:12}…) — อัปเดตด้วย install-autorun.sh"; chk_rc=1 ;;
      *)        echo "GitHub: ต่อไม่ได้ (ออฟไลน์) — ใช้ไฟล์ที่ดาวน์โหลดไว้เป็นตัวตรวจ" ;;
    esac
    n=0
    while read -r f; do
      n=1; echo "shortcuts.json: $f"
      if [[ ! -s "$f" ]]; then echo "  (ยังไม่มี/ว่าง — จะสร้างให้เองเมื่อรันเกมจากสื่อนี้)"; continue; fi
      sc_validate "$f"; r=$?
      if [[ $r -eq 0 ]]; then echo "  ✓ โครงสร้างตรงกับ $SC_REF_SRC"
      else echo "  ✗ โครงสร้างไม่ตรง (เทียบกับ $SC_REF_SRC):"; sed 's/^/      - /' <<<"$SC_PROBLEMS"; chk_rc=1; fi
    done < <(sc_media_files)
    [[ $n -eq 1 ]] || echo "(ไม่พบสื่อที่ trust ที่เสียบอยู่ — ข้ามการตรวจ shortcuts.json)"
    exit $chk_rc ;;
  --github-check)
    [[ $# -eq 2 ]] || { echo "ใช้: $0 --github-check block|warn|off   (ตอนนี้: $(gh_mode))"; exit 1; }
    case "${2,,}" in
      block) conf_set githubcheck block && echo "ไม่ตรงกับ GitHub = ปฏิเสธรัน (ออฟไลน์ใช้ไฟล์ที่ดาวน์โหลดไว้ตรวจ)" ;;
      warn)  conf_set githubcheck warn  && echo "ไม่ตรงกับ GitHub = เตือนแล้วรันต่อ" ;;
      off)   conf_set githubcheck off   && echo "ปิดการตรวจกับ GitHub (ยังตรวจกับไฟล์ที่ดาวน์โหลดไว้ในเครื่องตามเดิม)" ;;
      *)     echo "ใช้: $0 --github-check block|warn|off"; exit 1 ;;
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
  dlog "================ เริ่มทำงาน ================"
  dlog "args=[$*] user=$USER_NAME uid=$(id -u) tty=$([[ -t 0 ]] && echo yes || echo no) ppid_cmd=$(ps -o comm= -p $PPID 2>/dev/null)"
  dlog "env: DISPLAY=${DISPLAY:-} WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-} XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-} XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-} XDG_CURRENT_DESKTOP=${XDG_CURRENT_DESKTOP:-} XDG_SESSION_ID=${XDG_SESSION_ID:-} DBUS=${DBUS_SESSION_BUS_ADDRESS:-}"
  dlog "steam_root=$STEAM_ROOT vdf_exists=$([[ -f "$VDF" ]] && echo yes || echo no) steam_bin=$(command -v steam || echo none)"
  gs="$(pgrep -af 'gamescope' | cut -c1-160 | tr '\n' '|')"
  st="$(pgrep -af '(^|/)steam( |$)' | cut -c1-200 | tr '\n' '|')"
  gw="$(pgrep -f steamwebhelper | wc -l)"
  dlog "gamescope procs: ${gs:-ไม่มี}"
  dlog "steam procs: ${st:-ไม่มี}  steamwebhelper_count=$gw"
  dlog "usb partitions: $(usb_parts | while read -r d; do echo -n "[$d $(dev_info "$d") mp=$(lsblk -dno MOUNTPOINT "$d" | head -n1) trusted=$(is_trusted "$(lsblk -dno UUID "$d")" && echo yes || echo no)] "; done)"
}
case "$SETUP$VERIFY$SCAN_ONLY$PREFLIGHT$BOOT" in *1*|00000) dump_state "$@" ;; esac

if [[ $BOOT -eq 1 ]]; then
  for _ in $(seq 1 90); do in_game_mode && break; sleep 1; done
  in_game_mode || exit 0
fi

# ---------- เลือกเกมที่ต้องการ ----------
APPID=""; WANT_NAME=""
arg="${1:-default}"
[[ "$arg" == "default" ]] && arg="$(conf_get default)"
[[ "$arg" == "auto" || $PREFLIGHT -eq 1 ]] && arg=""
if [[ -n "$arg" ]]; then
  if is_appid "$arg"; then
    APPID="$arg"
  else
    is_name "$arg" || die "ชื่อเกมไม่ถูกต้อง"
    mapped="$(conf_get "$arg")"
    if is_appid "$mapped"; then APPID="$mapped"; else WANT_NAME="$arg"; fi
  fi
fi

# ---------- กันรันซ้อน ----------
exec 9>"$LOCK"
flock -n 9 || { log "กำลังทำงานอยู่แล้ว"; exit 0; }

# ---------- ตรวจกับ GitHub / ไฟล์ที่ดาวน์โหลดไว้ ก่อนแตะ USB ----------
[[ $PREFLIGHT -eq 1 ]] || gh_gate

# ---------- 1) mount เฉพาะ USB ที่ trust + ตรวจ filesystem/ตัวเลือก mount ----------
FRESH_MOUNT=0
declare -A LIB_OF_APP=() NAME_OF_APP=() USB_OF_APP=() UUID_OF_APP=() LABEL_OF_APP=() KIND_OF_APP=() COMPAT_DIR_OF=() LIBS=()
untrusted=0; refused=0

ask_trust() {
  local dev="$1" uuid="$2" label size msg rc ans
  label="$(clean "$(lsblk -dno LABEL "$dev")")"; size="$(lsblk -dno SIZE "$dev")"
  if [[ $PREFLIGHT -eq 1 ]]; then
    echo
    echo "พบ USB:  $(dev_info "$dev")"
    read -rp "เป็น USB ของคุณเอง และอนุญาต mount เพื่อตรวจเกม/compatdata บน USB? [y/N] " ans </dev/tty || return 1
    [[ "$ans" == [yY]* ]]; return
  fi
  if [[ $SETUP -eq 1 ]]; then
    if [[ -n "${STEAM_USB_PREAPPROVED:-}" && "$STEAM_USB_PREAPPROVED" == "$uuid" ]]; then
      echo "$uuid  # ${label:-compatdata} $(date +%F) (ติดตั้ง)" >> "$TRUSTED"
      return 0
    fi
    echo
    echo "พบ USB ที่ยังไม่ได้ trust:  $(dev_info "$dev")"
    read -rp "ยืนยันว่านี่คือ USB ของคุณเอง และต้องการ trust เพื่อรันเกมจากมัน? [y/N] " ans </dev/tty || return 1
    [[ "$ans" == [yY]* ]] || return 1
    echo "$uuid  # ${label:-compatdata} $(date +%F) (setup)" >> "$TRUSTED"
    return 0
  fi
  if in_game_mode; then
    log "พบ USB ใหม่ที่ยังไม่ trust ($label) — Game Mode ไม่ถามอนุมัติ ไปทำใน Desktop Mode: ~/.local/bin/steam-usb-launch.sh --trust"
    return 1
  fi
  [[ "${TRUST_PROMPT:-1}" == "1" ]] || return 1
  grep -qx "$uuid" "$DECLINED" 2>/dev/null && return 1
  [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]] || return 1
  msg="พบ USB ใหม่ที่ยังไม่เคยอนุมัติ"$'\n'"ชื่อ: $label"$'\n'"ขนาด: $size"$'\n'"UUID: $uuid"$'\n\n'"เป็น USB ของคุณเอง และต้องการ trust เพื่อรันเกมจากมันหรือไม่?"
  if command -v kdialog >/dev/null 2>&1; then
    kdialog --warningyesno "$msg" --yes-label "Trust" --no-label "ไม่"; rc=$?
  elif command -v zenity >/dev/null 2>&1; then
    zenity --question --text="$msg" --ok-label="Trust" --cancel-label="ไม่"; rc=$?
  else
    return 1
  fi
  if [[ $rc -eq 0 ]]; then
    echo "$uuid  # ${label:-compatdata} $(date +%F) (อนุมัติผ่านหน้าต่าง)" >> "$TRUSTED"
    return 0
  fi
  [[ $rc -eq 1 ]] && echo "$uuid" >> "$DECLINED"
  return 1
}
show_found() {
  local id l
  [[ ${untrusted:-0} -gt 0 ]] && echo "มี USB ที่ยังไม่ได้ trust $untrusted ตัว"
  echo "เกม/compatdata ที่พบบน USB ที่ได้รับอนุญาต (ID  ชื่อ  ประเภท  [USB LABEL]  ตำแหน่ง):"
  for id in "${!LIB_OF_APP[@]}"; do
    echo "  $id  ${NAME_OF_APP[$id]}  [${KIND_OF_APP[$id]}]  [${USB_OF_APP[$id]}]  (${LIB_OF_APP[$id]})"
  done
  for l in "${!LIBS[@]}"; do
    [[ -d "$l/steamapps/common" ]] || continue
    echo "โฟลเดอร์ใน $l/steamapps/common:"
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
  fs_ok "$fs" || { log "ข้าม $dev: filesystem '$fs' ไม่อยู่ในรายการที่อนุญาต"; continue; }
  if [[ $PREFLIGHT -eq 0 ]] && ! serial_check "$dev" "$uuid"; then
    logn "ไม่แตะ $dev ($ulabel): $SERIAL_WHY"; refused=$((refused+1)); continue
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
    wake_device "$uuid"; log "ตื่นตัวแล้ว: ปลุก $dev ก่อนรันเกม"
  elif [[ $FRESH_MOUNT -eq 1 ]]; then
    ( wake_device "$uuid" || true ) 9>&- &
    dlog "usb: ปลุก $dev หลัง mount ใหม่ (เบื้องหลัง)"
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
    log "ข้าม $mp: ไม่ได้ mount แบบ nosuid,nodev"; continue
  fi
  if [[ "$opts" == *,ro,* ]]; then
    dlog "usb: $dev mount เป็น read-only (opts=$opts) — ลอง mount ใหม่แบบอ่าน-เขียน"
    if udisksctl unmount -b "$dev" >/dev/null 2>&1 && udisksctl mount -b "$dev" --options nosuid,nodev >/dev/null 2>&1; then
      mp="$(lsblk -dno MOUNTPOINT "$dev" | head -n1)"
      [[ -n "$mp" && -d "$mp" ]] || continue
      opts=",$(findmnt -no OPTIONS --target "$mp" 2>/dev/null),"
    fi
    if [[ "$opts" == *,ro,* ]]; then
      log "ข้าม $mp: USB ถูก mount แบบอ่านอย่างเดียว"; continue
    fi
  fi
  dlog "usb: $dev mount=$mp opts=$opts"
  mp_real="$(realpath -e "$mp")" || continue
  if [[ $PREFLIGHT -eq 0 ]] && ! usb_copy_check "$mp_real"; then
    logn "ไม่รันเกมจาก $dev ($ulabel): $USB_COPY_WHY — วางสำเนาที่ถูกต้อง: steam-usb-launch.sh --provision $uuid"
    refused=$((refused+1))
    [[ $FRESH_MOUNT -eq 1 ]] && udisksctl unmount -b "$dev" >/dev/null 2>&1
    continue
  fi

  # ---------- 2) หาเกมจาก appmanifest_<ID>.acf และ compatdata/<ตัวเลข> ----------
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
        log "ข้ามเกม APPID $id บน $dev: installdir '$idir' ไม่ปลอดภัย"; refused=$((refused+1)); continue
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
          log "ข้าม compatdata $id บน $dev: symlink ชี้ออกนอกสื่อ"; refused=$((refused+1)); continue
        fi
      fi
      [[ -d "$entry" ]] || continue
      if [[ -z "${LIB_OF_APP[$id]:-}" ]]; then
        LIB_OF_APP[$id]="$mp_real"
        NAME_OF_APP[$id]="$(compat_game_name "$entry" "$id")"
        KIND_OF_APP[$id]="compatdata"
        COMPAT_DIR_OF[$id]="$(realpath -e "$entry" 2>/dev/null)"   # ปลายทางของ symlink ที่จะสร้างใน Steam
        USB_OF_APP[$id]="${ulabel:-$uuid}"
        LABEL_OF_APP[$id]="$ulabel"
        UUID_OF_APP[$id]="$uuid"
      fi
    done
  done
done < <(usb_parts)

if [[ $SCAN_ONLY -eq 1 ]]; then show_found; exit 0; fi

# ---------- โหมด preflight ----------
# ผ่านเมื่อพบเกม Steam และ/หรือ non-Steam (compatdata/<ตัวเลข>) บนสื่อเดียวกัน (มีได้หลายรายการ ตราบใดที่อยู่บน USB/SSD ตัวเดียว)
if [[ $PREFLIGHT -eq 1 ]]; then
  pf_id=""; pf_uuid=""; pf_multi=0; pf_steam=0; pf_compat=0
  for id in $(printf '%s\n' "${!LIB_OF_APP[@]}" | sort -n); do
    [[ -n "$pf_uuid" && "$pf_uuid" != "${UUID_OF_APP[$id]}" ]] && pf_multi=1
    [[ -n "$pf_uuid" ]] || pf_uuid="${UUID_OF_APP[$id]}"
    if [[ "${KIND_OF_APP[$id]}" == "steam" ]]; then pf_steam=$((pf_steam+1)); else pf_compat=$((pf_compat+1)); fi
    if [[ -z "$pf_id" ]] || { [[ "${LABEL_OF_APP[$id]}" == "$id" && "${LABEL_OF_APP[$pf_id]}" != "$pf_id" ]]; }; then pf_id="$id"; fi
  done
  if [[ -z "$pf_id" ]]; then
    echo "ไม่พบเกม Steam หรือโฟลเดอร์ compatdata/<ตัวเลข> บน USB — ยกเลิกการติดตั้ง"
    [[ $untrusted -gt 0 ]] && echo "(USB ที่ไม่ได้อนุญาต $untrusted ตัวไม่ถูกแตะต้อง)"
    exit 2
  fi
  if [[ $pf_multi -eq 1 ]]; then echo "พบเกมบน USB/SSD มากกว่าหนึ่งตัว — ระบุไม่ได้ ยกเลิก (เสียบทีละตัว)"; show_found; exit 3; fi
  [[ -f "$VDF" ]] || { echo "ไม่พบ $VDF — เปิด Steam และล็อกอินอย่างน้อยหนึ่งครั้งก่อนติดตั้ง (หรือกำหนด STEAM_ROOT)"; exit 4; }
  command -v python3 >/dev/null 2>&1 || { echo "ต้องมี python3 เพื่อเพิ่ม library ใน Steam"; exit 4; }
  echo "พบเป้าหมาย: ${NAME_OF_APP[$pf_id]} (ID $pf_id, ${KIND_OF_APP[$pf_id]}) บน USB Label '${LABEL_OF_APP[$pf_id]}'  [เกม Steam $pf_steam รายการ, non-Steam $pf_compat รายการ]"
  [[ -n "${PREFLIGHT_OUT:-}" ]] && printf '%s\t%s\t%s\n' "${UUID_OF_APP[$pf_id]}" "$pf_id" "${NAME_OF_APP[$pf_id]}" > "$PREFLIGHT_OUT"
  exit 0
fi

if [[ ${#LIB_OF_APP[@]} -eq 0 ]]; then
  if [[ $untrusted -gt 0 ]]; then
    die "พบ USB ที่ยังไม่ได้ trust ($untrusted ตัว) จึงไม่แตะต้อง — ถ้าเป็นของคุณ รัน: $0 --setup"
  fi
  [[ $refused -gt 0 ]] && die_n "ไม่รันเกม: USB ที่ trust ไม่ผ่านการตรวจความปลอดภัย ($refused รายการ) — ดูเหตุผลด้วย: $0 --log"
  die "ไม่พบเกม Steam หรือ compatdata/<ตัวเลข> บน USB ที่ trust (ลอง: $0 --diag)"
fi

# ---------- 2b) non-Steam: สร้าง symlink compatdata/<ID> -> $STEAM_ROOT/steamapps/compatdata/<ID> (เสียบใหม่ = สร้างใหม่) ----------
# เฉพาะ ID ที่เป็น shortcut non-Steam (>= SHORTCUT_MIN_ID) — prefix ของเกม Steam ปกติ (appid เล็ก) ไม่ถูกแตะ
for id in "${!COMPAT_DIR_OF[@]}"; do
  is_shortcut_id "$id" || continue
  [[ -n "${COMPAT_DIR_OF[$id]}" ]] || continue
  link_compat "${UUID_OF_APP[$id]}" "$id" "${COMPAT_DIR_OF[$id]}"
done
if [[ $LINK_ONLY -eq 1 ]]; then
  if [[ -s "$LINKS" ]]; then cut -f2,3,4 "$LINKS" | sed 's/\t/  /; s/\t/ -> /'; else echo "ไม่พบเกม non-Steam (compatdata/<ID> ที่เป็น shortcut) บนสื่อที่ trust"; fi
  exit 0
fi

# ---------- 2c) non-Steam: เตรียม shortcut ใน Library (Target จาก shortcuts.json / ตรวจเจอเอง) ----------
sc_prepare

# ---------- 3) เลือกเกม ----------
if [[ -z "$APPID" && -n "$WANT_NAME" ]]; then
  want="${WANT_NAME,,}"
  for id in "${!NAME_OF_APP[@]}"; do
    n="${NAME_OF_APP[$id]}"; n="${n,,}"
    if [[ "$n" == "${want//_/ }" || "${n// /_}" == "$want" ]]; then APPID="$id"; break; fi
  done
  [[ -n "$APPID" ]] || { show_found; die "ไม่พบเกมชื่อ '$WANT_NAME' บน USB ที่ trust"; }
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
    if in_game_mode; then show_found; die "พบหลายเกมบน USB และ Game Mode ถามเลือกไม่ได้ — ตั้งค่า: $0 --default ชื่อ|ID"; fi
    list=(); for id in "${!LIB_OF_APP[@]}"; do list+=("$id" "${NAME_OF_APP[$id]} [${KIND_OF_APP[$id]} | ${USB_OF_APP[$id]}]"); done
    if command -v kdialog >/dev/null && [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then APPID="$(kdialog --menu "เลือกเกม" "${list[@]}")"
    elif command -v zenity >/dev/null && [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then APPID="$(zenity --list --column=ID --column=Game "${list[@]}")"
    else printf '%s\n' "${list[@]}" | paste - -; read -rp "ID: " APPID </dev/tty; fi
  fi
fi
is_appid "$APPID" || die "ID ไม่ถูกต้อง"
[[ -v "LIB_OF_APP[$APPID]" ]] || { show_found; die "ID $APPID ไม่พบบน USB ที่ trust (ลอง: $0 --diag)"; }
LIB="${LIB_OF_APP[$APPID]}"
if [[ "$LIB" == *\"* || "$LIB" == *\\* || "$LIB" == *$'\n'* ]]; then
  die "path มีอักขระต้องห้าม ปฏิเสธเพื่อความปลอดภัย"
fi
log "พบ ${NAME_OF_APP[$APPID]} (${KIND_OF_APP[$APPID]}) บน USB '${USB_OF_APP[$APPID]}' ที่ $LIB (ผู้ใช้ $USER_NAME)"

wait_storage_ready() {
  local lib="$1" id="$2" i max="${STORAGE_WAIT:-30}" t0=$SECONDS
  for ((i=0; i<max*10; i++)); do
    if timeout 5 test -d "$lib"; then
      if [[ -f "$lib/steamapps/appmanifest_$id.acf" || -d "$lib/compatdata/$id" || -d "$lib/steamapps/compatdata/$id" ]]; then
        dlog "storage พร้อม (รอ $((SECONDS-t0)) วินาที)"; return 0
      fi
      if find "$lib" -maxdepth 3 -type d -path "*/compatdata/$id" 2>/dev/null | head -n1 | grep -q .; then
        dlog "storage พร้อม (รอ $((SECONDS-t0)) วินาที)"; return 0
      fi
    fi
    sleep 0.1
  done
  dlog "storage ยังอ่านไม่ได้หลังรอ ${max} วินาที"
  return 1
}
wait_storage_ready "$LIB" "$APPID" || log "เตือน: ยังอ่านเส้นทางเกม/compatdata ไม่ครบเวลา ${STORAGE_WAIT:-30} วินาที — จะลองสั่งเกมต่อ"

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
  dlog "settle: libraryfolder.vdf ใหม่=$found (รอ ${i} รอบ x0.1s)"
}

# ---------- 4) ลงทะเบียน library ใน Steam ----------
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
[[ -f "$VDF" ]] || die "ไม่พบ $VDF — เปิด Steam ล็อกอินอย่างน้อยหนึ่งครั้งก่อน (หรือกำหนด STEAM_ROOT)"
[[ -t 0 ]] || wait_session || die_n "session ยังไม่พร้อม (ไม่พบ Game Mode, Steam หรือ DISPLAY) จึงไม่เปิด Steam เอง"
GAME_MODE_ON=0; in_game_mode && GAME_MODE_ON=1
import_sys_display; import_steam_env
if [[ $GAME_MODE_ON -eq 1 ]]; then wait_steam_ready || die_n "รอ Steam ใน Game Mode เปิดไม่สำเร็จ"; import_steam_env; fi
if [[ -d "$LIB/steamapps" || $NEED_SC -eq 1 ]]; then
  if lib_registered && [[ $NEED_SC -eq 0 ]]; then
    log "Steam มี storage ของ USB นี้อยู่แล้ว"
  else
    if pgrep -x steam >/dev/null && [[ -n "$(running_ids)" ]]; then
      die_n "มีเกมอื่นกำลังรันอยู่ — ไม่ปิด Steam เพื่อกันเกม/เซฟเสียหาย ปิดเกมก่อนแล้วเสียบ USB นี้ใหม่"
    fi
    for attempt in 1 2; do
      SETTLE_REF="$(mktemp)"; sleep 0.05
      if steam_procs_up; then
        if [[ $GAME_MODE_ON -eq 1 ]]; then
          logn "Game Mode: เพิ่ม storage/shortcut ของ USB แล้วต้องรีสตาร์ท Steam — หน้าจอ Game Mode จะเริ่มใหม่ครู่หนึ่ง (รอบที่ $attempt)"
        else
          logn "ปิด Steam เพื่อเพิ่ม storage/shortcut ของ USB แล้วเปิดใหม่ (รอบที่ $attempt)..."
        fi
        stop_steam || die_n "ปิด Steam ไม่สำเร็จ จึงไม่แก้ libraryfolders.vdf"
      fi
      if ! lib_registered; then
        add_library_vdf || die_n "แก้ libraryfolders.vdf ไม่สำเร็จ (มีไฟล์สำรอง $VDF.bak)"
        log "เพิ่ม storage ของ USB ($LIB) ลงใน Steam แล้ว"
      fi
      if [[ $NEED_SC -eq 1 ]]; then
        sc_apply && log "เพิ่ม/อัปเดต shortcut ใน Steam Library แล้ว" || logn "สร้าง shortcut ใน Steam ไม่สมบูรณ์ — ดู: $0 --log"
      fi
      if [[ $GAME_MODE_ON -eq 1 ]]; then
        dlog "Game Mode: รอ session เริ่ม Steam ตัวใหม่"
        sleep 1
        wait_steam_ready || die_n "Steam ไม่กลับมาหลังเพิ่ม storage"
        import_steam_env force
      else
        steam_procs_up && die_n "Steam ถูกเปิดขึ้นมาก่อนเปิดใหม่ — ปิด Steam เองแล้วเสียบ USB ใหม่"
        log "เปิด Steam ใหม่เพื่อโหลด storage ใหม่..."
        launch_bg steam -silent
        wait_steam_ready || log "เตือน: รอ Steam เปิดไม่ครบเวลา"
      fi
      [[ $NEED_SC -eq 1 || -d "$LIB/steamapps" ]] || die_n "ไม่พบ library บน USB หลัง Steam รีสตาร์ท"
      [[ -d "$LIB/steamapps" ]] && steam_settle
      [[ $NEED_SC -eq 1 ]] && sleep "${SC_SETTLE:-3}"
      rm -f "$SETTLE_REF"; SETTLE_REF=""
      if lib_registered; then log "Steam โหลด storage ใหม่แล้ว"; break; fi
      [[ $attempt -eq 2 ]] && die_n "Steam เขียนทับ libraryfolders.vdf จน storage หาย (ลอง 2 รอบ)"
      log "storage หายจาก libraryfolders.vdf หลัง Steam เริ่มใหม่ — ทำซ้ำอีกรอบ"
    done
  fi
fi

# ---------- 5) รัน (หรือ verify) ----------
action="rungameid"; [[ $VERIFY -eq 1 ]] && action="validate"
# เกม Steam: ใช้ APPID ตรง ๆ (เหมือนเดิม) | เกม non-Steam: เลข compatdata คือ appid ของ shortcut -> แปลงเป็น game id 64 บิต
LAUNCH_ID="$APPID"
if [[ "${KIND_OF_APP[$APPID]}" == "compatdata" ]] && is_shortcut_id "$APPID"; then
  [[ $VERIFY -eq 0 ]] || die "เกม non-Steam ใช้ --verify ไม่ได้ (ไม่มีไฟล์เกมใน Steam ให้ตรวจ)"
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
  dlog "เริ่ม watcher ถอด USB แล้วปิดเกม (uuid=${UUID_OF_APP[$APPID]})"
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
    [[ $_up -eq 1 ]] && { dlog "launch: เกมขึ้นแล้ว (สั่งครั้งที่ $((_tries+1)))"; break; }
    [[ $_tries -ge ${LAUNCH_RETRIES:-2} ]] && { log "เตือน: เกมยังไม่ขึ้นหลังสั่ง $((_tries+1)) ครั้ง — ดูสาเหตุ: $0 --log"; break; }
    _tries=$((_tries+1))
    log "เกมยังไม่ขึ้น — สั่งรันซ้ำ ครั้งที่ $_tries"
    wait_storage_ready "$LIB" "$APPID" || true
    sleep 0.5
    launch_steam_game
  done
fi
