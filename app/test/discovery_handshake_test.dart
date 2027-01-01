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

import 'package:branch_atlas/data/artalized/discovery.dart';
import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('TC-001: pre-authentication discovery gates the connection', () {
    test('the discovery URL derives from the configured WebSocket endpoint',
        () {
      // wss -> https, same host and port, path /api.
      expect(
        discoveryUriFor(Uri.parse('wss://artalized.example:8443/ws')),
        Uri.parse('https://artalized.example:8443/api'),
      );
      // Default port stays default.
      expect(
        discoveryUriFor(Uri.parse('wss://artalized.example/ws')),
        Uri.parse('https://artalized.example/api'),
      );
      // Loopback development endpoint: ws -> http.
      expect(
        discoveryUriFor(Uri.parse('ws://127.0.0.1:8765')),
        Uri.parse('http://127.0.0.1:8765/api'),
      );
    });

    test('HttpArtalizedDiscovery parses the published discovery document',
        () async {
      late Uri requested;
      final discovery = HttpArtalizedDiscovery(
        Uri.parse('wss://artalized.example:8443/ws'),
        clientFactory: () => MockClient((request) async {
          requested = request.url;
          return http.Response(
            jsonEncode({
              'service': 'artalized',
              'public_api_version': '1.0.0-alpha',
              'public_api_major': 1,
              'authentication': {
                'connection': 'google-oauth',
                'addon': 'registration-token',
              },
            }),
            200,
          );
        }),
      );

      final document = await discovery.fetch();
      expect(requested, Uri.parse('https://artalized.example:8443/api'));
      expect(document.publicApiVersion, '1.0.0-alpha');
      expect(document.publicApiMajor, 1);
      expect(document.connectionAuthentication, 'google-oauth');
      expect(document.addonAuthentication, 'registration-token');
    });

    test('an unreachable or malformed discovery surfaces as transport, not '
        'version', () async {
      final failing = HttpArtalizedDiscovery(
        Uri.parse('wss://artalized.example/ws'),
        clientFactory: () =>
            MockClient((request) async => http.Response('gone', 503)),
      );
      await expectLater(
        failing.fetch(),
        throwsA(isA<ArtalizedTransportException>()),
      );

      final malformed = HttpArtalizedDiscovery(
        Uri.parse('wss://artalized.example/ws'),
        clientFactory: () =>
            MockClient((request) async => http.Response('not json', 200)),
      );
      await expectLater(
        malformed.fetch(),
        throwsA(isA<ArtalizedTransportException>()),
      );

      // Valid JSON of the wrong shape: a non-object body.
      final wrongShape = HttpArtalizedDiscovery(
        Uri.parse('wss://artalized.example/ws'),
        clientFactory: () =>
            MockClient((request) async => http.Response('[]', 200)),
      );
      await expectLater(
        wrongShape.fetch(),
        throwsA(isA<ArtalizedTransportException>()),
      );

      // Valid JSON object with a wrong-typed field.
      final wrongType = HttpArtalizedDiscovery(
        Uri.parse('wss://artalized.example/ws'),
        clientFactory: () => MockClient(
          (request) async => http.Response(
            '{"public_api_version": "1.9.3", "public_api_major": "one"}',
            200,
          ),
        ),
      );
      await expectLater(
        wrongType.fetch(),
        throwsA(isA<ArtalizedTransportException>()),
      );
    });

    test(
        'a matching major admits the connection; a mismatch fails closed '
        'without ever authenticating', () async {
      final matching = FakeArtalizedSocket.demo(advertisedApiVersion: '1.9.3');
      final admitted = WebSocketGitProvider(
        transportFactory: matching.connect,
        discovery: matching.discovery,
        credential: 'addon_discovery_test',
        projectId: matching.projectId,
      );
      await admitted.start();
      expect(admitted.getGraph().branches, isNotEmpty);
      await admitted.close();

      // Mismatch: the fail-closed path never opens a WebSocket, so the fake
      // transport observes zero sent envelopes — the credential is never
      // presented and no auth envelope exists to observe.
      final mismatched = FakeArtalizedSocket.demo(advertisedApiVersion: '2.0.0');
      final sent = <Map<String, dynamic>>[];
      final refused = WebSocketGitProvider(
        transportFactory: () {
          final transport = mismatched.connect();
          return _RecordingTransport(transport, sent);
        },
        discovery: mismatched.discovery,
        credential: 'addon_discovery_test',
        projectId: mismatched.projectId,
      );
      await expectLater(
        refused.start(),
        throwsA(isA<ArtalizedVersionException>()),
      );
      expect(sent, isEmpty);
    });
  });

  group('TC-002: the published handshake envelope', () {
    test('auth carries exactly the type and the verbatim addon_token', () {
      // The credential is a pure identity carrier: forwarded unchanged, with
      // no version band, capability, verb, or workspace scope riding along.
      expect(
        Envelopes.auth('addon_cred_verbatim'),
        {'type': 'auth', 'addon_token': 'addon_cred_verbatim'},
      );
    });

    test('the transport sends the published auth envelope at connect',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      final provider = WebSocketGitProvider(
        transportFactory: () => _RecordingTransport(socket.connect(), sent),
        discovery: socket.discovery,
        credential: 'addon_cred_verbatim',
        projectId: socket.projectId,
      );
      await provider.start();

      expect(
        sent.first,
        {'type': Verbs.auth, 'addon_token': 'addon_cred_verbatim'},
      );
      await provider.close();
    });
  });

  group('TC-003: per-request denials at the verb layer', () {
    test('a grant-less pack.query is denied per-request with the refused '
        'taxonomy', () async {
      final socket = FakeArtalizedSocket.demo()..denyPackQueries = true;
      final provider = WebSocketGitProvider(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_grantless_test',
        projectId: socket.projectId,
      );

      // The connection itself is admitted (auth_ok); only the verb is denied,
      // live against the grant store, and maps to the refused taxonomy.
      await expectLater(
        provider.start(),
        throwsA(isA<ArtalizedRefusedException>()
            .having((e) => e.code, 'code', 'capability_not_granted')),
      );
      await provider.close();
    });
  });
}

class _RecordingTransport implements ArtalizedTransport {
  _RecordingTransport(this._inner, this.sent);

  final ArtalizedTransport _inner;
  final List<Map<String, dynamic>> sent;

  @override
  Stream<Map<String, dynamic>> get messages => _inner.messages;

  @override
  void send(Map<String, dynamic> message) {
    sent.add(message);
    _inner.send(message);
  }

  @override
  Future<void> close() => _inner.close();
}
