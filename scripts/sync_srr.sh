#!/usr/bin/env bash
set -euo pipefail

SRR_SRC="${1:-../srr}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${ROOT_DIR}/firmware/srr_avr_io/src/srr"

if [ ! -f "${SRR_SRC}/include/srr/srr_tiny.h" ]; then
    echo "error: srr repo not found at ${SRR_SRC}" >&2
    exit 1
fi

mkdir -p "${DEST}"

cp "${SRR_SRC}/include/srr/srr_wire.h" "${DEST}/srr_wire.h"
cp "${SRR_SRC}/include/srr/srr_tiny.h" "${DEST}/srr_tiny.h"
cp "${SRR_SRC}/src/srr_tiny.c"         "${DEST}/srr_tiny.c"

if [ -f "${SRR_SRC}/tests/vectors.json" ]; then
    cp "${SRR_SRC}/tests/vectors.json" "${ROOT_DIR}/elixir/srr_avr/test/vectors.json"
fi

# Rewrite #include "srr/srr_wire.h" -> "srr_wire.h" so Arduino IDE / arduino-cli
# compiles src/srr/ flat with zero extra -I flags.
sed 's|#include "srr/srr_wire.h"|#include "srr_wire.h"|' \
    "${SRR_SRC}/src/srr_wire.c" > "${DEST}/srr_wire.c"

SRR_VER="$(cat "${SRR_SRC}/VERSION" 2>/dev/null || echo "unknown")"
SRR_SHA="$(git -C "${SRR_SRC}" rev-parse HEAD 2>/dev/null || echo "unknown")"
printf "%s %s\n" "${SRR_VER}" "${SRR_SHA}" > "${DEST}/SRR_REV"

echo "Synced srr v${SRR_VER} @ ${SRR_SHA} -> ${DEST}"
