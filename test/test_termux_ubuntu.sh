#!/usr/bin/env bash
# ==============================================================================
# Verification & Automated Test Suite for mbf-plugin-termux-ubuntu
# Runs syntax check, mbf doctor, optional ShellCheck, and unit tests
# (every test_* function runs in both Standard and Strict mbf::strict modes).
# ==============================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN_FILE="${REPO_ROOT}/plugins/termux_ubuntu.sh"
MBF_HOME="${MBF_HOME:-${HOME}/.mbf}"
export MBF_HOME
export MBF_PLUGIN_PATH="${REPO_ROOT}/plugins"

# 1. Static checks before running unit tests
bash -n "$PLUGIN_FILE" || exit 1
bash "${MBF_HOME}/bin/mbf" doctor "$PLUGIN_FILE" || exit 1
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -S warning -x -e SC1091 "$PLUGIN_FILE" || exit 1
fi

# shellcheck disable=SC1091
source "${MBF_HOME}/test/test_helper.sh"
# shellcheck disable=SC1091
source "${MBF_HOME}/framework.sh"
mbf::use log exec system config termux_ubuntu

function setup() {
    mbf::exec::tmpdir TEST_WORK
    export MBF_TERMUX_UBUNTU_PREFIX="${TEST_WORK}/usr"
    export MBF_DRYRUN=0
    export MBF_YES=0
    mkdir -p "${TEST_WORK}/usr/bin"
}

function test_validation_and_preflight() {
    export MBF_ENV_TYPE_OVERRIDE="linux"
    local rc=0
    mbf::termux_ubuntu::preflight >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "Non-Termux should fail without dry-run"

    MBF_DRYRUN=1
    rc=0; mbf::termux_ubuntu::preflight >/dev/null 2>&1 || rc=$?
    assert_eq "0" "$rc" "Non-Termux should pass in dry-run"

    MBF_TERMUX_UBUNTU_DE="lxqt"
    rc=0; mbf::termux_ubuntu::preflight >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "Removed lxqt DE should fail"
    MBF_TERMUX_UBUNTU_DE="xfce"

    MBF_TERMUX_UBUNTU_GEOMETRY="notageometry"
    rc=0; mbf::termux_ubuntu::preflight >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "Invalid geometry should fail"
    MBF_TERMUX_UBUNTU_GEOMETRY="1280x720"

    MBF_TERMUX_UBUNTU_USER="Bad User!"
    rc=0; mbf::termux_ubuntu::preflight >/dev/null 2>&1 || rc=$?
    assert_eq "1" "$rc" "Invalid username should fail"
}

function test_dryrun_install_no_mutations_and_manual_steps() {
    export MBF_ENV_TYPE_OVERRIDE="linux"
    export MBF_DRYRUN=1
    mock_cmd "pkg" 0
    mock_cmd "proot-distro" 0

    local out
    out="$(mbf::termux_ubuntu::install 2>&1)"
    assert_contains "$out" "[DRYRUN]"
    assert_contains "$out" "de=xfce"
    assert_contains "$out" "tango-icon-theme"
    assert_contains "$out" "tigervnc"
    assert_contains "$out" "firefox-esr"
    assert_not_contains "$out" "low-process"
    assert_contains "$out" "vnc=127.0.0.1:5901"
    assert_contains "$out" "bind_storage=0"
    assert_contains "$out" "Google Play Store (CH Play)"
    assert_contains "$out" "127.0.0.1:5901"
    assert_contains "$out" "Required (Android 12+) — Disable Child Process Restrictions"
    assert_not_called_with "pkg"
    assert_not_called_with "proot-distro" "install"
    assert_not_called_with "proot-distro" "login"
    assert_eq "no" "$([ -f "${TEST_WORK}/usr/bin/start-ubuntu" ] && echo yes || echo no)"
    assert_eq "no" "$([ -f "${TEST_WORK}/usr/bin/stop-ubuntu" ] && echo yes || echo no)"
}

function test_hardened_vnc_audio_launchers_and_ubuntu_provisioning() {
    export MBF_ENV_TYPE_OVERRIDE="termux"
    mock_cmd "pkg" 0
    mock_cmd "proot-distro" 0

    mbf::termux_ubuntu::install_deps >/dev/null 2>&1
    assert_called_with "pkg" "install -y proot-distro pulseaudio"
    assert_not_called_with "pkg" "termux-x11"

    # Hardened PulseAudio: UNIX socket (no TCP 127.0.0.1:4713)
    mbf::termux_ubuntu::setup_audio >/dev/null 2>&1
    local pa="${TEST_WORK}/usr/etc/pulse/default.pa.d/termux-ubuntu.pa"
    assert_file_exists "$pa"
    assert_contains "$(cat "$pa")" "module-native-protocol-unix"
    assert_not_contains "$(cat "$pa")" "module-native-protocol-tcp"

    # Verify pinned Mozilla GPG key fingerprint, no NOPASSWD, no Firefox process-limit policy,
    # live dpkg progress bar, and skipping slow papirus-icon-theme
    assert_contains "$(cat "$PLUGIN_FILE")" "35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3"
    assert_not_contains "$(cat "$PLUGIN_FILE")" "NOPASSWD: ALL"
    assert_not_contains "$(cat "$PLUGIN_FILE")" "dom.ipc.processCount"
    assert_contains "$(cat "$PLUGIN_FILE")" "Dpkg::Progress-Fancy=1"
    assert_contains "$(cat "$PLUGIN_FILE")" "--no-install-recommends"
    assert_contains "$(cat "$PLUGIN_FILE")" "tigervnc-tools"
    assert_contains "$(cat "$PLUGIN_FILE")" "papirus-icon-theme-"

    mbf::termux_ubuntu::setup_ubuntu >/dev/null 2>&1
    assert_called_with "proot-distro" "install ubuntu"
    assert_called_with "proot-distro" "login ubuntu --user root --shared-tmp"

    # Idempotency via `proot-distro list` table format (`| Ubuntu | ubuntu | * |`)
    : > "$MBF_MOCK_LOG"
    mock_cmd "proot-distro" 0 "| Ubuntu | ubuntu | * |"
    mbf::termux_ubuntu::setup_ubuntu >/dev/null 2>&1
    assert_not_called_with "proot-distro" "install ubuntu"

    # Also verify newer `containers/<distro>/rootfs` layout & XDG `~/.config/tigervnc`
    assert_contains "$(cat "$PLUGIN_FILE")" ".config/tigervnc/xstartup"
    assert_contains "$(cat "$PLUGIN_FILE")" "containers/\${MBF_TERMUX_UBUNTU_DISTRO}/rootfs"

    # Hardened VNC start-ubuntu & stop-ubuntu: localhost-only VNC, UNIX audio socket, no pkill -f
    mbf::termux_ubuntu::install_launchers >/dev/null 2>&1
    local start_bin="${TEST_WORK}/usr/bin/start-ubuntu"
    local stop_bin="${TEST_WORK}/usr/bin/stop-ubuntu"
    assert_file_exists "$start_bin"
    assert_file_exists "$stop_bin"
    local start_code stop_code
    start_code="$(grep -v '^[[:space:]]*#' "$start_bin")"
    stop_code="$(grep -v '^[[:space:]]*#' "$stop_bin")"
    assert_contains "$start_code" "Xtigervnc"
    assert_contains "$start_code" ".config/tigervnc/passwd"
    assert_contains "$start_code" "-localhost yes"
    assert_contains "$start_code" "-SecurityTypes VncAuth"
    assert_contains "$start_code" "PULSE_SERVER=\"unix:/tmp/pulse-ubuntu.sock\""
    assert_contains "$start_code" "MOZ_FAKE_NO_SANDBOX=1"
    assert_not_contains "$start_code" "MOZ_DISABLE_CONTENT_SANDBOX"
    assert_not_contains "$start_code" "pkill -f"
    assert_not_contains "$stop_code" "pkill -f"
    assert_contains "$stop_code" "termux-ubuntu.pid"
    bash -n "$start_bin"
    bash -n "$stop_bin"

    # Controlled via `mbf termux_ubuntu start` and `mbf termux_ubuntu stop`
    MBF_DRYRUN=1
    assert_contains "$(mbf::termux_ubuntu::cli start 2>&1)" "start-ubuntu"
    assert_contains "$(mbf::termux_ubuntu::cli stop 2>&1)" "stop-ubuntu"
    MBF_DRYRUN=0
    assert_contains "$(mbf::termux_ubuntu::cli stop 2>&1)" "[stop-ubuntu] Stopped Ubuntu Desktop VNC"
}

function test_manual_steps_android_sdk_detection() {
    mock_cmd "getprop" 0 "34"
    local out34
    out34="$(mbf::termux_ubuntu::manual_steps)"
    assert_contains "$out34" "Google Play Store (CH Play)"
    assert_contains "$out34" "127.0.0.1:5901"
    assert_contains "$out34" "Android 14+ (API 34)"

    mock_cmd "getprop" 0 "33"
    assert_contains "$(mbf::termux_ubuntu::manual_steps)" "Android 12-13 (API 33)"
}

function test_status_uninstall_and_cli() {
    export MBF_ENV_TYPE_OVERRIDE="termux"
    mock_cmd "proot-distro" 0 "  * Ubuntu  < ubuntu >  [installed]"

    mbf::termux_ubuntu::setup_audio >/dev/null 2>&1
    mbf::termux_ubuntu::install_launchers >/dev/null 2>&1

    local st
    st="$(mbf::termux_ubuntu::status)"
    assert_contains "$st" "Distro  : ubuntu (installed)"
    assert_contains "$st" "Desktop : xfce"
    assert_contains "$st" "vnc=127.0.0.1:5901"
    assert_contains "$st" "storage=0"
    assert_contains "$st" "Audio   : configured"
    assert_contains "$st" "Start   :"
    assert_contains "$st" "Stop    :"

    # Dry-run uninstall keeps both start-ubuntu and stop-ubuntu
    MBF_DRYRUN=1
    mbf::termux_ubuntu::uninstall --purge >/dev/null 2>&1
    assert_file_exists "${TEST_WORK}/usr/bin/start-ubuntu"
    assert_file_exists "${TEST_WORK}/usr/bin/stop-ubuntu"
    assert_not_called_with "proot-distro" "remove"

    # Real uninstall removes both start-ubuntu and stop-ubuntu
    MBF_DRYRUN=0
    MBF_YES=1
    mbf::termux_ubuntu::uninstall --purge >/dev/null 2>&1
    assert_eq "no" "$([ -f "${TEST_WORK}/usr/bin/start-ubuntu" ] && echo yes || echo no)"
    assert_eq "no" "$([ -f "${TEST_WORK}/usr/bin/stop-ubuntu" ] && echo yes || echo no)"
    assert_called_with "proot-distro" "remove ubuntu"

    # CLI helper, completion, and dry-run dispatch with --geometry & --bind-storage
    local helper_out
    helper_out="$(mbf::termux_ubuntu::cli --helper)"
    assert_contains "$helper_out" "mbf termux_ubuntu start"
    assert_contains "$helper_out" "mbf termux_ubuntu stop"
    assert_contains "$(mbf::termux_ubuntu::cli --complete 2 mbf termux_ubuntu "")" "start"
    assert_contains "$(mbf::termux_ubuntu::cli --complete 3 mbf termux_ubuntu install "")" "--geometry"
    export MBF_ENV_TYPE_OVERRIDE="linux"
    assert_contains "$(mbf::termux_ubuntu::cli install --dry-run --de lxde --geometry 1920x1080 --bind-storage 2>&1)" "geometry=1920x1080"
}

run_test_suite "Plugin: termux_ubuntu"
