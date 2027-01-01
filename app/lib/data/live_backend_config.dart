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

import 'artalized/endpoint_policy.dart';
import 'artalized/protocol.dart';

/// Where the live backend connects and whose workspace it reads.
///
/// The three values are deployment configuration, not code: a capability is
/// addressed by the `project_id` / `pack` / `capability` triple, so pointing the
/// client at a different workspace's installed Branch-Ops pack is a matter of
/// naming that workspace's endpoint, credential and `project_id`. They arrive as
/// `--dart-define` inputs so no source edit is involved.
class LiveBackendConfig {
  const LiveBackendConfig({
    required this.endpoint,
    required this.credential,
    required this.projectId,
    this.certificate = '',
  });

  /// The Artalized public-API WebSocket endpoint. Discovery (`GET /api`) is
  /// derived from it, so it is the only address the deployment supplies.
  final Uri endpoint;

  /// Opaque add-on credential presented once at connect. A packaged
  /// build has none, so the user enters it on the connect screen.
  final String credential;

  /// The workspace every capability request is addressed to.
  final String projectId;

  /// SHA-256 fingerprint of the server's own certificate, or empty for one that
  /// the system trusts.
  final String certificate;

  /// The configuration compiled into this build, or null when the live backend
  /// was not configured.
  static LiveBackendConfig? fromEnvironment() {
    const url = String.fromEnvironment('ATLAS_SERVER_URL');
    const credential = String.fromEnvironment('ATLAS_CREDENTIAL');
    const projectId = String.fromEnvironment('ATLAS_PROJECT_ID');
    if (url.isEmpty && credential.isEmpty && projectId.isEmpty) {
      return null;
    }
    return LiveBackendConfig.parse(
      url: url,
      credential: credential,
      projectId: projectId,
    );
  }

  /// Validate and build a configuration from its three raw string inputs.
  ///
  /// A partially configured deployment fails here, at startup, rather than
  /// producing a client that opens a connection it cannot address. The endpoint
  /// scheme is decided here too — `wss://` for every remote host, plaintext
  /// `ws://` only against loopback — so an insecure endpoint is a startup
  /// configuration error rather than a late connect-time exception.
  factory LiveBackendConfig.parse({
    required String url,
    required String credential,
    required String projectId,
    String certificate = '',
  }) {
    if (url.isEmpty || projectId.isEmpty) {
      throw ArtalizedTransportException(
        'the live backend needs ATLAS_SERVER_URL and ATLAS_PROJECT_ID; one or '
        'both were empty',
      );
    }
    final endpoint = Uri.tryParse(url);
    if (endpoint == null || !endpoint.hasAuthority) {
      throw ArtalizedTransportException(
        'ATLAS_SERVER_URL "$url" is not an absolute WebSocket endpoint',
      );
    }
    checkEndpointAllowed(endpoint, source: 'ATLAS_SERVER_URL');
    return LiveBackendConfig(
      endpoint: endpoint,
      credential: credential,
      projectId: projectId,
      certificate: certificate,
    );
  }
}
