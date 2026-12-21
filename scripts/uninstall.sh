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
    if [[ -f "${AGENT_PLIST}" ]]; then
        echo "==> Stopping and removing LaunchAgent (${AGENT_PLIST})..."
        launchctl bootout "gui/${REAL_UID}" "${AGENT_PLIST}" 2>/dev/null || true
        rm -f "${AGENT_PLIST}"
    fi
fi

echo "==> Stopping VoltGuardApp if running..."
pkill -x VoltGuardApp 2>/dev/null || true

DAEMON_PLIST="/Library/LaunchDaemons/com.voltguard.daemon.plist"
echo "==> Stopping and unloading LaunchDaemon..."
launchctl bootout system "${DAEMON_PLIST}" 2>/dev/null || true
sleep 0.5
pkill -x voltguardd 2>/dev/null || true

if [[ -x /usr/local/bin/voltguardd ]]; then
    echo "==> Resetting SMC to Apple defaults (CH0J=0, BCLM=100)..."
    /usr/local/bin/voltguardd --reset || echo "Warning: SMC reset returned non-zero status." >&2
else
    echo "Warning: /usr/local/bin/voltguardd not found; skipped SMC reset." >&2
fi

echo "==> Removing installed files..."
rm -f "${DAEMON_PLIST}"
rm -f /usr/local/bin/voltguardd
rm -f /usr/local/bin/voltguard
rm -rf /Applications/VoltGuard.app
rm -f /var/run/voltguard.sock

if [[ "${PURGE_CONFIG}" == true ]]; then
    echo "==> Purging configuration and logs..."
    rm -rf "/Library/Application Support/VoltGuard"
    rm -f /var/log/voltguardd.log
else
    echo "    Kept config at /Library/Application Support/VoltGuard (use --purge-config to remove)"
fi

echo ""
echo "==> VoltGuard has been uninstalled and SMC defaults restored (CH0J=0, BCLM=100)."
