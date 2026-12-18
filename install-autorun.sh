#!/usr/bin/env bash
# install-autorun.sh (เวอร์ชันเสริมความปลอดภัย + dynamic + รองรับทั้งเกม Steam และ non-Steam)
# ใช้: ./install-autorun.sh                  ติดตั้ง (เสียบ USB เกมไว้ก่อน)
#        - รองรับทั้งเกม Steam (appmanifest_<APPID>.acf) และเกมนอก Steam (compatdata/<ID> เช่น 2396002357)
#        - ติดตั้ง, trust USB, เพิ่ม storage ใน Steam (ถ้ายังไม่มี), รันเกมทันที
#        - เกม non-Steam: สร้าง symlink $HOME/.local/share/Steam/steamapps/compatdata/<ID> -> compatdata/<ID> บน SSD ให้เอง
#          ถอด SSD/eject = ลบ symlink, เสียบใหม่ = สร้างใหม่ ; รันเกมผ่าน shortcut ใน Steam (steam://rungameid/<game id 64 บิต>)
#          สร้าง shortcut + ตั้ง Proton ใน Steam Library ให้เอง (appid = เลขโฟลเดอร์ compatdata) ; Target (.exe) ตรวจเจอเองและแก้ได้ใน shortcuts.json บน USB/SSD (ข้างสำเนา steam-usb-launch.sh)
#          SSD เกมใหม่ที่มี compatdata/<ID> = สร้าง shortcut ใหม่ให้เหมือนกัน (Steam รีสตาร์ท 1 ครั้งตอนเพิ่ม)
#      ./install-autorun.sh --remove      ถอนทั้งหมดไม่เหลืออะไร: สคริปต์ กฎ udev service ตัวช่วย root กฎ sudo ไฟล์ตั้งค่า รายการ trust log
#                                         ที่ปลอดภัย (ต้นฉบับ+hash) สำเนาสคริปต์บน USB ที่เสียบอยู่ storage ที่เพิ่มใน Steam และถอนโปรแกรมที่ตัวติดตั้งลงไว้
#                                         ซึ่งไม่มีใครใช้แล้ว (เช่น hdparm lsof udisks2; ไม่ถอน python/โปรแกรมพื้นฐาน หรือตัวที่โปรแกรมอื่นยังต้องใช้)
#      ./install-autorun.sh --remove --yes   เหมือนกัน แต่ไม่ถามยืนยัน
# เสียบแล้วเล่นทันที: ตอนติดตั้งจะเก็บสำเนาต้นฉบับ steam-usb-launch.sh + sha256 ไว้ในที่ปลอดภัย (/usr/local/lib/steam-usb-launch ของ root)
#   และวางสำเนาลง USB เกมนี้ด้วย — เกมถัดไป: USB ที่มีเกม/สำเนาที่ "เหมือนต้นฉบับทุกไบต์" จะถูก trust เอง ไม่ถาม ไม่แจ้งเตือน
#   สร้างสำเนาลง USB เกมใหม่:  ~/.local/bin/steam-usb-launch.sh --provision   (หรือคัดลอกไฟล์ต้นฉบับไปไว้ที่รากของ USB เอง)
# รองรับ Game Mode (gamescope-session) บน CachyOS: ติดตั้ง/trust ได้ทั้ง Desktop Mode และ Game Mode (ลำดับเหมือนกัน: ปิด Steam ให้ดับสนิท -> เพิ่ม storage -> เปิดใหม่ -> รันเกม) แล้วต่อไปเสียบ USB ใน Game Mode เกมจะรันเอง
#   (รวมกรณีเปิดเครื่องเข้า Game Mode โดยเสียบ USB ค้างไว้ — มี service ตอนล็อกอินเสริมให้)
#   USB/SSD เกมถัดไป (สำเนาตรงต้นฉบับ): trust เอง และเพิ่ม storage เข้า Steam ให้เองทั้ง Desktop Mode และ Game Mode
#   (Game Mode: Steam จะรีสตาร์ท 1 ครั้ง หน้าจอ Game Mode เริ่มใหม่ แล้วเกมรันเอง; ถ้ามีเกมอื่นกำลังรันอยู่จะไม่ปิด Steam)
# รองรับสื่อภายนอก: USB flash, USB-SATA, M.2 to USB, SD card
# พัก (standby): ปิดเกมแล้วพักทันที (หรือเสียบค้างไม่ได้เล่น) -> sync + สั่ง SSD standby โดยไม่ unmount ดึงออกได้โดยไม่ต้อง eject;
#   เกมรันอีกครั้ง/มีการใช้งาน = ตื่นเอง   (ตัวติดตั้งลงโปรแกรมที่จำเป็นที่ขาดอยู่ เช่น hdparm udisks2 python lsof ให้ และวางตัวช่วย root + กฎ sudo เฉพาะตัวช่วยนี้)
#   ดิสก์ที่สั่งพัก/ปลุกคือดิสก์ที่เก็บเกมจริง (ตรวจจาก mount ของ library ตอนรัน ไม่ผูกชื่อ /dev/sdX และไม่ผูกช่อง USB)
#   ใช้: ./install-autorun.sh --yes   ติดตั้งโปรแกรมที่ขาดโดยไม่ถามซ้ำ
#   ถอดแบบเต็ม (eject) เมื่อต้องการ:  ~/.local/bin/steam-usb-launch.sh --eject
# ตรวจไฟล์กับ GitHub: ก่อนติดตั้งอะไรทั้งสิ้น ตัวติดตั้งจะดึง install-autorun.sh และ steam-usb-launch.sh จาก
#   https://github.com/Phanupong881/Run-Auto-Steam-games-from-external-storage (branch main) มาเทียบ sha256 กับไฟล์ที่รันอยู่
#   - ไม่ตรง = ยกเลิกทันที (ไฟล์ที่ติดตั้งจะกลายเป็นต้นฉบับของ root ที่ trust ทั้งระบบ จึงต้องแน่ใจว่าเป็นตัวเดียวกับบน GitHub)
#   - ต่อ GitHub ไม่ได้ = เตือน แล้วถามว่าจะไปต่อไหม (--yes = ไปต่อพร้อมคำเตือน)
#   - แก้ไฟล์เอง/ใช้ fork: push ขึ้น GitHub ก่อน หรือใช้ --skip-github-check (หรือ env GH_REPO=user/repo GH_REF=branch)
# ตรวจตอนรันเกม (steam-usb-launch.sh): ออนไลน์ = เทียบกับ GitHub ; ออฟไลน์ = ใช้ไฟล์ที่ตัวติดตั้งดาวน์โหลดเก็บไว้ในที่ปลอดภัย (reference.sh + reference-shortcuts.json)
#   และตรวจโครงสร้าง shortcuts.json เทียบกับ shortcuts.json จาก GitHub (ดู: steam-usb-launch.sh --check)
# ตรวจระบบ: ถ้าเป็น SteamOS จะรัน sudo steamos-readonly disable ก่อนติดตั้ง/ถอน และ steamos-readonly enable กลับเมื่อเสร็จงานที่ต้องเขียนระบบ
#   (เปิดกลับเฉพาะกรณีที่ตัวติดตั้งเป็นคนปลดเอง; ถ้าสคริปต์ล้มเหลว/ถูกขัดจังหวะ ก็เปิดกลับให้เสมอ)
# ต้องวาง steam-usb-launch.sh ไว้โฟลเดอร์เดียวกัน และรันด้วยผู้ใช้ปกติ (ไม่ใช่ root)
# ทุก path อิงจากผู้ใช้ Linux ที่รันสคริปต์ ($HOME) ไม่มีชื่อผู้ใช้ฝังในไฟล์

set -eu
[[ $EUID -ne 0 ]] || { echo "อย่ารันด้วย root/sudo — สคริปต์จะเรียก sudo เองเฉพาะส่วนที่จำเป็น"; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
SELF_PATH="$(readlink -f "$0" 2>/dev/null || echo "$HERE/$(basename "$0")")"   # ต้องหาก่อน cd (ถ้า $0 เป็น path แบบ ./ จะหาไม่เจอหลัง cd)
cd "$HOME"   # ไม่ให้โปรเซสที่ตัวติดตั้งสร้าง ค้าง cwd อยู่ในสื่อภายนอก (กัน eject ไม่ได้)
BIN="$HOME/.local/bin/steam-usb-launch.sh"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT="$UNIT_DIR/steam-usb-launch.service"
BOOT_UNIT="$UNIT_DIR/steam-usb-launch-boot.service"
RULE="/etc/udev/rules.d/99-steam-usb-launch.rules"
HELPER="/usr/local/libexec/steam-usb-power"            # ตัวช่วย root: standby/wake เฉพาะอุปกรณ์ภายนอก
SUDOERS="/etc/sudoers.d/steam-usb-launch"             # อนุญาตผู้ใช้นี้เรียกเฉพาะตัวช่วยนี้โดยไม่ถามรหัส
FS_MATCH="${FS_MATCH:-ext4|btrfs|xfs|f2fs}"   # ต้องสอดคล้องกับ ALLOWED_FS ในสคริปต์หลัก
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/steam-usb-launch"
LOGDIR_MAIN="${XDG_STATE_HOME:-$HOME/.local/state}/steam-usb-launch"
SAFE_DIR="/usr/local/lib/steam-usb-launch"            # ที่ปลอดภัย (ของ root): สำเนาต้นฉบับ + sha256 + รายการแพ็กเกจที่ตัวติดตั้งลงไว้
REF_SH="$SAFE_DIR/reference.sh"
REF_SUM="$SAFE_DIR/reference.sha256"
REF_JSON="$SAFE_DIR/reference-shortcuts.json"          # shortcuts.json ที่ดาวน์โหลดจาก GitHub ไว้เทียบโครงสร้างตอนออฟไลน์
PKG_MANIFEST="$SAFE_DIR/installed-pkgs"
PKG_PROTECTED=" sudo util-linux coreutils procps procps-ng systemd udev systemd-udev gawk python python3 "   # โปรแกรมพื้นฐาน/อาจใช้อย่างอื่น: ไม่ถอนแม้ตัวติดตั้งเป็นคนลง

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
pkg_installed() {   # $1=ชื่อแพ็กเกจ -> 0 ถ้าติดตั้งอยู่
  case "$PM" in
    pacman)     pacman -Qq "$1" >/dev/null 2>&1 ;;
    apt)        dpkg -s "$1" >/dev/null 2>&1 ;;
    dnf|zypper) rpm -q "$1" >/dev/null 2>&1 ;;
    *)          return 1 ;;
  esac
}
pkg_removable() {   # $1=ชื่อแพ็กเกจ -> 0 ถ้าไม่มีแพ็กเกจอื่นที่ติดตั้งอยู่ต้องใช้ตัวนี้ (ถอนแล้วไม่พังอะไร)
  case "$PM" in
    pacman)     [[ "$(LC_ALL=C pacman -Qi "$1" 2>/dev/null | sed -n 's/^Required By *: *//p')" == "None" ]] ;;
    apt)        [[ -z "$(LC_ALL=C apt-get -s remove "$1" 2>/dev/null | awk -v p="$1" '/^Remv/ && $2!=p {print $2}')" ]] ;;
    dnf|zypper) ! rpm -q --whatrequires "$1" >/dev/null 2>&1 ;;
    *)          return 1 ;;
  esac
}
record_pkgs() {   # จดแพ็กเกจที่ "ตัวติดตั้งเป็นคนลงเอง" ไว้ในที่ปลอดภัย เพื่อถอนตอน --remove (ไม่แตะแพ็กเกจที่มีอยู่ก่อน)
  local p
  sudo install -d -m 755 -o root -g root "$SAFE_DIR" || return 0
  for p in "$@"; do
    grep -qxF "$p" "$PKG_MANIFEST" 2>/dev/null || printf '%s\n' "$p" | sudo tee -a "$PKG_MANIFEST" >/dev/null
  done
  sudo chmod 644 "$PKG_MANIFEST" 2>/dev/null || true
  return 0
}
PLAN_RM=(); PLAN_KEEP=()
plan_pkgs() {   # คัดแพ็กเกจที่ถอนได้: ติดตั้งอยู่ + ไม่ใช่โปรแกรมพื้นฐาน + ไม่มีแพ็กเกจอื่นต้องใช้
  local p
  PLAN_RM=(); PLAN_KEEP=()
  [[ -r "$PKG_MANIFEST" && -n "$PM" ]] || return 0
  while read -r p; do
    [[ "$p" =~ ^[A-Za-z0-9._+-]+$ ]] || continue
    pkg_installed "$p" || continue
    if [[ "$PKG_PROTECTED" == *" $p "* ]]; then PLAN_KEEP+=("$p (โปรแกรมพื้นฐาน อาจใช้งานอย่างอื่น)")
    elif ! pkg_removable "$p"; then PLAN_KEEP+=("$p (ยังมีโปรแกรมอื่นต้องใช้)")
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
    esac && echo "ถอนโปรแกรมที่ไม่ได้ใช้แล้ว: $p" || echo "ถอน $p ไม่สำเร็จ — ถอนเองได้ภายหลัง"
  done
  for p in "${PLAN_KEEP[@]:-}"; do [[ -n "$p" ]] && echo "ไม่ถอน: $p"; done
  return 0
}
unregister_steam_inst() {   # ตัวถอน link compatdata / storage / shortcut + Proton mapping ใน Steam ย้ายไปอยู่ใน steam-usb-launch.sh แล้ว (--unregister-steam)
  if [[ -x "$BIN" ]] && grep -q -- '--unregister-steam' "$BIN" 2>/dev/null; then
    "$BIN" --unregister-steam || echo "ถอน storage/shortcut ใน Steam ไม่สำเร็จ — ลบเองที่ Steam > Settings > Storage และใน Library"
  elif [[ -s "$CONF_DIR/added_libraries" || -s "$CONF_DIR/created_shortcuts" || -s "$CONF_DIR/compat_links" ]]; then
    echo "สคริปต์ที่ติดตั้งไว้เป็นเวอร์ชันเก่า (ไม่มี --unregister-steam) — ข้ามการถอน storage/shortcut/link ใน Steam: ลบเองใน Steam"
  fi
  return 0
}

# ---------- ตรวจระบบ: SteamOS (root filesystem เป็น read-only ต้องปลดล็อกก่อนเขียน /usr /etc) ----------
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
OS_NAME="ไม่ทราบ"; IS_STEAMOS=0; STEAMOS_RO_DISABLED=0
detect_os() {
  local id="" idlike="" pretty="" sep=$'\x1f'
  if [[ -r "$OS_RELEASE_FILE" ]]; then
    IFS="$sep" read -r id idlike pretty < <( . "$OS_RELEASE_FILE" >/dev/null 2>&1; printf '%s\x1f%s\x1f%s\n' "${ID:-}" "${ID_LIKE:-}" "${PRETTY_NAME:-}" ) || true
  fi
  OS_NAME="${pretty:-${id:-ไม่ทราบ}}"
  IS_STEAMOS=0
  case " ${id,,} ${idlike,,} " in
    *" steamos "*)
      if command -v steamos-readonly >/dev/null 2>&1; then IS_STEAMOS=1
      else echo "เตือน: ระบบเป็น SteamOS แต่ไม่พบคำสั่ง steamos-readonly — ข้ามการปลดล็อก read-only"; fi ;;
  esac
  return 0
}
steamos_unlock() {   # SteamOS: sudo steamos-readonly disable ก่อนเขียนระบบ (ถ้าปลดอยู่แล้วก่อนหน้านี้ = ไม่ใช่ของเรา ไม่เปิดกลับให้)
  [[ $IS_STEAMOS -eq 1 && $STEAMOS_RO_DISABLED -eq 0 ]] || return 0
  local st
  st="$(sudo steamos-readonly status 2>/dev/null | head -n1 | tr -d '[:space:]')"
  if [[ "$st" == disabled ]]; then
    echo "SteamOS: read-only ถูกปลดไว้อยู่แล้ว — จะไม่เปิดกลับให้ (ไม่ใช่ตัวติดตั้งที่ปลด)"
    return 0
  fi
  echo "ตรวจพบ SteamOS ($OS_NAME) — รัน: sudo steamos-readonly disable"
  sudo steamos-readonly disable || { echo "ปลดล็อก read-only ไม่สำเร็จ — ยกเลิก (ตั้งรหัสผ่านผู้ใช้ด้วย passwd ก่อนถ้ายังไม่เคยตั้ง)"; exit 1; }
  STEAMOS_RO_DISABLED=1
  return 0
}
steamos_lock() {   # เปิด read-only กลับ (เรียกได้หลายครั้ง ทำงานเฉพาะเมื่อเราเป็นคนปลด)
  [[ $STEAMOS_RO_DISABLED -eq 1 ]] || return 0
  if sudo steamos-readonly enable; then
    STEAMOS_RO_DISABLED=0
    echo "SteamOS: เปิด read-only กลับแล้ว (steamos-readonly enable)"
  else
    echo "เตือน: เปิด read-only กลับไม่สำเร็จ — รันเอง: sudo steamos-readonly enable"
  fi
  return 0
}
trap steamos_lock EXIT                 # ไม่ว่าจะจบปกติ ล้มเหลว (exit 1) หรือถูกขัดจังหวะ ก็เปิดกลับให้
trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
detect_os

# ---------- ตรวจไฟล์เทียบกับ GitHub ----------
GH_REPO="${GH_REPO:-Phanupong881/Run-Auto-Steam-games-from-external-storage}"
GH_REF="${GH_REF:-main}"
gh_fetch() {   # $1=ชื่อไฟล์ใน repo  $2=ไฟล์ปลายทาง
  local url="https://raw.githubusercontent.com/$GH_REPO/$GH_REF/$1?nocache=$(date +%s)"
  if   command -v curl >/dev/null 2>&1; then curl -fsL --proto '=https' --tlsv1.2 --connect-timeout 10 --max-time 40 -o "$2" "$url"
  elif command -v wget >/dev/null 2>&1; then wget -q --https-only --timeout=15 -O "$2" "$url"
  else return 127; fi
}
github_verify() {   # 0 = ผ่าน/ผู้ใช้ยอมไปต่อ ; 1 = ไฟล์ไม่ตรงกับ GitHub
  local pair f src tmp want got ok=0 bad=0 unreach=0 ans
  local -a pairs=("install-autorun.sh|$SELF_PATH" "steam-usb-launch.sh|$HERE/steam-usb-launch.sh")
  if [[ $SKIP_GH -eq 1 ]]; then echo "ข้ามการตรวจไฟล์กับ GitHub (--skip-github-check)"; return 0; fi
  echo "ตรวจไฟล์เทียบกับ GitHub: $GH_REPO ($GH_REF)"
  tmp="$(mktemp)"
  for pair in "${pairs[@]}"; do
    f="${pair%%|*}"; src="${pair#*|}"
    if ! gh_fetch "$f" "$tmp" || [[ ! -s "$tmp" ]]; then
      echo "  ? $f: ดึงจาก GitHub ไม่ได้ (ไม่มีอินเทอร์เน็ต/ไม่มีไฟล์นี้ใน repo)"; unreach=$((unreach+1)); continue
    fi
    want="$(sha256sum < "$tmp" | awk '{print $1}')"; got="$(sha256sum < "$src" | awk '{print $1}')"
    if [[ "$want" == "$got" ]]; then
      echo "  ✓ $f ตรงกับ GitHub (sha256 ${got:0:16}…)"; ok=$((ok+1))
    else
      echo "  ✗ $f ไม่ตรงกับ GitHub  (เครื่องนี้ ${got:0:16}…  GitHub ${want:0:16}…)"; bad=$((bad+1))
    fi
  done
  rm -f "$tmp"
  if [[ $bad -gt 0 ]]; then
    echo "ไฟล์ไม่ตรงกับบน GitHub — อาจถูกแก้ไข ดาวน์โหลดไม่ครบ หรือเป็นคนละเวอร์ชัน จึงยกเลิกก่อนแตะระบบ"
    echo "ถ้าแก้เองและตั้งใจ: push ไฟล์ที่แก้ขึ้น GitHub ก่อน หรือรันด้วย --skip-github-check"
    return 1
  fi
  if [[ $unreach -gt 0 ]]; then
    echo "เตือน: ตรวจกับ GitHub ไม่ครบ ($unreach ไฟล์) — ยืนยันความถูกต้องของไฟล์ไม่ได้"
    if [[ $ASSUME_YES -eq 1 ]]; then echo "--yes: ไปต่อโดยไม่ได้ตรวจครบ"; return 0; fi
    read -rp "ดำเนินการต่อโดยไม่ได้ตรวจกับ GitHub? [y/N] " ans
    [[ "$ans" == [yY]* ]] || { echo "ยกเลิก"; return 1; }
    return 0
  fi
  echo "ผ่านการตรวจ: ไฟล์ตรงกับ GitHub ทุกไฟล์"
  return 0
}

if [[ "${1:-}" == "--remove" ]]; then
  have sudo || { echo "ไม่พบ sudo — ต้องใช้ sudo ลบไฟล์ระบบ ติดตั้ง/ตั้งค่า sudo ก่อน"; exit 1; }
  RUNTIME="${XDG_RUNTIME_DIR:-/tmp}"
  TARGETS=("$UNIT" "$BOOT_UNIT" "$BIN" "$RULE" "$HELPER" "$SUDOERS" "$SAFE_DIR" "$CONF_DIR" "$LOGDIR_MAIN" "$RUNTIME/steam-usb-launch.lock" "$RUNTIME/steam-usb-declined")
  plan_pkgs
  echo "จะลบทั้งหมดนี้ (รวมรายการ USB ที่ trust, รายการเกมใน games.conf, log และต้นฉบับในที่ปลอดภัย):"
  for t in "${TARGETS[@]}"; do [[ -e "$t" ]] && echo "  $t"; done
  [[ -s "$CONF_DIR/provisioned" ]] && echo "  สำเนา steam-usb-launch.sh ที่สร้างไว้บน USB (เฉพาะ USB ที่เสียบอยู่ตอนนี้)"
  [[ -s "$CONF_DIR/added_libraries" ]] && echo "  storage ของ USB ที่เพิ่มไว้ใน Steam (ถ้า Steam เปิดอยู่ใน Desktop Mode จะถูกปิดก่อนแก้)"
  [[ -s "$CONF_DIR/created_shortcuts" ]] && echo "  shortcut + Proton mapping ที่สคริปต์สร้างไว้ใน Steam Library (ถ้า Steam เปิดอยู่จะถูกปิดก่อนแก้)"
  [[ -s "$CONF_DIR/compat_links" ]] && echo "  symlink compatdata ของเกม non-Steam ใน Steam ที่สร้างไว้ (ลบเฉพาะ symlink ไม่แตะข้อมูลบน SSD)"
  [[ ${#PLAN_RM[@]} -eq 0 ]] || echo "  โปรแกรมที่ตัวติดตั้งลงไว้และไม่มีใครใช้แล้ว (จะถอน): ${PLAN_RM[*]}"
  [[ ${#PLAN_KEEP[@]} -eq 0 ]] || echo "  (ไม่ถอน: ${PLAN_KEEP[*]})"
  [[ $IS_STEAMOS -eq 0 ]] || echo "  ระบบ: SteamOS — จะปลด read-only (sudo steamos-readonly disable) ระหว่างลบไฟล์ระบบ แล้วเปิดกลับเมื่อเสร็จ"
  if [[ "${2:-}" != "--yes" ]]; then
    read -rp "ยืนยันลบทั้งหมด? [y/N] " ans
    [[ "$ans" == [yY]* ]] || { echo "ยกเลิก"; exit 1; }
  fi
  systemctl --user stop steam-usb-launch.service 2>/dev/null || true
  systemctl --user disable steam-usb-launch.service 2>/dev/null || true
  systemctl --user stop steam-usb-launch-boot.service 2>/dev/null || true
  systemctl --user disable steam-usb-launch-boot.service 2>/dev/null || true
  pkill -f 'steam-usb-launch.sh --watch' 2>/dev/null || true   # หยุด watcher ที่ค้างอยู่
  # ลบสำเนาสคริปต์ที่เคยวางบน USB (ต้องทำก่อนลบสคริปต์หลักและไฟล์ตั้งค่า เพราะใช้รายการที่จดไว้)
  if [[ -x "$BIN" ]] && grep -q -- '--unprovision' "$BIN" 2>/dev/null; then "$BIN" --unprovision || true; fi
  unregister_steam_inst
  rm -f "$UNIT" "$BOOT_UNIT" "$BIN" "$RUNTIME/steam-usb-launch.lock" "$RUNTIME/steam-usb-declined" "$RUNTIME"/steam-usb-watch-*.lock "$RUNTIME"/steam-usb-parked-*
  rm -rf "$CONF_DIR" "$LOGDIR_MAIN"
  steamos_unlock   # SteamOS: ปลด read-only ก่อนลบไฟล์ระบบ/ถอนแพ็กเกจ
  sudo chattr -i "$REF_SH" "$REF_SUM" "$REF_JSON" 2>/dev/null || true
  sudo rm -rf "$SAFE_DIR"
  sudo rm -f "$RULE" "$HELPER" "$SUDOERS"
  sudo rmdir "$(dirname "$HELPER")" 2>/dev/null || true   # ลบเฉพาะกรณีว่างเปล่า
  systemctl --user daemon-reload
  sudo udevadm control --reload
  remove_unused_pkgs
  steamos_lock     # เสร็จงานที่ต้องเขียนระบบแล้ว: เปิด read-only กลับ
  left=0
  for t in "${TARGETS[@]}"; do [[ -e "$t" ]] && { echo "ยังเหลือ: $t"; left=1; }; done
  if [[ $left -eq 0 ]]; then echo "ถอนการติดตั้งหมดแล้ว ไม่เหลือไฟล์ของระบบนี้"; fi
  echo
  echo "หมายเหตุ: ไม่ได้แตะต้องเกม/ไฟล์เกมบน USB (รวม shortcuts.json ที่อยู่บน USB), Steam เอง และไฟล์ต้นฉบับในโฟลเดอร์ที่คุณวางไว้"
  exit 0
fi

if pgrep -f gamescope-session >/dev/null 2>&1; then
  echo "ตอนนี้อยู่ใน Game Mode — ตัวติดตั้งทำงานเหมือน Desktop Mode: ถ้าต้องเพิ่ม storage ใหม่ Steam จะถูกปิดแล้ว session จะเริ่มใหม่ (หน้าจอ Game Mode รีสตาร์ท 1 ครั้ง) แล้วเกมจะรันเอง"
  echo "ถ้ารันตัวติดตั้งจากเทอร์มินัลที่เปิดอยู่ใน Game Mode เอง เทอร์มินัลนั้นจะถูกปิดไปพร้อม Steam — แนะนำรันผ่าน SSH หรือใน Desktop Mode"
  if [[ $ASSUME_YES -ne 1 ]]; then
    read -rp "ดำเนินการต่อใน Game Mode? [y/N] " ans
    [[ "$ans" == [yY]* ]] || { echo "ยกเลิก"; exit 1; }
  fi
fi
[[ -f "$HERE/steam-usb-launch.sh" ]] || { echo "ไม่พบ steam-usb-launch.sh ข้าง ๆ ไฟล์นี้"; exit 1; }
bash -n "$HERE/steam-usb-launch.sh" || { echo "สคริปต์หลักมี syntax error"; exit 1; }
[[ -t 0 ]] || { echo "ต้องรันในเทอร์มินัล (ต้องถามยืนยัน USB)"; exit 1; }

github_verify || exit 1   # ตรวจไฟล์กับ GitHub ก่อนแตะระบบใด ๆ

echo "ผู้ใช้: $(id -un)  (home: $HOME)"
echo "ระบบ: $OS_NAME$([[ $IS_STEAMOS -eq 1 ]] && echo '  [SteamOS: จะปลด read-only ระหว่างติดตั้ง แล้วเปิดกลับเมื่อเสร็จ]')"

# 0) ติดตั้งโปรแกรมที่จำเป็น (เฉพาะที่ยังไม่มี) — sudo, hdparm สำหรับสั่ง SSD standby, udisks2 สำหรับ mount/unmount,
#    python สำหรับเพิ่ม library ใน Steam, lsof ไว้บอกว่าโปรแกรมไหนถือสื่ออยู่, util-linux/procps/udev สำหรับคำสั่งพื้นฐาน
have sudo || { echo "ไม่พบ sudo — ติดตั้งก่อนด้วยสิทธิ์ root (Arch/CachyOS: su -c 'pacman -S sudo' แล้วเพิ่มผู้ใช้ในกลุ่ม wheel) จากนั้นรันตัวติดตั้งใหม่"; exit 1; }
steamos_unlock   # SteamOS: sudo steamos-readonly disable ก่อนติดตั้งแพ็กเกจ/เขียนไฟล์ระบบ (เปิดกลับหลังขั้น 3b)
pkg_name() {   # $1=คำสั่งที่ขาด -> ชื่อแพ็กเกจของตัวจัดการแพ็กเกจที่ใช้อยู่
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
  echo "โปรแกรมที่จำเป็นครบแล้ว"
elif [[ -z "$PM" ]]; then
  echo "เตือน: ไม่รู้จักตัวจัดการแพ็กเกจของระบบนี้ — ติดตั้งเองให้ครบ: ${MISSING_CMDS[*]}"
else
  echo "ขาดโปรแกรม: ${MISSING_CMDS[*]}  ->  แพ็กเกจที่จะติดตั้ง ($PM): ${MISSING_PKGS[*]}"
  PRE_INSTALLED=(); for p in "${MISSING_PKGS[@]}"; do if pkg_installed "$p"; then PRE_INSTALLED+=("$p"); fi; done   # มีอยู่ก่อนแล้ว = ไม่ใช่ของเรา ไม่ถอนตอน --remove
  if [[ $ASSUME_YES -eq 1 ]]; then ans=y; else read -rp "ติดตั้งด้วย sudo ตอนนี้? [Y/n] " ans; fi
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
    if [[ $inst_rc -ne 0 && "$PM" == pacman && $IS_STEAMOS -eq 1 ]]; then   # SteamOS: keyring ของ pacman มักยังไม่ได้เตรียม
      echo "SteamOS: เตรียม keyring ของ pacman แล้วลองติดตั้งอีกครั้ง"
      { sudo pacman-key --init && sudo pacman-key --populate archlinux holo && install_pkgs; } && inst_rc=0
    fi
    [[ $inst_rc -eq 0 ]] || echo "เตือน: ติดตั้งแพ็กเกจไม่สำเร็จ (Arch/CachyOS ลอง: sudo pacman -Syu แล้วรันตัวติดตั้งใหม่; SteamOS ตัวติดตั้งปลด read-only ให้แล้ว — ตรวจอินเทอร์เน็ตแล้วรันใหม่)"
    # จดแพ็กเกจที่ตัวติดตั้งลงเอง (เฉพาะที่เพิ่งติดตั้งสำเร็จ) ไว้ในที่ปลอดภัย — ตอน --remove จะถอนเฉพาะตัวพวกนี้ที่ไม่มีใครใช้แล้ว
    NEW_PKGS=()
    for p in "${MISSING_PKGS[@]}"; do
      pkg_installed "$p" || continue
      [[ " ${PRE_INSTALLED[*]:-} " == *" $p "* ]] || NEW_PKGS+=("$p")
    done
    [[ ${#NEW_PKGS[@]} -eq 0 ]] || record_pkgs "${NEW_PKGS[@]}"
    for c in "${MISSING_CMDS[@]}"; do have "$c" || echo "ยังไม่มี: $c"; done
  else
    echo "ข้ามการติดตั้งแพ็กเกจ — ฟีเจอร์ที่ต้องใช้โปรแกรมเหล่านั้นอาจไม่ทำงาน (เช่นไม่มี hdparm = พักแบบ sync อย่างเดียว)"
  fi
fi
for c in python3 udisksctl lsblk; do have "$c" || { echo "จำเป็นต้องมี $c — ติดตั้งแล้วรันใหม่"; exit 1; }; done
echo
echo "จะตรวจก่อนติดตั้งว่าพบเกม Steam หรือโฟลเดอร์ compatdata/<ตัวเลข> บน USB ที่เสียบอยู่"

# ตรวจก่อนติดตั้งอะไรทั้งสิ้น (ยังไม่เรียก sudo, ยังไม่เขียน trust)
CONF_DIR_PRE="${XDG_CONFIG_HOME:-$HOME/.config}/steam-usb-launch"
conf_existed=0; [[ -e "$CONF_DIR_PRE" ]] && conf_existed=1
PF_OUT="$(mktemp)"
if ! PREFLIGHT_OUT="$PF_OUT" bash "$HERE/steam-usb-launch.sh" --preflight; then
  rm -f "$PF_OUT"
  [[ $conf_existed -eq 1 ]] || rm -rf "$CONF_DIR_PRE"
  echo
  echo "ยกเลิกการติดตั้ง: ไม่ได้ติดตั้งสคริปต์และไม่ได้ trust อะไรเลย (แพ็กเกจที่ลงไว้ในขั้นต้นยังอยู่ — ถอนทิ้งได้ด้วย: $0 --remove)"
  exit 1
fi
IFS=$'\t' read -r PF_UUID PF_APPID PF_TITLE < "$PF_OUT" || true
rm -f "$PF_OUT"
[[ -n "${PF_UUID:-}" && -n "${PF_APPID:-}" ]] || { echo "ผลตรวจไม่สมบูรณ์ ยกเลิกการติดตั้ง"; exit 1; }
echo "ผ่านการตรวจ: '$PF_TITLE' ID $PF_APPID  UUID $PF_UUID"
echo

# 1) ติดตั้งสคริปต์ (เฉพาะเจ้าของแก้ไขได้)
mkdir -p "$HOME/.local/bin" "$UNIT_DIR"
# (ตัวสคริปต์จริงที่ service/udev รันคือต้นฉบับของ root ในที่ปลอดภัย — ขั้น 1b ด้านล่าง; $BIN จะเป็น symlink ไปที่นั้น)

# 1b) เก็บสำเนาต้นฉบับ + sha256 ไว้ในที่ปลอดภัย (ของ root, คนอื่นแก้ไม่ได้, ล็อกด้วย chattr +i ถ้า filesystem รองรับ)
#     ใช้เทียบกับสำเนาบน USB เกมถัดไป: เหมือนต้นฉบับทุกไบต์ => trust เองและเล่นได้ทันที
sum_tmp="$(mktemp)"
sudo install -d -m 755 -o root -g root "$SAFE_DIR"
sudo chattr -i "$REF_SH" "$REF_SUM" "$REF_JSON" 2>/dev/null || true
sudo install -m 755 -o root -g root "$HERE/steam-usb-launch.sh" "$REF_SH"
REF_HASH="$(sha256sum "$REF_SH" | awk '{print $1}')"
printf '%s\n' "$REF_HASH" > "$sum_tmp"
sudo install -m 644 -o root -g root "$sum_tmp" "$REF_SUM"
rm -f "$sum_tmp"
# reference ของโครงสร้าง shortcuts.json: ดาวน์โหลดจาก GitHub (ไม่ใช้ไฟล์ในเครื่องที่ผู้ใช้อาจแก้/ใส่ค่าไว้) ; ต่อไม่ได้ = ใช้ shortcuts.json ข้างตัวติดตั้งถ้าโครงสร้างถูก
json_tmp="$(mktemp)"; json_src=""
if [[ $SKIP_GH -eq 0 ]] && gh_fetch shortcuts.json "$json_tmp" && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and isinstance(d.get("shortcuts"),dict) else 1)' "$json_tmp" 2>/dev/null; then
  json_src="GitHub"
elif [[ -f "$HERE/shortcuts.json" ]] && cp -f "$HERE/shortcuts.json" "$json_tmp" && python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and isinstance(d.get("shortcuts"),dict) else 1)' "$json_tmp" 2>/dev/null; then
  json_src="ไฟล์ในเครื่อง ($HERE/shortcuts.json)"
fi
if [[ -n "$json_src" ]]; then
  sudo install -m 644 -o root -g root "$json_tmp" "$REF_JSON" && echo "เก็บ reference โครงสร้าง shortcuts.json แล้ว (จาก $json_src): $REF_JSON"
else
  sudo rm -f "$REF_JSON"; echo "เตือน: ไม่มี shortcuts.json อ้างอิงให้เก็บ (ไม่มีอินเทอร์เน็ต/ไม่มีไฟล์) — ตอนออฟไลน์จะเทียบกับโครงสร้างมาตรฐานในสคริปต์แทน"
fi
rm -f "$json_tmp"
sudo chattr +i "$REF_SH" "$REF_SUM" 2>/dev/null || true
[[ -f "$REF_JSON" ]] && { sudo chattr +i "$REF_JSON" 2>/dev/null || true; }
# $BIN = symlink ไปต้นฉบับของ root (chattr +i): ผู้ใช้/มัลแวร์ระดับผู้ใช้แก้ไฟล์ที่ service รันไม่ได้ (ถ้าจะแก้สคริปต์ ให้แก้ต้นฉบับของคุณแล้วรันตัวติดตั้งใหม่)
rm -f "$BIN"; ln -s "$REF_SH" "$BIN"
[[ "$(sha256sum "$BIN" | awk '{print $1}')" == "$REF_HASH" ]] || { echo "ผิดพลาด: สคริปต์ที่ติดตั้งไม่ตรงกับต้นฉบับที่เก็บ — ยกเลิก"; exit 1; }
echo "เก็บต้นฉบับในที่ปลอดภัยแล้ว: $SAFE_DIR (sha256 $REF_HASH)"

# 2) systemd user service (%h = home ของผู้ใช้ที่รัน service)
cat > "$UNIT" <<'EOF'
[Unit]
Description=Launch Steam/compatdata game from trusted USB drive

[Service]
Type=oneshot
# ไม่รอ sleep ตายตัว: สคริปต์ mount เองทันทีและลองซ้ำถ้า automounter ของเดสก์ท็อป mount พร้อมกัน
ExecStart=%h/.local/bin/steam-usb-launch.sh
# Game Mode: อาจต้องรอ Steam เปิดเสร็จ (สูงสุด ~3 นาที) และรอ Steam รีสตาร์ทตอนเพิ่ม storage ของ USB ใหม่
TimeoutStartSec=420
# ไม่ฆ่า Steam/เกมที่ถูกสั่งรัน เมื่อสคริปต์จบ
KillMode=process
EOF
chmod 644 "$UNIT"

# service ตอนล็อกอิน: เปิดเครื่องเข้า Game Mode โดยเสียบ USB ค้างไว้ (ไม่มี udev event ให้จับ) — Desktop Mode จบเงียบ ๆ ไม่ทำอะไร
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
systemctl --user enable steam-usb-launch-boot.service >/dev/null 2>&1 || echo "เตือน: เปิดใช้ service ตอนล็อกอินไม่สำเร็จ (autorun ตอนบูตใน Game Mode จะไม่ทำงาน แต่เสียบ USB ทีหลังยังทำงาน)"

# 3) udev rule (ไฟล์เป็นของ root): เฉพาะอุปกรณ์ภายนอกที่มี filesystem ในรายการอนุญาต
#    บรรทัด 1 = ต่อผ่าน USB (แฟลชไดรฟ์ / USB-SATA / M.2 to USB / เครื่องอ่านการ์ด USB)
#    บรรทัด 2 = SD card ในช่องอ่านการ์ดของเครื่อง (mmc ชนิด SD; eMMC ภายในไม่ผ่าน)
tmp="$(mktemp)"
cat > "$tmp" <<EOF
ACTION=="add", SUBSYSTEM=="block", SUBSYSTEMS=="usb", ENV{ID_FS_USAGE}=="filesystem", ENV{ID_FS_TYPE}=="$FS_MATCH", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}="steam-usb-launch.service"
ACTION=="add", SUBSYSTEM=="block", SUBSYSTEMS=="mmc", ATTRS{type}=="SD", ENV{ID_FS_USAGE}=="filesystem", ENV{ID_FS_TYPE}=="$FS_MATCH", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}="steam-usb-launch.service"
EOF
sudo install -m 644 -o root -g root "$tmp" "$RULE"
rm -f "$tmp"
sudo udevadm control --reload

# 3b) ตัวช่วย standby/wake (ทำงานเป็น root) + กฎ sudo เฉพาะตัวช่วยนี้
#     ตัวช่วยตรวจเองว่าเป็นดิสก์ภายนอก (USB/SD) ทั้งก้อน ไม่แตะดิสก์ที่มี / /boot swap และรับแค่คำสั่ง standby|wake
#     standby ใช้ hdparm -y (ATA STANDBY IMMEDIATE ผ่าน USB-SATA) ซึ่งอุปกรณ์ตื่นเองเมื่อมี I/O ไม่ส่ง STOP UNIT แบบ SCSI
#     เพราะบางอุปกรณ์ไม่ตื่นเองและทำให้เกมอ่านไฟล์ไม่ได้
tmp="$(mktemp)"
cat > "$tmp" <<'HELPER_EOF'
#!/bin/bash
# steam-usb-power: ติดตั้งโดย install-autorun.sh (เจ้าของ root) — เรียกผ่าน sudo -n จาก steam-usb-launch.sh
#   steam-usb-power standby /dev/DISK   sync + flush แล้วสั่งอุปกรณ์ standby (ยัง mount อยู่)
#   steam-usb-power wake    /dev/DISK   อ่านจริง 1 block เพื่อปลุกอุปกรณ์
set -u
PATH=/usr/sbin:/usr/bin:/sbin:/bin
act="${1:-}"; dev="${2:-}"
[[ "$act" == standby || "$act" == wake ]] || { echo "usage: $0 standby|wake /dev/DISK" >&2; exit 2; }
[[ "$dev" =~ ^/dev/(sd[a-z]{1,2}|mmcblk[0-9]{1,2}|nvme[0-9]{1,2}n[0-9]{1,2})$ ]] || { echo "ไม่ใช่ดิสก์ทั้งก้อนที่รองรับ" >&2; exit 2; }
[[ -b "$dev" && "$(readlink -f "$dev")" == "$dev" ]] || exit 2
name="${dev##*/}"
props="$(udevadm info -q property -n "$dev" 2>/dev/null)" || exit 2
ext=0
grep -qx 'ID_BUS=usb' <<<"$props" && ext=1
grep -Eq '^(DEVPATH|ID_PATH)=.*(/usb[0-9]+/|-usb-)' <<<"$props" && ext=1
if grep -Eq '^DEVPATH=.*/mmc_host/' <<<"$props" && [[ "$(cat "/sys/block/$name/device/type" 2>/dev/null)" == "SD" ]]; then ext=1; fi
[[ $ext -eq 1 ]] || { echo "ไม่ใช่อุปกรณ์ภายนอก" >&2; exit 3; }
# ห้ามแตะดิสก์ที่เป็นระบบ (/, /boot*, swap)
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
# steam-usb-launch: ให้ผู้ใช้ $(id -un) สั่ง standby/wake ดิสก์ภายนอกผ่านตัวช่วยตัวเดียว (ตัวช่วยตรวจอุปกรณ์เองอีกชั้น)
$(id -un) ALL=(root) NOPASSWD: $HELPER standby /dev/*, $HELPER wake /dev/*
SUDOERS_EOF
if sudo visudo -cf "$tmp" >/dev/null 2>&1; then
  sudo install -m 440 -o root -g root "$tmp" "$SUDOERS"
else
  echo "เตือน: สร้างกฎ sudo ไม่สำเร็จ (visudo ไม่ผ่าน) — พักอัตโนมัติจะ sync อย่างเดียว ไม่สั่ง standby"
fi
rm -f "$tmp"
have hdparm || echo "เตือน: ยังไม่มี hdparm — พักแบบ sync อย่างเดียว (ติดตั้ง hdparm แล้วรันตัวติดตั้งใหม่เพื่อให้สั่ง SSD standby ได้)"

# งานที่ต้องเขียนระบบเสร็จแล้ว (ขั้น 4-6 เขียนแค่ใน $HOME/USB): SteamOS เปิด read-only กลับก่อน
# (ทำตรงนี้ ไม่รอท้ายสุด เพราะ Game Mode อาจรีสตาร์ท Steam/เทอร์มินัลระหว่างขั้น 6)
steamos_lock

echo
echo "ติดตั้งเสร็จ  sha256 ของสคริปต์: $(sha256sum "$BIN" | cut -d' ' -f1)"
echo

# 4) โหมดเลือกเกมอัตโนมัติ: เลือกจาก Label=ID หรือ compatdata/<ตัวเลข> บน USB อัตโนมัติ
"$BIN" --default auto >/dev/null

# 5) วางสำเนาต้นฉบับ (คัดจากที่ปลอดภัย) ลง USB เกมนี้ก่อน — ไว้ให้ตรวจเหมือนต้นฉบับ; เกมถัดไปทำแบบเดียวกันด้วย: $BIN --provision
echo "== วางสำเนา steam-usb-launch.sh ลง USB เกมนี้ =="
"$BIN" --provision "$PF_UUID" --yes || echo "เตือน: วางสำเนาลง USB ไม่สำเร็จ — ลองใหม่: $BIN --provision"
echo

# 6) trust USB ที่ผ่านการตรวจ + เพิ่ม storage ของ USB ใน Steam (ถ้ายังไม่มี) + รันเกมทันที ไม่ต้องถอด/เสียบใหม่
echo "== trust USB, เพิ่ม storage ใน Steam และรันเกมทันที =="
echo "(ถ้าต้องเพิ่ม storage ใหม่ Steam จะถูกปิดจนดับสนิทแล้วเปิดใหม่ รอให้โหลด storage ใหม่เสร็จ แล้วจึงรันเกม)"
if STEAM_USB_PREAPPROVED="$PF_UUID" "$BIN" --setup; then
  echo "เรียบร้อย"
else
  echo "ติดตั้งสำเร็จแต่รันเกมไม่สำเร็จ — ลองใหม่: $BIN --setup   หรือดูสาเหตุ: $BIN --diag   และ: $BIN --log"
fi
echo
echo "Game Mode (CachyOS): สลับไป Game Mode แล้วเสียบ USB (หรือเปิดเครื่องโดยเสียบค้างไว้) เกมจะรันเอง — Game Mode ไม่ถาม trust (USB เกมถัดไปที่ผ่านการตรวจจะ trust เอง)"
echo "ถอด USB ขณะเล่น = เกมจะถูกปิดอัตโนมัติ (ทั้ง Desktop Mode และ Game Mode; Steam ยังเปิดอยู่)"
echo "พักอัตโนมัติ: ปิดเกมแล้วพักทันที (หน่วง 3 วินาทีให้เซฟเสร็จ; หรือเสียบค้างไม่ได้เล่น) -> sync + สั่ง SSD standby โดยไม่ unmount ดึงออกได้โดยไม่ต้อง eject; เปิดเกมอีกครั้ง/มีการใช้งาน = ตื่นเอง (ดิสก์ที่เก็บเกมจริง ตรวจอัตโนมัติ ไม่ผูกชื่อ/ช่อง USB)"
echo "ค่าพักอัตโนมัติตอนนี้: $("$BIN" --status 2>/dev/null | head -n1)"
echo "ดูสถานะ: $BIN --status    พัก/ปลุกทันที: $BIN --park / --wake    ปรับเวลา: $BIN --autopark off|<วินาที>"
echo "ถอดแบบเต็ม (ปิดเกม + sync + unmount + ปิดไฟอุปกรณ์) เมื่อต้องการ:  $BIN --eject"
echo "ต่อไปนี้ แค่เสียบ USB ที่ trust แล้วเกมจะรันเอง   ดู log: journalctl --user -u steam-usb-launch.service -f"
echo "เกม Steam: เพิ่ม storage ของ USB/SSD ใน Steam ให้เอง แล้วรันด้วย APPID (เหมือนเดิม)"
echo "เกม non-Steam (compatdata/<ID>): สร้าง symlink  ~/.local/share/Steam/steamapps/compatdata/<ID>  ->  compatdata/<ID> บน SSD ให้เอง"
echo "  ถอด SSD/eject = ลบ symlink (ลบเฉพาะ symlink ที่สคริปต์สร้าง) ; เสียบใหม่ = สร้างใหม่ ; ดู/จัดการ: $BIN --links | --link | --unlink"
echo "  สร้าง shortcut + ตั้ง Proton ใน Steam Library ให้เอง (appid = เลขโฟลเดอร์ compatdata) ; แก้ Target (.exe): $BIN --target <ID> \"path\" / $BIN --start-in <ID> \"path\"  หรือแก้ไฟล์ shortcuts.json บน USB/SSD (ข้างสำเนา steam-usb-launch.sh)  (ดู: $BIN --shortcuts)"
echo "ตัวเลือกเสริม (ไม่บังคับ): kdialog หรือ zenity = หน้าต่างถามอนุมัติ USB ใหม่บน Desktop, libnotify = แจ้งเตือนบน Desktop"
echo "USB ตัวอื่นที่ต้องการ trust:  $BIN --trust  (ดูรายการ)  แล้ว  $BIN --trust <UUID|LABEL>"
echo "ถอนการติดตั้งทั้งหมด (รวมถอนโปรแกรมที่ตัวติดตั้งลงไว้และไม่ได้ใช้แล้ว):  $0 --remove"
