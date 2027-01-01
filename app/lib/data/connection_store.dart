// Copyright 2026 Dennis Logghe
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connection_file.dart'
    if (dart.library.io) 'connection_file_native.dart';

/// The three values that a live connection needs, empty where not known.
class ConnectionValues {
  const ConnectionValues({
    this.serverUrl = '',
    this.projectId = '',
    this.credential = '',
    this.certificate = '',
  });

  /// The values compiled into this build with `--dart-define`. A packaged build
  /// has no credential, because everyone who gets the file can read it.
  static const ConnectionValues fromBuild = ConnectionValues(
    serverUrl: String.fromEnvironment('ATLAS_SERVER_URL'),
    projectId: String.fromEnvironment('ATLAS_PROJECT_ID'),
    credential: String.fromEnvironment('ATLAS_CREDENTIAL'),
  );

  final String serverUrl;
  final String projectId;
  final String credential;

  /// SHA-256 fingerprint of the server's own certificate, which a scanned code
  /// brings. Empty for a certificate that the system trusts.
  final String certificate;

  bool get isComplete =>
      serverUrl.isNotEmpty && projectId.isNotEmpty && credential.isNotEmpty;

  ConnectionValues withCredential(String credential) => ConnectionValues(
        serverUrl: serverUrl,
        projectId: projectId,
        credential: credential,
        certificate: certificate,
      );
}

/// Remembers a connection between two runs of the app.
///
/// The server address and the project are ordinary preferences. Android keeps
/// the credential too, encrypted with a key in the Android Keystore. On a
/// desktop the launcher keeps all of it in a file that only the user can read,
/// and this class only reads that. A browser's storage is readable by any
/// script on the origin, so the web holds the credential in memory.
class ConnectionStore {
  const ConnectionStore();

  static const FlutterSecureStorage _secure = FlutterSecureStorage();
  static const String _serverKey = 'connection.server';
  static const String _projectKey = 'connection.project';
  static const String _certificateKey = 'connection.certificate';
  static const String _credentialKey = 'connection.credential';

  /// In an Android browser `defaultTargetPlatform` is Android too, so the web
  /// has to be ruled out first.
  bool get keepsCredential =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// What the desktop launcher set up, or null without one.
  ConnectionValues? loadLauncherConnection() {
    final content = readConnectionFile();
    if (content == null) {
      return null;
    }
    final record = jsonDecode(content) as Map;
    return ConnectionValues(
      serverUrl: record['server'] as String,
      projectId: record['project'] as String,
      credential: record['credential'] as String,
      certificate: record['certificate'] as String? ?? '',
    );
  }

  Future<ConnectionValues> load() async {
    final preferences = await SharedPreferences.getInstance();
    return ConnectionValues(
      serverUrl: preferences.getString(_serverKey) ?? '',
      projectId: preferences.getString(_projectKey) ?? '',
      certificate: preferences.getString(_certificateKey) ?? '',
    );
  }

  /// The credential stored for [serverUrl], or an empty string. It is stored
  /// together with its server, so that a build that names another server
  /// never sends it there.
  Future<String> loadCredential(String serverUrl) async {
    if (!keepsCredential) {
      return '';
    }
    final stored = await _secure.read(key: _credentialKey);
    if (stored == null) {
      return '';
    }
    final record = jsonDecode(stored) as Map;
    return record['server'] == serverUrl ? record['credential'] as String : '';
  }

  Future<void> save(ConnectionValues values) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_serverKey, values.serverUrl);
    await preferences.setString(_projectKey, values.projectId);
    if (values.certificate.isEmpty) {
      await preferences.remove(_certificateKey);
    } else {
      await preferences.setString(_certificateKey, values.certificate);
    }
    if (keepsCredential) {
      await _secure.write(
        key: _credentialKey,
        value: jsonEncode({
          'server': values.serverUrl,
          'credential': values.credential,
        }),
      );
    }
  }

  /// Delete the stored credential; the address and the project stay. With
  /// [only], a stored credential that is another one is kept.
  Future<void> forgetCredential({ConnectionValues? only}) async {
    if (only == null ||
        loadLauncherConnection()?.credential == only.credential) {
      deleteConnectionFile();
    }
    if (keepsCredential &&
        (only == null ||
            await loadCredential(only.serverUrl) == only.credential)) {
      await _secure.delete(key: _credentialKey);
    }
  }
}
