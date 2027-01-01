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

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'protocol.dart';

/// How long a server may take to answer discovery, and then the handshake. The
/// platform's own limit is minutes for an address that swallows packets.
const Duration kConnectTimeout = Duration(seconds: 15);

/// The pre-authentication discovery document a server serves at `GET /api`.
///
/// Its shape is frozen across majors by the published contract: fields are
/// never removed or renamed, only their values change, so an incompatible
/// client can always learn why it is incompatible without authenticating.
class ArtalizedDiscoveryDocument {
  const ArtalizedDiscoveryDocument({
    required this.publicApiVersion,
    required this.publicApiMajor,
    this.connectionAuthentication,
    this.addonAuthentication,
  });

  /// The advertised contract version (`public_api_version`).
  final String publicApiVersion;

  /// The advertised compatibility boundary (`public_api_major`). A client
  /// whose pinned major differs fails closed here, without ever opening the
  /// WebSocket or presenting a credential.
  final int publicApiMajor;

  /// How the server establishes a caller's identity (`authentication.connection`):
  /// `google-oauth`, `dev-identities` (local development fixture), or `none`.
  final String? connectionAuthentication;

  /// How a registered add-on authenticates (`authentication.addon`); the
  /// published contract always advertises `registration-token`.
  final String? addonAuthentication;

  factory ArtalizedDiscoveryDocument.fromJson(Map<String, dynamic> json) {
    final authentication =
        (json['authentication'] as Map?)?.cast<String, dynamic>();
    return ArtalizedDiscoveryDocument(
      publicApiVersion: json['public_api_version'] as String? ?? '',
      publicApiMajor: json['public_api_major'] as int? ?? -1,
      connectionAuthentication: authentication?['connection'] as String?,
      addonAuthentication: authentication?['addon'] as String?,
    );
  }
}

/// The pre-authentication discovery seam. Mirrors the `ArtalizedTransport` /
/// `FakeArtalizedSocket` pattern: the real implementation speaks plain HTTP,
/// the in-process fake serves the document directly, and the default test
/// suite stays hermetic and network-free.
abstract class ArtalizedDiscovery {
  /// Read the server's discovery document (`GET /api`). Failures to reach or
  /// parse the document surface as [ArtalizedTransportException] — they say
  /// nothing about compatibility.
  Future<ArtalizedDiscoveryDocument> fetch();
}

/// Derive the discovery URL from the configured WebSocket [endpoint]: same
/// host and port, `https` for a `wss` endpoint (`http` for the loopback `ws`
/// development case), path `/api`.
Uri discoveryUriFor(Uri endpoint) => Uri(
      scheme: endpoint.scheme == 'wss' ? 'https' : 'http',
      host: endpoint.host,
      port: endpoint.hasPort ? endpoint.port : null,
      path: '/api',
    );

/// The real, package-backed [ArtalizedDiscovery]: one plain `GET /api` over
/// `package:http` (web-safe, unlike `dart:io`). This is the only file aware
/// the HTTP package exists.
class HttpArtalizedDiscovery implements ArtalizedDiscovery {
  HttpArtalizedDiscovery(this.endpoint, {http.Client Function()? clientFactory})
      : _clientFactory = clientFactory ?? http.Client.new;

  /// The configured WebSocket endpoint the discovery URL derives from.
  final Uri endpoint;

  final http.Client Function() _clientFactory;

  @override
  Future<ArtalizedDiscoveryDocument> fetch() async {
    final uri = discoveryUriFor(endpoint);
    final client = _clientFactory();
    try {
      final response = await client.get(uri).timeout(kConnectTimeout);
      if (response.statusCode != 200) {
        throw ArtalizedTransportException(
          'discovery GET $uri answered HTTP ${response.statusCode}',
        );
      }
      final decoded = jsonDecode(response.body);
      return ArtalizedDiscoveryDocument.fromJson(
        (decoded as Map).cast<String, dynamic>(),
      );
    } on ArtalizedTransportException {
      rethrow;
    } on TimeoutException {
      throw ArtalizedTransportException('discovery GET $uri timed out');
    } on FormatException catch (error) {
      throw ArtalizedTransportException(
        'discovery GET $uri returned malformed JSON: ${error.message}',
      );
    } on TypeError {
      // Valid JSON of the wrong shape (non-object body, or fields carrying
      // wrong types) is as much a transport-level parse failure as non-JSON.
      throw ArtalizedTransportException(
        'discovery GET $uri returned a malformed discovery document',
      );
    } on http.ClientException catch (error) {
      throw ArtalizedTransportException(
        'discovery GET $uri failed: ${error.message}',
      );
    } on Exception {
      // A refused certificate arrives as a `dart:io` type, which this file
      // cannot name because it is compiled for the web too.
      throw ArtalizedTransportException('discovery GET $uri failed');
    } finally {
      client.close();
    }
  }
}
