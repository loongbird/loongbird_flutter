// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../convert.dart';

/// The define for the patch public key, encoded with
/// [encodeShorebirdPublicKey].
const kShorebirdPublicKey = 'ShorebirdPublicKey';

/// The define for the cap on the iOS/macOS DD table in bytes. Absent means no
/// DD pass.
const kShorebirdDdMaxBytes = 'ShorebirdDdMaxBytes';

/// The define for an add-to-app module's release version (`release_version` in
/// the generated `shorebird.yaml`).
const kShorebirdReleaseVersion = 'ShorebirdReleaseVersion';

/// The define for a flavored add-to-app module's app ID (`app_id` in the
/// generated `shorebird.yaml`).
const kShorebirdAppId = 'ShorebirdAppId';

/// Encodes the patch public key for [kShorebirdPublicKey].
///
/// The key is base64, and an xcconfig reads `//` as the start of a comment,
/// so base64url avoids truncation because it has no `/`.
String encodeShorebirdPublicKey(String key) => base64Url.encode(utf8.encode(key));

/// The patch public key in [environmentDefines], or null if it is unset.
String? decodeShorebirdPublicKey(Map<String, String> environmentDefines) {
  final String? encoded = environmentDefines[kShorebirdPublicKey];
  if (encoded == null || encoded.isEmpty) {
    return null;
  }
  return utf8.decode(base64Url.decode(encoded));
}

/// The add-to-app release version in [environmentDefines], or null if unset.
String? shorebirdReleaseVersion(Map<String, String> environmentDefines) {
  final String? value = environmentDefines[kShorebirdReleaseVersion];
  return (value == null || value.isEmpty) ? null : value;
}

/// The add-to-app app ID override in [environmentDefines], or null if unset.
String? shorebirdAppId(Map<String, String> environmentDefines) {
  final String? value = environmentDefines[kShorebirdAppId];
  return (value == null || value.isEmpty) ? null : value;
}
