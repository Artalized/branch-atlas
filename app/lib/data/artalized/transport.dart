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

import 'protocol.dart';

/// The narrow, in-project seam every Artalized WebSocket peer sits behind (D1).
///
/// A transport represents a single live connection to the Artalized public API:
/// a stream of decoded envelopes, a send, and a close. Envelopes are already
/// decoded JSON objects (`Map<String, dynamic>`) so the fake can work with maps
/// directly and JSON encode/decode is confined to the real, package-backed
/// implementation. `FakeArtalizedSocket` implements this directly over a plain
/// `StreamController`; the real socket wraps `web_socket_channel` and is the
/// only file that imports the package, so a future cutover is one file.
abstract class ArtalizedTransport {
  /// Decoded envelopes arriving from the peer. Completes (`onDone`) when the
  /// connection drops — the signal [WebSocketGitProvider] treats as a transport
  /// loss and recovers from by reconnecting via an [ArtalizedTransportFactory].
  Stream<Map<String, dynamic>> get messages;

  /// Send a decoded envelope to the peer.
  void send(Map<String, dynamic> message);

  /// Close the connection. A close initiated here is not treated as a drop.
  Future<void> close();
}

/// Opens a fresh [ArtalizedTransport] per call. Reconnect is modeled as opening
/// a new transport, so the read binding never reuses a dropped connection.
typedef ArtalizedTransportFactory = ArtalizedTransport Function();

/// A dropped connection that did not come back within the retry budget. Nothing
/// retries after it, so the owner of the connection has to act.
class ReconnectAbandonedException extends ArtalizedTransportException {
  const ReconnectAbandonedException(super.message);
}

/// Read-model delta observation used by the write binding's settle-on-delta
/// fallback. Because the `runs.subscribe` and `pack.subscribe` streams are
/// independent, the executor cannot assume a `succeeded` run event coincides
/// with the truth-moving branch delta. This seam lets the executor hold the
/// optimistic overlay until the correlated delta has actually landed in the
/// read model, and force a fresh baseline snapshot as the bounded-timeout
/// re-baseline so a missing delta cannot strand the overlay. The WebSocket read
/// provider implements it; settle-on-success does not need it.
abstract class BranchDeltaObserver {
  /// Register a listener notified with the set of branch ids each authoritative
  /// `pack.subscribe` delta (or snapshot) changed. The returned callback
  /// unsubscribes.
  void Function() onBranchDelta(void Function(Set<String> branchIds) listener);

  /// Re-baseline the read model via a fresh `pack.query` snapshot.
  Future<void> resnapshot();
}
