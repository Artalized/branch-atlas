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

import 'package:web_socket_channel/web_socket_channel.dart';

import 'endpoint_policy.dart';
import 'pinned_client.dart'
    if (dart.library.io) 'pinned_client_native.dart';
import 'transport.dart';

/// The real, package-backed [ArtalizedTransport]. This is the ONLY file aware
/// that `web_socket_channel` exists, so cutover from [FakeArtalizedSocket] to a
/// live server is confined here (Design Decision D1). It owns exactly one
/// concern: JSON framing over the channel — decoded envelope maps out, encoded
/// JSON strings in.
class WebSocketChannelTransport implements ArtalizedTransport {
  WebSocketChannelTransport(this._channel);

  /// Open a live connection. Transport is TLS for every remote host; only a
  /// loopback endpoint may be plaintext `ws://` (see [checkEndpointAllowed]).
  /// The same rule is enforced in `LiveBackendConfig.parse` so a
  /// misconfiguration is a startup error; this guard is defence in depth for
  /// any endpoint reaching the transport by another route.
  ///
  /// A server with a certificate of its own needs the fingerprint of it in
  /// [certificate]; see [connectPinned].
  factory WebSocketChannelTransport.connect(Uri url, {String certificate = ''}) {
    checkEndpointAllowed(url, source: 'transport');
    final channel = certificate.isEmpty
        ? WebSocketChannel.connect(url)
        : connectPinned(url, certificate);
    // A failed connection is reported here and on the stream, and also closes
    // the stream, which is what the bindings act on. Left alone, both reports
    // are unhandled errors.
    channel.ready.ignore();
    return WebSocketChannelTransport(channel);
  }

  final WebSocketChannel _channel;

  @override
  Stream<Map<String, dynamic>> get messages => _channel.stream
          .handleError((_) {}, test: (error) => error is WebSocketChannelException)
          .map((raw) {
        final decoded = jsonDecode(raw as String);
        return (decoded as Map).cast<String, dynamic>();
      });

  @override
  void send(Map<String, dynamic> message) {
    _channel.sink.add(jsonEncode(message));
  }

  @override
  Future<void> close() => _channel.sink.close();
}
