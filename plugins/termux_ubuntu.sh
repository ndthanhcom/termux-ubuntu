#!/usr/bin/env bash
# @mbf-module: termux_ubuntu
# @mbf-api: 1
# mbf:requires log exec system config
# ==============================================================================
# mbf plugin: termux_ubuntu
# Simple, hardened, idempotent Ubuntu Desktop installer for Termux on Android
# (proot-distro + Termux-X11 + PulseAudio UNIX socket + Openbox + Firefox + VirGL).
# ==============================================================================

# mbf:state_start
MBF_REQUIREMENTS="${MBF_REQUIREMENTS:-pkg proot-distro}"
MBF_TERMUX_UBUNTU_DISTRO="${MBF_TERMUX_UBUNTU_DISTRO:-ubuntu}"
MBF_TERMUX_UBUNTU_USER="${MBF_TERMUX_UBUNTU_USER:-ubuntu}"
MBF_TERMUX_UBUNTU_DE="${MBF_TERMUX_UBUNTU_DE:-openbox}"
MBF_TERMUX_UBUNTU_DISPLAY="${MBF_TERMUX_UBUNTU_DISPLAY:-:0}"
MBF_TERMUX_UBUNTU_GPU="${MBF_TERMUX_UBUNTU_GPU:-auto}"
# HARDENING: Keep Android shared storage unmounted by default so Ubuntu apps
# (e.g. Firefox) cannot read/write phone Downloads/Photos unless explicitly opted in.
MBF_TERMUX_UBUNTU_BIND_STORAGE="${MBF_TERMUX_UBUNTU_BIND_STORAGE:-0}"
# mbf:state_end

# ------------------------------------------------------------------------------
# Internal Helpers
# ------------------------------------------------------------------------------

function _mbf_termux_ubuntu_prefix() {
    if [ -n "${MBF_TERMUX_UBUNTU_PREFIX:-}" ]; then
        printf '%s\n' "$MBF_TERMUX_UBUNTU_PREFIX"
        return 0
    fi
    local pfx
    pfx="$(mbf::system::prefix)"
    printf '%s\n' "${pfx:-${PREFIX:-/data/data/com.termux/files/usr}}"
}

function _mbf_termux_ubuntu_validate() {
    case "${MBF_TERMUX_UBUNTU_DE}" in
        openbox|lxqt|xfce) ;;
        *) mbf::log::error "Unsupported DE '${MBF_TERMUX_UBUNTU_DE}' (expected: openbox|lxqt|xfce)"; return 1 ;;
    esac
    case "${MBF_TERMUX_UBUNTU_GPU}" in
        auto|none) ;;
        *) mbf::log::error "Unsupported GPU mode '${MBF_TERMUX_UBUNTU_GPU}' (expected: auto|none)"; return 1 ;;
    esac
    # HARDENING: Strict allowlist regexes prevent shell/argument injection when
    # config values are rendered into generated start-ubuntu / stop-ubuntu scripts.
    if [[ ! "${MBF_TERMUX_UBUNTU_USER}" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
        mbf::log::error "Invalid username '${MBF_TERMUX_UBUNTU_USER}'"
        return 1
    fi
    if [[ ! "${MBF_TERMUX_UBUNTU_DISPLAY}" =~ ^:[0-9]+$ ]]; then
        mbf::log::error "Invalid display '${MBF_TERMUX_UBUNTU_DISPLAY}' (expected ':0', ':1', ...)"
        return 1
    fi
    if [[ ! "${MBF_TERMUX_UBUNTU_DISTRO}" =~ ^[a-zA-Z0-9._-]+$ ]]; then
        mbf::log::error "Invalid distro '${MBF_TERMUX_UBUNTU_DISTRO}'"
        return 1
    fi
    return 0
}

function _mbf_termux_ubuntu_de_pkgs() {
    case "${MBF_TERMUX_UBUNTU_DE}" in
        openbox) printf 'openbox tint2 lxterminal\n' ;;
        lxqt)    printf 'lxqt-core openbox qterminal\n' ;;
        xfce)    printf 'xfce4 xfce4-goodies xfce4-terminal\n' ;;
        *)       return 1 ;;
    esac
}

function _mbf_termux_ubuntu_session_cmd() {
    case "${MBF_TERMUX_UBUNTU_DE}" in
        openbox) printf 'openbox-session\n' ;;
        lxqt)    printf 'startlxqt\n' ;;
        xfce)    printf 'startxfce4\n' ;;
        *)       return 1 ;;
    esac
}

function _mbf_termux_ubuntu_android_sdk() {
    command -v getprop >/dev/null 2>&1 || return 1
    local sdk
    sdk="$(getprop ro.build.version.sdk 2>/dev/null | tr -d '\r\n' || true)"
    [[ "$sdk" =~ ^[0-9]+$ ]] && printf '%s\n' "$sdk"
}

function _mbf_termux_ubuntu_rootfs_installed() {
    local rootfs
    rootfs="$(_mbf_termux_ubuntu_prefix)/var/lib/proot-distro/installed-rootfs/${MBF_TERMUX_UBUNTU_DISTRO}"
    [ -d "$rootfs" ] && [ -n "$(ls -A "$rootfs" 2>/dev/null || true)" ]
}

# ------------------------------------------------------------------------------
# Public Functions
# ------------------------------------------------------------------------------

# Validate config and runtime environment (allows non-Termux in --dry-run mode)
function mbf::termux_ubuntu::preflight() {
    _mbf_termux_ubuntu_validate || return 1

    local env_t
    env_t="$(mbf::system::env_type)"
    if [ "$env_t" != "termux" ]; then
        if mbf::is_dryrun; then
            mbf::log::warn "Non-Termux environment ('${env_t}'): previewing in --dry-run mode."
        else
            mbf::log::error "Run this plugin inside Android Termux (detected: '${env_t}'), or pass --dry-run to preview."
            return 1
        fi
    elif ! command -v pkg >/dev/null 2>&1; then
        mbf::log::error "Termux 'pkg' command not found. Install Termux from Google Play Store (CH Play)."
        return 1
    fi
    return 0
}

# Install required Termux packages (x11-repo, proot-distro, termux-x11-nightly, pulseaudio, optional virgl)
function mbf::termux_ubuntu::install_deps() {
    _mbf_termux_ubuntu_validate || return 1

    local -a pkgs=(proot-distro pulseaudio termux-x11-nightly)
    [ "$MBF_TERMUX_UBUNTU_GPU" == "auto" ] && pkgs+=(virglrenderer-android)

    mbf::exec::run pkg update -y || return 1
    mbf::exec::run pkg install -y x11-repo || return 1
    mbf::exec::run pkg install -y "${pkgs[@]}" || return 1
    return 0
}

# Configure PulseAudio via a private UNIX domain socket inside Termux's $PREFIX/tmp
function mbf::termux_ubuntu::setup_audio() {
    local pfx dropin sock_path
    pfx="$(_mbf_termux_ubuntu_prefix)"
    dropin="${pfx}/etc/pulse/default.pa.d/termux-ubuntu.pa"
    sock_path="${pfx}/tmp/pulse-ubuntu.sock"

    # HARDENING: Use a private UNIX domain socket inside Termux's sandboxed $PREFIX/tmp
    # instead of TCP 127.0.0.1:4713, so other Android apps cannot connect to PulseAudio.
    mbf::is_dryrun || mkdir -p "$(dirname "$dropin")" "${pfx}/tmp"
    mbf::config::ensure "$dropin" "load-module module-native-protocol-unix socket=${sock_path} auth-anonymous=1"
}

# Install Ubuntu via proot-distro and provision lightweight DE, terminal, low-process Firefox (.deb), and non-root user
function mbf::termux_ubuntu::setup_ubuntu() {
    _mbf_termux_ubuntu_validate || return 1

    if ! _mbf_termux_ubuntu_rootfs_installed; then
        mbf::exec::run proot-distro install "$MBF_TERMUX_UBUNTU_DISTRO" || return 1
    else
        mbf::log::info "proot-distro '${MBF_TERMUX_UBUNTU_DISTRO}' already installed; skipping base install."
    fi

    local de_pkgs
    de_pkgs="$(_mbf_termux_ubuntu_de_pkgs)" || return 1

    if mbf::is_dryrun "Would provision Ubuntu '${MBF_TERMUX_UBUNTU_DISTRO}' (de=${MBF_TERMUX_UBUNTU_DE}, user=${MBF_TERMUX_UBUNTU_USER}, pkgs='${de_pkgs} firefox [low-process]')"; then
        return 0
    fi

    mbf::log::info "Provisioning Ubuntu desktop (${MBF_TERMUX_UBUNTU_DE}, terminal, Firefox) for user '${MBF_TERMUX_UBUNTU_USER}'..."
    proot-distro login "$MBF_TERMUX_UBUNTU_DISTRO" --user root --shared-tmp -- bash -s \
        "$MBF_TERMUX_UBUNTU_USER" "$MBF_TERMUX_UBUNTU_DE" "$de_pkgs" <<'EOF'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
UBUNTU_USER="$1"
DE_NAME="$2"
DE_PKGS="$3"

apt-get update -qq
# shellcheck disable=SC2086
apt-get install -y -qq sudo locales dbus-x11 pulseaudio-utils wget gpg ca-certificates $DE_PKGS

# Install native Firefox .deb from Mozilla's official APT repo (Ubuntu's default firefox is a Snap stub)
install -d -m 0755 /etc/apt/keyrings
if [ ! -f /etc/apt/keyrings/packages.mozilla.org.asc ]; then
    # HARDENING: Pin and verify Mozilla's official APT GPG key fingerprint before trusting it.
    EXPECTED_FPR="35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3"
    TMP_KEY="$(mktemp)"
    trap 'rm -f "$TMP_KEY"' EXIT
    wget -q https://packages.mozilla.org/apt/repo-signing-key.gpg -O "$TMP_KEY"
    ACTUAL_FPR="$(gpg --show-keys --with-colons "$TMP_KEY" 2>/dev/null | awk -F: '$1 == "fpr" {print $10; exit}')"
    if [ "$ACTUAL_FPR" != "$EXPECTED_FPR" ]; then
        printf 'ERROR: Mozilla GPG key fingerprint mismatch (expected %s, got %s)\n' "$EXPECTED_FPR" "${ACTUAL_FPR:-none}" >&2
        exit 1
    fi
    install -m 0644 "$TMP_KEY" /etc/apt/keyrings/packages.mozilla.org.asc
    rm -f "$TMP_KEY"
    trap - EXIT
fi
printf 'deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main\n' \
    > /etc/apt/sources.list.d/mozilla.list
printf 'Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' \
    > /etc/apt/preferences.d/mozilla
apt-get update -qq
apt-get install -y -qq firefox

# Configure Firefox low-process defaults to help stay under Android's 32-process limit
install -d -m 0755 /etc/firefox/policies
cat <<'JSON' > /etc/firefox/policies/policies.json
{
  "policies": {
    "Preferences": {
      "dom.ipc.processCount": { "Value": 1, "Status": "default" },
      "dom.ipc.processCount.webIsolated": { "Value": 1, "Status": "default" },
      "fission.autostart": { "Value": false, "Status": "default" }
    }
  }
}
JSON

# For Openbox, autostart tint2 panel and provide a clean right-click menu with Terminal & Firefox
if [ "$DE_NAME" = "openbox" ]; then
    install -d -m 0755 /etc/xdg/openbox
    grep -Fq "tint2" /etc/xdg/openbox/autostart 2>/dev/null || printf 'tint2 &\n' >> /etc/xdg/openbox/autostart
    cat <<'XML' > /etc/xdg/openbox/menu.xml
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu xmlns="http://openbox.org/3.4/menu">
  <menu id="root-menu" label="Ubuntu">
    <item label="Terminal"><action name="Execute"><command>lxterminal</command></action></item>
    <item label="Firefox"><action name="Execute"><command>firefox</command></action></item>
    <separator />
    <item label="Exit"><action name="Exit"><prompt>yes</prompt></action></item>
  </menu>
</openbox_menu>
XML
fi

sed -i 's/^#[[:space:]]*en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen 2>/dev/null || true
locale-gen en_US.UTF-8 >/dev/null 2>&1 || true

if [ "$UBUNTU_USER" != "root" ]; then
    id -u "$UBUNTU_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$UBUNTU_USER"
    # HARDENING: Grant standard `sudo` group membership without passwordless sudo so
    # a compromised browser/app cannot silently escalate inside the container.
    usermod -aG sudo "$UBUNTU_USER" 2>/dev/null || true
fi
apt-get clean >/dev/null 2>&1 || true
EOF
}

# Install separate `start-ubuntu` and `stop-ubuntu` scripts into $PREFIX/bin
function mbf::termux_ubuntu::install_launchers() {
    _mbf_termux_ubuntu_validate || return 1

    local pfx start_bin stop_bin session_cmd
    pfx="$(_mbf_termux_ubuntu_prefix)"
    start_bin="${pfx}/bin/start-ubuntu"
    stop_bin="${pfx}/bin/stop-ubuntu"
    session_cmd="$(_mbf_termux_ubuntu_session_cmd)" || return 1

    if mbf::is_dryrun "Would install ${start_bin} and ${stop_bin} (distro=${MBF_TERMUX_UBUNTU_DISTRO}, user=${MBF_TERMUX_UBUNTU_USER}, display=${MBF_TERMUX_UBUNTU_DISPLAY}, cmd=${session_cmd}, bind_storage=${MBF_TERMUX_UBUNTU_BIND_STORAGE})"; then
        return 0
    fi

    mkdir -p "${pfx}/bin"

    cat <<EOF > "$start_bin"
#!/usr/bin/env bash
set -euo pipefail

RUNTIME_TMP="\${TMPDIR:-/tmp}"
PID_FILE="\${RUNTIME_TMP}/termux-ubuntu.pids"

# Ensure any previous session helpers are stopped cleanly before starting
"${stop_bin}" >/dev/null 2>&1 || true
trap '"${stop_bin}" >/dev/null 2>&1 || true' EXIT INT TERM

# HARDENING: Restrict temp/socket directory permissions to the Termux user.
chmod 700 "\$RUNTIME_TMP" 2>/dev/null || true
umask 077
: > "\$PID_FILE"

pulseaudio --start --exit-idle-time=-1 2>/dev/null || true

GALLIUM_ENV=()
if [ "${MBF_TERMUX_UBUNTU_GPU}" = "auto" ] && command -v virgl_test_server_android >/dev/null 2>&1; then
    virgl_test_server_android >/dev/null 2>&1 &
    printf '%s\n' "\$!" >> "\$PID_FILE"
    GALLIUM_ENV=(GALLIUM_DRIVER=virpipe MESA_NO_ERROR=1)
fi

command -v am >/dev/null 2>&1 && am start --user 0 -n com.termux.x11/com.termux.x11.MainActivity >/dev/null 2>&1 || true

# HARDENING: Launch termux-x11 WITHOUT '-ac' so X11 access control stays enabled;
# share host ~/.Xauthority cookie into the container when present.
XDG_RUNTIME_DIR="\$RUNTIME_TMP" termux-x11 "${MBF_TERMUX_UBUNTU_DISPLAY}" >/dev/null 2>&1 &
printf '%s\n' "\$!" >> "\$PID_FILE"
sleep 1

BIND_ARGS=()
XAUTH_ENV=()
if [ -f "\${HOME}/.Xauthority" ]; then
    BIND_ARGS+=(--bind "\${HOME}/.Xauthority:/tmp/.Xauthority")
    XAUTH_ENV=(XAUTHORITY=/tmp/.Xauthority)
fi
# HARDENING: Only mount Android shared storage when explicitly enabled (--bind-storage).
if [ "${MBF_TERMUX_UBUNTU_BIND_STORAGE}" = "1" ] && [ -d "\${HOME}/storage/shared" ]; then
    BIND_ARGS+=(--bind "\${HOME}/storage/shared:/mnt/android-storage")
fi

# HARDENING: Connect PulseAudio over the private UNIX socket in --shared-tmp (no TCP port).
proot-distro login "${MBF_TERMUX_UBUNTU_DISTRO}" --user "${MBF_TERMUX_UBUNTU_USER}" --shared-tmp "\${BIND_ARGS[@]}" -- \\
    env LANG=en_US.UTF-8 DISPLAY="${MBF_TERMUX_UBUNTU_DISPLAY}" PULSE_SERVER=unix:/tmp/pulse-ubuntu.sock XDG_RUNTIME_DIR=/tmp "\${XAUTH_ENV[@]}" "\${GALLIUM_ENV[@]}" \\
    dbus-launch --exit-with-session ${session_cmd}
EOF

    cat <<EOF > "$stop_bin"
#!/usr/bin/env bash
set -euo pipefail

RUNTIME_TMP="\${TMPDIR:-/tmp}"
PID_FILE="\${RUNTIME_TMP}/termux-ubuntu.pids"
DISP_IDX="${MBF_TERMUX_UBUNTU_DISPLAY#:}"

# HARDENING: Kill only the exact PIDs recorded by start-ubuntu instead of broad 'pkill -f'.
if [ -f "\$PID_FILE" ]; then
    while IFS= read -r pid; do
        [[ "\$pid" =~ ^[0-9]+$ ]] && kill "\$pid" 2>/dev/null || true
    done < "\$PID_FILE"
    rm -f "\$PID_FILE"
fi

command -v pulseaudio >/dev/null 2>&1 && pulseaudio --kill 2>/dev/null || true
rm -f "\${RUNTIME_TMP}/pulse-ubuntu.sock" "\${RUNTIME_TMP}/.X\${DISP_IDX}-lock" "\${RUNTIME_TMP}/.X11-unix/X\${DISP_IDX}" 2>/dev/null || true
printf '[stop-ubuntu] Stopped Ubuntu Desktop helpers for display %s.\n' "${MBF_TERMUX_UBUNTU_DISPLAY}"
EOF

    chmod 755 "$start_bin" "$stop_bin"
    mbf::log::ok "Installed launchers: ${start_bin} and ${stop_bin}"
    return 0
}

# Start Ubuntu Desktop via the installed `start-ubuntu` script
function mbf::termux_ubuntu::start() {
    local start_bin
    start_bin="$(_mbf_termux_ubuntu_prefix)/bin/start-ubuntu"
    if [ ! -x "$start_bin" ] && ! mbf::is_dryrun; then
        mbf::log::error "Launcher not found: ${start_bin}. Run 'mbf termux_ubuntu install' first."
        return 1
    fi
    mbf::exec::run "$start_bin"
}

# Stop Ubuntu Desktop helpers via the installed `stop-ubuntu` script
function mbf::termux_ubuntu::stop() {
    local stop_bin
    stop_bin="$(_mbf_termux_ubuntu_prefix)/bin/stop-ubuntu"
    if [ ! -x "$stop_bin" ] && ! mbf::is_dryrun; then
        mbf::log::error "Stopper not found: ${stop_bin}. Run 'mbf termux_ubuntu install' first."
        return 1
    fi
    mbf::exec::run "$stop_bin"
}

# Print concise manual Android/Termux steps that cannot be automated
function mbf::termux_ubuntu::manual_steps() {
    local sdk=""
    sdk="$(_mbf_termux_ubuntu_android_sdk || true)"

    printf '\n=== Manual Actions on Android ===\n'
    printf '1. Termux & Termux-X11 Apps (Required):\n'
    printf '   - Install Termux from Google Play Store (CH Play).\n'
    printf '   - If `pkg update` fails on a fresh install, run `termux-change-repo` once.\n'
    printf '   - Install Termux-X11 companion APK: https://github.com/termux/termux-x11/releases\n'
    if [ "$MBF_TERMUX_UBUNTU_USER" != "root" ]; then
        printf '2. Ubuntu Admin Tasks (Optional):\n'
        printf '   - For root maintenance, run: proot-distro login %s\n' "$MBF_TERMUX_UBUNTU_DISTRO"
        printf '   - Or set a password for sudo: proot-distro login %s -- passwd %s\n' "$MBF_TERMUX_UBUNTU_DISTRO" "$MBF_TERMUX_UBUNTU_USER"
    fi
    if [ "$MBF_TERMUX_UBUNTU_BIND_STORAGE" == "1" ] && [ ! -d "${HOME:-/tmp}/storage/shared" ]; then
        printf '3. Shared Storage (Requested via --bind-storage):\n'
        printf '   - Run `termux-setup-storage` in Termux to mount phone storage at /mnt/android-storage.\n'
    fi
    printf '4. Troubleshooting — Android 12+ Phantom Process Killer (Optional — only if you see [signal 9] crashes):\n'
    printf '   - Openbox + low-process Firefox are configured by default to minimize child processes.\n'
    if [ -n "$sdk" ] && [ "$sdk" -ge 34 ]; then
        printf '   - Android 14+ (API %s): Settings -> Developer options -> Disable child process restrictions\n' "$sdk"
    elif [ -n "$sdk" ] && [ "$sdk" -ge 31 ]; then
        printf '   - Android 12-13 (API %s) via ADB:\n' "$sdk"
        printf '     adb shell "/system/bin/device_config put activity_manager max_phantom_processes 2147483647"\n'
    else
        printf '   - Android 14+: Settings -> Developer options -> Disable child process restrictions\n'
        printf '   - Android 12-13 (ADB): adb shell "/system/bin/device_config put activity_manager max_phantom_processes 2147483647"\n'
    fi
    printf '   - Also consider setting Battery to "Unrestricted" for Termux & Termux-X11 if suspended in background.\n'
    printf '=> Start desktop: mbf termux_ubuntu start  (or: start-ubuntu)\n'
    printf '=> Stop desktop : mbf termux_ubuntu stop   (or: stop-ubuntu)\n\n'
    return 0
}

# End-to-end idempotent installation (respects --dry-run / MBF_DRYRUN=1)
function mbf::termux_ubuntu::install() {
    mbf::termux_ubuntu::preflight || return 1
    mbf::termux_ubuntu::install_deps || return 1
    mbf::termux_ubuntu::setup_audio || return 1
    mbf::termux_ubuntu::setup_ubuntu || return 1
    mbf::termux_ubuntu::install_launchers || return 1
    mbf::termux_ubuntu::manual_steps

    if mbf::is_dryrun; then
        mbf::log::ok "Dry-run complete. No changes were made."
    else
        mbf::log::ok "Ubuntu Desktop ready! Run 'mbf termux_ubuntu start' to launch."
    fi
    return 0
}

# Show concise installation status
function mbf::termux_ubuntu::status() {
    local pfx
    pfx="$(_mbf_termux_ubuntu_prefix)"
    printf 'Env     : %s\n' "$(mbf::system::env_type)"
    printf 'Distro  : %s (%s)\n' "$MBF_TERMUX_UBUNTU_DISTRO" "$(_mbf_termux_ubuntu_rootfs_installed && echo installed || echo missing)"
    printf 'Desktop : %s (user=%s, display=%s, gpu=%s, storage=%s)\n' \
        "$MBF_TERMUX_UBUNTU_DE" "$MBF_TERMUX_UBUNTU_USER" "$MBF_TERMUX_UBUNTU_DISPLAY" "$MBF_TERMUX_UBUNTU_GPU" "$MBF_TERMUX_UBUNTU_BIND_STORAGE"
    printf 'Audio   : %s\n' "$([ -f "${pfx}/etc/pulse/default.pa.d/termux-ubuntu.pa" ] && echo configured || echo missing)"
    printf 'Start   : %s\n' "$([ -x "${pfx}/bin/start-ubuntu" ] && echo "${pfx}/bin/start-ubuntu" || echo missing)"
    printf 'Stop    : %s\n' "$([ -x "${pfx}/bin/stop-ubuntu" ] && echo "${pfx}/bin/stop-ubuntu" || echo missing)"
    return 0
}

# Remove start/stop scripts, audio config, and optionally the Ubuntu rootfs
function mbf::termux_ubuntu::uninstall() {
    local purge=0
    [ "${1:-}" == "--purge" ] && purge=1

    local pfx
    pfx="$(_mbf_termux_ubuntu_prefix)"
    mbf::exec::run rm -f \
        "${pfx}/bin/start-ubuntu" \
        "${pfx}/bin/stop-ubuntu" \
        "${pfx}/etc/pulse/default.pa.d/termux-ubuntu.pa" \
        "${pfx}/tmp/pulse-ubuntu.sock" \
        "${pfx}/tmp/termux-ubuntu.pids" || return 1

    if [ "$purge" -eq 1 ]; then
        mbf::is_dryrun "Would remove proot-distro '${MBF_TERMUX_UBUNTU_DISTRO}'" && return 0
        if mbf::exec::confirm "Remove proot-distro '${MBF_TERMUX_UBUNTU_DISTRO}' and all its data?" "n"; then
            mbf::exec::run proot-distro remove "$MBF_TERMUX_UBUNTU_DISTRO" || return 1
        fi
    fi
    mbf::log::ok "Uninstalled Termux Ubuntu Desktop files."
    return 0
}

# CLI plugin entrypoint: `mbf termux_ubuntu <install|start|stop|status|manual|uninstall>`
function mbf::termux_ubuntu::cli() {
    local sub="${1:-}"
    shift 1 2>/dev/null || true

    case "$sub" in
        ""|--helper|-h|--help)
            printf '  %-43s %s\n' \
                "mbf termux_ubuntu install [--dry-run] [...]" "Install Ubuntu Desktop (openbox|lxqt|xfce, Firefox)" \
                "mbf termux_ubuntu start [--dry-run]" "Start Ubuntu Desktop via start-ubuntu" \
                "mbf termux_ubuntu stop [--dry-run]" "Stop Ubuntu Desktop helpers via stop-ubuntu" \
                "mbf termux_ubuntu status" "Show installation status" \
                "mbf termux_ubuntu manual" "Show manual Android steps & troubleshooting" \
                "mbf termux_ubuntu uninstall [--purge]" "Remove launchers, audio config & optional rootfs"
            return 0
            ;;
        --complete)
            local cword="${1:-2}"
            shift 1 2>/dev/null || true
            local -a words=("$@")
            local cur="${words[$cword]:-}"
            if [ "$cword" -eq 2 ]; then
                compgen -W "install start stop status manual uninstall" -- "$cur"
            else
                compgen -W "--dry-run --de --user --gpu --display --bind-storage --purge --yes" -- "$cur"
            fi
            return 0
            ;;
    esac

    local purge=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run)   export MBF_DRYRUN=1 ;;
            -y|--yes)       export MBF_YES=1 ;;
            --de)           shift; MBF_TERMUX_UBUNTU_DE="${1:-}" ;;
            --user)         shift; MBF_TERMUX_UBUNTU_USER="${1:-}" ;;
            --gpu)          shift; MBF_TERMUX_UBUNTU_GPU="${1:-}" ;;
            --display)      shift; MBF_TERMUX_UBUNTU_DISPLAY="${1:-}" ;;
            --distro)       shift; MBF_TERMUX_UBUNTU_DISTRO="${1:-}" ;;
            --bind-storage) MBF_TERMUX_UBUNTU_BIND_STORAGE=1 ;;
            --purge)        purge=1 ;;
            *)              mbf::log::error "Unknown option: '$1'"; return 1 ;;
        esac
        shift
    done

    case "$sub" in
        install)   mbf::termux_ubuntu::install ;;
        start)     mbf::termux_ubuntu::start ;;
        stop)      mbf::termux_ubuntu::stop ;;
        status)    mbf::termux_ubuntu::status ;;
        manual)    mbf::termux_ubuntu::manual_steps ;;
        uninstall) [ "$purge" -eq 1 ] && mbf::termux_ubuntu::uninstall --purge || mbf::termux_ubuntu::uninstall ;;
        *)         mbf::log::error "Unknown command: mbf termux_ubuntu ${sub}"; mbf::termux_ubuntu::cli --helper >&2; return 1 ;;
    esac
}
