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

/// The native half of the shared conformance suite: the same expectations the
/// offline peer satisfies, run against the real [WebSocketChannelTransport]
/// over a genuine loopback WebSocket. It is VM-only because its peer binds an
/// in-process `HttpServer`; the expectations it runs are not, which is why they
/// live in `transport_conformance.dart` and also run under the web platform.
///
/// This file replaces the former native-only `test/websocket_channel_transport_test.dart`.
/// The endpoint-policy cases from that file moved to
/// `endpoint_policy_conformance_test.dart` so they run on both platforms; the
/// framing and loopback-connect cases are folded into the shared suite below,
/// plus the one assertion only a native peer can make: what is actually on the
/// wire.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/websocket_channel_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'loopback_artalized_peer.dart';
import 'transport_conformance.dart';

void main() {
  runTransportConformance(
    label: 'WebSocketChannelTransport over loopback',
    openPeer: LoopbackArtalizedPeer.bind,
  );

  group('native-only: the bytes on the wire', () {
    test('an envelope is framed as a single JSON text message', () async {
      // The fake peer exchanges maps, so only a real socket can show that the
      // transport puts one JSON string on the wire per envelope.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final raw = <String>[];
      server.transform(WebSocketTransformer()).listen((socket) {
        socket.listen((data) => raw.add(data as String));
      });

      final transport = WebSocketChannelTransport.connect(
        Uri.parse('ws://127.0.0.1:${server.port}/api'),
      );
      addTearDown(transport.close);
      transport.send(Envelopes.packQuery('proj-1', PackCapability.graph));

      await waitUntil(
        () => raw.isNotEmpty,
        reason: 'the envelope to arrive on the wire',
      );

      expect(raw, hasLength(1));
      final decoded = jsonDecode(raw.single) as Map<String, dynamic>;
      expect(decoded['type'], Verbs.packQuery);
      expect(decoded['project_id'], 'proj-1');
      expect(decoded['pack'], kBranchOpsPack);
      expect(decoded['capability'], PackCapability.graph);
      expect(decoded['api_version'], kPackCapabilityApiVersion);
    });

    test('a JSON text message is decoded back into an envelope map', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.transform(WebSocketTransformer()).listen((socket) {
        socket.listen((data) => socket.add(data));
      });

      final transport = WebSocketChannelTransport.connect(
        Uri.parse('ws://127.0.0.1:${server.port}/api'),
      );
      addTearDown(transport.close);

      final received = <Map<String, dynamic>>[];
      final subscription = transport.messages.listen(received.add);
      addTearDown(subscription.cancel);

      transport.send(Envelopes.packQuery('proj-1', PackCapability.commits));
      await waitUntil(
        () => received.isNotEmpty,
        reason: 'the echoed envelope to be decoded',
      );

      expect(received.single['type'], Verbs.packQuery);
      expect(received.single['capability'], PackCapability.commits);
    });
  });
}
