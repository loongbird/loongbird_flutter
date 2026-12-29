#ifndef FLUTTER_SHELL_COMMON_SHOREBIRD_SHOREBIRD_H_
#define FLUTTER_SHELL_COMMON_SHOREBIRD_SHOREBIRD_H_

#include <functional>
#include <optional>
#include <string>

#include "flutter/common/settings.h"
#include "flutter/fml/memory/ref_ptr.h"
#include "shell/platform/embedder/embedder.h"

namespace flutter {

class DartSnapshot;

/// Version and build number of the release.
/// Used by ShorebirdConfigArgs.
struct ReleaseVersion {
  std::string version;
  std::string build_number;
};

/// Arguments for ConfigureShorebird.
/// Used by Desktop implementations.
struct ShorebirdConfigArgs {
  std::string code_cache_path;
  std::string app_storage_path;
  std::string release_app_library_path;
  std::string shorebird_yaml;
  ReleaseVersion release_version;
  /// The host app's bundle identifier, or empty where unavailable.
  std::string host_bundle_id;

  ShorebirdConfigArgs(std::string code_cache_path,
                      std::string app_storage_path,
                      std::string release_app_library_path,
                      std::string shorebird_yaml,
                      ReleaseVersion release_version,
                      std::string host_bundle_id = "")
      : code_cache_path(code_cache_path),
        app_storage_path(app_storage_path),
        release_app_library_path(release_app_library_path),
        shorebird_yaml(shorebird_yaml),
        release_version(release_version),
        host_bundle_id(std::move(host_bundle_id)) {}
};

/// Newer api, used by Desktop implementations.
/// Does not directly manipulate Settings.
/// Sets |patch_path| to the patch to boot, or clears it when there is none.
/// Load it with LoadPatchOrBase.
bool ConfigureShorebird(const ShorebirdConfigArgs& args,
                        std::string& patch_path);

/// Loads the AOT code for this boot with |load|, which returns whether it
/// loaded the library at the path it is given. Tries |patch_path| first,
/// unless it is empty. If the patch does not load, reports the launch as
/// failed, so the updater marks the patch bad and sends a failure event, and
/// loads |base_path|, the release's own code, instead. Returns whether the
/// last load succeeded. Used by the desktop embedders, which load the AOT
/// library themselves before any Shell exists.
bool LoadPatchOrBase(const std::string& patch_path,
                     const std::string& base_path,
                     const std::function<bool(const std::string&)>& load);

/// Older api used by iOS and Android, directly manipulates Settings.
void ConfigureShorebird(std::string code_cache_path,
                        std::string app_storage_path,
                        Settings& settings,
                        const std::string& shorebird_yaml,
                        const std::string& version,
                        const std::string& version_code,
                        const std::string& host_bundle_id = "");

/// Used for reading app_id from shorebird.yaml.
/// Exposed for testing.
std::string GetValueFromYaml(const std::string& yaml, const std::string& key);

/// Reads the release's version from the contents of the version.json that
/// flutter_tools bundles with the app's assets. |build_number| is empty when
/// the app's pubspec version has none (`version: 1.0.0`), as flutter_tools then
/// leaves the key out. Returns nullopt when there is no version to read.
std::optional<ReleaseVersion> ParseVersionJson(const std::string& json);

}  // namespace flutter

#endif  // FLUTTER_SHELL_COMMON_SHOREBIRD_SHOREBIRD_H_
