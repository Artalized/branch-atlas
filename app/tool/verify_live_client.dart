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

/// Opt-in end-to-end verification of the Branch Atlas client bindings against a
/// real Artalized instance running the Branch-Ops pack (TC-006p..TC-006x).
///
/// This is the client half of `tool/verify-real-server.sh`: the Python harness
/// drives the wire directly, this drives the same server through the objects the
/// app itself constructs — `WebSocketGitProvider` and `WebSocketGitExecutor`
/// over the real `WebSocketChannelTransport` — so the published envelopes are
/// verified as the client speaks them rather than as a second harness restates
/// them.
///
/// TC-006p..TC-006s cover the happy path (read model, pipeline discovery, an
/// autonomous integrate, an escalated run answered through the HITL verbs).
/// TC-006t..TC-006x cover the refusal and revocation half of the contract: the
/// pre-authentication fail-closed, the two distinct terminal `auth_error`
/// outcomes, and grant then credential revocation taking effect with no restart
/// of the instance carrying the rest of the run. The revocation checks are
/// destructive, so they run last.
///
/// Usage:
///   dart run tool/verify_live_client.dart \
///     --url ws://127.0.0.1:8971 --credential `<token>` --project-id `<id>` \
///     --branch task/login-form [--owner-token `<token>`] \
///     [--addon-identity `<identity>`] [--no-auth-url `<ws-url>`] [--verbose 1]
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:branch_atlas/data/artalized/discovery.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:branch_atlas/data/artalized/websocket_channel_transport.dart';
import 'package:branch_atlas/data/artalized/websocket_git_executor.dart';
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';

/// The binding profiles the pack ships. `mock` reviews above the pack's
/// confidence threshold (the autonomous path); `escalate` reviews below it, so
/// the run always reaches the interactive node.
const String _autonomousProfile = 'mock';
const String _escalationProfile = 'escalate';

final List<String> _failures = [];

void check(String label, bool passed, [String detail = '']) {
  final status = passed ? 'PASS' : 'FAIL';
  stdout.writeln('$status  $label${detail.isEmpty ? '' : '  -- $detail'}');
  if (!passed) {
    _failures.add(label);
  }
}

/// Poll [condition] until it holds, or until [budget] elapses. Every live
/// assertion is about a frame the server pushes asynchronously, so it needs a
/// bounded wait: a check made in the same turn as the request that provokes the
/// frame can only ever observe the state from before it.
Future<bool> waitFor(
  bool Function() condition, {
  Duration budget = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(budget);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      return condition();
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return true;
}

/// An [ArtalizedTransport] that echoes every frame in both directions, so a
/// failing live run shows what the wire actually carried rather than only the
/// binding's conclusion about it. Enabled with `--verbose 1`.
class _LoggingTransport implements ArtalizedTransport {
  _LoggingTransport(this._inner, this._label);

  final ArtalizedTransport _inner;
  final String _label;

  @override
  Stream<Map<String, dynamic>> get messages => _inner.messages.map((frame) {
        stdout.writeln(
            '[$_label <-] ${frame['type']} ${frame['capability'] ?? ''}');
        return frame;
      });

  @override
  void send(Map<String, dynamic> message) {
    stdout.writeln(
        '[$_label ->] ${message['type']} ${message['capability'] ?? ''}');
    _inner.send(message);
  }

  @override
  Future<void> close() => _inner.close();
}

Map<String, String> _parseArguments(List<String> arguments) {
  final parsed = <String, String>{};
  for (var i = 0; i < arguments.length - 1; i += 2) {
    parsed[arguments[i].replaceFirst(RegExp('^--'), '')] = arguments[i + 1];
  }
  return parsed;
}

Future<int> run(Map<String, String> options) async {
  final endpoint = Uri.parse(options['url']!);
  final credential = options['credential']!;
  final projectId = options['project-id']!;
  final branchName = options['branch'] ?? 'task/login-form';

  final verbose = options['verbose'] == '1';
  ArtalizedTransport openTransport(String label) {
    final transport = WebSocketChannelTransport.connect(endpoint);
    return verbose ? _LoggingTransport(transport, label) : transport;
  }

  final discovery = HttpArtalizedDiscovery(endpoint);
  // The graph listener is registered before start(), so the initial snapshot
  // the server pushes right after `pack.subscribed` is observed rather than
  // raced: it arrives on the connection start() opens, at a moment start()
  // does not wait for.
  final deltas = <String>[];
  final provider = WebSocketGitProvider(
    transportFactory: () => openTransport('read'),
    discovery: discovery,
    credential: credential,
    projectId: projectId,
    onConnectionError: (error) =>
        stdout.writeln('READ CONNECTION ERROR: $error'),
  );
  final unsubscribe = provider.subscribe((graph) => deltas.add('update'));
  await provider.start();

  // TC-006p -- the read path through the client's own read model.
  final graph = provider.getGraph();
  check('TC-006p read: the client read model carries the served branch graph',
      graph.branches.isNotEmpty, '${graph.branches.length} branches');
  final target = graph.branches.where((b) => b.name == branchName).firstOrNull;
  check('TC-006p read: the target branch is present', target != null,
      branchName);
  if (target == null) {
    unsubscribe();
    await provider.close();
    return 1;
  }
  // The client loads the commits of a branch when they are first asked for.
  await waitFor(() => provider.getCommits(target.id).isNotEmpty);
  check('TC-006p read: commits are served for the target branch',
      provider.getCommits(target.id).isNotEmpty);
  check('TC-006p read: the config capability answers a repository label',
      provider.getConfig().repoLabel.isNotEmpty);
  await waitFor(() => deltas.isNotEmpty);
  check('TC-006p read: the live subscription delivered its initial snapshot',
      deltas.isNotEmpty, '${deltas.length} frames');

  // TC-006q -- pipeline discovery through the client's write binding.
  final executor = WebSocketGitExecutor(
    transportFactory: () => openTransport('write'),
    discovery: discovery,
    credential: credential,
    projectId: projectId,
    bindingProfile: _autonomousProfile,
    settleMode: RunSettleMode.onDelta,
    deltaObserver: provider,
    reBaselineTimeout: const Duration(seconds: 30),
  );
  await executor.start();
  // Sets are compared by their elements: `==` on a Dart Set is identity, so an
  // instance comparison here could never pass however the discovery resolved.
  final discovered = executor.pipelines.keys.toSet();
  const expected = {
    PipelineKind.integrate,
    PipelineKind.update,
    PipelineKind.cleanUp,
  };
  check(
    'TC-006q discovery: both pack pipelines resolved by provenance and path',
    discovered.length == expected.length && discovered.containsAll(expected),
    executor.pipelines.keys.join(', '),
  );

  // TC-006r -- an autonomous integrate reconciled from live run state.
  final aheadBefore = target.ahead;
  final behindBefore = target.behind;
  final framesBefore = deltas.length;
  var integrated = false;
  try {
    await executor.integrate(target.id).timeout(const Duration(minutes: 5));
    integrated = true;
  } catch (error) {
    check('TC-006r write: the autonomous integrate completed', false, '$error');
  }
  if (integrated) {
    final after = provider
        .getGraph()
        .branches
        .where((b) => b.id == target.id)
        .firstOrNull;
    check('TC-006r write: the autonomous integrate completed', true,
        'ahead $aheadBefore -> ${after?.ahead}, '
        'behind $behindBefore -> ${after?.behind}');
    // The topology resolves this branch's strategy as `squash`, so the landed
    // work reaches the parent under a new hash and the branch's own `ahead`
    // (its commits absent from the parent, counted by hash) is unchanged by
    // design; what moves is `behind`, because the parent gained the squash
    // commit. What this case verifies is that authoritative truth replaced the
    // optimistic overlay in the read model, so the assertion is that the record
    // the write settled on differs from the pre-write baseline -- not that a
    // particular count reached a particular value.
    check(
      'TC-006r write: authoritative truth moved (the overlay reconciled)',
      after != null &&
          (after.ahead != aheadBefore ||
              after.behind != behindBefore ||
              after.parentId != target.parentId),
      'ahead ${after?.ahead}, behind ${after?.behind}',
    );
    check(
      'TC-006r write: the reconcile arrived on the live subscription',
      deltas.length > framesBefore,
      '${deltas.length - framesBefore} pushed frames during the write',
    );
  }
  await executor.close();

  // TC-006s -- an escalated run answered through the HITL verbs. Aborting it
  // leaves the branches untouched and rejects the write, which is the rollback
  // signal the optimistic loop consumes.
  final escalation = WebSocketGitExecutor(
    transportFactory: () => openTransport('hitl'),
    discovery: discovery,
    credential: credential,
    projectId: projectId,
    bindingProfile: _escalationProfile,
    reBaselineTimeout: const Duration(seconds: 30),
    onHitl: (interaction) {
      check('TC-006s hitl: the prompt carries its decision options',
          interaction.prompt.contains('abort'), interaction.prompt);
      interaction.abort();
    },
  );
  await escalation.start();
  var rejected = false;
  try {
    await escalation.integrate(target.id).timeout(const Duration(minutes: 5));
  } on ArtalizedRefusedException catch (error) {
    rejected = true;
    check('TC-006s hitl: the aborted run rejects the write', true,
        error.message);
  } catch (error) {
    check('TC-006s hitl: the aborted run rejects the write', false, '$error');
  }
  if (!rejected) {
    check('TC-006s hitl: the aborted run rejects the write', false,
        'the write resolved instead of rejecting');
  }
  await escalation.close();

  unsubscribe();
  await provider.close();

  // TC-006t..TC-006x -- the refusal and revocation half of the contract. It is
  // destructive (it ends with the credential revoked), so it closes the run.
  await verifyRefusalAndRevocation(
    endpoint: endpoint,
    credential: credential,
    projectId: projectId,
    openTransport: openTransport,
    ownerToken: options['owner-token'],
    addonIdentity: options['addon-identity'],
    noAuthUrl: options['no-auth-url'],
  );

  stdout.writeln();
  if (_failures.isEmpty) {
    stdout.writeln('RESULT: ALL PASS');
    return 0;
  }
  stdout.writeln('RESULT: ${_failures.length} FAILURE(S): $_failures');
  return 1;
}

/// Send one owner-only request on a short-lived first-party connection and
/// return its reply.
///
/// The revocation verbs are owner actions that have to be interleaved with
/// client-side requests — a grant revoked *between* two requests on one open
/// add-on connection is the whole point of the check — so they are driven from
/// here rather than staged by a harness process that has already exited. The
/// token is the loopback dev-identities fixture, handed over by the Python
/// stage; it is never read from or written to a tracked file.
Future<Map<String, dynamic>> ownerRequest(
  Uri endpoint,
  String ownerToken,
  Map<String, dynamic> message,
  String expected,
) async {
  final transport = WebSocketChannelTransport.connect(endpoint);
  final frames = <Map<String, dynamic>>[];
  final subscription = transport.messages.listen(frames.add);
  Map<String, dynamic>? firstOf(Set<String> types) =>
      frames.where((frame) => types.contains(frame['type'])).firstOrNull;
  try {
    transport.send({'type': 'auth', 'id_token': ownerToken});
    await waitFor(() => firstOf({'auth_ok', 'auth_error'}) != null);
    final authenticated = firstOf({'auth_ok', 'auth_error'});
    if (authenticated == null || authenticated['type'] != 'auth_ok') {
      return authenticated ??
          {'type': 'error', 'code': 'no_reply', 'message': 'owner auth'};
    }
    transport.send(message);
    await waitFor(() => firstOf({expected, 'error'}) != null);
    return firstOf({expected, 'error'}) ??
        {'type': 'error', 'code': 'no_reply', 'message': expected};
  } finally {
    await subscription.cancel();
    await transport.close();
  }
}

/// Serve the live server's *own* discovery document on loopback with its major
/// bumped past the one the client pins.
///
/// A running instance can never advertise a major the client rejects — that is
/// what makes the pinned client compatible with it — so the mismatch is staged
/// by re-serving the genuine document with one field changed. The client still
/// performs a real `GET /api` over HTTP against a real socket and still reads a
/// document of the published shape; only the compatibility field differs.
Future<HttpServer> serveIncompatibleDiscovery(Uri endpoint) async {
  final client = HttpClient();
  final Map<String, dynamic> document;
  try {
    final request = await client.getUrl(discoveryUriFor(endpoint));
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    document = (jsonDecode(body) as Map).cast<String, dynamic>();
  } finally {
    client.close();
  }
  final incompatibleMajor = (document['public_api_major'] as int) + 1;
  document['public_api_major'] = incompatibleMajor;
  document['public_api_version'] = '$incompatibleMajor.0.0';

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((exchange) async {
    exchange.response
      ..statusCode = 200
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(document));
    await exchange.response.close();
  });
  return server;
}

/// The `auth_error` code a failed [WebSocketGitProvider.start] was refused
/// with, or null when the failure was not an add-on authentication refusal.
String? authRefusalCodeOf(Object? error) =>
    error is ArtalizedAuthException ? error.code : null;

/// Start a provider that is expected to fail, and report how it failed plus how
/// many WebSocket connections it opened on the way.
Future<({Object? error, int opens})> startExpectingFailure({
  required Uri discoveryEndpoint,
  required String credential,
  required String projectId,
  required ArtalizedTransport Function(String label) openTransport,
  required String label,
}) async {
  var opens = 0;
  final provider = WebSocketGitProvider(
    transportFactory: () {
      opens += 1;
      return openTransport(label);
    },
    discovery: HttpArtalizedDiscovery(discoveryEndpoint),
    credential: credential,
    projectId: projectId,
    onConnectionError: (error) => stdout.writeln('$label ERROR: $error'),
  );
  Object? failure;
  try {
    await provider.start();
  } catch (error) {
    failure = error;
  }
  // A retried credential would open a second connection, so the count is
  // sampled after the client has had a turn to attempt one.
  await Future<void>.delayed(const Duration(seconds: 2));
  final observed = opens;
  await provider.close();
  return (error: failure, opens: observed);
}

/// TC-006t..TC-006x — the refusal and revocation half of the published add-on
/// contract, driven through the client's own bindings against the live server.
Future<void> verifyRefusalAndRevocation({
  required Uri endpoint,
  required String credential,
  required String projectId,
  required ArtalizedTransport Function(String label) openTransport,
  String? ownerToken,
  String? addonIdentity,
  String? noAuthUrl,
}) async {
  // TC-006t -- the pre-authentication gate fails closed on a major mismatch,
  // before any WebSocket is opened and before the credential is presented.
  final incompatible = await serveIncompatibleDiscovery(endpoint);
  final mismatch = await startExpectingFailure(
    discoveryEndpoint: Uri.parse('ws://127.0.0.1:${incompatible.port}'),
    credential: credential,
    projectId: projectId,
    openTransport: openTransport,
    label: 'discovery',
  );
  await incompatible.close(force: true);
  check(
    'TC-006t discovery: an incompatible major fails closed as a version error',
    mismatch.error is ArtalizedVersionException,
    '${mismatch.error}',
  );
  check(
    'TC-006t discovery: no WebSocket was opened and no credential presented',
    mismatch.opens == 0,
    '${mismatch.opens} connections opened',
  );

  // TC-006u -- an unknown credential is the terminal invalid_addon_credential
  // outcome, distinct from the version error above and never retried.
  final bogus = await startExpectingFailure(
    discoveryEndpoint: endpoint,
    credential: 'not-a-real-credential',
    projectId: projectId,
    openTransport: openTransport,
    label: 'bogus',
  );
  check(
    'TC-006u connect: an unknown credential is auth_error / '
    'invalid_addon_credential',
    authRefusalCodeOf(bogus.error) == AuthErrorCode.invalidAddonCredential,
    '${bogus.error}',
  );
  check(
    'TC-006u connect: the refusal is terminal — the credential is not retried',
    bogus.opens == 1,
    '${bogus.opens} connections opened',
  );

  // TC-006v -- a server whose connection authentication is `none` refuses the
  // add-on path with its own code: not a transport error, not an invalid
  // credential, and not retried.
  if (noAuthUrl == null) {
    check('TC-006v no-auth: a no-auth instance was supplied', false,
        'pass --no-auth-url');
  } else {
    final noAuthEndpoint = Uri.parse(noAuthUrl);
    final unavailable = await startExpectingFailure(
      discoveryEndpoint: noAuthEndpoint,
      credential: credential,
      projectId: projectId,
      openTransport: (label) => WebSocketChannelTransport.connect(
        noAuthEndpoint,
      ),
      label: 'no-auth',
    );
    check(
      'TC-006v no-auth: presenting addon_token is auth_error / '
      'addon_auth_unavailable',
      authRefusalCodeOf(unavailable.error) == AuthErrorCode.addonAuthUnavailable,
      '${unavailable.error}',
    );
    check(
      'TC-006v no-auth: the refusal is neither transport nor an invalid '
      'credential',
      unavailable.error is ArtalizedAuthException &&
          authRefusalCodeOf(unavailable.error) !=
              AuthErrorCode.invalidAddonCredential,
      '${unavailable.error}',
    );
    check(
      'TC-006v no-auth: the refusal is terminal — not retried',
      unavailable.opens == 1,
      '${unavailable.opens} connections opened',
    );
  }

  if (ownerToken == null || addonIdentity == null) {
    check('TC-006w revocation: owner credentials were supplied', false,
        'pass --owner-token and --addon-identity');
    return;
  }

  // TC-006w -- grant revocation takes effect on the very next request of an
  // already-open connection, with no restart and no reconnect.
  final live = WebSocketGitProvider(
    transportFactory: () => openTransport('revoke'),
    discovery: HttpArtalizedDiscovery(endpoint),
    credential: credential,
    projectId: projectId,
    onConnectionError: (error) => stdout.writeln('REVOKE NOTICE: $error'),
  );
  await live.start();
  check('TC-006w revocation: the add-on is admitted before the revocation',
      live.getGraph().branches.isNotEmpty);

  final revokedGrants = await ownerRequest(
    endpoint,
    ownerToken,
    {'type': 'addon_grant_revoke', 'identity': addonIdentity},
    'addon_grant_revoked',
  );
  check(
    'TC-006w revocation: the operator revokes every grant the identity holds',
    revokedGrants['type'] == 'addon_grant_revoked',
    jsonEncode(revokedGrants),
  );

  Object? denial;
  try {
    await live.resnapshot();
  } catch (error) {
    denial = error;
  }
  check(
    'TC-006w revocation: the next request on the open connection is refused',
    denial is ArtalizedRefusedException,
    '${denial ?? 'the request resolved instead of being refused'}',
  );
  check(
    'TC-006w revocation: the refusal names the governance denial, not a '
    'transport failure',
    denial is ArtalizedRefusedException &&
        (denial.code == RequestErrorCode.notAuthorized ||
            denial.code == 'capability_not_granted'),
    '${denial is ArtalizedRefusedException ? denial.code : denial}',
  );
  // The connection must be released before the credential is revoked: a
  // credential revocation terminates the identity's live connections, and a
  // drop is a reconnect trigger rather than the terminal outcome under test.
  await live.close();

  // TC-006x -- credential revocation refuses the add-on's next connect, again
  // with no restart of the instance that served every check above.
  final revokedCredential = await ownerRequest(
    endpoint,
    ownerToken,
    {'type': 'addon_credential_revoke', 'identity': addonIdentity},
    'addon_credential_revoked',
  );
  check(
    'TC-006x revocation: the operator revokes the issued credential',
    revokedCredential['type'] == 'addon_credential_revoked' &&
        revokedCredential['revoked'] == true,
    jsonEncode(revokedCredential),
  );

  final refused = await startExpectingFailure(
    discoveryEndpoint: endpoint,
    credential: credential,
    projectId: projectId,
    openTransport: openTransport,
    label: 'revoked',
  );
  check(
    'TC-006x revocation: the next connect is auth_error / '
    'invalid_addon_credential',
    authRefusalCodeOf(refused.error) == AuthErrorCode.invalidAddonCredential,
    '${refused.error}',
  );
  check(
    'TC-006x revocation: the revoked credential is not retried',
    refused.opens == 1,
    '${refused.opens} connections opened',
  );
}

Future<void> main(List<String> arguments) async {
  final options = _parseArguments(arguments);
  if (!options.containsKey('url') ||
      !options.containsKey('credential') ||
      !options.containsKey('project-id')) {
    stderr.writeln(
        'usage: dart run tool/verify_live_client.dart --url <ws-url> '
        '--credential <token> --project-id <id> [--branch <name>]');
    exitCode = 2;
    return;
  }
  exitCode = await run(options);
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
