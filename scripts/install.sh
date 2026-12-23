#!/usr/bin/env bash
set -euo pipefail

SKIP_BUILD=false
for arg in "$@"; do
    case "$arg" in
        --skip-build)
            SKIP_BUILD=true
            ;;
        --help|-h)
            echo "Usage: sudo $0 [--skip-build]"
            echo "  --skip-build  Use existing release binaries in .build/release without rebuilding"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            echo "Usage: sudo $0 [--skip-build]" >&2
            exit 2
            ;;
    esac
done

if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: install.sh must be run with root privileges." >&2
    echo "Run: sudo $0 $*" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Determine the real non-root desktop user so LaunchAgent and app launch stay owned by that user.
REAL_USER="${SUDO_USER:-}"
if [[ -z "${REAL_USER}" || "${REAL_USER}" == "root" ]]; then
    CONSOLE_USER="$(stat -f '%Su' /dev/console 2>/dev/null || true)"
    if [[ -n "${CONSOLE_USER}" && "${CONSOLE_USER}" != "root" && "${CONSOLE_USER}" != "loginwindow" ]]; then
        REAL_USER="${CONSOLE_USER}"
    fi
fi

REAL_UID=""
REAL_GROUP=""
REAL_HOME=""
if [[ -n "${REAL_USER}" && "${REAL_USER}" != "root" ]]; then
    REAL_UID="$(id -u "${REAL_USER}")"
    REAL_GROUP="$(id -gn "${REAL_USER}")"
    REAL_HOME="$(dscl . -read "/Users/${REAL_USER}" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
    if [[ -z "${REAL_HOME}" ]]; then
        REAL_HOME="$(eval echo "~${REAL_USER}")"
    fi
fi

echo "==> VoltGuard Installer"
echo "    Repo      : ${REPO_ROOT}"
echo "    Arch      : $(uname -m)"
echo "    User      : ${REAL_USER:-root (no desktop user detected)}"

BIN_DIR="${REPO_ROOT}/.build/release"
NEED_BUILD=false
if [[ "${SKIP_BUILD}" == false ]]; then
    if [[ ! -x "${BIN_DIR}/voltguardd" || ! -x "${BIN_DIR}/voltguard" || ! -x "${BIN_DIR}/VoltGuardApp" ]]; then
        NEED_BUILD=true
    else
        # Run incremental release build so binaries are always up-to-date unless --skip-build is explicitly passed.
        NEED_BUILD=true
    fi
fi

if [[ "${NEED_BUILD}" == true ]]; then
    echo "==> Building VoltGuard release binaries..."
    if [[ -n "${REAL_USER}" && "${REAL_USER}" != "root" ]]; then
        sudo -u "${REAL_USER}" bash -c "cd \"${REPO_ROOT}\" && swift build -c release"
    else
        (cd "${REPO_ROOT}" && swift build -c release)
    fi
fi

for bin in voltguardd voltguard VoltGuardApp; do
    if [[ ! -x "${BIN_DIR}/${bin}" ]]; then
        echo "Error: Expected release binary not found: ${BIN_DIR}/${bin}" >&2
        exit 1
    fi
done

echo "==> Installing CLI and Daemon binaries to /usr/local/bin..."
mkdir -p /usr/local/bin
install -m 0755 -o root -g wheel "${BIN_DIR}/voltguardd" /usr/local/bin/voltguardd
install -m 0755 -o root -g wheel "${BIN_DIR}/voltguard" /usr/local/bin/voltguard

echo "==> Creating /Applications/VoltGuard.app bundle..."
APP_BUNDLE="/Applications/VoltGuard.app"
EXISTING_INSTALL=false
if [[ -f "/Library/Application Support/VoltGuard/config.json" ]]; then
    EXISTING_INSTALL=true
fi

APP_VERSION="$(sed -n 's/.*public static let version = "\([^"]*\)".*/\1/p' "${REPO_ROOT}/Sources/VoltGuardCore/Models.swift" | head -n 1)"
APP_VERSION="${APP_VERSION:-1.3.0}"
BUILD_NUMBER="$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 1)"

ICON_SRC="${REPO_ROOT}/Resources/VoltGuard.icns"
if [[ ! -f "${ICON_SRC}" && -x "${REPO_ROOT}/scripts/generate-icon.swift" ]]; then
    echo "==> Generating VoltGuard.icns app icon..."
    if [[ -n "${REAL_USER}" && "${REAL_USER}" != "root" ]]; then
        sudo -u "${REAL_USER}" swift "${REPO_ROOT}/scripts/generate-icon.swift" "${ICON_SRC}" || true
    else
        swift "${REPO_ROOT}/scripts/generate-icon.swift" "${ICON_SRC}" || true
    fi
fi

if [[ -n "${REAL_UID}" ]]; then
    echo "==> Stopping existing VoltGuard menu bar app before updating bundle..."
    pkill -u "${REAL_UID}" -x VoltGuardApp 2>/dev/null || true
    sleep 0.2
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
install -m 0755 "${BIN_DIR}/VoltGuardApp" "${APP_BUNDLE}/Contents/MacOS/VoltGuardApp"
if [[ -f "${ICON_SRC}" ]]; then
    install -m 0644 "${ICON_SRC}" "${APP_BUNDLE}/Contents/Resources/VoltGuard.icns"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>VoltGuard</string>
    <key>CFBundleExecutable</key>
    <string>VoltGuardApp</string>
    <key>CFBundleIconFile</key>
    <string>VoltGuard</string>
    <key>CFBundleIdentifier</key>
    <string>com.voltguard.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>VoltGuard</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 VoltGuard Contributors. MIT License.</string>
    <key>NSUserNotificationAlertStyle</key>
    <string>alert</string>
</dict>
</plist>
EOF

CODESIGN_ID="${VOLTGUARD_CODESIGN_IDENTITY:--}"
echo "==> Signing /Applications/VoltGuard.app (identity: ${CODESIGN_ID})..."
if [[ "${CODESIGN_ID}" == "-" ]]; then
    codesign -s - --force --deep "${APP_BUNDLE}"
else
    codesign -s "${CODESIGN_ID}" --force --deep --options runtime --timestamp "${APP_BUNDLE}"
    codesign -s "${CODESIGN_ID}" --force --options runtime --timestamp /usr/local/bin/voltguardd
    codesign -s "${CODESIGN_ID}" --force --options runtime --timestamp /usr/local/bin/voltguard
fi
chmod -R a+rX "${APP_BUNDLE}"

echo "==> Preparing support and log directories..."
mkdir -p "/Library/Application Support/VoltGuard"
chmod 0755 "/Library/Application Support/VoltGuard"
touch /var/log/voltguardd.log
chmod 0644 /var/log/voltguardd.log

DAEMON_PLIST="/Library/LaunchDaemons/com.voltguard.daemon.plist"
echo "==> Installing LaunchDaemon (${DAEMON_PLIST})..."
cat > "${DAEMON_PLIST}" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.voltguard.daemon</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/local/bin/voltguardd</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>/var/log/voltguardd.log</string>
    <key>StandardErrorPath</key>
    <string>/var/log/voltguardd.log</string>
</dict>
</plist>
EOF
chown root:wheel "${DAEMON_PLIST}"
chmod 0644 "${DAEMON_PLIST}"

echo "==> Bootstrapping voltguardd LaunchDaemon..."
launchctl bootout system "${DAEMON_PLIST}" 2>/dev/null || true
sleep 0.5
launchctl bootstrap system "${DAEMON_PLIST}"

if [[ -n "${REAL_USER}" && -n "${REAL_HOME}" && -d "${REAL_HOME}" ]]; then
    AGENTS_DIR="${REAL_HOME}/Library/LaunchAgents"
    AGENT_PLIST="${AGENTS_DIR}/com.voltguard.app.plist"

    echo "==> Starting VoltGuard menu bar app for ${REAL_USER} (uid ${REAL_UID})..."
    pkill -u "${REAL_UID}" -x VoltGuardApp 2>/dev/null || true

    # Preserve Launch at Login opt-out or SMAppService migration on reinstalls:
    # only install/refresh the legacy LaunchAgent on fresh installs or if already present.
    if [[ "${EXISTING_INSTALL}" == false ]] || sudo -u "${REAL_USER}" test -f "${AGENT_PLIST}"; then
        echo "==> Installing LaunchAgent for user ${REAL_USER} (${AGENT_PLIST})..."
        # Perform all per-user LaunchAgents file operations as the target user (never write/chown in user home as root).
        sudo -u "${REAL_USER}" /bin/bash -c '
            set -euo pipefail
            umask 022
            mkdir -p "$1"
            rm -f "$2"
            cat > "$2"
        ' _ "${AGENTS_DIR}" "${AGENT_PLIST}" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.voltguard.app</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Applications/VoltGuard.app/Contents/MacOS/VoltGuardApp</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
</dict>
</plist>
EOF

        launchctl bootout "gui/${REAL_UID}" "${AGENT_PLIST}" 2>/dev/null || true
        sleep 0.3
        if ! launchctl bootstrap "gui/${REAL_UID}" "${AGENT_PLIST}" 2>/dev/null; then
            echo "    (GUI launchd bootstrap skipped or unavailable; launching app via open as ${REAL_USER})"
            sudo -u "${REAL_USER}" open -a "${APP_BUNDLE}" 2>/dev/null || true
        fi
    else
        echo "    (Preserving user's Launch at Login preference; launching /Applications/VoltGuard.app)"
        sudo -u "${REAL_USER}" open -a "${APP_BUNDLE}" 2>/dev/null || true
    fi
else
    echo "Warning: Could not determine non-root desktop user; skipping LaunchAgent installation." >&2
fi

echo ""
echo "==> VoltGuard installation complete!"
echo "    Daemon : /usr/local/bin/voltguardd (LaunchDaemon: com.voltguard.daemon)"
echo "    CLI    : /usr/local/bin/voltguard"
echo "    App    : /Applications/VoltGuard.app"
echo "    Logs   : /var/log/voltguardd.log"
echo "    Verify : voltguard status"
