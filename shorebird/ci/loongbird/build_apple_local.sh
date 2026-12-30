#!/usr/bin/env bash
# Local macOS / iOS / Android-host-tools builder, packager, verifier, and
# GitHub Release uploader for Loongbird Engine (Google flavor).
#
# Reuses shorebird/ci/loongbird/{run_gn.py,extract_engine_sbsy.py,
# upload_artifacts.py,verify_engine.py,verify_mobile_engine.py} so local builds
# produce layout and asset names matching
# .github/workflows/loongbird_apple_android_ci.yml.
#
# No credentials, personal paths, or host_debug targets are embedded or built.
# Upload authenticates via your existing `gh` CLI session.

set -euo pipefail

UPSTREAM_ENGINE_REV="${UPSTREAM_ENGINE_REV:-5a2a6a42cce67f965cf540fcecf616faca624aa1}"
TARGETS="all"
GITHUB_REPO="${GITHUB_REPOSITORY:-}"
STAGE_ROOT=""
CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}/loongbird"
SKIP_BUILD=0
SKIP_VERIFY=0
DO_UPLOAD=0
DRY_RUN=0
ALLOW_DIRTY=0
DO_SYNC=0
FORCE_SYNC=0
USE_SCCACHE=1

usage() {
  cat <<'EOF'
Usage: build_apple_local.sh [options]

Options:
  --targets LIST       Comma-separated targets: all, macos-arm64, macos-x64,
                       macos-universal, macos-android, ios-arm64 (default: all).
                       Note: macos-universal requires prebuilt host_release_arm64
                       and host_release (produced by macos-arm64 and macos-x64).
  --github-repo REPO   GitHub repo owner/name for Release upload
                       (default: detected via `gh repo view` or GITHUB_REPOSITORY)
  --stage-root DIR     Staging output root (default: <repo>/build/loongbird_local_release)
  --cache-root DIR     Cache dir for upstream iOS simulator zip & sccache
                       (default: ${XDG_CACHE_HOME:-$HOME/.cache}/loongbird)
  --sync               Run `gclient sync --no-history --shallow` before building
  --force-sync         Overwrite existing .gclient (if present) and pass --delete_unversioned_trees
  --skip-build         Skip cargo/gn/ninja and only package/verify/upload existing out/
  --skip-verify        Skip pure-engine verification steps
  --upload             Upload staged assets directly to engine-<ENGINE_REV> Release via gh
  --no-sccache         Disable sccache wrapper even if installed
  --allow-dirty        Allow running (and uploading) from a dirty git working tree
  --dry-run            Print environment, targets, and planned Release assets without running
  -h, --help           Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --targets) TARGETS="${2:?--targets requires a value}"; shift 2 ;;
    --github-repo) GITHUB_REPO="${2:?--github-repo requires a value}"; shift 2 ;;
    --stage-root) STAGE_ROOT="${2:?--stage-root requires a value}"; shift 2 ;;
    --cache-root) CACHE_ROOT="${2:?--cache-root requires a value}"; shift 2 ;;
    --sync) DO_SYNC=1; shift ;;
    --force-sync) DO_SYNC=1; FORCE_SYNC=1; shift ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    --skip-verify) SKIP_VERIFY=1; shift ;;
    --upload) DO_UPLOAD=1; shift ;;
    --no-sccache) USE_SCCACHE=0; shift ;;
    --allow-dirty) ALLOW_DIRTY=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: build_apple_local.sh must be run on macOS." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd -P)"
cd "$REPO_ROOT"

if [ -f DEPS_ohos ] || [ ! -f DEPS ] || [ ! -f bin/internal/engine.version ]; then
  echo "ERROR: build_apple_local.sh must be run from the Google Flutter branch (DEPS present, no DEPS_ohos)." >&2
  exit 1
fi

ENGINE_REV="$(tr -d '[:space:]' < bin/internal/engine.version)"
HEAD_SHA="$(git rev-parse HEAD)"
REF_NAME="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$REF_NAME" == *ohos* ]]; then
  echo "ERROR: refusing to run Google build script on OHOS branch '$REF_NAME'." >&2
  exit 1
fi

HOST_ARCH="arm64"
PATCH_TARGET="aarch64-apple-darwin"
if [ "$(uname -m)" = "x86_64" ]; then
  HOST_ARCH="x64"
  PATCH_TARGET="x86_64-apple-darwin"
fi

if [ -z "$STAGE_ROOT" ]; then
  STAGE_ROOT="$REPO_ROOT/build/loongbird_local_release"
fi
STAGED_UPLOAD="$STAGE_ROOT/staged_upload"
STAGED_TMP="$STAGE_ROOT/tmp"
STAGED_VERIFY="$STAGE_ROOT/verify"

if [ -z "$GITHUB_REPO" ] && command -v gh >/dev/null 2>&1; then
  GITHUB_REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)"
fi
if [ -z "$GITHUB_REPO" ]; then
  GITHUB_REPO="loongbird/loongbird_flutter"
fi

WANT_MACOS_ARM64=0
WANT_MACOS_X64=0
WANT_MACOS_UNIVERSAL=0
WANT_MACOS_ANDROID=0
WANT_IOS_ARM64=0

# Parse comma-separated targets without swallowing trailing/empty segments in bash 3.2.
TARGET_PARSED="$(
  python3 - "$TARGETS" <<'PY'
import sys
raw = sys.argv[1]
parts = [p.strip() for p in raw.split(',')]
if not parts or any(not p for p in parts):
    sys.exit('ERROR: --targets contains an empty entry.')
valid = {'all', 'macos-arm64', 'macos-x64', 'macos-universal', 'macos-android', 'ios-arm64'}
for p in parts:
    if p not in valid:
        sys.exit(f"ERROR: unknown target '{p}'")
print('\n'.join(parts))
PY
)"
while IFS= read -r t; do
  case "$t" in
    all)
      WANT_MACOS_ARM64=1
      WANT_MACOS_X64=1
      WANT_MACOS_UNIVERSAL=1
      WANT_MACOS_ANDROID=1
      WANT_IOS_ARM64=1
      ;;
    macos-arm64) WANT_MACOS_ARM64=1 ;;
    macos-x64) WANT_MACOS_X64=1 ;;
    macos-universal) WANT_MACOS_UNIVERSAL=1 ;;
    macos-android) WANT_MACOS_ANDROID=1 ;;
    ios-arm64) WANT_IOS_ARM64=1 ;;
  esac
done <<< "$TARGET_PARSED"

echo "=== Loongbird Local Apple Build Plan ==="
echo "Repo root   : $REPO_ROOT"
echo "Branch/HEAD : $REF_NAME @ ${HEAD_SHA:0:12}"
echo "ENGINE_REV  : $ENGINE_REV"
echo "Release     : $GITHUB_REPO @ engine-$ENGINE_REV"
echo "Host        : macOS $(sw_vers -productVersion) ($(uname -m))"
echo "Xcode       : $(xcodebuild -version 2>/dev/null | tr '\n' ' ' || echo 'not found')"
echo "Stage root  : $STAGE_ROOT"
echo "Targets     : macos-arm64=$WANT_MACOS_ARM64 macos-x64=$WANT_MACOS_X64 macos-universal=$WANT_MACOS_UNIVERSAL macos-android=$WANT_MACOS_ANDROID ios-arm64=$WANT_IOS_ARM64"
echo "Flags       : sync=$DO_SYNC force_sync=$FORCE_SYNC skip_build=$SKIP_BUILD skip_verify=$SKIP_VERIFY upload=$DO_UPLOAD allow_dirty=$ALLOW_DIRTY dry_run=$DRY_RUN"

planned_rel_paths() {
  if [ "$WANT_MACOS_ARM64" = "1" ]; then
    echo "flutter_infra_release/flutter/${ENGINE_REV}/dart-sdk-darwin-arm64.zip"
    echo "flutter_infra_release/flutter/${ENGINE_REV}/flutter_patched_sdk_product.zip"
    echo "flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/artifacts.zip"
    echo "shorebird/${ENGINE_REV}/patch-darwin-arm64.zip"
    echo "shorebird/${ENGINE_REV}/engine-symbols-macos-arm64.sbsy.gz"
  fi
  if [ "$WANT_MACOS_X64" = "1" ]; then
    echo "flutter_infra_release/flutter/${ENGINE_REV}/dart-sdk-darwin-x64.zip"
    echo "flutter_infra_release/flutter/${ENGINE_REV}/flutter_patched_sdk_product.zip"
    echo "shorebird/${ENGINE_REV}/patch-darwin-x64.zip"
    echo "shorebird/${ENGINE_REV}/engine-symbols-macos-x64.sbsy.gz"
  fi
  if [ "$WANT_MACOS_UNIVERSAL" = "1" ]; then
    echo "flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/framework.zip"
    echo "flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/gen_snapshot.zip"
  fi
  if [ "$WANT_MACOS_ANDROID" = "1" ]; then
    echo "flutter_infra_release/flutter/${ENGINE_REV}/android-arm64-release/darwin-x64.zip"
    echo "flutter_infra_release/flutter/${ENGINE_REV}/android-arm-release/darwin-x64.zip"
    echo "flutter_infra_release/flutter/${ENGINE_REV}/android-x64-release/darwin-x64.zip"
  fi
  if [ "$WANT_IOS_ARM64" = "1" ]; then
    echo "flutter_infra_release/flutter/${ENGINE_REV}/ios-release/artifacts.zip"
    echo "flutter_infra_release/flutter/${ENGINE_REV}/ios-release/Flutter.framework.dSYM.zip"
    echo "flutter_infra_release/flutter/${ENGINE_REV}/ios-release/ios-release-bundle.zip"
    echo "shorebird/${ENGINE_REV}/aot-tools.dill"
    echo "shorebird/${ENGINE_REV}/patch-darwin-${HOST_ARCH}.zip"
    echo "shorebird/${ENGINE_REV}/engine-symbols-ios-arm64.sbsy.gz"
  fi
}

echo "Planned Release assets:"
planned_rel_paths | sort -u | sed 's|/|__|g' | sed 's/^/  - /'

if [ "$DRY_RUN" = "1" ]; then
  echo "Dry-run complete; no files modified and nothing built or uploaded."
  exit 0
fi

if [ "$ALLOW_DIRTY" != "1" ] && [ -n "$(git status --porcelain)" ]; then
  echo "ERROR: git working tree is dirty. Commit/stash changes or pass --allow-dirty." >&2
  exit 1
fi

for cmd in git python3 ninja cargo rustup xcodebuild lipo zip unzip curl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command '$cmd' not found in PATH." >&2
    exit 1
  fi
done
if [ "$DO_UPLOAD" = "1" ]; then
  command -v gh >/dev/null 2>&1 || { echo "ERROR: 'gh' CLI required for --upload." >&2; exit 1; }
  gh auth status >/dev/null 2>&1 || { echo "ERROR: 'gh' is not authenticated. Run 'gh auth login'." >&2; exit 1; }
fi

if [ "$WANT_MACOS_ARM64" = "1" ] || [ "$WANT_MACOS_X64" = "1" ] || [ "$WANT_IOS_ARM64" = "1" ]; then
  if ! xcrun metal --version >/dev/null 2>&1; then
    echo "ERROR: Metal Toolchain missing. Run: xcodebuild -downloadComponent MetalToolchain" >&2
    exit 1
  fi
fi

if [ "$SKIP_VERIFY" != "1" ] && [ "$WANT_MACOS_X64" = "1" ] && [ "$(uname -m)" = "arm64" ]; then
  if ! /usr/bin/pgrep -q oahd; then
    echo "ERROR: Rosetta 2 is required to verify macOS x64 artifacts on Apple Silicon. Run: softwareupdate --install-rosetta --agree-to-license" >&2
    exit 1
  fi
fi

check_args_gn_rev() {
  local out_dir="$1"
  local args_file="$out_dir/args.gn"
  if [ ! -f "$args_file" ]; then
    echo "ERROR: --skip-build requires existing $args_file" >&2
    exit 1
  fi
  if ! grep -Fq "engine_version = \"${ENGINE_REV}\"" "$args_file" && ! grep -Fq "engine_version=\"${ENGINE_REV}\"" "$args_file"; then
    echo "ERROR: $args_file does not match current ENGINE_REV ($ENGINE_REV). Rebuild without --skip-build." >&2
    exit 1
  fi
}

if [ "$SKIP_BUILD" = "1" ]; then
  [ "$WANT_MACOS_ARM64" = "1" ] && check_args_gn_rev "engine/src/out/host_release_arm64"
  [ "$WANT_MACOS_X64" = "1" ] && check_args_gn_rev "engine/src/out/host_release"
  [ "$WANT_MACOS_UNIVERSAL" = "1" ] && { check_args_gn_rev "engine/src/out/host_release_arm64"; check_args_gn_rev "engine/src/out/host_release"; }
  [ "$WANT_MACOS_ANDROID" = "1" ] && { check_args_gn_rev "engine/src/out/android_release_arm64"; check_args_gn_rev "engine/src/out/android_release"; check_args_gn_rev "engine/src/out/android_release_x64"; }
  [ "$WANT_IOS_ARM64" = "1" ] && check_args_gn_rev "engine/src/out/ios_release"
fi

if [ "$USE_SCCACHE" = "1" ] && command -v sccache >/dev/null 2>&1; then
  export SCCACHE_DIR="$CACHE_ROOT/sccache"
  export SCCACHE_CACHE_SIZE="${SCCACHE_CACHE_SIZE:-8G}"
  export SCCACHE_IDLE_TIMEOUT=0
  export LOONGBIRD_CC_WRAPPER=sccache
  mkdir -p "$SCCACHE_DIR"
  sccache --start-server >/dev/null 2>&1 || true
  echo "sccache enabled: $SCCACHE_DIR (max $SCCACHE_CACHE_SIZE)"
fi

if [ "$DO_SYNC" = "1" ]; then
  command -v gclient >/dev/null 2>&1 || { echo "ERROR: 'gclient' not found in PATH for --sync." >&2; exit 1; }
  if [ -f .gclient ] && [ "$FORCE_SYNC" != "1" ]; then
    echo "ERROR: .gclient already exists. Pass --force-sync to overwrite it and run with --delete_unversioned_trees." >&2
    exit 1
  fi
  cat > .gclient <<EOF
solutions = [
  {
    "name": ".",
    "url": "https://github.com/loongbird/loongbird_flutter.git",
    "deps_file": "DEPS",
    "managed": False,
    "custom_vars": {
      "download_android_deps": False,
      "download_fuchsia_deps": False,
      "download_emsdk": False,
      "download_esbuild": False,
      "download_jdk": False,
      "download_dart_sdk": True,
      "setup_githooks": False,
    },
  },
]
EOF
  SYNC_ARGS=(--no-history --shallow)
  if [ "$FORCE_SYNC" = "1" ]; then
    SYNC_ARGS+=(--delete_unversioned_trees)
  fi
  gclient sync "${SYNC_ARGS[@]}"
fi

rm -rf "$STAGED_UPLOAD" "$STAGED_TMP" "$STAGED_VERIFY"
mkdir -p "$STAGED_UPLOAD" "$STAGED_TMP" "$STAGED_VERIFY" "$CACHE_ROOT"

ensure_rust_target() {
  local target="$1"
  if ! rustup target list --installed | grep -qx "$target"; then
    rustup target add "$target"
  fi
}

# ---- macOS ARM64 ----
if [ "$WANT_MACOS_ARM64" = "1" ]; then
  if [ "$SKIP_BUILD" != "1" ]; then
    echo "=== Building macOS ARM64 ==="
    ensure_rust_target aarch64-apple-darwin
    cargo build --release --target aarch64-apple-darwin \
      --manifest-path engine/src/flutter/third_party/updater/patch/Cargo.toml
    python3 shorebird/ci/loongbird/run_gn.py -- --mac-cpu=arm64 --runtime-mode=release
    ninja -C engine/src/out/host_release_arm64 \
      dart_sdk \
      flutter/build/archives:flutter_patched_sdk \
      flutter/shell/platform/darwin/macos:flutter_framework \
      flutter/lib/snapshot:create_macos_gen_snapshots \
      flutter/third_party/dart/runtime/bin:analyze_snapshot
  fi

  echo "=== Packaging macOS ARM64 ==="
  lipo -archs engine/src/out/host_release_arm64/FlutterMacOS.framework/Versions/A/FlutterMacOS | grep -q arm64
  lipo -archs engine/src/out/host_release_arm64/universal/gen_snapshot_arm64 | grep -q arm64
  lipo -archs engine/src/out/host_release_arm64/universal/gen_snapshot_arm64 | grep -q x86_64
  lipo -archs engine/src/out/host_release_arm64/analyze_snapshot | grep -q arm64
  lipo -archs engine/src/flutter/third_party/updater/target/aarch64-apple-darwin/release/patch | grep -q arm64

  ARM_TMP="$STAGED_TMP/macos_arm64"
  mkdir -p "$ARM_TMP/fw" "$ARM_TMP/gs" "$ARM_TMP/art"
  xcodebuild -create-xcframework \
    -framework "$REPO_ROOT/engine/src/out/host_release_arm64/FlutterMacOS.framework" \
    -output "$ARM_TMP/fw/FlutterMacOS.xcframework"
  (cd "$ARM_TMP/fw" && zip -qry -X ../framework.zip FlutterMacOS.xcframework)

  cp engine/src/out/host_release_arm64/universal/gen_snapshot_arm64 "$ARM_TMP/gs/gen_snapshot_arm64"
  chmod +x "$ARM_TMP/gs/gen_snapshot_arm64"
  (cd "$ARM_TMP/gs" && zip -q -X ../gen_snapshot.zip gen_snapshot_arm64)

  cp engine/src/out/host_release_arm64/analyze_snapshot "$ARM_TMP/art/analyze_snapshot"
  chmod +x "$ARM_TMP/art/analyze_snapshot"
  cat > "$ARM_TMP/art/LICENSE.artifacts.md" <<EOF
# _artifacts_license_md

This bundle is part of the Flutter SDK (Loongbird ${ENGINE_REV}).
EOF
  (cd "$ARM_TMP/art" && zip -q -X ../artifacts.zip analyze_snapshot LICENSE.artifacts.md)

  python3 shorebird/ci/loongbird/extract_engine_sbsy.py \
    --input engine/src/out/host_release_arm64/FlutterMacOS.framework/Versions/A/FlutterMacOS \
    --arch arm64 \
    --output "$ARM_TMP/engine-symbols-macos-arm64.sbsy.gz" \
    --require-symbol "Engine::Run" \
    --require-symbol "shorebird_report_crash"

  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --zip-dir "engine/src/out/host_release_arm64/dart-sdk=$ARM_TMP/dart-sdk-darwin-arm64.zip:dart-sdk" \
    --zip-file "engine/src/flutter/third_party/updater/target/aarch64-apple-darwin/release/patch=$ARM_TMP/patch-darwin-arm64.zip:patch" \
    --stage-dir "$STAGED_UPLOAD" \
    --map "$ARM_TMP/dart-sdk-darwin-arm64.zip=flutter_infra_release/flutter/${ENGINE_REV}/dart-sdk-darwin-arm64.zip" \
    --map "engine/src/out/host_release_arm64/zip_archives/flutter_patched_sdk_product.zip=flutter_infra_release/flutter/${ENGINE_REV}/flutter_patched_sdk_product.zip" \
    --map "$ARM_TMP/artifacts.zip=flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/artifacts.zip" \
    --map "$ARM_TMP/patch-darwin-arm64.zip=shorebird/${ENGINE_REV}/patch-darwin-arm64.zip" \
    --map "$ARM_TMP/engine-symbols-macos-arm64.sbsy.gz=shorebird/${ENGINE_REV}/engine-symbols-macos-arm64.sbsy.gz"

  if [ "$SKIP_VERIFY" != "1" ] && [ "$(uname -m)" = "arm64" ]; then
    python3 shorebird/ci/loongbird/upload_artifacts.py \
      --stage-dir "$STAGED_VERIFY/macos_arm64" \
      --map "$ARM_TMP/dart-sdk-darwin-arm64.zip=flutter_infra_release/flutter/${ENGINE_REV}/dart-sdk-darwin-arm64.zip" \
      --map "engine/src/out/host_release_arm64/zip_archives/flutter_patched_sdk_product.zip=flutter_infra_release/flutter/${ENGINE_REV}/flutter_patched_sdk_product.zip" \
      --map "$ARM_TMP/framework.zip=flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/framework.zip" \
      --map "$ARM_TMP/gen_snapshot.zip=flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/gen_snapshot.zip" \
      --map "$ARM_TMP/artifacts.zip=flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/artifacts.zip" \
      --map "$ARM_TMP/patch-darwin-arm64.zip=shorebird/${ENGINE_REV}/patch-darwin-arm64.zip" \
      --map "$ARM_TMP/engine-symbols-macos-arm64.sbsy.gz=shorebird/${ENGINE_REV}/engine-symbols-macos-arm64.sbsy.gz"
    python3 shorebird/ci/loongbird/verify_engine.py \
      --platform macos \
      --arch arm64 \
      --artifacts-dir "$STAGED_VERIFY/macos_arm64" \
      --flutter-root "$REPO_ROOT" \
      --engine-rev "$ENGINE_REV"
  fi
fi

# ---- macOS x64 ----
if [ "$WANT_MACOS_X64" = "1" ]; then
  if [ "$SKIP_BUILD" != "1" ]; then
    echo "=== Building macOS x64 ==="
    ensure_rust_target x86_64-apple-darwin
    cargo build --release --target x86_64-apple-darwin \
      --manifest-path engine/src/flutter/third_party/updater/patch/Cargo.toml
    python3 shorebird/ci/loongbird/run_gn.py -- --mac-cpu=x64 --runtime-mode=release
    ninja -C engine/src/out/host_release \
      dart_sdk \
      flutter/build/archives:flutter_patched_sdk \
      flutter/shell/platform/darwin/macos:flutter_framework \
      flutter/lib/snapshot:create_macos_gen_snapshots
  fi

  echo "=== Packaging macOS x64 ==="
  lipo -archs engine/src/out/host_release/FlutterMacOS.framework/Versions/A/FlutterMacOS | grep -q x86_64
  lipo -archs engine/src/out/host_release/universal/gen_snapshot_x64 | grep -q x86_64
  lipo -archs engine/src/out/host_release/universal/gen_snapshot_x64 | grep -q arm64
  lipo -archs engine/src/flutter/third_party/updater/target/x86_64-apple-darwin/release/patch | grep -q x86_64

  X64_TMP="$STAGED_TMP/macos_x64"
  mkdir -p "$X64_TMP/fw" "$X64_TMP/gs"
  xcodebuild -create-xcframework \
    -framework "$REPO_ROOT/engine/src/out/host_release/FlutterMacOS.framework" \
    -output "$X64_TMP/fw/FlutterMacOS.xcframework"
  (cd "$X64_TMP/fw" && zip -qry -X ../framework.zip FlutterMacOS.xcframework)

  cp engine/src/out/host_release/universal/gen_snapshot_x64 "$X64_TMP/gs/gen_snapshot_x64"
  chmod +x "$X64_TMP/gs/gen_snapshot_x64"
  (cd "$X64_TMP/gs" && zip -q -X ../gen_snapshot.zip gen_snapshot_x64)

  python3 shorebird/ci/loongbird/extract_engine_sbsy.py \
    --input engine/src/out/host_release/FlutterMacOS.framework/Versions/A/FlutterMacOS \
    --arch x86_64 \
    --output "$X64_TMP/engine-symbols-macos-x64.sbsy.gz" \
    --require-symbol "Engine::Run" \
    --require-symbol "shorebird_report_crash"

  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --zip-dir "engine/src/out/host_release/dart-sdk=$X64_TMP/dart-sdk-darwin-x64.zip:dart-sdk" \
    --zip-file "engine/src/flutter/third_party/updater/target/x86_64-apple-darwin/release/patch=$X64_TMP/patch-darwin-x64.zip:patch" \
    --stage-dir "$STAGED_UPLOAD" \
    --map "$X64_TMP/dart-sdk-darwin-x64.zip=flutter_infra_release/flutter/${ENGINE_REV}/dart-sdk-darwin-x64.zip" \
    --map "engine/src/out/host_release/zip_archives/flutter_patched_sdk_product.zip=flutter_infra_release/flutter/${ENGINE_REV}/flutter_patched_sdk_product.zip" \
    --map "$X64_TMP/patch-darwin-x64.zip=shorebird/${ENGINE_REV}/patch-darwin-x64.zip" \
    --map "$X64_TMP/engine-symbols-macos-x64.sbsy.gz=shorebird/${ENGINE_REV}/engine-symbols-macos-x64.sbsy.gz"

  if [ "$SKIP_VERIFY" != "1" ]; then
    python3 shorebird/ci/loongbird/upload_artifacts.py \
      --stage-dir "$STAGED_VERIFY/macos_x64" \
      --map "$X64_TMP/dart-sdk-darwin-x64.zip=flutter_infra_release/flutter/${ENGINE_REV}/dart-sdk-darwin-x64.zip" \
      --map "engine/src/out/host_release/zip_archives/flutter_patched_sdk_product.zip=flutter_infra_release/flutter/${ENGINE_REV}/flutter_patched_sdk_product.zip" \
      --map "$X64_TMP/framework.zip=flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/framework.zip" \
      --map "$X64_TMP/gen_snapshot.zip=flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/gen_snapshot.zip" \
      --map "$X64_TMP/patch-darwin-x64.zip=shorebird/${ENGINE_REV}/patch-darwin-x64.zip" \
      --map "$X64_TMP/engine-symbols-macos-x64.sbsy.gz=shorebird/${ENGINE_REV}/engine-symbols-macos-x64.sbsy.gz"
    python3 shorebird/ci/loongbird/verify_engine.py \
      --platform macos \
      --arch x64 \
      --artifacts-dir "$STAGED_VERIFY/macos_x64" \
      --flutter-root "$REPO_ROOT" \
      --engine-rev "$ENGINE_REV"
  fi
fi

# ---- macOS Universal Merge ----
if [ "$WANT_MACOS_UNIVERSAL" = "1" ]; then
  echo "=== Merging macOS Universal FlutterMacOS.xcframework & gen_snapshot.zip ==="
  test -d engine/src/out/host_release_arm64/FlutterMacOS.framework || { echo "ERROR: missing host_release_arm64/FlutterMacOS.framework" >&2; exit 1; }
  test -d engine/src/out/host_release/FlutterMacOS.framework || { echo "ERROR: missing host_release/FlutterMacOS.framework" >&2; exit 1; }
  test -x engine/src/out/host_release_arm64/universal/gen_snapshot_arm64 || { echo "ERROR: missing host_release_arm64/universal/gen_snapshot_arm64" >&2; exit 1; }
  test -x engine/src/out/host_release/universal/gen_snapshot_x64 || { echo "ERROR: missing host_release/universal/gen_snapshot_x64" >&2; exit 1; }

  UNI_TMP="$STAGED_TMP/macos_universal"
  mkdir -p "$UNI_TMP/fat" "$UNI_TMP/fw" "$UNI_TMP/gs"
  cp -a engine/src/out/host_release_arm64/FlutterMacOS.framework "$UNI_TMP/fat/FlutterMacOS.framework"
  lipo -create \
    engine/src/out/host_release_arm64/FlutterMacOS.framework/Versions/A/FlutterMacOS \
    engine/src/out/host_release/FlutterMacOS.framework/Versions/A/FlutterMacOS \
    -output "$UNI_TMP/fat/FlutterMacOS.framework/Versions/A/FlutterMacOS"

  ARCHS="$(lipo -archs "$UNI_TMP/fat/FlutterMacOS.framework/Versions/A/FlutterMacOS")"
  echo "Universal FlutterMacOS archs: $ARCHS"
  echo "$ARCHS" | grep -q arm64
  echo "$ARCHS" | grep -q x86_64

  xcrun dsymutil \
    -o "$UNI_TMP/fat/FlutterMacOS.framework.dSYM" \
    "$UNI_TMP/fat/FlutterMacOS.framework/Versions/A/FlutterMacOS"
  strip -x -S "$UNI_TMP/fat/FlutterMacOS.framework/Versions/A/FlutterMacOS"

  xcodebuild -create-xcframework \
    -framework "$UNI_TMP/fat/FlutterMacOS.framework" \
    -debug-symbols "$UNI_TMP/fat/FlutterMacOS.framework.dSYM" \
    -output "$UNI_TMP/fw/FlutterMacOS.xcframework"
  test -d "$UNI_TMP/fw/FlutterMacOS.xcframework/macos-arm64_x86_64/FlutterMacOS.framework"
  (cd "$UNI_TMP/fw" && zip -qry -X ../framework.zip FlutterMacOS.xcframework)

  cp engine/src/out/host_release_arm64/universal/gen_snapshot_arm64 "$UNI_TMP/gs/gen_snapshot_arm64"
  cp engine/src/out/host_release/universal/gen_snapshot_x64 "$UNI_TMP/gs/gen_snapshot_x64"
  chmod +x "$UNI_TMP/gs/gen_snapshot_arm64" "$UNI_TMP/gs/gen_snapshot_x64"
  for gs in "$UNI_TMP/gs/gen_snapshot_arm64" "$UNI_TMP/gs/gen_snapshot_x64"; do
    GS_ARCHS="$(lipo -archs "$gs")"
    echo "$gs archs: $GS_ARCHS"
    echo "$GS_ARCHS" | grep -q arm64
    echo "$GS_ARCHS" | grep -q x86_64
    "$gs" --version
    if [ "$SKIP_VERIFY" != "1" ] && [ "$(uname -m)" = "arm64" ] && /usr/bin/pgrep -q oahd; then
      arch -arm64 "$gs" --version >/dev/null
      arch -x86_64 "$gs" --version >/dev/null
    fi
  done
  (cd "$UNI_TMP/gs" && zip -q -X ../gen_snapshot.zip gen_snapshot_arm64 gen_snapshot_x64)

  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --stage-dir "$STAGED_UPLOAD" \
    --map "$UNI_TMP/framework.zip=flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/framework.zip" \
    --map "$UNI_TMP/gen_snapshot.zip=flutter_infra_release/flutter/${ENGINE_REV}/darwin-x64-release/gen_snapshot.zip"
fi

# ---- macOS Android 3-ABI Host gen_snapshot ----
if [ "$WANT_MACOS_ANDROID" = "1" ]; then
  for spec in \
    "arm64:android_release_arm64:android-arm64-release" \
    "arm:android_release:android-arm-release" \
    "x64:android_release_x64:android-x64-release"
  do
    IFS=: read -r CPU OUT_DIR ARCHIVE_SUBDIR <<< "$spec"
    if [ "$SKIP_BUILD" != "1" ]; then
      echo "=== Building macOS Android host gen_snapshot ($CPU) ==="
      python3 shorebird/ci/loongbird/run_gn.py -- --android "--android-cpu=${CPU}" --runtime-mode=release
      ninja -C "engine/src/out/${OUT_DIR}" flutter/shell/platform/android:gen_snapshot
    fi
    ZIP_PATH="engine/src/out/${OUT_DIR}/zip_archives/${ARCHIVE_SUBDIR}/darwin-x64.zip"
    test -f "$ZIP_PATH"
    VERIFY_GS="$STAGED_TMP/android_gs_${CPU}"
    rm -rf "$VERIFY_GS" && mkdir -p "$VERIFY_GS"
    unzip -q "$ZIP_PATH" -d "$VERIFY_GS"
    chmod +x "$VERIFY_GS/gen_snapshot"
    GS_ARCHS="$(lipo -archs "$VERIFY_GS/gen_snapshot")"
    echo "[android-${CPU}] darwin-x64 gen_snapshot archs: $GS_ARCHS"
    echo "$GS_ARCHS" | grep -q arm64
    echo "$GS_ARCHS" | grep -q x86_64
    "$VERIFY_GS/gen_snapshot" --version
    python3 shorebird/ci/loongbird/upload_artifacts.py \
      --stage-dir "$STAGED_UPLOAD" \
      --map "${ZIP_PATH}=flutter_infra_release/flutter/${ENGINE_REV}/${ARCHIVE_SUBDIR}/darwin-x64.zip"
  done
fi

# ---- iOS ARM64 ----
if [ "$WANT_IOS_ARM64" = "1" ]; then
  HOST_PATCH="$REPO_ROOT/engine/src/flutter/third_party/updater/target/${PATCH_TARGET}/release/patch"
  DART_SDK_DIR="$REPO_ROOT/engine/src/flutter/prebuilts/macos-${HOST_ARCH}/dart-sdk"
  DART_BIN="$DART_SDK_DIR/bin/dart"

  if [ "$SKIP_BUILD" != "1" ]; then
    echo "=== Building iOS ARM64 ==="
    ensure_rust_target aarch64-apple-ios
    ensure_rust_target "$PATCH_TARGET"
    cargo build --release --target "$PATCH_TARGET" \
      --manifest-path engine/src/flutter/third_party/updater/patch/Cargo.toml
    python3 shorebird/ci/loongbird/run_gn.py -- --ios --runtime-mode=release --gn-args shorebird_runtime=true
    ninja -C engine/src/out/ios_release \
      flutter/shell/platform/darwin/ios:flutter_framework \
      flutter/lib/snapshot:create_macos_gen_snapshots \
      flutter/lib/snapshot:create_macos_analyze_snapshots \
      flutter/third_party/dart/runtime/vm:vm_platform_product
    (
      cd engine/src/flutter/third_party/dart/pkg/aot_tools
      unset PUB_HOSTED_URL
      "$DART_BIN" pub get --no-precompile
      "$DART_BIN" compile kernel bin/aot_tools.dart \
        -o "$REPO_ROOT/engine/src/out/ios_release/aot-tools.dill"
    )
  fi

  echo "=== Packaging iOS ARM64 ==="
  IOS_TMP="$STAGED_TMP/ios_arm64"
  mkdir -p "$IOS_TMP/dev" "$IOS_TMP/sim" "$IOS_TMP/art" "$IOS_TMP/bundle"

  cp -a engine/src/out/ios_release/Flutter.framework "$IOS_TMP/dev/Flutter.framework"
  xcrun dsymutil \
    -o "$IOS_TMP/dev/Flutter.framework.dSYM" \
    "$IOS_TMP/dev/Flutter.framework/Flutter"
  strip -x -S "$IOS_TMP/dev/Flutter.framework/Flutter"
  (cd "$IOS_TMP/dev" && zip -qry -X ../Flutter.framework.dSYM.zip Flutter.framework.dSYM)

  UPSTREAM_IOS_ZIP="$CACHE_ROOT/upstream_ios_artifacts_${UPSTREAM_ENGINE_REV}.zip"
  if [ ! -f "$UPSTREAM_IOS_ZIP" ]; then
    TMP_IOS_ZIP="${UPSTREAM_IOS_ZIP}.tmp.$$"
    rm -f "$TMP_IOS_ZIP"
    curl -fSL --retry 3 \
      "https://storage.googleapis.com/flutter_infra_release/flutter/${UPSTREAM_ENGINE_REV}/ios-release/artifacts.zip" \
      -o "$TMP_IOS_ZIP"
    unzip -tq "$TMP_IOS_ZIP" >/dev/null
    mv "$TMP_IOS_ZIP" "$UPSTREAM_IOS_ZIP"
  fi
  unzip -q "$UPSTREAM_IOS_ZIP" \
    'Flutter.xcframework/ios-arm64_x86_64-simulator/*' \
    -d "$IOS_TMP/sim"

  xcodebuild -create-xcframework \
    -framework "$IOS_TMP/dev/Flutter.framework" \
    -debug-symbols "$IOS_TMP/dev/Flutter.framework.dSYM" \
    -framework "$IOS_TMP/sim/Flutter.xcframework/ios-arm64_x86_64-simulator/Flutter.framework" \
    -output "$IOS_TMP/art/Flutter.xcframework"

  cp engine/src/out/ios_release/universal/gen_snapshot_arm64 "$IOS_TMP/art/gen_snapshot_arm64"
  cp engine/src/out/ios_release/analyze_snapshot_arm64 "$IOS_TMP/art/analyze_snapshot_arm64"
  chmod +x "$IOS_TMP/art/gen_snapshot_arm64" "$IOS_TMP/art/analyze_snapshot_arm64"
  cp LICENSE "$IOS_TMP/art/LICENSE"
  (cd "$IOS_TMP/art" && zip -qry -X ../artifacts.zip Flutter.xcframework gen_snapshot_arm64 analyze_snapshot_arm64 LICENSE)

  cp -a "$IOS_TMP/dev/Flutter.framework" "$IOS_TMP/bundle/"
  cp "$IOS_TMP/art/gen_snapshot_arm64" "$IOS_TMP/bundle/gen_snapshot_arm64"
  cp "$IOS_TMP/art/analyze_snapshot_arm64" "$IOS_TMP/bundle/analyze_snapshot_arm64"
  (cd "$IOS_TMP/bundle" && zip -qry -X ../ios-release-bundle.zip Flutter.framework gen_snapshot_arm64 analyze_snapshot_arm64)

  python3 shorebird/ci/loongbird/extract_engine_sbsy.py \
    --input "$IOS_TMP/dev/Flutter.framework.dSYM/Contents/Resources/DWARF/Flutter" \
    --arch arm64 \
    --output "$IOS_TMP/engine-symbols-ios-arm64.sbsy.gz" \
    --require-symbol "Engine::Run" \
    --require-symbol "shorebird_report_crash"

  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --zip-file "${HOST_PATCH}=$IOS_TMP/patch-darwin-${HOST_ARCH}.zip:patch" \
    --stage-dir "$STAGED_UPLOAD" \
    --map "$IOS_TMP/artifacts.zip=flutter_infra_release/flutter/${ENGINE_REV}/ios-release/artifacts.zip" \
    --map "$IOS_TMP/Flutter.framework.dSYM.zip=flutter_infra_release/flutter/${ENGINE_REV}/ios-release/Flutter.framework.dSYM.zip" \
    --map "$IOS_TMP/ios-release-bundle.zip=flutter_infra_release/flutter/${ENGINE_REV}/ios-release/ios-release-bundle.zip" \
    --map "engine/src/out/ios_release/aot-tools.dill=shorebird/${ENGINE_REV}/aot-tools.dill" \
    --map "$IOS_TMP/patch-darwin-${HOST_ARCH}.zip=shorebird/${ENGINE_REV}/patch-darwin-${HOST_ARCH}.zip" \
    --map "$IOS_TMP/engine-symbols-ios-arm64.sbsy.gz=shorebird/${ENGINE_REV}/engine-symbols-ios-arm64.sbsy.gz"

  if [ "$SKIP_VERIFY" != "1" ]; then
    python3 shorebird/ci/loongbird/upload_artifacts.py \
      --stage-dir "$STAGED_VERIFY/ios_arm64" \
      --map "$IOS_TMP/artifacts.zip=flutter_infra_release/flutter/${ENGINE_REV}/ios-release/artifacts.zip" \
      --map "$IOS_TMP/Flutter.framework.dSYM.zip=flutter_infra_release/flutter/${ENGINE_REV}/ios-release/Flutter.framework.dSYM.zip" \
      --map "$IOS_TMP/ios-release-bundle.zip=flutter_infra_release/flutter/${ENGINE_REV}/ios-release/ios-release-bundle.zip" \
      --map "engine/src/out/ios_release/aot-tools.dill=shorebird/${ENGINE_REV}/aot-tools.dill" \
      --map "$IOS_TMP/patch-darwin-${HOST_ARCH}.zip=shorebird/${ENGINE_REV}/patch-darwin-${HOST_ARCH}.zip" \
      --map "$IOS_TMP/engine-symbols-ios-arm64.sbsy.gz=shorebird/${ENGINE_REV}/engine-symbols-ios-arm64.sbsy.gz"
    python3 shorebird/ci/loongbird/verify_mobile_engine.py \
      --target ios \
      --artifacts-dir "$STAGED_VERIFY/ios_arm64" \
      --engine-rev "$ENGINE_REV" \
      --dart-sdk "$DART_SDK_DIR" \
      --platform-dill "$REPO_ROOT/engine/src/out/ios_release/vm_platform_product.dill" \
      --patch-bin "$HOST_PATCH"
  fi
fi

if [ "$USE_SCCACHE" = "1" ] && command -v sccache >/dev/null 2>&1; then
  sccache --show-stats || true
fi

echo "=== Staged artifact SHA-256 checksums ==="
python3 - "$STAGED_UPLOAD" <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
for p in sorted(f for f in root.rglob('*') if f.is_file()):
    h = hashlib.sha256()
    with p.open('rb') as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b''):
            h.update(chunk)
    print(f'{h.hexdigest()}  {p.relative_to(root).as_posix()}')
PY

if [ "$DO_UPLOAD" = "1" ]; then
  echo "=== Uploading staged artifacts to $GITHUB_REPO @ engine-$ENGINE_REV ==="
  GITHUB_REF_NAME="$REF_NAME" \
  GITHUB_SHA="$HEAD_SHA" \
  GITHUB_REPOSITORY="$GITHUB_REPO" \
  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --upload-dir "$STAGED_UPLOAD" \
    --upload-github-release \
    --github-repo "$GITHUB_REPO" \
    --engine-rev "$ENGINE_REV" \
    --upstream-engine-rev "$UPSTREAM_ENGINE_REV" \
    --flutter-revision "$HEAD_SHA" \
    --skip-metadata-refresh \
    --write-manifest-snippet "$STAGE_ROOT/engine_artifacts_snippet.json"
  echo "Upload finished. Run loongbird_publish_release.yml (strict=true) to aggregate remaining cloud shards, verify all URLs, refresh Release metadata, and sync engine_artifacts.json."
else
  echo "Artifacts staged under: $STAGED_UPLOAD (pass --upload to publish to $GITHUB_REPO @ engine-$ENGINE_REV)"
fi
