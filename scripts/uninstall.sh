#!/usr/bin/env bash
set -euo pipefail

PURGE_CONFIG=false
for arg in "$@"; do
    case "$arg" in
        --purge-config)
            PURGE_CONFIG=true
            ;;
        --help|-h)
            echo "Usage: sudo $0 [--purge-config]"
            echo "  --purge-config  Also remove /Library/Application Support/VoltGuard and /var/log/voltguardd.log"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            echo "Usage: sudo $0 [--purge-config]" >&2
            exit 2
            ;;
    esac
done

if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: uninstall.sh must be run with root privileges." >&2
    echo "Run: sudo $0 $*" >&2
    exit 1
fi

REAL_USER="${SUDO_USER:-}"
if [[ -z "${REAL_USER}" || "${REAL_USER}" == "root" ]]; then
    CONSOLE_USER="$(stat -f '%Su' /dev/console 2>/dev/null || true)"
    if [[ -n "${CONSOLE_USER}" && "${CONSOLE_USER}" != "root" && "${CONSOLE_USER}" != "loginwindow" ]]; then
        REAL_USER="${CONSOLE_USER}"
    fi
fi

REAL_UID=""
REAL_HOME=""
if [[ -n "${REAL_USER}" && "${REAL_USER}" != "root" ]]; then
    REAL_UID="$(id -u "${REAL_USER}")"
    REAL_HOME="$(dscl . -read "/Users/${REAL_USER}" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
    if [[ -z "${REAL_HOME}" ]]; then
        REAL_HOME="$(eval echo "~${REAL_USER}")"
    fi
fi

echo "==> VoltGuard Uninstaller"

if [[ -n "${REAL_USER}" && -n "${REAL_HOME}" ]]; then
    AGENT_PLIST="${REAL_HOME}/Library/LaunchAgents/com.voltguard.app.plist"
    if sudo -u "${REAL_USER}" test -f "${AGENT_PLIST}"; then
        echo "==> Stopping and removing LaunchAgent (${AGENT_PLIST})..."
        launchctl bootout "gui/${REAL_UID}" "${AGENT_PLIST}" 2>/dev/null || true
        sudo -u "${REAL_USER}" rm -f "${AGENT_PLIST}"
    fi
    if [[ -x "/Applications/VoltGuard.app/Contents/MacOS/VoltGuardApp" ]]; then
        echo "==> Unregistering Login Item (SMAppService) for ${REAL_USER}..."
        sudo -u "${REAL_USER}" /Applications/VoltGuard.app/Contents/MacOS/VoltGuardApp --unregister-login-item 2>/dev/null || true
    fi
fi

echo "==> Stopping VoltGuardApp if running..."
pkill -x VoltGuardApp 2>/dev/null || true

DAEMON_PLIST="/Library/LaunchDaemons/com.voltguard.daemon.plist"
echo "==> Stopping and unloading LaunchDaemon..."
launchctl bootout system "${DAEMON_PLIST}" 2>/dev/null || true
sleep 0.5
pkill -x voltguardd 2>/dev/null || true

SMC_RESET_OK=false
SMC_RESET_SKIPPED=false
if [[ -x /usr/local/bin/voltguardd ]]; then
    echo "==> Resetting charging hardware to Apple defaults..."
    if /usr/local/bin/voltguardd --reset; then
        SMC_RESET_OK=true
    else
        echo "Warning: Hardware reset returned non-zero status; retaining /usr/local/bin/voltguardd for recovery." >&2
    fi
else
    SMC_RESET_SKIPPED=true
    echo "Warning: /usr/local/bin/voltguardd not found; skipped hardware reset." >&2
fi

echo "==> Removing installed files..."
rm -f "${DAEMON_PLIST}"
if [[ "${SMC_RESET_OK}" == true || "${SMC_RESET_SKIPPED}" == true ]]; then
    rm -f /usr/local/bin/voltguardd
fi
rm -f /usr/local/bin/voltguard
rm -rf /Applications/VoltGuard.app
rm -f /var/run/voltguard.sock
# Clean up legacy shared-memory file from v1.3.0 and earlier
rm -f /var/run/voltguard.shm

if [[ "${PURGE_CONFIG}" == true ]]; then
    echo "==> Purging configuration and logs..."
    rm -rf "/Library/Application Support/VoltGuard"
    rm -f /var/log/voltguardd.log
else
    echo "    Kept config at /Library/Application Support/VoltGuard (use --purge-config to remove)"
fi

echo ""
if [[ "${SMC_RESET_OK}" == true ]]; then
    echo "==> VoltGuard has been uninstalled and Apple charging defaults verified."
elif [[ "${SMC_RESET_SKIPPED}" == true ]]; then
    echo "==> VoltGuard has been uninstalled (hardware reset was skipped because voltguardd was not present)."
else
    echo "==> VoltGuard files removed, EXCEPT /usr/local/bin/voltguardd was kept because hardware reset could not be verified." >&2
    echo "    Run: sudo /usr/local/bin/voltguardd --reset" >&2
    exit 1
fi
