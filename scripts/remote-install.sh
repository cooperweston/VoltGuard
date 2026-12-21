#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${VOLTGUARD_REPO_URL:-https://github.com/cooperweston/VoltGuard.git}"
BRANCH="${VOLTGUARD_BRANCH:-main}"

echo "==> VoltGuard One-Line Installer"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: VoltGuard only supports macOS." >&2
    exit 1
fi

ARCH="$(uname -m)"
if [[ "${ARCH}" != "x86_64" ]]; then
    echo "Warning: Detected architecture '${ARCH}'. VoltGuard is built for Intel Macs (x86_64) using the BCLM SMC key." >&2
    echo "         For Apple Silicon Macs, see mhaeuser/Battery-Toolkit instead." >&2
    exit 1
fi

if ! command -v git >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
    echo "Error: Xcode Command Line Tools (git + swift) are required." >&2
    echo "Install them with: xcode-select --install" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/voltguard-install.XXXXXX")"
cleanup() {
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

echo "==> Cloning ${REPO_URL} (${BRANCH})..."
git clone --depth 1 --branch "${BRANCH}" "${REPO_URL}" "${TMP_DIR}/VoltGuard"

echo "==> Building VoltGuard release binaries..."
(cd "${TMP_DIR}/VoltGuard" && swift build -c release)

echo "==> Installing VoltGuard (administrator password may be requested)..."
if [[ -n "${VOLTGUARD_CODESIGN_IDENTITY:-}" ]]; then
    if [[ "${EUID}" -eq 0 ]]; then
        VOLTGUARD_CODESIGN_IDENTITY="${VOLTGUARD_CODESIGN_IDENTITY}" "${TMP_DIR}/VoltGuard/scripts/install.sh" --skip-build
    elif [[ -r /dev/tty ]]; then
        sudo VOLTGUARD_CODESIGN_IDENTITY="${VOLTGUARD_CODESIGN_IDENTITY}" "${TMP_DIR}/VoltGuard/scripts/install.sh" --skip-build </dev/tty
    else
        sudo VOLTGUARD_CODESIGN_IDENTITY="${VOLTGUARD_CODESIGN_IDENTITY}" "${TMP_DIR}/VoltGuard/scripts/install.sh" --skip-build
    fi
else
    if [[ "${EUID}" -eq 0 ]]; then
        "${TMP_DIR}/VoltGuard/scripts/install.sh" --skip-build
    elif [[ -r /dev/tty ]]; then
        sudo "${TMP_DIR}/VoltGuard/scripts/install.sh" --skip-build </dev/tty
    else
        sudo "${TMP_DIR}/VoltGuard/scripts/install.sh" --skip-build
    fi
fi
