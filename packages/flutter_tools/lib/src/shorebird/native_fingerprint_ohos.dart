// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:crypto/crypto.dart';

import '../base/file_system.dart';
import '../build_info.dart';
import 'native_fingerprint.dart';

/// Computes a deterministic [NativeFingerprint] for an OHOS HAP build.
///
/// Mirrors the Android and Apple fingerprinters so two checkouts of the same
/// project at different paths produce identical hashes when native inputs,
/// local plugins, and build parameters match.
NativeFingerprint computeOhosNativeFingerprint({
  required Directory projectDirectory,
  required String engineRevision,
  required BuildMode buildMode,
  String? flavor,
  String? buildName,
  String? buildNumber,
  List<String> targetAbis = const <String>[],
  List<String> dartDefines = const <String>[],
  bool shouldCodesign = true,
  bool? enableImpellerFlag,
  bool? enableHcppFlag,
  String? ohosSdkVersion,
  String? extraSalt,
}) {
  final FileSystem fs = projectDirectory.fileSystem;
  final Directory ohosDir = projectDirectory.childDirectory('ohos');
  final ohosOptions = <String, String>{
    'codesign': shouldCodesign.toString(),
    if (enableImpellerFlag != null) 'impeller': enableImpellerFlag.toString(),
    if (enableHcppFlag != null) 'hcpp': enableHcppFlag.toString(),
    if (ohosSdkVersion != null && ohosSdkVersion.isNotEmpty) 'ohos_sdk': ohosSdkVersion,
    if (extraSalt != null && extraSalt.isNotEmpty) 'extra_salt': extraSalt,
  };
  final sources = <NativeFingerprintSource>[
    ...computeCommonNativeSources(
      projectDirectory: projectDirectory,
      platform: NativeFingerprintPlatform.ohos,
      engineRevision: engineRevision,
      buildMode: buildMode,
      flavor: flavor,
      buildName: buildName,
      buildNumber: buildNumber,
      targetAbis: targetAbis,
      dartDefines: dartDefines,
    ),
    NativeFingerprintSource(name: 'ohos_build_options', hash: hashSortedEntries(ohosOptions)),
    _hashOhosNativeTree(fs, ohosDir),
  ];

  return NativeFingerprint.fromSources(sources: sources);
}

NativeFingerprintSource _hashOhosNativeTree(FileSystem fs, Directory ohosDir) {
  final entries = <String, String>{};
  if (ohosDir.existsSync()) {
    walkNativeDirectory(
      root: ohosDir,
      current: ohosDir,
      fs: fs,
      excludedDirs: ohosNativeExcludedDirs,
      onFile: (String relPath, File file) {
        if (_isExcludedOhosPath(fs, relPath)) {
          return;
        }
        entries[relPath] = sha256.convert(file.readAsBytesSync()).toString();
      },
      onLink: (String relPath, Link link) {
        if (_isExcludedOhosPath(fs, relPath)) {
          return;
        }
        entries[relPath] = 'SYMLINK:${link.targetSync()}';
      },
    );
  }
  return NativeFingerprintSource(
    name: 'ohos_tree',
    hash: entries.isEmpty ? 'none' : hashSortedEntries(entries),
  );
}

bool _isExcludedOhosPath(FileSystem fs, String relPath) {
  final String normalized = relPath.replaceAll(r'\', '/');
  // Generated Flutter artifacts written into entry/libs and rawfile are
  // replaced on cache hit, so they must not perturb the native shell key.
  if (normalized.contains('/rawfile/flutter_assets/') ||
      normalized.endsWith('/rawfile/flutter_assets') ||
      normalized.endsWith('/libapp.so') ||
      normalized.endsWith('/libflutter.so')) {
    return true;
  }
  final String name = fs.path.basename(relPath);
  if (ohosNativeExcludedFiles.contains(name)) {
    return true;
  }
  final String ext = fs.path.extension(name).toLowerCase();
  return ohosNativeExcludedExts.contains(ext);
}
