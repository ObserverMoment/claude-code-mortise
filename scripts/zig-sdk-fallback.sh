#!/usr/bin/env bash
# Prints the newest Command Line Tools macOS SDK that the pinned Zig can link
# (26.3 or older, see select-developer-dir.sh). Exits 1 when none is installed.
set -euo pipefail
shopt -s nullglob

sdks=(/Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.[0-9]*.sdk)
best="$(
  for sdk in ${sdks[@]+"${sdks[@]}"}; do
    ver="$(basename "${sdk}" .sdk)"
    ver="${ver#MacOSX}"
    # An if, not `cond && printf`: the loop's status is its last iteration's,
    # and pipefail plus set -e would kill the script when the newest SDK is too new.
    if [ "$(printf '%s\n26.3\n' "${ver}" | sort -V | tail -1)" = "26.3" ]; then
      printf '%s %s\n' "${ver}" "${sdk}"
    fi
  done | sort -V | tail -1 | cut -d' ' -f2-
)"
[ -n "${best}" ] || exit 1
printf '%s\n' "${best}"
