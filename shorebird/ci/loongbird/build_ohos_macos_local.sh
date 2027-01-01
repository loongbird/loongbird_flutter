#!/usr/bin/env bash
# Local macOS OHOS host-tools builder, packager, verifier, and GitHub Release
# uploader for Loongbird Engine (OHOS flavor).
#
# Reuses shorebird/ci/loongbird/{run_gn.py,upload_artifacts.py,verify_ohos_engine.py}
# so local builds produce layout and asset names matching
# .github/workflows/loongbird_ohos_ci.yml (ohos-macos-tools).
#
# No credentials, personal paths, or host_debug targets are embedded or built.
# Upload authenticates via your existing `gh` CLI session.

set -euo pipefail

UPSTREAM_ENGINE_REV="${UPSTREAM_ENGINE_REV:-89c39edfdfae2949f6806e4a315c0c08522238b7}"
DEFAULT_OHOS_MAC_ARM64_SDK_URL="https://repo.huaweicloud.com/openharmony/os/6.0-Release/L2-SDK-MAC-M1-PUBLIC.tar.gz"
TARGETS="all"
GITHUB_REPO="${GITHUB_REPOSITORY:-}"
OHOS_NDK_HOME="${OHOS_NDK_HOME:-}"
OHOS_SDK_URL="${OHOS_SDK_URL:-$DEFAULT_OHOS_MAC_ARM64_SDK_URL}"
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
Usage: build_ohos_macos_local.sh [options]

Options:
  --targets LIST       Comma-separated targets: all, arm64, x64, universal (default: all).
                       Note: --upload with x64 requires universal so darwin-x64.zip
                       on the Release is never overwritten with a single-arch binary.
  --ohos-ndk-home DIR  Path to OpenHarmony Native NDK (contains llvm/ and sysroot/).
                       If unset, downloads & caches under <cache-root>/ohos_sdk.
  --ohos-sdk-url URL   OpenHarmony macOS ARM64 SDK archive URL
  --github-repo REPO   GitHub repo owner/name for Release upload
                       (default: detected via `gh repo view` or GITHUB_REPOSITORY)
  --stage-root DIR     Staging output root (default: <repo>/build/loongbird_ohos_local_release)
  --cache-root DIR     Cache dir for OHOS SDK & sccache
                       (default: ${XDG_CACHE_HOME:-$HOME/.cache}/loongbird)
  --sync               Run `gclient sync --no-history --shallow` with DEPS_ohos before building
  --force-sync         Overwrite existing .gclient (if present) and pass --delete_unversioned_trees
  --skip-build         Skip cargo/gn/ninja and only package/verify/upload existing out/
  --skip-verify        Skip verify_ohos_engine.py verification steps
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
    --ohos-ndk-home) OHOS_NDK_HOME="${2:?--ohos-ndk-home requires a value}"; shift 2 ;;
    --ohos-sdk-url) OHOS_SDK_URL="${2:?--ohos-sdk-url requires a value}"; shift 2 ;;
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
  echo "ERROR: build_ohos_macos_local.sh must be run on macOS." >&2
  exit 1
fi
if [ "$(uname -m)" != "arm64" ]; then
  echo "ERROR: build_ohos_macos_local.sh requires an Apple Silicon (arm64) Mac." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd -P)"
cd "$REPO_ROOT"

if [ ! -f DEPS_ohos ] || [ ! -f bin/internal/engine.version ]; then
  echo "ERROR: build_ohos_macos_local.sh must be run from the OHOS Flutter branch (DEPS_ohos required)." >&2
  exit 1
fi

ENGINE_REV="$(tr -d '[:space:]' < bin/internal/engine.version)"
HEAD_SHA="$(git rev-parse HEAD)"
REF_NAME="$(git rev-parse --abbrev-ref HEAD)"

if [ -z "$STAGE_ROOT" ]; then
  STAGE_ROOT="$REPO_ROOT/build/loongbird_ohos_local_release"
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

WANT_ARM64=0
WANT_X64=0
WANT_UNIVERSAL=0

TARGET_PARSED="$(
  python3 - "$TARGETS" <<'PY'
import sys
raw = sys.argv[1]
parts = [p.strip() for p in raw.split(',')]
if not parts or any(not p for p in parts):
    sys.exit('ERROR: --targets contains an empty entry.')
valid = {'all', 'arm64', 'x64', 'universal'}
for p in parts:
    if p not in valid:
        sys.exit(f"ERROR: unknown target '{p}'")
print('\n'.join(parts))
PY
)"
while IFS= read -r t; do
  case "$t" in
    all) WANT_ARM64=1; WANT_X64=1; WANT_UNIVERSAL=1 ;;
    arm64) WANT_ARM64=1 ;;
    x64) WANT_X64=1 ;;
    universal) WANT_UNIVERSAL=1 ;;
  esac
done <<< "$TARGET_PARSED"

if [ "$DO_UPLOAD" = "1" ] && [ "$WANT_X64" = "1" ] && [ "$WANT_UNIVERSAL" != "1" ]; then
  echo "ERROR: refusing --targets x64 --upload without universal (would overwrite universal darwin-x64.zip with single-arch x86_64)." >&2
  exit 1
fi

echo "=== Loongbird Local OHOS macOS Build Plan ==="
echo "Repo root   : $REPO_ROOT"
echo "Branch/HEAD : $REF_NAME @ ${HEAD_SHA:0:12}"
echo "ENGINE_REV  : $ENGINE_REV"
echo "Release     : $GITHUB_REPO @ engine-$ENGINE_REV"
echo "Host        : macOS $(sw_vers -productVersion) ($(uname -m))"
echo "Xcode       : $(xcodebuild -version 2>/dev/null | tr '\n' ' ' || echo 'not found')"
echo "OHOS NDK    : ${OHOS_NDK_HOME:-<auto-cache under $CACHE_ROOT/ohos_sdk>}"
echo "Stage root  : $STAGE_ROOT"
echo "Targets     : arm64=$WANT_ARM64 x64=$WANT_X64 universal=$WANT_UNIVERSAL"
echo "Flags       : sync=$DO_SYNC force_sync=$FORCE_SYNC skip_build=$SKIP_BUILD skip_verify=$SKIP_VERIFY upload=$DO_UPLOAD allow_dirty=$ALLOW_DIRTY dry_run=$DRY_RUN"

planned_rel_paths() {
  if [ "$WANT_ARM64" = "1" ]; then
    echo "flutter_infra_release/flutter/${ENGINE_REV}/ohos-arm64-release/darwin-arm64.zip"
    echo "shorebird/${ENGINE_REV}/aot-tools.dill"
    echo "shorebird/${ENGINE_REV}/patch-darwin-arm64.zip"
  fi
  if [ "$WANT_X64" = "1" ]; then
    echo "flutter_infra_release/flutter/${ENGINE_REV}/ohos-arm64-release/darwin-x64.zip"
    echo "shorebird/${ENGINE_REV}/aot-tools.dill"
    echo "shorebird/${ENGINE_REV}/patch-darwin-x64.zip"
  fi
  if [ "$WANT_UNIVERSAL" = "1" ]; then
    echo "flutter_infra_release/flutter/${ENGINE_REV}/ohos-arm64-release/darwin-x64.zip"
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

for cmd in git python3 ninja cargo rustup lipo zip unzip curl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command '$cmd' not found in PATH." >&2
    exit 1
  fi
done
if [ "$DO_UPLOAD" = "1" ]; then
  command -v gh >/dev/null 2>&1 || { echo "ERROR: 'gh' CLI required for --upload." >&2; exit 1; }
  gh auth status >/dev/null 2>&1 || { echo "ERROR: 'gh' is not authenticated. Run 'gh auth login'." >&2; exit 1; }
fi

if [ "$SKIP_VERIFY" != "1" ] && [ "$WANT_X64" = "1" ]; then
  if ! /usr/bin/pgrep -q oahd; then
    echo "ERROR: Rosetta 2 is required to verify OHOS macOS x64 tools on Apple Silicon. Run: softwareupdate --install-rosetta --agree-to-license" >&2
    exit 1
  fi
fi

if [ "$SKIP_BUILD" = "1" ]; then
  ARGS_FILE="engine/src/out/ohos_release_arm64/args.gn"
  if [ ! -f "$ARGS_FILE" ]; then
    echo "ERROR: --skip-build requires existing $ARGS_FILE" >&2
    exit 1
  fi
  if ! grep -Fq "engine_version = \"${ENGINE_REV}\"" "$ARGS_FILE" && ! grep -Fq "engine_version=\"${ENGINE_REV}\"" "$ARGS_FILE"; then
    echo "ERROR: $ARGS_FILE does not match current ENGINE_REV ($ENGINE_REV). Rebuild without --skip-build." >&2
    exit 1
  fi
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

if [ "$SKIP_BUILD" != "1" ]; then
  if [ -z "$OHOS_NDK_HOME" ]; then
    SDK_HASH="$(printf '%s' "$OHOS_SDK_URL" | shasum -a 256 | cut -c1-12)"
    SDK_CACHE="$CACHE_ROOT/ohos_sdk/macos-arm64-$SDK_HASH"
    SDK_EXTRACT="$SDK_CACHE/native_extract"
    if [ ! -d "$SDK_EXTRACT" ]; then
      SDK_TMP="${SDK_CACHE}.tmp.$$"
      rm -rf "$SDK_TMP"
      mkdir -p "$SDK_TMP/native_extract"
      echo "Downloading OpenHarmony macOS ARM64 SDK from $OHOS_SDK_URL ..."
      curl -fSL --retry 3 "$OHOS_SDK_URL" -o "$SDK_TMP/sdk.tar.gz"
      tar -xzf "$SDK_TMP/sdk.tar.gz" -C "$SDK_TMP" '*native*.zip'
      rm -f "$SDK_TMP/sdk.tar.gz"
      NATIVE_ZIP="$(find "$SDK_TMP" -name '*native*.zip' | head -n 1)"
      test -f "$NATIVE_ZIP"
      unzip -tq "$NATIVE_ZIP" >/dev/null
      unzip -q "$NATIVE_ZIP" -d "$SDK_TMP/native_extract"
      rm -f "$NATIVE_ZIP"
      CAND_NDK="$(find "$SDK_TMP/native_extract" -maxdepth 3 -type d -name 'native' | head -n 1)"
      test -x "$CAND_NDK/llvm/bin/clang"
      test -d "$CAND_NDK/sysroot"
      rm -rf "$SDK_CACHE"
      mv "$SDK_TMP" "$SDK_CACHE"
    fi
    OHOS_NDK_HOME="$(find "$SDK_EXTRACT" -maxdepth 3 -type d -name 'native' | head -n 1)"
  fi
  test -x "$OHOS_NDK_HOME/llvm/bin/clang" || { echo "ERROR: invalid OHOS_NDK_HOME: $OHOS_NDK_HOME" >&2; exit 1; }
  test -d "$OHOS_NDK_HOME/sysroot" || { echo "ERROR: missing sysroot under OHOS_NDK_HOME: $OHOS_NDK_HOME" >&2; exit 1; }
  echo "Using OHOS_NDK_HOME: $OHOS_NDK_HOME"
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
    "deps_file": "DEPS_ohos",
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
mkdir -p "$STAGED_UPLOAD" "$STAGED_TMP/arm64" "$STAGED_TMP/x64" "$STAGED_TMP/universal" "$STAGED_VERIFY" "$CACHE_ROOT"

ensure_rust_target() {
  local target="$1"
  if ! rustup target list --installed | grep -qx "$target"; then
    rustup target add "$target"
  fi
}

DART_SDK_DIR="$REPO_ROOT/engine/src/flutter/prebuilts/macos-arm64/dart-sdk"
DART_BIN="$DART_SDK_DIR/bin/dart"

if [ "$SKIP_BUILD" != "1" ]; then
  echo "=== Building OHOS macOS Host Tools (arm64=$WANT_ARM64 x64=$WANT_X64 universal=$WANT_UNIVERSAL) ==="
  if [ "$WANT_ARM64" = "1" ]; then
    ensure_rust_target aarch64-apple-darwin
    cargo build --release --target aarch64-apple-darwin \
      --manifest-path engine/src/flutter/third_party/updater/patch/Cargo.toml
  fi
  if [ "$WANT_X64" = "1" ]; then
    ensure_rust_target x86_64-apple-darwin
    cargo build --release --target x86_64-apple-darwin \
      --manifest-path engine/src/flutter/third_party/updater/patch/Cargo.toml
  fi

  python3 shorebird/ci/loongbird/run_gn.py -- \
    --ohos \
    --ohos-cpu=arm64 \
    --runtime-mode=release \
    --target-sysroot "$OHOS_NDK_HOME/sysroot" \
    --target-toolchain "$OHOS_NDK_HOME/llvm" \
    --target-triple arm64-linux-ohos \
    --embedder-for-target \
    --disable-desktop-embeddings \
    --no-build-embedder-examples \
    --ohos-api-int 13 \
    --unuse-bisheng

  NINJA_TARGETS=()
  if [ "$WANT_ARM64" = "1" ] || [ "$WANT_UNIVERSAL" = "1" ]; then
    NINJA_TARGETS+=(flutter/shell/platform/ohos:gen_snapshot flutter/shell/platform/ohos:analyze_snapshot)
  fi
  if [ "$WANT_X64" = "1" ] || [ "$WANT_UNIVERSAL" = "1" ]; then
    NINJA_TARGETS+=(flutter/shell/platform/ohos:mac_x64_host_tools)
  fi
  if [ "$WANT_ARM64" = "1" ] || [ "$WANT_X64" = "1" ]; then
    NINJA_TARGETS+=(flutter/third_party/dart/runtime/vm:vm_platform_product)
  fi
  ninja -C engine/src/out/ohos_release_arm64 "${NINJA_TARGETS[@]}"

  if [ "$WANT_ARM64" = "1" ] || [ "$WANT_X64" = "1" ]; then
    (
      cd engine/src/flutter/third_party/dart/pkg/aot_tools
      unset PUB_HOSTED_URL
      "$DART_BIN" pub get --no-precompile
      "$DART_BIN" compile kernel bin/aot_tools.dart \
        -o "$REPO_ROOT/engine/src/out/ohos_release_arm64/aot-tools.dill"
    )
  fi
fi

echo "=== Staging OHOS macOS Host Tools ==="
if [ "$WANT_ARM64" = "1" ] || [ "$WANT_UNIVERSAL" = "1" ]; then
  unzip -q engine/src/out/ohos_release_arm64/zip_archives/ohos-arm64-release/darwin-x64.zip -d "$STAGED_TMP/arm64"
  unzip -q engine/src/out/ohos_release_arm64/zip_archives/ohos-arm64-release/analyze-snapshot-darwin-x64.zip -d "$STAGED_TMP/arm64"
  chmod +x "$STAGED_TMP/arm64/gen_snapshot" "$STAGED_TMP/arm64/analyze_snapshot"
  lipo -archs "$STAGED_TMP/arm64/gen_snapshot" | grep -q arm64
  lipo -archs "$STAGED_TMP/arm64/analyze_snapshot" | grep -q arm64
fi

if [ "$WANT_ARM64" = "1" ]; then
  (cd "$STAGED_TMP/arm64" && zip -q ../darwin-arm64.zip gen_snapshot analyze_snapshot)
  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --zip-file "engine/src/flutter/third_party/updater/target/aarch64-apple-darwin/release/patch=$STAGED_TMP/patch-darwin-arm64.zip:patch" \
    --stage-dir "$STAGED_UPLOAD" \
    --map "$STAGED_TMP/darwin-arm64.zip=flutter_infra_release/flutter/${ENGINE_REV}/ohos-arm64-release/darwin-arm64.zip" \
    --map "engine/src/out/ohos_release_arm64/aot-tools.dill=shorebird/${ENGINE_REV}/aot-tools.dill" \
    --map "$STAGED_TMP/patch-darwin-arm64.zip=shorebird/${ENGINE_REV}/patch-darwin-arm64.zip"
  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --stage-dir "$STAGED_VERIFY/arm64" \
    --map "$STAGED_TMP/darwin-arm64.zip=flutter_infra_release/flutter/${ENGINE_REV}/ohos-arm64-release/darwin-arm64.zip" \
    --map "engine/src/out/ohos_release_arm64/aot-tools.dill=shorebird/${ENGINE_REV}/aot-tools.dill" \
    --map "$STAGED_TMP/patch-darwin-arm64.zip=shorebird/${ENGINE_REV}/patch-darwin-arm64.zip"
fi

if [ "$WANT_X64" = "1" ] || [ "$WANT_UNIVERSAL" = "1" ]; then
  cp engine/src/out/ohos_release_arm64/clang_x64/gen_snapshot "$STAGED_TMP/x64/gen_snapshot"
  cp engine/src/out/ohos_release_arm64/clang_x64/analyze_snapshot "$STAGED_TMP/x64/analyze_snapshot"
  chmod +x "$STAGED_TMP/x64/gen_snapshot" "$STAGED_TMP/x64/analyze_snapshot"
  lipo -archs "$STAGED_TMP/x64/gen_snapshot" | grep -q x86_64
  lipo -archs "$STAGED_TMP/x64/analyze_snapshot" | grep -q x86_64
fi

if [ "$WANT_X64" = "1" ]; then
  lipo -archs engine/src/flutter/third_party/updater/target/x86_64-apple-darwin/release/patch | grep -q x86_64
  (cd "$STAGED_TMP/x64" && zip -q ../darwin-x64.zip gen_snapshot analyze_snapshot)
  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --zip-file "engine/src/flutter/third_party/updater/target/x86_64-apple-darwin/release/patch=$STAGED_TMP/patch-darwin-x64.zip:patch" \
    --stage-dir "$STAGED_UPLOAD" \
    --map "$STAGED_TMP/darwin-x64.zip=flutter_infra_release/flutter/${ENGINE_REV}/ohos-arm64-release/darwin-x64.zip" \
    --map "engine/src/out/ohos_release_arm64/aot-tools.dill=shorebird/${ENGINE_REV}/aot-tools.dill" \
    --map "$STAGED_TMP/patch-darwin-x64.zip=shorebird/${ENGINE_REV}/patch-darwin-x64.zip"
  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --stage-dir "$STAGED_VERIFY/x64" \
    --map "$STAGED_TMP/darwin-x64.zip=flutter_infra_release/flutter/${ENGINE_REV}/ohos-arm64-release/darwin-x64.zip" \
    --map "engine/src/out/ohos_release_arm64/aot-tools.dill=shorebird/${ENGINE_REV}/aot-tools.dill" \
    --map "$STAGED_TMP/patch-darwin-x64.zip=shorebird/${ENGINE_REV}/patch-darwin-x64.zip"
fi

# Always stage universal darwin-x64.zip LAST so it overwrites single-arch x64.
if [ "$WANT_UNIVERSAL" = "1" ]; then
  for bin in gen_snapshot analyze_snapshot; do
    lipo -create "$STAGED_TMP/arm64/${bin}" "$STAGED_TMP/x64/${bin}" -output "$STAGED_TMP/universal/${bin}"
    chmod +x "$STAGED_TMP/universal/${bin}"
    ARCHS="$(lipo -archs "$STAGED_TMP/universal/${bin}")"
    echo "Universal ${bin} archs: ${ARCHS}"
    echo "$ARCHS" | grep -q "arm64"
    echo "$ARCHS" | grep -q "x86_64"
    if [ "$SKIP_VERIFY" != "1" ] && /usr/bin/pgrep -q oahd; then
      local_ver_flag="--version"
      if [ "${bin}" = "analyze_snapshot" ]; then
        local_ver_flag="--sdk_version"
      fi
      arch -arm64 "$STAGED_TMP/universal/${bin}" "$local_ver_flag" >/dev/null
      arch -x86_64 "$STAGED_TMP/universal/${bin}" "$local_ver_flag" >/dev/null
    fi
  done
  (cd "$STAGED_TMP/universal" && zip -q ../darwin-universal-x64.zip gen_snapshot analyze_snapshot)
  python3 shorebird/ci/loongbird/upload_artifacts.py \
    --stage-dir "$STAGED_UPLOAD" \
    --map "$STAGED_TMP/darwin-universal-x64.zip=flutter_infra_release/flutter/${ENGINE_REV}/ohos-arm64-release/darwin-x64.zip"
fi

if [ "$SKIP_VERIFY" != "1" ]; then
  if [ "$WANT_ARM64" = "1" ]; then
    echo "=== Verifying macOS ARM64 OHOS host tools ==="
    python3 shorebird/ci/loongbird/verify_ohos_engine.py \
      --artifacts-dir "$STAGED_VERIFY/arm64" \
      --engine-rev "$ENGINE_REV" \
      --host-os darwin \
      --host-arch arm64 \
      --host-tools-only \
      --dart-sdk "$DART_SDK_DIR" \
      --platform-dill "$REPO_ROOT/engine/src/out/ohos_release_arm64/vm_platform_product.dill"
  fi
  if [ "$WANT_X64" = "1" ]; then
    echo "=== Verifying macOS x64 OHOS host tools (Rosetta 2) ==="
    python3 shorebird/ci/loongbird/verify_ohos_engine.py \
      --artifacts-dir "$STAGED_VERIFY/x64" \
      --engine-rev "$ENGINE_REV" \
      --host-os darwin \
      --host-arch x64 \
      --host-tools-only \
      --dart-sdk "$DART_SDK_DIR" \
      --platform-dill "$REPO_ROOT/engine/src/out/ohos_release_arm64/vm_platform_product.dill"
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
