#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"

ghostty_tag="v1.4.0"
ghostty_commit="83fb95624b0439ee660c2679b43b38c8b63769cd"

build_root="${repo_root}/.build/binaries"
ghostty_source="${build_root}/ghostty-src"
ghostty_prefix="${build_root}/ghostty"
zig_cache="${build_root}/.zig-global-cache"
resources="${repo_root}/Sources/ClaudeMortise/Resources"
dist="${repo_root}/dist"

DEVELOPER_DIR="$("${script_dir}/select-developer-dir.sh")"
export DEVELOPER_DIR
export ZIG_GLOBAL_CACHE_DIR="${zig_cache}"
# shellcheck source=zig-sdk-env.sh
source "${script_dir}/zig-sdk-env.sh"

fetch_ghostty() {
  rm -rf "${ghostty_source}"
  git clone --quiet --depth 1 --branch "${ghostty_tag}" https://github.com/ghostty-org/ghostty "${ghostty_source}"

  local commit
  commit="$(git -C "${ghostty_source}" rev-parse HEAD)"
  if [ "${commit}" != "${ghostty_commit}" ]; then
    echo "error: ${ghostty_tag} is ${commit}, expected ${ghostty_commit}" >&2
    exit 1
  fi

  local patches=("${repo_root}"/patches/ghostty/*.patch)
  if [ ! -e "${patches[0]}" ]; then
    echo "error: no patches in ${repo_root}/patches/ghostty" >&2
    exit 1
  fi

  local patch
  for patch in "${patches[@]}"; do
    git -C "${ghostty_source}" apply "${patch}"
  done
}

build_ghostty() {
  (
    cd "${ghostty_source}"
    mise exec -- zig build \
      -Doptimize=ReleaseFast \
      -Demit-xcframework=true \
      -Demit-macos-app=false \
      -Dsentry=false \
      --prefix "${ghostty_prefix}"
  )
}

# Ghostty's xcframework also carries iOS slices; apps here are macOS only, so keep the macOS library alone.
package_ghostty_kit() {
  local full="${ghostty_source}/macos/GhosttyKit.xcframework"
  local macos_slice library
  macos_slice="$(find "${full}" -maxdepth 1 -type d -name 'macos-*' | head -1)"
  library="$(find "${macos_slice}" -maxdepth 1 -name '*.a' | head -1)"

  local staging="${build_root}/xcframework"
  rm -rf "${staging}"
  mkdir -p "${staging}"
  xcodebuild -create-xcframework \
    -library "${library}" \
    -headers "${macos_slice}/Headers" \
    -output "${staging}/GhosttyKit.xcframework" >/dev/null

  cat > "${staging}/GhosttyKit.xcframework/$(basename "${macos_slice}")/Headers/module.modulemap" <<'MODULEMAP'
module GhosttyKit {
    header "ghostty.h"
    export *
}
MODULEMAP

  mkdir -p "${dist}"
  rm -f "${dist}/GhosttyKit.xcframework.zip"
  (cd "${staging}" && zip -qry "${dist}/GhosttyKit.xcframework.zip" GhosttyKit.xcframework)
  swift package compute-checksum "${dist}/GhosttyKit.xcframework.zip" > "${dist}/GhosttyKit.checksum"
}

copy_ghostty_resources() {
  rm -rf "${resources}/ghostty" "${resources}/terminfo"
  mkdir -p "${resources}"
  cp -R "${ghostty_prefix}/share/ghostty" "${resources}/ghostty"
  cp -R "${ghostty_prefix}/share/terminfo" "${resources}/terminfo"
}

build_zmx() {
  local slices=()
  local target
  for target in x86_64-macos aarch64-macos; do
    local prefix="${build_root}/zmx/${target}"
    (cd "${repo_root}/zmx" && mise exec -- zig build -Doptimize=ReleaseSafe -Dtarget="${target}" --prefix "${prefix}")
    slices+=("${prefix}/bin/zmx")
  done

  mkdir -p "${resources}"
  lipo -create "${slices[@]}" -output "${resources}/zmx"
  lipo "${resources}/zmx" -verify_arch x86_64 arm64
  codesign --force --sign - "${resources}/zmx"
}

fetch_ghostty
build_ghostty
package_ghostty_kit
copy_ghostty_resources
build_zmx

echo "Built ${dist}/GhosttyKit.xcframework.zip, checksum $(cat "${dist}/GhosttyKit.checksum")."
echo "Publish it as a new release, then set ghosttyKitRelease and ghosttyKitChecksum in Package.swift."
