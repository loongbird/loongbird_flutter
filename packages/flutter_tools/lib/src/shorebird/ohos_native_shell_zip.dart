// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show InputStream, ZipDirectory, ZipFileHeader, getCrc32;

import '../base/file_system.dart';
import '../base/io.dart';
import 'native_fingerprint.dart';

const int _lfhSignature = 0x04034b50;
const int _cdSignature = 0x02014b50;
const int _eocdSignature = 0x06054b50;
const int _lfhFixedSize = 30;
const int _cdFixedSize = 46;
const int _eocdFixedSize = 22;
const int _maxEocdSearch = _eocdFixedSize + 0xffff;

const int _methodStored = 0;
const int _methodDeflated = 8;
const int _flagDataDescriptor = 0x0008;
const int _flagUtf8 = 0x0800;
const int _zipVersion = 20;
const int _dosDate1980 = 0x0021; // 1980-01-01 reproducible timestamp.
const int _uint16Max = 0xffff;
const int _uint32Max = 0xffffffff;
const int _copyBufferSize = 64 * 1024;

const String ohosAssetsZipPrefix = 'resources/rawfile/flutter_assets/';
const String ohosLibsZipPrefix = 'libs/';

/// Summary of entries processed by [rewriteOhosNativeShellHap].
class OhosNativeShellZipResult {
  const OhosNativeShellZipResult({
    required this.copiedEntries,
    required this.strippedEntries,
    required this.writtenEntries,
  });

  final int copiedEntries;
  final int strippedEntries;
  final int writtenEntries;
}

/// Computes a zero-decompression SHA-256 digest of the native shell entries
/// inside an OHOS `.hap` archive (excluding `libs/*/libapp.so`,
/// `resources/rawfile/flutter_assets/**`, and `META-INF/`).
String? hashOhosHapShell(File hapFile) {
  if (!hapFile.existsSync()) {
    return null;
  }
  final Uint8List bytes = hapFile.readAsBytesSync();
  final ZipDirectory directory;
  try {
    directory = ZipDirectory.read(InputStream(bytes));
  } on Object {
    return null;
  }
  final entries = <String, String>{};
  for (final ZipFileHeader header in directory.fileHeaders) {
    final String name = header.filename.replaceAll(r'\', '/');
    if (name.endsWith('/') ||
        name.startsWith('META-INF/') ||
        name.startsWith(ohosAssetsZipPrefix) ||
        (name.startsWith(ohosLibsZipPrefix) && name.endsWith('/libapp.so'))) {
      continue;
    }
    entries[name] = '${header.crc32 ?? 0}:${header.uncompressedSize ?? 0}';
  }
  return hashSortedEntries(entries);
}

/// Rewrites an OHOS `.hap` archive into [outputFile], stream-copying native
/// entries verbatim while replacing `libs/<abi>/libapp.so` and
/// `resources/rawfile/flutter_assets/**`.
///
/// Any trailing HAP Signing Block before the Central Directory and any old
/// `META-INF/` entries are dropped so the output is a clean unsigned HAP ready
/// to ship (`--no-codesign`) or re-sign via `hap-sign-tool.jar`.
OhosNativeShellZipResult rewriteOhosNativeShellHap({
  required File sourceArchive,
  required File outputFile,
  required Map<String, File> libAppByAbi,
  required Directory flutterAssetsDirectory,
}) {
  final List<String> sortedAbis = libAppByAbi.keys.toList()..sort();
  for (final abi in sortedAbis) {
    if (abi.isEmpty || abi.contains('/') || abi.contains(r'\') || abi == '.' || abi == '..') {
      throw ArgumentError.value(abi, 'libAppByAbi', 'Invalid OHOS ABI name.');
    }
  }
  if (!flutterAssetsDirectory.existsSync()) {
    throw FileSystemException(
      'flutter_assets directory does not exist',
      flutterAssetsDirectory.path,
    );
  }

  outputFile.parent.createSync(recursive: true);
  final File tempFile = outputFile.parent.childFile('${outputFile.basename}.tmp.$pid');
  final buffer = Uint8List(_copyBufferSize);
  final cdRecords = <Uint8List>[];
  var copied = 0;
  var stripped = 0;
  var written = 0;
  var writeOffset = 0;

  final RandomAccessFile reader = sourceArchive.openSync();
  RandomAccessFile? writer;
  try {
    final int fileLength = reader.lengthSync();
    final List<_ZipEntry> entries = _readCentralDirectory(reader, fileLength);
    final storedAssetPaths = <String>{};
    final entryMethods = <String, int>{};

    writer = tempFile.openSync(mode: FileMode.write);
    for (final entry in entries) {
      final String name = entry.name;
      if (name.startsWith('META-INF/') ||
          name.startsWith(ohosAssetsZipPrefix) ||
          (name.startsWith(ohosLibsZipPrefix) && name.endsWith('/libapp.so'))) {
        if (name.startsWith(ohosAssetsZipPrefix) && entry.method == _methodStored) {
          storedAssetPaths.add(name.substring(ohosAssetsZipPrefix.length));
        }
        if (name.startsWith(ohosLibsZipPrefix) && name.endsWith('/libapp.so')) {
          entryMethods[name] = entry.method;
        }
        stripped++;
        continue;
      }

      _ensureUint32(writeOffset, 'output HAP offset');
      final localOffset = writeOffset;
      final Uint8List lfhHeader = _readExact(reader, entry.localHeaderOffset, _lfhFixedSize);
      final lfhView = ByteData.sublistView(lfhHeader);
      if (lfhView.getUint32(0, Endian.little) != _lfhSignature) {
        throw FormatException('Invalid local file header signature for "$name".');
      }
      final int lfhNameLen = lfhView.getUint16(26, Endian.little);
      final int lfhExtraLen = lfhView.getUint16(28, Endian.little);
      final int dataStart = entry.localHeaderOffset + _lfhFixedSize + lfhNameLen + lfhExtraLen;
      final int totalCopyBytes =
          _lfhFixedSize +
          lfhNameLen +
          lfhExtraLen +
          entry.compressedSize +
          ((entry.flags & _flagDataDescriptor) != 0
              ? _dataDescriptorSize(reader, dataStart + entry.compressedSize)
              : 0);
      _copyRange(reader, writer, entry.localHeaderOffset, totalCopyBytes, buffer);
      writeOffset += totalCopyBytes;
      cdRecords.add(_withLocalHeaderOffset(entry.rawCdRecord, localOffset));
      copied++;
    }

    // Write replacement libapp.so entries, preserving the shell's method
    // (defaulting to STORED when absent so native loading stays fast).
    for (final abi in sortedAbis) {
      final File soFile = libAppByAbi[abi]!;
      final zipPath = '$ohosLibsZipPrefix$abi/libapp.so';
      final int method = entryMethods[zipPath] ?? _methodStored;
      final Uint8List bytes = soFile.readAsBytesSync();
      final ({int nextOffset, Uint8List cdRecord}) record = _writeEntry(
        writer: writer,
        offset: writeOffset,
        name: zipPath,
        uncompressedBytes: bytes,
        storeUncompressed: method == _methodStored,
      );
      writeOffset = record.nextOffset;
      cdRecords.add(record.cdRecord);
      written++;
    }

    // Write replacement flutter_assets entries in sorted order.
    final assets = <String, File>{};
    walkNativeDirectory(
      root: flutterAssetsDirectory,
      current: flutterAssetsDirectory,
      fs: flutterAssetsDirectory.fileSystem,
      excludedDirs: const <String>{},
      onFile: (String relPath, File file) {
        assets[relPath] = file;
      },
      onLink: (String relPath, Link _) {
        throw FormatException('Symlink not allowed in flutter_assets: $relPath');
      },
    );
    final List<String> sortedAssets = assets.keys.toList()..sort();
    for (final relPath in sortedAssets) {
      final File file = assets[relPath]!;
      final Uint8List bytes = file.readAsBytesSync();
      final bool store = storedAssetPaths.contains(relPath) || bytes.isEmpty;
      final ({int nextOffset, Uint8List cdRecord}) record = _writeEntry(
        writer: writer,
        offset: writeOffset,
        name: '$ohosAssetsZipPrefix$relPath',
        uncompressedBytes: bytes,
        storeUncompressed: store,
      );
      writeOffset = record.nextOffset;
      cdRecords.add(record.cdRecord);
      written++;
    }

    _ensureUint32(writeOffset, 'central directory offset');
    final cdOffset = writeOffset;
    var cdSize = 0;
    for (final record in cdRecords) {
      writer.writeFromSync(record);
      cdSize += record.length;
    }
    _ensureUint32(cdSize, 'central directory size');
    if (cdRecords.length > _uint16Max) {
      throw const FormatException('Too many ZIP entries for non-Zip64 HAP.');
    }
    final eocd = ByteData(_eocdFixedSize)
      ..setUint32(0, _eocdSignature, Endian.little)
      ..setUint16(4, 0, Endian.little)
      ..setUint16(6, 0, Endian.little)
      ..setUint16(8, cdRecords.length, Endian.little)
      ..setUint16(10, cdRecords.length, Endian.little)
      ..setUint32(12, cdSize, Endian.little)
      ..setUint32(16, cdOffset, Endian.little)
      ..setUint16(20, 0, Endian.little);
    writer.writeFromSync(eocd.buffer.asUint8List());
    writer.closeSync();
    writer = null;
    reader.closeSync();

    if (outputFile.existsSync()) {
      outputFile.deleteSync();
    }
    tempFile.renameSync(outputFile.path);
    return OhosNativeShellZipResult(
      copiedEntries: copied,
      strippedEntries: stripped,
      writtenEntries: written,
    );
  } on Object {
    try {
      writer?.closeSync();
    } on FileSystemException {
      // Best-effort cleanup.
    }
    try {
      reader.closeSync();
    } on FileSystemException {
      // Best-effort cleanup.
    }
    if (tempFile.existsSync()) {
      tempFile.deleteSync();
    }
    rethrow;
  }
}

class _ZipEntry {
  _ZipEntry({
    required this.name,
    required this.flags,
    required this.method,
    required this.compressedSize,
    required this.localHeaderOffset,
    required this.rawCdRecord,
  });

  final String name;
  final int flags;
  final int method;
  final int compressedSize;
  final int localHeaderOffset;
  final Uint8List rawCdRecord;
}

List<_ZipEntry> _readCentralDirectory(RandomAccessFile reader, int fileLength) {
  if (fileLength < _eocdFixedSize) {
    throw const FormatException('HAP archive is truncated.');
  }
  final int searchLen = fileLength < _maxEocdSearch ? fileLength : _maxEocdSearch;
  final int searchStart = fileLength - searchLen;
  final Uint8List tail = _readExact(reader, searchStart, searchLen);
  var eocdOffset = -1;
  for (int i = tail.length - _eocdFixedSize; i >= 0; i--) {
    if (tail[i] == 0x50 && tail[i + 1] == 0x4b && tail[i + 2] == 0x05 && tail[i + 3] == 0x06) {
      final view = ByteData.sublistView(tail, i, i + _eocdFixedSize);
      final int commentLen = view.getUint16(20, Endian.little);
      if (i + _eocdFixedSize + commentLen == tail.length) {
        eocdOffset = searchStart + i;
        break;
      }
    }
  }
  if (eocdOffset < 0) {
    throw const FormatException('Could not locate ZIP End of Central Directory.');
  }
  final Uint8List eocdBytes = _readExact(reader, eocdOffset, _eocdFixedSize);
  final eocd = ByteData.sublistView(eocdBytes);
  final int diskNo = eocd.getUint16(4, Endian.little);
  final int cdDisk = eocd.getUint16(6, Endian.little);
  if (diskNo != 0 || cdDisk != 0) {
    throw const FormatException('Multi-disk HAP archives are not supported.');
  }
  final int count = eocd.getUint16(10, Endian.little);
  final int cdSize = eocd.getUint32(12, Endian.little);
  final int cdOffset = eocd.getUint32(16, Endian.little);
  if (count == _uint16Max || cdSize == _uint32Max || cdOffset == _uint32Max) {
    throw const FormatException('Zip64 HAP archives are not supported.');
  }
  if (cdOffset + cdSize > eocdOffset) {
    throw const FormatException('Central directory extends past EOCD.');
  }

  final Uint8List cdBytes = _readExact(reader, cdOffset, cdSize);
  final result = <_ZipEntry>[];
  var cursor = 0;
  for (var i = 0; i < count; i++) {
    if (cursor + _cdFixedSize > cdBytes.length) {
      throw const FormatException('Truncated central directory entry.');
    }
    final view = ByteData.sublistView(cdBytes, cursor, cursor + _cdFixedSize);
    if (view.getUint32(0, Endian.little) != _cdSignature) {
      throw const FormatException('Invalid central directory signature.');
    }
    final int flags = view.getUint16(8, Endian.little);
    final int method = view.getUint16(10, Endian.little);
    final int compSize = view.getUint32(20, Endian.little);
    final int uncompSize = view.getUint32(24, Endian.little);
    final int nameLen = view.getUint16(28, Endian.little);
    final int extraLen = view.getUint16(30, Endian.little);
    final int commentLen = view.getUint16(32, Endian.little);
    final int localOffset = view.getUint32(42, Endian.little);
    if (compSize == _uint32Max || uncompSize == _uint32Max || localOffset == _uint32Max) {
      throw const FormatException('Zip64 HAP entries are not supported.');
    }
    final int recordEnd = cursor + _cdFixedSize + nameLen + extraLen + commentLen;
    if (recordEnd > cdBytes.length) {
      throw const FormatException('Truncated central directory variable fields.');
    }
    final nameBytes = Uint8List.sublistView(
      cdBytes,
      cursor + _cdFixedSize,
      cursor + _cdFixedSize + nameLen,
    );
    final String name =
        ((flags & _flagUtf8) != 0 ? utf8.decode(nameBytes) : latin1.decode(nameBytes)).replaceAll(
          r'\',
          '/',
        );
    result.add(
      _ZipEntry(
        name: name,
        flags: flags,
        method: method,
        compressedSize: compSize,
        localHeaderOffset: localOffset,
        rawCdRecord: Uint8List.fromList(Uint8List.sublistView(cdBytes, cursor, recordEnd)),
      ),
    );
    cursor = recordEnd;
  }
  return result;
}

int _dataDescriptorSize(RandomAccessFile reader, int offset) {
  final Uint8List probe = _readExact(reader, offset, 4);
  final int sig = ByteData.sublistView(probe).getUint32(0, Endian.little);
  return sig == 0x08074b50 ? 16 : 12;
}

Uint8List _withLocalHeaderOffset(Uint8List raw, int offset) {
  final copy = Uint8List.fromList(raw);
  ByteData.sublistView(copy).setUint32(42, offset, Endian.little);
  return copy;
}

({int nextOffset, Uint8List cdRecord}) _writeEntry({
  required RandomAccessFile writer,
  required int offset,
  required String name,
  required Uint8List uncompressedBytes,
  required bool storeUncompressed,
}) {
  _ensureUint32(offset, 'output HAP offset');
  final Uint8List nameBytes = utf8.encode(name);
  final int crc = getCrc32(uncompressedBytes);
  final int method;
  final Uint8List payload;
  if (storeUncompressed) {
    method = _methodStored;
    payload = uncompressedBytes;
  } else {
    final deflated = Uint8List.fromList(ZLibEncoder(raw: true).convert(uncompressedBytes));
    if (deflated.length < uncompressedBytes.length) {
      method = _methodDeflated;
      payload = deflated;
    } else {
      method = _methodStored;
      payload = uncompressedBytes;
    }
  }
  _ensureUint32(payload.length, 'entry compressed size');
  _ensureUint32(uncompressedBytes.length, 'entry uncompressed size');

  final lfh = ByteData(_lfhFixedSize)
    ..setUint32(0, _lfhSignature, Endian.little)
    ..setUint16(4, _zipVersion, Endian.little)
    ..setUint16(6, _flagUtf8, Endian.little)
    ..setUint16(8, method, Endian.little)
    ..setUint16(10, 0, Endian.little)
    ..setUint16(12, _dosDate1980, Endian.little)
    ..setUint32(14, crc, Endian.little)
    ..setUint32(18, payload.length, Endian.little)
    ..setUint32(22, uncompressedBytes.length, Endian.little)
    ..setUint16(26, nameBytes.length, Endian.little)
    ..setUint16(28, 0, Endian.little);
  writer
    ..writeFromSync(lfh.buffer.asUint8List())
    ..writeFromSync(nameBytes)
    ..writeFromSync(payload);

  final cd = Uint8List(_cdFixedSize + nameBytes.length);
  ByteData.sublistView(cd)
    ..setUint32(0, _cdSignature, Endian.little)
    ..setUint16(4, _zipVersion, Endian.little)
    ..setUint16(6, _zipVersion, Endian.little)
    ..setUint16(8, _flagUtf8, Endian.little)
    ..setUint16(10, method, Endian.little)
    ..setUint16(12, 0, Endian.little)
    ..setUint16(14, _dosDate1980, Endian.little)
    ..setUint32(16, crc, Endian.little)
    ..setUint32(20, payload.length, Endian.little)
    ..setUint32(24, uncompressedBytes.length, Endian.little)
    ..setUint16(28, nameBytes.length, Endian.little)
    ..setUint16(30, 0, Endian.little)
    ..setUint16(32, 0, Endian.little)
    ..setUint16(34, 0, Endian.little)
    ..setUint16(36, 0, Endian.little)
    ..setUint32(38, 0x81a4 << 16, Endian.little)
    ..setUint32(42, offset, Endian.little);
  cd.setRange(_cdFixedSize, cd.length, nameBytes);

  return (nextOffset: offset + _lfhFixedSize + nameBytes.length + payload.length, cdRecord: cd);
}

Uint8List _readExact(RandomAccessFile reader, int offset, int length) {
  reader.setPositionSync(offset);
  final Uint8List out = reader.readSync(length);
  if (out.length != length) {
    throw const FormatException('Unexpected end of HAP archive.');
  }
  return out;
}

void _copyRange(
  RandomAccessFile reader,
  RandomAccessFile writer,
  int startOffset,
  int length,
  Uint8List buffer,
) {
  reader.setPositionSync(startOffset);
  var remaining = length;
  while (remaining > 0) {
    final int chunk = remaining < buffer.length ? remaining : buffer.length;
    final int read = reader.readIntoSync(buffer, 0, chunk);
    if (read <= 0) {
      throw const FormatException('Unexpected EOF while copying HAP entry.');
    }
    writer.writeFromSync(buffer, 0, read);
    remaining -= read;
  }
}

void _ensureUint32(int value, String label) {
  if (value < 0 || value > _uint32Max) {
    throw FormatException('HAP $label exceeds 32-bit ZIP limit.');
  }
}
