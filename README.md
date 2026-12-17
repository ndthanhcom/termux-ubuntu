# mbf-plugin-termux-ubuntu

> Simple, hardened, idempotent **Ubuntu Desktop** installer plugin for **Termux on Android**, powered by **MBF (Micro Bash Framework)** (`proot-distro` + Termux-X11 + private PulseAudio UNIX socket + lightweight **Openbox** desktop + terminal + low-process **Firefox** + optional VirGL GPU acceleration).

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

## Requirements & MBF Reference

- **MBF (Micro Bash Framework)**: `>= 1.0.0 < 2.0.0` — [github.com/ndthanhcom/mbf](https://github.com/ndthanhcom/mbf)
- **Runtime**: Android **Termux** (Google Play Store / CH Play), **Bash >= 4.3**, `pkg`, `git`, `curl`

Install MBF inside Termux first (if not already installed):
```bash
pkg update -y && pkg install -y git curl
curl -fsSL https://raw.githubusercontent.com/ndthanhcom/mbf/master/install.sh | bash
```

---

## 3-Step Quick Start (on Android Termux)

```bash
# 1. Add the plugin to MBF
mbf plugin add git@github.com:ndthanhcom/termux-ubuntu.git
# (or via HTTPS: mbf plugin add github.com/ndthanhcom/termux-ubuntu)

# 2. Preview safely with --dry-run, then install (Openbox + tint2 + lxterminal + low-process Firefox)
mbf termux_ubuntu install --dry-run
mbf termux_ubuntu install

# 3. Start and stop Ubuntu Desktop (managed via separate start-ubuntu / stop-ubuntu scripts)
mbf termux_ubuntu start
mbf termux_ubuntu stop
```

---

## Commands & Options

```bash
mbf termux_ubuntu install [--dry-run] [--de openbox|lxqt|xfce] [--user ubuntu] [--gpu auto|none] [--display :0] [--bind-storage]
mbf termux_ubuntu start [--dry-run]
mbf termux_ubuntu stop [--dry-run]
mbf termux_ubuntu status
mbf termux_ubuntu manual
mbf termux_ubuntu uninstall [--purge] [--dry-run] [--yes]
```

> **Uninstall behavior**:
> - `mbf termux_ubuntu uninstall`: removes `$PREFIX/bin/start-ubuntu`, `$PREFIX/bin/stop-ubuntu`, the PulseAudio drop-in (`termux-ubuntu.pa`), and runtime socket/PID files, while keeping the Ubuntu rootfs and Termux packages.
> - `mbf termux_ubuntu uninstall --purge`: also deletes the Ubuntu `proot-distro` rootfs (and all container data) after confirmation. Termux host packages (`proot-distro`, `pulseaudio`, `termux-x11-nightly`) and the plugin itself (`mbf plugin remove mbf-plugin-termux-ubuntu`) are kept unless you remove them separately.

| Option / Env Var | Default | Description |
| :--- | :--- | :--- |
| `--de` / `MBF_TERMUX_UBUNTU_DE` | `openbox` | Desktop + terminal (`openbox`+`tint2`+`lxterminal`, `lxqt`+`qterminal`, `xfce`+`xfce4-terminal`) |
| `--user` / `MBF_TERMUX_UBUNTU_USER` | `ubuntu` | Non-root Ubuntu user (or `root`) |
| `--gpu` / `MBF_TERMUX_UBUNTU_GPU` | `auto` | VirGL GPU acceleration (`auto` or `none`) |
| `--display` / `MBF_TERMUX_UBUNTU_DISPLAY` | `:0` | Termux-X11 display number |
| `--distro` / `MBF_TERMUX_UBUNTU_DISTRO` | `ubuntu` | `proot-distro` alias |
| `--bind-storage` / `MBF_TERMUX_UBUNTU_BIND_STORAGE` | `0` | Opt-in mount of `~/storage/shared` at `/mnt/android-storage` |
| `-n, --dry-run` / `MBF_DRYRUN=1` | `0` | Preview all steps without changing the system (works from any OS) |

---

## Built-in Security Hardening

- **Private PulseAudio UNIX socket** (`$PREFIX/tmp/pulse-ubuntu.sock`) instead of TCP `127.0.0.1:4713` — other Android apps cannot connect.
- **X11 access control preserved** — `termux-x11` runs without `-ac` and shares `~/.Xauthority` when present.
- **Pinned Mozilla GPG key fingerprint** (`35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3`) verified before trusting `packages.mozilla.org`.
- **No `NOPASSWD: ALL` sudoers** — prevents silent privilege escalation inside Ubuntu from browser/app processes.
- **Opt-in shared storage** — `~/storage/shared` is not mounted unless `--bind-storage` is passed.
- **PID-file–scoped cleanup** — `stop-ubuntu` stops only PIDs recorded by `start-ubuntu` instead of broad `pkill -f`.

---

## Manual Android Actions

Run `mbf termux_ubuntu manual` anytime to view the checklist:
1. **Required**: Install **Termux** from **Google Play Store (CH Play)** (run `termux-change-repo` once if `pkg update` fails on a fresh install) and install the **Termux-X11 APK** from [termux-x11 releases](https://github.com/termux/termux-x11/releases).
2. **Optional**: For Ubuntu admin tasks, run `proot-distro login ubuntu` (or set a password via `proot-distro login ubuntu -- passwd ubuntu`).
3. **Optional (Troubleshooting only — if you see `[signal 9]` crashes)**: Disable Android 12+ Phantom Process Killer (Android 14+: *Developer options → Disable child process restrictions*; Android 12–13: ADB `max_phantom_processes 2147483647`) and set Battery to **Unrestricted** for Termux & Termux-X11.

---

## Verify Locally

```bash
bash test/test_termux_ubuntu.sh
```
