# Run Auto Steam Games from External Storage

Plug in an external USB drive / SSD / SD card that holds your games and the game launches automatically on Linux — in **Desktop Mode** and in **Game Mode** (gamescope-session on CachyOS, SteamOS).

It supports both:

- **Regular Steam games** (`steamapps/appmanifest_<APPID>.acf`) — the storage is added to Steam as a library and the game is launched with `steam://rungameid/<APPID>`.
- **Non-Steam games** (a Windows `.exe` run through Proton, with a prefix at `compatdata/<number>`) — a symlink to the prefix is created, a shortcut + Proton mapping is created in your Steam Library, and the game is launched automatically.

Unplug the drive and the game is closed and the links are removed. Plug it in again and everything is recreated.

---

## Features

- **Plug in and play** — a trusted drive launches its game with no prompt.
- **Steam + non-Steam games** on the same drive, detected automatically.
- **Library registration** — adds the drive's storage to Steam for you (Steam is restarted once when a new storage must be added; it is never closed while another game is running).
- **Shortcut creation for non-Steam games** — detects the game's `.exe` in the Wine prefix, creates the shortcut and sets Proton. The Target is editable in `shortcuts.json`.
- **Game Mode support** — works from boot too (a login-time service handles a drive left plugged in during boot).
- **Auto standby** — after the game is closed (or when plugged in but not played) the drive is synced and put into standby *without unmounting*, so it can be pulled out without ejecting. It wakes by itself when a game runs or the disk is used.
- **Full eject** when you want it (`--eject`): close the game, sync, unmount and power off.
- **Security first** — see [Security model](#security-model).
- **Works for any Linux user name** — nothing is hard-coded (no `deck` user); every path comes from `$HOME` / `id -un`.

Supported media: USB flash drives, USB-SATA, M.2-to-USB enclosures, SD cards.
Accepted filesystems: `ext4`, `btrfs`, `xfs`, `f2fs` (changeable with the `ALLOWED_FS` environment variable).

---

## Requirements

- Linux with Steam installed and **logged in at least once** (so `libraryfolders.vdf` exists).
- A normal user with `sudo` (do **not** run the installer as root).
- Packages — the installer offers to install any that are missing, using `pacman`, `apt`, `dnf` or `zypper`:
  `sudo`, `hdparm`, `udisks2`, `python3`, `lsof`, plus `util-linux`, `procps`, `udev`, `coreutils`, `gawk`.
- Optional: `kdialog` or `zenity` (a dialog asking to approve a new USB on the desktop), `libnotify` (desktop notifications).
- **SteamOS**: the installer runs `sudo steamos-readonly disable` before writing system files and re-enables it when finished (also on failure or interruption). It only re-enables read-only if it was the one that disabled it. Set a user password with `passwd` first if you never have.

---

## Install

1. Put `install-autorun.sh` and `steam-usb-launch.sh` in the **same folder**.
2. **Plug in your game drive.**
3. Run the installer from a terminal:

```bash
chmod +x install-autorun.sh steam-usb-launch.sh
./install-autorun.sh
```

Add `--yes` to install missing packages without asking again.

The installer:

1. Verifies both files against this GitHub repository (see [GitHub integrity check](#github-integrity-check)).
2. Installs missing programs.
3. Checks that the plugged-in drive really contains a Steam game or a `compatdata/<number>` folder, **before** installing anything.
4. Stores a root-owned reference copy of the script (with its sha256) in `/usr/local/lib/steam-usb-launch`.
5. Installs the systemd user services, the udev rule and the root standby/wake helper with a sudo rule limited to that helper.
6. Places a copy of the script on the game drive.
7. Trusts the drive (after you confirm), adds its storage to Steam if needed, and launches the game immediately.

> **Game Mode:** the installer works in Game Mode too, but if a new storage must be added, Steam is closed and the Game Mode screen restarts once. If you run the installer from a terminal that lives inside Game Mode, that terminal closes together with Steam — run it over SSH or from Desktop Mode instead.

After installation, **just plug in a trusted drive and the game launches.** View the log with:

```bash
journalctl --user -u steam-usb-launch.service -f
# or
~/.local/bin/steam-usb-launch.sh --log
```

### Next game drives

Copy the script onto each new game drive so it is trusted automatically:

```bash
~/.local/bin/steam-usb-launch.sh --provision
```

(or copy the original `steam-usb-launch.sh` to the root of the drive yourself). A drive whose game and script copy are **byte-for-byte identical to the original** is trusted automatically, with no prompt. Any other drive asks for your approval first.

---

## Non-Steam games

For a non-Steam game, the Wine/Proton prefix lives on the drive at `.../compatdata/<ID>`, where `<ID>` is a number such as `2396002357`. The script:

1. Creates the symlink `~/.local/share/Steam/steamapps/compatdata/<ID>` → the `compatdata/<ID>` folder on the drive. It is removed when the drive is unplugged or ejected. Only symlinks created by the script are removed; data on the drive is never touched.
2. Detects the game's `.exe` inside the prefix and records it in `shortcuts.json`.
3. Creates the shortcut in your Steam Library (appid = the compatdata number) and sets Proton.
4. Launches it with `steam://rungameid/<64-bit game id>`, computed as `(ID << 32) | 0x02000000`.

Only IDs `>= 2147483648` (the `SHORTCUT_MIN_ID` environment variable) are treated as non-Steam shortcuts; prefixes of regular Steam games are not touched. If a shortcut for that ID already exists in Steam, its existing Exe is used and not overwritten.

### How the `.exe` is detected

The script searches `pfx/drive_c` up to **4 levels deep** — the game does **not** have to be in `Program Files`. It skips `windows/`, `users/`, `programdata/`, `common files/`, `internet explorer/`, `microsoft*` and `windowsapps/`, and files such as `unins*`, `setup*`, `vc_redist*`, `dxsetup*`, `dotnet*`, `*crash*`, `*updater*`, `*helper*`, `*redist*`, `*installer*`, `*webview*`, `*cef*`.

If several candidates remain, it prefers a file named `*launcher*.exe`, then one named like its parent folder, then the first alphabetically. If it picks the wrong one — or finds none — set the Target yourself.

### `shortcuts.json`

The file lives **on the drive**, next to the copy of `steam-usb-launch.sh`, so it travels with that drive.

```json
{
  "_comment": "...",
  "shortcuts": {
    "2396002357": {
      "Name": "My Game",
      "Target": "Program Files/MyGame/MyGame.exe",
      "Start in": "Program Files/MyGame",
      "Launch options": "",
      "Proton": "",
      "Disabled": false
    }
  }
}
```

| Field | Meaning |
|---|---|
| key | The `compatdata/<ID>` folder number. |
| `Name` | Name shown in the Library. Used at first creation only; renaming in Steam later is not overwritten. |
| `Target` | Full path of the `.exe`, or a short path relative to `drive_c` (Windows-style `C:/...` is accepted too). Must be an `.exe` inside this ID's prefix. `~` and `$HOME` work; a path from another user/machine in the form `.../steamapps/compatdata/<ID>/...` is converted automatically. |
| `Start in` | Starting folder. Must match the `.exe`'s folder. Empty = the `.exe`'s folder. |
| `Launch options` | Empty = leave whatever is set in Steam. Only safe forms are allowed (`VAR=value`, `gamemoderun`, `mangohud`, `gamescope`, a single `%command%`, max 300 characters). |
| `Proton` | Empty = `proton_experimental`. Examples: `proton_9`, `GE-Proton9-20`. Used at creation; does not overwrite a choice you made in Steam. |
| `Disabled` | `true` = do not create/update the shortcut for this ID. |

After editing, plug the SSD in again (or run `steam-usb-launch.sh` while it is plugged in). Steam restarts once to apply the change.

Useful commands:

```bash
steam-usb-launch.sh --shortcuts                  # show the file + full paths with your home directory (copy-ready)
steam-usb-launch.sh --target <ID> "path"         # set the Target (full path or relative to drive_c)
steam-usb-launch.sh --start-in <ID> "path"       # set Start in
steam-usb-launch.sh --edit-shortcuts [ID]        # open the file in an editor
steam-usb-launch.sh --approve-shortcuts          # optional approval mode (config: shortcutsapproval=on)
```

If a game's `.exe` lives outside the prefix (for example elsewhere on the SSD), the Target is refused unless you enable `sctargetmedia=on` in the config.

---

## Commands

All commands are run as `~/.local/bin/steam-usb-launch.sh <command>`.

**Launching**

| Command | What it does |
|---|---|
| `[name\|ID]` | Launch a game (default comes from `games.conf`, initially `auto`). |
| `--setup` | Trust the plugged-in USB (asks first), add its library to Steam and launch now. |
| `--verify [name\|ID]` | Launch in verify mode (Steam games only). |
| `--list`, `--add NAME ID`, `--default auto\|NAME\|ID` | Manage the optional game list / default game. |
| `--link`, `--links`, `--unlink [UUID]` | Create / list / remove the non-Steam compatdata symlinks. |

**Power and ejecting**

| Command | What it does |
|---|---|
| `--park` / `--wake` | Standby (sync + standby, stays mounted) / wake immediately. |
| `--eject [--force]` | Full eject: close the game, sync, unmount, power off the device. |
| `--autopark on\|off\|SECONDS` | Auto-standby delay after the game closes (default 3 seconds; `off` disables). |
| `--status` | Show trusted media, their state and settings. |

**Trust and security**

| Command | What it does |
|---|---|
| `--trust` | List plugged-in USBs. |
| `--trust UUID\|LABEL` | Trust a USB after confirmation. |
| `--untrust UUID`, `--trusted` | Remove / list trusted drives. |
| `--rebind UUID` | Clear the stored hardware-serial binding of a trusted drive. |
| `--autotrust on\|off` | Automatic trust for drives holding an identical script copy. |
| `--strict on\|off` | Require an identical script copy on every plug-in. |
| `--provision` / `--unprovision` | Place / remove the script copy on game drives. |
| `--check` | Verify the script against GitHub (online) or the downloaded copy (offline) and check the `shortcuts.json` structure. |
| `--github-check block\|warn\|off` | What to do when the script does not match GitHub (default `block`). |

**Diagnostics**

| Command | What it does |
|---|---|
| `--diag` | Explain what is (not) detected and why. |
| `--scan` | Show games/compatdata found on allowed drives. |
| `--log` | Show the log file. |

**Internal / used by the installer:** `--preflight`, `--watch`, `--boot`, `--unregister-steam`, `--unshortcut-offline`.

---

## Security model

A script that mounts drives and talks to Steam as your user deserves caution, so it is deliberately strict:

- **Trust is bound to the UUID** (a Label can be faked). An unknown USB is never mounted, scanned or run. Hardware serials are recorded too, so a cloned disk with the same UUID is refused (use `--rebind` if you changed the disk yourself).
- **Only external devices** with an allowed filesystem are considered: USB (`BUS=usb`) or SD cards. Mounts use `nosuid,nodev`; drives mounted read-only are skipped.
- **Root-owned reference copy** — the script that the service and udev rule actually run is a symlink to a root-owned, `chattr +i`-protected copy in `/usr/local/lib/steam-usb-launch`. User-level malware cannot modify it. To change the script, edit your own copy and run the installer again.
- **Standby helper** — a tiny root helper that only accepts `standby|wake /dev/DISK`, verifies the target is a whole external disk, never touches disks holding `/`, `/boot*` or swap, and is called through a sudo rule that allows only that helper.
- **Validated input** — `shortcuts.json` is structure-checked, `Target` must be a real Windows executable (`MZ` header) inside the game's prefix, `Launch options` are restricted to safe forms, and forbidden characters are rejected.
- **Only symlinks the script created are removed**; real folders containing data are never replaced.
- Steam is **never closed while another game is running**.

### GitHub integrity check

Because the installed script becomes a root-owned file trusted by the whole system, the installer first downloads `install-autorun.sh` and `steam-usb-launch.sh` from this repository (`main` branch) and compares their sha256 with the files you are about to run.

- **Mismatch** → the installation is cancelled.
- **GitHub unreachable** → a warning, then it asks whether to continue (`--yes` continues with the warning).
- **At run time:** online = compared with GitHub; offline = compared with the copy the installer stored in the secure location (`reference.sh` + `reference-shortcuts.json`).

If you edit the scripts or use a **fork**, either push your changes first, or use:

```bash
./install-autorun.sh --skip-github-check
steam-usb-launch.sh --github-check warn     # or: off
```

Environment variables: `GH_REPO=user/repo`, `GH_REF=branch`, `GH_CHECK=block|warn|off`, `GH_CHECK_TTL=SECONDS` (how long a check result is remembered, default 900).

---

## Uninstall

```bash
./install-autorun.sh --remove          # asks for confirmation
./install-autorun.sh --remove --yes    # no confirmation
```

This removes the script, udev rule, systemd services, root helper, sudo rule, config, trusted list, logs, the secure reference copy, script copies on currently plugged-in USBs, the storages and shortcuts it added to Steam, and any program the installer installed that nothing else uses (for example `hdparm`, `lsof`, `udisks2`). Base programs (`python`, `sudo`, `coreutils`, ...) and anything another package depends on are kept.

Your **game files, `shortcuts.json` on the drive, and Steam itself are never touched.**

---

## Files installed

| Path | Purpose |
|---|---|
| `~/.local/bin/steam-usb-launch.sh` | Symlink to the root-owned reference copy. |
| `~/.config/systemd/user/steam-usb-launch.service` | Started by udev when a drive is plugged in. |
| `~/.config/systemd/user/steam-usb-launch-boot.service` | Login-time service for booting into Game Mode with a drive plugged in. |
| `/etc/udev/rules.d/99-steam-usb-launch.rules` | Matches external drives with an allowed filesystem (USB and SD). |
| `/usr/local/lib/steam-usb-launch/` | Root-owned reference script, hash, reference `shortcuts.json`, installed-package list. |
| `/usr/local/libexec/steam-usb-power` | Root standby/wake helper. |
| `/etc/sudoers.d/steam-usb-launch` | Lets your user call only that helper without a password. |
| `~/.config/steam-usb-launch/` | Trusted drives, game list, config, records of what was created. |
| `~/.local/state/steam-usb-launch/` | Log files. |

---

## Troubleshooting

- **Nothing happens when I plug in the drive** — run `steam-usb-launch.sh --diag` to see which condition failed (bus, filesystem, trust, `nosuid,nodev`), then `--log`.
- **"Refusing to run: the script does not match GitHub"** — you modified the scripts. See [GitHub integrity check](#github-integrity-check).
- **A new drive asks for approval** — in Desktop Mode confirm it, or run `steam-usb-launch.sh --trust UUID`. Game Mode never asks; approve it once in Desktop Mode, or use `--provision` with an identical script copy.
- **The drive has a script copy but is refused** — the copy differs from the original (modified or old version). Replace it with `--provision`.
- **Wrong or missing Target for a non-Steam game** — see [How the `.exe` is detected](#how-the-exe-is-detected) and set it with `--target`.
- **Cannot eject: device busy** — a program (or a running game) still uses it. `--status` shows whether a game is running; close it and retry.
- **A game is downloading/updating onto the drive** — standby and eject are postponed until Steam finishes (`--eject --force` exists, but game files may be corrupted).

---

## Notes

- Only Linux user-level changes plus the small set of root files listed above are made.
- Steam is restarted once whenever a new storage or shortcut has to be added; this is a Steam limitation (it reads those files at startup).
