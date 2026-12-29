// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:process/process.dart';

import '../base/file_system.dart';
import '../base/io.dart';
import '../base/platform.dart';
import '../build_info.dart';
import '../ohos/ohos_sdk.dart';
import 'native_build_cache.dart';
import 'ohos_native_shell_signer.dart';
import 'ohos_native_shell_zip.dart';

const Set<String> _kMultiOptionDefines = <String>{
  kDartDefines,
  kExtraFrontEndOptions,
  kExtraGenSnapshotOptions,
};

/// Request parameters for swapping fresh OHOS Dart artifacts into a cached HAP.
class OhosNativeShellSwapRequest {
  const OhosNativeShellSwapRequest({
    required this.projectDirectory,
    required this.ohosRoot,
    required this.ohosBuildInfo,
    required this.target,
    required this.flutterRoot,
    required this.cachedShellHap,
    required this.outputHap,
    this.harmonySdk,
    this.javaExecutable,
  });

  final Directory projectDirectory;
  final Directory ohosRoot;
  final OhosBuildInfo ohosBuildInfo;
  final String target;
  final String flutterRoot;
  final File cachedShellHap;
  final File outputHap;
  final HarmonySdk? harmonySdk;
  final String? javaExecutable;
}

/// Rebuilds Dart AOT artifacts for OHOS via `flutter assemble`, rewrites the
/// cached `.hap`, and optionally signs + verifies via `hap-sign-tool.jar`.
class OhosNativeShellSwapper {
  const OhosNativeShellSwapper({
    required FileSystem fileSystem,
    required ProcessManager processManager,
    required Platform platform,
    OhosNativeShellSigner? signer,
  }) : _fs = fileSystem,
       _processManager = processManager,
       _platform = platform,
       _signer = signer;

  final FileSystem _fs;
  final ProcessManager _processManager;
  final Platform _platform;
  final OhosNativeShellSigner? _signer;

  OhosNativeShellSigner get _resolvedSigner =>
      _signer ?? OhosNativeShellSigner(fileSystem: _fs, processManager: _processManager);

  /// Executes the cache-hit swap, returning [NativeBuildCacheSwapResult.fallback]
  /// on any unsupported mode, encrypted signing config, or tool failure.
  Future<NativeBuildCacheSwapResult<File>> swap(OhosNativeShellSwapRequest req) async {
    final BuildInfo info = req.ohosBuildInfo.buildInfo;
    if (!info.usesAot) {
      return const NativeBuildCacheSwapResult<File>.fallback('non_aot_mode');
    }
    final List<OhosArch> archs = req.ohosBuildInfo.targetArchs.toList();
    if (archs.isEmpty) {
      return const NativeBuildCacheSwapResult<File>.fallback('invalid_request');
    }
    if (!_fs.isFileSync(req.cachedShellHap.path)) {
      return const NativeBuildCacheSwapResult<File>.fallback('missing_cached_shell');
    }

    OhosSigningConfig? signingConfig;
    File? signToolJar;
    String? javaExe;
    if (req.ohosBuildInfo.shouldCodesign ?? true) {
      final OhosSigningDiscoveryResult discovered = _resolvedSigner.discover(
        ohosRoot: req.ohosRoot,
        platform: _platform,
        flavor: info.flavor,
      );
      if (!discovered.isOk) {
        return NativeBuildCacheSwapResult<File>.fallback(
          discovered.failure?.wireName ?? 'invalid_signing_config',
        );
      }
      signingConfig = discovered.config;
      signToolJar = _resolvedSigner.findSignToolJar(req.harmonySdk);
      javaExe = req.javaExecutable ?? _defaultJavaExecutable();
      if (signToolJar == null || javaExe == null) {
        return const NativeBuildCacheSwapResult<File>.fallback('missing_sign_tool');
      }
    }

    final sw = Stopwatch()..start();
    final Directory stagingDir = stagingDirectoryFor(req, archs);
    stagingDir.createSync(recursive: true);

    // Invoke `flutter assemble` once per ABI so `-dTargetPlatform` matches
    // `dart_build` and `kernel_snapshot_program` for every requested target.
    for (final arch in archs) {
      final List<String> assembleCmd = _buildAssembleCommand(req, arch, stagingDir);
      final ProcessResult assembleResult = await _processManager.run(
        assembleCmd,
        workingDirectory: req.projectDirectory.path,
      );
      if (assembleResult.exitCode != 0) {
        return NativeBuildCacheSwapResult<File>.fallback(
          'assemble_failed',
          assembleMs: sw.elapsedMilliseconds,
        );
      }
    }
    final int assembleMs = sw.elapsedMilliseconds;

    final swapSw = Stopwatch()..start();
    final libAppByAbi = <String, File>{};
    for (final arch in archs) {
      final String abi = getNameForOhosArch(arch);
      final File appSo = stagingDir.childDirectory(abi).childFile('app.so');
      if (!_fs.isFileSync(appSo.path)) {
        return NativeBuildCacheSwapResult<File>.fallback(
          'missing_lib_app',
          assembleMs: assembleMs,
          swapMs: swapSw.elapsedMilliseconds,
        );
      }
      libAppByAbi[abi] = appSo;
    }
    final Directory assetsDir = stagingDir.childDirectory('flutter_assets');
    if (!_fs.isDirectorySync(assetsDir.path)) {
      return NativeBuildCacheSwapResult<File>.fallback(
        'missing_flutter_assets',
        assembleMs: assembleMs,
        swapMs: swapSw.elapsedMilliseconds,
      );
    }

    final Directory workDir = _fs.systemTempDirectory.createTempSync('loongbird_ohos_swap_');
    try {
      final File unsignedHap = workDir.childFile('rewritten-unsigned.hap');
      rewriteOhosNativeShellHap(
        sourceArchive: req.cachedShellHap,
        outputFile: unsignedHap,
        libAppByAbi: libAppByAbi,
        flutterAssetsDirectory: assetsDir,
      );
      final int swapMs = swapSw.elapsedMilliseconds;

      if (signingConfig == null) {
        req.outputHap.parent.createSync(recursive: true);
        final File staged = req.outputHap.parent.childFile('${req.outputHap.basename}.tmp.$pid');
        unsignedHap.copySync(staged.path);
        if (req.outputHap.existsSync()) {
          req.outputHap.deleteSync();
        }
        staged.renameSync(req.outputHap.path);
        return NativeBuildCacheSwapResult<File>.hit(
          req.outputHap,
          assembleMs: assembleMs,
          swapMs: swapMs,
        );
      }

      final signSw = Stopwatch()..start();
      final OhosSignResult signResult = await _resolvedSigner.signAndVerify(
        inputHap: unsignedHap,
        outputHap: req.outputHap,
        config: signingConfig,
        javaExecutable: javaExe!,
        signToolJar: signToolJar!,
      );
      final int signMs = signSw.elapsedMilliseconds;
      if (!signResult.isOk) {
        return NativeBuildCacheSwapResult<File>.fallback(
          signResult.failure?.wireName ?? 'sign_failed',
          assembleMs: assembleMs,
          swapMs: swapMs,
          signMs: signMs,
        );
      }
      return NativeBuildCacheSwapResult<File>.hit(
        req.outputHap,
        assembleMs: assembleMs,
        swapMs: swapMs,
        signMs: signMs,
      );
    } on Object {
      return NativeBuildCacheSwapResult<File>.fallback(
        'zip_rewrite_failed',
        assembleMs: assembleMs,
        swapMs: swapSw.elapsedMilliseconds,
      );
    } finally {
      if (workDir.existsSync()) {
        workDir.deleteSync(recursive: true);
      }
    }
  }

  @visibleForTesting
  Directory stagingDirectoryFor(OhosNativeShellSwapRequest req, List<OhosArch> archs) {
    final BuildInfo info = req.ohosBuildInfo.buildInfo;
    final List<String> abis = archs.map(getNameForOhosArch).toList()..sort();
    final List<String> defines = info.dartDefines.toList()..sort();
    final buf = StringBuffer()
      ..writeln('mode=${info.mode.cliName}')
      ..writeln('flavor=${info.flavor ?? ''}')
      ..writeln('target=${req.target}')
      ..writeln('abis=${abis.join(' ')}')
      ..writeln('defines=${defines.join('\n')}');
    final String digest = sha256.convert(utf8.encode(buf.toString())).toString().substring(0, 16);
    return req.projectDirectory
        .childDirectory('.dart_tool')
        .childDirectory('flutter_build')
        .childDirectory('loongbird_ohos_shell_cache')
        .childDirectory(digest);
  }

  List<String> _buildAssembleCommand(
    OhosNativeShellSwapRequest req,
    OhosArch arch,
    Directory stagingDir,
  ) {
    final BuildInfo info = req.ohosBuildInfo.buildInfo;
    final Map<String, String> defines = info.toBuildSystemEnvironment();
    final List<String> sortedKeys = defines.keys.toList()..sort();
    final String flutterBin = _fs.path.join(
      req.flutterRoot,
      'bin',
      _platform.isWindows ? 'flutter.bat' : 'flutter',
    );
    final String targetPlatform = _targetPlatformName(arch);
    return <String>[
      flutterBin,
      'assemble',
      '--no-version-check',
      '--output=${stagingDir.path}',
      '-dTargetFile=${req.target}',
      if (!defines.containsKey(kTargetPlatform)) '-d$kTargetPlatform=$targetPlatform',
      if (!defines.containsKey(kBuildMode)) '-d$kBuildMode=${info.mode.cliName}',
      if (info.flavor != null && !defines.containsKey(kFlavor)) '-d$kFlavor=${info.flavor}',
      for (final key in sortedKeys)
        '${_kMultiOptionDefines.contains(key) ? '--' : '-d'}$key=${defines[key]}',
      'ohos_aot_bundle_${info.mode.cliName}_$targetPlatform',
    ];
  }

  static String _targetPlatformName(OhosArch arch) => switch (arch) {
    OhosArch.armeabi_v7a => 'ohos-arm',
    OhosArch.arm64_v8a => 'ohos-arm64',
    OhosArch.x86_64 => 'ohos-x64',
  };

  String? _defaultJavaExecutable() {
    final String? javaHome = _platform.environment['JAVA_HOME'];
    if (javaHome != null && javaHome.isNotEmpty) {
      final File bin = _fs.file(
        _fs.path.join(javaHome, 'bin', _platform.isWindows ? 'java.exe' : 'java'),
      );
      if (_fs.isFileSync(bin.path)) {
        return bin.path;
      }
    }
    return _platform.isWindows ? 'java.exe' : 'java';
  }
}
