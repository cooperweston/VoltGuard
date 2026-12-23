#!/usr/bin/env bash
set -euo pipefail

VERSION=""
OUTPUT_DIR="dist"
SKIP_BUILD=false
BIN_DIR=""
ALLOW_VERSION_MISMATCH=false
NOTARIZE=false
TARGET_ARCH="$(uname -m)"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            VERSION="${2:-}"
            shift 2
            ;;
        --output-dir)
            OUTPUT_DIR="${2:-}"
            shift 2
            ;;
        --arch)
            TARGET_ARCH="${2:-}"
            shift 2
            ;;
        --skip-build)
            SKIP_BUILD=true
            shift
            ;;
        --bin-dir)
            BIN_DIR="${2:-}"
            shift 2
            ;;
        --allow-version-mismatch)
            ALLOW_VERSION_MISMATCH=true
            shift
            ;;
        --notarize)
            NOTARIZE=true
            shift
            ;;
        --help|-h)
            echo "Usage: $0 [--version <ver>] [--arch <x86_64|arm64|universal>] [--output-dir <dir>] [--skip-build] [--bin-dir <dir>] [--allow-version-mismatch] [--notarize]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 2
            ;;
    esac
done

if [[ "${TARGET_ARCH}" != "x86_64" && "${TARGET_ARCH}" != "arm64" && "${TARGET_ARCH}" != "universal" ]]; then
    echo "Error: Unsupported --arch '${TARGET_ARCH}' (expected x86_64, arm64, or universal)." >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SOURCE_VERSION="$(sed -n 's/.*public static let version = "\([^"]*\)".*/\1/p' "${REPO_ROOT}/Sources/VoltGuardCore/Models.swift" | head -n 1)"
if [[ -z "${SOURCE_VERSION}" ]]; then
    echo "Error: Could not determine VoltGuardPaths.version from Sources/VoltGuardCore/Models.swift." >&2
    exit 1
fi

if [[ -z "${VERSION}" ]]; then
    VERSION="${SOURCE_VERSION}"
fi
VERSION="${VERSION#v}"
if [[ -z "${VERSION}" ]]; then
    echo "Error: Could not determine release version." >&2
    exit 1
fi

if [[ "${ALLOW_VERSION_MISMATCH}" == false && "${VERSION}" != "${SOURCE_VERSION}" ]]; then
    echo "Error: Release version (${VERSION}) does not match VoltGuardPaths.version (${SOURCE_VERSION}) in Sources/VoltGuardCore/Models.swift." >&2
    echo "       Update Models.swift to ${VERSION} (or pass --allow-version-mismatch for a dry-run build)." >&2
    exit 1
fi

BUILD_NUMBER="$(git -C "${REPO_ROOT}" rev-list --count HEAD 2>/dev/null || echo 1)"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/voltguard-release.XXXXXX")"
cleanup() {
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

HOST_ARCH="$(uname -m)"

if [[ "${SKIP_BUILD}" == false ]]; then
    if [[ "${TARGET_ARCH}" == "universal" ]]; then
        echo "==> Building VoltGuard universal (x86_64 + arm64) release binaries..."
        (cd "${REPO_ROOT}" && swift build -c release --arch x86_64)
        (cd "${REPO_ROOT}" && swift build -c release --arch arm64)
        X86_BIN_DIR="$(cd "${REPO_ROOT}" && swift build -c release --arch x86_64 --show-bin-path)"
        ARM_BIN_DIR="$(cd "${REPO_ROOT}" && swift build -c release --arch arm64 --show-bin-path)"
        BIN_DIR="${WORK_DIR}/universal-bin"
        mkdir -p "${BIN_DIR}"
        for bin in voltguardd voltguard VoltGuardApp; do
            lipo -create -output "${BIN_DIR}/${bin}" "${X86_BIN_DIR}/${bin}" "${ARM_BIN_DIR}/${bin}"
            chmod 0755 "${BIN_DIR}/${bin}"
        done
    else
        echo "==> Building VoltGuard ${TARGET_ARCH} release binaries..."
        (cd "${REPO_ROOT}" && swift build -c release --arch "${TARGET_ARCH}")
    fi
fi

if [[ -z "${BIN_DIR}" ]]; then
    if [[ "${TARGET_ARCH}" == "universal" ]]; then
        X86_BIN_DIR="$(cd "${REPO_ROOT}" && swift build -c release --arch x86_64 --show-bin-path)"
        ARM_BIN_DIR="$(cd "${REPO_ROOT}" && swift build -c release --arch arm64 --show-bin-path)"
        BIN_DIR="${WORK_DIR}/universal-bin"
        mkdir -p "${BIN_DIR}"
        for bin in voltguardd voltguard VoltGuardApp; do
            lipo -create -output "${BIN_DIR}/${bin}" "${X86_BIN_DIR}/${bin}" "${ARM_BIN_DIR}/${bin}"
            chmod 0755 "${BIN_DIR}/${bin}"
        done
    else
        BIN_DIR="$(cd "${REPO_ROOT}" && swift build -c release --arch "${TARGET_ARCH}" --show-bin-path)"
    fi
fi

for bin in voltguardd voltguard VoltGuardApp; do
    if [[ ! -x "${BIN_DIR}/${bin}" ]]; then
        echo "Error: Expected release binary not found: ${BIN_DIR}/${bin}" >&2
        exit 1
    fi
    ARCHS="$(lipo -archs "${BIN_DIR}/${bin}")"
    if [[ "${TARGET_ARCH}" == "universal" ]]; then
        if [[ " ${ARCHS} " != *" x86_64 "* || " ${ARCHS} " != *" arm64 "* ]]; then
            echo "Error: Binary ${bin} does not contain both x86_64 and arm64 slices (found: ${ARCHS})." >&2
            exit 1
        fi
    else
        if [[ " ${ARCHS} " != *" ${TARGET_ARCH} "* ]]; then
            echo "Error: Binary ${bin} does not contain ${TARGET_ARCH} slice (found: ${ARCHS})." >&2
            exit 1
        fi
    fi
done

if [[ "${ALLOW_VERSION_MISMATCH}" == false ]]; then
    if [[ "${TARGET_ARCH}" == "universal" || "${TARGET_ARCH}" == "${HOST_ARCH}" ]]; then
        DAEMON_REPORTED_VER="$("${BIN_DIR}/voltguardd" --version | awk '{print $2}')"
        CLI_REPORTED_VER="$("${BIN_DIR}/voltguard" --version | awk '{print $2}')"
        if [[ "${DAEMON_REPORTED_VER}" != "${VERSION}" ]]; then
            echo "Error: Compiled voltguardd reports version '${DAEMON_REPORTED_VER}', expected '${VERSION}'." >&2
            exit 1
        fi
        if [[ "${CLI_REPORTED_VER}" != "${VERSION}" ]]; then
            echo "Error: Compiled voltguard CLI reports version '${CLI_REPORTED_VER}', expected '${VERSION}'." >&2
            exit 1
        fi
    else
        echo "==> Skipping binary --version execution check (cross-built ${TARGET_ARCH} on ${HOST_ARCH} host)."
    fi
fi

if [[ "${OUTPUT_DIR}" != /* ]]; then
    OUTPUT_DIR="${REPO_ROOT}/${OUTPUT_DIR}"
fi
mkdir -p "${OUTPUT_DIR}"

echo "==> Packaging VoltGuard v${VERSION} (build ${BUILD_NUMBER}) for ${TARGET_ARCH}..."

# 1. Assemble VoltGuard.app bundle
APP_BUNDLE="${WORK_DIR}/VoltGuard.app"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
install -m 0755 "${BIN_DIR}/VoltGuardApp" "${APP_BUNDLE}/Contents/MacOS/VoltGuardApp"

ICON_SRC="${REPO_ROOT}/Resources/VoltGuard.icns"
if [[ ! -f "${ICON_SRC}" && -x "${REPO_ROOT}/scripts/generate-icon.swift" ]]; then
    echo "==> Generating VoltGuard.icns..."
    swift "${REPO_ROOT}/scripts/generate-icon.swift" "${WORK_DIR}/VoltGuard.icns"
    ICON_SRC="${WORK_DIR}/VoltGuard.icns"
fi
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
    <string>${VERSION}</string>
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

BUNDLE_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Contents/Info.plist")"
if [[ "${BUNDLE_VER}" != "${VERSION}" ]]; then
    echo "Error: VoltGuard.app CFBundleShortVersionString is '${BUNDLE_VER}', expected '${VERSION}'." >&2
    exit 1
fi

CODESIGN_ID="${VOLTGUARD_CODESIGN_IDENTITY:--}"
INSTALLER_ID="${VOLTGUARD_INSTALLER_IDENTITY:-}"

if [[ "${NOTARIZE}" == true ]]; then
    if [[ "${CODESIGN_ID}" == "-" || -z "${INSTALLER_ID}" ]]; then
        echo "Error: --notarize requires VOLTGUARD_CODESIGN_IDENTITY (non-ad-hoc) and VOLTGUARD_INSTALLER_IDENTITY." >&2
        exit 1
    fi
    if [[ -z "${APPLE_NOTARY_PROFILE:-}" ]]; then
        if [[ -z "${APPLE_NOTARY_KEY_PATH:-}" || -z "${APPLE_NOTARY_KEY_ID:-}" || -z "${APPLE_NOTARY_ISSUER_ID:-}" ]]; then
            echo "Error: --notarize requires APPLE_NOTARY_PROFILE or APPLE_NOTARY_KEY_PATH + APPLE_NOTARY_KEY_ID + APPLE_NOTARY_ISSUER_ID." >&2
            exit 1
        fi
    fi
fi

# Stage daemon and CLI binaries before signing so .build/release is never mutated in place.
SIGNED_BIN_DIR="${WORK_DIR}/signed-bin"
mkdir -p "${SIGNED_BIN_DIR}"
install -m 0755 "${BIN_DIR}/voltguardd" "${SIGNED_BIN_DIR}/voltguardd"
install -m 0755 "${BIN_DIR}/voltguard" "${SIGNED_BIN_DIR}/voltguard"

echo "==> Signing VoltGuard.app, voltguardd, and voltguard (identity: ${CODESIGN_ID})..."
if [[ "${CODESIGN_ID}" == "-" ]]; then
    codesign -s - --force --deep "${APP_BUNDLE}"
    codesign -s - --force "${SIGNED_BIN_DIR}/voltguardd"
    codesign -s - --force "${SIGNED_BIN_DIR}/voltguard"
else
    codesign -s "${CODESIGN_ID}" --force --deep --options runtime --timestamp "${APP_BUNDLE}"
    codesign -s "${CODESIGN_ID}" --force --options runtime --timestamp "${SIGNED_BIN_DIR}/voltguardd"
    codesign -s "${CODESIGN_ID}" --force --options runtime --timestamp "${SIGNED_BIN_DIR}/voltguard"
fi
codesign --verify --strict --deep "${APP_BUNDLE}"
codesign --verify --strict "${SIGNED_BIN_DIR}/voltguardd" "${SIGNED_BIN_DIR}/voltguard"

# 2. Build .tar.gz archive
TAR_STAGE="${WORK_DIR}/tarball/VoltGuard-${VERSION}-${TARGET_ARCH}"
mkdir -p "${TAR_STAGE}/bin"
install -m 0755 "${SIGNED_BIN_DIR}/voltguardd" "${TAR_STAGE}/bin/voltguardd"
install -m 0755 "${SIGNED_BIN_DIR}/voltguard" "${TAR_STAGE}/bin/voltguard"
cp -R "${APP_BUNDLE}" "${TAR_STAGE}/VoltGuard.app"
install -m 0755 "${REPO_ROOT}/scripts/uninstall.sh" "${TAR_STAGE}/uninstall.sh"
install -m 0644 "${REPO_ROOT}/LICENSE" "${TAR_STAGE}/LICENSE"
install -m 0644 "${REPO_ROOT}/README.md" "${TAR_STAGE}/README.md"

TAR_NAME="VoltGuard-${VERSION}-${TARGET_ARCH}.tar.gz"
echo "==> Creating ${TAR_NAME}..."
COPYFILE_DISABLE=1 tar -czf "${OUTPUT_DIR}/${TAR_NAME}" -C "${WORK_DIR}/tarball" "VoltGuard-${VERSION}-${TARGET_ARCH}"

# 3. Build .pkg installer
PKG_ROOT="${WORK_DIR}/pkg-root"
PKG_SCRIPTS="${WORK_DIR}/pkg-scripts"
mkdir -p "${PKG_ROOT}/usr/local/bin" \
         "${PKG_ROOT}/Applications" \
         "${PKG_ROOT}/Library/LaunchDaemons" \
         "${PKG_SCRIPTS}"

install -m 0755 "${SIGNED_BIN_DIR}/voltguardd" "${PKG_ROOT}/usr/local/bin/voltguardd"
install -m 0755 "${SIGNED_BIN_DIR}/voltguard" "${PKG_ROOT}/usr/local/bin/voltguard"
cp -R "${APP_BUNDLE}" "${PKG_ROOT}/Applications/VoltGuard.app"

cat > "${PKG_ROOT}/Library/LaunchDaemons/com.voltguard.daemon.plist" <<'EOF'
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
chmod 0644 "${PKG_ROOT}/Library/LaunchDaemons/com.voltguard.daemon.plist"

cat > "${PKG_SCRIPTS}/preinstall" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

CONSOLE_USER="$(stat -f '%Su' /dev/console 2>/dev/null || true)"
if [[ -n "${CONSOLE_USER}" && "${CONSOLE_USER}" != "root" && "${CONSOLE_USER}" != "loginwindow" ]]; then
    REAL_UID="$(id -u "${CONSOLE_USER}" 2>/dev/null || true)"
    if [[ -n "${REAL_UID}" ]]; then
        pkill -u "${REAL_UID}" -x VoltGuardApp 2>/dev/null || true
    fi
fi

exit 0
EOF
chmod 0755 "${PKG_SCRIPTS}/preinstall"

cat > "${PKG_SCRIPTS}/postinstall" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

chown root:wheel /usr/local/bin/voltguardd /usr/local/bin/voltguard
chmod 0755 /usr/local/bin/voltguardd /usr/local/bin/voltguard

DAEMON_PLIST="/Library/LaunchDaemons/com.voltguard.daemon.plist"
chown root:wheel "${DAEMON_PLIST}"
chmod 0644 "${DAEMON_PLIST}"
chmod -R a+rX /Applications/VoltGuard.app

EXISTING_INSTALL=false
if [[ -f "/Library/Application Support/VoltGuard/config.json" ]]; then
    EXISTING_INSTALL=true
fi

mkdir -p "/Library/Application Support/VoltGuard"
chmod 0755 "/Library/Application Support/VoltGuard"
touch /var/log/voltguardd.log
chmod 0644 /var/log/voltguardd.log

launchctl bootout system "${DAEMON_PLIST}" 2>/dev/null || true
sleep 0.5
launchctl bootstrap system "${DAEMON_PLIST}"

CONSOLE_USER="$(stat -f '%Su' /dev/console 2>/dev/null || true)"
if [[ -n "${CONSOLE_USER}" && "${CONSOLE_USER}" != "root" && "${CONSOLE_USER}" != "loginwindow" ]]; then
    REAL_UID="$(id -u "${CONSOLE_USER}")"
    REAL_GROUP="$(id -gn "${CONSOLE_USER}")"
    REAL_HOME="$(dscl . -read "/Users/${CONSOLE_USER}" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"

    if [[ -n "${REAL_HOME}" && -d "${REAL_HOME}" ]]; then
        AGENTS_DIR="${REAL_HOME}/Library/LaunchAgents"
        AGENT_PLIST="${AGENTS_DIR}/com.voltguard.app.plist"

        pkill -u "${REAL_UID}" -x VoltGuardApp 2>/dev/null || true

        if [[ "${EXISTING_INSTALL}" == false ]] || sudo -u "${CONSOLE_USER}" test -f "${AGENT_PLIST}"; then
            # Perform all per-user LaunchAgents file operations as the target user (never write/chown in user home as root).
            sudo -u "${CONSOLE_USER}" /bin/bash -c '
                set -euo pipefail
                umask 022
                mkdir -p "$1"
                rm -f "$2"
                cat > "$2"
            ' _ "${AGENTS_DIR}" "${AGENT_PLIST}" <<'PLISTEOF'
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
PLISTEOF

            launchctl bootout "gui/${REAL_UID}" "${AGENT_PLIST}" 2>/dev/null || true
            sleep 0.3
            if ! launchctl bootstrap "gui/${REAL_UID}" "${AGENT_PLIST}" 2>/dev/null; then
                sudo -u "${CONSOLE_USER}" open -a /Applications/VoltGuard.app 2>/dev/null || true
            fi
        else
            sudo -u "${CONSOLE_USER}" open -a /Applications/VoltGuard.app 2>/dev/null || true
        fi
    fi
fi

exit 0
EOF
chmod 0755 "${PKG_SCRIPTS}/postinstall"

COMPONENT_PLIST="${WORK_DIR}/component.plist"
pkgbuild --analyze --root "${PKG_ROOT}" "${COMPONENT_PLIST}" >/dev/null
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "${COMPONENT_PLIST}"

COMPONENT_PKG="${WORK_DIR}/VoltGuard-component.pkg"
case "${TARGET_ARCH}" in
    arm64) PKG_NAME="VoltGuard-Apple-Silicon.pkg" ;;
    x86_64) PKG_NAME="VoltGuard-Intel.pkg" ;;
    universal) PKG_NAME="VoltGuard-${VERSION}-universal.pkg" ;;
esac
DIST_ARCHS="${TARGET_ARCH}"
if [[ "${TARGET_ARCH}" == "universal" ]]; then
    DIST_ARCHS="x86_64,arm64"
fi

echo "==> Building ${PKG_NAME}..."
pkgbuild \
    --root "${PKG_ROOT}" \
    --component-plist "${COMPONENT_PLIST}" \
    --scripts "${PKG_SCRIPTS}" \
    --identifier "com.voltguard.pkg" \
    --version "${VERSION}" \
    --install-location "/" \
    --ownership recommended \
    "${COMPONENT_PKG}"

DISTRIBUTION_XML="${WORK_DIR}/distribution.xml"
cat > "${DISTRIBUTION_XML}" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>VoltGuard ${VERSION}</title>
    <organization>com.voltguard</organization>
    <domains enable_localSystem="true"/>
    <options customize="never" require-scripts="true" hostArchitectures="${DIST_ARCHS}"/>
    <volume-check>
        <allowed-os-versions>
            <os-version min="14.0"/>
        </allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="default">
            <line choice="com.voltguard.pkg"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="com.voltguard.pkg" visible="false">
        <pkg-ref id="com.voltguard.pkg"/>
    </choice>
    <pkg-ref id="com.voltguard.pkg" version="${VERSION}" onConclusion="none">VoltGuard-component.pkg</pkg-ref>
</installer-gui-script>
EOF

if [[ -n "${INSTALLER_ID}" ]]; then
    productbuild \
        --distribution "${DISTRIBUTION_XML}" \
        --package-path "${WORK_DIR}" \
        --sign "${INSTALLER_ID}" \
        --timestamp \
        "${OUTPUT_DIR}/${PKG_NAME}"
else
    productbuild \
        --distribution "${DISTRIBUTION_XML}" \
        --package-path "${WORK_DIR}" \
        "${OUTPUT_DIR}/${PKG_NAME}"
fi

if [[ "${NOTARIZE}" == true ]]; then
    echo "==> Submitting ${PKG_NAME} for Apple notarization..."
    if [[ -n "${APPLE_NOTARY_PROFILE:-}" ]]; then
        xcrun notarytool submit "${OUTPUT_DIR}/${PKG_NAME}" \
            --keychain-profile "${APPLE_NOTARY_PROFILE}" \
            --wait
    else
        xcrun notarytool submit "${OUTPUT_DIR}/${PKG_NAME}" \
            --key "${APPLE_NOTARY_KEY_PATH}" \
            --key-id "${APPLE_NOTARY_KEY_ID}" \
            --issuer "${APPLE_NOTARY_ISSUER_ID}" \
            --wait
    fi
    xcrun stapler staple "${OUTPUT_DIR}/${PKG_NAME}"
    xcrun stapler validate "${OUTPUT_DIR}/${PKG_NAME}"
    pkgutil --check-signature "${OUTPUT_DIR}/${PKG_NAME}"
fi

# 4. Generate SHA256SUMS.txt
echo "==> Generating SHA256SUMS.txt..."
(cd "${OUTPUT_DIR}" && shasum -a 256 "${TAR_NAME}" "${PKG_NAME}" > SHA256SUMS.txt)

echo ""
echo "==> Release artifacts ready in ${OUTPUT_DIR}:"
ls -lh "${OUTPUT_DIR}/${TAR_NAME}" "${OUTPUT_DIR}/${PKG_NAME}" "${OUTPUT_DIR}/SHA256SUMS.txt"
