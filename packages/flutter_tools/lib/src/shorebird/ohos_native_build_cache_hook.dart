// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';
import 'package:process/process.dart';

import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../build_info.dart';
import '../ohos/ohos_sdk.dart';
import '../project.dart';
import 'native_build_cache.dart';
import 'native_build_cache_session.dart';
import 'native_fingerprint_ohos.dart';
import 'native_shell_cache_store.dart';
import 'ohos_native_shell_swapper.dart';

const String _kShellHapName = 'shell.hap';

/// Starts a [NativeBuildCacheSession] for an OHOS HAP build.
///
/// Returns null silently when [BuildInfo.nativeCache] is false, or after
/// recording a CI bypass or fallback reason when caching cannot proceed.
NativeBuildCacheSession<File>? startOhosNativeBuildCache({
  required FlutterProject project,
  required OhosBuildInfo ohosBuildInfo,
  required String target,
  required File outputHap,
  required FileSystem fileSystem,
  required Platform platform,
  required ProcessManager processManager,
  required Logger logger,
  HarmonySdk? harmonySdk,
  Config? config,
  bool isLocalEngine = false,
  void Function(Map<String, Object?> nativeCacheArgs)? onTraceArgs,
  @visibleForTesting NativeShellCacheStore? store,
  @visibleForTesting OhosNativeShellSwapper? swapper,
  @visibleForTesting String? flutterRootOverride,
}) {
  final BuildInfo buildInfo = ohosBuildInfo.buildInfo;
  if (!buildInfo.nativeCache) {
    return null;
  }
  final String? fallbackReason = project.isModule
      ? 'module_project'
      : isLocalEngine
      ? 'local_engine'
      : !buildInfo.usesAot
      ? 'non_aot_mode'
      : ohosBuildInfo.targetArchs.isEmpty
      ? 'invalid_request'
      : null;
  final ({ShorebirdNativeBuildCache cache, String flutterRoot})? opened = openNativeBuildCache(
    buildInfo: buildInfo,
    fileSystem: fileSystem,
    platform: platform,
    logger: logger,
    hasOutput: true,
    fallbackReason: fallbackReason,
    onTraceArgs: onTraceArgs,
    // ignore: invalid_use_of_visible_for_testing_member
    store: store,
    // ignore: invalid_use_of_visible_for_testing_member
    flutterRootOverride: flutterRootOverride,
  );
  if (opened == null) {
    return null;
  }

  final List<String> targetAbis = <String>{
    for (final OhosArch arch in ohosBuildInfo.targetArchs) getNameForOhosArch(arch),
  }.toList()..sort();
  final String? cacheKey = computeNativeCacheKey(
    cache: opened.cache,
    prefix: 'ohos_hap',
    computeFingerprint: () => computeOhosNativeFingerprint(
      projectDirectory: project.directory,
      engineRevision: readFlutterEngineRevision(fileSystem, opened.flutterRoot),
      buildMode: buildInfo.mode,
      flavor: buildInfo.flavor,
      buildName: buildInfo.buildName,
      buildNumber: buildInfo.buildNumber,
      targetAbis: targetAbis,
      dartDefines: buildInfo.dartDefines,
      shouldCodesign: ohosBuildInfo.shouldCodesign ?? true,
      enableImpellerFlag: ohosBuildInfo.enableImpellerFlag,
      enableHcppFlag: ohosBuildInfo.enableHcppFlag,
      ohosSdkVersion: harmonySdk == null
          ? null
          : (harmonySdk.apiAvailable.toList()..sort()).join(','),
    ),
  );
  if (cacheKey == null) {
    return null;
  }

  final OhosNativeShellSwapper resolvedSwapper =
      swapper ??
      OhosNativeShellSwapper(
        fileSystem: fileSystem,
        processManager: processManager,
        platform: platform,
      );

  return NativeBuildCacheSession<File>(
    cache: opened.cache,
    cacheKey: cacheKey,
    fileSystem: fileSystem,
    tempPrefix: 'loongbird_ohos_shell_',
    snapshot: (Directory entryDir, Directory tempDir) {
      final File cached = entryDir.childFile(_kShellHapName);
      if (!cached.existsSync()) {
        return null;
      }
      final File snapped = tempDir.childFile(_kShellHapName);
      cached.copySync(snapped.path);
      return snapped;
    },
    swap: (File snapped) => resolvedSwapper.swap(
      OhosNativeShellSwapRequest(
        projectDirectory: project.directory,
        ohosRoot: project.ohos.ohosRoot,
        ohosBuildInfo: ohosBuildInfo,
        target: target,
        flutterRoot: opened.flutterRoot,
        cachedShellHap: snapped,
        outputHap: outputHap,
        harmonySdk: harmonySdk,
      ),
    ),
    stageForPopulate: (File artifact, Directory stagingDir) {
      artifact.copySync(stagingDir.childFile(_kShellHapName).path);
    },
  );
}
