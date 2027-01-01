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
import 'protocol.dart';
import 'transport.dart';

/// The authentication decision the fake applies to an `auth` handshake.
/// [invalidCredential] answers `auth_error` / `invalid_addon_credential` —
/// the published terminal unauthorized outcome for an unknown or revoked
/// registration-issued credential. [authUnavailable] answers `auth_error` /
/// `addon_auth_unavailable`, the refusal a server whose connection
/// authentication is `none` gives before the credential is ever resolved.
enum AuthOutcome { accept, invalidCredential, authUnavailable }

/// How the fake answers a `trigger_pipeline`. [accept] acknowledges with a
/// `pipeline_triggered` carrying the `run_id`; every other outcome answers the
/// one generic `error` frame the delivered verb family uses — [invalidInput] as
/// the declared-input refusal that creates no run, [refused] and [version] as
/// their taxonomy codes, [notAuthorized] as the published per-request grant
/// denial (`reason: capability_not_granted`) — except [transport], which is a
/// connection drop (the outcome is unknown to the client).
enum TriggerOutcome {
  accept,
  invalidInput,
  refused,
  notAuthorized,
  transport,
  version,
}

/// The cross-stream ordering knob (Section 7.2). Nothing in the contract orders
/// the truth-moving `pack.update` frame against the terminal `completed` run
/// state, so both orderings are kept as knobs: [deltaBeforeCompleted] lets a
/// settle-on-completed client settle without flicker, and
/// [completedBeforeDelta] is the ordering that makes the settle-on-delta
/// fallback the guarantee.
enum RunDeltaOrdering { deltaBeforeCompleted, completedBeforeDelta }

/// A node run of a supervised run: its identity, its status and its append-only
/// output chunks.
class _NodeRun {
  _NodeRun(this.nodeRunId, this.shortId, this.nodeName);

  final String nodeRunId;
  String? shortId;
  String? nodeName;
  String status = NodeRunStatus.running;
  int nextSeq = 0;
  final List<Map<String, dynamic>> chunks = [];
}

/// A supervised run the fake is driving, keyed by its `runId` and correlated to
/// the branch and the pipeline kind the client triggered.
class _Run {
  _Run(this.runId, this.branchId, this.kind, this.pipelineId,
      {this.cleanedUp = const []});

  final String runId;
  final String branchId;
  final String kind;
  final String pipelineId;

  /// The branches that a clean-up was asked to delete.
  final List<String> cleanedUp;
  String state = RunState.pending;
  String? failureReason;
  String? failureKind;
  final Map<String, _NodeRun> nodeRuns = {};
  final List<_NodeRun> nodeRunOrder = [];

  /// The node run holding an open human turn, its prompt, and the turn index.
  String? hitlNodeRunId;
  String hitlPrompt = '';
  String? hitlLabel;
  String? hitlAnswer;
  int hitlTurnIndex = 0;
}

/// The branch-type table the fake serves from its `config` capability, in the
/// pack's own wire shape (the packaged `topology.json` verbatim). It is server
/// data here, not client configuration: a test that alters a `match` pattern
/// copies this and serves the altered table, exactly as a redeployed pack
/// would.
const List<Map<String, dynamic>> demoTypeTable = [
  {
    'id': 'master',
    'label': 'Trunk',
    'match': r'^(master|main)$',
    'upstream': null,
    'strategy': null,
  },
  {
    'id': 'develop',
    'label': 'Integration',
    'match': r'^develop$',
    'upstream': 'master',
    'strategy': 'merge',
  },
  {
    'id': 'milestone',
    'label': 'Milestone',
    'match': r'^milestone/',
    'upstream': 'develop',
    'strategy': 'merge',
  },
  {
    'id': 'task',
    'label': 'Task',
    'match': r'^task/',
    'upstream': {
      'rule': 'nearest-ancestor',
      'among': 'milestone',
      'fallback': 'develop',
    },
    'strategy': 'squash',
  },
  {
    'id': 'release',
    'label': 'Release',
    'match': r'^release/',
    'upstream': 'master',
    'strategy': 'merge',
  },
  {
    'id': 'hotfix',
    'label': 'Hotfix',
    'match': r'^hotfix/',
    'upstream': 'master',
    'strategy': 'merge',
  },
];

/// In-process stand-in for the Artalized public socket. It speaks the
/// published envelopes — pre-authentication discovery via [discovery], the
/// `auth` / `auth_ok` / `auth_error` handshake, `pack.query.result`, and the
/// `pack.subscribed` acknowledgement followed by `pack.update` frames — over an
/// [ArtalizedTransport], so the WebSocket read binding runs end-to-end with no
/// live server. Two knobs drive the negotiation paths the contract fixes: an
/// [advertisedApiVersion] (served by discovery; accept vs. fail-closed version
/// mismatch before any socket opens) and an [authOutcome] (accept vs. the
/// terminal `invalid_addon_credential` rejection).
///
/// The graph data is plain server-side state. [FakeArtalizedSocket.demo] seeds
/// it from a [MockGitProvider] purely as the server's data source — the client
/// read model never touches the mock; it reads over the wire.
class FakeArtalizedSocket {
  FakeArtalizedSocket({
    required List<Branch> branches,
    required this.commits,
    required this.config,
    this.advertisedApiVersion = kArtalizedApiBaseline,
    this.authOutcome = AuthOutcome.accept,
  })  : _branches = {for (final branch in branches) branch.id: branch},
        _order = [for (final branch in branches) branch.id];

  /// Seed the fake from the in-memory demo graph. The [MockGitProvider] is the
  /// server's data source only; nothing here is served to the client except
  /// over the wire envelopes.
  factory FakeArtalizedSocket.demo({
    String advertisedApiVersion = kArtalizedApiBaseline,
    AuthOutcome authOutcome = AuthOutcome.accept,
  }) {
    final mock = MockGitProvider();
    final branches = mock.getGraph().branches;
    final commits = <String, List<Commit>>{
      for (final branch in branches) branch.id: mock.getCommits(branch.id),
    };
    final config = mock.getConfig();
    return FakeArtalizedSocket(
      branches: branches,
      commits: commits,
      config: {
        'repoLabel': config.repoLabel,
        'root': config.root,
        'strategyLabels': config.strategyLabels,
        'types': demoTypeTable,
        'fallbackType': 'task',
      },
      advertisedApiVersion: advertisedApiVersion,
      authOutcome: authOutcome,
    );
  }

  /// Advertised by the pre-authentication [discovery] document. A major
  /// differing from the client's pin drives the fail-closed path before any
  /// socket opens.
  String advertisedApiVersion;

  /// Whether `auth` is accepted (`auth_ok`) or rejected with the terminal
  /// `auth_error` / `invalid_addon_credential`.
  AuthOutcome authOutcome;

  /// How a `trigger_pipeline` is answered (accept vs. the error paths).
  TriggerOutcome triggerOutcome = TriggerOutcome.accept;

  /// When true, every `pack.query` is denied with the published per-request
  /// grant denial (`error` / `not_authorized`), modeling a registered add-on
  /// whose `read` capability has not been granted (deny-by-default).
  bool denyPackQueries = false;

  /// When true, `pack.subscribe` is refused with `capability_not_declared`,
  /// modeling an installed pack that no longer declares the live capability.
  /// The three `query` capabilities still resolve, so the baseline succeeds and
  /// only the live feed is lost.
  bool denySubscribe = false;

  /// When true, only `pack.subscribe` is denied with the published per-request
  /// grant denial (`error` / `not_authorized`), modeling an add-on granted the
  /// read capabilities but not the live one. The denial names the *grant*
  /// capability rather than the pack capability, and arrives when no query is
  /// in flight, so it is the case a refusal has no completer to reject.
  bool denySubscribeGrant = false;

  /// The most recent `not_authorized` denial frame emitted on either the read
  /// or the write path, so a test can pin the published denial's key set rather
  /// than assume it. Both paths emit the same shape.
  Map<String, dynamic>? lastDenial;

  /// Capabilities whose `pack.query.result` is emitted without a `result`
  /// object, modeling a partially-implemented or buggy handler.
  final Set<String> malformedResultCapabilities = {};

  /// When true, an `integrate` run deletes its target branch from server truth
  /// after landing it — the normal outcome of the product's supervised
  /// integrate, and the case where the pushed frame reports a branch by its
  /// absence rather than by a changed field.
  bool integrateDeletesBranch = false;

  /// The pre-authentication discovery seam for this fake server: serves the
  /// published `GET /api` document derived from [advertisedApiVersion], with
  /// no HTTP and no network.
  ArtalizedDiscovery get discovery => _FakeDiscovery(this);

  /// The cross-stream ordering the run engine emits truth deltas relative to the
  /// terminal `completed` run state.
  RunDeltaOrdering runOrdering = RunDeltaOrdering.deltaBeforeCompleted;

  /// The decision options the escalation node's prompt advertises. The engine
  /// validates a human's answer against the options carried in the prompt text
  /// and re-prompts on a non-member value rather than passing it downstream.
  Set<String> hitlOptions = {'proceed', 'abort'};

  /// Whether a `completed` run also pushes the truth-moving `pack.update`
  /// frame. Set false to model a lost/absent delta, which strands a
  /// settle-on-delta client's overlay until its bounded re-baseline fires.
  /// Server truth still moves either way.
  bool emitSuccessDelta = true;

  /// When true, an accepted `trigger_pipeline` is automatically driven to
  /// completion in the background: a `running` transition, a streamed arc of
  /// node runs with their output, and a terminal `completed` run state. This is
  /// what makes the live app exercise the activity view end-to-end with no
  /// server (AC-004). Off by default so tests drive runs deterministically.
  bool autoDriveRuns = false;

  /// Delay between successive auto-drive steps.
  Duration autoDriveStep = const Duration(milliseconds: 650);

  final List<Timer> _autoDriveTimers = [];

  /// Per-branch commit lists served by the `commits` capability.
  final Map<String, List<Commit>> commits;

  /// The opaque config payload served by the `config` capability.
  final Map<String, dynamic> config;

  /// The workspace every capability request must address. A request naming a
  /// different one is refused with `not_found`, exactly as the server refuses
  /// an unknown project.
  final String projectId = 'proj-branch-atlas';

  final Map<String, Branch> _branches;
  final List<String> _order;

  _FakeConnection? _active;

  // Connection roles. The graph connection carries `pack.*`; the runs connection
  // carries `runs.*`. With a single connection both point at it; with a split
  // read/write client each points at its own connection, so a truth delta lands
  // on the read connection while the run event lands on the write connection.
  _FakeConnection? _graphConn;
  _FakeConnection? _runsConn;

  int _runCounter = 0;
  final Set<String> _subscribedRuns = {};
  final Map<String, _Run> _runsById = {};
  final Map<String, _Run> _latestRunByBranch = {};

  /// Open a new connection. Passed as the [ArtalizedTransportFactory] to the
  /// provider, so a reconnect after [drop] transparently opens a fresh one.
  ArtalizedTransport connect() {
    final connection = _FakeConnection(this);
    _active = connection;
    return connection;
  }

  /// Drop the active connection (simulated transport loss). The provider's
  /// stream sees `onDone` and reconnects.
  void drop() {
    _active?._close();
    _active = null;
  }

  /// Cancel any pending auto-drive steps (e.g. on teardown) so no `runs.*` event
  /// is emitted after the caller is done.
  void cancelAutoDrive() {
    for (final timer in _autoDriveTimers) {
      timer.cancel();
    }
    _autoDriveTimers.clear();
  }

  /// Mutate a branch's counts and push the refreshed capability result on the
  /// live subscription.
  void emitDelta(String branchId, {int? ahead, int? behind}) {
    final current = _branches[branchId];
    if (current == null) {
      return;
    }
    final updated = current.copyWith(
      ahead: ahead ?? current.ahead,
      behind: behind ?? current.behind,
    );
    _branches[branchId] = updated;
    _pushCapabilityUpdate();
  }

  /// Redeploy the pack's topology configuration: adopt [types] as the served
  /// type table and re-derive every branch record from it, exactly as a pack
  /// installed with an edited `topology.json` would serve them. Nothing is
  /// pushed — the new truth is picked up by the next baseline, which is when a
  /// redeployed pack's rules take effect.
  ///
  /// A type whose `upstream` is a structured rule keeps the seeded parent: the
  /// fake holds no commit history to run `nearest-ancestor` against.
  void applyTopology(List<Map<String, dynamic>> types, {String? fallbackType}) {
    config['types'] = types;
    config['fallbackType'] = fallbackType;
    final idByName = {
      for (final id in _order) _branches[id]!.name: id,
    };
    for (final id in _order) {
      final branch = _branches[id]!;
      final type = _typeFor(branch.name, types, fallbackType);
      branch.type = type['id'] as String;
      branch.strategy = type['strategy'] as String?;
      branch.parentId = _parentIdFor(branch, type, idByName);
    }
  }

  Map<String, dynamic> _typeFor(
    String name,
    List<Map<String, dynamic>> types,
    String? fallbackType,
  ) {
    for (final type in types) {
      // The real pack derives topology with Python `re`, whose dialect is wider
      // than Dart's. A pattern this fake cannot compile stands for one the
      // server accepts and this process cannot — it simply matches nothing
      // here, which is what lets a test serve such a pattern at all.
      RegExp compiled;
      try {
        compiled = RegExp(type['match'] as String);
      } catch (_) {
        continue;
      }
      if (compiled.hasMatch(name)) {
        return type;
      }
    }
    return types.firstWhere(
      (type) => type['id'] == fallbackType,
      orElse: () => types.last,
    );
  }

  String? _parentIdFor(
    Branch branch,
    Map<String, dynamic> type,
    Map<String, String> idByName,
  ) {
    final upstream = type['upstream'];
    if (upstream is! String) {
      return upstream == null ? null : branch.parentId;
    }
    final resolved = idByName[upstream];
    if (resolved != null) {
      return resolved;
    }
    final root = idByName[config['root']];
    return root == branch.id ? null : root;
  }

  /// Emit an arbitrary frame on the graph connection, for exercising the
  /// client's tolerance of malformed or unknown pushed frames.
  void pushRawFrame(Map<String, dynamic> frame) {
    (_graphConn ?? _active)?._emit(frame);
  }

  /// Delete a branch from server truth and push the refreshed capability result.
  /// The frame reports the deletion only by omitting the branch.
  void removeBranch(String branchId) {
    if (_branches.remove(branchId) == null) {
      return;
    }
    _order.remove(branchId);
    _pushCapabilityUpdate();
  }

  /// Push a `pack.update` on the live graph capability without regard to
  /// whether a subscription was ever established. This is the stray frame a
  /// client that wrongly believes itself subscribed would accept as
  /// authoritative, and is the only way to observe from outside that a refused
  /// subscription left no live feed registered.
  void pushStrayGraphUpdate() {
    (_graphConn ?? _active)?._emitGraphUpdate(PackCapability.graphLive);
  }

  // ---- run engine (write path) --------------------------------------------

  /// The registration ids the fake minted for the pack's pipelines when it
  /// "installed" it. The client learns them only through `list_pipelines`.
  final Map<String, String> pipelineIds = {
    PipelineKind.integrate: 'ab42506b-446a-47f9-b653-c401c92a126e',
    PipelineKind.update: '81750a06-abcd-4e51-8895-1d8aab72c0e3',
    PipelineKind.cleanUp: 'c0a80101-7d1f-4c5e-9a53-6f2b8f3f5a10',
  };

  /// A registration from another pack, served alongside the pack's own so
  /// discovery has to match on provenance and pack address rather than on a
  /// name or on position.
  final PipelineRegistration foreignPipeline = const PipelineRegistration(
    id: 'ff000000-0000-4000-8000-000000000000',
    name: 'integrate',
    pipelineConfig: 'other-pack:pipelines/integrate.yaml',
    pack: 'someone-else/other-pack',
  );

  /// The `pipelines_list` payload this project reports.
  List<Map<String, dynamic>> pipelineRegistrations() => [
        foreignPipeline.toWire(),
        for (final kind in pipelineIds.keys)
          PipelineRegistration(
            id: pipelineIds[kind]!,
            name: kind,
            pipelineConfig: '$kBranchOpsPipelineAddressPrefix$kind.yaml',
            pack: kBranchOpsPipelinePack,
          ).toWire(),
      ];

  /// The most recent run id triggered for [branchId], or null.
  String? latestRunId(String branchId) => _latestRunByBranch[branchId]?.runId;

  /// Emit a non-terminal `run_state_changed` for the branch's latest run.
  void emitRunning(String branchId) => _driveState(branchId, RunState.running);

  /// Emit a non-terminal `pending` transition for the branch's latest run.
  void emitPending(String branchId) => _driveState(branchId, RunState.pending);

  /// Emit a non-terminal `paused` transition for the branch's latest run.
  void emitPaused(String branchId) => _driveState(branchId, RunState.paused);

  /// Drive the branch's latest run to a terminal `completed`, moving server
  /// truth (the authoritative pipeline effect) and emitting the truth delta
  /// relative to `completed` per [runOrdering].
  void completeRun(String branchId) {
    final run = _latestRunByBranch[branchId];
    if (run == null) {
      return;
    }
    _complete(run);
  }

  /// Drive the branch's latest run to a terminal `failed`. Truth is not moved
  /// (the write never landed); the reason names the node that stopped it.
  void failRun(String branchId, String failureReason,
      {String failureKind = 'node_failure'}) {
    final run = _latestRunByBranch[branchId];
    if (run == null) {
      return;
    }
    _emitRunState(run, RunState.failed,
        failureReason: failureReason, failureKind: failureKind);
  }

  /// Drive the branch's latest run to a terminal `cancelled`.
  void cancelRun(String branchId, String failureReason) {
    final run = _latestRunByBranch[branchId];
    if (run == null) {
      return;
    }
    _emitRunState(run, RunState.cancelled,
        failureReason: failureReason, failureKind: 'cancelled');
  }

  void _driveState(String branchId, String state) {
    final run = _latestRunByBranch[branchId];
    if (run == null) {
      return;
    }
    _emitRunState(run, state);
  }

  // ---- node runs and streamed output (Section 7.5) -------------------------

  /// Emit a `node_run_state_changed` for the branch's latest run. The node run
  /// is created on first mention; a later call transitions the same one.
  void emitNodeRun(
    String branchId,
    String nodeRunId,
    String status, {
    String? shortId,
    String? nodeName,
  }) {
    final run = _latestRunByBranch[branchId];
    if (run == null) {
      return;
    }
    _emitNodeRunForRun(run, nodeRunId, status,
        shortId: shortId, nodeName: nodeName);
  }

  /// Append a `node.output_chunk` to a node run of the branch's latest run,
  /// taking the next per-node-run `seq`.
  void emitOutput(String branchId, String nodeRunId, String content,
      {String stream = 'stdout'}) {
    final run = _latestRunByBranch[branchId];
    final nodeRun = run?.nodeRuns[nodeRunId];
    if (run == null || nodeRun == null) {
      return;
    }
    _emitOutputForRun(run, nodeRun, content, stream: stream);
  }

  /// Simulate one or more dropped `node.output_chunk` frames by advancing a node
  /// run's `seq` without emitting: the next chunk carries a non-contiguous seq,
  /// which is what makes the client pull a `runs.get` snapshot. The skipped
  /// chunks are still recorded server-side, so the snapshot carries them.
  /// Test-only.
  void dropOutputChunks(String branchId, String nodeRunId, [int count = 1]) {
    final run = _latestRunByBranch[branchId];
    final nodeRun = run?.nodeRuns[nodeRunId];
    if (nodeRun == null) {
      return;
    }
    for (var i = 0; i < count; i++) {
      nodeRun.chunks.add({
        'seq': nodeRun.nextSeq++,
        'content': 'lost chunk ${nodeRun.chunks.length}',
        'stream': 'stdout',
      });
    }
  }

  /// Escalate the branch's latest run: the interactive node's node run turns
  /// `hitl_needed` and a `hitl.pending` frame is pushed. The run row keeps the
  /// status it had — the delivered vocabulary has no run-level human-turn state
  /// (Section 7.3).
  void requestHitl(
    String branchId,
    String prompt, {
    String nodeRunId = 'node-run-escalate',
    String shortId = 'escalate',
    String nodeLabel = 'Human decision required',
  }) {
    final run = _latestRunByBranch[branchId];
    if (run == null) {
      return;
    }
    _emitNodeRunForRun(run, nodeRunId, NodeRunStatus.hitlNeeded,
        shortId: shortId, nodeName: nodeLabel);
    run.hitlNodeRunId = nodeRunId;
    run.hitlPrompt = prompt;
    run.hitlLabel = nodeLabel;
    _emitHitlPending(run);
  }

  /// Emit the canned demo arc for the branch's latest run: the pack's four
  /// autonomous node runs, each streaming output and completing. Does NOT emit
  /// the terminal run state; call [completeRun] / [failRun] / [cancelRun].
  void emitDemoProgress(String branchId) {
    final run = _latestRunByBranch[branchId];
    if (run == null) {
      return;
    }
    for (final step in _demoArc(run)) {
      step();
    }
  }

  /// The demo arc as discrete steps, so the auto-drive can space them over time
  /// and [emitDemoProgress] can run them all at once.
  List<void Function()> _demoArc(_Run run) {
    // A node run id identifies one node run of one run, so the arc mints ids
    // scoped to the run rather than reusing fixed ones across runs — the
    // invariant the server provides and the client's gap detection keys on.
    String id(String shortId) => 'nr-${run.runId}-$shortId';

    void node(String shortId, String name, String status) {
      _emitNodeRunForRun(run, id(shortId), status,
          shortId: shortId, nodeName: name);
    }

    void output(String shortId, String content) {
      final nodeRun = run.nodeRuns[id(shortId)];
      if (nodeRun == null) {
        return;
      }
      _emitOutputForRun(run, nodeRun, content);
    }

    return [
      () => node('precheck', 'Resolve operation', NodeRunStatus.running),
      () => output('precheck', 'Resolving ${run.kind} for ${run.branchId}'),
      () => node('precheck', 'Resolve operation', NodeRunStatus.completed),
      () => node('tests', 'Repository tests', NodeRunStatus.running),
      () => output('tests', 'Running the repository test suite...'),
      () => output('tests', 'All tests passed'),
      () => node('tests', 'Repository tests', NodeRunStatus.completed),
      () => node('review', 'AI review', NodeRunStatus.running),
      () => output('review', 'Reviewing the resolved integration...'),
      () => output('review', 'No blocking conflicts detected'),
      () => node('review', 'AI review', NodeRunStatus.completed),
      () => node('gate', 'Confidence gate', NodeRunStatus.completed),
    ];
  }

  void _scheduleAutoDrive(_Run run) {
    final steps = <void Function()>[
      () => _emitRunState(run, RunState.running),
      ..._demoArc(run),
      () => _complete(run),
    ];
    for (var i = 0; i < steps.length; i++) {
      final step = steps[i];
      _autoDriveTimers.add(Timer(autoDriveStep * (i + 1), step));
    }
  }

  void _emitNodeRunForRun(
    _Run run,
    String nodeRunId,
    String status, {
    String? shortId,
    String? nodeName,
  }) {
    final nodeRun = run.nodeRuns.putIfAbsent(nodeRunId, () {
      final created = _NodeRun(nodeRunId, shortId, nodeName);
      run.nodeRunOrder.add(created);
      return created;
    });
    nodeRun.status = status;
    nodeRun.shortId = shortId ?? nodeRun.shortId;
    nodeRun.nodeName = nodeName ?? nodeRun.nodeName;
    _emitRunFrame(
      run,
      NodeRunEvent(
        runId: run.runId,
        nodeRunId: nodeRunId,
        status: status,
        nodeId: nodeRun.shortId,
        shortId: nodeRun.shortId,
        nodeName: nodeRun.nodeName,
      ).toWire(),
    );
  }

  void _emitOutputForRun(_Run run, _NodeRun nodeRun, String content,
      {String stream = 'stdout'}) {
    final seq = nodeRun.nextSeq++;
    nodeRun.chunks.add({'seq': seq, 'content': content, 'stream': stream});
    _emitRunFrame(
      run,
      NodeOutputChunk(
        runId: run.runId,
        nodeRunId: nodeRun.nodeRunId,
        seq: seq,
        content: content,
        stream: stream,
        nodeId: nodeRun.shortId,
      ).toWire(),
    );
  }

  void _emitHitlPending(_Run run) {
    final nodeRunId = run.hitlNodeRunId;
    if (nodeRunId == null) {
      return;
    }
    _emitRunFrame(
      run,
      HitlPending(
        runId: run.runId,
        nodeRunId: nodeRunId,
        turnIndex: run.hitlTurnIndex,
        nodeId: run.nodeRuns[nodeRunId]?.shortId,
        shortId: run.nodeRuns[nodeRunId]?.shortId,
        nodeLabel: run.hitlLabel,
      ).toWire(),
    );
  }

  /// The run row plus its node runs and accumulated output, as `runs.get`
  /// answers it.
  Map<String, dynamic> _runSnapshot(_Run run) => RunSnapshot(
        runId: run.runId,
        status: run.state,
        failureReason: run.failureReason,
        failureKind: run.failureKind,
        nodeRuns: [
          for (final nodeRun in run.nodeRunOrder)
            NodeRunSnapshot(
              nodeRunId: nodeRun.nodeRunId,
              status: nodeRun.status,
              nodeId: nodeRun.shortId,
              shortId: nodeRun.shortId,
              nodeName: nodeRun.nodeName,
              outputChunks: [
                for (final chunk in nodeRun.chunks)
                  NodeOutputChunk(
                    runId: run.runId,
                    nodeRunId: nodeRun.nodeRunId,
                    seq: chunk['seq'] as int,
                    content: chunk['content'] as String,
                    stream: chunk['stream'] as String?,
                  ),
              ],
            ),
        ],
      ).toWire();

  void _handleListPipelines(_FakeConnection conn, Map<String, dynamic> message) {
    if (message['project_id'] != projectId) {
      conn._emit({
        'type': Verbs.error,
        'code': PackErrorCode.notFound,
        'message': "Project not found: ${message['project_id']}",
      });
      return;
    }
    conn._emit({
      'type': Verbs.pipelinesList,
      'pipelines': pipelineRegistrations(),
    });
  }

  void _handleTrigger(_FakeConnection conn, Map<String, dynamic> message) {
    final pipelineId = message['pipeline_id'] as String?;
    final inputs = (message['inputs'] as Map?)?.cast<String, dynamic>();
    final cleanedUp = inputs?['branches'] as String?;
    final branchId = cleanedUp != null
        ? kMergedBranches
        : inputs?['branch_id'] as String?;
    // The declared-input refusal is evaluated before any run row exists, so a
    // trigger missing the pipeline's declared input creates nothing.
    if (branchId == null || triggerOutcome == TriggerOutcome.invalidInput) {
      conn._emit({
        'type': Verbs.error,
        'code': RequestErrorCode.invalidInput,
        'message': "Missing required input: 'branch_id'",
      });
      return;
    }
    String? kind;
    for (final entry in pipelineIds.entries) {
      if (entry.value == pipelineId) {
        kind = entry.key;
        break;
      }
    }
    if (kind == null) {
      conn._emit({
        'type': Verbs.error,
        'code': PackErrorCode.notFound,
        'message': 'Pipeline not found: $pipelineId',
      });
      return;
    }
    switch (triggerOutcome) {
      case TriggerOutcome.accept:
        _runCounter++;
        final run = _Run('run-$_runCounter', branchId, kind, pipelineId!,
            cleanedUp: cleanedUp?.split(' ') ?? const []);
        _runsById[run.runId] = run;
        _latestRunByBranch[branchId] = run;
        conn._emit({
          'type': Verbs.pipelineTriggered,
          'pipeline_id': pipelineId,
          'run_id': run.runId,
        });
        if (autoDriveRuns) {
          _scheduleAutoDrive(run);
        }
        break;
      case TriggerOutcome.refused:
        conn._emit({
          'type': Verbs.error,
          'code': 'capability_denied',
          'message': 'integrate not granted for add-on',
        });
        break;
      case TriggerOutcome.notAuthorized:
        // The published denial is evaluated before any capability is resolved,
        // so it names the *grant* capability and carries nothing identifying
        // the refused verb — the same shape the read path emits.
        final denial = <String, dynamic>{
          'type': Verbs.error,
          'code': RequestErrorCode.notAuthorized,
          'reason': 'capability_not_granted',
          'message': "'trigger_pipeline' requires the 'trigger' capability on "
              "'*', which this add-on has not been granted",
          'capability': 'trigger',
          'scope': '*',
        };
        lastDenial = denial;
        conn._emit(denial);
        break;
      case TriggerOutcome.version:
        conn._emit({
          'type': Verbs.error,
          'code': 'version_mismatch',
          'message': 'peer speaks an incompatible major',
        });
        break;
      case TriggerOutcome.invalidInput:
        // Answered above, before any run row exists.
        break;
      case TriggerOutcome.transport:
        // The message did not complete due to connection loss; outcome unknown.
        conn._close();
        break;
    }
  }

  /// A scoped subscription. A run-scope join replays the run's current state,
  /// its node runs, its persisted output and any outstanding human turn, so a
  /// client that subscribes after triggering loses nothing (Section 7.2).
  void _handleRunsSubscribe(_FakeConnection conn, Map<String, dynamic> message) {
    final scope = message['scope'] as String?;
    final scopeId = message['scope_id'] as String?;
    if (scope == null || scopeId == null) {
      conn._emit({
        'type': Verbs.error,
        'code': PackErrorCode.missingField,
        'message': 'runs.subscribe requires scope and scope_id',
      });
      return;
    }
    _runsConn = conn;
    _subscribedRuns.add(scopeId);
    conn._emit({
      'type': Verbs.runsSubscribed,
      'scope': scope,
      'scope_id': scopeId,
    });
    final run = scope == RunScope.run ? _runsById[scopeId] : null;
    if (run == null) {
      return;
    }
    _replay(run);
  }

  void _replay(_Run run) {
    _emitRunFrame(
      run,
      RunStateEvent(runId: run.runId, status: run.state).toWire(),
    );
    for (final nodeRun in run.nodeRunOrder) {
      _emitRunFrame(
        run,
        NodeRunEvent(
          runId: run.runId,
          nodeRunId: nodeRun.nodeRunId,
          status: nodeRun.status,
          nodeId: nodeRun.shortId,
          shortId: nodeRun.shortId,
          nodeName: nodeRun.nodeName,
        ).toWire(),
      );
      for (final chunk in nodeRun.chunks) {
        _emitRunFrame(
          run,
          NodeOutputChunk(
            runId: run.runId,
            nodeRunId: nodeRun.nodeRunId,
            seq: chunk['seq'] as int,
            content: chunk['content'] as String,
            stream: chunk['stream'] as String?,
          ).toWire(),
        );
      }
    }
    if (run.hitlNodeRunId != null) {
      _emitHitlPending(run);
    }
  }

  void _handleRunsGet(_FakeConnection conn, Map<String, dynamic> message) {
    final run = _runsById[message['run_id'] as String?];
    if (run == null) {
      conn._emit({
        'type': Verbs.error,
        'code': PackErrorCode.notFound,
        'message': "Run not found: ${message['run_id']}",
      });
      return;
    }
    conn._emit({'type': Verbs.run, 'run': _runSnapshot(run)});
  }

  /// Return the open prompt as a single `hitl.get_chunk`. The decision options
  /// are part of the prompt text; there is no options array on the wire.
  void _handleHitlGet(_FakeConnection conn, Map<String, dynamic> message) {
    final run = _runsById[message['run_id'] as String?];
    final nodeRunId = message['node_run_id'] as String?;
    if (run == null || run.hitlNodeRunId != nodeRunId) {
      conn._emit({
        'type': Verbs.error,
        'code': PackErrorCode.notFound,
        'message': 'No open human turn for $nodeRunId',
      });
      return;
    }
    conn._emit(HitlPromptChunk(
      runId: run.runId,
      nodeRunId: nodeRunId!,
      index: 0,
      content: run.hitlPrompt,
      turnIndex: run.hitlTurnIndex,
      isFinal: true,
    ).toWire());
  }

  void _handleHitlMessage(_FakeConnection conn, Map<String, dynamic> message) {
    final run = _runsById[message['run_id'] as String?];
    if (run == null) {
      return;
    }
    run.hitlAnswer = message['response'] as String?;
    conn._emit({
      'type': Verbs.hitlRespondMessageOk,
      'run_id': run.runId,
      'node_run_id': message['node_run_id'],
      'turn_index': message['turn_index'],
    });
  }

  /// Close the turn: the node run returns to `running` and the pipeline resumes.
  /// An `abort` answer routes to the abort node and fails the run; anything else
  /// lets the integration run and the run completes. A non-member answer is
  /// re-prompted rather than passed downstream, exactly as the engine does.
  void _handleHitlAccept(_FakeConnection conn, Map<String, dynamic> message) {
    final run = _runsById[message['run_id'] as String?];
    if (run == null) {
      return;
    }
    conn._emit({
      'type': Verbs.hitlRespondAcceptOk,
      'run_id': run.runId,
      'node_run_id': message['node_run_id'],
      'turn_index': message['turn_index'],
    });
    final answer = run.hitlAnswer ?? '';
    final nodeRunId = run.hitlNodeRunId;
    if (!hitlOptions.contains(answer)) {
      run.hitlTurnIndex++;
      _emitHitlPending(run);
      return;
    }
    run.hitlNodeRunId = null;
    if (nodeRunId != null) {
      _emitNodeRunForRun(run, nodeRunId, NodeRunStatus.completed);
    }
    if (answer == 'abort') {
      _emitRunState(run, RunState.failed,
          failureReason: "aborted: the human answered 'abort'",
          failureKind: 'node_failure');
      return;
    }
    _complete(run);
  }

  void _complete(_Run run) {
    final changed = _applyPipelineEffect(run);
    void emitDeltas() {
      if (!emitSuccessDelta) {
        return;
      }
      if (changed.isNotEmpty) {
        _pushCapabilityUpdate();
      }
    }

    void emitCompleted() => _emitRunState(run, RunState.completed);

    if (runOrdering == RunDeltaOrdering.deltaBeforeCompleted) {
      emitDeltas();
      emitCompleted();
    } else {
      emitCompleted();
      emitDeltas();
    }
  }

  /// Apply the authoritative pipeline effect to server truth, mirroring the
  /// mock's `applyIntegrate` / `applyUpdate`, and return the changed branches.
  List<Branch> _applyPipelineEffect(_Run run) {
    if (run.kind == PipelineKind.cleanUp) {
      _order.removeWhere(run.cleanedUp.contains);
      return [for (final id in run.cleanedUp) ?_branches.remove(id)];
    }
    final branch = _branches[run.branchId];
    if (branch == null) {
      return const [];
    }
    if (run.kind == PipelineKind.update) {
      final updated = branch.copyWith(behind: 0);
      _branches[run.branchId] = updated;
      return [updated];
    }
    // integrate: branch ahead -> 0, parent gains `landed`, siblings fall behind.
    final parentId = branch.parentId;
    final parent = parentId == null ? null : _branches[parentId];
    final amount = branch.ahead;
    final landed = branch.strategy == 'squash' ? (amount > 0 ? 1 : 0) : amount;
    final changed = <Branch>[];
    final updatedBranch = branch.copyWith(ahead: 0);
    _branches[run.branchId] = updatedBranch;
    changed.add(updatedBranch);
    if (parent != null) {
      final updatedParent = parent.copyWith(ahead: parent.ahead + landed);
      _branches[parent.id] = updatedParent;
      changed.add(updatedParent);
      for (final id in _order) {
        final other = _branches[id]!;
        if (other.parentId == parent.id && other.id != run.branchId) {
          final updatedOther = other.copyWith(behind: other.behind + landed);
          _branches[id] = updatedOther;
          changed.add(updatedOther);
        }
      }
    }
    if (integrateDeletesBranch) {
      // The landed task branch is deleted by the pipeline, so the pushed frame
      // carries it only by omission.
      _branches.remove(run.branchId);
      _order.remove(run.branchId);
    }
    return changed;
  }

  void _emitRunState(
    _Run run,
    String state, {
    String? failureReason,
    String? failureKind,
  }) {
    run.state = state;
    run.failureReason = failureReason ?? run.failureReason;
    run.failureKind = failureKind ?? run.failureKind;
    _emitRunFrame(
      run,
      RunStateEvent(
        runId: run.runId,
        status: state,
        pipelineId: run.pipelineId,
        failureReason: failureReason,
        failureKind: failureKind,
      ).toWire(),
    );
  }

  /// Push a run frame to the run subscriber. A scoped subscription only carries
  /// the runs it named, so a frame for an unsubscribed run is dropped rather
  /// than broadcast.
  void _emitRunFrame(_Run run, Map<String, dynamic> frame) {
    final conn = _runsConn;
    if (conn == null || !_subscribedRuns.contains(run.runId)) {
      return;
    }
    conn._emit(frame);
  }

  /// Push the capability's refreshed result to the live subscriber. The server
  /// re-invokes the handler once per detected change, so the pushed frame
  /// carries the whole graph rather than the branches that moved.
  void _pushCapabilityUpdate() {
    (_graphConn ?? _active)?._pushUpdate();
  }

  List<Branch> _snapshotBranches() =>
      [for (final id in _order) _branches[id]!];
}

/// The fake's pre-authentication discovery: serves the published `GET /api`
/// document shape from the socket's advertised version, with no HTTP involved.
class _FakeDiscovery implements ArtalizedDiscovery {
  _FakeDiscovery(this._socket);

  final FakeArtalizedSocket _socket;

  @override
  Future<ArtalizedDiscoveryDocument> fetch() async =>
      ArtalizedDiscoveryDocument(
        publicApiVersion: _socket.advertisedApiVersion,
        publicApiMajor: majorOf(_socket.advertisedApiVersion) ?? -1,
        connectionAuthentication: 'dev-identities',
        addonAuthentication: 'registration-token',
      );
}

/// A single live connection to a [FakeArtalizedSocket]. Interprets the request
/// envelopes the read binding sends and emits the matching responses/events.
class _FakeConnection implements ArtalizedTransport {
  _FakeConnection(this._socket);

  final FakeArtalizedSocket _socket;
  final StreamController<Map<String, dynamic>> _controller =
      StreamController<Map<String, dynamic>>();

  String? _subscribedCapability;
  bool _closed = false;

  @override
  Stream<Map<String, dynamic>> get messages => _controller.stream;

  @override
  void send(Map<String, dynamic> message) {
    final type = message['type'] as String?;
    switch (type) {
      case Verbs.auth:
        _handleAuth(message);
        break;
      case Verbs.packQuery:
        _handleQuery(message);
        break;
      case Verbs.packSubscribe:
        _handleSubscribe(message);
        break;
      case Verbs.packUnsubscribe:
        _handleUnsubscribe(message);
        break;
      case Verbs.listPipelines:
        _socket._handleListPipelines(this, message);
        break;
      case Verbs.triggerPipeline:
        _socket._handleTrigger(this, message);
        break;
      case Verbs.runsSubscribe:
        _socket._handleRunsSubscribe(this, message);
        break;
      case Verbs.runsGet:
        _socket._handleRunsGet(this, message);
        break;
      case Verbs.hitlGet:
        _socket._handleHitlGet(this, message);
        break;
      case Verbs.hitlRespondMessage:
        _socket._handleHitlMessage(this, message);
        break;
      case Verbs.hitlRespondAccept:
        _socket._handleHitlAccept(this, message);
        break;
      default:
        break;
    }
  }

  void _handleAuth(Map<String, dynamic> message) {
    // The published handshake carries the credential as a pure identity
    // carrier; nothing else rides along and nothing is derived from it.
    assert(message['addon_token'] is String);
    final refusal = _authRefusalFor(_socket.authOutcome);
    if (refusal != null) {
      _emit(refusal);
      // A real server closes the socket after rejecting the credential; the
      // client must tear down on the rejection and not treat the ensuing drop
      // as a reconnect trigger.
      _close();
      return;
    }
    _emit({
      'type': Verbs.authOk,
      'session_token': 'fake-session-token',
      'user_id': 'addon:branch-atlas',
      'principal': 'addon',
    });
  }

  /// The `auth_error` frame [outcome] refuses the handshake with, or null when
  /// the handshake is accepted. Both refusals are terminal for the presented
  /// credential; only the code tells them apart.
  Map<String, dynamic>? _authRefusalFor(AuthOutcome outcome) {
    switch (outcome) {
      case AuthOutcome.accept:
        return null;
      case AuthOutcome.invalidCredential:
        return {
          'type': Verbs.authError,
          'code': AuthErrorCode.invalidAddonCredential,
          'error': 'unknown or revoked add-on credential',
        };
      case AuthOutcome.authUnavailable:
        return {
          'type': Verbs.authError,
          'code': AuthErrorCode.addonAuthUnavailable,
          'error': 'no-auth mode cannot classify add-on connections',
        };
    }
  }

  void _handleQuery(Map<String, dynamic> message) {
    if (!_acceptCapabilityRequest(message, Verbs.packQuery)) {
      return;
    }
    final capability = message['capability'] as String;
    final params = (message['params'] as Map?)?.cast<String, dynamic>();
    final reply = <String, dynamic>{
      'type': Verbs.packQueryResult,
      'api_version': kPackCapabilityApiVersion,
      'project_id': message['project_id'],
      'pack': message['pack'],
      'capability': capability,
    };
    if (!_socket.malformedResultCapabilities.contains(capability)) {
      reply['result'] = _resultFor(capability, params?['branchId'] as String?);
    }
    _emit(reply);
  }

  /// Apply the governance and addressing checks the delivered verb family
  /// applies, in the order it applies them, emitting the same typed refusals.
  /// Returns whether the request may proceed.
  bool _acceptCapabilityRequest(Map<String, dynamic> message, String verb) {
    final grantDenied = _socket.denyPackQueries ||
        (verb == Verbs.packSubscribe && _socket.denySubscribeGrant);
    if (grantDenied) {
      // The published denial is evaluated before any capability is resolved,
      // so it names the *grant* capability and carries neither `pack` nor
      // anything identifying the refused verb.
      final denial = <String, dynamic>{
        'type': Verbs.error,
        'code': RequestErrorCode.notAuthorized,
        'reason': 'capability_not_granted',
        'message': "'$verb' requires the 'read' capability on '*', which "
            'this add-on has not been granted',
        'capability': 'read',
        'scope': '*',
      };
      _socket.lastDenial = denial;
      _emit(denial);
      return false;
    }
    if (verb == Verbs.packSubscribe && _socket.denySubscribe) {
      _emitPackError(message, PackErrorCode.capabilityNotDeclared,
          'Pack $kBranchOpsPack declares no capability '
          '${message['capability']}');
      return false;
    }
    final apiVersion = message['api_version'];
    if (apiVersion != null && apiVersion != kPackCapabilityApiVersion) {
      _emitPackError(message, PackErrorCode.unsupportedApiVersion,
          'Unsupported pack capability API version: $apiVersion');
      return false;
    }
    if (message['project_id'] != _socket.projectId) {
      _emitPackError(message, PackErrorCode.notFound,
          "Project not found: ${message['project_id']}");
      return false;
    }
    if (message['pack'] != kBranchOpsPack) {
      _emitPackError(message, PackErrorCode.capabilityNotDeclared,
          "Pack ${message['pack']} declares no such capability");
      return false;
    }
    final capability = message['capability'] as String?;
    final kind = _capabilityKinds[capability];
    if (kind == null) {
      _emitPackError(message, PackErrorCode.capabilityNotDeclared,
          'Pack $kBranchOpsPack declares no capability $capability');
      return false;
    }
    if (kind != verb) {
      _emitPackError(message, PackErrorCode.capabilityKindMismatch,
          'Capability $capability cannot be invoked with $verb');
      return false;
    }
    final params = message['params'];
    if (params != null && params is! Map) {
      _emitPackError(
          message, PackErrorCode.invalidParams, 'params must be an object');
      return false;
    }
    if (verb == Verbs.packSubscribe && params is Map && params.isNotEmpty) {
      _emitPackError(message, PackErrorCode.invalidParams,
          'A subscribe capability is parameterless');
      return false;
    }
    return true;
  }

  void _emitPackError(
    Map<String, dynamic> message,
    String code,
    String detail,
  ) {
    _emit({
      'type': Verbs.error,
      'code': code,
      'message': detail,
      'pack': message['pack'],
      'capability': message['capability'],
    });
  }

  /// The verb each declared capability is served by, mirroring the pack's
  /// declared `kind`.
  static const Map<String, String> _capabilityKinds = {
    PackCapability.graph: Verbs.packQuery,
    PackCapability.commits: Verbs.packQuery,
    PackCapability.config: Verbs.packQuery,
    PackCapability.graphLive: Verbs.packSubscribe,
  };

  Map<String, dynamic> _resultFor(String capability, String? branchId) {
    switch (capability) {
      case PackCapability.graph:
        return _graphResult();
      case PackCapability.commits:
        final commits = _socket.commits[branchId] ?? const [];
        return {
          'branchId': branchId,
          'commits': [for (final commit in commits) commitToWire(commit)],
        };
      case PackCapability.config:
        return Map<String, dynamic>.from(_socket.config);
      default:
        return const {};
    }
  }

  Map<String, dynamic> _graphResult() => {
        'branches': [
          for (final branch in _socket._snapshotBranches())
            branchToWire(branch),
        ],
      };

  void _handleSubscribe(Map<String, dynamic> message) {
    if (!_acceptCapabilityRequest(message, Verbs.packSubscribe)) {
      return;
    }
    _subscribedCapability = message['capability'] as String;
    _socket._graphConn = this;
    _emit({
      'type': Verbs.packSubscribed,
      'api_version': kPackCapabilityApiVersion,
      'project_id': message['project_id'],
      'pack': message['pack'],
      'capability': _subscribedCapability,
    });
    // The acknowledgement is followed immediately by the initial snapshot,
    // which is the same frame every later update uses.
    _pushUpdate();
  }

  void _handleUnsubscribe(Map<String, dynamic> message) {
    _subscribedCapability = null;
    _emit({
      'type': Verbs.packUnsubscribed,
      'api_version': kPackCapabilityApiVersion,
      'project_id': message['project_id'],
      'pack': message['pack'],
      'capability': message['capability'],
    });
  }

  /// Push the capability's current result. A snapshot and an update are the
  /// same frame produced the same way, so a changed branch is delivered as the
  /// whole graph rather than as a patch.
  void _pushUpdate() {
    final capability = _subscribedCapability;
    if (capability == null || _closed) {
      return;
    }
    _emitGraphUpdate(capability);
  }

  void _emitGraphUpdate(String capability) {
    _emit({
      'type': Verbs.packUpdate,
      'api_version': kPackCapabilityApiVersion,
      'project_id': _socket.projectId,
      'pack': kBranchOpsPack,
      'capability': capability,
      'result': _graphResult(),
    });
  }

  void _emit(Map<String, dynamic> message) {
    if (_closed || _controller.isClosed) {
      return;
    }
    _controller.add(message);
  }

  void _close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _controller.close();
  }

  @override
  Future<void> close() async {
    _close();
  }
}
