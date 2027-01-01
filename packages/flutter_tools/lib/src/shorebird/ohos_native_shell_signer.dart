// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:json5/json5.dart';
import 'package:process/process.dart';

import '../base/file_system.dart';
import '../base/io.dart';
import '../base/platform.dart';
import '../ohos/ohos_sdk.dart';

/// Failure reasons returned by [OhosNativeShellSigner].
enum OhosSigningFailure {
  missingSigningConfig('missing_signing_config'),
  encryptedSigningConfig('encrypted_signing_config'),
  invalidSigningConfig('invalid_signing_config'),
  missingSignTool('missing_sign_tool'),
  missingInput('missing_input'),
  signFailed('sign_failed'),
  verifyFailed('verify_failed');

  const OhosSigningFailure(this.wireName);

  final String wireName;
}

/// Discovered OHOS signing material from `build-profile.json5` or
/// `.sign/sign-config.json5`. Passwords are never included in [toString].
class OhosSigningConfig {
  const OhosSigningConfig({
    required this.storeFile,
    required this.storePassword,
    required this.keyAlias,
    required this.keyPassword,
    required this.signAlg,
    required this.profileFile,
    required this.certFile,
    required this.compatibleVersion,
  });

  final File storeFile;
  final String storePassword;
  final String keyAlias;
  final String keyPassword;
  final String signAlg;
  final File profileFile;
  final File certFile;
  final String compatibleVersion;

  @override
  String toString() =>
      'OhosSigningConfig(storeFile: ${storeFile.path}, keyAlias: $keyAlias, signAlg: $signAlg)';
}

/// Result of signing config discovery.
class OhosSigningDiscoveryResult {
  const OhosSigningDiscoveryResult.ok(this.config) : failure = null, detail = null;
  const OhosSigningDiscoveryResult.failed(this.failure, this.detail) : config = null;

  final OhosSigningConfig? config;
  final OhosSigningFailure? failure;
  final String? detail;

  bool get isOk => failure == null;
}

/// Result of signing and verifying an OHOS HAP archive.
class OhosSignResult {
  const OhosSignResult.ok() : failure = null, detail = null;
  const OhosSignResult.failed(this.failure, this.detail);

  final OhosSigningFailure? failure;
  final String? detail;

  bool get isOk => failure == null;
}

/// Signs and verifies unsigned OHOS `.hap` archives via `hap-sign-tool.jar`.
///
/// Fails closed when signing passwords are DevEco-encrypted (e.g. hex
/// ciphertexts prefixed with `0000001`) unless plaintext overrides are given
/// via `OHOS_STORE_PASSWORD` and `OHOS_KEY_PASSWORD`. Never reads or decrypts
/// DevEco Studio key material.
class OhosNativeShellSigner {
  const OhosNativeShellSigner({
    required FileSystem fileSystem,
    required ProcessManager processManager,
  }) : _fs = fileSystem,
       _processManager = processManager;

  final FileSystem _fs;
  final ProcessManager _processManager;

  /// Discovers plaintext OHOS signing config matching [flavor].
  OhosSigningDiscoveryResult discover({
    required Directory ohosRoot,
    required Platform platform,
    String? flavor,
  }) {
    final File buildProfile = ohosRoot.childFile('build-profile.json5');
    if (!_fs.isFileSync(buildProfile.path)) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.missingSigningConfig,
        'ohos/build-profile.json5 not found.',
      );
    }

    final Object? parsedProfile;
    try {
      parsedProfile = JSON5.parse(buildProfile.readAsStringSync());
    } on Object catch (error) {
      return OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.invalidSigningConfig,
        'Failed to parse ohos/build-profile.json5: $error',
      );
    }
    if (parsedProfile is! Map<String, Object?>) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.invalidSigningConfig,
        'ohos/build-profile.json5 root is not an object.',
      );
    }
    final Object? app = parsedProfile['app'];
    if (app is! Map<String, Object?>) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.invalidSigningConfig,
        'ohos/build-profile.json5 missing app section.',
      );
    }

    String? selectedConfigName;
    var compatibleVersion = '12';
    final Object? products = app['products'];
    if (products is List<Object?>) {
      Map<String, Object?>? product;
      for (final Object? raw in products) {
        if (raw is Map<String, Object?> && raw['name'] == (flavor ?? 'default')) {
          product = raw;
          break;
        }
      }
      if (product == null) {
        for (final Object? raw in products) {
          if (raw is Map<String, Object?> && raw['name'] == 'default') {
            product = raw;
            break;
          }
        }
      }
      if (product != null) {
        selectedConfigName = product['signingConfig'] as String?;
        final Object? compat = product['compatibleSdkVersion'];
        if (compat is int) {
          compatibleVersion = '$compat';
        } else if (compat is String) {
          final Match? apiMatch = RegExp(r'\((\d+)\)$').firstMatch(compat);
          compatibleVersion = apiMatch?.group(1) ?? compat.trim();
        }
      }
    }

    var signingConfigs = app['signingConfigs'] as List<Object?>?;
    if (signingConfigs == null || signingConfigs.isEmpty) {
      final File signConfigFile = ohosRoot.childDirectory('.sign').childFile('sign-config.json5');
      if (_fs.isFileSync(signConfigFile.path)) {
        try {
          final Object? parsedSign = JSON5.parse(signConfigFile.readAsStringSync());
          if (parsedSign is Map<String, Object?>) {
            signingConfigs = parsedSign['signingConfigs'] as List<Object?>?;
          }
        } on Object catch (error) {
          return OhosSigningDiscoveryResult.failed(
            OhosSigningFailure.invalidSigningConfig,
            'Failed to parse .sign/sign-config.json5: $error',
          );
        }
      }
    }
    if (signingConfigs == null || signingConfigs.isEmpty) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.missingSigningConfig,
        'No signingConfigs found in build-profile.json5 or .sign/sign-config.json5.',
      );
    }

    Map<String, Object?>? entry;
    for (final Object? raw in signingConfigs) {
      if (raw is Map<String, Object?> &&
          (selectedConfigName == null || raw['name'] == selectedConfigName)) {
        entry = raw;
        break;
      }
    }
    entry ??= signingConfigs.first is Map<String, Object?>
        ? signingConfigs.first! as Map<String, Object?>
        : null;
    final Object? material = entry?['material'];
    if (material is! Map<String, Object?>) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.invalidSigningConfig,
        'signingConfig entry is missing material object.',
      );
    }

    String? readString(String key) {
      final Object? v = material[key];
      return v is String && v.trim().isNotEmpty ? v.trim() : null;
    }

    final String? storePath = readString('storeFile');
    final String? keyAlias = readString('keyAlias');
    final String? signAlg = readString('signAlg');
    final String? profilePath = readString('profile');
    final String? certPath = readString('certpath');
    final String? rawStorePwd = readString('storePassword');
    final String? rawKeyPwd = readString('keyPassword');

    if (storePath == null ||
        keyAlias == null ||
        signAlg == null ||
        profilePath == null ||
        certPath == null) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.invalidSigningConfig,
        'signingConfig material is missing required file or alias fields.',
      );
    }

    final String? envStorePwd = platform.environment['OHOS_STORE_PASSWORD'];
    final String? envKeyPwd = platform.environment['OHOS_KEY_PASSWORD'];
    final String? storePwd = (envStorePwd != null && envStorePwd.isNotEmpty)
        ? envStorePwd
        : rawStorePwd;
    final String? keyPwd = (envKeyPwd != null && envKeyPwd.isNotEmpty) ? envKeyPwd : rawKeyPwd;

    if (storePwd == null || keyPwd == null) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.invalidSigningConfig,
        'signingConfig is missing storePassword or keyPassword.',
      );
    }

    // Only reject passwords coming directly from JSON5 when they match
    // DevEco Studio's encrypted hex format (unless overridden by env vars).
    final bool storeFromEnv = envStorePwd != null && envStorePwd.isNotEmpty;
    final bool keyFromEnv = envKeyPwd != null && envKeyPwd.isNotEmpty;
    if ((!storeFromEnv && _looksDevEcoEncrypted(storePwd)) ||
        (!keyFromEnv && _looksDevEcoEncrypted(keyPwd))) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.encryptedSigningConfig,
        'OHOS signingConfig uses DevEco-encrypted passwords; set '
        'OHOS_STORE_PASSWORD and OHOS_KEY_PASSWORD or build via hvigor.',
      );
    }

    File resolveFile(String p) =>
        _fs.path.isAbsolute(p) ? _fs.file(p) : _fs.file(_fs.path.join(ohosRoot.path, p));

    final File storeFile = resolveFile(storePath);
    final File profileFile = resolveFile(profilePath);
    final File certFile = resolveFile(certPath);
    if (!_fs.isFileSync(storeFile.path) ||
        !_fs.isFileSync(profileFile.path) ||
        !_fs.isFileSync(certFile.path)) {
      return const OhosSigningDiscoveryResult.failed(
        OhosSigningFailure.invalidSigningConfig,
        'One or more OHOS signing files do not exist.',
      );
    }

    return OhosSigningDiscoveryResult.ok(
      OhosSigningConfig(
        storeFile: storeFile,
        storePassword: storePwd,
        keyAlias: keyAlias,
        keyPassword: keyPwd,
        signAlg: signAlg,
        profileFile: profileFile,
        certFile: certFile,
        compatibleVersion: compatibleVersion,
      ),
    );
  }

  /// Signs [inputHap] and verifies the result before moving it to [outputHap].
  Future<OhosSignResult> signAndVerify({
    required File inputHap,
    required File outputHap,
    required OhosSigningConfig config,
    required String javaExecutable,
    required File signToolJar,
  }) async {
    if (!_fs.isFileSync(inputHap.path)) {
      return OhosSignResult.failed(
        OhosSigningFailure.missingInput,
        'Unsigned HAP not found at ${inputHap.path}.',
      );
    }
    if (!_fs.isFileSync(signToolJar.path)) {
      return OhosSignResult.failed(
        OhosSigningFailure.missingSignTool,
        'hap-sign-tool.jar not found at ${signToolJar.path}.',
      );
    }

    final Directory workDir = _fs.systemTempDirectory.createTempSync('loongbird_ohos_sign_');
    try {
      final File signedTemp = workDir.childFile('signed.hap');
      final ProcessResult signResult = await _processManager.run(<String>[
        javaExecutable,
        '-jar',
        signToolJar.path,
        'sign-app',
        '-mode',
        'localSign',
        '-keyAlias',
        config.keyAlias,
        '-appCertFile',
        config.certFile.path,
        '-profileFile',
        config.profileFile.path,
        '-inFile',
        inputHap.path,
        '-inForm',
        'zip',
        '-signAlg',
        config.signAlg,
        '-keystoreFile',
        config.storeFile.path,
        '-keystorePwd',
        config.storePassword,
        '-keyPwd',
        config.keyPassword,
        '-outFile',
        signedTemp.path,
        '-compatibleVersion',
        config.compatibleVersion,
        '-signCode',
        '1',
      ]);
      if (signResult.exitCode != 0 || !_fs.isFileSync(signedTemp.path)) {
        return OhosSignResult.failed(
          OhosSigningFailure.signFailed,
          _redactPasswords(
            'hap-sign-tool sign-app failed (exit ${signResult.exitCode}): '
            '${signResult.stderr}',
            config,
          ),
        );
      }

      final File outCert = workDir.childFile('outCertChain.cer');
      final File outProfile = workDir.childFile('outProfile.p7b');
      final ProcessResult verifyResult = await _processManager.run(<String>[
        javaExecutable,
        '-jar',
        signToolJar.path,
        'verify-app',
        '-inFile',
        signedTemp.path,
        '-inForm',
        'zip',
        '-outCertChain',
        outCert.path,
        '-outProfile',
        outProfile.path,
      ]);
      if (verifyResult.exitCode != 0) {
        return OhosSignResult.failed(
          OhosSigningFailure.verifyFailed,
          _redactPasswords(
            'hap-sign-tool verify-app failed (exit ${verifyResult.exitCode}): '
            '${verifyResult.stderr}',
            config,
          ),
        );
      }

      outputHap.parent.createSync(recursive: true);
      final File stagedOut = outputHap.parent.childFile('${outputHap.basename}.tmp.$pid');
      signedTemp.copySync(stagedOut.path);
      if (outputHap.existsSync()) {
        outputHap.deleteSync();
      }
      stagedOut.renameSync(outputHap.path);
      return const OhosSignResult.ok();
    } on Object catch (error) {
      return OhosSignResult.failed(
        OhosSigningFailure.signFailed,
        _redactPasswords('$error', config),
      );
    } finally {
      if (workDir.existsSync()) {
        workDir.deleteSync(recursive: true);
      }
    }
  }

  /// Locates `hap-sign-tool.jar` under the configured [HarmonySdk], or null.
  File? findSignToolJar(HarmonySdk? sdk) {
    if (sdk == null) {
      return null;
    }
    final candidates = <String>[
      _fs.path.join(
        sdk.sdkPath,
        'default',
        'openharmony',
        'toolchains',
        'lib',
        'hap-sign-tool.jar',
      ),
      _fs.path.join(sdk.sdkPath, 'openharmony', 'toolchains', 'lib', 'hap-sign-tool.jar'),
    ];
    for (final String api in sdk.apiAvailable) {
      candidates
        ..add(
          _fs.path.join(sdk.sdkPath, api, 'openharmony', 'toolchains', 'lib', 'hap-sign-tool.jar'),
        )
        ..add(_fs.path.join(sdk.sdkPath, api, 'toolchains', 'lib', 'hap-sign-tool.jar'));
    }
    for (final candidate in candidates) {
      final File jar = _fs.file(candidate);
      if (_fs.isFileSync(jar.path)) {
        return jar;
      }
    }
    return null;
  }

  static bool _looksDevEcoEncrypted(String value) {
    return RegExp(r'^0000001[0-9a-fA-F]{32,}$').hasMatch(value);
  }

  static String _redactPasswords(String text, OhosSigningConfig config) {
    var out = text;
    if (config.storePassword.isNotEmpty) {
      out = out.replaceAll(config.storePassword, '***');
    }
    if (config.keyPassword.isNotEmpty) {
      out = out.replaceAll(config.keyPassword, '***');
    }
    return out;
  }
}
