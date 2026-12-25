# Ubuntu Desktop for Termux - Play Store Edition

> Simple, hardened, idempotent **Ubuntu Desktop** installer plugin for **Termux on Android** (**100% Google Play Store / CH Play compatible** — no F-Droid or sideloaded APKs required), powered by **MBF (Micro Bash Framework)** (`proot-distro` + **TigerVNC** + private PulseAudio UNIX socket + **XFCE4** / **LXDE** + Tango icons + terminal + **Firefox ESR**).

<!-- mbf:manifest:start -->
| Field | Value | Requirement |
| :--- | :--- | :--- |
| **name** | `mbf-plugin-termux-ubuntu` | Mandatory |
| **version** | `1.0.0` | Mandatory |
| **mbf-compat** | `>=1.0.0 <2.0.0` | Mandatory |
| **plugins** | `plugins/termux_ubuntu.sh` | Mandatory |
| **requires** | `log`, `exec`, `system`, `config` | Mandatory |
| **mbf-api** | `1` | Optional |
| **system-deps** | `pkg`, `proot-distro` | Optional |
<!-- mbf:manifest:end -->

---

## Requirements

- **MBF (Micro Bash Framework)**: `>= 1.0.0 < 2.0.0` — [github.com/ndthanhcom/mbf](https://github.com/ndthanhcom/mbf)
- **Android Apps (from Google Play Store / CH Play)**:
  - **Termux**
  - **AVNC** *(preferred VNC Viewer app — or any VNC client like RealVNC Viewer / bVNC)*
- **Runtime**: Bash >= 4.3, `pkg`, `git`, `curl`

Install MBF inside Termux first (if not already installed):
```bash
pkg update -y && pkg install -y git curl
curl -fsSL https://raw.githubusercontent.com/ndthanhcom/mbf/master/install.sh | bash
```

---

## 3-Step Quick Start (on Android Termux)

```bash
# 1. Add the plugin to MBF
mbf plugin add github.com/ndthanhcom/termux-ubuntu
# (or via SSH: mbf plugin add git@github.com:ndthanhcom/termux-ubuntu.git)

# 2. Preview safely with --dry-run, then install (XFCE4 + Tango icons + Terminal + TigerVNC + Firefox ESR)
mbf termux_ubuntu install --dry-run
mbf termux_ubuntu install

# 3. Start VNC (prompts for a VNC password on first run), then connect AVNC to 127.0.0.1:5901
mbf termux_ubuntu start
mbf termux_ubuntu stop
```

---

## Commands & Options

```bash
mbf termux_ubuntu install [--dry-run] [--de xfce|lxde] [--user ubuntu] [--display :1] [--geometry 1280x720] [--bind-storage]
mbf termux_ubuntu start [--dry-run]
mbf termux_ubuntu stop [--dry-run]
mbf termux_ubuntu status
mbf termux_ubuntu manual
mbf termux_ubuntu uninstall [--purge] [--dry-run]
```

> **Uninstall & Stop**:
> - If `mbf termux_ubuntu stop` doesn't stop every lingering Ubuntu/`proot` process (e.g. `proot-distro remove` reports `container 'ubuntu' is busy`), close other Ubuntu tabs and run `pkill -9 proot` (or `pkill -u "$(whoami)"` inside Ubuntu; avoid `pkill -u` on the Termux host as it shares one UID with your active shell).
> - `mbf termux_ubuntu uninstall`: stops any running session and removes `$PREFIX/bin/start-ubuntu`, `$PREFIX/bin/stop-ubuntu`, the PulseAudio drop-in (`termux-ubuntu.pa`), and runtime socket/PID/log files, while keeping the Ubuntu rootfs and Termux packages.
> - `mbf termux_ubuntu uninstall --purge`: also deletes the Ubuntu `proot-distro` rootfs (and all container data) after confirmation. Termux host packages (`proot-distro`, `pulseaudio`) and the plugin itself (`mbf plugin remove mbf-plugin-termux-ubuntu`) are kept unless you remove them separately.

| Option / Env Var | Default | Description |
| :--- | :--- | :--- |
| `--de` / `MBF_TERMUX_UBUNTU_DE` | `xfce` | Desktop + icons + terminal (`xfce`+`xfce4-terminal`, `lxde`+`lxterminal`, both with `tango-icon-theme`) |
| `--user` / `MBF_TERMUX_UBUNTU_USER` | `ubuntu` | Non-root Ubuntu user (or `root`) |
| `--display` / `MBF_TERMUX_UBUNTU_DISPLAY` | `:1` | VNC display number (`:1` → port `5901`) |
| `--geometry` / `MBF_TERMUX_UBUNTU_GEOMETRY` | `1280x720` | VNC desktop resolution |
| `--distro` / `MBF_TERMUX_UBUNTU_DISTRO` | `ubuntu` | `proot-distro` alias |
| `--bind-storage` / `MBF_TERMUX_UBUNTU_BIND_STORAGE` | `0` | Opt-in mount of `~/storage/shared` at `/mnt/android-storage` |
| `-n, --dry-run` / `MBF_DRYRUN=1` | `0` | Preview all steps without changing the system (works from any OS) |

---

## Built-in Security Hardening & Trade-offs

- **Localhost-only VNC** (`Xtigervnc -localhost yes -SecurityTypes VncAuth`) — bound strictly to `127.0.0.1` (never exposed to Wi-Fi/LAN) with interactive first-run `vncpasswd` (no hardcoded password).
- **Private PulseAudio UNIX socket** (`$PREFIX/tmp/pulse-ubuntu.sock`, `chmod 700` runtime dir, `umask 077`) instead of TCP `127.0.0.1:4713` — other Android apps cannot connect.
- **Pinned Mozilla GPG key fingerprint** (`35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3`) verified before trusting `packages.mozilla.org`.
- **No `NOPASSWD: ALL` sudoers** — prevents silent privilege escalation inside Ubuntu from browser/app processes.
- **Opt-in shared storage** — `~/storage/shared` is not mounted unless `--bind-storage` is passed.
- **PID-file–scoped cleanup** — `stop-ubuntu` stops only the session PID (and its direct children via `pkill -P`) recorded in `$TMPDIR/termux-ubuntu.pid` instead of broad `pkill -f`.
- **Known Trade-off (Firefox ESR sandbox)**: Because `proot` cannot emulate Linux `seccomp`/user namespaces, Firefox ESR runs with `MOZ_FAKE_NO_SANDBOX=1`. Isolation relies on Android's Termux app sandbox, unmounted shared storage by default, and no passwordless `sudo`.

---

## Manual Android Actions

Run `mbf termux_ubuntu manual` anytime to view the checklist:

### Required
1. **Install Apps from Google Play Store (CH Play)**:
   - **Termux** *(if `pkg update` fails on a fresh install, run `termux-change-repo` once)*.
   - **AVNC** *(preferred VNC Viewer app — or any VNC client like RealVNC Viewer / bVNC)*.
2. **Disable Android 12+ Child Process Restrictions (Phantom Process Killer)** — *required for Ubuntu + XFCE4 + Firefox ESR to run without `[Process completed (signal 9)]` crashes*:
   > **Design Choice**: This plugin is designed to stay **100% on Google Play Store (CH Play)** (Termux + AVNC, with zero sideloaded F-Droid/GitHub APKs). Because Google Play enforces modern Android target API restrictions and Android 12+ caps background child processes at 32, enabling **Developer options → Disable child process restrictions** is the deliberate trade-off for running a full Ubuntu desktop cleanly on CH Play Termux without root.
   - **Android 14+**:
     1. Enable **Developer options**: *Settings → About phone/tablet → Tap **Build number** 7 times*.
     2. Go to *Settings → System → Developer options*.
     3. Turn ON **Disable child process restrictions**.
     > **Note**: Keep **Developer options** ON — turning it OFF resets *Disable child process restrictions*. For safety, leave **USB debugging**, **Wireless debugging**, and **OEM unlocking** OFF.
   - **Android 12–13** (connect to a PC via USB with USB Debugging enabled and run via ADB):
     ```bash
     adb shell "/system/bin/device_config set_sync_disabled_for_tests persistent"
     adb shell "/system/bin/device_config put activity_manager max_phantom_processes 2147483647"
     adb shell settings put global settings_enable_monitor_phantom_procs false
     ```
3. **Connect via VNC**:
   - Run `mbf termux_ubuntu start`, set your VNC password on first launch, and connect **AVNC** (or your VNC Viewer) to `127.0.0.1:5901`.

### Optional
- **Battery Optimization**: Set Battery to **Unrestricted** for Termux if Android suspends your desktop in the background.
- **Ubuntu Admin Tasks**: Run `proot-distro login ubuntu` for root maintenance (or set a password via `proot-distro login ubuntu -- passwd ubuntu`).
- **Shared Storage**: If you installed with `--bind-storage`, run `termux-setup-storage` in Termux to mount phone storage at `/mnt/android-storage`.

---

## Verify Locally

```bash
bash test/test_termux_ubuntu.sh
```
