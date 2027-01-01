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

/// The native-only half of the conformance harness: a real WebSocket server on
/// loopback whose per-connection brain is the same [FakeArtalizedSocket] the
/// offline peer uses.
///
/// Isolating it in its own `dart:io` library is what lets the shared
/// expectations stay importable from the web test platform — a browser cannot
/// bind an `HttpServer`, but it also does not need to, because the expectations
/// this peer satisfies are the same ones the offline peer already runs there.
library;

import 'dart:convert';
import 'dart:io';

import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:branch_atlas/data/artalized/websocket_channel_transport.dart';

import 'transport_conformance.dart';

/// A [ConformancePeer] that puts a real socket between the client and the fake
/// server: [WebSocketChannelTransport] on the client side, JSON over a genuine
/// WebSocket on the wire, and a fake connection on the server side. Every
/// difference from the offline peer is therefore the transport's alone.
class LoopbackArtalizedPeer implements ConformancePeer {
  LoopbackArtalizedPeer._(this.server, this._httpServer, this.endpoint);

  /// Bind a loopback server in front of [server] and return a peer that opens
  /// real transports against it.
  static Future<LoopbackArtalizedPeer> bind(FakeArtalizedSocket server) async {
    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final endpoint = Uri.parse('ws://127.0.0.1:${httpServer.port}/api');
    final peer = LoopbackArtalizedPeer._(server, httpServer, endpoint);
    httpServer.transform(WebSocketTransformer()).listen(peer._serve);
    return peer;
  }

  @override
  final FakeArtalizedSocket server;

  final HttpServer _httpServer;

  /// The plaintext loopback endpoint the transport connects to — the same shape
  /// the local development server (`tool/verify-real-server.sh`) exposes.
  final Uri endpoint;

  /// Bridge one accepted socket to a fresh fake connection. Each direction is
  /// pure framing: encode on the way out, decode on the way in.
  void _serve(WebSocket socket) {
    final connection = server.connect();
    final subscription = connection.messages.listen(
      (envelope) {
        if (socket.readyState == WebSocket.open) {
          socket.add(jsonEncode(envelope));
        }
      },
      // A server-side drop must reach the client as a closed socket, otherwise
      // the reconnect path could never be exercised through a real transport.
      onDone: () => socket.close(),
    );
    socket.listen(
      (raw) => connection
          .send((jsonDecode(raw as String) as Map).cast<String, dynamic>()),
      onDone: () {
        subscription.cancel();
        connection.close();
      },
      onError: (Object _) {
        subscription.cancel();
        connection.close();
      },
    );
  }

  @override
  ArtalizedTransport openTransport() =>
      WebSocketChannelTransport.connect(endpoint);

  @override
  Future<void> dispose() => _httpServer.close(force: true);
}
