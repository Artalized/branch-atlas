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

import 'package:branch_atlas/data/artalized/discovery.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/live_backend_config.dart';
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pointing the client at a workspace serving the installed Branch-Ops pack is
/// deployment configuration: an endpoint, a credential and a `project_id`. These
/// pin that the seam exists and validates, so a live cutover never needs a
/// source edit (AC-005).
void main() {
  group('LiveBackendConfig', () {
    test('carries the endpoint, credential and project_id it is given', () {
      final config = LiveBackendConfig.parse(
        url: 'wss://artalized.example/ws',
        credential: 'addon_token',
        projectId: 'acme-web-platform',
      );
      expect(config.endpoint, Uri.parse('wss://artalized.example/ws'));
      expect(config.credential, 'addon_token');
      expect(config.projectId, 'acme-web-platform');
    });

    test('derives discovery from the same endpoint', () {
      final config = LiveBackendConfig.parse(
        url: 'wss://artalized.example/ws',
        credential: 'addon_token',
        projectId: 'acme-web-platform',
      );
      expect(
        discoveryUriFor(config.endpoint),
        Uri.parse('https://artalized.example/api'),
      );
    });

    test('refuses a partially configured deployment', () {
      expect(
        () => LiveBackendConfig.parse(
          url: 'wss://artalized.example/ws',
          credential: 'addon_token',
          projectId: '',
        ),
        throwsA(isA<ArtalizedTransportException>()),
      );
    });

    test('refuses an endpoint that is not an absolute address', () {
      expect(
        () => LiveBackendConfig.parse(
          url: '/ws',
          credential: 'addon_token',
          projectId: 'acme-web-platform',
        ),
        throwsA(isA<ArtalizedTransportException>()),
      );
    });

    test('refuses a remote plaintext ws:// endpoint', () {
      expect(
        () => LiveBackendConfig.parse(
          url: 'ws://artalized.example/ws',
          credential: 'addon_token',
          projectId: 'acme-web-platform',
        ),
        throwsA(isA<ArtalizedTransportException>()),
      );
    });

    test('accepts a plaintext ws:// endpoint on loopback', () {
      for (final url in const [
        'ws://127.0.0.1:34991/ws',
        'ws://localhost:34991/ws',
        'ws://[::1]:34991/ws',
      ]) {
        final config = LiveBackendConfig.parse(
          url: url,
          credential: 'addon_token',
          projectId: 'acme-web-platform',
        );
        expect(config.endpoint, Uri.parse(url), reason: url);
      }
    });

    test('derives plain-HTTP discovery from a loopback ws:// endpoint', () {
      final config = LiveBackendConfig.parse(
        url: 'ws://127.0.0.1:34991/ws',
        credential: 'addon_token',
        projectId: 'acme-web-platform',
      );
      expect(
        discoveryUriFor(config.endpoint),
        Uri.parse('http://127.0.0.1:34991/api'),
      );
    });

    test('refuses an endpoint that is not a WebSocket scheme at all', () {
      expect(
        () => LiveBackendConfig.parse(
          url: 'https://artalized.example/ws',
          credential: 'addon_token',
          projectId: 'acme-web-platform',
        ),
        throwsA(isA<ArtalizedTransportException>()),
      );
    });

    test('is absent when the build configured no live backend', () {
      // The hermetic suite compiles without the live dart-defines, so the
      // default build stays fake-backed.
      expect(LiveBackendConfig.fromEnvironment(), isNull);
    });
  });

  test('the live backend refuses to start without its configuration', () {
    expect(
      () => selectBackend(GitBackend.live),
      throwsA(isA<ArtalizedTransportException>()),
    );
  });
}
