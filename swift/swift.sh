#!/usr/bin/env bash
# Run SwiftPM with Xcode's toolchain and nothing else of the shell's environment —
# a development shell (nix) sets an SDK and compiler flags Xcode's Swift cannot use.
#
#   ./swift.sh build | test | run moldable-app [SERVER]
#
# DEVELOPER_DIR may name another Xcode.
set -euo pipefail
cd "$(dirname "$0")"
dev="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
case "$dev" in /nix/*) dev=/Applications/Xcode.app/Contents/Developer ;; esac
exec env -i HOME="$HOME" USER="${USER:-}" TMPDIR="${TMPDIR:-/tmp}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  DEVELOPER_DIR="$dev" ${MOLDABLE_SERVER:+MOLDABLE_SERVER="$MOLDABLE_SERVER"} \
  ${MOLDABLE_TOKEN:+MOLDABLE_TOKEN="$MOLDABLE_TOKEN"} ${MOLDABLE_SNAPSHOTS:+MOLDABLE_SNAPSHOTS="$MOLDABLE_SNAPSHOTS"} \
  /usr/bin/swift "$@"
