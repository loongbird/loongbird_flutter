// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/common/shorebird/updater.h"

#include <limits>

#include "flutter/fml/logging.h"

#if SHOREBIRD_PLATFORM_SUPPORTED
#include "flutter/shell/common/shorebird/engine_callbacks.h"
#include "third_party/updater/library/include/updater_dart.h"
#include "third_party/updater/library/include/updater_engine.h"
#endif

namespace flutter {
namespace shorebird {

uint8_t SelectCrashFrames(const uint8_t* raw_images,
                          const uint64_t* raw_offsets,
                          size_t raw_count,
                          bool patch_booted,
                          uint8_t* out_kinds,
                          uint64_t* out_offsets) {
  uint8_t count = 0;
  for (size_t i = 0; i < raw_count && count < kMaxCrashFrames; ++i) {
    uint8_t kind;
    switch (raw_images[i]) {
      case kDartFrameImageBase:
        kind = kCrashImageRelease;
        break;
      case kDartFrameImageIsolate:
        kind = patch_booted ? kCrashImageVmcode : kCrashImageRelease;
        break;
      default:
        continue;
    }
    out_kinds[count] = kind;
    out_offsets[count] = raw_offsets[i];
    ++count;
  }
  return count;
}

std::vector<uint64_t> ParseVirtPcOffsets(std::string_view stack_trace) {
  std::vector<uint64_t> offsets;
  size_t line_start = 0;
  while (line_start < stack_trace.size() && offsets.size() < kMaxCrashFrames) {
    size_t line_end = stack_trace.find('\n', line_start);
    if (line_end == std::string_view::npos) {
      line_end = stack_trace.size();
    }
    std::string_view line =
        stack_trace.substr(line_start, line_end - line_start);
    line_start = line_end + 1;

    // Trim leading spaces/tabs and require a frame line starting with '#'.
    size_t first = line.find_first_not_of(" \t");
    if (first == std::string_view::npos || line[first] != '#') {
      continue;
    }
    constexpr std::string_view kVirtPrefix = " virt ";
    size_t virt_pos = line.find(kVirtPrefix, first);
    if (virt_pos == std::string_view::npos) {
      continue;
    }
    size_t hex_pos = virt_pos + kVirtPrefix.size();
    if (hex_pos + 2 <= line.size() && line[hex_pos] == '0' &&
        (line[hex_pos + 1] == 'x' || line[hex_pos + 1] == 'X')) {
      hex_pos += 2;
    }
    uint64_t value = 0;
    size_t digits = 0;
    bool overflow = false;
    while (hex_pos < line.size()) {
      char c = line[hex_pos];
      uint64_t nibble = 0;
      if (c >= '0' && c <= '9') {
        nibble = static_cast<uint64_t>(c - '0');
      } else if (c >= 'a' && c <= 'f') {
        nibble = static_cast<uint64_t>(c - 'a' + 10);
      } else if (c >= 'A' && c <= 'F') {
        nibble = static_cast<uint64_t>(c - 'A' + 10);
      } else {
        break;
      }
      if (value > (std::numeric_limits<uint64_t>::max() >> 4)) {
        overflow = true;
        break;
      }
      value = (value << 4) | nibble;
      ++digits;
      ++hex_pos;
    }
    if (digits > 0 && !overflow) {
      offsets.push_back(value);
    }
  }
  return offsets;
}

// Static member definitions
std::unique_ptr<Updater> Updater::instance_;
std::mutex Updater::instance_mutex_;
std::mutex Updater::launch_mutex_;
std::atomic<LaunchMachine> Updater::launch_machine_{LaunchMachine{}};
std::mutex Updater::boot_patch_mutex_;
std::optional<BootPatch> Updater::boot_patch_;

Updater& Updater::Instance() {
  std::lock_guard<std::mutex> lock(instance_mutex_);
  if (!instance_) {
#if SHOREBIRD_PLATFORM_SUPPORTED
    instance_ = std::make_unique<RealUpdater>();
#else
    instance_ = std::make_unique<NoOpUpdater>();
#endif
  }
  return *instance_;
}

void Updater::SetInstanceForTesting(std::unique_ptr<Updater> instance) {
  std::lock_guard<std::mutex> lock(instance_mutex_);
  instance_ = std::move(instance);
}

void Updater::ResetInstanceForTesting() {
  std::lock_guard<std::mutex> lock(instance_mutex_);
  instance_.reset();
}

void Updater::ResetLaunchStateForTesting() {
  {
    std::lock_guard<std::mutex> lock(boot_patch_mutex_);
    boot_patch_.reset();
  }
  std::lock_guard<std::mutex> lock(launch_mutex_);
  launch_machine_.store(LaunchMachine{});
}

bool Updater::Init(const AppConfig& config) {
  bool result = DoInit(config);
  if (result) {
    HandleLaunchEvent(LaunchEvent::kConfigure);
  }
  return result;
}

bool Updater::IsInitialized() {
  return launch_machine_.load().configured;
}

BootPatch Updater::ChooseBootPatch() {
  std::lock_guard<std::mutex> lock(boot_patch_mutex_);
  if (boot_patch_.has_value()) {
    return *boot_patch_;
  }
  ValidateNextBootPatch();
  // Kept even if Init failed: an iOS launch before the device's first unlock
  // can't read the updater's state, and runs the release for the life of the
  // process, whatever a later engine could read.
  boot_patch_ = BootPatch{NextBootPatchPath(), NextBootPatchAssetsDir()};
  return *boot_patch_;
}

void Updater::ForgetBootPatch() {
  std::lock_guard<std::mutex> lock(boot_patch_mutex_);
  if (boot_patch_) {
    boot_patch_ = BootPatch{};
  }
}

std::string Updater::BootPatchAssetsDir() {
  if (!IsInitialized()) {
    return "";
  }
  std::lock_guard<std::mutex> lock(boot_patch_mutex_);
  return boot_patch_ ? boot_patch_->assets_dir : "";
}

void Updater::ReportLaunchStart() {
  HandleLaunchEvent(LaunchEvent::kLaunchStart);
}

void Updater::ReportLaunchPaused() {
  HandleLaunchEvent(LaunchEvent::kShellBuilt);
}

void Updater::ReportLaunchResumed() {
  HandleLaunchEvent(LaunchEvent::kRunBegin);
}

void Updater::ReportLaunchSuccess() {
  HandleLaunchEvent(LaunchEvent::kRunSucceeded);
}

void Updater::ReportLaunchFailure() {
  // Even if an outcome was already reported: a later window's load can fail.
  ForgetBootPatch();
  HandleLaunchEvent(LaunchEvent::kLaunchFailed);
}

void Updater::ReportRunFailure() {
  HandleLaunchEvent(LaunchEvent::kRunFailed);
}

void Updater::HandleLaunchEvent(LaunchEvent event) {
  const LaunchMachine seen = launch_machine_.load();
  const LaunchTransition fast = NextLaunchState(seen, event);
  if (fast.actions == kNoAction && fast.next == seen) {
    return;
  }

  uint32_t actions;
  {
    std::lock_guard<std::mutex> lock(launch_mutex_);
    const LaunchTransition transition =
        NextLaunchState(launch_machine_.load(), event);
    launch_machine_.store(transition.next);
    actions = transition.actions;
    if (actions & kForwardStart) {
      DoReportLaunchStart();
    }
    if (actions & kForwardPaused) {
      DoReportLaunchPaused();
    }
    if (actions & kForwardResumed) {
      DoReportLaunchResumed();
    }
    if (actions & kForwardSuccess) {
      DoReportLaunchSuccess();
    }
    if (actions & kForwardFailure) {
      DoReportLaunchFailure();
    }
  }

  if (actions & kForwardFailure) {
    ForgetBootPatch();
  }

  if (actions & kUpdaterNotConfigured) {
    FML_LOG(INFO) << "Shorebird updater not configured, not checking for "
                     "updates.";
  }
  if (actions & kStartUpdateThread) {
    if (ShouldAutoUpdate()) {
      FML_LOG(INFO) << "Starting Shorebird update";
      StartUpdateThread();
    } else {
      FML_LOG(INFO)
          << "Shorebird auto_update disabled, not checking for updates.";
    }
  }
}

#if SHOREBIRD_PLATFORM_SUPPORTED
// RealUpdater implementation - wraps the Rust C API

bool RealUpdater::DoInit(const AppConfig& config) {
  // Convert paths to C strings
  std::vector<const char*> c_paths;
  c_paths.reserve(config.original_libapp_paths.size());
  for (const auto& path : config.original_libapp_paths) {
    c_paths.push_back(path.c_str());
  }

  // Zero-initialize so fields not set by this wrapper are always null.
  AppParameters params = {};
  params.release_version = config.release_version.c_str();
  params.original_libapp_paths = c_paths.data();
  params.original_libapp_paths_size = static_cast<int>(c_paths.size());
  params.app_storage_dir = config.app_storage_dir.c_str();
  params.code_cache_dir = config.code_cache_dir.c_str();
  params.host_bundle_id =
      config.host_bundle_id.empty() ? nullptr : config.host_bundle_id.c_str();

  // Convert our FileCallbacks to the Rust struct
  ::FileCallbacks rust_callbacks;
  rust_callbacks.open = config.file_callbacks.open;
  rust_callbacks.read = config.file_callbacks.read;
  rust_callbacks.seek = config.file_callbacks.seek;
  rust_callbacks.close = config.file_callbacks.close;

  // Register BoringSSL signature verifier and platform HTTP client before init.
  shorebird_set_engine_callbacks(&UpdaterEngineCallbacks());
  return shorebird_init(&params, rust_callbacks, config.yaml_config.c_str());
}

void RealUpdater::ValidateNextBootPatch() {
  shorebird_validate_next_boot_patch();
}

std::string RealUpdater::NextBootPatchPath() {
  char* c_path = shorebird_next_boot_patch_path();
  if (c_path == nullptr) {
    return "";
  }
  std::string path(c_path);
  shorebird_free_string(c_path);
  return path;
}

std::string RealUpdater::NextBootPatchAssetsDir() {
  char* c_path = shorebird_next_boot_patch_assets_dir();
  if (c_path == nullptr) {
    return "";
  }
  std::string path(c_path);
  shorebird_free_string(c_path);
  return path;
}

void RealUpdater::DoReportLaunchStart() {
  shorebird_report_launch_start();
}

void RealUpdater::DoReportLaunchPaused() {
  shorebird_report_launch_paused();
}

void RealUpdater::DoReportLaunchResumed() {
  shorebird_report_launch_resumed();
}

void RealUpdater::DoReportLaunchSuccess() {
  shorebird_report_launch_success();
}

void RealUpdater::DoReportLaunchFailure() {
  shorebird_report_launch_failure();
}

bool RealUpdater::ShouldAutoUpdate() {
  return shorebird_should_auto_update();
}

void RealUpdater::StartUpdateThread() {
  shorebird_start_update_thread();
}

void RealUpdater::ProtectedDataAvailable() {
  shorebird_protected_data_available();
}

uintptr_t RealUpdater::CurrentBootPatchNumber() {
  return shorebird_current_boot_patch_number();
}

bool RealUpdater::IsCrashReportingEnabled() {
  return shorebird_is_crash_reporting_enabled();
}

void RealUpdater::ReportCrash(int32_t exception_class_id,
                              uint8_t signal,
                              uint8_t frame_count,
                              const uint8_t* image_kinds,
                              const uint64_t* pc_offsets) {
  shorebird_report_crash(exception_class_id, signal, frame_count, image_kinds,
                         pc_offsets);
}

void RealUpdater::RegisterAotImage(const std::string& elf_path,
                                   const uint8_t* isolate_instructions) {
  if (elf_path.empty() || isolate_instructions == nullptr) {
    return;
  }
  shorebird_register_aot_image(elf_path.c_str(), isolate_instructions);
}
#endif  // SHOREBIRD_PLATFORM_SUPPORTED

// MockUpdater implementation - for testing

bool MockUpdater::DoInit(const AppConfig& config) {
  init_count_++;
  last_release_version_ = config.release_version;
  last_yaml_config_ = config.yaml_config;
  last_host_bundle_id_ = config.host_bundle_id;
  call_log_.push_back("Init");
  return init_result_;
}

void MockUpdater::ValidateNextBootPatch() {
  validate_count_++;
  call_log_.push_back("ValidateNextBootPatch");
}

std::string MockUpdater::NextBootPatchPath() {
  call_log_.push_back("NextBootPatchPath");
  return next_boot_patch_path_;
}

std::string MockUpdater::NextBootPatchAssetsDir() {
  call_log_.push_back("NextBootPatchAssetsDir");
  return next_boot_patch_assets_dir_;
}

void MockUpdater::DoReportLaunchStart() {
  launch_start_count_++;
  call_log_.push_back("ReportLaunchStart");
}

void MockUpdater::DoReportLaunchPaused() {
  launch_paused_count_++;
  call_log_.push_back("ReportLaunchPaused");
}

void MockUpdater::DoReportLaunchResumed() {
  launch_resumed_count_++;
  call_log_.push_back("ReportLaunchResumed");
}

void MockUpdater::DoReportLaunchSuccess() {
  launch_success_count_++;
  call_log_.push_back("ReportLaunchSuccess");
}

void MockUpdater::DoReportLaunchFailure() {
  launch_failure_count_++;
  call_log_.push_back("ReportLaunchFailure");
}

bool MockUpdater::ShouldAutoUpdate() {
  call_log_.push_back("ShouldAutoUpdate");
  return should_auto_update_;
}

void MockUpdater::StartUpdateThread() {
  start_update_thread_count_++;
  call_log_.push_back("StartUpdateThread");
}

uintptr_t MockUpdater::CurrentBootPatchNumber() {
  return current_boot_patch_number_;
}

bool MockUpdater::IsCrashReportingEnabled() {
  return crash_reporting_enabled_;
}

void MockUpdater::ReportCrash(int32_t exception_class_id,
                              uint8_t signal,
                              uint8_t frame_count,
                              const uint8_t* image_kinds,
                              const uint64_t* pc_offsets) {
  CrashReport report;
  report.exception_class_id = exception_class_id;
  report.signal = signal;
  if (frame_count > 0 && image_kinds != nullptr && pc_offsets != nullptr) {
    report.image_kinds.assign(image_kinds, image_kinds + frame_count);
    report.pc_offsets.assign(pc_offsets, pc_offsets + frame_count);
  }
  crash_reports_.push_back(std::move(report));
  call_log_.push_back("ReportCrash");
}

void MockUpdater::Reset() {
  init_count_ = 0;
  validate_count_ = 0;
  launch_start_count_ = 0;
  launch_paused_count_ = 0;
  launch_resumed_count_ = 0;
  launch_success_count_ = 0;
  launch_failure_count_ = 0;
  start_update_thread_count_ = 0;
  init_result_ = true;
  should_auto_update_ = false;
  current_boot_patch_number_ = 0;
  crash_reporting_enabled_ = false;
  next_boot_patch_path_.clear();
  next_boot_patch_assets_dir_.clear();
  last_release_version_.clear();
  last_yaml_config_.clear();
  last_host_bundle_id_.clear();
  crash_reports_.clear();
  call_log_.clear();
}

}  // namespace shorebird
}  // namespace flutter
