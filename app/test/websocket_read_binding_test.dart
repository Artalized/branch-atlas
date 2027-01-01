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

import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:branch_atlas/ui/atlas_screen.dart';
import 'package:branch_atlas/ui/branch_node.dart';
import 'package:branch_atlas/ui/edge_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/load_commits.dart';

/// A transport decorator that records every envelope the provider sends, so a
/// test can assert the exact verb binding without changing behavior.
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

Future<WebSocketGitProvider> _startProvider(
  FakeArtalizedSocket socket, {
  List<Map<String, dynamic>>? sent,
}) async {
  final provider = WebSocketGitProvider(
    transportFactory: sent == null
        ? socket.connect
        : () => _RecordingTransport(socket.connect(), sent),
    discovery: socket.discovery,
    credential: 'addon_live_test',
    projectId: socket.projectId,
    reconnectBackoff: Duration.zero,
  );
  await provider.start();
  return provider;
}

void main() {
  group('TC-001: WebSocketGitProvider binds the GitProvider contract', () {
    test('resolves getGraph/getCommits/getConfig via pack.query verbs', () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      final provider = await _startProvider(socket, sent: sent);

      // Reads are served from the cached pack.query baseline.
      final graph = provider.getGraph();
      expect(graph.branches, isNotEmpty);
      final tLogin = graph.branches.firstWhere((b) => b.id == 't-login');
      expect(tLogin.name, 'task/login-form');
      // Topology arrives already normalized (server-derived).
      expect(tLogin.type, 'task');
      expect(tLogin.parentId, isNotNull);

      expect(await loadCommits(provider, 't-login'), isNotEmpty);
      expect(provider.getConfig().repoLabel, 'acme / web-platform');

      // The verb binding: one pack.query per declared query capability, each
      // addressed by project_id + pack + capability, plus one pack.subscribe
      // on the declared subscribe capability.
      Map<String, dynamic> queryFor(String capability) => sent.firstWhere(
            (m) =>
                m['type'] == Verbs.packQuery && m['capability'] == capability,
          );
      for (final capability in [
        PackCapability.graph,
        PackCapability.config,
        PackCapability.commits,
      ]) {
        final query = queryFor(capability);
        expect(query['project_id'], socket.projectId);
        expect(query['pack'], kBranchOpsPack);
        expect(query['api_version'], kPackCapabilityApiVersion);
      }
      // Parameters ride in `params`, not as top-level envelope fields.
      expect(
        (queryFor(PackCapability.commits)['params'] as Map)['branchId'],
        isNotNull,
      );
      final subscribe =
          sent.firstWhere((m) => m['type'] == Verbs.packSubscribe);
      expect(subscribe['capability'], PackCapability.graphLive);
      expect(subscribe['project_id'], socket.projectId);
      // A subscribe capability is parameterless by contract.
      expect(subscribe.containsKey('params'), isFalse);

      await provider.close();
    });

    test('subscribe emits an initial-baselined graph, then pushed updates',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);
      final before =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-oauth');

      final updates = <Graph>[];
      final unsubscribe = provider.subscribe(updates.add);

      socket.emitDelta('t-oauth', ahead: before.ahead + 7);
      await pumpEventQueue();

      expect(updates, isNotEmpty);
      final updated =
          updates.last.branches.firstWhere((b) => b.id == 't-oauth');
      expect(updated.ahead, before.ahead + 7);
      // The pushed frame carries the whole graph, so the rest is intact.
      expect(updates.last.branches.length,
          provider.getGraph().branches.length);

      unsubscribe();
      await provider.close();
    });
  });

  group('TC-002: published handshake — discovery gate, auth, reconnect', () {
    test('accepts a matching major (minor/patch differences within the band)',
        () async {
      final socket = FakeArtalizedSocket.demo(advertisedApiVersion: '1.4.2');
      final provider = await _startProvider(socket);
      expect(provider.getGraph().branches, isNotEmpty);
      await provider.close();
    });

    test(
        'fails closed at discovery on a major mismatch — no WebSocket opened, '
        'no auth ever sent', () async {
      final socket = FakeArtalizedSocket.demo(advertisedApiVersion: '2.0.0');
      var opens = 0;
      final provider = WebSocketGitProvider(
        transportFactory: () {
          opens++;
          return socket.connect();
        },
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
      );
      await expectLater(
        provider.start(),
        throwsA(isA<ArtalizedVersionException>()),
      );
      // The major-match rule is applied at discovery, pre-authentication:
      // the client never opened the WebSocket and never presented the
      // credential.
      expect(opens, 0);
    });

    test('surfaces a distinct auth error on auth_error (not retried)',
        () async {
      final socket =
          FakeArtalizedSocket.demo(authOutcome: AuthOutcome.invalidCredential);
      final provider = WebSocketGitProvider(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
      );
      await expectLater(
        provider.start(),
        throwsA(isA<ArtalizedAuthException>().having(
          (error) => error.code,
          'code',
          AuthErrorCode.invalidAddonCredential,
        )),
      );
    });

    test(
        'a no-auth server is the distinct addon_auth_unavailable outcome, not '
        'an invalid credential and not transport', () async {
      final socket =
          FakeArtalizedSocket.demo(authOutcome: AuthOutcome.authUnavailable);
      var opens = 0;
      final provider = WebSocketGitProvider(
        transportFactory: () {
          opens += 1;
          return socket.connect();
        },
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
      );
      await expectLater(
        provider.start(),
        throwsA(isA<ArtalizedAuthException>().having(
          (error) => error.code,
          'code',
          AuthErrorCode.addonAuthUnavailable,
        )),
      );
      // Terminal for the presented credential: the refusal is not retried, so
      // exactly one connection was ever opened.
      await pumpEventQueue();
      expect(opens, 1);
    });

    test('reconnects and re-baselines via a fresh snapshot on transport drop',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);
      final before =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-login').ahead;

      // Drop the connection, then move server truth while disconnected.
      socket.drop();
      socket.emitDelta('t-login', ahead: before + 50);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final after =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-login').ahead;
      expect(after, before + 50);

      await provider.close();
    });
  });

  group('TC-003: provider-selection seam switches backends', () {
    test('offline backend yields the in-memory mock', () async {
      final bundle = await selectBackend(GitBackend.offline);
      expect(bundle.provider, isA<MockGitProvider>());
      expect(bundle.provider.getGraph().branches, isNotEmpty);
      await bundle.dispose();
    });

    test('websocket backend yields the WebSocket provider, connected', () async {
      final bundle = await selectBackend(GitBackend.webSocket);
      expect(bundle.provider, isA<WebSocketGitProvider>());
      expect(bundle.provider, isNot(isA<LiveSimulator>()));
      expect(bundle.provider.getGraph().branches, isNotEmpty);
      expect(bundle.provider.getConfig().repoLabel, 'acme / web-platform');
      await bundle.dispose();
    });
  });

  group('TC-004: FakeArtalizedSocket speaks the published envelopes', () {
    test('discovery serves the advertised version pre-authentication',
        () async {
      final socket = FakeArtalizedSocket.demo(advertisedApiVersion: '2.0.0');
      final document = await socket.discovery.fetch();
      expect(document.publicApiVersion, '2.0.0');
      expect(document.publicApiMajor, 2);
      expect(document.addonAuthentication, 'registration-token');
    });

    test('auth is answered auth_ok with the addon principal', () async {
      final socket = FakeArtalizedSocket.demo();
      final conn = socket.connect();
      final events = <Map<String, dynamic>>[];
      conn.messages.listen(events.add);

      conn.send(Envelopes.auth('tok'));
      await pumpEventQueue();

      final ok = events.firstWhere((e) => e['type'] == Verbs.authOk);
      expect(ok['principal'], 'addon');
      // The published auth_ok carries no version — versioning lives in the
      // pre-authentication discovery document.
      expect(ok.containsKey('apiVersion'), isFalse);
      await conn.close();
    });

    test('invalid-credential knob rejects auth with the published code',
        () async {
      final socket =
          FakeArtalizedSocket.demo(authOutcome: AuthOutcome.invalidCredential);
      final conn = socket.connect();
      final events = <Map<String, dynamic>>[];
      conn.messages.listen(events.add);

      conn.send(Envelopes.auth('tok'));
      await pumpEventQueue();

      final err = events.firstWhere((e) => e['type'] == Verbs.authError);
      expect(err['code'], AuthErrorCode.invalidAddonCredential);
      await conn.close();
    });

    test('no-auth knob rejects auth with the published unavailable code',
        () async {
      final socket =
          FakeArtalizedSocket.demo(authOutcome: AuthOutcome.authUnavailable);
      final conn = socket.connect();
      final events = <Map<String, dynamic>>[];
      conn.messages.listen(events.add);

      conn.send(Envelopes.auth('tok'));
      await pumpEventQueue();

      final err = events.firstWhere((e) => e['type'] == Verbs.authError);
      expect(err['code'], AuthErrorCode.addonAuthUnavailable);
      await conn.close();
    });

    test('pack.subscribe acknowledges, then snapshots and updates identically',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final conn = socket.connect();
      final events = <Map<String, dynamic>>[];
      conn.messages.listen(events.add);

      conn.send(Envelopes.auth('tok'));
      conn.send(
        Envelopes.packSubscribe(socket.projectId, PackCapability.graphLive),
      );
      await pumpEventQueue();

      final ack = events.firstWhere((e) => e['type'] == Verbs.packSubscribed);
      expect(ack['project_id'], socket.projectId);
      expect(ack['pack'], kBranchOpsPack);
      expect(ack['capability'], PackCapability.graphLive);
      expect(ack['api_version'], kPackCapabilityApiVersion);

      final snapshot = events.firstWhere((e) => e['type'] == Verbs.packUpdate);
      expect((snapshot['result'] as Map)['branches'], isNotEmpty);

      socket.emitDelta('t-login', ahead: 42);
      await pumpEventQueue();

      final frames =
          events.where((e) => e['type'] == Verbs.packUpdate).toList();
      expect(frames, hasLength(2));
      // A snapshot and an update are the same frame: same addressing fields,
      // same full result shape. Only the payload moved.
      expect(frames.last.keys.toSet(), frames.first.keys.toSet());
      final branches = (frames.last['result'] as Map)['branches'] as List;
      final login = branches.firstWhere((b) => (b as Map)['id'] == 't-login');
      expect((login as Map)['ahead'], 42);
      await conn.close();
    });

    test('an unsubscribe is acknowledged and stops further pushed frames',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final conn = socket.connect();
      final events = <Map<String, dynamic>>[];
      conn.messages.listen(events.add);

      conn.send(Envelopes.auth('tok'));
      conn.send(
        Envelopes.packSubscribe(socket.projectId, PackCapability.graphLive),
      );
      await pumpEventQueue();
      conn.send(
        Envelopes.packUnsubscribe(socket.projectId, PackCapability.graphLive),
      );
      await pumpEventQueue();

      final ack = events.firstWhere((e) => e['type'] == Verbs.packUnsubscribed);
      expect(ack['capability'], PackCapability.graphLive);

      final framesBefore =
          events.where((e) => e['type'] == Verbs.packUpdate).length;
      socket.emitDelta('t-login', ahead: 99);
      await pumpEventQueue();
      expect(
        events.where((e) => e['type'] == Verbs.packUpdate).length,
        framesBefore,
      );
      await conn.close();
    });

    test('invoking a capability with the wrong verb is refused, not coerced',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final conn = socket.connect();
      final events = <Map<String, dynamic>>[];
      conn.messages.listen(events.add);

      conn.send(Envelopes.auth('tok'));
      // `branch-graph-live` is a subscribe capability; `branch-graph` is a
      // query one. Each is refused when invoked with the other's verb.
      conn.send(
        Envelopes.packQuery(socket.projectId, PackCapability.graphLive),
      );
      conn.send(
        Envelopes.packSubscribe(socket.projectId, PackCapability.graph),
      );
      await pumpEventQueue();

      final refusals = events
          .where((e) =>
              e['type'] == Verbs.error &&
              e['code'] == PackErrorCode.capabilityKindMismatch)
          .toList();
      expect(refusals, hasLength(2));
      expect(refusals.first['pack'], kBranchOpsPack);
      await conn.close();
    });

    test('an undeclared capability and an unknown workspace are refused',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final conn = socket.connect();
      final events = <Map<String, dynamic>>[];
      conn.messages.listen(events.add);

      conn.send(Envelopes.auth('tok'));
      conn.send(Envelopes.packQuery(socket.projectId, 'no-such-capability'));
      conn.send(Envelopes.packQuery('proj-unknown', PackCapability.graph));
      await pumpEventQueue();

      final codes = events
          .where((e) => e['type'] == Verbs.error)
          .map((e) => e['code'])
          .toList();
      expect(codes, contains(PackErrorCode.capabilityNotDeclared));
      expect(codes, contains(PackErrorCode.notFound));
      await conn.close();
    });
  });

  group('TC-007: connection lifecycle — rejection teardown and bounded retry',
      () {
    test('an auth_error rejection is not retried with the same credential',
        () async {
      final socket =
          FakeArtalizedSocket.demo(authOutcome: AuthOutcome.invalidCredential);
      var connects = 0;
      final provider = WebSocketGitProvider(
        transportFactory: () {
          connects++;
          return socket.connect();
        },
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
      );

      await expectLater(
        provider.start(),
        throwsA(isA<ArtalizedAuthException>()),
      );
      // The server closes the socket after rejecting; give any (buggy) reconnect
      // a chance to fire, then assert the credential was presented exactly once.
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(connects, 1);

      await provider.close();
    });

    test('a fail-closed discovery mismatch is not retried', () async {
      final socket = FakeArtalizedSocket.demo(advertisedApiVersion: '2.0.0');
      var connects = 0;
      final provider = WebSocketGitProvider(
        transportFactory: () {
          connects++;
          return socket.connect();
        },
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
      );

      await expectLater(
        provider.start(),
        throwsA(isA<ArtalizedVersionException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      // Fail closed at discovery: no WebSocket was ever opened, and the
      // rejection is never retried.
      expect(connects, 0);

      await provider.close();
    });

    test('a reconnect rejected mid-session surfaces an error and stops',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final errors = <Object>[];
      final provider = WebSocketGitProvider(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
        onConnectionError: errors.add,
      );
      await provider.start();

      // Server begins rejecting the credential, then the live connection drops.
      socket.authOutcome = AuthOutcome.invalidCredential;
      socket.drop();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // The reconnect handshake failure is observable (not a discarded async
      // error) and terminal — no unbounded silent retry loop.
      expect(errors.whereType<ArtalizedAuthException>(), isNotEmpty);
      expect(provider.lastError, isA<ArtalizedAuthException>());

      await provider.close();
    });

    test('unrecoverable reconnects stop after the retry budget is exhausted',
        () async {
      final socket = FakeArtalizedSocket.demo();
      var opens = 0;
      final errors = <Object>[];
      final provider = WebSocketGitProvider(
        transportFactory: () {
          opens++;
          return opens == 1 ? socket.connect() : _DeadTransport();
        },
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
        maxReconnectAttempts: 3,
        onConnectionError: errors.add,
      );
      await provider.start();

      // Every reconnect now gets a transport that drops before responding.
      socket.drop();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      // Exactly maxReconnectAttempts dead transports were opened (1 good + 3).
      expect(opens, 1 + 3);
      expect(errors.last, isA<ArtalizedTransportException>());
      expect(
        (errors.last as ArtalizedTransportException).message,
        contains('abandoned'),
      );

      await provider.close();
    });

    test('commits are requested per branch on demand, and again only after the '
        'graph changed', () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      final provider = await _startProvider(socket, sent: sent);
      List<Object?> requested() => [
            for (final message in sent)
              if (message['capability'] == PackCapability.commits)
                (message['params'] as Map)['branchId'],
          ];
      // The subscription's first snapshot counts as a new graph.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(requested(), isEmpty);

      await loadCommits(provider, 't-login');
      provider.getCommits('t-login');
      expect(requested(), ['t-login']);

      socket.emitDelta('t-login', ahead: 9);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(provider.getCommits('t-login'), isNotEmpty);
      expect(requested(), ['t-login', 't-login']);

      await provider.close();
    });

    test('commits load again after a reconnect',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);
      final branchIds = provider
          .getGraph()
          .branches
          .map((branch) => branch.id)
          .toList();
      expect(branchIds, isNotEmpty);

      socket.drop();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      for (final id in branchIds) {
        expect(await loadCommits(provider, id), isNotEmpty,
            reason: 'commits for $id');
      }

      await provider.close();
    });
  });

  group('TC-008: pack-capability failure paths stay observable', () {
    test('a refusal naming the subscribe capability surfaces as an error',
        () async {
      final socket = FakeArtalizedSocket.demo()..denySubscribe = true;
      final errors = <Object>[];
      final provider = WebSocketGitProvider(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
        onConnectionError: errors.add,
      );

      // The baseline queries still resolve, so start() succeeds; only the live
      // feed is refused. That refusal must not be swallowed.
      await provider.start();
      await pumpEventQueue();

      expect(errors.whereType<ArtalizedRefusedException>(), isNotEmpty);
      expect(
        (errors.whereType<ArtalizedRefusedException>().first).code,
        PackErrorCode.capabilityNotDeclared,
      );
      expect(provider.lastError, isA<ArtalizedRefusedException>());

      await provider.close();
    });

    test('a governance denial of pack.subscribe surfaces as an error',
        () async {
      // The denial names the 'read' grant rather than the live capability and
      // arrives after the baseline resolved, so no completer is pending to
      // carry it; it must still reach the observable error path.
      final socket = FakeArtalizedSocket.demo()..denySubscribeGrant = true;
      final errors = <Object>[];
      final provider = WebSocketGitProvider(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
        onConnectionError: errors.add,
      );

      await provider.start();
      await pumpEventQueue();

      final refusals = errors.whereType<ArtalizedRefusedException>();
      expect(refusals, isNotEmpty);
      expect(refusals.first.code, 'capability_not_granted');
      expect(provider.lastError, isA<ArtalizedRefusedException>());

      await provider.close();
    });

    test('a denial carrying no verb field still releases the live feed',
        () async {
      // The published denial frame names only the grant capability; it carries
      // nothing identifying the refused verb. The live feed must be released
      // from the client's own outstanding-subscribe state, so a stray pushed
      // frame is not accepted as authoritative and close() sends no
      // pack.unsubscribe for a subscription that was never established.
      final socket = FakeArtalizedSocket.demo()..denySubscribeGrant = true;
      final sent = <Map<String, dynamic>>[];
      final provider = WebSocketGitProvider(
        transportFactory: () => _RecordingTransport(socket.connect(), sent),
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
      );

      await provider.start();
      await pumpEventQueue();

      final denial = socket.lastDenial;
      expect(denial, isNotNull);
      expect(denial!.containsKey('verb'), isFalse);

      // Server truth moves and a frame for the live capability is pushed
      // anyway; a released subscription must ignore it.
      socket.removeBranch('t-oauth');
      socket.pushStrayGraphUpdate();
      await pumpEventQueue();

      expect(
        provider.getGraph().branches.any((branch) => branch.id == 't-oauth'),
        isTrue,
      );

      sent.clear();
      await provider.close();
      expect(
        sent.any((message) => message['type'] == Verbs.packUnsubscribe),
        isFalse,
      );
    });

    test('a denial concurrent with a query still reaches the error path',
        () async {
      // A query in flight when the denial lands must not absorb it: the loss of
      // the live feed is reported independently of whether a waiting caller
      // was also failed.
      final socket = FakeArtalizedSocket.demo()..denySubscribeGrant = true;
      final errors = <Object>[];
      final provider = WebSocketGitProvider(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
        onConnectionError: errors.add,
      );

      await provider.start();
      // Issued before the denial is delivered, so it is in flight when it
      // arrives and _failPending finds a caller to hand it to.
      final concurrent = provider.resnapshot();
      await expectLater(concurrent, throwsA(isA<ArtalizedRefusedException>()));
      await pumpEventQueue();

      final refusals = errors.whereType<ArtalizedRefusedException>();
      expect(refusals, isNotEmpty);
      expect(refusals.first.code, 'capability_not_granted');
      expect(provider.lastError, isA<ArtalizedRefusedException>());

      await provider.close();
    });

    test(
        'a denial after pack.subscribed releases the established live feed',
        () async {
      // Grants are evaluated live per request, so a `read` grant revoked after
      // the subscription is acknowledged surfaces as a per-request denial on
      // the already-open connection. `pack.query` and `pack.subscribe` sit
      // behind that same grant, so the denial costs the live feed even though
      // no subscribe is outstanding — attributing it only from the outstanding
      // window would leave the provider reporting itself subscribed while no
      // further pack.update can arrive.
      final socket = FakeArtalizedSocket.demo();
      final errors = <Object>[];
      final sent = <Map<String, dynamic>>[];
      final provider = WebSocketGitProvider(
        transportFactory: () => _RecordingTransport(socket.connect(), sent),
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
        onConnectionError: errors.add,
      );

      await provider.start();
      await pumpEventQueue();
      // The subscription is established: acknowledged, with nothing in flight.
      expect(errors, isEmpty);

      // The operator revokes the read grant behind both verbs.
      socket.denyPackQueries = true;
      final concurrent = provider.resnapshot();
      await expectLater(concurrent, throwsA(isA<ArtalizedRefusedException>()));
      await pumpEventQueue();

      // The refusal reaches the observable path even though the in-flight
      // query also received it.
      final refusals = errors.whereType<ArtalizedRefusedException>();
      expect(refusals, isNotEmpty);
      expect(refusals.first.code, 'capability_not_granted');
      expect(provider.lastError, isA<ArtalizedRefusedException>());

      // The released subscription no longer accepts a pushed frame as
      // authoritative, and close() sends no pack.unsubscribe for it.
      socket.removeBranch('t-oauth');
      socket.pushStrayGraphUpdate();
      await pumpEventQueue();
      expect(
        provider.getGraph().branches.any((branch) => branch.id == 't-oauth'),
        isTrue,
      );

      sent.clear();
      await provider.close();
      expect(
        sent.any((message) => message['type'] == Verbs.packUnsubscribe),
        isFalse,
      );
    });

    test('a removed branch is reported as a changed id', () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);
      expect(
        provider.getGraph().branches.any((branch) => branch.id == 't-oauth'),
        isTrue,
      );

      final deltas = <Set<String>>[];
      final unsubscribe = provider.onBranchDelta(deltas.add);

      // The pushed frame reports the deletion only by omitting the branch.
      socket.removeBranch('t-oauth');
      await pumpEventQueue();

      expect(deltas, isNotEmpty);
      expect(deltas.last, contains('t-oauth'));
      expect(
        provider.getGraph().branches.any((branch) => branch.id == 't-oauth'),
        isFalse,
      );

      unsubscribe();
      await provider.close();
    });

    test('a query result missing its result object fails start() promptly',
        () async {
      final socket = FakeArtalizedSocket.demo()
        ..malformedResultCapabilities.add(PackCapability.graph);
      final provider = WebSocketGitProvider(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_live_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
      );

      // Without the guard the completer is dropped un-completed and start()
      // never settles; it must reject instead of hanging.
      await expectLater(
        provider.start().timeout(const Duration(seconds: 2)),
        throwsA(isA<ArtalizedRefusedException>()),
      );

      await provider.close();
    });

    test('a malformed pushed frame is ignored rather than thrown', () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);
      final before = provider.getGraph().branches.length;

      socket.pushRawFrame({
        'type': Verbs.packUpdate,
        'api_version': kPackCapabilityApiVersion,
        'project_id': socket.projectId,
        'pack': kBranchOpsPack,
        'capability': PackCapability.graphLive,
      });
      await pumpEventQueue();

      expect(provider.getGraph().branches.length, before);

      await provider.close();
    });
  });

  group('TC-005: app renders the branch graph from the WebSocket provider', () {
    testWidgets('renders node cards + edges sourced entirely over the socket',
        (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // The provider's real-async connect/close runs in the real zone; the
      // widget rendering runs on the tester clock. Keeping them separated avoids
      // stalling the fake-async binding on the transport's StreamController.
      final socket = FakeArtalizedSocket.demo();
      late WebSocketGitProvider provider;
      await tester.runAsync(() async {
        provider = await _startProvider(socket);
      });

      await tester.pumpWidget(MaterialApp(
        home: AtlasScreen(
          provider: provider,
          executor: const _ReadOnlyTestExecutor(),
        ),
      ));
      await tester.pump();

      // The repo label comes from the config verb, the cards + topology from the
      // graph verb — no in-memory mock, no local git in the read path.
      expect(find.text('acme / web-platform'), findsOneWidget);
      expect(
        tester.widgetList(find.byType(BranchNodeCard)).length,
        greaterThanOrEqualTo(3),
      );
      final edges = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((c) => c.painter)
          .whereType<EdgePainter>();
      expect(edges, isNotEmpty);

      // Dispose the screen (cancels its ticker), then tear down the connection.
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await provider.close();
      });
    });
  });
}

/// A transport that drops immediately without answering, standing in for a
/// server that keeps refusing a reconnect (drives the bounded-retry path).
class _DeadTransport implements ArtalizedTransport {
  _DeadTransport() {
    _controller.close();
  }

  final StreamController<Map<String, dynamic>> _controller =
      StreamController<Map<String, dynamic>>();

  @override
  Stream<Map<String, dynamic>> get messages => _controller.stream;

  @override
  void send(Map<String, dynamic> message) {}

  @override
  Future<void> close() async {}
}

/// Read-only executor for the widget test — it has no writes.
class _ReadOnlyTestExecutor implements GitExecutor {
  const _ReadOnlyTestExecutor();

  @override
  Future<void> integrate(String id) => Future.error(UnsupportedError('read-only'));

  @override
  Future<void> update(String id) => Future.error(UnsupportedError('read-only'));

  @override
  Future<void> cleanUp(List<String> ids) =>
      Future.error(UnsupportedError('read-only'));
}
