#!/usr/bin/env bash
# @mbf-module: termux_ubuntu
# @mbf-api: 1
# mbf:requires log exec system config
# ==============================================================================
# mbf plugin: termux_ubuntu
# Simple, hardened, idempotent Ubuntu Desktop installer for Termux on Android
# (CH Play Termux + proot-distro + TigerVNC + PulseAudio UNIX socket + XFCE4/LXDE + Firefox).
# ==============================================================================

# mbf:state_start
MBF_REQUIREMENTS="${MBF_REQUIREMENTS:-pkg proot-distro}"
MBF_TERMUX_UBUNTU_DISTRO="${MBF_TERMUX_UBUNTU_DISTRO:-ubuntu}"
MBF_TERMUX_UBUNTU_USER="${MBF_TERMUX_UBUNTU_USER:-ubuntu}"
MBF_TERMUX_UBUNTU_DE="${MBF_TERMUX_UBUNTU_DE:-xfce}"
MBF_TERMUX_UBUNTU_DISPLAY="${MBF_TERMUX_UBUNTU_DISPLAY:-:1}"
MBF_TERMUX_UBUNTU_GEOMETRY="${MBF_TERMUX_UBUNTU_GEOMETRY:-1280x720}"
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

function _mbf_termux_ubuntu_vnc_port() {
    printf '%d\n' "$((5900 + ${MBF_TERMUX_UBUNTU_DISPLAY#:}))"
}

function _mbf_termux_ubuntu_validate() {
    case "${MBF_TERMUX_UBUNTU_DE}" in
        xfce|lxde) ;;
        *) mbf::log::error "Unsupported DE '${MBF_TERMUX_UBUNTU_DE}' (expected: xfce|lxde)"; return 1 ;;
    esac
    # HARDENING: Strict allowlist regexes prevent shell/argument injection when
    # config values are rendered into generated start-ubuntu / stop-ubuntu scripts.
    if [[ ! "${MBF_TERMUX_UBUNTU_USER}" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
        mbf::log::error "Invalid username '${MBF_TERMUX_UBUNTU_USER}'"
        return 1
    fi
    if [[ ! "${MBF_TERMUX_UBUNTU_DISPLAY}" =~ ^:[0-9]+$ ]]; then
        mbf::log::error "Invalid display '${MBF_TERMUX_UBUNTU_DISPLAY}' (expected ':1', ':2', ...)"
        return 1
    fi
    if [[ ! "${MBF_TERMUX_UBUNTU_GEOMETRY}" =~ ^[0-9]+x[0-9]+$ ]]; then
        mbf::log::error "Invalid geometry '${MBF_TERMUX_UBUNTU_GEOMETRY}' (expected e.g. '1280x720')"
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
        xfce) printf 'xfce4 xfce4-terminal tango-icon-theme hicolor-icon-theme fonts-dejavu-core\n' ;;
        lxde) printf 'lxde-core lxterminal tango-icon-theme hicolor-icon-theme fonts-dejavu-core\n' ;;
        *)    return 1 ;;
    esac
}

function _mbf_termux_ubuntu_session_cmd() {
    case "${MBF_TERMUX_UBUNTU_DE}" in
        xfce) printf 'startxfce4\n' ;;
        lxde) printf 'startlxde\n' ;;
        *)    return 1 ;;
    esac
}

function _mbf_termux_ubuntu_terminal_cmd() {
    case "${MBF_TERMUX_UBUNTU_DE}" in
        xfce) printf 'xfce4-terminal\n' ;;
        lxde) printf 'lxterminal\n' ;;
        *)    return 1 ;;
    esac
}

function _mbf_termux_ubuntu_android_sdk() {
    command -v getprop >/dev/null 2>&1 || return 1
    local sdk
    sdk="$(getprop ro.build.version.sdk 2>/dev/null | tr -d '\r\n' || true)"
    [[ "$sdk" =~ ^[0-9]+$ ]] && printf '%s\n' "$sdk"
}

function _mbf_termux_ubuntu_rootfs_installed() {
    local pfx dir
    pfx="$(_mbf_termux_ubuntu_prefix)"
    # Check both legacy (`installed-rootfs/<distro>`) and newer (`containers/<distro>/rootfs`) proot-distro layouts
    for dir in \
        "${pfx}/var/lib/proot-distro/installed-rootfs/${MBF_TERMUX_UBUNTU_DISTRO}" \
        "${pfx}/var/lib/proot-distro/containers/${MBF_TERMUX_UBUNTU_DISTRO}/rootfs"; do
        if [ -d "$dir" ] && [ -n "$(ls -A "$dir" 2>/dev/null || true)" ]; then
            return 0
        fi
    done
    # Fallback: query `proot-distro list` (supports table `| ubuntu | * |`, inline `[installed]`, and multi-line formats)
    if command -v proot-distro >/dev/null 2>&1; then
        local list_out
        list_out="$(proot-distro list 2>/dev/null | sed -E 's/\x1B\[[0-9;]*[mK]//g' || true)"
        if printf '%s\n' "$list_out" | MBF_D="$MBF_TERMUX_UBUNTU_DISTRO" awk '
            BEGIN { d = ENVIRON["MBF_D"]; found = 0; in_d = 0 }
            # Table row: | Ubuntu | ubuntu | * |  or  | ubuntu | yes |
            $0 ~ "\\|[[:space:]]*" d "[[:space:]]*\\|[[:space:]]*(\\*|yes|installed)" { found = 1; exit }
            # Inline: < ubuntu > [installed]
            tolower($0) ~ "(^|[^a-z0-9._-])" tolower(d) "([^a-z0-9._-]|$).*installed" { found = 1; exit }
            # Multi-line: Alias: ubuntu \n Installed: yes
            $0 ~ "Alias:[[:space:]]*" d "([[:space:]]|$)" { in_d = 1; next }
            in_d && tolower($0) ~ "installed:[[:space:]]*(yes|true|\\*)" { found = 1; exit }
            in_d && $0 ~ "^[[:space:]]*\\*" { in_d = 0 }
            END { exit(found ? 0 : 1) }
        '; then
            return 0
        fi
    fi
    return 1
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

# Install required Termux packages (proot-distro + pulseaudio; no x11-repo/APK needed for VNC)
function mbf::termux_ubuntu::install_deps() {
    _mbf_termux_ubuntu_validate || return 1

    mbf::exec::run pkg update -y || return 1
    mbf::exec::run pkg install -y proot-distro pulseaudio || return 1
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

# Install Ubuntu via proot-distro and provision desktop (XFCE/LXDE), TigerVNC, terminal, Firefox (.deb), and user
function mbf::termux_ubuntu::setup_ubuntu() {
    _mbf_termux_ubuntu_validate || return 1

    if ! _mbf_termux_ubuntu_rootfs_installed; then
        mbf::exec::run proot-distro install "$MBF_TERMUX_UBUNTU_DISTRO" || return 1
    else
        mbf::log::info "proot-distro '${MBF_TERMUX_UBUNTU_DISTRO}' already installed; skipping base install."
    fi

    local de_pkgs session_cmd term_cmd
    de_pkgs="$(_mbf_termux_ubuntu_de_pkgs)" || return 1
    session_cmd="$(_mbf_termux_ubuntu_session_cmd)" || return 1
    term_cmd="$(_mbf_termux_ubuntu_terminal_cmd)" || return 1

    if mbf::is_dryrun "Would provision Ubuntu '${MBF_TERMUX_UBUNTU_DISTRO}' (de=${MBF_TERMUX_UBUNTU_DE}, user=${MBF_TERMUX_UBUNTU_USER}, vnc=${MBF_TERMUX_UBUNTU_DISPLAY}, pkgs='${de_pkgs} tigervnc firefox-esr')"; then
        return 0
    fi

    mbf::log::info "Provisioning Ubuntu desktop (${MBF_TERMUX_UBUNTU_DE}, TigerVNC, terminal, Firefox ESR) for user '${MBF_TERMUX_UBUNTU_USER}'..."
    proot-distro login "$MBF_TERMUX_UBUNTU_DISTRO" --user root --shared-tmp -- bash -s \
        "$MBF_TERMUX_UBUNTU_USER" "$MBF_TERMUX_UBUNTU_DE" "$de_pkgs" "$session_cmd" "$term_cmd" <<'EOF'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
UBUNTU_USER="$1"
DE_NAME="$2"
DE_PKGS="$3"
SESSION_CMD="$4"
TERM_CMD="$5"

# Use live dpkg progress bar and skip heavy recommended packages (e.g. papirus-icon-theme,
# which has 100k+ tiny files and takes 10+ minutes to unpack under proot).
APT_OPTS=(-y --no-install-recommends -o Dpkg::Progress-Fancy=1)

printf '\n[1/4] Updating Ubuntu apt index...\n'
apt-get update

printf '\n[2/4] Installing desktop (%s) & TigerVNC (skipping heavy icon packs)...\n' "$DE_PKGS"
# shellcheck disable=SC2086
apt-get install "${APT_OPTS[@]}" sudo locales dbus-x11 pulseaudio-utils wget gpg ca-certificates \
    tigervnc-standalone-server tigervnc-common tigervnc-tools $DE_PKGS papirus-icon-theme-

printf '\n[3/4] Installing native Firefox ESR (.deb) from Mozilla APT repo...\n'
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
apt-get update
apt-get purge -y firefox >/dev/null 2>&1 || true
apt-get install "${APT_OPTS[@]}" firefox-esr

# Keep Firefox ESR at default settings (remove any previously installed custom policy file)
rm -f /etc/firefox/policies/policies.json

printf '\n[4/4] Configuring locale, user (%s), and VNC startup...\n' "$UBUNTU_USER"

sed -i 's/^#[[:space:]]*en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen 2>/dev/null || true
locale-gen en_US.UTF-8 >/dev/null 2>&1 || true

USER_HOME="/root"
if [ "$UBUNTU_USER" != "root" ]; then
    id -u "$UBUNTU_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$UBUNTU_USER"
    # HARDENING: Grant standard `sudo` group membership without passwordless sudo so
    # a compromised browser/app cannot silently escalate inside the container.
    usermod -aG sudo "$UBUNTU_USER" 2>/dev/null || true
    USER_HOME="/home/${UBUNTU_USER}"
fi

# Configure TigerVNC in XDG ~/.config/tigervnc (avoids Ubuntu 24.04 ~/.vnc migration errors in proot)
rm -rf "${USER_HOME}/.vnc"
install -d -m 0700 "${USER_HOME}/.config" "${USER_HOME}/.config/tigervnc"
cat <<XEOF > "${USER_HOME}/.config/tigervnc/xstartup"
#!/bin/sh
unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS
export PULSE_SERVER=unix:/tmp/pulse-ubuntu.sock
export XDG_RUNTIME_DIR=/tmp
export MOZ_DISABLE_CONTENT_SANDBOX=1
export MOZ_FAKE_NO_SANDBOX=1
exec dbus-launch --exit-with-session ${SESSION_CMD}
XEOF
chmod 755 "${USER_HOME}/.config/tigervnc/xstartup"

# Set Tango as the default lightweight icon theme so panel & desktop icons render cleanly
if [ "$DE_NAME" = "xfce" ]; then
    install -d -m 0755 "${USER_HOME}/.config/xfce4/xfconf/xfce-perchannel-xml"
    cat <<'XML' > "${USER_HOME}/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml"
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xsettings" version="1.0">
  <property name="Net" type="empty">
    <property name="IconThemeName" type="string" value="Tango"/>
  </property>
</channel>
XML
elif [ "$DE_NAME" = "lxde" ]; then
    install -d -m 0755 "${USER_HOME}/.config/lxsession/LXDE"
    cat <<'CFG' > "${USER_HOME}/.config/lxsession/LXDE/desktop.conf"
[GTK]
sNet/IconThemeName=Tango
CFG
fi

# Add Firefox ESR and Terminal shortcuts directly on the Desktop
install -d -m 0755 "${USER_HOME}/Desktop"
cat <<'DESK' > "${USER_HOME}/Desktop/firefox.desktop"
[Desktop Entry]
Type=Application
Name=Firefox ESR
Exec=env MOZ_DISABLE_CONTENT_SANDBOX=1 MOZ_FAKE_NO_SANDBOX=1 firefox-esr %u
Icon=firefox-esr
Terminal=false
Categories=Network;WebBrowser;
DESK
cat <<DESK > "${USER_HOME}/Desktop/terminal.desktop"
[Desktop Entry]
Type=Application
Name=Terminal
Exec=${TERM_CMD}
Icon=utilities-terminal
Terminal=false
Categories=System;TerminalEmulator;
DESK
chmod 755 "${USER_HOME}/Desktop/firefox.desktop" "${USER_HOME}/Desktop/terminal.desktop"

if [ "$UBUNTU_USER" != "root" ]; then
    chown -R "${UBUNTU_USER}:" "${USER_HOME}/.config" "${USER_HOME}/Desktop"
fi

apt-get clean >/dev/null 2>&1 || true
EOF
}

# Install separate `start-ubuntu` and `stop-ubuntu` VNC scripts into $PREFIX/bin
function mbf::termux_ubuntu::install_launchers() {
    _mbf_termux_ubuntu_validate || return 1

    local pfx start_bin stop_bin vnc_port session_cmd
    pfx="$(_mbf_termux_ubuntu_prefix)"
    start_bin="${pfx}/bin/start-ubuntu"
    stop_bin="${pfx}/bin/stop-ubuntu"
    vnc_port="$(_mbf_termux_ubuntu_vnc_port)"
    session_cmd="$(_mbf_termux_ubuntu_session_cmd)" || return 1

    if mbf::is_dryrun "Would install ${start_bin} and ${stop_bin} (distro=${MBF_TERMUX_UBUNTU_DISTRO}, user=${MBF_TERMUX_UBUNTU_USER}, vnc=127.0.0.1:${vnc_port}, geometry=${MBF_TERMUX_UBUNTU_GEOMETRY}, bind_storage=${MBF_TERMUX_UBUNTU_BIND_STORAGE})"; then
        return 0
    fi

    mkdir -p "${pfx}/bin"

    cat <<EOF > "$start_bin"
#!/usr/bin/env bash
set -euo pipefail

RUNTIME_TMP="\${TMPDIR:-/tmp}"
PID_FILE="\${RUNTIME_TMP}/termux-ubuntu.pid"
LOG_FILE="\${RUNTIME_TMP}/termux-ubuntu.log"

# Stop any previous session cleanly before starting
"${stop_bin}" >/dev/null 2>&1 || true

# HARDENING: Restrict temp/socket directory permissions to the Termux user.
chmod 700 "\$RUNTIME_TMP" 2>/dev/null || true
umask 077
pulseaudio --start --exit-idle-time=-1 2>/dev/null || true

BIND_ARGS=()
# HARDENING: Only mount Android shared storage when explicitly enabled (--bind-storage).
if [ "${MBF_TERMUX_UBUNTU_BIND_STORAGE}" = "1" ] && [ -d "\${HOME}/storage/shared" ]; then
    BIND_ARGS+=(--bind "\${HOME}/storage/shared:/mnt/android-storage")
fi

# 1. Interactive first-time VNC password setup (never hardcode a default password)
proot-distro login "${MBF_TERMUX_UBUNTU_DISTRO}" --user "${MBF_TERMUX_UBUNTU_USER}" --shared-tmp "\${BIND_ARGS[@]}" -- bash -euo pipefail -c '
    mkdir -p "\${HOME}/.config/tigervnc"
    rm -rf "\${HOME}/.vnc" 2>/dev/null || true
    if [ ! -f "\${HOME}/.config/tigervnc/passwd" ]; then
        printf "[start-ubuntu] First-time setup: please create a VNC password.\n"
        vncpasswd "\${HOME}/.config/tigervnc/passwd"
    fi
'

# 2. Launch Xtigervnc directly (bypassing TigerVNC Perl vncserver wrapper bugs like
#    --shm-helper and ~/.vnc migration) and keep proot-distro alive in the background.
proot-distro login "${MBF_TERMUX_UBUNTU_DISTRO}" --user "${MBF_TERMUX_UBUNTU_USER}" --shared-tmp "\${BIND_ARGS[@]}" -- bash -euo pipefail -c '
    DISP="${MBF_TERMUX_UBUNTU_DISPLAY}"
    DISP_IDX="\${DISP#:}"
    rm -f "/tmp/.X\${DISP_IDX}-lock" "/tmp/.X11-unix/X\${DISP_IDX}" 2>/dev/null || true

    # HARDENING: Bind Xtigervnc strictly to localhost (127.0.0.1) with VncAuth password file.
    Xtigervnc "\$DISP" \
        -localhost yes \
        -geometry "${MBF_TERMUX_UBUNTU_GEOMETRY}" \
        -depth 24 \
        -SecurityTypes VncAuth \
        -rfbauth "\${HOME}/.config/tigervnc/passwd" \
        -desktop "Ubuntu" &
    VNC_PID=\$!
    trap "kill \$VNC_PID 2>/dev/null || true" EXIT INT TERM

    sleep 1
    export DISPLAY="\$DISP"
    export PULSE_SERVER="unix:/tmp/pulse-ubuntu.sock"
    export XDG_RUNTIME_DIR="/tmp"
    # Required for Firefox ESR to run without tab crashes under proot (no Linux seccomp/user-ns sandbox)
    export MOZ_DISABLE_CONTENT_SANDBOX=1
    export MOZ_FAKE_NO_SANDBOX=1
    unset SESSION_MANAGER DBUS_SESSION_BUS_ADDRESS
    dbus-launch --exit-with-session ${session_cmd}
' >"\$LOG_FILE" 2>&1 </dev/null &
SESSION_PID=\$!
printf '%s\n' "\$SESSION_PID" > "\$PID_FILE"

sleep 2
if ! kill -0 "\$SESSION_PID" 2>/dev/null; then
    printf '[start-ubuntu] ERROR: Ubuntu VNC session exited unexpectedly. Log (%s):\n' "\$LOG_FILE" >&2
    cat "\$LOG_FILE" >&2 || true
    rm -f "\$PID_FILE"
    exit 1
fi

printf '[start-ubuntu] Ubuntu Desktop VNC running on 127.0.0.1:%s (display %s, PID %s)\n' "${vnc_port}" "${MBF_TERMUX_UBUNTU_DISPLAY}" "\$SESSION_PID"
printf '[start-ubuntu] Connect using your VNC Viewer app -> 127.0.0.1:%s\n' "${vnc_port}"
EOF

    cat <<EOF > "$stop_bin"
#!/usr/bin/env bash
set -euo pipefail

RUNTIME_TMP="\${TMPDIR:-/tmp}"
PID_FILE="\${RUNTIME_TMP}/termux-ubuntu.pid"
DISP_IDX="${MBF_TERMUX_UBUNTU_DISPLAY#:}"

# HARDENING: Stop only the exact session PID (and its direct children) recorded by start-ubuntu.
if [ -f "\$PID_FILE" ]; then
    pid="\$(cat "\$PID_FILE" 2>/dev/null || true)"
    if [[ "\$pid" =~ ^[0-9]+$ ]]; then
        pkill -P "\$pid" 2>/dev/null || true
        kill "\$pid" 2>/dev/null || true
    fi
    rm -f "\$PID_FILE"
fi

command -v pulseaudio >/dev/null 2>&1 && pulseaudio --kill 2>/dev/null || true
rm -f "\${RUNTIME_TMP}/pulse-ubuntu.sock" "\${RUNTIME_TMP}/.X\${DISP_IDX}-lock" "\${RUNTIME_TMP}/.X11-unix/X\${DISP_IDX}" 2>/dev/null || true
printf '[stop-ubuntu] Stopped Ubuntu Desktop VNC on display %s.\n' "${MBF_TERMUX_UBUNTU_DISPLAY}"
EOF

    chmod 755 "$start_bin" "$stop_bin"
    mbf::log::ok "Installed launchers: ${start_bin} and ${stop_bin}"
    return 0
}

# Start Ubuntu Desktop VNC server via the installed `start-ubuntu` script
function mbf::termux_ubuntu::start() {
    local start_bin
    start_bin="$(_mbf_termux_ubuntu_prefix)/bin/start-ubuntu"
    if [ ! -x "$start_bin" ] && ! mbf::is_dryrun; then
        mbf::log::error "Launcher not found: ${start_bin}. Run 'mbf termux_ubuntu install' first."
        return 1
    fi
    mbf::exec::run "$start_bin"
}

# Stop Ubuntu Desktop VNC server & helpers via the installed `stop-ubuntu` script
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
    local sdk="" vnc_port
    sdk="$(_mbf_termux_ubuntu_android_sdk || true)"
    vnc_port="$(_mbf_termux_ubuntu_vnc_port)"

    printf '\n=== Manual Actions on Android (100%% CH Play Compatible) ===\n'
    printf '1. Required Apps from Google Play Store (CH Play):\n'
    printf '   - Termux (if `pkg update` fails on a fresh install, run `termux-change-repo` once).\n'
    printf '   - AVNC (preferred VNC Viewer app — or RealVNC Viewer / bVNC).\n'
    printf '2. Required (Android 12+) — Disable Child Process Restrictions (Phantom Process Killer):\n'
    if [ -n "$sdk" ] && [ "$sdk" -ge 34 ]; then
        printf '   - Android 14+ (API %s):\n' "$sdk"
        printf '     Settings -> About phone/tablet -> Tap "Build number" 7 times (Developer options)\n'
        printf '     Settings -> System -> Developer options -> Enable "Disable child process restrictions"\n'
        printf '     Note: Keep Developer options ON (turning it OFF resets this setting); keep USB/Wireless debugging OFF.\n'
    elif [ -n "$sdk" ] && [ "$sdk" -ge 31 ]; then
        printf '   - Android 12-13 (API %s) via ADB from PC:\n' "$sdk"
        printf '     adb shell "/system/bin/device_config set_sync_disabled_for_tests persistent"\n'
        printf '     adb shell "/system/bin/device_config put activity_manager max_phantom_processes 2147483647"\n'
        printf '     adb shell settings put global settings_enable_monitor_phantom_procs false\n'
    else
        printf '   - Android 14+: Settings -> System -> Developer options -> Enable "Disable child process restrictions"\n'
        printf '     Note: Keep Developer options ON (turning it OFF resets this setting); keep USB/Wireless debugging OFF.\n'
        printf '   - Android 12-13 (ADB): adb shell "/system/bin/device_config put activity_manager max_phantom_processes 2147483647"\n'
    fi
    printf '3. Connect to Your Ubuntu Desktop:\n'
    printf '   - Start VNC: mbf termux_ubuntu start  (sets your VNC password on first run)\n'
    printf '   - Open your VNC Viewer app and connect to: 127.0.0.1:%s\n' "$vnc_port"
    printf '   - Stop VNC : mbf termux_ubuntu stop\n'
    if [ "$MBF_TERMUX_UBUNTU_USER" != "root" ]; then
        printf '4. Ubuntu Admin Tasks (Optional):\n'
        printf '   - For root maintenance, run: proot-distro login %s\n' "$MBF_TERMUX_UBUNTU_DISTRO"
        printf '   - Or set a password for sudo: proot-distro login %s -- passwd %s\n' "$MBF_TERMUX_UBUNTU_DISTRO" "$MBF_TERMUX_UBUNTU_USER"
    fi
    if [ "$MBF_TERMUX_UBUNTU_BIND_STORAGE" == "1" ] && [ ! -d "${HOME:-/tmp}/storage/shared" ]; then
        printf '5. Shared Storage (Requested via --bind-storage):\n'
        printf '   - Run `termux-setup-storage` in Termux to mount phone storage at /mnt/android-storage.\n'
    fi
    printf '6. Battery Optimization (Optional):\n'
    printf '   - Set Battery to "Unrestricted" for Termux if Android suspends your desktop in the background.\n\n'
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
        mbf::log::ok "Ubuntu Desktop ready! Run 'mbf termux_ubuntu start' to launch VNC."
    fi
    return 0
}

# Show concise installation status
function mbf::termux_ubuntu::status() {
    local pfx vnc_port
    pfx="$(_mbf_termux_ubuntu_prefix)"
    vnc_port="$(_mbf_termux_ubuntu_vnc_port)"
    printf 'Env     : %s\n' "$(mbf::system::env_type)"
    printf 'Distro  : %s (%s)\n' "$MBF_TERMUX_UBUNTU_DISTRO" "$(_mbf_termux_ubuntu_rootfs_installed && echo installed || echo missing)"
    printf 'Desktop : %s (user=%s, vnc=127.0.0.1:%s, geometry=%s, storage=%s)\n' \
        "$MBF_TERMUX_UBUNTU_DE" "$MBF_TERMUX_UBUNTU_USER" "$vnc_port" "$MBF_TERMUX_UBUNTU_GEOMETRY" "$MBF_TERMUX_UBUNTU_BIND_STORAGE"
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
    # Stop any running VNC/proot session first so `proot-distro remove` does not fail with "container is busy"
    if [ -x "${pfx}/bin/stop-ubuntu" ] && ! mbf::is_dryrun; then
        mbf::termux_ubuntu::stop >/dev/null 2>&1 || true
    fi

    mbf::exec::run rm -f \
        "${pfx}/bin/start-ubuntu" \
        "${pfx}/bin/stop-ubuntu" \
        "${pfx}/etc/pulse/default.pa.d/termux-ubuntu.pa" \
        "${pfx}/tmp/pulse-ubuntu.sock" \
        "${pfx}/tmp/termux-ubuntu.pid" \
        "${pfx}/tmp/termux-ubuntu.log" || return 1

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
                "mbf termux_ubuntu install [--dry-run] [...]" "Install Ubuntu Desktop + VNC (xfce|lxde, Firefox ESR)" \
                "mbf termux_ubuntu start [--dry-run]" "Start Ubuntu VNC server via start-ubuntu" \
                "mbf termux_ubuntu stop [--dry-run]" "Stop Ubuntu VNC server via stop-ubuntu" \
                "mbf termux_ubuntu status" "Show installation status" \
                "mbf termux_ubuntu manual" "Show manual Android steps & VNC connect guide" \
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
                compgen -W "--dry-run --de --user --display --geometry --bind-storage --purge" -- "$cur"
            fi
            return 0
            ;;
    esac

    local purge=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -n|--dry-run)   export MBF_DRYRUN=1 ;;
            --de)           shift; MBF_TERMUX_UBUNTU_DE="${1:-}" ;;
            --user)         shift; MBF_TERMUX_UBUNTU_USER="${1:-}" ;;
            --display)      shift; MBF_TERMUX_UBUNTU_DISPLAY="${1:-}" ;;
            --geometry)     shift; MBF_TERMUX_UBUNTU_GEOMETRY="${1:-}" ;;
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
