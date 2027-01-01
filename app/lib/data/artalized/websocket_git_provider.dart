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

import '../git_provider.dart';
import '../topology_config.dart';
import 'discovery.dart';
import 'handshake.dart';
import 'protocol.dart';
import 'transport.dart';

/// One capability invocation waiting for the capability it targets to fall
/// idle, holding the future its caller already awaits.
class _QueuedQuery {
  _QueuedQuery(this.completer, this.params);

  final Completer<Map<String, dynamic>> completer;
  final Map<String, dynamic>? params;
}

/// The real WebSocket-backed read path. It binds the unchanged [GitProvider]
/// contract to the Artalized public verbs: `pack.query` resolves the three
/// synchronous reads and `pack.subscribe` drives live updates.
///
/// Because the contract's reads are synchronous and `subscribe` is a callback
/// registry (not a `Stream`), the provider caches the `pack.query` baseline at
/// [start] and serves reads from that cache, adapting the transport's stream of
/// events back into the callback shape. All `Stream` usage stays behind
/// [ArtalizedTransport]; the contract is untouched (Design Decision D1).
class WebSocketGitProvider implements GitProvider, BranchDeltaObserver {
  WebSocketGitProvider({
    required this.transportFactory,
    required this.discovery,
    required this.credential,
    required this.projectId,
    AtlasConfig? config,
    this.reconnectBackoff = const Duration(milliseconds: 50),
    this.onConnectionError,
    this.maxReconnectAttempts = 5,
  }) : _baseConfig = config ?? AtlasConfig.demo() {
    _config = _baseConfig;
    _handshake = AddonHandshake(discovery: discovery, credential: credential);
  }

  /// Opens a fresh connection per call; used for the initial connect and every
  /// reconnect after a transport drop.
  final ArtalizedTransportFactory transportFactory;

  /// Pre-authentication discovery for the endpoint; gates every connect (and
  /// reconnect) on the published major-match rule before any WebSocket opens.
  final ArtalizedDiscovery discovery;

  /// Opaque add-on credential presented once at connect. Never inspected here.
  final String credential;

  /// The workspace every capability request is addressed to. A capability is
  /// addressed by `project_id` / `pack` / `capability` together, and the same
  /// `project_id` is the scope the caller's grants are evaluated against, so
  /// the target workspace is deployment configuration rather than something
  /// the read binding can derive.
  final String projectId;

  /// Base delay before reconnecting after a transport drop. Successive failed
  /// reconnect attempts back off exponentially from this, capped, so a server
  /// that keeps dropping does not produce a tight retry loop.
  final Duration reconnectBackoff;

  /// Observable error path for connection failures the read binding recovers
  /// from (or gives up on) asynchronously — a reconnect whose handshake fails,
  /// a terminal auth/version rejection during reconnect, or the retry budget
  /// being exhausted. Without this the failures would surface only as discarded
  /// asynchronous errors. The initial [start] still throws synchronously.
  final void Function(Object error)? onConnectionError;

  /// Ceiling on consecutive failed reconnect attempts before the read binding
  /// stops retrying and reports the failure via [onConnectionError].
  final int maxReconnectAttempts;

  final AtlasConfig _baseConfig;

  // Cached read model, served synchronously to the UI.
  List<Branch> _branches = const [];
  final Map<String, List<Commit>> _commits = {};

  /// Counts the graphs received, and says for which of them the commits of a
  /// branch were last requested. A list from an earlier graph may be out of date.
  int _graphRevision = 0;
  final Map<String, int> _commitRevisions = {};
  late AtlasConfig _config;

  final List<void Function(Graph)> _subscribers = [];

  /// Branch-delta listeners for the write binding's settle-on-delta fallback
  /// ([BranchDeltaObserver]). Distinct from [_subscribers] (whole-graph
  /// listeners) because the observer needs the ids that changed, not the graph.
  final List<void Function(Set<String>)> _deltaListeners = [];

  ArtalizedTransport? _transport;
  StreamSubscription<Map<String, dynamic>>? _messageSub;

  /// Set once the user calls [close]; suppresses every reconnect.
  bool _closed = false;

  /// Set when a connect fails terminally (auth rejected or incompatible major).
  /// A terminal failure is never retried with the same credential/major — the
  /// guarantee AC-002 makes for the fail-closed and unauthorized paths.
  bool _terminal = false;

  /// True only between a completed baseline+subscription and the next drop. A
  /// drop is only treated as a reconnect trigger for an established connection;
  /// failures during the initial connect are owned by [start]'s caller.
  bool _connected = false;

  /// Consecutive failed reconnect attempts since the last successful connect.
  int _reconnectAttempts = 0;

  /// The most recent asynchronous connection error, for callers without an
  /// [onConnectionError] handler.
  Object? _lastError;

  /// At most one invocation of a given capability is in flight, keyed by
  /// capability name. A `pack.query.result` carries no correlation id — it is
  /// addressed only by the triple its request carried — so a second concurrent
  /// invocation of the same capability would produce two indistinguishable
  /// replies. Invocations of *different* capabilities stay concurrent, since
  /// their replies are told apart by the `capability` field.
  final Map<String, Completer<Map<String, dynamic>>> _inFlightQueries = {};

  /// Invocations waiting for the capability they target to fall idle.
  final Map<String, List<_QueuedQuery>> _queuedQueries = {};

  late final AddonHandshake _handshake;

  /// Whether the live graph subscription is currently registered, so `close`
  /// releases it and a stray pushed frame from a released subscription is
  /// ignored.
  bool _subscribed = false;

  /// Whether a `pack.subscribe` has been sent and neither acknowledged by
  /// `pack.subscribed` nor refused yet. A `not_authorized` denial is evaluated
  /// before any capability is resolved, so its frame names the *grant*
  /// capability and carries nothing that ties it to the subscribe request; this
  /// flag and [_subscribed] together are the client-owned state that attributes
  /// it, rather than any field the published error envelope does not promise.
  bool _subscribeOutstanding = false;

  /// The most recent asynchronous connection error, or null if none occurred.
  Object? get lastError => _lastError;

  /// Discover and gate on the published major, authenticate, baseline the
  /// read model via `pack.query`, and open the live subscription. Throws
  /// [ArtalizedVersionException] on a major mismatch (fail closed at
  /// discovery, before authenticating) and [ArtalizedAuthException] on a
  /// rejected credential — neither is retried.
  Future<void> start() => _connectAndBaseline();

  Future<void> _connectAndBaseline() async {
    try {
      // Pre-authentication discovery gate: a major mismatch fails closed here,
      // before any WebSocket is opened and before the credential is presented.
      await _handshake.verifyServerCompatibility();
      final transport = transportFactory();
      _transport = transport;
      _messageSub =
          transport.messages.listen(_onMessage, onDone: _onTransportDone);
      await _handshake.authenticate(transport);
      await _baseline();
      _openSubscription(transport);
      _connected = true;
    } catch (error) {
      await _teardownFailedConnection(error);
      rethrow;
    }
  }

  /// Release a connection that failed to establish so a later `onDone` cannot
  /// resurrect it: cancel the subscription and close the transport, fail any
  /// in-flight completers, and — for a terminal auth/version rejection — latch
  /// [_terminal] so the reconnect path is never entered with the same
  /// credential or incompatible major (AC-002).
  Future<void> _teardownFailedConnection(Object error) async {
    _connected = false;
    _subscribeOutstanding = false;
    if (_isTerminal(error)) {
      _terminal = true;
    }
    _failPending(error);
    final subscription = _messageSub;
    _messageSub = null;
    final transport = _transport;
    _transport = null;
    await subscription?.cancel();
    await transport?.close();
  }

  /// Auth and version rejections are terminal for the presented credential and
  /// major; everything else is a recoverable transport condition.
  bool _isTerminal(Object error) =>
      error is ArtalizedAuthException || error is ArtalizedVersionException;

  /// Fail every pending handshake/query completer so a transport drop mid-flight
  /// surfaces as an error instead of an awaited future that never completes.
  /// Returns whether the error was delivered to at least one waiting caller;
  /// false means nothing was in flight and the error still needs a home.
  bool _failPending(Object error) {
    var delivered = _handshake.fail(error);
    final pending = List.of(_inFlightQueries.values);
    final queued = [
      for (final entry in _queuedQueries.values) ...entry,
    ];
    _inFlightQueries.clear();
    _queuedQueries.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(error);
        delivered = true;
      }
    }
    for (final query in queued) {
      if (!query.completer.isCompleted) {
        query.completer.completeError(error);
        delivered = true;
      }
    }
    return delivered;
  }

  Future<void> _baseline() async {
    // A list of commits asked for while the connection was down has no reply to
    // wait for, and would block the ones after it.
    _failPending(const ArtalizedTransportException('connection replaced'));
    // The graph and the config are distinct capabilities, so their replies are
    // distinguishable and the two invocations stay concurrent.
    final head = await Future.wait([
      _query(PackCapability.graph),
      _query(PackCapability.config),
    ]);
    _branches = _decodeBranches(head[0]['branches']);
    _config = _mergeConfig(head[1]);
    _commits.clear();
    _graphRevision++;
  }

  /// Load the commits of one branch and tell the subscribers.
  ///
  /// The graph does not wait for commits: replies carry no correlation id, so
  /// they are served one at a time, and loading every branch up front would
  /// keep a repository of a hundred branches closed for most of a minute.
  Future<void> _loadCommits(String id) async {
    final revision = _graphRevision;
    _commitRevisions[id] = revision;
    try {
      final result =
          await _query(PackCapability.commits, params: {'branchId': id});
      _commits[id] = _decodeCommits(result['commits']);
      _emit();
    } on Exception {
      // A lost connection is handled where it is noticed. A refusal leaves the
      // list as it is until the graph changes again.
    }
  }

  void _openSubscription(ArtalizedTransport transport) {
    _subscribed = true;
    _subscribeOutstanding = true;
    transport.send(
      Envelopes.packSubscribe(projectId, PackCapability.graphLive),
    );
  }

  /// Invoke a `query` capability, queueing behind any invocation of the same
  /// capability already in flight.
  Future<Map<String, dynamic>> _query(
    String capability, {
    Map<String, dynamic>? params,
  }) {
    final completer = Completer<Map<String, dynamic>>();
    if (_inFlightQueries.containsKey(capability)) {
      _queuedQueries
          .putIfAbsent(capability, () => [])
          .add(_QueuedQuery(completer, params));
      return completer.future;
    }
    _dispatchQuery(capability, completer, params);
    return completer.future;
  }

  void _dispatchQuery(
    String capability,
    Completer<Map<String, dynamic>> completer,
    Map<String, dynamic>? params,
  ) {
    _inFlightQueries[capability] = completer;
    _transport!.send(
      Envelopes.packQuery(projectId, capability, params: params),
    );
  }

  /// Release the capability's slot and start the next invocation waiting on it.
  void _advanceQueue(String capability) {
    _inFlightQueries.remove(capability);
    final queue = _queuedQueries[capability];
    if (queue == null || queue.isEmpty) {
      _queuedQueries.remove(capability);
      return;
    }
    final next = queue.removeAt(0);
    if (queue.isEmpty) {
      _queuedQueries.remove(capability);
    }
    _dispatchQuery(capability, next.completer, next.params);
  }

  void _onMessage(Map<String, dynamic> message) {
    if (_handshake.handleMessage(message)) {
      return;
    }
    final type = message['type'] as String?;
    switch (type) {
      case Verbs.packQueryResult:
        _handleQueryResult(message);
        break;
      case Verbs.packUpdate:
        _handlePackUpdate(message);
        break;
      case Verbs.error:
        _handleRequestError(message);
        break;
      case Verbs.packSubscribed:
        // The subscription's data arrives as the snapshot frame that follows,
        // so the only thing to reconcile is that the request is no longer
        // outstanding and can no longer claim a later denial.
        _subscribeOutstanding = false;
        break;
      case Verbs.packUnsubscribed:
        // Addressing acknowledgement; nothing to reconcile.
        break;
      default:
        // Unknown message types are ignored (forward compatibility, major 1).
        break;
    }
  }

  /// A typed refusal on the verb layer. A pack-capability rejection names the
  /// `pack` and `capability` it refused, so it fails exactly that capability's
  /// in-flight invocation; a governance denial (`not_authorized`) is refused
  /// before any capability is resolved and names the *grant* capability
  /// instead, so it fails every invocation in flight — and when nothing is in
  /// flight to carry it, it surfaces on the observable error path instead of
  /// being discarded. Either way the refusal arrives as a frame, which is what
  /// distinguishes it from a transport failure (a closed socket, never a frame).
  void _handleRequestError(Map<String, dynamic> message) {
    final error = requestErrorToException(message);
    final code = message['code'] as String?;
    final capability =
        code == RequestErrorCode.notAuthorized || message['pack'] == null
            ? null
            : message['capability'] as String?;
    if (capability == null) {
      // A governance denial of `pack.subscribe` costs the live feed exactly as
      // a pack-level refusal of the subscribe capability does, so the flag has
      // to be cleared on both paths. The denial names no capability, so it is
      // attributed from the client's own subscription state: `pack.query` and
      // `pack.subscribe` sit behind the same `read` grant, so a denial that
      // refuses one refuses the other. It therefore costs the live feed while
      // a subscribe is outstanding *or* already established — a grant revoked
      // after `pack.subscribed` surfaces as a per-request denial on the open
      // connection, and no further `pack.update` will ever arrive.
      final costLiveFeed = _subscribeOutstanding || _subscribed;
      if (costLiveFeed) {
        _subscribeOutstanding = false;
        _subscribed = false;
      }
      final delivered = _failPending(error);
      // Losing the live feed is reported independently of whether the denial
      // also found a waiting caller: a query in flight would otherwise absorb
      // it, leaving the app running against a read model no live frame will
      // refresh with no observable signal. A refusal with no owner at all is
      // still reported exactly once.
      if (costLiveFeed || !delivered) {
        _reportError(error);
      }
      return;
    }
    // A refusal naming the subscribe capability can never match an in-flight
    // query — subscriptions are not tracked there — so it has to be routed to
    // the observable error path explicitly. Swallowing it would leave the app
    // running forever against a read model no live frame will refresh.
    if (capability == PackCapability.graphLive) {
      _subscribed = false;
      _subscribeOutstanding = false;
      _reportError(error);
      return;
    }
    final completer = _inFlightQueries[capability];
    _advanceQueue(capability);
    if (completer == null || completer.isCompleted) {
      return;
    }
    completer.completeError(error);
  }

  void _handleQueryResult(Map<String, dynamic> message) {
    final capability = message['capability'] as String?;
    if (capability == null) {
      return;
    }
    final completer = _inFlightQueries[capability];
    _advanceQueue(capability);
    if (completer == null || completer.isCompleted) {
      return;
    }
    final result = _resultObject(message);
    if (result == null) {
      // The completer is already out of _inFlightQueries, so failing it here is
      // the only thing that can settle the future its caller awaits. Throwing
      // instead would escape into the zone and hang start() forever.
      completer.completeError(const ArtalizedRefusedException(
        PackErrorCode.invalidHandlerOutput,
        'pack.query.result carried no result object',
      ));
      return;
    }
    completer.complete(result);
  }

  /// The frame's `result` object, or null when it is absent or not an object.
  Map<String, dynamic>? _resultObject(Map<String, dynamic> message) {
    final wire = message['result'];
    if (wire is! Map) {
      return null;
    }
    return wire.cast<String, dynamic>();
  }

  /// A pushed capability frame. The initial snapshot and every later update are
  /// the same frame carrying the same full result, so the read model is
  /// replaced wholesale and the changed ids are derived by diffing rather than
  /// read off the frame.
  void _handlePackUpdate(Map<String, dynamic> message) {
    if (!_subscribed || message['capability'] != PackCapability.graphLive) {
      return;
    }
    final result = _resultObject(message);
    if (result == null) {
      // A malformed pushed frame is ignored, consistent with the unknown-type
      // rule, rather than thrown out of the stream listener.
      return;
    }
    final branches = _decodeBranches(result['branches']);
    final changed = _changedBranchIds(branches);
    _branches = branches;
    _graphRevision++;
    _emit();
    _notifyDelta(changed);
  }

  /// The ids whose rendered state differs between the current read model and
  /// [next] — the delta the frame no longer carries. The set is computed over
  /// the union of the previous and next ids, because a branch the server
  /// deleted (present before, absent from [next]) is a change too, and the
  /// write binding's settle-on-delta fallback depends on seeing it.
  Set<String> _changedBranchIds(List<Branch> next) {
    final previous = {for (final branch in _branches) branch.id: branch};
    final incoming = {for (final branch in next) branch.id};
    return {
      for (final branch in next)
        if (!_sameBranch(previous[branch.id], branch)) branch.id,
      for (final id in previous.keys)
        if (!incoming.contains(id)) id,
    };
  }

  bool _sameBranch(Branch? previous, Branch next) =>
      previous != null &&
      previous.name == next.name &&
      previous.type == next.type &&
      previous.parentId == next.parentId &&
      previous.ahead == next.ahead &&
      previous.behind == next.behind &&
      previous.strategy == next.strategy &&
      previous.merged == next.merged &&
      previous.keptBecause == next.keptBecause;

  void _notifyDelta(Set<String> branchIds) {
    for (final listener in List.of(_deltaListeners)) {
      listener(branchIds);
    }
  }

  Future<void> _onTransportDone() async {
    // A drop while a handshake/query is in flight must not leave an awaited
    // future hanging; fail them first.
    _failPending(
      const ArtalizedTransportException('transport closed before response'),
    );
    // Only an established connection reconnects. A drop during the initial
    // connect (or after a user close / terminal rejection) is owned elsewhere.
    if (_closed || _terminal || !_connected) {
      return;
    }
    _connected = false;
    await _reconnect();
  }

  /// Reconnect after an established connection dropped: re-baseline via a fresh
  /// `pack.query` snapshot (live deltas since the drop are not replayed — the
  /// snapshot is authoritative). Retries back off exponentially and stop on a
  /// terminal rejection or once [maxReconnectAttempts] is exhausted, reporting
  /// the outcome via [onConnectionError]. This never throws, so it is safe as
  /// the discarded future of the `onDone` callback (no unhandled async error).
  Future<void> _reconnect() async {
    final staleSubscription = _messageSub;
    _messageSub = null;
    await staleSubscription?.cancel();
    while (!_closed && !_terminal) {
      await Future<void>.delayed(_backoffFor(_reconnectAttempts));
      if (_closed || _terminal) {
        return;
      }
      try {
        await _connectAndBaseline();
        _reconnectAttempts = 0;
        _emit();
        return;
      } catch (error) {
        _reportError(error);
        if (_terminal) {
          return;
        }
        _reconnectAttempts++;
        if (_reconnectAttempts >= maxReconnectAttempts) {
          _reportError(ReconnectAbandonedException(
            'reconnect abandoned after $_reconnectAttempts failed attempts',
          ));
          return;
        }
      }
    }
  }

  /// Exponential backoff from [reconnectBackoff], capped at 30s. A zero base
  /// (used by tests) stays zero.
  Duration _backoffFor(int attempt) {
    final baseMillis = reconnectBackoff.inMilliseconds;
    if (baseMillis <= 0) {
      return Duration.zero;
    }
    final shift = attempt < 20 ? attempt : 20;
    final scaledMillis = baseMillis * (1 << shift);
    const capMillis = 30000;
    return Duration(
      milliseconds: scaledMillis > capMillis ? capMillis : scaledMillis,
    );
  }

  /// Record and surface an asynchronous connection error. A throwing handler
  /// must not itself escalate into an unhandled async error.
  void _reportError(Object error) {
    _lastError = error;
    final handler = onConnectionError;
    if (handler == null) {
      return;
    }
    try {
      handler(error);
    } catch (_) {
      // A faulty error handler is swallowed on purpose.
    }
  }

  AtlasConfig _mergeConfig(Map<String, dynamic> result) {
    // The pack owns the topology rules: it derives `type`, `parentId` and
    // `strategy` onto the branch records and serves the type table those rules
    // come from. Adopting the served table here is what keeps a pack-side
    // pattern change from needing a client rebuild — no branch-type pattern,
    // upstream rule or per-type strategy compiled into this binary reaches the
    // rendered graph. The injected base config survives only as the fallback
    // for a server that serves no table at all.
    // Decoding the served table is total: an entry the client cannot decode
    // (a pattern valid to Python `re` but not to Dart `RegExp`, a malformed
    // shape) is dropped and surfaced through onConnectionError rather than
    // thrown, so it can never abort the baseline and strand every reconnect.
    final strategyLabels =
        (result['strategyLabels'] as Map?)?.cast<String, String>();
    final servedTypes =
        AtlasConfig.typesFromWire(result['types'], onError: _reportError);
    return AtlasConfig(
      repoLabel: result['repoLabel'] as String? ?? _baseConfig.repoLabel,
      root: result['root'] as String? ?? _baseConfig.root,
      types: servedTypes.isEmpty ? _baseConfig.types : servedTypes,
      fallbackTypeId: servedTypes.isEmpty
          ? _baseConfig.fallbackTypeId
          : result['fallbackType'] as String?,
      strategyLabels: strategyLabels,
    );
  }

  List<Branch> _decodeBranches(Object? wire) {
    final list = (wire as List?) ?? const [];
    return [
      for (final item in list) branchFromWire((item as Map).cast<String, dynamic>()),
    ];
  }

  List<Commit> _decodeCommits(Object? wire) {
    final list = (wire as List?) ?? const [];
    return [
      for (final item in list) commitFromWire((item as Map).cast<String, dynamic>()),
    ];
  }

  void _emit() {
    final graph = getGraph();
    for (final listener in List.of(_subscribers)) {
      listener(graph);
    }
  }

  @override
  Graph getGraph() => Graph([
        for (final branch in _branches) branch.copyWith(),
      ]);

  /// The commits as far as they are loaded. Asking for them loads what is
  /// missing or out of date, and the subscribers hear when it is there.
  @override
  List<Commit> getCommits(String id) {
    if (_subscribed && _commitRevisions[id] != _graphRevision) {
      unawaited(_loadCommits(id));
    }
    final commits = _commits[id];
    if (commits == null) {
      return const [];
    }
    return [
      for (final commit in commits)
        Commit(
          hash: commit.hash,
          message: commit.message,
          author: commit.author,
          mins: commit.mins,
          onParent: commit.onParent,
        ),
    ];
  }

  @override
  AtlasConfig getConfig() => _config;

  @override
  void Function() subscribe(void Function(Graph graph) listener) {
    _subscribers.add(listener);
    return () => _subscribers.remove(listener);
  }

  @override
  void Function() onBranchDelta(void Function(Set<String> branchIds) listener) {
    _deltaListeners.add(listener);
    return () => _deltaListeners.remove(listener);
  }

  @override
  Future<void> resnapshot() async {
    final transport = _transport;
    if (_closed || !_connected || transport == null) {
      return;
    }
    final result = await _query(PackCapability.graph);
    // A re-baseline reports every id it knew before plus every id it knows
    // now, so branches dropped by the re-baseline are reported as changed.
    final changed = {for (final branch in _branches) branch.id};
    _branches = _decodeBranches(result['branches']);
    changed.addAll({for (final branch in _branches) branch.id});
    _emit();
    _notifyDelta(changed);
  }

  /// Tear down the subscription and connection. A close initiated here is not
  /// treated as a transport drop, so it does not trigger a reconnect.
  Future<void> close() async {
    _closed = true;
    _connected = false;
    _failPending(const ArtalizedTransportException('provider closed'));
    final transport = _transport;
    if (_subscribed && transport != null) {
      transport.send(
        Envelopes.packUnsubscribe(projectId, PackCapability.graphLive),
      );
    }
    _subscribed = false;
    _subscribeOutstanding = false;
    final subscription = _messageSub;
    _messageSub = null;
    _transport = null;
    await subscription?.cancel();
    await transport?.close();
    _subscribers.clear();
    _deltaListeners.clear();
  }
}
