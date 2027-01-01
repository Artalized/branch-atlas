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
import 'discovery.dart';
import 'handshake.dart';
import 'protocol.dart';
import 'transport.dart';

/// When the write `Future` settles on success.
///
/// - [onCompleted]: resolve as soon as the terminal `completed`
///   `run_state_changed` arrives. Only safe where the truth-moving `pack.update`
///   frame is known to land first.
/// - [onDelta] (the contract's guarantee): hold the optimistic overlay after
///   `completed` and resolve only once the correlated branch delta has landed in
///   the read model (observed via [BranchDeltaObserver]), with a bounded
///   re-baseline timeout so a missing delta cannot strand the overlay. Nothing
///   orders the run's terminal frame against the watch-driven `pack.update`
///   (Section 7.2), so this is the mode the app runs in.
enum RunSettleMode { onCompleted, onDelta }

/// Called when a run's interactive node opens a human turn. The client surfaces
/// the prompt and answers via the [HitlInteraction]. Without a handler the run
/// stays suspended indefinitely — the client never unilaterally decides a
/// governed pipeline (Design Decision D1: no client-side HITL timeout).
typedef HitlHandler = void Function(HitlInteraction interaction);

/// Called on every `run_state_changed` transition — non-terminal (`pending` /
/// `running` / `paused`) and terminal (`completed` / `failed` / `cancelled`) —
/// so the activity view can reflect the run's overall result. Carries the
/// correlating `runId` and the pipeline `kind` that was triggered. Optional;
/// purely presentational and independent of the write's settle/reject path.
typedef RunStateHandler = void Function(
    String branchId, String runId, String kind, String state);

/// Called on each `node_run_state_changed` frame (Section 7.5) so the activity
/// view can render the run's flat list of node runs. Presentational only — a
/// node status never drives the optimistic reconciliation.
typedef NodeRunHandler = void Function(
    String branchId, String runId, String kind, NodeRunEvent event);

/// Called on each `node.output_chunk` frame so the activity view can append a
/// node run's streamed output by its per-node-run monotonic `seq`.
typedef NodeOutputHandler = void Function(
    String branchId, String runId, String kind, NodeOutputChunk chunk);

/// Called with the `runs.get` snapshot pulled after an output gap, so the
/// presentational model rebuilds from the server's truth (Section 7.5).
typedef RunSnapshotHandler = void Function(
    String branchId, String runId, String kind, RunSnapshot snapshot);

/// The WebSocket-backed write path. It satisfies the existing [GitExecutor]
/// contract unchanged: `integrate` / `update` trigger the Branch-Ops pipeline of
/// that kind — discovered by registration id, never by a name — and the returned
/// `Future` resolves when the correlated run reaches `completed` and rejects
/// with a taxonomy error when it reaches `failed` / `cancelled` or the trigger
/// is refused. The rejection is the signal the optimistic loop already consumes
/// to roll back (`atlas_screen.dart`, unchanged).
class WebSocketGitExecutor implements GitExecutor {
  WebSocketGitExecutor({
    required this.transportFactory,
    required this.discovery,
    required this.credential,
    required this.projectId,
    this.approvalFor,
    this.bindingProfile,
    this.settleMode = RunSettleMode.onDelta,
    this.deltaObserver,
    this.reBaselineTimeout = const Duration(seconds: 5),
    this.reconnectBackoff = const Duration(milliseconds: 50),
    this.maxReconnectAttempts = 5,
    this.snapshotPullTimeout = const Duration(seconds: 10),
    this.hitlPromptTimeout = const Duration(seconds: 10),
    this.triggerAckTimeout = const Duration(seconds: 30),
    this.onHitl,
    this.onRunState,
    this.onNodeRunState,
    this.onNodeOutput,
    this.onRunSnapshot,
    this.onConnectionError,
  }) {
    _handshake = AddonHandshake(discovery: discovery, credential: credential);
  }

  /// Opens the run/write connection; also used to reconnect after a drop.
  final ArtalizedTransportFactory transportFactory;

  /// Pre-authentication discovery for the endpoint; gates every connect (and
  /// reconnect) on the published major-match rule before any WebSocket opens.
  final ArtalizedDiscovery discovery;

  /// Opaque add-on credential presented once at connect.
  final String credential;

  /// The project whose registered pipelines are discovered and whose runs are
  /// pulled. Both `list_pipelines` and `runs.get` are scoped to it.
  final String projectId;

  /// When a run of the given kind asks the person before it writes.
  final ApprovalMode Function(String kind)? approvalFor;

  /// Optional binding profile selecting which binding resolves the pipeline's AI
  /// node for a run. Omitted in normal use, so the pack's default binding runs.
  final String? bindingProfile;

  /// How the write `Future` settles on run success (see [RunSettleMode]).
  final RunSettleMode settleMode;

  /// Read model consulted by the settle-on-delta fallback. Required for
  /// [RunSettleMode.onDelta]; ignored by [RunSettleMode.onCompleted].
  final BranchDeltaObserver? deltaObserver;

  /// Bound on how long settle-on-delta waits for the correlated delta before
  /// re-baselining via a fresh snapshot and resolving anyway.
  final Duration reBaselineTimeout;

  /// Base delay before reconnecting the run stream after a transport drop.
  final Duration reconnectBackoff;

  /// Ceiling on consecutive failed reconnect attempts before the write binding
  /// stops retrying and reports the failure via [onConnectionError]. A terminal
  /// auth/version rejection stops immediately, independent of this budget.
  final int maxReconnectAttempts;

  /// Bound on how long a `runs.get` recovery pull may stay outstanding before
  /// its guard is released. A reply lost in the same conditions that provoked
  /// the gap must not disable recovery for the rest of the run.
  final Duration snapshotPullTimeout;

  /// Bound on how long a `hitl.get` prompt read may stay outstanding before its
  /// turn is released. A lost or superseded prompt reply must not leave an entry
  /// in the outstanding queue, where it would absorb a later generic `error`.
  final Duration hitlPromptTimeout;

  /// Bound on how long a trigger may stay unacknowledged. The generic `error`
  /// frame carries no correlation, so a refusal of the trigger can be attributed
  /// to an older outstanding request instead; this bound guarantees the write
  /// still rejects and the trigger queue still drains rather than stalling for
  /// the rest of the session.
  final Duration triggerAckTimeout;

  /// Surfaces an open human turn (see [HitlHandler]).
  final HitlHandler? onHitl;

  /// Observes run state transitions (see [RunStateHandler]).
  final RunStateHandler? onRunState;

  /// Observes node-run transitions (see [NodeRunHandler]).
  final NodeRunHandler? onNodeRunState;

  /// Observes streamed node output (see [NodeOutputHandler]).
  final NodeOutputHandler? onNodeOutput;

  /// Observes a `runs.get` snapshot pulled after a gap (see
  /// [RunSnapshotHandler]).
  final RunSnapshotHandler? onRunSnapshot;

  /// Observes asynchronous connection errors (reconnect handshake failures).
  final void Function(Object error)? onConnectionError;

  ArtalizedTransport? _transport;
  StreamSubscription<Map<String, dynamic>>? _messageSub;
  void Function()? _deltaUnsub;
  late final AddonHandshake _handshake;
  bool _closed = false;

  /// Set when a connect fails terminally (auth rejected or incompatible major).
  bool _terminal = false;

  /// True only between a completed handshake + pipeline discovery and the next
  /// drop.
  bool _connected = false;

  /// Consecutive failed reconnect attempts since the last successful connect.
  int _reconnectAttempts = 0;

  Object? _lastError;

  /// The Branch-Ops pipelines this project has registered, keyed by kind. The
  /// registration id is the only address `trigger_pipeline` accepts, so nothing
  /// can be triggered before discovery has resolved (Section 6.2).
  final Map<String, PipelineRegistration> _pipelines = {};

  Completer<void>? _discoveryPending;

  /// The delivered reply echoes nothing the caller sent, so at most one trigger
  /// is unacknowledged at a time and the rest wait in [_triggerQueue]. That is
  /// what makes an uncorrelated `pipeline_triggered` unambiguous (Section 6.3).
  _PendingWrite? _awaitingAck;
  final List<_PendingWrite> _triggerQueue = [];

  /// Bounded acknowledgement timer for [_awaitingAck].
  Timer? _ackTimer;

  /// Held while a trigger the acknowledgement bound abandoned may still be
  /// answered. The reply echoes nothing, so a late one is indistinguishable
  /// from a newer trigger's — rather than counting owed discards, the trigger
  /// channel is simply closed for the duration: no trigger is dispatched into
  /// the ambiguity, so exactly one abandoned trigger is ever unaccounted for
  /// and the first `pipeline_triggered` to arrive is unambiguously its.
  /// Bounded by [triggerAckTimeout], so a refusal that never yields a reply
  /// ends the quarantine instead of stalling the queue for the session.
  Timer? _staleReplyQuarantine;

  final Map<String, _PendingWrite> _pendingByRunId = {};

  /// Persistent runId -> (branchId, kind) correlation for the presentational
  /// activity path. Retained after the write settles so a late frame still
  /// resolves its branch. Bounded by the number of runs in a session.
  final Map<String, _RunMeta> _runMeta = {};

  /// Highest `seq` seen per node run, keyed by `(run_id, node_run_id)` so two
  /// runs that reuse a node run id cannot share one high-water mark, so a
  /// non-contiguous output chunk is detected as a gap and answered with an
  /// active `runs.get` pull. A run's entries are dropped when its write settles.
  final Map<String, int> _outputSeqByNodeRun = {};

  /// Requests awaiting a reply, oldest first. The delivered verb family echoes
  /// nothing the client sent and answers every refusal with one uncorrelated
  /// generic `error`, so a request is matched to its reply by the order both
  /// travel the connection in — never by assuming the error is the trigger's.
  final List<_OutstandingRequest> _outstanding = [];

  /// Bounded release timers for outstanding `runs.get` pulls, keyed by run id.
  final Map<String, Timer> _snapshotTimers = {};

  /// Bounded release timers for outstanding `hitl.get` prompt reads, keyed by
  /// the same `(run_id, node_run_id, turn_index)` key as [_hitlByTurn].
  final Map<String, Timer> _hitlTimers = {};

  /// Human turns being read, keyed by `(run_id, node_run_id, turn_index)`: the
  /// prompt assembled from `hitl.get_chunk` frames plus whether it has been
  /// surfaced. A turn is retained after it surfaces so a replayed notification
  /// cannot prompt twice; the map is bounded by the turns opened in a session
  /// and cleared on a drop or close.
  final Map<String, _PendingHitl> _hitlByTurn = {};

  /// Runs with an outstanding `runs.get` pull, so a burst of gaps issues one.
  final Set<String> _snapshotInFlight = {};

  /// The most recent asynchronous error (reconnect/re-baseline), or null.
  Object? get lastError => _lastError;

  /// The pipelines discovery resolved, keyed by [PipelineKind].
  Map<String, PipelineRegistration> get pipelines =>
      Map.unmodifiable(_pipelines);

  /// Discover and gate on the published major, authenticate, and resolve the
  /// pack's registered pipelines. Throws [ArtalizedVersionException] on a major
  /// mismatch (fail closed at discovery, before authenticating) and
  /// [ArtalizedAuthException] on a rejected credential.
  Future<void> start() async {
    await _connect();
    if (settleMode == RunSettleMode.onDelta && deltaObserver != null) {
      _deltaUnsub = deltaObserver!.onBranchDelta(_onBranchDelta);
    }
  }

  @override
  Future<void> integrate(String id) => _triggerFor(PipelineKind.integrate, id);

  @override
  Future<void> update(String id) => _triggerFor(PipelineKind.update, id);

  @override
  Future<void> cleanUp(List<String> ids) => _trigger(
        PipelineKind.cleanUp,
        kMergedBranches,
        writes: ids.toSet(),
        inputs: () => {'branches': ids.join(' ')},
      );

  Future<void> _triggerFor(String kind, String branchId) => _trigger(
        kind,
        branchId,
        writes: {branchId},
        inputs: () =>
            {'branch_id': branchId, 'approval': ?_approvalInput(kind)},
      );

  /// [inputs] is read when the trigger is sent, which may be after others.
  Future<void> _trigger(
    String kind,
    String branchId, {
    required Set<String> writes,
    required Map<String, String> Function() inputs,
  }) {
    final completer = Completer<void>();
    if (_closed || _transport == null) {
      completer.completeError(
        const ArtalizedTransportException('executor is not connected'),
      );
      return completer.future;
    }
    final registration = _pipelines[kind];
    if (registration == null) {
      completer.completeError(ArtalizedRefusedException(
        'pipeline_not_registered',
        'no registered $kBranchOpsPipelinePack pipeline named $kind; the '
            'Branch-Ops pack is not installed in this project',
      ));
      return completer.future;
    }
    _triggerQueue.add(_PendingWrite(
      branchId: branchId,
      kind: kind,
      pipelineId: registration.id,
      completer: completer,
      writes: writes,
      inputs: inputs,
    ));
    _dispatchNextTrigger();
    return completer.future;
  }

  void _dispatchNextTrigger() {
    if (_awaitingAck != null ||
        _staleReplyQuarantine != null ||
        _triggerQueue.isEmpty) {
      return;
    }
    final transport = _transport;
    if (transport == null) {
      return;
    }
    final pending = _triggerQueue.removeAt(0);
    _awaitingAck = pending;
    _expectReply(_RequestKind.trigger);
    _ackTimer = Timer(triggerAckTimeout, _onAckTimeout);
    transport.send(Envelopes.triggerPipeline(
      pending.pipelineId,
      pending.inputs(),
      bindingProfile: bindingProfile,
    ));
  }

  /// Null for the pack's default, which a pack without the setting has too.
  String? _approvalInput(String kind) {
    final mode = approvalFor?.call(kind) ?? ApprovalMode.whenUnsure;
    return mode == ApprovalMode.whenUnsure ? null : mode.wireName;
  }

  Future<void> _connect() async {
    try {
      // Pre-authentication discovery gate: a major mismatch fails closed here,
      // before any WebSocket is opened and before the credential is presented.
      await _handshake.verifyServerCompatibility();
      final transport = transportFactory();
      _transport = transport;
      _messageSub =
          transport.messages.listen(_onMessage, onDone: _onTransportDone);
      await _handshake.authenticate(transport);
      await _discoverPipelines(transport);
      _connected = true;
    } catch (error) {
      await _teardownFailedConnection(error);
      rethrow;
    }
  }

  /// Resolve the pack's pipelines by the provenance the server reports and the
  /// deployed config path they registered from. A namespaced name is never an
  /// address, so this is the only way to learn what to trigger.
  Future<void> _discoverPipelines(ArtalizedTransport transport) {
    final pending = Completer<void>();
    _discoveryPending = pending;
    _expectReply(_RequestKind.discovery);
    transport.send(Envelopes.listPipelines(projectId));
    return pending.future;
  }

  void _onMessage(Map<String, dynamic> message) {
    if (_handshake.handleMessage(message)) {
      return;
    }
    final type = message['type'] as String?;
    switch (type) {
      case Verbs.error:
        _handleRequestError(message);
        break;
      case Verbs.pipelinesList:
        _handlePipelinesList(message);
        break;
      case Verbs.pipelineTriggered:
        _handleTriggered(message);
        break;
      case Verbs.runStateChanged:
        _handleRunState(message);
        break;
      case Verbs.nodeRunStateChanged:
        _handleNodeRunState(message);
        break;
      case Verbs.nodeOutputChunk:
        _handleNodeOutput(message);
        break;
      case Verbs.run:
        _handleRunSnapshot(message);
        break;
      case Verbs.hitlPending:
        _handleHitlPending(message);
        break;
      case Verbs.hitlGetChunk:
        _handleHitlChunk(message);
        break;
      default:
        // Acknowledgements (`runs_subscribed`, `hitl.respond.*_ok`) and
        // read-path frames need no reaction here.
        break;
    }
  }

  /// Register a request whose reply is uncorrelated on the wire.
  void _expectReply(_RequestKind kind, {String? runId, String? turnKey}) {
    _outstanding.add(_OutstandingRequest(kind, runId: runId, turnKey: turnKey));
  }

  /// Consume the outstanding request a reply of [kind] answers, matching on
  /// [runId] and [turnKey] when the reply names one. Returns null when nothing
  /// matches.
  _OutstandingRequest? _claimReply(_RequestKind kind,
      {String? runId, String? turnKey}) {
    _OutstandingRequest? claimed;
    for (var index = 0; index < _outstanding.length; index++) {
      final candidate = _outstanding[index];
      final matchesRun =
          runId == null || candidate.runId == null || candidate.runId == runId;
      final matchesTurn = turnKey == null ||
          candidate.turnKey == null ||
          candidate.turnKey == turnKey;
      if (candidate.kind == kind && matchesRun && matchesTurn) {
        claimed = _outstanding.removeAt(index);
        break;
      }
    }
    return claimed;
  }

  /// The delivered verb family answers every refusal with one generic `error`
  /// frame — there is no typed trigger-error verb and nothing on the frame says
  /// what it refuses. It therefore answers the oldest request still outstanding,
  /// which may be a `runs.get` or `hitl.get` rather than the trigger. Send-order
  /// attribution is a heuristic, not a guarantee, so every request family it can
  /// mis-attribute is independently bounded ([triggerAckTimeout],
  /// [snapshotPullTimeout], [hitlPromptTimeout]) and recovers on its own.
  void _handleRequestError(Map<String, dynamic> message) {
    final claimed = _outstanding.isEmpty ? null : _outstanding.removeAt(0);
    if (claimed == null) {
      return;
    }
    switch (claimed.kind) {
      case _RequestKind.discovery:
        _failDiscovery(requestErrorToException(message));
        break;
      case _RequestKind.trigger:
        _failTrigger(requestErrorToException(message));
        break;
      case _RequestKind.runSnapshot:
        // A refused pull is a terminated pull: release the guard so the next
        // gap on that run pulls again instead of being swallowed forever.
        _releaseSnapshotPull(claimed.runId);
        break;
      case _RequestKind.hitlPrompt:
        // A refused read is a terminated read. The turn's registration is what
        // makes a re-notification of it idempotent, so leaving it latched would
        // swallow the very re-notification that recovers the read. Drop it —
        // without claiming another outstanding entry, this one was just popped.
        _dropHitlTurn(claimed.turnKey);
        break;
    }
  }

  void _failDiscovery(Object error) {
    final discovery = _discoveryPending;
    _discoveryPending = null;
    if (discovery != null && !discovery.isCompleted) {
      discovery.completeError(error);
    }
  }

  void _failTrigger(Object error) {
    final pending = _awaitingAck;
    if (pending == null) {
      return;
    }
    _awaitingAck = null;
    _ackTimer?.cancel();
    _ackTimer = null;
    _reject(pending, error);
    _dispatchNextTrigger();
  }

  /// The bound on an unacknowledged trigger. Reached only when the trigger's
  /// reply never arrived or its refusal was absorbed by an older outstanding
  /// request, so the write rejects here and the queue drains instead of stalling
  /// for the rest of the session.
  void _onAckTimeout() {
    _ackTimer = null;
    _claimReply(_RequestKind.trigger);
    // The reply may merely be late, or the trigger may have been refused and
    // that refusal absorbed by an older request, in which case no reply is ever
    // coming. Both are covered by quarantining the trigger channel rather than
    // owing a discard indefinitely: whichever happens first — the late reply or
    // the bound — ends it, and no later write is dispatched into the ambiguity.
    _staleReplyQuarantine = Timer(triggerAckTimeout, _endTriggerQuarantine);
    _failTrigger(const ArtalizedTransportException(
      'trigger was not acknowledged within the acknowledgement bound',
    ));
  }

  /// Reopen the trigger channel after the abandoned trigger is accounted for.
  void _endTriggerQuarantine() {
    _staleReplyQuarantine?.cancel();
    _staleReplyQuarantine = null;
    _dispatchNextTrigger();
  }

  void _handlePipelinesList(Map<String, dynamic> message) {
    _claimReply(_RequestKind.discovery);
    final discovered =
        branchOpsPipelines((message['pipelines'] as List? ?? const []));
    _pipelines
      ..clear()
      ..addAll(discovered);
    final pending = _discoveryPending;
    _discoveryPending = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
  }

  void _handleTriggered(Map<String, dynamic> message) {
    if (_staleReplyQuarantine != null) {
      // This reply answers the trigger the acknowledgement bound abandoned and
      // rejected — nothing else can be in flight while the channel is
      // quarantined. Its run is disowned rather than adopted (the write it
      // belonged to is already settled), and the channel reopens.
      _endTriggerQuarantine();
      return;
    }
    _claimReply(_RequestKind.trigger);
    final pending = _awaitingAck;
    _awaitingAck = null;
    _ackTimer?.cancel();
    _ackTimer = null;
    if (pending == null) {
      return;
    }
    final runId = message['run_id'] as String;
    pending.runId = runId;
    _pendingByRunId[runId] = pending;
    _runMeta[runId] = _RunMeta(pending.branchId, pending.kind);
    // A run-scope subscription replays the run's state, node runs, output and
    // any outstanding human turn, so subscribing after the trigger races
    // nothing (Section 7.2).
    _transport?.send(Envelopes.runsSubscribe(RunScope.run, runId));
    _dispatchNextTrigger();
  }

  void _handleRunState(Map<String, dynamic> message) {
    final event = RunStateEvent.fromWire(message);
    final meta = _runMeta[event.runId];
    if (meta != null) {
      onRunState?.call(meta.branchId, event.runId, meta.kind, event.status);
    }
    final pending = _pendingByRunId[event.runId];
    if (pending == null) {
      return;
    }
    switch (event.status) {
      case RunState.completed:
        _settleSuccess(pending);
        break;
      case RunState.failed:
      case RunState.cancelled:
        _reject(pending, errorToException(event.error));
        break;
      default:
        // `pending` / `running` / `paused` — and any unknown state the server
        // may add — update activity only. A suspended run keeps its status;
        // the human turn is signalled by `hitl.pending` plus the node run.
        break;
    }
  }

  void _handleNodeRunState(Map<String, dynamic> message) {
    final event = NodeRunEvent.fromWire(message);
    final meta = _runMeta[event.runId];
    if (meta == null) {
      return;
    }
    onNodeRunState?.call(meta.branchId, event.runId, meta.kind, event);
  }

  void _handleNodeOutput(Map<String, dynamic> message) {
    final chunk = NodeOutputChunk.fromWire(message);
    final meta = _runMeta[chunk.runId];
    if (meta == null) {
      return;
    }
    final key = _seqKey(chunk.runId, chunk.nodeRunId);
    final previous = _outputSeqByNodeRun[key];
    _outputSeqByNodeRun[key] =
        previous == null || chunk.seq > previous ? chunk.seq : previous;
    onNodeOutput?.call(meta.branchId, chunk.runId, meta.kind, chunk);
    if (previous != null && chunk.seq > previous + 1) {
      // One or more chunks were lost. Recovery is an active pull, not a wait.
      _pullRunSnapshot(chunk.runId);
    }
  }

  /// The output high-water mark is per node run *of a given run*, so the run id
  /// is part of the key: a node run id reused by a later run must not inherit
  /// the earlier run's mark and silence its gap detection.
  String _seqKey(String runId, String nodeRunId) => '$runId/$nodeRunId';

  void _pullRunSnapshot(String runId) {
    if (!_snapshotInFlight.add(runId)) {
      return;
    }
    _expectReply(_RequestKind.runSnapshot, runId: runId);
    _snapshotTimers[runId] = Timer(snapshotPullTimeout, () {
      _snapshotTimers.remove(runId);
      _snapshotInFlight.remove(runId);
      _claimReply(_RequestKind.runSnapshot, runId: runId);
    });
    _transport?.send(Envelopes.runsGet(projectId, runId));
  }

  /// Release the guard and timer of a terminated pull, whatever terminated it —
  /// a snapshot, a refusal, an unusable reply, or the bounded timeout. Anything
  /// left latched would silently disable recovery for the rest of the run.
  void _releaseSnapshotPull(String? runId) {
    if (runId == null) {
      return;
    }
    _snapshotInFlight.remove(runId);
    _snapshotTimers.remove(runId)?.cancel();
  }

  void _handleRunSnapshot(Map<String, dynamic> message) {
    final payload = (message['run'] as Map?)?.cast<String, dynamic>();
    if (payload == null) {
      // An unusable reply still answers the pull.
      final claimed = _claimReply(_RequestKind.runSnapshot);
      _releaseSnapshotPull(claimed?.runId);
      return;
    }
    final snapshot = RunSnapshot.fromWire(payload);
    _claimReply(_RequestKind.runSnapshot, runId: snapshot.runId);
    _releaseSnapshotPull(snapshot.runId);
    for (final nodeRun in snapshot.nodeRuns) {
      final highest = nodeRun.outputChunks.isEmpty
          ? null
          : nodeRun.outputChunks
              .map((chunk) => chunk.seq)
              .reduce((a, b) => a > b ? a : b);
      if (highest != null) {
        _outputSeqByNodeRun[_seqKey(snapshot.runId, nodeRun.nodeRunId)] =
            highest;
      }
    }
    final meta = _runMeta[snapshot.runId];
    if (meta != null) {
      onRunSnapshot?.call(meta.branchId, snapshot.runId, meta.kind, snapshot);
    }
    _settleFromSnapshot(snapshot);
  }

  /// The pulled snapshot is authoritative for the run's own status too, so it
  /// settles the pending write when the terminal `run_state_changed` was itself
  /// lost in the gap that provoked the pull — otherwise the optimistic overlay
  /// would stay applied for a run the server has already finished.
  void _settleFromSnapshot(RunSnapshot snapshot) {
    final pending = _pendingByRunId[snapshot.runId];
    if (pending == null || !snapshot.isTerminal) {
      // A still-running snapshot settles nothing.
      return;
    }
    switch (snapshot.status) {
      case RunState.completed:
        _settleSuccess(pending);
        break;
      case RunState.failed:
      case RunState.cancelled:
        _reject(pending, errorToException(snapshot.error));
        break;
      default:
        break;
    }
  }

  void _handleHitlPending(Map<String, dynamic> message) {
    final pending = HitlPending.fromWire(message);
    if (!_runMeta.containsKey(pending.runId)) {
      return;
    }
    final key = _turnKey(pending.runId, pending.nodeRunId, pending.turnIndex);
    // The server re-notifies an open turn, so the read is idempotent per turn:
    // a re-notification registers nothing while the read is still outstanding
    // (its timer is what marks the slot as held), or the outstanding queue
    // would accumulate entries that never resolve and each silently absorb a
    // later generic `error`. Nor is a turn already surfaced read a second time.
    // A read whose bound has since lapsed is retried here — that re-read is the
    // only thing that can recover a turn whose reply never came.
    final existing = _hitlByTurn[key];
    if (existing != null && (existing.surfaced || _hitlTimers.containsKey(key))) {
      return;
    }
    // Any chunks already assembled are kept, so a reply split across the
    // re-read still completes the same prompt.
    _hitlByTurn[key] = existing ?? _PendingHitl(pending);
    // Read the prompt: its text carries the decision options the engine
    // validates the answer against (Section 7.3).
    _expectReply(_RequestKind.hitlPrompt, runId: pending.runId, turnKey: key);
    _hitlTimers[key] = Timer(hitlPromptTimeout, () => _releaseHitlRead(key));
    _transport?.send(Envelopes.hitlGet(pending.runId, pending.nodeRunId));
  }

  /// Release a turn's outstanding-queue slot — the bound exists to stop a slow
  /// reply from absorbing a later generic `error`, and that is *all* it does.
  /// The turn being assembled is deliberately kept: `hitl.get` is only re-issued
  /// on a re-notification, so discarding the assembly here would drop a
  /// merely-late `hitl.get_chunk`. The timer's absence then marks the read as no
  /// longer outstanding, which is what lets the next `hitl.pending` re-read the
  /// turn instead of finding it latched. Releasing a second time (the bound
  /// fired, then the reply landed) claims nothing.
  void _releaseHitlRead(String key) {
    final timer = _hitlTimers.remove(key);
    if (timer == null) {
      return;
    }
    timer.cancel();
    _claimReply(_RequestKind.hitlPrompt, turnKey: key);
  }

  /// Forget a turn whose read was refused. The outstanding entry is *not*
  /// claimed here — the refusal handler already consumed it.
  void _dropHitlTurn(String? key) {
    if (key == null) {
      return;
    }
    _hitlTimers.remove(key)?.cancel();
    _hitlByTurn.remove(key);
  }

  void _handleHitlChunk(Map<String, dynamic> message) {
    final chunk = HitlPromptChunk.fromWire(message);
    final key = _turnKey(chunk.runId, chunk.nodeRunId, chunk.turnIndex);
    final turn = _hitlByTurn[key];
    if (turn == null) {
      return;
    }
    turn.chunks[chunk.index] = chunk.content;
    if (!chunk.isFinal || turn.surfaced) {
      // A turn is surfaced once, however many times its reply is delivered —
      // a re-read after the bound lapsed can duplicate the whole chunk run.
      return;
    }
    // The turn is retained (marked surfaced) rather than forgotten, so a
    // replayed `hitl.pending` for it neither re-reads nor re-prompts.
    turn.surfaced = true;
    _releaseHitlRead(key);
    final meta = _runMeta[chunk.runId];
    final handler = onHitl;
    if (meta == null || handler == null) {
      return;
    }
    final indices = turn.chunks.keys.toList()..sort();
    final prompt = [for (final index in indices) turn.chunks[index]!].join();
    handler(HitlInteraction._(
      this,
      HitlRequest(
        runId: chunk.runId,
        nodeRunId: chunk.nodeRunId,
        turnIndex: turn.pending.turnIndex,
        prompt: prompt,
        nodeLabel: turn.pending.nodeLabel ?? turn.pending.shortId,
      ),
      meta.branchId,
    ));
  }

  String _turnKey(String runId, String nodeRunId, int turnIndex) =>
      '$runId/$nodeRunId/$turnIndex';

  /// Answer an open human turn: record the reply, then close the turn so the
  /// blocked node reads it. Both verbs are required — an accept without a
  /// preceding message closes the turn with an empty answer (Section 7.3).
  void _answerHitl(HitlRequest request, String response) {
    final transport = _transport;
    if (transport == null) {
      return;
    }
    transport.send(Envelopes.hitlRespondMessage(
      request.runId,
      request.nodeRunId,
      request.turnIndex,
      response,
    ));
    transport.send(Envelopes.hitlRespondAccept(
      request.runId,
      request.nodeRunId,
      request.turnIndex,
    ));
  }

  void _settleSuccess(_PendingWrite pending) {
    if (settleMode == RunSettleMode.onCompleted || deltaObserver == null) {
      _resolve(pending);
      return;
    }
    if (pending.deltaObserved) {
      _resolve(pending);
      return;
    }
    pending.completed = true;
    pending.reBaselineTimer =
        Timer(reBaselineTimeout, () => _reBaselineAndResolve(pending));
  }

  Future<void> _reBaselineAndResolve(_PendingWrite pending) async {
    final observer = deltaObserver;
    if (observer != null) {
      try {
        await observer.resnapshot();
      } catch (error) {
        _lastError = error;
      }
    }
    _resolve(pending);
  }

  void _onBranchDelta(Set<String> branchIds) {
    for (final pending in List.of(_pendingByRunId.values)) {
      if (branchIds.any(pending.writes.contains)) {
        pending.deltaObserved = true;
        if (pending.completed) {
          _resolve(pending);
        }
      }
    }
  }

  void _resolve(_PendingWrite pending) {
    pending.reBaselineTimer?.cancel();
    _forget(pending);
    if (!pending.completer.isCompleted) {
      pending.completer.complete();
    }
  }

  void _reject(_PendingWrite pending, Object error) {
    pending.reBaselineTimer?.cancel();
    _forget(pending);
    if (!pending.completer.isCompleted) {
      pending.completer.completeError(error);
    }
  }

  void _forget(_PendingWrite pending) {
    final runId = pending.runId;
    if (runId == null) {
      return;
    }
    _pendingByRunId.remove(runId);
    // A settled run's output high-water marks are dead weight; dropping them
    // also keeps the map bounded by the runs still in flight.
    final prefix = '$runId/';
    _outputSeqByNodeRun.removeWhere((key, _) => key.startsWith(prefix));
  }

  Future<void> _onTransportDone() async {
    // A drop fails every in-flight write with a transport error (→ rollback);
    // the outcome is unknown, so the client reconnects and reconciles from
    // authoritative state rather than assuming success.
    _failAllPending(
      const ArtalizedTransportException('run transport closed before response'),
    );
    _handshake.fail(
      const ArtalizedTransportException('run transport closed during connect'),
    );
    final discovery = _discoveryPending;
    _discoveryPending = null;
    if (discovery != null && !discovery.isCompleted) {
      discovery.completeError(
        const ArtalizedTransportException(
            'run transport closed during pipeline discovery'),
      );
    }
    // Only an established connection reconnects. A drop during the initial
    // connect, after a user close, or after a terminal auth/version rejection is
    // owned by [start]'s caller and never retried in the background — otherwise a
    // rejected credential/major would be re-presented indefinitely.
    if (_closed || _terminal || !_connected) {
      return;
    }
    _connected = false;
    await _reconnect();
  }

  void _failAllPending(Object error) {
    final pending = <_PendingWrite>[
      ?_awaitingAck,
      ..._triggerQueue,
      ..._pendingByRunId.values,
    ];
    _awaitingAck = null;
    _ackTimer?.cancel();
    _ackTimer = null;
    // A reconnect replays nothing of the old connection's replies, so no
    // abandoned trigger survives the drop and the channel reopens.
    _staleReplyQuarantine?.cancel();
    _staleReplyQuarantine = null;
    _triggerQueue.clear();
    _pendingByRunId.clear();
    _outputSeqByNodeRun.clear();
    _snapshotInFlight.clear();
    for (final timer in _snapshotTimers.values) {
      timer.cancel();
    }
    _snapshotTimers.clear();
    _outstanding.clear();
    for (final timer in _hitlTimers.values) {
      timer.cancel();
    }
    _hitlTimers.clear();
    _hitlByTurn.clear();
    final settled = <Completer<void>>{};
    for (final entry in pending) {
      entry.reBaselineTimer?.cancel();
      if (settled.add(entry.completer) && !entry.completer.isCompleted) {
        entry.completer.completeError(error);
      }
    }
  }

  /// Release a connection that failed to establish so a later `onDone` cannot
  /// resurrect it: cancel the subscription and close the transport (including a
  /// half-open one whose peer refused the handshake without closing), and —
  /// for a terminal auth/version rejection — latch [_terminal] so the reconnect
  /// path is never entered with the same credential or incompatible major.
  Future<void> _teardownFailedConnection(Object error) async {
    _connected = false;
    _discoveryPending = null;
    if (_isTerminal(error)) {
      _terminal = true;
    }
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

  /// Reconnect after an established connection dropped. Retries stop on a
  /// terminal rejection or once [maxReconnectAttempts] is exhausted, surfacing
  /// the outcome via [onConnectionError]. This never throws, so it is safe as
  /// the discarded future of the `onDone` callback (no unhandled async error).
  Future<void> _reconnect() async {
    final staleSub = _messageSub;
    _messageSub = null;
    await staleSub?.cancel();
    while (!_closed && !_terminal) {
      await Future<void>.delayed(reconnectBackoff);
      if (_closed || _terminal) {
        return;
      }
      try {
        await _connect();
        _reconnectAttempts = 0;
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

  /// Tear down the run connection, failing any in-flight writes.
  Future<void> close() async {
    _closed = true;
    _connected = false;
    _deltaUnsub?.call();
    _deltaUnsub = null;
    _runMeta.clear();
    _pipelines.clear();
    _failAllPending(const ArtalizedTransportException('executor closed'));
    final subscription = _messageSub;
    _messageSub = null;
    final transport = _transport;
    _transport = null;
    await subscription?.cancel();
    await transport?.close();
  }
}

/// An open human turn surfaced to the client. The decision options are carried
/// in [HitlRequest.prompt]; the engine validates the answer against them and
/// re-prompts on a non-member value, so the client passes the human's text
/// through rather than deciding what is allowed (Section 7.3).
class HitlInteraction {
  HitlInteraction._(this._executor, this.request, this.branchId);

  final WebSocketGitExecutor _executor;
  final HitlRequest request;
  final String branchId;
  bool _responded = false;

  String get runId => request.runId;
  String get nodeRunId => request.nodeRunId;
  int get turnIndex => request.turnIndex;
  String get prompt => request.prompt;

  /// Answer the turn with [response] and close it. Ignored after the first
  /// answer — a turn is closed once.
  void respond(String response) {
    if (_responded) {
      return;
    }
    _responded = true;
    _executor._answerHitl(request, response);
  }

  /// Convenience for the conventional `proceed` answer.
  void proceed() => respond('proceed');

  /// Convenience for the conventional `abort` answer.
  void abort() => respond('abort');
}

/// The request families whose replies share the connection and carry no
/// correlation id, so a generic `error` must be attributed by send order.
enum _RequestKind { discovery, trigger, runSnapshot, hitlPrompt }

/// One request awaiting its reply, with the run it concerns where it has one
/// and, for a prompt read, the human turn it reads.
class _OutstandingRequest {
  const _OutstandingRequest(this.kind, {this.runId, this.turnKey});
  final _RequestKind kind;
  final String? runId;
  final String? turnKey;
}

/// Persistent per-run correlation for the presentational activity path.
class _RunMeta {
  const _RunMeta(this.branchId, this.kind);
  final String branchId;
  final String kind;
}

/// A human turn being read: its prompt chunks as they are assembled, and
/// whether the assembled prompt has already been surfaced to the client.
class _PendingHitl {
  _PendingHitl(this.pending);
  final HitlPending pending;
  final Map<int, String> chunks = {};

  /// Set once the assembled prompt has been handed to the [HitlHandler]. The
  /// turn is retained afterwards so neither a replayed notification nor a
  /// duplicated reply can surface it twice.
  bool surfaced = false;
}

class _PendingWrite {
  _PendingWrite({
    required this.branchId,
    required this.kind,
    required this.pipelineId,
    required this.completer,
    required this.writes,
    required this.inputs,
  });

  /// The branches whose change shows that the write has landed.
  final Set<String> writes;
  final Map<String, String> Function() inputs;

  final String branchId;
  final String kind;
  final String pipelineId;
  final Completer<void> completer;
  String? runId;

  /// Settle-on-delta bookkeeping: whether `completed` has arrived and whether
  /// the correlated branch delta has landed in the read model.
  bool completed = false;
  bool deltaObserved = false;
  Timer? reBaselineTimer;
}
