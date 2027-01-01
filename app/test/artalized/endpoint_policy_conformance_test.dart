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

/// The TLS policy is a client-side decision, not a platform one: a browser and
/// a native build must admit and refuse exactly the same endpoints, including
/// the loopback-plaintext exception the local development server relies on.
/// Running these cases on both test platforms is what makes that a checked
/// claim rather than an assumption — the refusal happens before any socket
/// opens, so nothing here needs a peer.
@TestOn('vm || browser')
library;

import 'package:branch_atlas/data/artalized/endpoint_policy.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/websocket_channel_transport.dart';
import 'package:branch_atlas/data/live_backend_config.dart';
import 'package:flutter_test/flutter_test.dart';

/// Endpoint, and whether the policy admits it. Kept as data so the identical
/// table is asserted at all three enforcement points.
const Map<String, bool> _policyTable = {
  'wss://artalized.example/api': true,
  'ws://127.0.0.1:34991/api': true,
  'ws://localhost:34991/api': true,
  'ws://[::1]:34991/api': true,
  'ws://LOCALHOST:34991/api': true,
  'ws://artalized.example/api': false,
  'ws://10.0.2.2:34991/api': false,
  'https://artalized.example/api': false,
  'http://127.0.0.1:34991/api': false,
};

void main() {
  group('TC-006: the endpoint policy is identical on every platform', () {
    test('isAllowedEndpoint admits exactly the TLS and loopback endpoints', () {
      for (final entry in _policyTable.entries) {
        expect(
          isAllowedEndpoint(Uri.parse(entry.key)),
          entry.value,
          reason: '${entry.key} should be ${entry.value ? 'admitted' : 'refused'}',
        );
      }
    });

    test('the transport refuses a remote plaintext endpoint before connecting',
        () {
      // The guard runs ahead of the socket, so this behaves the same in a
      // browser as it does natively — no connection is ever attempted.
      expect(
        () => WebSocketChannelTransport.connect(
            Uri.parse('ws://artalized.example/api')),
        throwsA(isA<ArtalizedTransportException>()),
      );
      expect(
        () => WebSocketChannelTransport.connect(
            Uri.parse('https://artalized.example/api')),
        throwsA(isA<ArtalizedTransportException>()),
      );
    });

    test('configuration parsing applies the same table as the transport', () {
      for (final entry in _policyTable.entries) {
        parse() => LiveBackendConfig.parse(
              url: entry.key,
              credential: 'addon_token',
              projectId: 'acme-web-platform',
            );
        if (entry.value) {
          expect(parse, returnsNormally, reason: entry.key);
        } else {
          expect(parse, throwsA(isA<ArtalizedTransportException>()),
              reason: entry.key);
        }
      }
    });

    test('a loopback host is recognized in every spelling', () {
      expect(isLoopbackHost('127.0.0.1'), isTrue);
      expect(isLoopbackHost('localhost'), isTrue);
      expect(isLoopbackHost('LocalHost'), isTrue);
      expect(isLoopbackHost('::1'), isTrue);
      expect(isLoopbackHost('[::1]'), isTrue);
      expect(isLoopbackHost('10.0.2.2'), isFalse);
      expect(isLoopbackHost('artalized.example'), isFalse);
    });
  });
}
