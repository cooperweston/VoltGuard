#!/usr/bin/env bash
set -euo pipefail

REPO_SLUG="${VOLTGUARD_REPO_SLUG:-cooperweston/VoltGuard}"
REPO_URL="${VOLTGUARD_REPO_URL:-https://github.com/${REPO_SLUG}.git}"
BRANCH="${VOLTGUARD_BRANCH:-main}"
FROM_SOURCE=false
REQUESTED_VERSION="${VOLTGUARD_VERSION:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --from-source)
            FROM_SOURCE=true
            shift
            ;;
        --version)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "Error: --version requires a release tag (e.g. v1.2.0)." >&2
                exit 2
            fi
            REQUESTED_VERSION="$2"
            shift 2
            ;;
        --help|-h)
            echo "Usage: remote-install.sh [--version <vX.Y.Z>] [--from-source]"
            echo "  --version <tag>  Install a specific GitHub Release tag (default: latest)"
            echo "  --from-source    Clone repository and compile with Swift instead of downloading prebuilt binaries"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 2
            ;;
    esac
done

echo "==> VoltGuard Installer"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: VoltGuard only supports macOS." >&2
    exit 1
fi

ARCH="$(uname -m)"
if [[ "$(sysctl -in sysctl.proc_translated 2>/dev/null || true)" == 1 ]]; then
    ARCH=arm64
fi
if [[ "${ARCH}" != "x86_64" && "${ARCH}" != "arm64" ]]; then
    echo "Error: Unsupported architecture '${ARCH}'. VoltGuard supports x86_64 and arm64 macOS." >&2
    exit 1
fi
if [[ "${ARCH}" == "arm64" ]]; then
    echo "Note: Apple Silicon support is experimental. See docs/apple-silicon-testing.md for compatibility checks."
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/voltguard-install.XXXXXX")"
cleanup() {
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

run_as_root() {
    if [[ "${EUID}" -eq 0 ]]; then
        "$@"
    elif [[ -r /dev/tty ]]; then
        sudo "$@" </dev/tty
    else
        sudo "$@"
    fi
}

install_from_source() {
    if ! command -v git >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
        echo "Error: Xcode Command Line Tools (git + swift) are required to build from source." >&2
        echo "Install them with: xcode-select --install" >&2
        exit 1
    fi

    local clone_ref="${BRANCH}"
    if [[ -n "${REQUESTED_VERSION}" ]]; then
        clone_ref="${REQUESTED_VERSION}"
        [[ "${clone_ref}" == v* ]] || clone_ref="v${clone_ref}"
    fi

    echo "==> Cloning ${REPO_URL} (${clone_ref})..."
    git clone --depth 1 --branch "${clone_ref}" "${REPO_URL}" "${TMP_DIR}/VoltGuard"

    echo "==> Building VoltGuard release binaries..."
    (cd "${TMP_DIR}/VoltGuard" && swift build -c release)

    echo "==> Installing VoltGuard (administrator password may be requested)..."
    if [[ -n "${VOLTGUARD_CODESIGN_IDENTITY:-}" ]]; then
        run_as_root env VOLTGUARD_CODESIGN_IDENTITY="${VOLTGUARD_CODESIGN_IDENTITY}" \
            "${TMP_DIR}/VoltGuard/scripts/install.sh" --skip-build
    else
        run_as_root "${TMP_DIR}/VoltGuard/scripts/install.sh" --skip-build
    fi
}

PREBUILT_AVAILABLE=false
PREBUILT_TARBALL_URL=""
PREBUILT_CHECKSUMS_URL=""
PREBUILT_TARBALL_NAME=""

lookup_prebuilt_release() {
    local api_url
    if [[ -n "${REQUESTED_VERSION}" ]]; then
        local tag="${REQUESTED_VERSION}"
        [[ "${tag}" == v* ]] || tag="v${tag}"
        api_url="https://api.github.com/repos/${REPO_SLUG}/releases/tags/${tag}"
    else
        api_url="https://api.github.com/repos/${REPO_SLUG}/releases/latest"
    fi

    echo "==> Checking GitHub Releases (${REPO_SLUG})..."
    local release_json="${TMP_DIR}/release.json"
    local http_code=""
    if ! http_code="$(curl -sS -L -w '%{http_code}' -H "Accept: application/vnd.github+json" -H "User-Agent: VoltGuard-Installer" "${api_url}" -o "${release_json}")"; then
        echo "Warning: Could not reach GitHub Releases API." >&2
        PREBUILT_AVAILABLE=false
        return 0
    fi

    if [[ "${http_code}" == "404" ]]; then
        PREBUILT_AVAILABLE=false
        return 0
    fi
    if [[ ! "${http_code}" =~ ^2[0-9][0-9]$ ]]; then
        echo "Error: GitHub Releases API returned HTTP ${http_code} for ${api_url}." >&2
        exit 1
    fi

    # Parse the GitHub Releases JSON `assets` array directly (never grep release notes body)
    # and match exact asset filenames for the resolved release tag.
    local parsed_assets=""
    if ! parsed_assets="$(/usr/bin/osascript -l JavaScript -e '
ObjC.import("Foundation");
function run(argv) {
  var data = $.NSData.dataWithContentsOfFile(argv[0]);
  if (!data || data.isNil()) { return ""; }
  var str = $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding).js;
  var rel = JSON.parse(str);
  var tag = String(rel.tag_name || "").trim();
  if (!tag) { return ""; }
  var ver = tag.replace(/^[vV]/, "");
  var expectedUniv = "VoltGuard-" + ver + "-universal.tar.gz";
  var expectedArch = "VoltGuard-" + ver + "-" + argv[1] + ".tar.gz";
  var assets = Array.isArray(rel.assets) ? rel.assets : [];
  var tarName = "";
  var tarUrl = "";
  var sumUrl = "";
  var expectedPrefix = "https://github.com/" + argv[2] + "/releases/download/";
  for (var i = 0; i < assets.length; i++) {
    var a = assets[i] || {};
    var url = typeof a.browser_download_url === "string" ? a.browser_download_url : "";
    if (url.indexOf(expectedPrefix) !== 0) { continue; }
    if (a.name === expectedUniv) { tarName = expectedUniv; tarUrl = url; }
    else if (a.name === expectedArch && !tarUrl) { tarName = expectedArch; tarUrl = url; }
    if (a.name === "SHA256SUMS.txt" && !sumUrl) { sumUrl = url; }
  }
  return tarName + "\n" + tarUrl + "\n" + sumUrl;
}
' "${release_json}" "${ARCH}" "${REPO_SLUG}" 2>/dev/null)"; then
        echo "Error: Failed to parse GitHub Releases API JSON response." >&2
        exit 1
    fi

    PREBUILT_TARBALL_NAME="$(printf '%s\n' "${parsed_assets}" | sed -n '1p')"
    PREBUILT_TARBALL_URL="$(printf '%s\n' "${parsed_assets}" | sed -n '2p')"
    PREBUILT_CHECKSUMS_URL="$(printf '%s\n' "${parsed_assets}" | sed -n '3p')"

    if [[ -z "${PREBUILT_TARBALL_URL}" || -z "${PREBUILT_TARBALL_NAME}" ]]; then
        PREBUILT_AVAILABLE=false
        return 0
    fi
    PREBUILT_AVAILABLE=true
}

install_from_prebuilt() {
    if [[ -z "${PREBUILT_CHECKSUMS_URL}" ]]; then
        echo "Error: Release does not publish SHA256SUMS.txt; refusing to install unverified prebuilt archive." >&2
        exit 1
    fi

    echo "==> Downloading ${PREBUILT_TARBALL_NAME}..."
    curl -fL --progress-bar "${PREBUILT_TARBALL_URL}" -o "${TMP_DIR}/${PREBUILT_TARBALL_NAME}"

    echo "==> Verifying SHA256 checksum..."
    curl -fsSL "${PREBUILT_CHECKSUMS_URL}" -o "${TMP_DIR}/SHA256SUMS.txt"

    local match_count
    match_count="$(awk -v name="${PREBUILT_TARBALL_NAME}" '$2 == name && $1 ~ /^[0-9a-fA-F]{64}$/ { c++ } END { print c + 0 }' "${TMP_DIR}/SHA256SUMS.txt")"
    if [[ "${match_count}" -ne 1 ]]; then
        echo "Error: SHA256SUMS.txt must contain exactly one entry for ${PREBUILT_TARBALL_NAME} (found ${match_count})." >&2
        exit 1
    fi

    local expected_hash
    expected_hash="$(awk -v name="${PREBUILT_TARBALL_NAME}" '$2 == name && $1 ~ /^[0-9a-fA-F]{64}$/ { print tolower($1) }' "${TMP_DIR}/SHA256SUMS.txt")"
    if ! (cd "${TMP_DIR}" && printf '%s  %s\n' "${expected_hash}" "${PREBUILT_TARBALL_NAME}" | shasum -a 256 -c -); then
        echo "Error: SHA256 checksum verification failed for ${PREBUILT_TARBALL_NAME}." >&2
        exit 1
    fi

    echo "==> Installing VoltGuard from verified archive (administrator password may be requested)..."
    # Close the TOCTOU window: copy the tarball into a root-owned 0700 staging directory,
    # re-verify SHA-256 as root, then extract and install without executing anything from user TMP_DIR.
    run_as_root /bin/bash -c '
set -euo pipefail

SRC_TARBALL="$1"
EXPECTED_HASH="$2"
TARBALL_NAME="$3"

if [[ ! "${EXPECTED_HASH}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "Error: Invalid expected SHA-256 digest." >&2
    exit 1
fi

ROOT_STAGE="$(mktemp -d /private/var/tmp/voltguard-install.XXXXXXXX)"
chmod 0700 "${ROOT_STAGE}"
cleanup_root() {
    rm -rf "${ROOT_STAGE}"
}
trap cleanup_root EXIT

cp -p -- "${SRC_TARBALL}" "${ROOT_STAGE}/${TARBALL_NAME}"
(cd "${ROOT_STAGE}" && printf "%s  %s\n" "${EXPECTED_HASH}" "${TARBALL_NAME}" | /usr/bin/shasum -a 256 -c -)

echo "==> Extracting ${TARBALL_NAME}..."
mkdir -p "${ROOT_STAGE}/extracted"
tar -xzf "${ROOT_STAGE}/${TARBALL_NAME}" -C "${ROOT_STAGE}/extracted"

PAYLOAD_DIR="$(find "${ROOT_STAGE}/extracted" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
if [[ -z "${PAYLOAD_DIR}" || ! -x "${PAYLOAD_DIR}/bin/voltguardd" || ! -x "${PAYLOAD_DIR}/bin/voltguard" || ! -d "${PAYLOAD_DIR}/VoltGuard.app" ]]; then
    echo "Error: Downloaded archive is missing expected VoltGuard binaries." >&2
    exit 1
fi

REAL_USER="${SUDO_USER:-}"
if [[ -z "${REAL_USER}" || "${REAL_USER}" == "root" ]]; then
    CONSOLE_USER="$(stat -f "%Su" /dev/console 2>/dev/null || true)"
    if [[ -n "${CONSOLE_USER}" && "${CONSOLE_USER}" != "root" && "${CONSOLE_USER}" != "loginwindow" ]]; then
        REAL_USER="${CONSOLE_USER}"
    fi
fi

REAL_UID=""
REAL_HOME=""
if [[ -n "${REAL_USER}" && "${REAL_USER}" != "root" ]]; then
    REAL_UID="$(id -u "${REAL_USER}")"
    REAL_HOME="$(dscl . -read "/Users/${REAL_USER}" NFSHomeDirectory 2>/dev/null | awk "{print \$2}")"
fi

EXISTING_INSTALL=false
if [[ -f "/Library/Application Support/VoltGuard/config.json" ]]; then
    EXISTING_INSTALL=true
fi

echo "==> Installing CLI and Daemon binaries to /usr/local/bin..."
mkdir -p /usr/local/bin
install -m 0755 -o root -g wheel "${PAYLOAD_DIR}/bin/voltguardd" /usr/local/bin/voltguardd
install -m 0755 -o root -g wheel "${PAYLOAD_DIR}/bin/voltguard" /usr/local/bin/voltguard

if [[ -n "${REAL_UID}" ]]; then
    pkill -u "${REAL_UID}" -x VoltGuardApp 2>/dev/null || true
    sleep 0.2
fi

echo "==> Installing /Applications/VoltGuard.app..."
rm -rf /Applications/VoltGuard.app
cp -R "${PAYLOAD_DIR}/VoltGuard.app" /Applications/VoltGuard.app
chown -R root:wheel /Applications/VoltGuard.app
chmod -R go-w,a+rX /Applications/VoltGuard.app

mkdir -p "/Library/Application Support/VoltGuard"
chmod 0755 "/Library/Application Support/VoltGuard"
touch /var/log/voltguardd.log
chmod 0644 /var/log/voltguardd.log

DAEMON_PLIST="/Library/LaunchDaemons/com.voltguard.daemon.plist"
cat > "${DAEMON_PLIST}" <<'\''DAEMONEOF'\''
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
DAEMONEOF
chown root:wheel "${DAEMON_PLIST}"
chmod 0644 "${DAEMON_PLIST}"

echo "==> Bootstrapping voltguardd LaunchDaemon..."
launchctl bootout system "${DAEMON_PLIST}" 2>/dev/null || true
sleep 0.5
launchctl bootstrap system "${DAEMON_PLIST}"

if [[ -n "${REAL_USER}" && -n "${REAL_HOME}" && -d "${REAL_HOME}" ]]; then
    AGENTS_DIR="${REAL_HOME}/Library/LaunchAgents"
    AGENT_PLIST="${AGENTS_DIR}/com.voltguard.app.plist"

    pkill -u "${REAL_UID}" -x VoltGuardApp 2>/dev/null || true

    if [[ "${EXISTING_INSTALL}" == false ]] || sudo -u "${REAL_USER}" test -f "${AGENT_PLIST}"; then
        # Perform all per-user LaunchAgents file operations as the target user (never write/chown in user home as root).
        sudo -u "${REAL_USER}" /bin/bash -c '\''
            set -euo pipefail
            umask 022
            mkdir -p "$1"
            rm -f "$2"
            cat > "$2"
        '\'' _ "${AGENTS_DIR}" "${AGENT_PLIST}" <<'\''AGENTEOF'\''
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
AGENTEOF

        launchctl bootout "gui/${REAL_UID}" "${AGENT_PLIST}" 2>/dev/null || true
        sleep 0.3
        if ! launchctl bootstrap "gui/${REAL_UID}" "${AGENT_PLIST}" 2>/dev/null; then
            sudo -u "${REAL_USER}" open -a /Applications/VoltGuard.app 2>/dev/null || true
        fi
    else
        sudo -u "${REAL_USER}" open -a /Applications/VoltGuard.app 2>/dev/null || true
    fi
fi

echo ""
echo "==> VoltGuard installation complete!"
echo "    Verify: voltguard status"
' _ "${TMP_DIR}/${PREBUILT_TARBALL_NAME}" "${expected_hash}" "${PREBUILT_TARBALL_NAME}"
}

if [[ "${FROM_SOURCE}" == true ]]; then
    install_from_source
else
    lookup_prebuilt_release
    if [[ "${PREBUILT_AVAILABLE}" == true ]]; then
        install_from_prebuilt
    else
        echo "==> No prebuilt GitHub Release found; falling back to building from source..."
        install_from_source
    fi
fi
