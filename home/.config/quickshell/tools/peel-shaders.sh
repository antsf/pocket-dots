#!/usr/bin/env bash
# peel-shaders.sh — compiles the shaders of Peel (shaders/peel-*.vert|frag).
#
# Qt keeps compiled shaders by URL, so a changed one needs a new name: raise
# shaderVersion in PeelState.qml first, and delete the old .qsb afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."

qsb="$(command -v qsb || echo /usr/lib/qt6/bin/qsb)"        # qt6-shadertools
version="$(sed -n 's/.*int shaderVersion: \([0-9]*\).*/\1/p' PeelState.qml)"

for source in shaders/peel-*.vert shaders/peel-*.frag; do
    kind="${source##*.}"
    batchable=(); [ "$kind" = vert ] && batchable=(-b)
    "$qsb" --glsl "100 es,120,150" --hlsl 50 --msl 12 "${batchable[@]}" \
           -o "${source%."$kind"}.v$version.$kind.qsb" "$source"
done
