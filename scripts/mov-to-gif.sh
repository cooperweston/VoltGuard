#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || "$1" == "--help" || "$1" == "-h" ]]; then
    echo "Usage: $0 <input.mov> [output.gif] [width]"
    echo "Converts a macOS screen recording (for example from Cmd+Shift+5) into a compact looping GIF."
    echo "Defaults: output=docs/media/demo.gif width=420"
    exit 0
fi

INPUT="$1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUTPUT="${2:-${REPO_ROOT}/docs/media/demo.gif}"
WIDTH="${3:-420}"

if [[ ! -f "${INPUT}" ]]; then
    echo "Error: Input file not found: ${INPUT}" >&2
    exit 1
fi

if ! command -v ffmpeg >/dev/null 2>&1; then
    echo "Error: ffmpeg is required (install with: brew install ffmpeg)." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/voltguard-mov-to-gif.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

mkdir -p "$(dirname "${OUTPUT}")"

FILTERS="fps=12,scale=${WIDTH}:-1:flags=lanczos"

ffmpeg -hide_banner -loglevel error -y \
    -i "${INPUT}" \
    -vf "${FILTERS},palettegen=max_colors=256:stats_mode=full" \
    "${TMP_DIR}/palette.png"

ffmpeg -hide_banner -loglevel error -y \
    -i "${INPUT}" \
    -i "${TMP_DIR}/palette.png" \
    -lavfi "${FILTERS} [x]; [x][1:v] paletteuse=dither=sierra2_4a:diff_mode=rectangle" \
    -loop 0 \
    "${OUTPUT}"

ls -lh "${OUTPUT}"
file "${OUTPUT}"
