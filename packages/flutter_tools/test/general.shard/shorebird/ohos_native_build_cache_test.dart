// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io' show ProcessResult, ZLibEncoder, systemEncoding;
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipDecoder, ZipEncoder, getCrc32;
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/commands/build_app.dart';
import 'package:flutter_tools/src/commands/build_hap.dart';
import 'package:flutter_tools/src/ohos/ohos_sdk.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/shorebird/native_build_cache.dart';
import 'package:flutter_tools/src/shorebird/native_build_cache_session.dart';
import 'package:flutter_tools/src/shorebird/native_fingerprint.dart';
import 'package:flutter_tools/src/shorebird/native_fingerprint_ohos.dart';
import 'package:flutter_tools/src/shorebird/native_shell_cache_store.dart';
import 'package:flutter_tools/src/shorebird/ohos_native_build_cache_hook.dart';
import 'package:flutter_tools/src/shorebird/ohos_native_shell_signer.dart';
import 'package:flutter_tools/src/shorebird/ohos_native_shell_swapper.dart';
import 'package:flutter_tools/src/shorebird/ohos_native_shell_zip.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/context.dart';

class _ScriptedProcessManager extends Fake implements ProcessManager {
  _ScriptedProcessManager(this._handlers);

  final List<ProcessResult Function(List<String> args)> _handlers;
  int _index = 0;
  final List<List<String>> recordedCommands = <List<String>>[];

  @override
  Future<ProcessResult> run(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding = systemEncoding,
    Encoding? stderrEncoding = systemEncoding,
  }) async {
    final List<String> args = command.map((Object e) => e.toString()).toList();
    recordedCommands.add(args);
    if (_index >= _handlers.length) {
      throw StateError('Unexpected command: $args');
    }
    return _handlers[_index++](args);
  }
}

class _FakeHarmonySdk extends Fake implements HarmonySdk {
  _FakeHarmonySdk(this.sdkPath);

  @override
  final String sdkPath;

  @override
  final List<String> apiAvailable = const <String>['12'];
}

void _writeOhosProject(FileSystem fs, Directory root, {String extraEts = 'export class A {}'}) {
  root.childFile('pubspec.yaml')
    ..createSync(recursive: true)
    ..writeAsStringSync('name: demo\nversion: 1.0.0+1\n');
  root.childDirectory('ohos').childFile('build-profile.json5')
    ..createSync(recursive: true)
    ..writeAsStringSync('''
{
  app: {
    products: [
      {
        name: "default",
        signingConfig: "default",
        compatibleSdkVersion: "5.0.0(12)",
      },
    ],
  },
}
''');
  root
      .childDirectory('ohos')
      .childDirectory('entry')
      .childDirectory('src')
      .childDirectory('main')
      .childDirectory('ets')
      .childFile('EntryAbility.ets')
    ..createSync(recursive: true)
    ..writeAsStringSync(extraEts);
}

Uint8List _buildHapBytes({
  required Map<String, List<int>> files,
  List<int> signingBlockBeforeCd = const <int>[],
  Set<String> storedNames = const <String>{},
}) {
  final archive = Archive();
  for (final MapEntry<String, List<int>> entry in files.entries) {
    final file = ArchiveFile(entry.key, entry.value.length, entry.value);
    if (storedNames.contains(entry.key)) {
      file.compress = false;
    }
    archive.addFile(file);
  }
  final encoded = Uint8List.fromList(ZipEncoder().encode(archive)!);
  if (signingBlockBeforeCd.isEmpty) {
    return encoded;
  }
  // Insert synthetic HAP Signing Block bytes right before the Central Directory
  // and update EOCD.cdOffset accordingly.
  final int eocdOffset = encoded.length - 22;
  final view = ByteData.sublistView(encoded);
  final int cdOffset = view.getUint32(eocdOffset + 16, Endian.little);
  final int delta = signingBlockBeforeCd.length;
  final out = BytesBuilder(copy: false)
    ..add(Uint8List.sublistView(encoded, 0, cdOffset))
    ..add(signingBlockBeforeCd)
    ..add(Uint8List.sublistView(encoded, cdOffset, eocdOffset + 16))
    ..add((ByteData(4)..setUint32(0, cdOffset + delta, Endian.little)).buffer.asUint8List())
    ..add(Uint8List.sublistView(encoded, eocdOffset + 20));
  return out.takeBytes();
}

void main() {
  group('computeOhosNativeFingerprint', () {
    testWithoutContext('is deterministic and independent of checkout path', () {
      final fs = MemoryFileSystem.test();
      final Directory a = fs.directory('/worktree_a/app');
      final Directory b = fs.directory('/other/place/worktree_b/app');
      _writeOhosProject(fs, a);
      _writeOhosProject(fs, b);

      final NativeFingerprint fpA = computeOhosNativeFingerprint(
        projectDirectory: a,
        engineRevision: 'rev123',
        buildMode: BuildMode.release,
        targetAbis: const <String>['arm64-v8a'],
      );
      final NativeFingerprint fpB = computeOhosNativeFingerprint(
        projectDirectory: b,
        engineRevision: 'rev123',
        buildMode: BuildMode.release,
        targetAbis: const <String>['arm64-v8a'],
      );

      expect(fpA.hash, fpB.hash);
    });

    testWithoutContext('ignores build artifacts, generated libs/assets, and local.properties', () {
      final fs = MemoryFileSystem.test();
      final Directory root = fs.directory('/app');
      _writeOhosProject(fs, root);

      final NativeFingerprint baseline = computeOhosNativeFingerprint(
        projectDirectory: root,
        engineRevision: 'rev123',
        buildMode: BuildMode.release,
        targetAbis: const <String>['arm64-v8a'],
      );

      for (final rel in const <String>[
        'ohos/build/out.hap',
        'ohos/.hvigor/cache.json',
        'ohos/node_modules/.package-lock.json',
        'ohos/oh_modules/foo/index.ets',
        'ohos/package.json',
        'ohos/package-lock.json',
        'ohos/oh-package-lock.json5',
        'ohos/entry/oh-package-lock.json5',
        'ohos/entry/build/default/tmp.txt',
        'ohos/entry/build/default/generated/profile/default/BuildProfile.ets',
        'ohos/entry/libs/arm64-v8a/libapp.so',
        'ohos/entry/libs/arm64-v8a/libflutter.so',
        'ohos/entry/libs/arm64-v8a/libvmservice_snapshot.so',
        'ohos/entry/src/main/resources/rawfile/flutter_assets/kernel_blob.bin',
        'ohos/local.properties',
        'ohos/debug.log',
      ]) {
        root.fileSystem.file('${root.path}/$rel')
          ..createSync(recursive: true)
          ..writeAsStringSync('dirty-${DateTime.now().microsecondsSinceEpoch}');
      }

      final NativeFingerprint afterDirty = computeOhosNativeFingerprint(
        projectDirectory: root,
        engineRevision: 'rev123',
        buildMode: BuildMode.release,
        targetAbis: const <String>['arm64-v8a'],
      );

      expect(afterDirty.hash, baseline.hash);
    });

    testWithoutContext(
      'changes on native source, build flags, codesign, and local plugin edits',
      () {
        final fs = MemoryFileSystem.test();
        final Directory root = fs.directory('/app');
        _writeOhosProject(fs, root);

        final Directory pluginDir = fs.directory('/local_plugin');
        pluginDir.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('name: local_plugin\nversion: 0.1.0\n');
        final File pluginSrc = pluginDir.childDirectory('ohos').childFile('Plugin.ets')
          ..createSync(recursive: true)
          ..writeAsStringSync('export const v = 1;');
        root
            .childFile('.flutter-plugins-dependencies')
            .writeAsStringSync(
              jsonEncode(<String, Object?>{
                'plugins': <String, Object?>{
                  'ohos': <Object?>[
                    <String, Object?>{
                      'name': 'local_plugin',
                      'path': pluginDir.path,
                      'native_build': true,
                    },
                  ],
                },
              }),
            );

        final NativeFingerprint base = computeOhosNativeFingerprint(
          projectDirectory: root,
          engineRevision: 'rev123',
          buildMode: BuildMode.release,
          targetAbis: const <String>['arm64-v8a'],
        );

        expect(
          computeOhosNativeFingerprint(
            projectDirectory: root,
            engineRevision: 'rev123',
            buildMode: BuildMode.release,
            targetAbis: const <String>['arm64-v8a'],
            shouldCodesign: false,
          ).hash,
          isNot(base.hash),
        );
        expect(
          computeOhosNativeFingerprint(
            projectDirectory: root,
            engineRevision: 'rev123',
            buildMode: BuildMode.release,
            targetAbis: const <String>['arm64-v8a'],
            enableImpellerFlag: false,
          ).hash,
          isNot(base.hash),
        );
        expect(
          computeOhosNativeFingerprint(
            projectDirectory: root,
            engineRevision: 'rev123',
            buildMode: BuildMode.release,
            targetAbis: const <String>['arm64-v8a'],
            flavor: 'prod',
          ).hash,
          isNot(base.hash),
        );
        expect(
          computeOhosNativeFingerprint(
            projectDirectory: root,
            engineRevision: 'rev123',
            buildMode: BuildMode.release,
            targetAbis: const <String>['arm64-v8a'],
            dartDefines: const <String>['FOO=bar'],
          ).hash,
          isNot(base.hash),
        );

        pluginSrc.writeAsStringSync('export const v = 2;');
        expect(
          computeOhosNativeFingerprint(
            projectDirectory: root,
            engineRevision: 'rev123',
            buildMode: BuildMode.release,
            targetAbis: const <String>['arm64-v8a'],
          ).hash,
          isNot(base.hash),
        );
      },
    );
  });

  group('ohos_native_shell_zip', () {
    testWithoutContext(
      'rewrites libapp.so and flutter_assets, strips META-INF and signing block',
      () {
        final fs = MemoryFileSystem.test();
        final Directory work = fs.directory('/work')..createSync(recursive: true);
        final File sourceHap = work.childFile('source.hap');
        final File outputHap = work.childFile('out.hap');
        final List<int> signingBlock = utf8.encode('HAP Sig Block 42' * 4);
        final Uint8List sourceBytes = _buildHapBytes(
          files: <String, List<int>>{
            'module.json': utf8.encode('{"module":"entry"}'),
            'libs/arm64-v8a/libflutter.so': utf8.encode('FLUTTER_NATIVE_ENGINE'),
            'libs/arm64-v8a/libapp.so': utf8.encode('OLD_APP_SO'),
            'resources/rawfile/flutter_assets/old.txt': utf8.encode('OLD_ASSET'),
            'META-INF/CERT.SF': utf8.encode('OLD_SIGNATURE'),
          },
          signingBlockBeforeCd: signingBlock,
          storedNames: const <String>{'libs/arm64-v8a/libapp.so'},
        );
        sourceHap.writeAsBytesSync(sourceBytes);

        final File newAppSo = work.childFile('app.so')
          ..writeAsBytesSync(utf8.encode('NEW_APP_SO_1234'));
        final Directory assetsDir = work.childDirectory('flutter_assets')
          ..createSync(recursive: true);
        assetsDir.childFile('AssetManifest.json').writeAsStringSync('{"a":[]}');
        assetsDir.childDirectory('images').childFile('logo.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(<int>[1, 2, 3, 4]);

        final OhosNativeShellZipResult result = rewriteOhosNativeShellHap(
          sourceArchive: sourceHap,
          outputFile: outputHap,
          libAppByAbi: <String, File>{'arm64-v8a': newAppSo},
          flutterAssetsDirectory: assetsDir,
        );

        expect(result.copiedEntries, 2);
        expect(result.strippedEntries, 3);
        expect(result.writtenEntries, 3);

        final Uint8List outBytes = outputHap.readAsBytesSync();
        // Signing block bytes must be completely removed.
        expect(latin1.decode(outBytes), isNot(contains('HAP Sig Block 42')));

        final Archive decoded = ZipDecoder().decodeBytes(outBytes);
        final byName = <String, ArchiveFile>{for (final file in decoded.files) file.name: file};
        expect(
          byName.keys,
          containsAll(<String>[
            'module.json',
            'libs/arm64-v8a/libflutter.so',
            'libs/arm64-v8a/libapp.so',
            'resources/rawfile/flutter_assets/AssetManifest.json',
            'resources/rawfile/flutter_assets/images/logo.png',
          ]),
        );
        expect(byName.containsKey('META-INF/CERT.SF'), isFalse);
        expect(byName.containsKey('resources/rawfile/flutter_assets/old.txt'), isFalse);
        expect(
          utf8.decode(byName['libs/arm64-v8a/libapp.so']!.content as List<int>),
          'NEW_APP_SO_1234',
        );
        expect(byName['libs/arm64-v8a/libapp.so']!.compress, isFalse);
        expect(
          utf8.decode(byName['libs/arm64-v8a/libflutter.so']!.content as List<int>),
          'FLUTTER_NATIVE_ENGINE',
        );
        expect(byName['resources/rawfile/flutter_assets/images/logo.png']!.content, <int>[
          1,
          2,
          3,
          4,
        ]);

        // Shell hash ignores libapp.so, flutter_assets, and META-INF.
        expect(hashOhosHapShell(outputHap), hashOhosHapShell(sourceHap));
        // Sanity check zlib/crc dependencies used by writer.
        expect(getCrc32(utf8.encode('NEW_APP_SO_1234')), isNonZero);
        expect(ZLibEncoder(raw: true).convert(utf8.encode('hello')), isNotEmpty);
      },
    );

    testWithoutContext('rejects invalid ABI names', () {
      final fs = MemoryFileSystem.test();
      final File src = fs.file('/src.hap')
        ..writeAsBytesSync(_buildHapBytes(files: <String, List<int>>{}));
      final Directory assets = fs.directory('/assets')..createSync();
      final File so = fs.file('/app.so')..writeAsBytesSync(<int>[1]);

      expect(
        () => rewriteOhosNativeShellHap(
          sourceArchive: src,
          outputFile: fs.file('/out.hap'),
          libAppByAbi: <String, File>{'../evil': so},
          flutterAssetsDirectory: assets,
        ),
        throwsArgumentError,
      );
    });
  });

  group('OhosNativeShellSigner', () {
    void writeSigningFiles(FileSystem fs, Directory ohosRoot) {
      ohosRoot.childDirectory('sign').childFile('key.p12')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[1]);
      ohosRoot.childDirectory('sign').childFile('profile.p7b')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[2]);
      ohosRoot.childDirectory('sign').childFile('cert.cer')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[3]);
    }

    testWithoutContext(
      'discovers plaintext config and fails closed on DevEco-encrypted password',
      () {
        final fs = MemoryFileSystem.test();
        final Directory ohosRoot = fs.directory('/app/ohos')..createSync(recursive: true);
        writeSigningFiles(fs, ohosRoot);
        const encryptedPwd = '0000001abcdef0123456789abcdef0123456789abcdef0123';

        ohosRoot.childFile('build-profile.json5').writeAsStringSync('''
{
  app: {
    products: [{ name: "prod", signingConfig: "release", compatibleSdkVersion: "5.0.0(12)" }],
    signingConfigs: [
      {
        name: "release",
        material: {
          storeFile: "sign/key.p12",
          storePassword: "$encryptedPwd",
          keyAlias: "myAlias",
          keyPassword: "$encryptedPwd",
          signAlg: "SHA256withECDSA",
          profile: "sign/profile.p7b",
          certpath: "sign/cert.cer",
        },
      },
    ],
  },
}
''');

        final signer = OhosNativeShellSigner(
          fileSystem: fs,
          processManager: FakeProcessManager.empty(),
        );

        final OhosSigningDiscoveryResult blocked = signer.discover(
          ohosRoot: ohosRoot,
          platform: FakePlatform(),
          flavor: 'prod',
        );
        expect(blocked.isOk, isFalse);
        expect(blocked.failure, OhosSigningFailure.encryptedSigningConfig);

        final OhosSigningDiscoveryResult envOverride = signer.discover(
          ohosRoot: ohosRoot,
          platform: FakePlatform(
            environment: const <String, String>{
              'OHOS_STORE_PASSWORD': 'secretStorePassword',
              'OHOS_KEY_PASSWORD': 'secretKeyPassword',
            },
          ),
          flavor: 'prod',
        );
        expect(envOverride.isOk, isTrue);
        expect(envOverride.config!.compatibleVersion, '12');
        expect(envOverride.config.toString(), isNot(contains('secretStorePassword')));
        expect(envOverride.config.toString(), isNot(contains('secretKeyPassword')));
      },
    );

    testWithoutContext(
      'signs, verifies, writes output, and redacts passwords on failure',
      () async {
        final fs = MemoryFileSystem.test();
        final Directory ohosRoot = fs.directory('/app/ohos')..createSync(recursive: true);
        writeSigningFiles(fs, ohosRoot);
        final File inputHap = fs.file('/in.hap')..writeAsBytesSync(<int>[1, 2, 3]);
        final File outputHap = fs.file('/out/signed.hap');
        final File jar = fs.file('/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar')
          ..createSync(recursive: true);
        final sdk = _FakeHarmonySdk('/sdk');
        final config = OhosSigningConfig(
          storeFile: ohosRoot.childDirectory('sign').childFile('key.p12'),
          storePassword: 'TOP_SECRET_STORE_PWD',
          keyAlias: 'demo',
          keyPassword: 'TOP_SECRET_KEY_PWD',
          signAlg: 'SHA256withECDSA',
          profileFile: ohosRoot.childDirectory('sign').childFile('profile.p7b'),
          certFile: ohosRoot.childDirectory('sign').childFile('cert.cer'),
          compatibleVersion: '12',
        );

        final okPm = _ScriptedProcessManager(<ProcessResult Function(List<String>)>[
          (List<String> args) {
            expect(args, contains('sign-app'));
            final int outIdx = args.indexOf('-outFile');
            fs.file(args[outIdx + 1]).writeAsBytesSync(<int>[9, 8, 7]);
            return ProcessResult(1, 0, 'ok', '');
          },
          (List<String> args) {
            expect(args, contains('verify-app'));
            return ProcessResult(2, 0, 'verified', '');
          },
        ]);
        final okSigner = OhosNativeShellSigner(fileSystem: fs, processManager: okPm);
        expect(okSigner.findSignToolJar(sdk)?.path, jar.path);
        final OhosSignResult ok = await okSigner.signAndVerify(
          inputHap: inputHap,
          outputHap: outputHap,
          config: config,
          javaExecutable: 'java',
          signToolJar: jar,
        );
        expect(ok.isOk, isTrue);
        expect(outputHap.readAsBytesSync(), <int>[9, 8, 7]);

        final failPm = _ScriptedProcessManager(<ProcessResult Function(List<String>)>[
          (List<String> _) =>
              ProcessResult(3, 1, '', 'bad pwd TOP_SECRET_STORE_PWD and TOP_SECRET_KEY_PWD'),
        ]);
        final failSigner = OhosNativeShellSigner(fileSystem: fs, processManager: failPm);
        final OhosSignResult failed = await failSigner.signAndVerify(
          inputHap: inputHap,
          outputHap: fs.file('/out/fail.hap'),
          config: config,
          javaExecutable: 'java',
          signToolJar: jar,
        );
        expect(failed.isOk, isFalse);
        expect(failed.failure, OhosSigningFailure.signFailed);
        expect(failed.detail, isNot(contains('TOP_SECRET_STORE_PWD')));
        expect(failed.detail, isNot(contains('TOP_SECRET_KEY_PWD')));
        expect(failed.detail, contains('***'));
      },
    );
  });

  group('OhosNativeShellSwapper and hook', () {
    testWithoutContext(
      'swaps unsigned HAP on cache hit and falls back on encrypted signing',
      () async {
        final fs = MemoryFileSystem.test();
        final Directory root = fs.directory('/app');
        _writeOhosProject(fs, root);
        final File cachedHap = fs.file('/cache/shell.hap')
          ..createSync(recursive: true)
          ..writeAsBytesSync(
            _buildHapBytes(
              files: <String, List<int>>{
                'module.json': utf8.encode('{}'),
                'libs/arm64-v8a/libapp.so': utf8.encode('OLD'),
              },
              storedNames: const <String>{'libs/arm64-v8a/libapp.so'},
            ),
          );
        final File outHap = fs.file('/app/build/ohos/hap/entry-default-unsigned.hap');

        final pm = _ScriptedProcessManager(<ProcessResult Function(List<String>)>[
          (List<String> args) {
            expect(args, contains('ohos_aot_bundle_release_ohos-arm64'));
            expect(args, contains('-dTargetPlatform=ohos-arm64'));
            expect(args.where((String a) => a.startsWith('-dBuildMode=')).length, 1);
            expect(args.any((String a) => a.startsWith('-dDartDefines=')), isFalse);
            expect(args.any((String a) => a.startsWith('--DartDefines=')), isTrue);
            final String outArg = args.firstWhere((String a) => a.startsWith('--output='));
            final Directory staging = fs.directory(outArg.substring('--output='.length));
            staging.childDirectory('arm64-v8a').childFile('app.so')
              ..createSync(recursive: true)
              ..writeAsBytesSync(utf8.encode('FRESH_DART_AOT'));
            staging.childDirectory('flutter_assets').childFile('AssetManifest.json')
              ..createSync(recursive: true)
              ..writeAsStringSync('{}');
            return ProcessResult(4, 0, '', '');
          },
        ]);
        final swapper = OhosNativeShellSwapper(
          fileSystem: fs,
          processManager: pm,
          platform: FakePlatform(),
        );
        final NativeBuildCacheSwapResult<File> result = await swapper.swap(
          OhosNativeShellSwapRequest(
            projectDirectory: root,
            ohosRoot: root.childDirectory('ohos'),
            ohosBuildInfo: const OhosBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                dartDefines: <String>['FOO=1', 'BAR=2'],
                packageConfigPath: '.dart_tool/package_config.json',
                nativeCache: true,
              ),
              targetArchs: <OhosArch>[OhosArch.arm64_v8a],
              shouldCodesign: false,
            ),
            target: 'lib/main.dart',
            flutterRoot: '/flutter',
            cachedShellHap: cachedHap,
            outputHap: outHap,
          ),
        );
        expect(result.isHit, isTrue);
        final Archive decoded = ZipDecoder().decodeBytes(outHap.readAsBytesSync());
        final ArchiveFile libApp = decoded.files.firstWhere(
          (f) => f.name == 'libs/arm64-v8a/libapp.so',
        );
        expect(utf8.decode(libApp.content as List<int>), 'FRESH_DART_AOT');

        // Debug mode falls back immediately.
        final NativeBuildCacheSwapResult<File> debugResult = await swapper.swap(
          OhosNativeShellSwapRequest(
            projectDirectory: root,
            ohosRoot: root.childDirectory('ohos'),
            ohosBuildInfo: const OhosBuildInfo(
              BuildInfo(
                BuildMode.debug,
                null,
                treeShakeIcons: false,
                dartDefines: <String>['FOO=1', 'BAR=2'],
                packageConfigPath: '.dart_tool/package_config.json',
                nativeCache: true,
              ),
              targetArchs: <OhosArch>[OhosArch.arm64_v8a],
              shouldCodesign: false,
            ),
            target: 'lib/main.dart',
            flutterRoot: '/flutter',
            cachedShellHap: cachedHap,
            outputHap: outHap,
          ),
        );
        expect(debugResult.isHit, isFalse);
        expect(debugResult.fallbackReason, 'non_aot_mode');

        // Encrypted signingConfig falls back cleanly without running flutter assemble.
        final Directory signDir = root.childDirectory('ohos').childDirectory('sign')
          ..createSync(recursive: true);
        signDir.childFile('key.p12').writeAsBytesSync(<int>[1]);
        signDir.childFile('profile.p7b').writeAsBytesSync(<int>[2]);
        signDir.childFile('cert.cer').writeAsBytesSync(<int>[3]);
        root.childDirectory('ohos').childFile('build-profile.json5').writeAsStringSync('''
{
  app: {
    products: [{ name: "default", signingConfig: "default", compatibleSdkVersion: "5.0.0(12)" }],
    signingConfigs: [
      {
        name: "default",
        material: {
          storeFile: "sign/key.p12",
          storePassword: "0000001abcdef0123456789abcdef0123456789abcdef0123",
          keyAlias: "myAlias",
          keyPassword: "0000001abcdef0123456789abcdef0123456789abcdef0123",
          signAlg: "SHA256withECDSA",
          profile: "sign/profile.p7b",
          certpath: "sign/cert.cer",
        },
      },
    ],
  },
}
''');
        final encryptedSwapper = OhosNativeShellSwapper(
          fileSystem: fs,
          processManager: FakeProcessManager.empty(),
          platform: FakePlatform(),
        );
        final NativeBuildCacheSwapResult<File> encryptedResult = await encryptedSwapper.swap(
          OhosNativeShellSwapRequest(
            projectDirectory: root,
            ohosRoot: root.childDirectory('ohos'),
            ohosBuildInfo: const OhosBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                dartDefines: <String>['FOO=1', 'BAR=2'],
                packageConfigPath: '.dart_tool/package_config.json',
                nativeCache: true,
              ),
              targetArchs: <OhosArch>[OhosArch.arm64_v8a],
            ),
            target: 'lib/main.dart',
            flutterRoot: '/flutter',
            cachedShellHap: cachedHap,
            outputHap: outHap,
          ),
        );
        expect(encryptedResult.isHit, isFalse);
        expect(encryptedResult.fallbackReason, 'encrypted_signing_config');

        // Missing hap-sign-tool.jar with plaintext env override falls back cleanly.
        final missingToolSwapper = OhosNativeShellSwapper(
          fileSystem: fs,
          processManager: FakeProcessManager.empty(),
          platform: FakePlatform(
            environment: const <String, String>{
              'OHOS_STORE_PASSWORD': 'plainStorePwd',
              'OHOS_KEY_PASSWORD': 'plainKeyPwd',
            },
          ),
        );
        final NativeBuildCacheSwapResult<File> missingToolResult = await missingToolSwapper.swap(
          OhosNativeShellSwapRequest(
            projectDirectory: root,
            ohosRoot: root.childDirectory('ohos'),
            ohosBuildInfo: const OhosBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                dartDefines: <String>['FOO=1', 'BAR=2'],
                packageConfigPath: '.dart_tool/package_config.json',
                nativeCache: true,
              ),
              targetArchs: <OhosArch>[OhosArch.arm64_v8a],
            ),
            target: 'lib/main.dart',
            flutterRoot: '/flutter',
            cachedShellHap: cachedHap,
            outputHap: outHap,
            harmonySdk: _FakeHarmonySdk('/empty_sdk'),
          ),
        );
        expect(missingToolResult.isHit, isFalse);
        expect(missingToolResult.fallbackReason, 'missing_sign_tool');

        // Signed hit invokes assemble + sign-app + verify-app and writes output HAP.
        final File jar = fs.file('/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar')
          ..createSync(recursive: true);
        final signedPm = _ScriptedProcessManager(<ProcessResult Function(List<String>)>[
          (List<String> args) {
            final String outArg = args.firstWhere((String a) => a.startsWith('--output='));
            final Directory staging = fs.directory(outArg.substring('--output='.length));
            staging.childDirectory('arm64-v8a').childFile('app.so')
              ..createSync(recursive: true)
              ..writeAsBytesSync(utf8.encode('SIGNED_AOT'));
            staging.childDirectory('flutter_assets').childFile('AssetManifest.json')
              ..createSync(recursive: true)
              ..writeAsStringSync('{}');
            return ProcessResult(5, 0, '', '');
          },
          (List<String> args) {
            expect(args, contains(jar.path));
            expect(args, contains('sign-app'));
            final int outIdx = args.indexOf('-outFile');
            fs.file(args[outIdx + 1]).writeAsBytesSync(<int>[7, 7, 7]);
            return ProcessResult(6, 0, '', '');
          },
          (List<String> args) {
            expect(args, contains('verify-app'));
            return ProcessResult(7, 0, 'verified', '');
          },
        ]);
        final File signedOut = fs.file('/app/build/ohos/hap/entry-default-signed.hap');
        final signedSwapper = OhosNativeShellSwapper(
          fileSystem: fs,
          processManager: signedPm,
          platform: FakePlatform(
            environment: const <String, String>{
              'OHOS_STORE_PASSWORD': 'plainStorePwd',
              'OHOS_KEY_PASSWORD': 'plainKeyPwd',
            },
          ),
        );
        final NativeBuildCacheSwapResult<File> signedResult = await signedSwapper.swap(
          OhosNativeShellSwapRequest(
            projectDirectory: root,
            ohosRoot: root.childDirectory('ohos'),
            ohosBuildInfo: const OhosBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                dartDefines: <String>['FOO=1', 'BAR=2'],
                packageConfigPath: '.dart_tool/package_config.json',
                nativeCache: true,
              ),
              targetArchs: <OhosArch>[OhosArch.arm64_v8a],
            ),
            target: 'lib/main.dart',
            flutterRoot: '/flutter',
            cachedShellHap: cachedHap,
            outputHap: signedOut,
            harmonySdk: _FakeHarmonySdk('/sdk'),
          ),
        );
        expect(signedResult.isHit, isTrue);
        expect(signedOut.readAsBytesSync(), <int>[7, 7, 7]);
      },
    );

    testUsingContext(
      'hook stays disabled when flag is off, bypasses in CI, and caches miss->hit',
      () async {
        const fs = LocalFileSystem();
        final Directory tempRoot = fs.systemTempDirectory.createTempSync(
          'loongbird_ohos_nbc_test_',
        );
        addTearDown(() {
          if (tempRoot.existsSync()) {
            tempRoot.deleteSync(recursive: true);
          }
        });
        final Directory root = tempRoot.childDirectory('app');
        _writeOhosProject(fs, root);
        final FlutterProject project = FlutterProject.fromDirectory(root);
        final logger = BufferLogger.test();
        final store = NativeShellCacheStore(
          fileSystem: fs,
          platform: FakePlatform(),
          shorebirdRootOverride: tempRoot.childDirectory('store'),
        );
        final File outHap = root
            .childDirectory('build')
            .childDirectory('ohos')
            .childDirectory('hap')
            .childFile('entry-default-unsigned.hap');
        final File builtHap = tempRoot.childFile('built.hap')
          ..writeAsBytesSync(
            _buildHapBytes(
              files: <String, List<int>>{
                'module.json': utf8.encode('{}'),
                'libs/arm64-v8a/libapp.so': utf8.encode('V1'),
              },
            ),
          );

        // 1. Flag disabled => returns null with no trace args.
        Map<String, Object?>? traceArgs;
        final NativeBuildCacheSession<File>? off = startOhosNativeBuildCache(
          project: project,
          ohosBuildInfo: const OhosBuildInfo(
            BuildInfo(
              BuildMode.release,
              null,
              treeShakeIcons: false,
              dartDefines: <String>['FOO=1', 'BAR=2'],
              packageConfigPath: '.dart_tool/package_config.json',
            ),
            targetArchs: <OhosArch>[OhosArch.arm64_v8a],
            shouldCodesign: false,
          ),
          target: 'lib/main.dart',
          outputHap: outHap,
          fileSystem: fs,
          platform: FakePlatform(),
          processManager: FakeProcessManager.empty(),
          logger: logger,
          store: store,
          flutterRootOverride: '/flutter',
          onTraceArgs: (Map<String, Object?> args) => traceArgs = args,
        );
        expect(off, isNull);
        expect(traceArgs, isNull);

        // 2. CI environment => bypassed with trace args.
        for (final ciKey in const <String>[
          'CI',
          'GITHUB_ACTIONS',
          'BUILDKITE',
          'CODEMAGIC_PROJECT_ID',
          'BITRISE_IO',
          'GITLAB_CI',
        ]) {
          traceArgs = null;
          final NativeBuildCacheSession<File>? ciSession = startOhosNativeBuildCache(
            project: project,
            ohosBuildInfo: const OhosBuildInfo(
              BuildInfo(
                BuildMode.release,
                null,
                treeShakeIcons: false,
                packageConfigPath: '.dart_tool/package_config.json',
                nativeCache: true,
              ),
              targetArchs: <OhosArch>[OhosArch.arm64_v8a],
              shouldCodesign: false,
            ),
            target: 'lib/main.dart',
            outputHap: outHap,
            fileSystem: fs,
            platform: FakePlatform(environment: <String, String>{ciKey: 'true'}),
            processManager: FakeProcessManager.empty(),
            logger: logger,
            store: store,
            flutterRootOverride: '/flutter',
            onTraceArgs: (Map<String, Object?> args) => traceArgs = args,
          );
          expect(ciSession, isNull, reason: 'Expected CI bypass for $ciKey');
          expect(traceArgs?['outcome'], 'bypass_ci', reason: 'Expected bypass_ci for $ciKey');
        }

        // 3. Miss -> populate -> hit round-trip.
        final env = FakePlatform();
        const info = OhosBuildInfo(
          BuildInfo(
            BuildMode.release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
            nativeCache: true,
          ),
          targetArchs: <OhosArch>[OhosArch.arm64_v8a],
          shouldCodesign: false,
        );
        final NativeBuildCacheSession<File>? missSession = startOhosNativeBuildCache(
          project: project,
          ohosBuildInfo: info,
          target: 'lib/main.dart',
          outputHap: outHap,
          fileSystem: fs,
          platform: env,
          processManager: FakeProcessManager.empty(),
          logger: logger,
          store: store,
          flutterRootOverride: '/flutter',
        );
        expect(missSession, isNotNull);
        expect(await missSession!.tryRestore(), isNull);
        missSession.populate(builtHap);

        final hitPm = _ScriptedProcessManager(<ProcessResult Function(List<String>)>[
          (List<String> args) {
            final String outArg = args.firstWhere((String a) => a.startsWith('--output='));
            final Directory staging = fs.directory(outArg.substring('--output='.length));
            staging.childDirectory('arm64-v8a').childFile('app.so')
              ..createSync(recursive: true)
              ..writeAsBytesSync(utf8.encode('V2'));
            staging.childDirectory('flutter_assets').childFile('a.txt')
              ..createSync(recursive: true)
              ..writeAsStringSync('hello');
            return ProcessResult(8, 0, '', '');
          },
        ]);
        Map<String, Object?>? hitTraceArgs;
        final NativeBuildCacheSession<File>? hitSession = startOhosNativeBuildCache(
          project: project,
          ohosBuildInfo: info,
          target: 'lib/main.dart',
          outputHap: outHap,
          fileSystem: fs,
          platform: env,
          processManager: hitPm,
          logger: logger,
          store: store,
          flutterRootOverride: '/flutter',
          onTraceArgs: (Map<String, Object?> args) => hitTraceArgs = args,
        );
        final File? restored = await hitSession!.tryRestore();
        expect(
          restored?.path,
          outHap.path,
          reason: 'hitTraceArgs=$hitTraceArgs trace=${logger.traceText}',
        );
        final Archive decoded = ZipDecoder().decodeBytes(outHap.readAsBytesSync());
        final ArchiveFile libApp = decoded.files.firstWhere(
          (f) => f.name == 'libs/arm64-v8a/libapp.so',
        );
        expect(utf8.decode(libApp.content as List<int>), 'V2');
      },
      overrides: <Type, Generator>{
        FileSystem: () => const LocalFileSystem(),
        ProcessManager: () => FakeProcessManager.empty(),
      },
    );

    testUsingContext('BuildHapCommand and BuildAppCommand expose --shorebird-native-cache', () {
      final hap = BuildHapCommand(logger: BufferLogger.test());
      final app = BuildAppCommand(logger: BufferLogger.test());
      expect(hap.argParser.options.containsKey(FlutterOptions.kShorebirdNativeCache), isTrue);
      expect(app.argParser.options.containsKey(FlutterOptions.kShorebirdNativeCache), isTrue);
    });
  });
}
