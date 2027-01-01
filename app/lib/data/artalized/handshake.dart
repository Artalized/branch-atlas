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

import 'discovery.dart';
import 'protocol.dart';
import 'transport.dart';

/// The published connect sequence, extracted into the transport layer so both
/// adapters delegate to one component instead of duplicating the plumbing:
///
/// 1. [verifyServerCompatibility] — pre-authentication discovery (`GET /api`)
///    applies the major-match rule. On a mismatch the client fails closed with
///    [ArtalizedVersionException] before any WebSocket is opened and before
///    the credential is ever presented.
/// 2. [authenticate] — the `auth` verb carrying `addon_token` on the open
///    transport. `auth_ok` is the connected state; `auth_error` is the
///    terminal unauthorized outcome ([ArtalizedAuthException], never retried
///    with the same credential).
///
/// The credential is a pure identity carrier: it is forwarded verbatim and
/// nothing is parsed out of or derived from it. Per-request denials arrive as
/// `error` / `not_authorized` at the verb layer, not here.
class AddonHandshake {
  AddonHandshake({required this.discovery, required this.credential});

  /// Pre-authentication discovery seam for this endpoint.
  final ArtalizedDiscovery discovery;

  /// Opaque registration-issued add-on credential. Never inspected here.
  final String credential;

  Completer<void>? _completer;

  /// Read the discovery document and apply the major-match rule. Throws
  /// [ArtalizedVersionException] on a mismatch (fail closed, pre-auth) and
  /// propagates [ArtalizedTransportException] when discovery is unreachable.
  Future<void> verifyServerCompatibility() async {
    final document = await discovery.fetch();
    if (document.publicApiMajor != kArtalizedApiMajor) {
      throw ArtalizedVersionException(
        'server advertises ${document.publicApiVersion} '
        '(major ${document.publicApiMajor}); client accepts major '
        '$kArtalizedApiMajor',
      );
    }
  }

  /// Send `auth` with the credential on [transport]; the returned future
  /// completes on `auth_ok` and rejects with [ArtalizedAuthException] on
  /// `auth_error` (routed in via [handleMessage]).
  Future<void> authenticate(ArtalizedTransport transport) {
    final completer = Completer<void>();
    _completer = completer;
    transport.send(Envelopes.auth(credential));
    return completer.future.timeout(
      kConnectTimeout,
      onTimeout: () => throw const ArtalizedTransportException(
          'the server did not answer the handshake'),
    );
  }

  /// Route a handshake reply. Returns true when [message] was consumed (an
  /// `auth_ok` / `auth_error` answering an in-flight [authenticate]).
  bool handleMessage(Map<String, dynamic> message) {
    final completer = _completer;
    if (completer == null) {
      return false;
    }
    switch (message['type']) {
      case Verbs.authOk:
        _completer = null;
        if (!completer.isCompleted) {
          completer.complete();
        }
        return true;
      case Verbs.authError:
        _completer = null;
        final code = message['code'] as String?;
        // The published envelope pins `type` and `code`; the human-readable
        // detail rides under `error` on the server and under `message` in the
        // fake's older frames, so both are accepted before falling back to the
        // code itself.
        final detail = message['error'] as String? ??
            message['message'] as String? ??
            code ??
            'credential refused';
        if (!completer.isCompleted) {
          completer.completeError(ArtalizedAuthException(detail, code: code));
        }
        return true;
      default:
        return false;
    }
  }

  /// Fail an in-flight [authenticate] (e.g. the transport dropped before the
  /// handshake reply arrived). Returns whether there was an in-flight
  /// handshake to fail, so a caller can tell an error that was delivered to a
  /// waiting caller from one that had nowhere to go.
  bool fail(Object error) {
    final completer = _completer;
    _completer = null;
    if (completer == null || completer.isCompleted) {
      return false;
    }
    completer.completeError(error);
    return true;
  }
}
