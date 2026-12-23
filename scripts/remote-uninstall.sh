#!/usr/bin/env bash
set -euo pipefail

REPO_RAW="${VOLTGUARD_RAW_URL:-https://raw.githubusercontent.com/cooperweston/VoltGuard/main}"
PURGE_FLAG=""
for arg in "$@"; do
    case "$arg" in
        --purge-config)
            PURGE_FLAG="--purge-config"
            ;;
        --help|-h)
            echo "Usage: curl -fsSL ${REPO_RAW}/scripts/remote-uninstall.sh | bash [-s -- --purge-config]"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            echo "Usage: curl -fsSL ${REPO_RAW}/scripts/remote-uninstall.sh | bash [-s -- --purge-config]" >&2
            exit 2
            ;;
    esac
done

TMP_SCRIPT="$(mktemp "${TMPDIR:-/tmp}/voltguard-uninstall.XXXXXX.sh")"
cleanup() {
    rm -f "${TMP_SCRIPT}"
}
trap cleanup EXIT

curl -fsSL "${REPO_RAW}/scripts/uninstall.sh" -o "${TMP_SCRIPT}"
chmod +x "${TMP_SCRIPT}"

if [[ "${EUID}" -eq 0 ]]; then
    "${TMP_SCRIPT}" ${PURGE_FLAG:+"${PURGE_FLAG}"}
elif [[ -r /dev/tty ]]; then
    sudo "${TMP_SCRIPT}" ${PURGE_FLAG:+"${PURGE_FLAG}"} </dev/tty
else
    sudo "${TMP_SCRIPT}" ${PURGE_FLAG:+"${PURGE_FLAG}"}
fi
