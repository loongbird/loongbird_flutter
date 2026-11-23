#!/bin/bash
# Copyright (c) 2025 Huawei Device Co., Ltd. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE_HW file.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
LOG_DIR="$WORK_DIR/Archive/out/unit_tests_logs"
LOG_FILE="$LOG_DIR/init_env_$TIMESTAMP.log"

# 加载公共函数库
source "$SCRIPT_DIR/test_utils.sh"

# 设置共享 PUB_CACHE
SHARED_PUB_CACHE="$WORK_DIR/pub_cache_shared"
export PUB_CACHE="$SHARED_PUB_CACHE"

mkdir -p "$LOG_DIR"
mkdir -p "$PUB_CACHE"

# 保存 PUB_CACHE 路径
PUB_CACHE_FILE="$LOG_DIR/pub_cache_path.txt"
echo "$SHARED_PUB_CACHE" > "$PUB_CACHE_FILE"

print_log_on_exit() {
    echo "========== LOG FILE CONTENT ($LOG_FILE) =========="
    cat "$LOG_FILE"
    echo "========== END OF LOG FILE =========="
}

trap print_log_on_exit EXIT

log_step "Initializing Flutter Test Environment"
log_info "PUB_CACHE: $SHARED_PUB_CACHE | Log: $LOG_FILE"

log_step "Step 1/3: Pre-warm Flutter tool"
flutter --version >> "$LOG_FILE" 2>&1
exit_code=$?
if [ $exit_code -eq 0 ]; then
    log_info "Flutter tool ready"
else
    log_error "Flutter tool not available (exit code: $exit_code)"
    exit 1
fi

INIT_PACKAGES=(
    "packages/flutter"
    "packages/flutter_test"
    "packages/flutter_tools"
    "packages/flutter_driver"
    "packages/integration_test"
    "packages/flutter_localizations"
    "packages/flutter_goldens"
    "packages/flutter_web_plugins"
    "packages/fuchsia_remote_debug_protocol"
    "dev/a11y_assessments"
    "dev/bots"
    "dev/tools"
    "dev/devicelab"
    "dev/snippets"
    "dev/customer_testing"
    "dev/packages_autoroller"
    "dev/tracing_tests"
    "dev/manual_tests"
    "dev/integration_tests/ui"
    "dev/integration_tests/link_hook"
    "dev/integration_tests/flutter_gallery"
    "dev/integration_tests/hook_user_defines"
    "dev/integration_tests/widget_preview_scaffold"
)

log_step "Step 2/3: Apply OHOS pubspec and initialize test packages"

OHOS_PUBSPEC="$SCRIPT_DIR/../resources/pubspec_ohos.yaml"
ROOT_PUBSPEC="$SCRIPT_DIR/../../pubspec.yaml"

if [ -f "$OHOS_PUBSPEC" ]; then
    cp "$OHOS_PUBSPEC" "$ROOT_PUBSPEC"
    log_info "Replaced root pubspec.yaml with OHOS version (skipped Android/iOS/macOS/Windows workspace entries)"
else
    log_warn "OHOS pubspec not found at $OHOS_PUBSPEC, using original pubspec.yaml"
fi

# CN CI machines hit flaky HTTP/2 framing errors when git clones github.com
# git dependencies via pub (3.47-unique: dev/tools -> flutter/skills; see
# sdk-unit build 20261113-1-00020). Force HTTP/1.1 for github.com for the
# rest of the job (init pub gets + all shards). Cross-step by design: CI
# steps are separate shells, so this goes through ~/.gitconfig and is
# cleaned up at the end of the last consumer (run_parallel_shards.sh).
git config --global http.https://github.com.version HTTP/1.1 || true

for pkg in "${INIT_PACKAGES[@]}"; do
    pkg_path="$SCRIPT_DIR/../../$pkg"
    pkg_name=$(basename "$pkg")

    if ! init_package "$pkg_path" 300 "$LOG_FILE"; then
        log_error "Failed: $pkg_name"
        exit 1
    fi
done
write_log "$LOG_FILE" "INFO" "Initialization completed!"

log_step "Step 2.5/3: Pre-build unit test assets for packages/flutter"
(
  cd "$SCRIPT_DIR/../../packages/flutter"
  # 3.47 CI (build 20261113-1-00035): this exact command hung >4h here with
  # zero output while 3.35/3.44 finish it in ~2min, and the same commit passes
  # locally on Windows. Bound it and stream output to console so a recurrence
  # is visible in the CI log and cannot eat the whole 4h build budget.
  timeout -k 60 900 flutter test --no-pub --reporter=compact test/physics/newton_test.dart 2>&1 | tee -a "$LOG_FILE"
  rc=${PIPESTATUS[0]}
  if [ $rc -eq 124 ]; then
      log_warn "Pre-build timed out after 900s (see console output above for where it stopped)"
  elif [ $rc -ne 0 ]; then
      log_warn "Pre-build failed (exit $rc), shards will build assets on demand"
  fi
)
if [ -d "$SCRIPT_DIR/../../packages/flutter/build/unit_test_assets" ]; then
    log_info "Unit test assets pre-built successfully"
else
    log_warn "Unit test assets pre-build may have failed, shards will build on demand"
fi

log_step "Step 3/3: Clean Flutter tool locks"
clean_flutter_locks "$SCRIPT_DIR/../.."

log_step "Complete: all packages initialized"

trap - EXIT
